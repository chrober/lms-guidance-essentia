package Plugins::EssentiaGuidance::V3PassiveBundle;

use strict;
use warnings;
use Digest::SHA qw(sha256_hex);
use File::Spec;
use File::Path qw(remove_tree);
use Plugins::EssentiaGuidance::ImportedSidecarPilot ();

# This is a provider-owned research bundle, NOT the generic host factory
# or an additional runtime. Caller owns the private directory and retains
# it until every native reader has terminated and been reaped.
sub assemble_pilot_bundle {
    my (%args) = @_;
    my $bundle = Plugins::EssentiaGuidance::ImportedSidecarPilot::assemble_pilot_bundle(%args);
    return _seal_bundle($bundle);
}

# Shared private resource sealing, before any native reader starts.
sub _seal_bundle {
    my ($bundle) = @_;
    my $ok = eval {
        my $resource = $bundle->{resources}[0];
        die 'expected one bounded private snapshot'
            unless @{$bundle->{resources}} == 1
                && $resource->{kind} eq 'essentia-feature-sqlite-v3'
                && $resource->{access} eq 'read_only';
        my $path = $resource->{path};
        die 'unexpected private snapshot location'
            unless $path eq File::Spec->catfile(
                $bundle->{private_directory}, 'essentia-imported-feature-cohort.sqlite');
        $resource->{consistency} = {
            kind => 'snapshot',
            generation => _snapshot_generation($path),
        };
        $bundle->{spi_version} = 3;
        $bundle->{selected_channels} = [];
        1;
    };
    unless ($ok) {
        # No process has been launched here: safe to release this newly
        # created directory on preparation failure.
        eval { remove_tree($bundle->{private_directory}) };
        die 'v3 passive snapshot preparation failed';
    }
    return $bundle;
}

sub _snapshot_generation {
    my ($path) = @_;
    die 'invalid private snapshot'
        unless File::Spec->file_name_is_absolute($path)
            && -f $path && -r $path && !-l $path
            && -s $path <= 4 * 1024 * 1024;
    for my $suffix ('-wal', '-shm', '-journal') {
        die 'unexpected SQLite companion' if -e "$path$suffix" || -l "$path$suffix";
    }
    open my $fh, '<:raw', $path or die 'private snapshot unavailable';
    my $bytes = '';
    my $limit = 4 * 1024 * 1024 + 1;
    while (length($bytes) < $limit) {
        my $read = read($fh, my $chunk, $limit - length($bytes));
        die 'private snapshot read failed' unless defined($read);
        last unless $read;
        $bytes .= $chunk;
    }
    close $fh or die 'private snapshot close failed';
    die 'private snapshot size changed' if length($bytes) >= $limit;
    return 'sha256:' . sha256_hex($bytes);
}

1;
