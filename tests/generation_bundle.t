use strict;
use warnings;
use Digest::SHA qw(sha256_hex);
use File::Spec;
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP qw(encode_json decode_json);
use Test::More;
BEGIN { eval { require DBI; require DBD::SQLite; 1 } or plan skip_all=>'SQLite Perl driver required'; }
use lib "$FindBin::Bin/..";
require 'EssentiaGuidance/FeatureGeneration.pm';
require 'EssentiaGuidance/V3GenerationBundle.pm';
require 'EssentiaGuidance/Provider.pm';
{
    package GenerationTrack;
    sub new { bless {url=>$_[1],path=>$_[2],md5=>$_[3]},$_[0] }
    sub url { $_[0]{url} }
    sub path { $_[0]{path} }
    sub urlmd5 { $_[0]{md5} }
}
sub db { DBI->connect("dbi:SQLite:dbname=$_[0]",'','',{RaiseError=>1,PrintError=>0,AutoCommit=>1}) }
my $dir=tempdir(CLEANUP=>1);
my $root=File::Spec->catdir($dir,'music'); mkdir $root or die $!;
my $source=File::Spec->catfile($dir,'source.sqlite');
my $bliss_file=File::Spec->catfile($dir,'bliss.sqlite');
my $side=db($source);
my $bliss=db($bliss_file);
$bliss->do('CREATE TABLE TracksV2(File TEXT, Ignore INTEGER)');
$side->do('PRAGMA user_version=3');
$side->do('CREATE TABLE feature_models(model_key TEXT PRIMARY KEY, preprocessing_version TEXT, aggregation TEXT, classes_json TEXT, validated_against_essentia INTEGER)');
$side->do('CREATE TABLE feature_tracks(track_file TEXT, model_id TEXT, capability TEXT, audio_sha256 TEXT, model_key TEXT, scores_f32_le BLOB, PRIMARY KEY(track_file,model_id))');
$side->do('CREATE TABLE feature_track_state(track_file TEXT, model_id TEXT, file_size INTEGER, model_key TEXT, PRIMARY KEY(track_file,model_id))');
for my $model ('genre','moodtheme') {
    my $n=$model eq 'genre'?87:56;
    $side->do('INSERT INTO feature_models VALUES(?,?,?,?,0)',undef,$model.'-pin','pre','mean',encode_json([map {"label$_"} 1..$n]));
}
my @tracks;
for my $i (0..525) {
    my $key="track-$i.flac";
    my $file=File::Spec->catfile($root,$key);
    open my $f,'>:raw',$file or die $!; print {$f} 'audio'; close $f;
    push @tracks,GenerationTrack->new("file:///host/$key",$file,sprintf('%032x',$i+1));
    $bliss->do('INSERT INTO TracksV2 VALUES(?,0)',undef,$key);
    next if $i==1 || $i>3;
    for my $model ('genre','moodtheme') {
        my $n=$model eq 'genre'?87:56;
        my $insert=$side->prepare('INSERT INTO feature_tracks VALUES(?,?,?,?,?,?)');
        $insert->bind_param(1,$key); $insert->bind_param(2,$model);
        $insert->bind_param(3,$model eq 'genre'?'genre':'mood_theme');
        $insert->bind_param(4,sha256_hex('audio')); $insert->bind_param(5,$model.'-pin');
        $insert->bind_param(6,pack('f<*',map { $_/100 } 0..$n-1),DBI::SQL_BLOB());
        $insert->execute; $insert->finish;
        # Candidate 2 has a real but stale Mood row; must not emit Mood.
        $side->do('INSERT INTO feature_track_state VALUES(?,?,?,?)',undef,$key,$model,
            $i==2 && $model eq 'moodtheme'?6:5,$model.'-pin');
    }
}
$side->do('CREATE TABLE padding(payload BLOB)');
$side->do('INSERT INTO padding VALUES(zeroblob(5242880))');
$side->disconnect; $bliss->disconnect;
ok(!eval { Plugins::EssentiaGuidance::FeatureGeneration::publish_generation(source_db=>$source,directory=>$dir);1 },'offline publication opt-in');
my $gen=Plugins::EssentiaGuidance::FeatureGeneration::publish_generation(source_db=>$source,directory=>$dir,offline_import=>1);
my %args=(research_only=>1,experimental_guidance_opt_in=>1,experimental_preview_opt_in=>1,
    directory=>$dir,generation_directory=>$gen,bliss_db=>$bliss_file,media_dirs=>[$root],
    anchors=>[@tracks[0,1]],host_anchors=>[map {{anchor_id=>'seed-'.($_+1),candidate_id=>$tracks[$_]->url,lms_urlmd5=>$tracks[$_]->urlmd5}} 0..1],
    candidates=>[@tracks[2..525]],job_id=>'generation-test',
    genre_model_key=>'genre-pin',moodtheme_model_key=>'moodtheme-pin',
    selected_channels=>[map {{channel=>$_,policy=>'bounded_influence',weight=>0.2}} qw(essentia_genre essentia_mood)]);
my $build=sub { Plugins::EssentiaGuidance::V3GenerationBundle::assemble_pilot_bundle(%args,@_) };
my $b=$build->();
is(scalar(@{$b->{candidates}}),524,'all host-admitted candidates preserved');
is(scalar(@{$b->{anchors}}),2,'all verified anchors preserved even if missing features');
is($b->{audit}{mapped_tracks},526,'beyond old identity cap');
is_deeply($b->{audit}{head_coverage},{genre=>3,moodtheme=>2},'per-head verified coverage');
ok(-s $b->{resources}[0]{path}>4*1024*1024,'real larger immutable SQLite');
ok(!$b->{audit}{source_bytes_verified},'not audio byte attestation');
my $other=$build->(job_id=>'another-job');
is_deeply($other->{resources},$b->{resources},'same full generation reused');
isnt($other->{artifacts}[0]{path},$b->{artifacts}[0]{path},'private job-specific artifacts');
my $doc=do {open my $f,'<:raw',$b->{artifacts}[0]{path} or die $!;local $/;decode_json(<$f>)};
is_deeply($doc->{tracks}[1]{allowed_models},[],'unanalysed anchor is explicitly unavailable');
is_deeply($doc->{tracks}[2]{allowed_models},['genre'],'stale mood row explicitly denied');
is_deeply($doc->{tracks}[4]{allowed_models},[],'unanalysed candidate neutral');
ok(!eval {$build->(host_anchors=>[{%{$args{host_anchors}[0]},lms_urlmd5=>'f'x32},$args{host_anchors}[1]]);1},'forged route refused');
ok(!eval {Plugins::EssentiaGuidance::V3GenerationBundle::release_after_reap($b);1},'explicit child reap required');
ok(!Plugins::EssentiaGuidance::Provider::guidance_provider_status_v1()->{available},'normal factory remains unavailable');
my $native=$ENV{ESSENTIA_NATIVE_SPI_V3_GENERATION_BIN}||'';
SKIP: {
    skip 'native generation fixture not configured',8 unless $native && -x $native;
    require IPC::Open3; require Symbol;
    my @requests=(
        {type=>'describe',spi_version=>3,protocol=>'bliss-guidance-jsonl-v3',supported_scopes=>['global'],supported_host_policies=>['bounded_influence'],preparation_capabilities=>[]},
        {type=>'prepare',spi_version=>3,map {$_=>$b->{$_}} qw(job_id options artifacts resources anchors selected_channels)},
        {type=>'score',spi_version=>3,request_id=>'batch',context=>$b->{context},candidates=>[@{$b->{candidates}}[0..199]]},
        {type=>'score',spi_version=>3,request_id=>'singleton',context=>$b->{context},candidates=>[$b->{candidates}[0]]},
        {type=>'close',spi_version=>3});
    my $err=Symbol::gensym(); my ($in,$out);
    my $pid=IPC::Open3::open3($in,$out,$err,$native);
    print {$in} encode_json($_)."\n" or die $! for @requests;
    close $in; my @lines=<$out>; my $stderr=do {local $/;<$err>};
    close $out; close $err; waitpid($pid,0); my $exit=$?>>8;
    my @reply=map {decode_json($_)} @lines;
    is($exit,0,'native process exited'); is($stderr,'','no private error output');
    is($reply[1]{type},'prepared','full generation accepted');
    is(scalar(@{$reply[2]{signals}}),3,'only verified heads emitted');
    my @first=grep {$_->{candidate_id} eq $b->{candidates}[0]{candidate_id}} @{$reply[2]{signals}};
    is_deeply([map {$_->{channel}} @first],['essentia_genre'],'stale present Mood withheld');
    is($first[0]{confidence},0.5,'missing anchor reduces confidence');
    is_deeply($reply[3]{signals},\@first,'batch independent');
    is($reply[4]{type},'closed','child closed');
}
my $artifact_path=$b->{artifacts}[0]{path};
Plugins::EssentiaGuidance::V3GenerationBundle::release_after_reap($b,readers_reaped=>1);
ok(!-e $artifact_path,'job-only artifact removed');
ok(-f $other->{resources}[0]{path},'other session retains generation');
Plugins::EssentiaGuidance::V3GenerationBundle::release_after_reap($other,readers_reaped=>1);
ok(-d $gen,'published generation persists across jobs');
# Actual upstream resource registry, not a local imitation.
SKIP: {
    my $host = $ENV{ESSENTIA_V3_LEASE_HOST_SRC} || '';
    skip 'canonical v3 resource registry not configured', 18 unless $host;
    require "$host/Plugins/BlissGuidance/ResourceLease.pm";
    my $registry = Plugins::BlissGuidance::ResourceLease->new;
    my $job = $build->(job_id=>'canonical-lease');
    my $path = $job->{artifacts}[0]{path};
    my $dbpath = $job->{resources}[0]{path};
    ok(!eval { Plugins::EssentiaGuidance::V3GenerationBundle::register_host_lease($job,{});1 },
        'missing canonical hook refused');
    ok(Plugins::EssentiaGuidance::V3GenerationBundle::register_host_lease($job,{
        register_resource_lease_v1=>sub {
            $registry->hold('canonical-lease',$_[0],$job->{resources},$job->{artifacts})
        },
    }), 'actual host registry accepts persistent bundle');
    ok($registry->matches('canonical-lease',$job->{resources},$job->{artifacts}),
        'canonical launch verifies exact descriptors');
    my @changed = map {+{%$_,consistency=>{kind=>'snapshot',generation=>'sha256:'.('0'x64)}}} @{$job->{resources}};
    ok(!$registry->matches('canonical-lease',\@changed,$job->{artifacts}), 'changed descriptor rejected');
    ok(!eval {Plugins::EssentiaGuidance::V3GenerationBundle::register_host_lease($job,{
        register_resource_lease_v1=>sub {1}});1},'duplicate registration refused');
    ok(!$registry->settle('canonical-lease',undef),'missing lifecycle retains lease');
    ok(!$registry->settle('canonical-lease','unconfirmed'),'uncertain lifecycle retains lease');
    undef $job;
    ok(-f $path && -f $dbpath,'registry retains job after caller drops reference');
    ok($registry->settle('canonical-lease','reaped'),'confirmed reader reap releases job');
    ok(!-e $path && -f $dbpath,'only job artifact removed');
    ok(!$registry->settle('canonical-lease','reaped'),'duplicate reap cannot release again');
    my $never_started = $build->(job_id=>'never-started');
    my $never_path = $never_started->{artifacts}[0]{path};
    ok(Plugins::EssentiaGuidance::V3GenerationBundle::register_host_lease($never_started,{
        register_resource_lease_v1=>sub {
            $registry->hold('never-started',$_[0],$never_started->{resources},$never_started->{artifacts})
        },
    }),'second job registered');
    ok($registry->settle('never-started','not_started'),'confirmed nonstart releases');
    ok(!-e $never_path && -f $dbpath,'generation persists after nonstart');
    my $unknown = $build->(job_id=>'lost-host');
    my $unknown_path = $unknown->{artifacts}[0]{path};
    ok(Plugins::EssentiaGuidance::V3GenerationBundle::register_host_lease($unknown,{
        register_resource_lease_v1=>sub {
            $registry->hold('lost-host',$_[0],$unknown->{resources},$unknown->{artifacts})
        },
    }),'unsettled job registered');
    undef $unknown;
    undef $registry;
    ok(-f $unknown_path && -f $dbpath,'dropping entire in-memory host registry does not delete resources');
    my $refused = $build->(job_id=>'registration-refused');
    my $refused_path = $refused->{artifacts}[0]{path};
    ok(!eval {Plugins::EssentiaGuidance::V3GenerationBundle::register_host_lease($refused,{
        register_resource_lease_v1=>sub {die 'ambiguous callback failure'}});1},'registration failure propagates');
    ok(-f $refused_path && -f $dbpath,'ambiguous registration failure retains resources');
    # All orphan files here are synthetic and the fixture owner confirms
    # no native reader was started. Test workspace cleanup is then safe.
}
# Cross-repository bounded active research gate. Uses actual Lab adapter,
# actual vendored discovery/registry and actual native mixer guidance::score.
# Only the plugin-manager bootstrap and synchronous HTTP substitute are test glue.
if ($ENV{ESSENTIA_LAB_V3_SRC} && $ENV{ESSENTIA_CANONICAL_MIXER_DRIVER}) {
    require IPC::Open3;
    require Symbol;
    my $lab = $ENV{ESSENTIA_LAB_V3_SRC};
    require "$lab/BlissMixerLab/GuidanceProviderAdapter.pm";
    {
        package Slim::Utils::PluginManager;
        sub enabledPlugins { return ('Plugins::EssentiaGuidance::Plugin') }
    }
    $INC{'Slim/Utils/PluginManager.pm'} = __FILE__;
    {
        package Slim::Plugin::Base;
        sub initPlugin { 1 }
    }
    $INC{'Slim/Plugin/Base.pm'} = __FILE__;
    $INC{'Plugins/EssentiaGuidance/Provider.pm'} = $INC{'EssentiaGuidance/Provider.pm'};
    require 'EssentiaGuidance/Plugin.pm';
    require "$lab/BlissMixerLab/Plugins/BlissGuidance/Discovery.pm";
    my $adapter = 'Plugins::BlissMixerLab::GuidanceProviderAdapter';
    my $discovery = 'Plugins::BlissGuidance::Discovery';
    my $generation_path = File::Spec->catfile($gen,'features.sqlite');
    my $generation_digest = sub {
        open my $fh,'<:raw',$generation_path or die $!;
        my $digest = Digest::SHA->new(256)->addfile($fh)->hexdigest;
        close $fh; return 'sha256:'.$digest;
    };
    my $digest = $generation_digest->();
    my $native_path = $ENV{ESSENTIA_NATIVE_SPI_V3_GENERATION_BIN};
    my $local = {research_only=>1,experimental_guidance_opt_in=>1,
        experimental_preview_opt_in=>1,persistent_storage_confirmed=>1,root_witness_confirmed=>1,
        directory=>$dir,generation_directory=>$gen,music_root=>$root,bliss_db=>$bliss_file,
        program=>$native_path,expected_generation=>$digest,timeout_ms=>1500,
        genre_model_key=>'genre-pin',moodtheme_model_key=>'moodtheme-pin'};
    ok(Plugins::EssentiaGuidance::Provider::configure_research_v3($local),
        'explicit owner research configuration enables factory');
    my $discovered = $discovery->can('discover')->();
    my ($entry) = @{$discovered->{providers}};
    ok($entry->{available}, 'actual generic discovery accepts research v3 descriptor');
    my @seeds = @tracks[0,1];
    my @candidates = @tracks[2,3,4];
    my $selected = $args{selected_channels};
    my $resolved = {valid=>1,enabled=>1,effective=>{genre_influence=>20,mood_influence=>20}};
    my $job = $adapter->can('build_job_context')->(\@seeds,\@candidates,$selected,{strict=>1});
    my $registry = Plugins::BlissGuidance::ResourceLease->new;
    my ($lease,$result,$artifact,$config,$wire);
    my $run = sub {
        my ($request) = @_;
        my $err = Symbol::gensym(); my ($in,$out);
        my $pid = IPC::Open3::open3($in,$out,$err,$ENV{ESSENTIA_CANONICAL_MIXER_DRIVER});
        print {$in} encode_json($request); close $in;
        my $raw=do {local $/;<$out>}; my $diagnostic=do {local $/;<$err>};
        close $out; close $err; waitpid($pid,0);
        die 'native mixer driver failed' if $? || length($diagnostic || '');
        return decode_json($raw);
    };
    my $bad = $adapter->can('provider_job_context')->($job,$selected);
    $bad->{candidate_tracks}[0]{lms_urlmd5} = 'f'x32;
    ok(!eval {$discovery->can('native_spi_config')->($entry,$resolved->{effective},
        {%$bad,register_resource_lease_v1=>sub {die 'must not register'}});1},'forged frozen binding refused');
    my $changed = $adapter->can('provider_job_context')->($job,$selected);
    {
        local $candidates[0]{md5} = 'e'x32;
        ok(!eval {$discovery->can('native_spi_config')->($entry,$resolved->{effective},
            {%$changed,register_resource_lease_v1=>sub {die 'must not register'}});1},'live track identity drift refused');
    }
    my $wrong_pin = Plugins::EssentiaGuidance::V3HostFactory->new({
        %$local,expected_generation=>'sha256:'.('0'x64)});
    ok(!eval {$wrong_pin->native_config($resolved->{effective},{
        %{$adapter->can('provider_job_context')->($job,$selected)},
        register_resource_lease_v1=>sub {die 'must not register'}});1},'local generation pin mismatch refused');
    my $large = $adapter->can('build_job_context')->(\@seeds,[@tracks[2..202]],$selected,{strict=>1});
    ok(!eval {$discovery->can('native_spi_config')->($entry,$resolved->{effective},
        {%$large,register_resource_lease_v1=>sub {die 'must not register'}});1},'overlarge single score cohort refused without truncation');
    $adapter->can('score_from_provider_async')->(\@seeds,\@candidates,$entry,$resolved,{
        job_context=>$job,selected_channels=>$selected,
        trusted_context=>{register_resource_lease_v1=>sub {$lease=shift;1}},
        native_config=>sub {
            $config=$discovery->can('native_spi_config')->(@_);
            die 'canonical lease not admitted' unless $registry->hold($job->{job_id},$lease,
                $config->{resources_v3},$config->{artifacts});
            $artifact=$config->{artifacts}[0]{path};
            return $config;
        },
        score_batch_async=>sub {
            my ($cfg,$request,$complete)=@_;
            $wire=$request;
            ok($registry->matches($job->{job_id},$cfg->{resources_v3},$cfg->{artifacts}),
                'real registry matches factory resources at launch');
            is($request->{job_id},$job->{job_id},'frozen job identity preserved');
            is_deeply($request->{candidates},$job->{candidates},'unchanged native candidate cohort');
            is_deeply($request->{anchors},$job->{anchors},'unchanged native anchor identities');
            is($cfg->{resources_v3}[0]{consistency}{generation},$digest,'generation digest in host config');
            ok(-f $artifact && -f $generation_path,'resources present before actual native reader');
            my $envelope = {%$request,request_version=>'guidance_host_request_v1',
                deadline_ms=>$cfg->{timeout_ms},policy=>{selected_channels=>$selected},
                provider=>{provider_id=>$cfg->{id},map {$_=>$cfg->{$_}}
                    qw(program argv options resources resources_v3 artifacts)}};
            my $reply=$run->($envelope);
            ok($reply->{valid},'actual mixer scores actual Essentia provider');
            is($reply->{reader_lifecycle_v1},'reaped','actual mixer confirms reader reap');
            is(scalar(@{$reply->{v3_signals}}),3,'stale/missing heads abstain; expected signals survive');
            for my $signal (@{$reply->{v3_signals}}) {
                is($signal->{confidence},0.5,'missing anchor reduces confidence');
                cmp_ok(abs($signal->{score}-1),'<',1e-10,'independently expected identical profile score');
            }
            ok(-f $artifact,'lease retained until host processes lifecycle evidence');
            ok(!$registry->settle($job->{job_id},undef),'missing proof still retains');
            ok($registry->settle($job->{job_id},$reply->{reader_lifecycle_v1}),'canonical registry settles actual lifecycle');
            ok(!-e $artifact && -f $generation_path,'confirmed reap removes only private artifact');
            $complete->($reply);
        },
    },sub {$result=shift});
    ok($result && $result->{valid},'actual Lab adapter delivers valid native result');
    is($generation_digest->(),$digest,'immutable generation bytes unchanged across full composed gate');
}
done_testing();
