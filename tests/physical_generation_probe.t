use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/..";
use Encode qw(encode);
use Digest::MD5 qw(md5_hex);
use File::Temp qw(tempdir);
use Cwd qw(abs_path);
use Test::More;
use JSON::PP qw(encode_json);
use DBI;
require "$FindBin::Bin/../scripts/probe_generation.pl";
my $root=abs_path(tempdir(CLEANUP=>1));
my $music="$root/music";mkdir $music;
my ($feature,$catalog,$bliss)=map {"$root/$_"} qw(feature.db catalog.db bliss.db);
sub db { DBI->connect("dbi:SQLite:dbname=$_[0]",'','',{RaiseError=>1,PrintError=>0,sqlite_unicode=>1}) }
my ($f,$c,$b)=map {db($_)} ($feature,$catalog,$bliss);
$f->do('PRAGMA user_version=3');
$f->do('CREATE TABLE feature_models(model_key TEXT PRIMARY KEY, preprocessing_version TEXT, aggregation TEXT, classes_json TEXT, validated_against_essentia INTEGER)');
$f->do('CREATE TABLE feature_tracks(track_file TEXT, model_id TEXT, capability TEXT, audio_sha256 TEXT, model_key TEXT, scores_f32_le BLOB, PRIMARY KEY(track_file,model_id))');
$f->do('CREATE TABLE feature_track_state(track_file TEXT, model_id TEXT, file_size INTEGER, model_key TEXT, PRIMARY KEY(track_file,model_id))');
$c->do('CREATE TABLE tracks(id INTEGER PRIMARY KEY,url TEXT COLLATE NOCASE,urlmd5 TEXT)');
$c->do('CREATE INDEX urlIndex ON tracks(url)');
$c->do('CREATE INDEX urlmd5Index ON tracks(urlmd5)');
$b->do('CREATE TABLE TracksV2(File TEXT, Ignore INTEGER)');
for my $m (qw(genre moodtheme)) {
    my $n=$m eq 'genre'?87:56;
    $f->do('INSERT INTO feature_models VALUES(?,?,?,?,0)',undef,$m.'-pin','pre','mean',encode_json([map {"L$_"} 1..$n]));
}
for my $i (1..5) {
    my $key=$i==2?"caf".chr(233).".flac":"track-$i.flac";
    my $path="$music/$key";
    open my $fh,'>:raw',encode('UTF-8',$path) or die $!;print {$fh} 'audio';close $fh;
    $c->do('INSERT INTO tracks VALUES(?,?,?)',undef,$i,main::url_for_path($path),md5_hex(main::url_for_path($path))) if $i!=5;
    $b->do('INSERT INTO TracksV2 VALUES(?,0)',undef,$key);
    for my $m (qw(genre moodtheme)) {
        my $n=$m eq 'genre'?87:56;
        my $st=$f->prepare('INSERT INTO feature_tracks VALUES(?,?,?,?,?,?)');
        $st->bind_param(1,$key);$st->bind_param(2,$m);$st->bind_param(3,$m eq 'genre'?'genre':'mood_theme');
        $st->bind_param(4,'a'x64);$st->bind_param(5,$m.'-pin');
        $st->bind_param(6,pack('f<*',map {($_+$i)%$n/100} 0..$n-1),DBI::SQL_BLOB());$st->execute;
        $f->do('INSERT INTO feature_track_state VALUES(?,?,?,?)',undef,$key,$m,5,$m.'-pin');
    }
}
# A case-only URL mismatch with the same hash must not be admitted.
my $wrong=main::url_for_path("$music/track-5.flac");
$c->do('INSERT INTO tracks VALUES(?,?,?)',undef,5,uc($wrong),md5_hex($wrong));
my $plan=$c->selectall_arrayref('EXPLAIN QUERY PLAN SELECT id,url,urlmd5 FROM tracks WHERE url=? COLLATE BINARY LIMIT 2',undef,$wrong);
ok(!grep({$_->[3]=~/\bSEARCH\b/i} @$plan),'real NOCASE index cannot serve binary URL alone');
$_->disconnect for ($f,$c,$b);
my $p=main::publish($feature,$root,main::digest($feature));
is($p->{status},'PASS','generation publication and lease reacquisition');
my ($tracks,$pins,$counts)=main::catalogue_tracks("$p->{generation_directory}/features.sqlite",$catalog,$bliss,$music);
is(scalar(@$tracks),4,'exact catalogue row matches including UTF-8');
is($counts->{catalog_missing_or_ambiguous},1,'absent catalog row excluded');
SKIP: {
    my $bin=$ENV{ESSENTIA_NATIVE_SPI_V3_GENERATION_BIN};
    skip 'native binary unavailable',4 unless $bin && -x $bin;
    $bin=abs_path($bin);
    my $r=main::identity(generation=>$p->{generation_directory},workspace=>$root,catalog=>$catalog,
        bliss=>$bliss,music_root=>$music,binary=>$bin,binary_sha256=>main::digest($bin));
    is($r->{status},'PASS','native generation pilot');
    is($r->{mapped_tracks},4,'exact bundle mapped');
    ok($r->{generation_retained} && $r->{job_artifacts_removed},'lease lifecycle');
    ok(!$r->{actual_lms_track_objects},'row adapter not Track object');
}
done_testing();
