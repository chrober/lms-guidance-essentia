#!/usr/bin/env perl
# Offline test entrypoint only. Never loaded by Lyrion.
use strict;
use warnings;
use Cwd qw(abs_path);
use Digest::SHA;
use Digest::MD5 qw(md5_hex);
use Encode qw(encode decode FB_CROAK);
use File::Spec;
use Getopt::Long qw(GetOptions);
use JSON::PP ();
use IPC::Open3;
use Symbol qw(gensym);
use IO::Handle;
use URI ();
use URI::file;
use Plugins::EssentiaGuidance::FeatureGeneration ();
use Plugins::EssentiaGuidance::BoundedSnapshot ();
use Plugins::EssentiaGuidance::V3GenerationBundle ();
use Plugins::EssentiaGuidance::Provider ();

my $json=JSON::PP->new->canonical->utf8;
sub check { die "pilot assertion failed: ".($_[1] || "line ".(caller)[2])."\n" unless $_[0] }
sub digest {
    open my $f,'<:raw',$_[0] or die "cannot hash input\n";
    my $sha=Digest::SHA->new(256)->addfile($f)->hexdigest;
    close $f or die "cannot close input\n";
    return $sha;
}
sub canonical {
    my ($path,$dir)=@_;
    check(defined($path) && File::Spec->file_name_is_absolute($path)
        && !-l $path && ($dir ? -d $path : -f $path)
        && defined(abs_path($path)) && abs_path($path) eq $path);
    return $path;
}
sub closed_db {
    my $path=canonical($_[0],0);
    for my $suffix (qw(-wal -shm -journal)) { check(!-e "$path$suffix" && !-l "$path$suffix") }
    return $path;
}
sub read_txn { Plugins::EssentiaGuidance::BoundedSnapshot::open_source($_[0]) }
sub finish_txn { $_[0]->do('ROLLBACK'); $_[0]->disconnect }
sub safe_key {
    defined($_[0]) && length($_[0]) && length($_[0])<=4096
    && $_[0]!~m{\A/|/\z|//|(?:\A|/)\.\.?(?:/|\z)|[\\:\x00-\x1f]}
}
sub url_for_path {
    # Mirror LMS fileURLFromPath for ordinary local audio files.
    # Skip trailing whitespace/quote and CUE pseudo-keys in this bounded pilot.
    my $path=shift;
    my $bytes=encode('UTF-8',$path,FB_CROAK);
    my $uri=URI::file->new($bytes);
    $uri->host('');
    return $uri->as_string;
}
{
    package EssentiaPilotCatalogRow;
    # A row adapter, NOT a Slim::Schema::Track object or a generic host.
    sub new { bless $_[1],$_[0] }
    sub url { $_[0]{url} }
    sub path { $_[0]{path} }
    sub urlmd5 { $_[0]{urlmd5} }
}
sub publish {
    my ($source,$workspace,$expected)=@_;
    canonical($workspace,1); closed_db($source);
    check($expected=~/\A[a-f0-9]{64}\z/ && digest($source) eq $expected);
    my $gen=Plugins::EssentiaGuidance::FeatureGeneration::publish_generation(
        source_db=>$source,directory=>$workspace,offline_import=>1);
    my $lease=Plugins::EssentiaGuidance::FeatureGeneration::acquire($gen);
    my $r=$lease->resource;
    check($r->{consistency}{generation} eq "sha256:$expected"
        && digest($r->{path}) eq $expected && digest($source) eq $expected
        && ((stat($r->{path}))[2]&0777)==0400);
    $lease->release_after_reap(readers_reaped=>1);
    my $again=Plugins::EssentiaGuidance::FeatureGeneration::acquire($gen);
    check($again->resource->{consistency}{generation} eq "sha256:$expected");
    $again->release_after_reap(readers_reaped=>1);
    return {status=>'PASS',generation_directory=>$gen,
        generation_sha256=>$expected,source_unchanged=>JSON::PP::true,
        sealed_read_only=>JSON::PP::true,lease_reacquired=>JSON::PP::true,
        factory_unavailable=>JSON::PP::true};
}
sub catalogue_tracks {
    my ($feature,$catalog,$bliss,$root,$explicit_pins)=@_;
    my $f=read_txn($feature);
    my $keys=$f->selectcol_arrayref(q{SELECT DISTINCT track_file FROM feature_tracks
        WHERE model_id IN ('genre','moodtheme') ORDER BY track_file LIMIT 257});
    check(@$keys>=3 && @$keys<=256); # deliberately limited to earlier pilot, not full scan
    my %pins;
    for my $m (qw(genre moodtheme)) {
        my $p=$f->selectcol_arrayref('SELECT DISTINCT model_key FROM feature_tracks WHERE model_id=?',undef,$m);
        if ($explicit_pins) {
            my $pin=$explicit_pins->{$m};
            check(defined($pin) && $pin=~/\A[A-Za-z0-9._:-]{1,128}\z/
                && scalar(grep {$_ eq $pin} @$p),"requested exact $m pin unavailable");
            $pins{$m}=$pin;
        } else {
            check(@$p==1 && $p->[0]=~/\A[A-Za-z0-9._:-]{1,128}\z/,
                "mixed or missing $m keys require explicit pins");
            $pins{$m}=$p->[0];
        }
    }
    finish_txn($f);
    my $c=read_txn($catalog);
    my $b=read_txn($bliss);
    # LMS indexes URL with NOCASE collation; a BINARY URL predicate alone
    # cannot use that index. Use the actual LMS md5_hex(url) index to
    # narrow the lookup, then require the exact byte-for-byte URL as well.
    my ($tracks_out,$pins_out,$counts_out);
    my $ok=eval {
    my $columns=$c->selectall_arrayref('PRAGMA table_info(tracks)',{Slice=>{}});
    my %cols=map {$_->{name}=>1} @$columns;
    check($cols{id} && $cols{url} && $cols{urlmd5},'catalog required columns');
    my $sql='SELECT id,url,urlmd5 FROM tracks WHERE urlmd5=? AND url=? COLLATE BINARY LIMIT 2';
    my $plan=$c->selectall_arrayref("EXPLAIN QUERY PLAN $sql",undef,md5_hex('file:///probe'),'file:///probe');
    check(scalar(grep {$_->[3]=~/\bSEARCH\b/i && $_->[3]=~/urlmd5\s*=/i} @$plan),'indexed exact catalog hash lookup');
    my $q=$c->prepare($sql);
    my $bq=$b->prepare('SELECT COUNT(*) FROM TracksV2 WHERE File=? COLLATE BINARY AND Ignore IS NOT 1');
    my (@tracks,%ids);
    my %counts=(feature_keys=>scalar(@$keys),unsafe_key=>0,catalog_missing_or_ambiguous=>0,
                bliss_missing_or_ambiguous=>0,file_missing_or_unsafe=>0,matched=>0);
    for my $key (@$keys) {
        unless (safe_key($key) && $key!~/\.CUE_TRACK\.\d+\z/ && $key!~/[\s"]\z/) {
            $counts{unsafe_key}++; next;
        }
        my $path="$root/$key";
        my $url=url_for_path($path);
        my $urlmd5=md5_hex($url);
        $q->execute($urlmd5,$url);
        my $r=$q->fetchrow_hashref; my $dup=$q->fetchrow_hashref; $q->finish;
        unless ($r && !$dup && $r->{url} eq $url && $r->{id}=~/\A[1-9]\d*\z/
                && $r->{urlmd5} eq $urlmd5 && !$ids{$r->{id}}++) {
            $counts{catalog_missing_or_ambiguous}++; next;
        }
        $bq->execute($key); my ($n)=$bq->fetchrow_array; $bq->finish;
        unless ($n==1) { $counts{bliss_missing_or_ambiguous}++; next }
        # The returned catalog URL must decode to the exact same UTF-8 path.
        my $raw=URI->new($r->{url})->file;
        my $file_bytes=encode('UTF-8',$path);
        my $decoded=eval {decode('UTF-8',$raw,FB_CROAK)};
        unless (defined($decoded) && $decoded eq $path && -f $file_bytes && !-l $file_bytes
                && defined(abs_path($file_bytes)) && abs_path($file_bytes) eq $file_bytes) {
            $counts{file_missing_or_unsafe}++; next;
        }
        push @tracks,EssentiaPilotCatalogRow->new({url=>$r->{url},urlmd5=>$r->{urlmd5},path=>$path});
        $counts{matched}++;
    }
    $q->finish; $bq->finish;
    ($tracks_out,$pins_out,$counts_out)=(\@tracks,\%pins,\%counts);
    1;
    };
    my $error=$@;
    finish_txn($c); finish_txn($b);
    die $error unless $ok;
    return ($tracks_out,$pins_out,$counts_out);
}
sub identity {
    my (%a)=@_;
    my $gen=canonical($a{generation},1); my $workspace=canonical($a{workspace},1);
    my $catalog=canonical($a{catalog},0); my $bliss=canonical($a{bliss},0);
    my $root=canonical($a{music_root},1); my $binary=canonical($a{binary},0);
    check(-x $binary && $a{binary_sha256}=~/\A[a-f0-9]{64}\z/ && digest($binary) eq $a{binary_sha256});
    my $lease=Plugins::EssentiaGuidance::FeatureGeneration::acquire($gen);
    my $resource=$lease->resource;
    my $feature=$resource->{path};
    my $sha=digest($feature);
    check($resource->{consistency}{generation} eq "sha256:$sha");
    my ($tracks,$pins,$counts)=catalogue_tracks($feature,$catalog,$bliss,$root,$a{pins});
    $lease->release_after_reap(readers_reaped=>1);
    print STDERR 'Catalog identity counts: '.$json->encode($counts)."\n";
    check(@$tracks>=3,'at least three verified catalog rows');
    my @anchors=@$tracks[0,1];
    my $last=$#$tracks<33?$#$tracks:33;
    my @candidates=@$tracks[2..$last];
    my ($bundle,$pid,$in,$out,$err);
    my $report;
    my $ok=eval {
        local $SIG{ALRM}=sub { die "pilot timeout\n" };
        alarm 60;
        $bundle=Plugins::EssentiaGuidance::V3GenerationBundle::assemble_pilot_bundle(
            research_only=>1,experimental_guidance_opt_in=>1,experimental_preview_opt_in=>1,
            job_id=>'physical-catalog-row-pilot',directory=>$workspace,generation_directory=>$gen,
            bliss_db=>$bliss,media_dirs=>[$root],anchors=>\@anchors,
            host_anchors=>[map {{anchor_id=>'seed-'.($_+1),candidate_id=>$anchors[$_]->url,
                lms_urlmd5=>$anchors[$_]->urlmd5}} 0..1],
            candidates=>\@candidates,genre_model_key=>$pins->{genre},moodtheme_model_key=>$pins->{moodtheme},
            selected_channels=>[map {{channel=>$_,policy=>'bounded_influence',weight=>0.2}} qw(essentia_genre essentia_mood)]);
        check($bundle->{audit}{mapped_tracks}==@anchors+@candidates);
        my $artifact=$bundle->{artifacts}[0]{path};
        open my $af,'<:raw',$artifact or die "cannot read artifact\n";
        my $doc=$json->decode(do {local $/;<$af>}); close $af;
        my %allowed;
        for my $row (@{$doc->{tracks}}) {
            $allowed{$row->{track_id}}={map {$_=>1} @{$row->{allowed_models}}};
        }
        check(grep {scalar(keys %{$allowed{$_}})} qw(seed-1 seed-2));
        $err=gensym(); $pid=IPC::Open3::open3($in,$out,$err,$binary);
        binmode($in,':raw');binmode($out,':raw');$in->autoflush(1);
        my $exchange=sub {
            print {$in} $json->encode($_[0])."\n" or die "child write\n";
            my $line=<$out>;
            check(defined($line) && length($line)<=1024*1024);
            return $json->decode($line);
        };
        my $d=$exchange->({type=>'describe',spi_version=>3,protocol=>'bliss-guidance-jsonl-v3',
            supported_scopes=>['global'],supported_host_policies=>['bounded_influence'],preparation_capabilities=>['bounded_score_batches_v1']});
        check($d->{spi_version}==3 && $d->{provider_id} eq 'essentia-guidance');
        check($exchange->({type=>'prepare',spi_version=>3,
            map {$_=>$bundle->{$_}} qw(job_id options artifacts resources anchors selected_channels)})->{type} eq 'prepared');
        my $score=sub {
            my ($id,$cs)=@_;
            my $r=$exchange->({type=>'score',spi_version=>3,request_id=>$id,
                context=>$bundle->{context},candidates=>$cs});
            check($r->{type} eq 'scores' && $r->{request_id} eq $id);
            return $r->{signals};
        };
        my $signals=$score->('batch',$bundle->{candidates});
        my (%n,%seen);
        for my $s (@$signals) {
            my $m={essentia_genre=>'genre',essentia_mood=>'moodtheme'}->{$s->{channel}};
            check(defined($m) && $allowed{$s->{candidate_id}}{$m}
                && !$seen{$s->{candidate_id}}{$m}++ && $s->{scope} eq 'global'
                && $s->{score}>=-1 && $s->{score}<=1);
            my $available=grep {$allowed{$_}{$m}} qw(seed-1 seed-2);
            check($available>0 && $s->{confidence}==$available/2);
            $n{$s->{channel}}++;
        }
        check(($n{essentia_genre}||0)>0 && ($n{essentia_mood}||0)>0);
        my $one=$score->('singleton',[$bundle->{candidates}[0]]);
        my @expected=grep {$_->{candidate_id} eq $bundle->{candidates}[0]{candidate_id}} @$signals;
        check($json->encode($one) eq $json->encode(\@expected));
        check($exchange->({type=>'close',spi_version=>3})->{type} eq 'closed');
        close $in;close $out;
        my $stderr=do {local $/;<$err>};close $err;
        check(waitpid($pid,0)==$pid);
        my $exit=$?;undef $pid;check(!$exit && !length($stderr||''));
        my $audit=$bundle->{audit};
        Plugins::EssentiaGuidance::V3GenerationBundle::release_after_reap($bundle,readers_reaped=>1);
        undef $bundle;
        check(!-e $artifact && digest($feature) eq $sha && digest($binary) eq $a{binary_sha256});
        $report={status=>'PASS',catalog_identity_counts=>$counts,anchors=>2,candidates=>scalar(@candidates),
            mapped_tracks=>$audit->{mapped_tracks},head_coverage=>$audit->{head_coverage},
            emitted_signals=>\%n,singleton_equal=>JSON::PP::true,native_reaped=>JSON::PP::true,
            generation_retained=>JSON::PP::true,job_artifacts_removed=>JSON::PP::true,
            actual_lms_catalog_rows=>JSON::PP::true,actual_lms_track_objects=>JSON::PP::false,
            audio_bytes_verified=>JSON::PP::false,catalog_generation_verified=>JSON::PP::false};
        1;
    };
    my $error=$@;
    alarm 0;
    unless ($ok) {
        if ($pid) {kill 'KILL',$pid;waitpid($pid,0)}
        eval {Plugins::EssentiaGuidance::V3GenerationBundle::release_after_reap($bundle,readers_reaped=>1)} if $bundle;
        # Only expose our fixed assertion labels/line numbers, not paths or DB errors.
        die $error if $error =~ /\Apilot assertion failed: [A-Za-z0-9 _-]+\n\z/;
        die "catalog-row native pilot failed\n";
    }
    return $report;
}
sub main {
    my %a;
    GetOptions(\%a,'mode=s','workspace=s','source=s','source-sha256=s','generation=s',
        'catalog=s','bliss=s','music-root=s','binary=s','binary-sha256=s','genre-model-key=s','moodtheme-model-key=s','offline-research-opt-in')
        or die "invalid arguments\n";
    check(!@ARGV && $a{'offline-research-opt-in'} && !Plugins::EssentiaGuidance::Provider::guidance_provider_status_v1()->{available});
    my $report;
    if (($a{mode}||'') eq 'publish') {
        $report=publish(@a{qw(source workspace source-sha256)});
    } elsif (($a{mode}||'') eq 'identity') {
        $a{music_root}=$a{'music-root'};$a{binary_sha256}=$a{'binary-sha256'};
        if (defined($a{'genre-model-key'}) || defined($a{'moodtheme-model-key'})) {
            check(defined($a{'genre-model-key'}) && defined($a{'moodtheme-model-key'}),'both exact model pins required');
            $a{pins}={genre=>$a{'genre-model-key'},moodtheme=>$a{'moodtheme-model-key'}};
        }
        $report=identity(%a);
    } else {die "explicit publish or identity mode required\n"}
    print $json->encode($report)."\n";
}
main() unless caller;
1;
