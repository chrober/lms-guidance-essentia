package Plugins::EssentiaGuidance::FeatureGeneration;

use strict;
use warnings;
use Cwd qw(abs_path);
use Digest::SHA;
use Fcntl qw(:flock);
use File::Path qw(remove_tree);
use File::Spec;
use File::Temp qw(tempdir);
use JSON::PP ();
use Plugins::EssentiaGuidance::BoundedSnapshot ();

# Local, owner-controlled generation store. Never use a running scanner DB.
# Publication is once per completed import, not once per Guidance job.
# No automatic retirement: owner must retain published files until all
# native children are reaped. Locks coordinate cooperative owners only.
my $LIMIT = 2 * 1024 * 1024 * 1024;

sub _path {
    my ($path, $directory) = @_;
    die 'noncanonical generation path' unless defined($path) && !ref($path)
        && File::Spec->file_name_is_absolute($path) && !-l $path
        && ($directory ? -d $path : -f $path)
        && defined(abs_path($path)) && abs_path($path) eq $path;
    return $path;
}

sub _stamp {
    my ($file) = @_;
    _path($file, 0);
    for my $suffix ('-wal','-shm','-journal') {
        die 'SQLite companion present' if -e "$file$suffix" || -l "$file$suffix";
    }
    my @s = stat($file);
    die 'invalid snapshot size' unless @s && $s[7] > 0 && $s[7] <= $LIMIT;
    return join(':', @s[0,1,7,9,10]);
}

sub publish_generation {
    my (%arg) = @_;
    die 'explicit offline publication required' unless defined($arg{offline_import})
        && !ref($arg{offline_import}) && "$arg{offline_import}" eq '1';
    my $src = _path($arg{source_db}, 0);
    my $root = _path($arg{directory}, 1);
    my $before = _stamp($src);
    my $dir = tempdir('essentia-generation-XXXXXXXX', DIR => $root, CLEANUP => 0);
    my $file = File::Spec->catfile($dir, 'features.sqlite');
    my $ok = eval {
        open my $in, '<:raw', $src or die 'cannot read completed source';
        open my $out, '>:raw', $file or die 'cannot create private generation';
        my $sha = Digest::SHA->new(256);
        my $total = 0;
        while (1) {
            my $n = read($in, my $chunk, 64*1024);
            die 'source read failed' unless defined($n);
            last unless $n;
            $total += $n;
            die 'source exceeds generation bound' if $total > $LIMIT;
            $sha->add($chunk);
            print {$out} $chunk or die 'generation write failed';
        }
        close $out or die 'generation close failed';
        close $in or die 'source close failed';
        die 'source changed during publication' unless _stamp($src) eq $before
            && $total == -s $src;
        my $db = Plugins::EssentiaGuidance::BoundedSnapshot::open_source($file);
        die 'feature schema v3 required' unless $db->selectrow_array('PRAGMA user_version') == 3;
        $db->selectrow_array('SELECT count(*) FROM feature_models WHERE 0');
        $db->selectrow_array('SELECT count(*) FROM feature_track_state WHERE 0');
        $db->selectrow_array('SELECT count(*) FROM feature_tracks WHERE 0');
        $db->do('ROLLBACK');
        $db->disconnect;
        chmod 0400, $file or die 'cannot seal generation';
        my $stamp = _stamp($file);
        my $lock = File::Spec->catfile($dir, 'lease.lock');
        open my $lease, '>:raw', $lock or die 'cannot create lease lock';
        close $lease or die 'cannot close lease lock';
        my $manifest = File::Spec->catfile($dir, 'generation.json');
        open my $mf, '>:raw', $manifest or die 'cannot create generation manifest';
        print {$mf} JSON::PP->new->canonical->utf8->encode({
            schema => 'essentia-owned-generation-v1',
            generation => 'sha256:'.$sha->hexdigest,
            stamp => $stamp,
        }) or die 'manifest write failed';
        close $mf or die 'manifest close failed';
        chmod 0400, $manifest or die 'cannot seal manifest';
        1;
    };
    unless ($ok) {
        remove_tree($dir);
        die 'offline generation publication failed';
    }
    return $dir;
}

sub acquire {
    my ($dir) = @_;
    _path($dir, 1);
    my $lock = _path(File::Spec->catfile($dir, 'lease.lock'), 0);
    open my $lease, '<:raw', $lock or die 'cannot acquire lease';
    flock($lease, LOCK_SH | LOCK_NB) or die 'generation unavailable for lease';
    my $manifest = _path(File::Spec->catfile($dir, 'generation.json'), 0);
    open my $mf, '<:raw', $manifest or die 'generation manifest unavailable';
    my $n = read($mf, my $bytes, 4097);
    die 'invalid generation manifest' unless defined($n) && $n <= 4096;
    close $mf;
    my $meta = JSON::PP->new->utf8->decode($bytes);
    die 'invalid generation metadata' unless ref($meta) eq 'HASH'
        && ($meta->{schema} || '') eq 'essentia-owned-generation-v1'
        && defined($meta->{generation}) && !ref($meta->{generation})
        && $meta->{generation} =~ /\Asha256:[a-f0-9]{64}\z/
        && defined($meta->{stamp}) && !ref($meta->{stamp});
    my $file = File::Spec->catfile($dir, 'features.sqlite');
    die 'generation drift' unless _stamp($file) eq $meta->{stamp};
    return bless { lock => $lease, path => $file, meta => $meta }, __PACKAGE__;
}

sub resource {
    my ($self) = @_;
    die 'generation lease released or drifted' unless $self->{lock}
        && _stamp($self->{path}) eq $self->{meta}{stamp};
    return { kind => 'essentia-feature-sqlite-v3', path => $self->{path},
        access => 'read_only', consistency => {
            kind => 'snapshot', generation => $self->{meta}{generation},
        } };
}

# No destructor-based deletion. Release only AFTER all child readers exited.
# The publication survives this release and can be reused by future jobs.
sub release_after_reap {
    my ($self, %arg) = @_;
    die 'native readers must have been reaped' unless defined($arg{readers_reaped})
        && !ref($arg{readers_reaped}) && "$arg{readers_reaped}" eq '1';
    if ($self->{lock}) {
        close delete($self->{lock}) or die 'cannot release lease';
    }
    return 1;
}

1;
