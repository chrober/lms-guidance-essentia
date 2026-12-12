use strict;
use warnings;
use FindBin;
use File::Spec;
use File::Temp qw(tempdir);
use Time::HiRes qw(time sleep);
use Test::More;
use lib "$FindBin::Bin/..";
require 'EssentiaGuidance/LocalAnalyserSupervisor.pm';
my $class='Plugins::EssentiaGuidance::LocalAnalyserSupervisor';
my $root=tempdir(CLEANUP=>1);
my $exe=File::Spec->catfile($root,'fixture analyser');
open(my $fh,'>',$exe) or die $!;
print {$fh} "#!$^X\n";
print {$fh} <<'FIXTURE';
use strict;
use warnings;
use JSON::PP qw(encode_json);
use Time::HiRes qw(time sleep);
shift @ARGV;
my %args=@ARGV;
my $mode=$args{'--fixture-mode'};
exit 1 if $mode eq 'crash';
open(my $out,'>',$args{'--progress-events'}) or die $!;
sub event {
    my ($seq,$state,$phase,$id)=@_;
    print {$out} encode_json({protocol_version=>1,run_id=>$id,sequence=>$seq,
        state=>$state,phase=>$phase,elapsed_seconds=>1,last_completed_track=>'A/<track>.mp3'}),"\n";
    $out->flush;
}
my $id=$args{'--progress-run-id'};
event(1,'running','analysing',$id);
if ($mode eq 'cancel') {
    # Old or foreign status cannot replace the admitted run.
    event(2,'completed','finished','foreign');
    my $deadline=time()+8;
    until (-e $args{'--cancel-file'}) { exit 2 if time()>$deadline; sleep 0.02; }
    event(3,'running','cancelling',$id);
    event(4,'cancelled','finished',$id);
    close $out;
    exit 1;
}
event(2,'completed','finished',$id);
close $out;
exit($mode eq 'mismatch'?1:0);
FIXTURE
close $fh;
chmod 0700,$exe or die $!;

sub wait_for {
    my ($s,$predicate)=@_;
    my $deadline=time()+5;
    while (time()<$deadline) {
        my $status=$s->status;
        return $status if $predicate->($status);
        sleep 0.02;
    }
    die "timed out waiting for fixture state";
}
my $s=$class->new($root);
is($s->status->{state},'idle','no process on construction');
my $id=$s->start($exe,['scan-features','--fixture-mode','cancel']);
ok($id,'explicit launch');
ok(!eval{$s->start($exe,['scan-features','--fixture-mode','complete']);1},'single owned process');
my $other=$class->new($root);
ok(!eval{$other->start($exe,['scan-features','--fixture-mode','complete']);1},'persistent guard blocks another supervisor');
ok($s->request_stop,'cooperative stop requested');
ok($s->request_stop,'repeated stop idempotent while running') if $s->status->{running};
my $end=wait_for($s,sub{!$_[0]{running}});
is($end->{state},'cancelled','terminal plus reaped nonzero exit reconciled');
is($end->{event}{run_id},$id,'foreign run not accepted');
is($end->{exit_code},1,'actual process exit status');
ok(!$s->request_stop,'no stop of reaped process');
for my $case (['complete','completed'],['mismatch','terminal_exit_mismatch'],['crash','interrupted_or_unknown']){
    $s->start($exe,['scan-features','--fixture-mode',$case->[0]]);
    $end=wait_for($s,sub{!$_[0]{running}});
    is($end->{state},$case->[1],"reconciles $case->[0]");
}
ok(!eval{$s->start($exe,['scan-features','--cancel-file','arbitrary']);1},'caller cannot override managed stop path');
ok(!-e File::Spec->catfile($root,'.active-scan'),'guard released after owned child reaped');
done_testing();
