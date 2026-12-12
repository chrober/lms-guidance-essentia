use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/..";
use File::Temp qw(tempdir);
use Cwd qw(abs_path);
use Test::More;
use JSON::PP qw(encode_json);
use DBI;
use Plugins::EssentiaGuidance::FeatureGeneration ();
use Plugins::EssentiaGuidance::GenerationProfiles ();

my $root=abs_path(tempdir(CLEANUP=>1));
my $source="$root/source.db";
my $db=DBI->connect("dbi:SQLite:dbname=$source",'','',{RaiseError=>1,PrintError=>0});
$db->do('PRAGMA user_version=3');
$db->do('CREATE TABLE feature_models(model_key TEXT PRIMARY KEY, preprocessing_version TEXT, aggregation TEXT, classes_json TEXT, validated_against_essentia INTEGER)');
$db->do('CREATE TABLE feature_tracks(track_file TEXT, model_id TEXT, capability TEXT, audio_sha256 TEXT, model_key TEXT, scores_f32_le BLOB, PRIMARY KEY(track_file,model_id))');
$db->do('CREATE TABLE feature_track_state(track_file TEXT, model_id TEXT, file_size INTEGER, model_key TEXT, PRIMARY KEY(track_file,model_id))');
$db->do('CREATE TABLE feature_retired_tracks(track_file TEXT,model_id TEXT,model_key TEXT)');
$db->do("INSERT INTO feature_retired_tracks VALUES('retired','genre','genre-pin')");
$db->do('CREATE TABLE analysis_attempts(error_message TEXT)');
$db->do("INSERT INTO analysis_attempts VALUES('PRIVATE diagnostic')");
for my $spec (['genre-pin',87,0],['genre-other',87,1],['mood-pin',56,1],['bad-labels',56,1],['numeric-label',56,1]) {
    my ($key,$dim,$flag)=@$spec;
    my @labels=map {"label$_"} 1..$dim;
    $labels[1]=$labels[0] if $key eq 'bad-labels';
    $labels[1]=123 if $key eq 'numeric-label';
    $db->do('INSERT INTO feature_models VALUES(?,?,?,?,?)',undef,$key,'pre','mean',encode_json(\@labels),$flag);
}
for my $spec (['private-a','genre','genre','genre-pin',87,1],
              ['private-b','genre','genre','genre-other',87,1],
              ['private-c','genre','genre','genre-pin',87,0],
              ['private-a','moodtheme','mood_theme','mood-pin',56,1],
              ['private-b','moodtheme','mood_theme','bad-labels',56,1],
              ['private-c','moodtheme','mood_theme','numeric-label',56,1]) {
    my ($file,$model,$cap,$pin,$dim,$state)=@$spec;
    my $st=$db->prepare('INSERT INTO feature_tracks VALUES(?,?,?,?,?,?)');
    $st->bind_param(1,$file);$st->bind_param(2,$model);$st->bind_param(3,$cap);
    $st->bind_param(4,'a'x64);$st->bind_param(5,$pin);
    $st->bind_param(6,pack('f<*',map {$_/100} 0..$dim-1),DBI::SQL_BLOB());
    $st->execute;$st->finish;
    $db->do('INSERT INTO feature_track_state VALUES(?,?,?,?)',undef,$file,$model,10,$pin) if $state;
}
$db->disconnect;
my $gen=Plugins::EssentiaGuidance::FeatureGeneration::publish_generation(source_db=>$source,directory=>$root,offline_import=>1);
my $inspect=sub { Plugins::EssentiaGuidance::GenerationProfiles::inspect_generation(generation_directory=>$gen,offline_inventory=>1,@_) };
ok(!eval {Plugins::EssentiaGuidance::GenerationProfiles::inspect_generation(generation_directory=>$gen);1},'explicit offline scope');
my $r=$inspect->();
is($r->{heads}{genre}{exact_profile_count},2,'two exact profiles');
is($r->{heads}{genre}{current_rows},3,'retired row not counted');
is($r->{heads}{genre}{selection_status},'explicit_pin_required','no automatic selection');
is($r->{heads}{moodtheme}{selection_status},'explicit_pin_required','no automatic selection even with known metadata');
ok($r->{generation_digest_verified} && $r->{sqlite_quick_check_passed},'generation integrity');
ok(!$r->{publication_or_activation_authorized} && !$r->{vector_values_verified},'not activation or vector validation');
unlike(encode_json($r),qr/private-[abc]|PRIVATE diagnostic|retired/,'no private track keys or diagnostics');
$r=$inspect->(genre_model_key=>'genre-pin',moodtheme_model_key=>'mood-pin');
is($r->{heads}{genre}{selection_status},'preview_opt_in_required','unvalidated profile needs preview');
is($r->{heads}{genre}{selected_current_rows},2,'exact key count');
is($r->{heads}{genre}{selected_structural_rows},1,'missing state excluded');
is($r->{heads}{genre}{other_exact_key_rows},1,'other key separate');
is($r->{heads}{moodtheme}{selection_status},'structural_rows_available','validated head structurally available');
$r=$inspect->(genre_model_key=>'genre-pin',moodtheme_model_key=>'bad-labels',experimental_preview_opt_in=>1);
is($r->{heads}{genre}{selection_status},'structural_rows_available','explicit preview accepted');
is($r->{heads}{moodtheme}{selection_status},'invalid_metadata','duplicate labels denied');
is($r->{heads}{moodtheme}{selected_structural_rows},0,'invalid label rows not counted');
is($inspect->(moodtheme_model_key=>'numeric-label')->{heads}{moodtheme}{selection_status},'invalid_metadata','numeric JSON label denied');
is($inspect->(genre_model_key=>'absent')->{heads}{genre}{selection_status},'requested_pin_absent','no silent fallback');
ok(!eval {$inspect->(genre_model_key=>'../bad');1},'invalid pin rejected');
my $lease=Plugins::EssentiaGuidance::FeatureGeneration::acquire($gen);
$lease->release_after_reap(readers_reaped=>1);
ok(-d $gen,'generation retained, lease reusable');
done_testing();
