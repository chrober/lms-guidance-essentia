package EssentiaCITrackProbe;

# NOT installed in the plugin. Loaded only into a disposable CI copy.
use strict;
use warnings;
use JSON::PP ();
use Digest::SHA;
use IPC::Open3;
use Symbol qw(gensym);
use Time::HiRes ();
use Scalar::Util qw(blessed);
use Slim::Schema ();
use Slim::Utils::Timers ();
use Plugins::EssentiaGuidance::FeatureGeneration ();
use Plugins::EssentiaGuidance::V3GenerationBundle ();
use Plugins::EssentiaGuidance::Provider ();

my $root='/probe';
my $json=JSON::PP->new->canonical->utf8;
my $started=0;
my $deadline;

sub start {
    return if $started++ || ($ENV{ESSENTIA_CI_TRACK_PROBE}||'') ne 'true';
    $deadline=Time::HiRes::time()+240;
    Slim::Utils::Timers::setTimer(__PACKAGE__,Time::HiRes::time()+1,\&poll);
}
sub read_json {
    my ($path)=@_;
    open my $f,'<:raw',$path or die 'read request';
    my $n=read($f,my $bytes,65537);
    close $f;
    die 'request bound' unless defined($n) && $n<=65536;
    return $json->decode($bytes);
}
sub sha {
    open my $f,'<:raw',$_[0] or die 'hash input';
    my $s=Digest::SHA->new(256)->addfile($f)->hexdigest;
    close $f;
    return $s;
}
sub check {
    die 'assertion failed' unless $_[0];
}
sub poll {
    if (!-f "$root/request.json") {
        Slim::Utils::Timers::setTimer(__PACKAGE__,Time::HiRes::time()+1,\&poll)
            if Time::HiRes::time()<$deadline;
        return;
    }
    my ($stage,$report)=('request',{status=>'FAIL'});
    my ($bundle,$pid,$in,$out,$err);
    my $ok=eval {
        local $SIG{ALRM}=sub { die 'probe timed out' };
        alarm 30;
        my $req=read_json("$root/request.json");
        check(ref($req->{tracks}) eq 'ARRAY' && @{$req->{tracks}}==3);
        $stage='actual_catalog_objects';
        my @objects;
        my @names=qw(seed.wav candidate-a.wav candidate-b.wav);
        for my $i (0..2) {
            my $r=$req->{tracks}[$i];
            check($r->{lms_track_id}=~/\A[1-9][0-9]*\z/);
            my $t=Slim::Schema->find('Track',0+$r->{lms_track_id});
            check(blessed($t) && $t->isa('Slim::Schema::Track'));
            check($t->id==$r->{lms_track_id} && $t->url eq $r->{source_url});
            check($t->path eq "/music/essentia-staging/$names[$i]");
            check($t->urlmd5=~/\A[a-f0-9]{32}\z/i);
            push @objects,$t;
        }
        $stage='generation_and_bundle';
        my @sources=("$root/bliss.sqlite","$root/features.sqlite");
        my @before=map {sha($_)} @sources;
        my $gen=Plugins::EssentiaGuidance::FeatureGeneration::publish_generation(
            source_db=>$sources[1],directory=>"$root/work",offline_import=>1);
        $bundle=Plugins::EssentiaGuidance::V3GenerationBundle::assemble_pilot_bundle(
            research_only=>1,experimental_guidance_opt_in=>1,experimental_preview_opt_in=>1,
            job_id=>'real-lms-ci',directory=>"$root/work",generation_directory=>$gen,
            bliss_db=>$sources[0],media_dirs=>['/music'],
            anchors=>[$objects[0]],host_anchors=>[{anchor_id=>'seed-1',
                candidate_id=>$objects[0]->url,lms_urlmd5=>$objects[0]->urlmd5}],
            candidates=>[@objects[1,2]],genre_model_key=>'genre-fixture',
            moodtheme_model_key=>'moodtheme-fixture',
            selected_channels=>[map {{channel=>$_,policy=>'bounded_influence',weight=>0.2}}
                qw(essentia_genre essentia_mood)]);
        check($bundle->{audit}{mapped_tracks}==3);
        check($bundle->{audit}{head_coverage}{genre}==3 && $bundle->{audit}{head_coverage}{moodtheme}==2);
        $stage='native_session';
        $err=gensym();
        $pid=IPC::Open3::open3($in,$out,$err,"$root/provider");
        binmode($in,':raw'); binmode($out,':raw');
        my $exchange=sub {
            my ($msg)=@_;
            print {$in} $json->encode($msg)."\n" or die 'child write';
            my $line=<$out>;
            check(defined($line) && length($line)<=1024*1024);
            return $json->decode($line);
        };
        my $desc=$exchange->({type=>'describe',spi_version=>3,protocol=>'bliss-guidance-jsonl-v3',
            supported_scopes=>['global'],supported_host_policies=>['bounded_influence'],preparation_capabilities=>['bounded_score_batches_v1']});
        check($desc->{spi_version}==3 && $desc->{provider_id} eq 'essentia-guidance');
        my $p=$exchange->({type=>'prepare',spi_version=>3,
            map {$_=>$bundle->{$_}} qw(job_id options artifacts resources anchors selected_channels)});
        check($p->{type} eq 'prepared');
        my $score=sub {
            my ($id,$candidates)=@_;
            my $r=$exchange->({type=>'score',spi_version=>3,request_id=>$id,
                context=>$bundle->{context},candidates=>$candidates});
            check($r->{type} eq 'scores' && $r->{request_id} eq $id);
            return $r->{signals};
        };
        $stage='signed_scores';
        my $signals=$score->('batch',$bundle->{candidates});
        check(@$signals==3);
        my %signals;
        for my $s (@$signals) {
            check($s->{confidence}==1 && $s->{scope} eq 'global');
            check(!exists($signals{$s->{candidate_id}}{$s->{channel}}));
            $signals{$s->{candidate_id}}{$s->{channel}}=$s->{score};
        }
        my ($a,$b)=map {$_->url} @objects[1,2];
        check($signals{$a}{essentia_genre}>0.999 && $signals{$a}{essentia_mood}<-0.999);
        check($signals{$b}{essentia_genre}>0.999 && !exists($signals{$b}{essentia_mood}));
        my $one=$score->('singleton',[$bundle->{candidates}[0]]);
        my @first=grep {$_->{candidate_id} eq $a} @$signals;
        check($json->encode($one) eq $json->encode(\@first));
        check($exchange->({type=>'close',spi_version=>3})->{type} eq 'closed');
        close $in; undef $in;
        close $out; undef $out;
        my $stderr=do { local $/; <$err> };
        close $err; undef $err;
        check(waitpid($pid,0)==$pid);
        my $exit=$?; undef $pid;
        check(!$exit && !length($stderr||''));
        $stage='release';
        my $artifact=$bundle->{artifacts}[0]{path};
        my $resource=$bundle->{resources}[0]{path};
        Plugins::EssentiaGuidance::V3GenerationBundle::release_after_reap($bundle,readers_reaped=>1);
        undef $bundle;
        check(!-e $artifact && -f $resource);
        check($before[0] eq sha($sources[0]) && $before[1] eq sha($sources[1]));
        check(!Plugins::EssentiaGuidance::Provider::guidance_provider_status_v1()->{available});
        $report={status=>'PASS',actual_lms_track_objects=>3,mapped_tracks=>3,
            genre_signals=>2,mood_signals=>1,stale_mood_withheld=>JSON::PP::true,
            singleton_equal=>JSON::PP::true,source_databases_unchanged=>JSON::PP::true,
            factory_unavailable=>JSON::PP::true,native_reaped=>JSON::PP::true,
            job_artifacts_removed=>JSON::PP::true,generation_retained=>JSON::PP::true,
            feature_analysis_performed=>JSON::PP::false};
        1;
    };
    alarm 0;
    unless ($ok) {
        # No production data. Ensure the child is reaped before releasing lease.
        if ($pid) { kill 'KILL',$pid; waitpid($pid,0); undef $pid; }
        eval { Plugins::EssentiaGuidance::V3GenerationBundle::release_after_reap($bundle,readers_reaped=>1) } if $bundle;
        $report={status=>'FAIL',stage=>$stage};
        warn "Essentia CI probe failed at $stage: $@";
    }
    open my $f,'>:raw',"$root/result.tmp" or die 'write result';
    print {$f} $json->encode($report); close $f;
    rename "$root/result.tmp","$root/result.json" or die 'publish result';
}
1;
