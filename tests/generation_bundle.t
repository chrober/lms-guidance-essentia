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
# Full pinned analyser v3 DDL, including real provenance/retirement tables.
my $ddl=do {open my $f,'<:raw',"$FindBin::Bin/fixtures/compact-analyser-v3-schema.sql" or die $!;local $/;<$f>};
$ddl =~ s/^--[^\n]*\n//mg;
$side->do($_) for grep {/\S/} split /;/,$ddl;
for my $model ('genre','moodtheme') {
    my $n=$model eq 'genre'?87:56;
    $side->do('INSERT INTO feature_models(model_key,embedding_model,classification_model,models_sha256_json,preprocessing_version,aggregation,classes_json,validated_against_essentia) VALUES(?,?,?,?,?,?,?,0)',undef,$model.'-pin','embedding','classification','{}','pre','mean',encode_json([map {"label$_"} 1..$n]));
}
my @tracks;
for my $i (0..525) {
    my $key="track-$i.flac";
    my $file=File::Spec->catfile($root,$key);
    open my $f,'>:raw',$file or die $!; print {$f} 'audio'; close $f;
    push @tracks,GenerationTrack->new("file:///host/$key",$file,sprintf('%032x',$i+1));
    $bliss->do('INSERT INTO TracksV2 VALUES(?,0)',undef,$key);
    next if $i==1 || ($i>4 && $i!=202 && $i!=402);
    for my $model ('genre','moodtheme') {
        my $n=$model eq 'genre'?87:56;
        my $insert=$side->prepare('INSERT INTO feature_tracks(track_file,model_id,capability,audio_sha256,model_key,scores_f32_le,patches_analyzed) VALUES(?,?,?,?,?,?,1)');
        $insert->bind_param(1,$key); $insert->bind_param(2,$model);
        $insert->bind_param(3,$model eq 'genre'?'genre':'mood_theme');
        $insert->bind_param(4,sha256_hex($i==4 && $model eq 'moodtheme'?'conflicting':'audio')); $insert->bind_param(5,$model.'-pin');
        $insert->bind_param(6,pack('f<*',map { $_/100 } 0..$n-1),DBI::SQL_BLOB());
        $insert->execute; $insert->finish;
        # Candidate 2 has a real but stale Mood row; must not emit Mood.
        $side->do('INSERT INTO feature_track_state(track_file,model_id,file_size,model_key,modified_ns) VALUES(?,?,?,?,123)',undef,$key,$model,
            $i==2 && $model eq 'moodtheme'?6:5,$model.'-pin');
    }
}
$side->do('INSERT INTO feature_models(model_key,embedding_model,classification_model,models_sha256_json,preprocessing_version,aggregation,classes_json,validated_against_essentia) VALUES(?,?,?,?,?,?,?,0)',undef,'retired-pin','embedding','classification','{}','old','mean','[]');
$side->do("INSERT INTO analysis_runs(run_id,analyser_version,settings_json,model_keys_json) VALUES(1,'fixture','{}','{}')");
# Real analyser history table, padded private synthetic JSON to exercise large
# full-copy path; retired Track 5 must not become an active candidate.
$side->do("INSERT INTO analysis_attempts(attempt_id,run_id,track_file,outcome,diagnostics_json) VALUES(1,1,'track-5.flac','analysis_failed',?)",
    undef,'{"padding":"'.('x'x5242880).'"}');
my $retired=$side->prepare("INSERT INTO feature_retired_tracks(track_file,model_id,model_key,capability,audio_sha256,scores_f32_le,patches_analyzed,analyzed_at,retired_by_attempt_id,reason) VALUES('track-5.flac','genre','retired-pin','genre',?,?,1,'2026-01-01',1,'source_hash_changed')");
$retired->bind_param(1,sha256_hex('retired'));
$retired->bind_param(2,pack('f<*',map {$_/100} 0..86),DBI::SQL_BLOB());
$retired->execute; $retired->finish;
$side->disconnect; $bliss->disconnect;
ok(!eval { Plugins::EssentiaGuidance::FeatureGeneration::publish_generation(source_db=>$source,directory=>$dir);1 },'offline publication opt-in');
my $gen=Plugins::EssentiaGuidance::FeatureGeneration::publish_generation(source_db=>$source,directory=>$dir,offline_import=>1);

# Independent compact fixture matching the qualified workstation exporter.
# No source/projection report is used as evidence by publication.
sub file_generation {
    open my $fh,'<:raw',$_[0] or die $!;
    my $sha=Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh or die $!;
    return 'sha256:'.$sha;
}
sub make_projection {
    my ($dest)=@_;
    my $db=db($dest);
    $db->do('PRAGMA user_version=3');
    $db->do('CREATE TABLE feature_models(model_key TEXT,preprocessing_version TEXT,aggregation TEXT,classes_json TEXT,validated_against_essentia INTEGER,PRIMARY KEY(model_key)) WITHOUT ROWID');
    $db->do('CREATE TABLE feature_tracks(track_file TEXT,model_id TEXT,capability TEXT,model_key TEXT,audio_sha256 TEXT,scores_f32_le BLOB,PRIMARY KEY(track_file,model_id)) WITHOUT ROWID');
    $db->do('CREATE TABLE feature_track_state(track_file TEXT,model_id TEXT,model_key TEXT,file_size INTEGER,PRIMARY KEY(track_file,model_id)) WITHOUT ROWID');
    $db->do('ATTACH DATABASE ? AS original',undef,$source);
    $db->do('INSERT INTO feature_models SELECT model_key,preprocessing_version,aggregation,classes_json,validated_against_essentia FROM original.feature_models');
    $db->do('INSERT INTO feature_tracks SELECT track_file,model_id,capability,model_key,audio_sha256,scores_f32_le FROM original.feature_tracks');
    $db->do('INSERT INTO feature_track_state SELECT track_file,model_id,model_key,file_size FROM original.feature_track_state');
    $db->disconnect;
}
my $projection=File::Spec->catfile($dir,'projection.sqlite');
make_projection($projection);
my $source_sha=file_generation($source);
my $projection_sha=file_generation($projection);
my %compact_args=(source_db=>$source,projection_db=>$projection,directory=>$dir,
    offline_import=>1,research_only=>1,closed_snapshots_confirmed=>1,
    expected_source_generation=>$source_sha,expected_projection_generation=>$projection_sha);
my $publish_compact=sub { Plugins::EssentiaGuidance::FeatureGeneration::publish_compact_generation(%compact_args,@_) };
for my $flag (qw(offline_import research_only closed_snapshots_confirmed)) {
    ok(!eval {$publish_compact->($flag=>0);1},"compact publication refuses missing $flag");
}
ok(!eval {$publish_compact->(expected_source_generation=>'sha256:'.('0'x64));1},'wrong source digest refused');
ok(!eval {$publish_compact->(expected_projection_generation=>'sha256:'.('0'x64));1},'wrong projection digest refused');
# Independently rehash deliberately malformed projections: a correct hash
# of wrong data cannot substitute for consumer row/type/schema parity.
for my $case (
    ['changed-blob',"UPDATE feature_tracks SET scores_f32_le=zeroblob(length(scores_f32_le)) WHERE track_file='track-0.flac' AND model_id='genre'"],
    ['missing-row',"DELETE FROM feature_track_state WHERE track_file='track-0.flac' AND model_id='genre'"],
    ['extra-row',"INSERT INTO feature_track_state VALUES('extra.flac','genre','genre-pin',5)"],
    ['wrong-type',"UPDATE feature_track_state SET file_size=CAST(file_size AS BLOB) WHERE track_file='track-0.flac' AND model_id='genre'"],
    ['changed-retired-model',"UPDATE feature_models SET aggregation='wrong' WHERE model_key='retired-pin'"],
    ['unexpected-schema',"CREATE VIEW extra_view AS SELECT * FROM feature_tracks"],
) {
    my ($name,$sql)=@$case;
    my $bad=File::Spec->catfile($dir,"$name.sqlite");
    make_projection($bad);
    my $db=db($bad); $db->do($sql); $db->disconnect;
    my @before=glob("$dir/essentia-generation-*");
    ok(!eval {$publish_compact->(projection_db=>$bad,expected_projection_generation=>file_generation($bad));1},
        "independent verifier refuses $name");
    my @after=glob("$dir/essentia-generation-*");
    is_deeply([sort @after],[sort @before],"failed $name import leaves no generation");
}
for my $input ($source,$projection) {
    open my $wal,'>:raw',"$input-wal" or die $!; close $wal;
    ok(!eval {$publish_compact->();1},'companion refuses compact publication');
    unlink "$input-wal" or die $!;
}
my $old_lease=Plugins::EssentiaGuidance::FeatureGeneration::acquire($gen);
# A full source with different affinity/collation can compare equal by
# BINARY row bytes but must not be admitted for native SQL semantics.
require File::Copy;
for my $case (['wrong-affinity','BLOB'],['wrong-collation','TEXT COLLATE NOCASE']) {
    my ($name,$type)=@$case;
    my $bad_source=File::Spec->catfile($dir,"$name-source.sqlite");
    File::Copy::copy($source,$bad_source) or die $!;
    my $db=db($bad_source);
    $db->do('ALTER TABLE feature_models RENAME TO old_models');
    $db->do("CREATE TABLE feature_models(model_key $type PRIMARY KEY,preprocessing_version TEXT,aggregation TEXT,classes_json TEXT,validated_against_essentia INTEGER)");
    $db->do('INSERT INTO feature_models SELECT model_key,preprocessing_version,aggregation,classes_json,validated_against_essentia FROM old_models');
    $db->do('DROP TABLE old_models'); $db->disconnect;
    ok(!eval {$publish_compact->(source_db=>$bad_source,expected_source_generation=>file_generation($bad_source));1},
        "source $name refused despite equal logical rows");
}
my $compact_gen=$publish_compact->();
my $compact_lease=Plugins::EssentiaGuidance::FeatureGeneration::acquire($compact_gen);
my $compact_meta=$compact_lease->publication_metadata;
is($compact_meta->{schema},'essentia-owned-compact-generation-v1','explicit compact manifest');
is($compact_meta->{source_generation},$source_sha,'source provenance retained separately');
is($compact_meta->{generation},$projection_sha,'actual projection bytes are generation identity');
is_deeply($compact_meta->{rows_verified},{feature_models=>3,feature_tracks=>12,feature_track_state=>12},
    'all consumer rows verified including stale, missing and conflicting heads');
is($compact_lease->resource->{consistency}{generation},$projection_sha,'canonical snapshot digest is projection');
is($old_lease->resource->{consistency}{generation},$source_sha,'old full generation remains leased across publication');
$compact_meta->{source_generation}='mutated';
is($compact_lease->publication_metadata->{source_generation},$source_sha,'audit metadata is an independent copy');
ok(!eval {$compact_lease->release_after_reap();1},'compact lease requires reap proof');
$compact_lease->release_after_reap(readers_reaped=>1);
$old_lease->release_after_reap(readers_reaped=>1);
is(file_generation($source),$source_sha,'original source unchanged');
is(file_generation($projection),$projection_sha,'input projection unchanged');
# Reject broken metadata at acquire, never silently downgrade to v1.
my $manifest=File::Spec->catfile($compact_gen,'generation.json');
chmod 0600,$manifest or die $!;
open my $mf,'<:raw',$manifest or die $!; my $manifest_bytes=do {local $/;<$mf>};close $mf;
my $invalid_meta=decode_json($manifest_bytes); delete $invalid_meta->{source_generation};
open $mf,'>:raw',$manifest or die $!;print {$mf} encode_json($invalid_meta);close $mf;
chmod 0400,$manifest or die $!;
ok(!eval {Plugins::EssentiaGuidance::FeatureGeneration::acquire($compact_gen);1},'incomplete compact provenance refused');
chmod 0600,$manifest or die $!;
open $mf,'>:raw',$manifest or die $!;print {$mf} $manifest_bytes;close $mf;
chmod 0400,$manifest or die $!;

# Structurally valid but altered audit provenance must not change underneath
# a held lease. A v1 label with compact fields must also be refused.
my $guarded=Plugins::EssentiaGuidance::FeatureGeneration::acquire($compact_gen);
my $changed=decode_json($manifest_bytes);
$changed->{source_generation}='sha256:'.('f'x64);
chmod 0600,$manifest or die $!;
open $mf,'>:raw',$manifest or die $!;print {$mf} encode_json($changed);close $mf;
chmod 0400,$manifest or die $!;
ok(!eval {$guarded->resource;1},'held compact manifest digest detects drift');
$guarded->release_after_reap(readers_reaped=>1);
$changed->{schema}='essentia-owned-generation-v1';
chmod 0600,$manifest or die $!;
open $mf,'>:raw',$manifest or die $!;print {$mf} encode_json($changed);close $mf;
chmod 0400,$manifest or die $!;
ok(!eval {Plugins::EssentiaGuidance::FeatureGeneration::acquire($compact_gen);1},'compact metadata cannot be relabelled v1');
chmod 0600,$manifest or die $!;
open $mf,'>:raw',$manifest or die $!;print {$mf} $manifest_bytes;close $mf;
chmod 0400,$manifest or die $!;

my %args=(research_only=>1,experimental_guidance_opt_in=>1,experimental_preview_opt_in=>1,
    directory=>$dir,generation_directory=>$gen,bliss_db=>$bliss_file,media_dirs=>[$root],
    anchors=>[@tracks[0,1]],host_anchors=>[map {{anchor_id=>'seed-'.($_+1),candidate_id=>$tracks[$_]->url,lms_urlmd5=>$tracks[$_]->urlmd5}} 0..1],
    candidates=>[@tracks[2..525]],job_id=>'generation-test',
    genre_model_key=>'genre-pin',moodtheme_model_key=>'moodtheme-pin',
    selected_channels=>[map {{channel=>$_,policy=>'bounded_influence',weight=>0.2}} qw(essentia_genre essentia_mood)]);
my $build=sub { Plugins::EssentiaGuidance::V3GenerationBundle::assemble_pilot_bundle(%args,@_) };
srand(9127);
my $expected_rng=rand();
srand(9127);
my $b=$build->();
is(rand(),$expected_rng,'generation bundle preparation does not consume selection RNG');
is(scalar(@{$b->{candidates}}),524,'all host-admitted candidates preserved');
is(scalar(@{$b->{anchors}}),2,'all verified anchors preserved even if missing features');
is($b->{audit}{mapped_tracks},526,'beyond old identity cap');
is_deeply($b->{audit}{head_coverage},{genre=>5,moodtheme=>4},'per-head verified coverage');
ok(-s $b->{resources}[0]{path}>4*1024*1024,'real larger immutable SQLite');
ok(!$b->{audit}{source_bytes_verified},'not audio byte attestation');
my $compact_bundle=$build->(generation_directory=>$compact_gen);
is_deeply($compact_bundle->{anchors},$b->{anchors},'compact bundle frozen anchors equal');
is_deeply($compact_bundle->{candidates},$b->{candidates},'compact bundle full candidate cohort equal');
is_deeply($compact_bundle->{audit},$b->{audit},'compact bundle mapping and head coverage equal');
is($compact_bundle->{artifacts}[0]{sha256},$b->{artifacts}[0]{sha256},'compact exact-key artifact byte-identical');
is($compact_bundle->{resources}[0]{consistency}{generation},$projection_sha,'compact bundle carries correct generation');
my $other=$build->(job_id=>'another-job');
is_deeply($other->{resources},$b->{resources},'same full generation reused');
isnt($other->{artifacts}[0]{path},$b->{artifacts}[0]{path},'private job-specific artifacts');
my $doc=do {open my $f,'<:raw',$b->{artifacts}[0]{path} or die $!;local $/;decode_json(<$f>)};
is_deeply($doc->{tracks}[1]{allowed_models},[],'unanalysed anchor is explicitly unavailable');
is_deeply($doc->{tracks}[2]{allowed_models},['genre'],'stale mood row explicitly denied');
is_deeply($doc->{tracks}[4]{allowed_models},[],'conflicting audio hashes abstain on both heads');
is_deeply($doc->{tracks}[5]{allowed_models},[],'retired historical vector remains unavailable');
ok(!eval {$build->(host_anchors=>[{%{$args{host_anchors}[0]},lms_urlmd5=>'f'x32},$args{host_anchors}[1]]);1},'forged route refused');
ok(!eval {Plugins::EssentiaGuidance::V3GenerationBundle::release_after_reap($b);1},'explicit child reap required');
ok(!Plugins::EssentiaGuidance::Provider::guidance_provider_status_v1()->{available},'normal factory remains unavailable');
my $native=$ENV{ESSENTIA_NATIVE_SPI_V3_GENERATION_BIN}||'';
SKIP: {
    skip 'native generation fixture not configured',12 unless $native && -x $native;
    require IPC::Open3; require Symbol;
    my @requests=(
        {type=>'describe',spi_version=>3,protocol=>'bliss-guidance-jsonl-v3',supported_scopes=>['global'],supported_host_policies=>['bounded_influence'],preparation_capabilities=>['bounded_score_batches_v1']},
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
    $requests[1]={type=>'prepare',spi_version=>3,map {$_=>$compact_bundle->{$_}} qw(job_id options artifacts resources anchors selected_channels)};
    $err=Symbol::gensym();
    $pid=IPC::Open3::open3($in,$out,$err,$native);
    print {$in} encode_json($_)."\n" or die $! for @requests;
    close $in; @lines=<$out>; $stderr=do {local $/;<$err>};
    close $out; close $err; waitpid($pid,0); $exit=$?>>8;
    my @compact_reply=map {decode_json($_)} @lines;
    is($exit,0,'compact native reader exited');
    is($stderr,'','compact native reader no private stderr');
    is($compact_reply[1]{type},'prepared','compact generation accepted');
    is_deeply([map {$_->{signals}} @compact_reply[2,3]],[map {$_->{signals}} @reply[2,3]],
        'exact decoded signal/confidence parity across full and compact native readers');
}
Plugins::EssentiaGuidance::V3GenerationBundle::release_after_reap($compact_bundle,readers_reaped=>1);
ok(-d $compact_gen,'compact generation persists after job release');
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
# Cross-repository bounded active and observation research gate. Uses actual Lab adapter,
# actual vendored discovery/registry and actual native mixer guidance::score.
# Only the plugin-manager bootstrap and synchronous HTTP substitute are test glue.
if ($ENV{ESSENTIA_LAB_V3_SRC} && $ENV{ESSENTIA_CANONICAL_MIXER_DRIVER}) {
    require IPC::Open3;
    require Symbol;
    require JSON::XS; # actual host encoding backend, not a PP-only substitute
    my $lab = $ENV{ESSENTIA_LAB_V3_SRC};
    require "$lab/BlissMixerLab/GuidanceProviderAdapter.pm";
    require "$lab/BlissMixerLab/GenericGuidanceSelection.pm";
    $INC{"Plugins/BlissMixerLab/GenericGuidanceSelection.pm"} = "$lab/BlissMixerLab/GenericGuidanceSelection.pm";
    require "$lab/BlissMixerLab/GenericGuidanceRunner.pm";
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
    my $bool_options = Plugins::EssentiaGuidance::V3HostFactory::_host_options({
        experimental_guidance_opt_in=>JSON::PP::true,
        experimental_preview_opt_in=>JSON::PP::false,
        large_snapshot_opt_in=>JSON::PP::true,
        verified_head_coverage_opt_in=>JSON::PP::true,
        genre_model_key=>'genre-pin',
    });
    my $roundtrip = decode_json(JSON::XS::encode_json($bool_options));
    is_deeply($roundtrip,{
        experimental_guidance_opt_in=>JSON::PP::true,
        experimental_preview_opt_in=>JSON::PP::false,
        large_snapshot_opt_in=>JSON::PP::true,
        verified_head_coverage_opt_in=>JSON::PP::true,
        genre_model_key=>'genre-pin',
    },'host JSON::XS encodes actual true and false options, not numeric flags');
    my $run = sub {
        my ($request) = @_;
        my $err = Symbol::gensym(); my ($in,$out);
        my $pid = IPC::Open3::open3($in,$out,$err,$ENV{ESSENTIA_CANONICAL_MIXER_DRIVER});
        print {$in} JSON::XS::encode_json($request); close $in;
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
    my $large = $adapter->can('provider_job_context')->($job,$selected);
    $large->{candidates}=[($large->{candidates}[0]) x 4096];
    $large->{candidate_tracks}=[($large->{candidate_tracks}[0]) x 4096];
    ok(!eval {$discovery->can('native_spi_config')->($entry,$resolved->{effective},
        {%$large,register_resource_lease_v1=>sub {die 'must not register'}});1},'overlarge generation identity cohort refused');
    my $observe_selection = [map {+{%$_,weight=>0}} @$selected];
    my $mixed = [ {%{$selected->[0]}}, {%{$observe_selection->[1]}} ];
    ok(!eval {$discovery->can('native_spi_config')->($entry,$resolved->{effective},{
        %{$adapter->can('provider_job_context')->($job,$mixed)},
        register_resource_lease_v1=>sub {die 'must not register'}});1},
        'mixed zero and active selection refused for pinned Lab contract');
    my $bad_active = [map {+{%$_,weight=>0.7}} @$selected];
    ok(!eval {$discovery->can('native_spi_config')->($entry,$resolved->{effective},{
        %{$adapter->can('provider_job_context')->($job,$bad_active)},
        register_resource_lease_v1=>sub {die 'must not register'}});1},
        'nonzero selection still requires exact effective control');
    my $exercise = sub {
        my ($policies,$effective,$observe,$expected_signals,$factory) = @_;
        $expected_signals //= 3;
        my $frozen = $adapter->can('build_job_context')->(\@seeds,\@candidates,$policies,{strict=>1});
        my ($registration,$reply,$result,$artifact);
        $adapter->can('score_from_provider_async')->(\@seeds,\@candidates,$entry,
            {valid=>1,enabled=>1,effective=>$effective},{
            job_context=>$frozen,selected_channels=>$policies,observe=>$observe,
            trusted_context=>{register_resource_lease_v1=>sub {$registration=shift;1}},
            native_config=>sub {
                srand(9127);
                my $expected=rand();
                srand(9127);
                my $cfg=$factory ? $factory->native_config($_[1],$_[2])
                    : $discovery->can('native_spi_config')->(@_);
                is(rand(),$expected,'actual factory leaves global Perl selection RNG unchanged');
                die 'canonical lease not admitted' unless $registry->hold($frozen->{job_id},$registration,
                    $cfg->{resources_v3},$cfg->{artifacts});
                $artifact=$cfg->{artifacts}[0]{path};
                return $cfg;
            },
            score_batch_async=>sub {
                my ($cfg,$request,$complete)=@_;
                ok($registry->matches($frozen->{job_id},$cfg->{resources_v3},$cfg->{artifacts}),
                    'real registry matches factory resources at launch');
                is($request->{job_id},$frozen->{job_id},'frozen job identity preserved');
                is_deeply($request->{candidates},$frozen->{candidates},'unchanged native candidate cohort');
                is_deeply($request->{anchors},$frozen->{anchors},'unchanged native anchor identities');
                is_deeply($cfg->{resources},[],'no legacy resource downgrade');
                is($cfg->{resources_v3}[0]{consistency}{kind},'snapshot','snapshot consistency preserved');
                is($cfg->{resources_v3}[0]{consistency}{generation},$digest,'generation digest in host config');
                ok(-f $artifact && -f $generation_path,'resources present before actual native reader');
                my $wire_selection = $observe ? delete($request->{observation_channels}) : $policies;
                is_deeply($wire_selection,$policies,'actual adapter preserves observation channel selection');
                ok(!exists($cfg->{selected_channels}),'provider never supplies host channel policy');
                # Test transport glue only; Plugin::_guidanceHostPayload is
                # exercised separately by the upstream Lab contract fixture.
                my $envelope = {%$request,request_version=>'guidance_host_request_v1',
                    deadline_ms=>$cfg->{timeout_ms},policy=>{selected_channels=>$wire_selection},
                    provider=>{provider_id=>$cfg->{id},map {$_=>$cfg->{$_}}
                        qw(program argv options resources resources_v3 artifacts)}};
                $reply=$run->($envelope);
                ok($reply->{valid},'actual mixer scores actual Essentia provider');
                is($reply->{reader_lifecycle_v1},'reaped','actual mixer confirms reader reap');
                is(scalar(@{$reply->{v3_signals}}),$expected_signals,'stale/missing heads abstain; expected signals survive');
                for my $signal (@{$reply->{v3_signals}}) {
                    is($signal->{confidence},0.5,'missing anchor reduces confidence');
                    cmp_ok(abs($signal->{score}-1),'<',1e-10,'independently expected identical profile score');
                }
                ok(-f $artifact,'lease retained until host processes lifecycle evidence');
                ok(!$registry->settle($frozen->{job_id},undef),'missing proof still retains');
                ok(!$registry->settle($frozen->{job_id},'unconfirmed'),'unconfirmed proof still retains');
                ok(-f $artifact && -f $generation_path,'both files remain during uncertain lifecycle');
                srand(7719);
                my $expected=rand();
                srand(7719);
                ok($registry->settle($frozen->{job_id},$reply->{reader_lifecycle_v1}),
                    'canonical registry settles actual lifecycle');
                is(rand(),$expected,'resource cleanup leaves selection RNG unchanged');
                ok(!-e $artifact && -f $generation_path,'confirmed reap removes only private artifact');
                $complete->($reply);
            },
        },sub {$result=shift});
        ok($result && $result->{valid},'actual Lab adapter delivers valid native result');
        return $result;
    };
    my $active_result=$exercise->($selected,$resolved->{effective},0);
    my $observe_result=$exercise->($observe_selection,{genre_influence=>0,mood_influence=>0},1);
    my $observe_override=$exercise->($observe_selection,{genre_influence=>-75,mood_influence=>90},1);
    my $signals = sub {
        my ($result)=@_;
        die 'missing real native result' unless $result && ref($result->{v3_signals}) eq 'ARRAY';
        my %by_identity;
        for my $signal (@{$result->{v3_signals}}) {
            my $key = join("\0", @$signal{qw(candidate_id channel)});
            die 'duplicate native signal' if exists $by_identity{$key};
            $by_identity{$key} = {score=>$signal->{score},confidence=>$signal->{confidence}};
        }
        return \%by_identity;
    };
    is_deeply($signals->($observe_result),$signals->($active_result),
        'zero-weight observation computes the same native scores/confidences');
    is_deeply($signals->($observe_override),$signals->($active_result),
        'zero-weight observation also overrides nonzero stored controls without changing native scores');
    my $active_context={provider=>$entry,policies=>$selected};
    my $observer_context={provider=>$entry,policies=>$observe_selection,mode=>'observe'};
    my @ids=map {$_->url} @candidates;
    my ($active_profiles,$only_profiles,$observations,$mixed_profiles,$mixed_observations);
    my $runner_score=sub {
        my ($ctx,$done)=@_;
        $done->($ctx->{mode} ? $observe_result : $active_result);
    };
    Plugins::BlissMixerLab::GenericGuidanceRunner::run([$active_context],\@ids,
        {score=>$runner_score},sub {$active_profiles=shift});
    Plugins::BlissMixerLab::GenericGuidanceRunner::run([$observer_context],\@ids,
        {score=>$runner_score},sub {($only_profiles,$observations)=@_});
    is_deeply($only_profiles,[],'actual runner returns no selection profiles for native observation');
    is(scalar(@$observations),1,'actual runner retains separate native observation');
    my @observed=map {@{$_->{contributions}}} values %{$observations->[0]{by_candidate}};
    is(scalar(@observed),3,'all validated native observations retained');
    for my $s (@observed) {
        cmp_ok($s->{score},'>',0,'observation contains actual nonzero score');
        is($s->{contribution},0,'observation contribution is exactly zero');
    }
    Plugins::BlissMixerLab::GenericGuidanceRunner::run([$active_context,$observer_context],\@ids,
        {score=>$runner_score},sub {($mixed_profiles,$mixed_observations)=@_});
    is_deeply($mixed_profiles,$active_profiles,'mixed runner keeps active selection profiles unchanged');
    is_deeply($mixed_observations,$observations,'mixed runner keeps observation separate');
    # Complete frozen job crosses two batch boundaries. Features are
    # deliberately present in each batch, so truncation cannot pass.
    @candidates=@tracks[2..402];
    my $batched_active=$exercise->($selected,$resolved->{effective},0,7);
    my $batched_observe=$exercise->($observe_selection,{genre_influence=>0,mood_influence=>0},1,7);
    my $expected = $signals->($active_result);
    for my $i (202,402) {
        for my $channel (qw(essentia_genre essentia_mood)) {
            $expected->{join("\0",$tracks[$i]->url,$channel)}={score=>1,confidence=>0.5};
        }
    }
    # Numerical comparison uses the same tolerance as each score test;
    # expected keys include valid candidates in the second and third batch.
    my $active_map=$signals->($batched_active);
    is_deeply([sort keys %$active_map],[sort keys %$expected],
        '401 admitted candidates: exact signals including positions 201 and 401');
    for my $key (keys %$expected) {
        ok(exists($active_map->{$key}),'expected identity across batches');
        next unless exists $active_map->{$key};
        cmp_ok(abs($active_map->{$key}{score}-$expected->{$key}{score}),'<',1e-10,'batch-invariant score');
        is($active_map->{$key}{confidence},$expected->{$key}{confidence},'batch-invariant confidence');
    }
    is_deeply($signals->($batched_observe),$active_map,'all-zero observation retains every batched signal');
    my ($batched_profiles,$batched_observations);
    my @large_ids=map {$_->url} @candidates;
    Plugins::BlissMixerLab::GenericGuidanceRunner::run([$observer_context],\@large_ids,
        {score=>sub {$_[1]->($batched_observe)}},sub {($batched_profiles,$batched_observations)=@_});
    is_deeply($batched_profiles,[],'batched observation still returns no selection profile');
    is(scalar(keys %{$batched_observations->[0]{by_candidate}}),4,'observations include all four scoreable candidates');
    is($generation_digest->(),$digest,'immutable generation bytes unchanged across full composed gate');
    my $factory=Plugins::EssentiaGuidance::V3HostFactory->new({
        %$local,generation_directory=>$compact_gen,expected_generation=>$projection_sha});
    $generation_path=File::Spec->catfile($compact_gen,'features.sqlite');
    $digest=$projection_sha;
    my $compact_active=$exercise->($selected,$resolved->{effective},0,7,$factory);
    my $compact_observe=$exercise->($observe_selection,{genre_influence=>0,mood_influence=>0},1,7,$factory);
    is_deeply($signals->($compact_active),$active_map,'actual mixer/factory compact active signal parity');
    is_deeply($signals->($compact_observe),$active_map,'actual mixer/factory compact observer signal parity');
    my ($compact_profiles,$compact_observations);
    Plugins::BlissMixerLab::GenericGuidanceRunner::run([$observer_context],\@large_ids,
        {score=>sub {$_[1]->($compact_observe)}},sub {($compact_profiles,$compact_observations)=@_});
    is_deeply($compact_profiles,$batched_profiles,'compact observer leaves selection unchanged');
    is_deeply($compact_observations->[0]{by_candidate},$batched_observations->[0]{by_candidate},'compact observer contributions identical');
    my ($full_active_profiles,$compact_active_profiles);
    Plugins::BlissMixerLab::GenericGuidanceRunner::run([$active_context],\@large_ids,
        {score=>sub {$_[1]->($batched_active)}},sub {$full_active_profiles=shift});
    Plugins::BlissMixerLab::GenericGuidanceRunner::run([$active_context],\@large_ids,
        {score=>sub {$_[1]->($compact_active)}},sub {$compact_active_profiles=shift});
    is_deeply($compact_active_profiles,$full_active_profiles,'compact active selection profiles identical');
    is($generation_digest->(),$projection_sha,'compact immutable generation bytes unchanged across composed gate');
}
done_testing();
