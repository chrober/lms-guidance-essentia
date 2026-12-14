package Plugins::EssentiaGuidance::V3GenerationBundle;

use strict;
use warnings;
use Cwd qw(abs_path);
use Digest::SHA qw(sha256_hex);
use Encode qw(decode encode FB_CROAK LEAVE_SRC);
use File::Path qw(remove_tree);
use File::Spec;
use Errno qw(EEXIST);
use Fcntl qw(O_WRONLY O_CREAT O_EXCL);
use JSON::PP ();
use Plugins::EssentiaGuidance::BoundedSnapshot ();
use Plugins::EssentiaGuidance::ExactIdentity ();
use Plugins::EssentiaGuidance::FeatureGeneration ();

# File::Temp uses Perl's process-global rand on supported Perl versions.
# In a live selection process even a zero-weight observer must not consume
# those random numbers. Names need uniqueness, not secrecy: the owner-
# controlled workspace and atomic exclusive creation provide isolation.
my $job_serial = 0;
sub _create_private_job {
    my ($directory,$job) = @_;
    for (1..128) {
        my $token = sha256_hex(join(':',$$,time(),++$job_serial,$job));
        my $path = File::Spec->catdir($directory,'essentia-generation-job-'.$token);
        return $path if mkdir($path,0700);
        die 'private job directory creation failed' unless $! == EEXIST;
    }
    die 'private job directory collision limit';
}

# Explicit offline pilot API, not a generic host runtime or discovery factory.
# The caller supplies already-admitted track objects, canonical root and
# generic route tokens. No candidate discovery, library scan or queue mutation.
sub assemble_pilot_bundle {
    my (%arg) = @_;
    for my $flag (qw(research_only experimental_guidance_opt_in)) {
        die 'explicit experimental research opt-in required' unless defined($arg{$flag})
            && !ref($arg{$flag}) && "$arg{$flag}" eq '1';
    }
    my $preview = $arg{experimental_preview_opt_in};
    die 'explicit preview value required' unless defined($preview) && !ref($preview)
        && "$preview" =~ /\A[01]\z/;
    my $job = $arg{job_id};
    die 'invalid job identity' unless defined($job) && !ref($job)
        && $job =~ /\A[A-Za-z0-9._:-]{1,128}\z/;
    my $roots = $arg{media_dirs};
    die 'single canonical music root required' unless ref($roots) eq 'ARRAY'
        && @$roots == 1 && defined($roots->[0]) && !ref($roots->[0])
        && -d $roots->[0] && !-l $roots->[0] && abs_path($roots->[0]) eq $roots->[0];
    my $root = $roots->[0];
    my ($anchors,$bindings,$candidates) = @arg{qw(anchors host_anchors candidates)};
    die 'bounded admitted job required' unless ref($anchors) eq 'ARRAY'
        && @$anchors >= 1 && @$anchors <= 32 && ref($bindings) eq 'ARRAY'
        && @$bindings == @$anchors && ref($candidates) eq 'ARRAY'
        && @$candidates >= 1 && @$anchors + @$candidates <= 4096;
    my $directory = $arg{directory};
    die 'canonical private workspace required' unless defined($directory) && !ref($directory)
        && -d $directory && !-l $directory && abs_path($directory) eq $directory;
    my $selected = $arg{selected_channels};
    die 'explicit selected channels required' unless ref($selected) eq 'ARRAY'
        && @$selected >= 1 && @$selected <= 2;
    my %channel_model = (essentia_genre => 'genre', essentia_mood => 'moodtheme');
    my (%models,%channels,@selection,%options);
    for my $s (@$selected) {
        die 'invalid channel selection' unless ref($s) eq 'HASH' && keys(%$s) == 3
            && defined($s->{channel}) && !ref($s->{channel}) && exists($channel_model{$s->{channel}})
            && !$channels{$s->{channel}}++ && defined($s->{policy}) && $s->{policy} eq 'bounded_influence'
            && defined($s->{weight}) && !ref($s->{weight})
            && "$s->{weight}" =~ /\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)\z/
            && $s->{weight} >= -1 && $s->{weight} <= 1;
        my $model = $channel_model{$s->{channel}};
        my $name = $model.'_model_key';
        my $key = $arg{$name};
        die 'pinned model fingerprint required' unless defined($key) && !ref($key)
            && $key =~ /\A[A-Za-z0-9._:-]{1,128}\z/;
        $models{$model} = $key;
        $options{$name} = $key;
        push @selection, {channel => $s->{channel}, policy => 'bounded_influence',
            weight => 0+$s->{weight}};
    }
    my $lease = Plugins::EssentiaGuidance::FeatureGeneration::acquire($arg{generation_directory});
    my $private = _create_private_job($directory,$job);
    my $bundle;
    my $ok = eval {
        my $resource = $lease->resource;
        my $bliss = Plugins::EssentiaGuidance::BoundedSnapshot::open_source($arg{bliss_db});
        my $side = Plugins::EssentiaGuidance::BoundedSnapshot::open_source($resource->{path});
        die 'feature schema v3 required' unless $side->selectrow_array('PRAGMA user_version') == 3;
        for my $model (sort keys %models) {
            my ($flag) = $side->selectrow_array(q{
                SELECT validated_against_essentia FROM feature_models WHERE model_key=? COLLATE BINARY
            }, undef, $models{$model});
            die 'unavailable model metadata' unless defined($flag) && "$flag" =~ /\A[01]\z/;
            die 'preview opt-in required' if !$flag && !$preview;
        }
        my $bliss_q = $bliss->prepare(q{
            SELECT COUNT(*) FROM TracksV2 WHERE File=? COLLATE BINARY AND Ignore IS NOT 1
        });
        my $feature_q = $side->prepare(q{
            SELECT t.model_key,t.audio_sha256,s.file_size,s.model_key AS state_model_key
            FROM feature_tracks t JOIN feature_track_state s
              ON s.track_file=t.track_file COLLATE BINARY AND s.model_id=t.model_id COLLATE BINARY
            WHERE t.track_file=? COLLATE BINARY AND t.model_id=? COLLATE BINARY
        });
        my (%ids,%urls,%keys,@rows,@wire_anchors,@wire_candidates,%coverage);
        my $map = sub {
            my ($track,$binding) = @_;
            my $url = eval { $track->url };
            die 'invalid or duplicate host candidate identity' unless defined($url) && !ref($url)
                && length($url) && length($url) <= 4096 && index($url,"\0") < 0 && !$urls{$url}++;
            my $id = $url;
            if ($binding) {
                die 'unverified host anchor token' unless ref($binding) eq 'HASH'
                    && defined($binding->{anchor_id}) && !ref($binding->{anchor_id})
                    && $binding->{anchor_id} =~ /\Aseed-[1-9][0-9]{0,5}\z/
                    && ($binding->{candidate_id} || '') eq $url
                    && defined($binding->{lms_urlmd5}) && !ref($binding->{lms_urlmd5})
                    && $binding->{lms_urlmd5} =~ /\A[a-f0-9]{32}\z/i
                    && defined(eval { $track->urlmd5 }) && $binding->{lms_urlmd5} eq $track->urlmd5;
                $id = $binding->{anchor_id};
            }
            die 'duplicate job route identity' if $ids{$id}++;
            my ($exact_id,$key) = eval { Plugins::EssentiaGuidance::ExactIdentity::_exact_file_key($track,$roots,0) };
            my $wire = {candidate_id => $url};
            unless (defined($key) && defined($exact_id) && $exact_id eq $url
                && $key !~ m{//} && $key !~ /\\/ && $key !~ m{\A/}
                && $key !~ m{(?:\A|/)\.\.?(?:/|\z)}) {
                die 'unresolved anchor identity' if $binding;
                return $wire;
            }
            # LMS Track::path can contain raw UTF-8 bytes, while DBI SQLite
            # text keys are decoded characters. Preserve exact UTF-8 identity
            # without case-folding or normalization. Invalid bytes abstain.
            my $decoded_key = eval { utf8::is_utf8($key) ? $key : decode('UTF-8',$key,FB_CROAK | LEAVE_SRC) };
            unless (defined($decoded_key)) {
                die 'unresolved anchor encoding' if $binding;
                return $wire;
            }
            $key = $decoded_key;
            die 'ambiguous exact track key' if $keys{$key}++;
            $bliss_q->execute($key);
            my ($count) = $bliss_q->fetchrow_array;
            $bliss_q->finish;
            unless (defined($count) && $count == 1) {
                die 'anchor exact Bliss identity unavailable' if $binding;
                return $wire;
            }
            my @allowed;
            my %hashes;
            my $file = File::Spec->catfile($root,split m{/},encode('UTF-8',$key,FB_CROAK | LEAVE_SRC));
            my $size = -s $file;
            # CUE pseudo-keys and unsafe/unavailable files are deliberately neutral.
            if (defined($size) && $size > 0 && -f $file && !-l $file
                && defined(abs_path($file)) && abs_path($file) eq $file) {
                for my $model (sort keys %models) {
                    $feature_q->execute($key,$model);
                    my $row = $feature_q->fetchrow_hashref;
                    my $duplicate = $feature_q->fetchrow_hashref;
                    $feature_q->finish;
                    next if !$row || $duplicate;
                    next unless defined($row->{model_key}) && $row->{model_key} eq $models{$model}
                        && defined($row->{state_model_key}) && $row->{state_model_key} eq $models{$model}
                        && defined($row->{audio_sha256}) && $row->{audio_sha256} =~ /\A[a-f0-9]{64}\z/
                        && defined($row->{file_size}) && "$row->{file_size}" =~ /\A[1-9][0-9]*\z/
                        && $row->{file_size} == $size;
                    push @allowed,$model;
                    $hashes{$row->{audio_sha256}} = 1;
                }
            }
            # Different source hashes cannot establish which otherwise eligible
            # head is current; both abstain instead of arbitrarily picking one.
            @allowed = () if keys(%hashes)>1;
            $coverage{$_}++ for @allowed;
            push @rows, {track_id=>$id,track_file=>$key,allowed_models=>\@allowed,
                ($binding ? (source_url=>$url,lms_urlmd5=>$binding->{lms_urlmd5}) : ())};
            $wire->{database_file}=$key;
            return $wire;
        };
        for my $i (0..$#$anchors) {
            die 'missing host anchor binding' unless ref($bindings->[$i]) eq 'HASH';
            my $wire = $map->($anchors->[$i],$bindings->[$i]);
            push @wire_anchors, {%$wire,anchor_id=>$bindings->[$i]{anchor_id},
                lms_urlmd5=>$bindings->[$i]{lms_urlmd5}};
        }
        push @wire_candidates,$map->($_,undef) for @$candidates;
        $feature_q->finish;
        $bliss->do('ROLLBACK'); $bliss->disconnect;
        $side->do('ROLLBACK'); $side->disconnect;
        $lease->resource; # verify ordinary drift before handing off
        my $data = JSON::PP->new->canonical->utf8->encode({
            schema=>'essentia-exact-track-keys-v1',schema_version=>1,job_id=>$job,tracks=>\@rows
        });
        die 'identity artifact exceeds generation bound' if length($data)>4*1024*1024;
        my $path = File::Spec->catfile($private,'exact-keys-v1');
        sysopen(my $fh,$path,O_WRONLY|O_CREAT|O_EXCL,0600) or die 'artifact creation failed';
        binmode($fh,':raw') or die 'artifact binary mode failed';
        print {$fh} $data or die 'artifact write failed';
        close $fh or die 'artifact close failed';
        chmod 0400,$path or die 'artifact seal failed';
        $bundle = {
            spi_version=>3,job_id=>$job,private_directory=>$private,
            lease=>$lease,resources=>[$resource],
            artifacts=>[{kind=>'essentia-exact-track-keys-v1',path=>$path,sha256=>sha256_hex($data)}],
            anchors=>\@wire_anchors,candidates=>\@wire_candidates,
            context=>{scope=>'global',context_track_ids=>[map { $_->{anchor_id} } @wire_anchors]},
            selected_channels=>\@selection,
            options=>{%options,experimental_guidance_opt_in=>JSON::PP::true,
                experimental_preview_opt_in=>$preview?JSON::PP::true:JSON::PP::false,
                large_snapshot_opt_in=>JSON::PP::true,verified_head_coverage_opt_in=>JSON::PP::true},
            audit=>{requested_tracks=>scalar(@$anchors)+scalar(@$candidates),
                mapped_tracks=>scalar(@rows),head_coverage=>\%coverage,
                source_bytes_verified=>JSON::PP::false,catalog_generation_verified=>JSON::PP::false},
        };
        1;
    };
    unless ($ok) {
        $lease->release_after_reap(readers_reaped=>1);
        remove_tree($private);
        die 'generation job preparation refused';
    }
    return $bundle;
}

# Bind an explicitly prepared offline bundle to the canonical v3 host hook.
# This is NOT a normal discovery factory. The owner must use persistent
# private storage (no temporary-directory cleanup on restart), and must
# not retire published generations or orphan jobs on the basis of lock
# availability alone. Neither directory has automatic cleanup.
# No lifecycle state is inferred locally from timers or process exit.
sub register_host_lease {
    my ($bundle,$context) = @_;
    die 'canonical resource lease hook required' unless ref($context) eq 'HASH'
        && ref($context->{register_resource_lease_v1}) eq 'CODE';
    die 'invalid or already registered generation job' unless ref($bundle) eq 'HASH'
        && $bundle->{lease} && $bundle->{private_directory}
        && !$bundle->{host_lease_registration_attempted}
        && ref($bundle->{resources}) eq 'ARRAY' && @{$bundle->{resources}} == 1
        && ref($bundle->{artifacts}) eq 'ARRAY' && @{$bundle->{artifacts}} == 1;
    my $json = JSON::PP->new->canonical->utf8;
    my $resources = $bundle->{resources};
    my $artifacts = $bundle->{artifacts};
    die 'generation resource descriptor drift' unless
        $json->encode($resources->[0]) eq $json->encode($bundle->{lease}->resource);
    my $dir = $bundle->{private_directory};
    die 'private job directory unavailable' unless -d $dir && !-l $dir
        && defined(abs_path($dir)) && abs_path($dir) eq $dir;
    my $artifact = $artifacts->[0];
    die 'invalid private identity artifact' unless ref($artifact) eq 'HASH'
        && ($artifact->{kind} || '') eq 'essentia-exact-track-keys-v1'
        && defined($artifact->{path}) && !ref($artifact->{path})
        && $artifact->{path} =~ /\A\Q$dir\E\/exact-keys-[A-Za-z0-9_]+\z/
        && -f $artifact->{path} && !-l $artifact->{path}
        && defined(abs_path($artifact->{path})) && abs_path($artifact->{path}) eq $artifact->{path}
        && defined($artifact->{sha256}) && !ref($artifact->{sha256})
        && $artifact->{sha256} =~ /\A[a-f0-9]{64}\z/;
    # Snapshot descriptor values are independent of later caller mutations.
    my $registered_resources = $json->decode($json->encode($resources));
    my $registered_artifacts = $json->decode($json->encode($artifacts));
    $bundle->{host_lease_registration_attempted} = 1;
    my $released = 0;
    my $release = sub {
        return 1 if $released;
        release_after_reap($bundle,readers_reaped=>1);
        $released = 1;
        return 1;
    };
    # Once the callback is entered, failure may be ambiguous. Retain all
    # resources; do not pretend that registration failure proves no reader.
    my $accepted = $context->{register_resource_lease_v1}->({
        durable=>1, guard=>$bundle, resources=>$registered_resources,
        artifacts=>$registered_artifacts, release=>$release,
    });
    die 'resource lease registration refused' unless $accepted;
    return 1;
}

# Caller must retain bundle while child lives; no implicit destruction or
# generation deletion. Only this job's private artifact directory is removed.
sub release_after_reap {
    my ($bundle,%arg)=@_;
    die 'native readers must have been reaped' unless defined($arg{readers_reaped})
        && !ref($arg{readers_reaped}) && "$arg{readers_reaped}" eq '1';
    die 'invalid generation job' unless ref($bundle) eq 'HASH' && $bundle->{lease}
        && $bundle->{private_directory};
    # Cleanup failure must throw: the canonical registry retains the lease
    # when its release callback fails. Do not silently report successful
    # release after a partial removal. A retry can remove the remainder.
    my $errors;
    remove_tree($bundle->{private_directory},{error=>\$errors});
    die 'private job cleanup failed' if ($errors && @$errors)
        || -e $bundle->{private_directory} || -l $bundle->{private_directory};
    $bundle->{lease}->release_after_reap(readers_reaped=>1);
    delete $bundle->{lease};
    return 1;
}

1;
