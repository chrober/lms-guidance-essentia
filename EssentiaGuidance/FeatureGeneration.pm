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


# Exact column union consumed by native feature-store and Perl mapping.
# Projection is a separately verified offline format, never a scanner DB.
my @COMPACT_TABLES = (
    ['feature_models', [qw(model_key preprocessing_version aggregation classes_json validated_against_essentia)],
        [qw(model_key)], [qw(TEXT TEXT TEXT TEXT INTEGER)]],
    ['feature_tracks', [qw(track_file model_id capability model_key audio_sha256 scores_f32_le)],
        [qw(track_file model_id)], [qw(TEXT TEXT TEXT TEXT TEXT BLOB)]],
    ['feature_track_state', [qw(track_file model_id model_key file_size)],
        [qw(track_file model_id)], [qw(TEXT TEXT TEXT INTEGER)]],
);
my $COMPACT_SCHEMA = 'essentia-owned-compact-generation-v1';
my $METHOD = 'sqlite-ordered-typed-consumer-rows-v1';

sub _digest_file {
    my ($path) = @_;
    my $before = _stamp($path);
    open my $fh, '<:raw', $path or die 'cannot read generation bytes';
    my $hash = Digest::SHA->new(256);
    my $total = 0;
    while (1) {
        my $n = read($fh, my $chunk, 64*1024);
        die 'generation read failed' unless defined($n);
        last unless $n;
        $total += $n;
        die 'generation exceeds size bound' if $total > $LIMIT;
        $hash->add($chunk);
    }
    close $fh or die 'generation close failed';
    die 'generation changed during digest' unless _stamp($path) eq $before && $total == -s $path;
    return 'sha256:'.$hash->hexdigest;
}

sub _digest_ok {
    return defined($_[0]) && !ref($_[0]) && $_[0] =~ /\Asha256:[a-f0-9]{64}\z/;
}

sub _compact_ddl {
    my ($table,$cols,$keys,$types) = @{$_[0]};
    return 'CREATE TABLE '.$table.'('.
        join(',', map {$cols->[$_].' '.$types->[$_]} 0..$#$cols).
        ',PRIMARY KEY('.join(',',@$keys).')) WITHOUT ROWID';
}

sub _ordered_typed_rows {
    my ($db,$spec) = @_;
    my ($table,$cols,$keys,$types) = @$spec;
    my ($kind,$ddl) = $db->selectrow_array(
        'SELECT type,sql FROM sqlite_master WHERE name=? COLLATE BINARY',undef,$table);
    die 'ordinary consumer table required' unless defined($kind) && $kind eq 'table'
        && defined($ddl) && $ddl =~ /\ACREATE\s+TABLE\b/i;
    # Query affinity and default collation affect the native unqualified
    # equality joins. Row parity alone cannot certify different declarations.
    # The pinned analyser schema has only implicit BINARY collations.
    die 'nondefault consumer collation' if $ddl =~ /\bCOLLATE\b/i;
    my $info = $db->selectall_arrayref("PRAGMA table_info($table)");
    my %columns = map {$_->[1]=>$_} @$info;
    my @actual_pk = map {$_->[1]} sort {$a->[5]<=>$b->[5]} grep {$_->[5]} @$info;
    die 'unexpected consumer primary key' unless join("\0",@actual_pk) eq join("\0",@$keys);
    for my $i (0..$#$cols) {
        die 'unexpected consumer column affinity' unless exists($columns{$cols->[$i]})
            && uc($columns{$cols->[$i]}[2] || '') eq $types->[$i];
    }
    my $invalid = join(' OR ',map {"typeof($_) <> 'text'"} @$keys);
    # Bound one row's materialization, even for malformed research input.
    # No filtering: an unrepresentably large field refuses the import.
    $invalid .= ' OR '.join(' OR ',map {"length(CAST($_ AS BLOB)) > 1048576"} @$cols);
    die 'invalid consumer key or oversized value' if $db->selectrow_array(
        "SELECT 1 FROM $table WHERE $invalid LIMIT 1");
    my @fields;
    for my $col (@$cols) {
        push @fields, "typeof($col)",
            "CASE typeof($col) WHEN 'text' THEN hex(CAST($col AS BLOB))".
            " WHEN 'blob' THEN hex($col) WHEN 'integer' THEN CAST($col AS TEXT) ELSE $col END";
    }
    my $q = $db->prepare('SELECT '.join(',',@fields).' FROM '.$table.
        ' ORDER BY '.join(',',map {"$_ COLLATE BINARY"} @$keys));
    $q->execute;
    return $q;
}

sub _verify_compact_rows {
    my ($source,$target) = @_;
    my $src = Plugins::EssentiaGuidance::BoundedSnapshot::open_source($source);
    my $dst = Plugins::EssentiaGuidance::BoundedSnapshot::open_source($target);
    my %counts;
    my $ok = eval {
        for my $db ($src,$dst) {
            die 'UTF-8 schema v3 required' unless $db->selectrow_array('PRAGMA user_version') == 3
                && $db->selectrow_array('PRAGMA encoding') eq 'UTF-8';
            my $check = $db->selectall_arrayref('PRAGMA quick_check');
            die 'SQLite integrity check failed' unless @$check == 1 && $check->[0][0] eq 'ok';
        }
        # Exact projection DDL produced by the qualified research exporter.
        # Reject views, triggers, other tables, alternative collations or
        # constraints that could alter query semantics despite equal rows.
        my $objects = $dst->selectall_arrayref('SELECT type,name,sql FROM sqlite_master ORDER BY name');
        die 'unexpected projection schema objects' unless @$objects == @COMPACT_TABLES;
        my %ddl = map {$_->[0] => _compact_ddl($_)} @COMPACT_TABLES;
        for my $object (@$objects) {
            die 'unexpected projection table schema' unless $object->[0] eq 'table'
                && exists($ddl{$object->[1]}) && defined($object->[2])
                && $object->[2] eq $ddl{$object->[1]};
        }
        for my $spec (@COMPACT_TABLES) {
            my ($table,$cols,$keys) = @$spec;
            my ($a,$b) = map {_ordered_typed_rows($_,$spec)} ($src,$dst);
            my %index = map {$cols->[$_] => $_} 0..$#$cols;
            my $previous;
            my $count = 0;
            while (1) {
                my $left = $a->fetchrow_arrayref;
                my $right = $b->fetchrow_arrayref;
                last unless $left || $right;
                die 'consumer row count mismatch' unless $left && $right;
                my $key = join(':',map {$left->[2*$index{$_}+1]} @$keys);
                die 'duplicate consumer primary key' if defined($previous) && $key eq $previous;
                $previous = $key;
                for my $i (0..$#$cols) {
                    my ($lt,$lv) = @$left[2*$i,2*$i+1];
                    my ($rt,$rv) = @$right[2*$i,2*$i+1];
                    die 'consumer SQLite storage class mismatch' unless $lt eq $rt;
                    if ($lt eq 'null') {
                        die 'invalid null representation' if defined($lv) || defined($rv);
                    } elsif ($lt eq 'real') {
                        die 'consumer real value mismatch' unless defined($lv) && defined($rv)
                            && pack('d>', $lv) eq pack('d>', $rv);
                    } else {
                        die 'consumer value mismatch' unless defined($lv) && defined($rv) && $lv eq $rv;
                    }
                }
                ++$count;
            }
            $a->finish; $b->finish;
            $counts{$table} = $count;
        }
        1;
    };
    my $err = $@;
    for my $db ($src,$dst) {
        $db->do('ROLLBACK');
        $db->disconnect;
    }
    die $err unless $ok;
    return \%counts;
}

# Caller supplies the separately generated compact file AND original closed
# source. The actual private destination is verified independently; a
# workstation JSON report is not trusted. No Python target dependency.
sub publish_compact_generation {
    my (%arg) = @_;
    for my $flag (qw(offline_import research_only closed_snapshots_confirmed)) {
        die 'explicit offline compact research consent required' unless defined($arg{$flag})
            && !ref($arg{$flag}) && "$arg{$flag}" eq '1';
    }
    my $src = _path($arg{source_db},0);
    my $projection = _path($arg{projection_db},0);
    my $root = _path($arg{directory},1);
    my @root_stat = stat($root);
    die 'private owner-controlled generation root required' unless @root_stat
        && $root_stat[4] == $> && !($root_stat[2] & 0077);
    my ($expected_src,$expected_projection) = @arg{qw(expected_source_generation expected_projection_generation)};
    die 'distinct expected source and projection digests required' unless _digest_ok($expected_src)
        && _digest_ok($expected_projection) && $expected_src ne $expected_projection;
    my ($src_stamp,$projection_stamp) = map {_stamp($_)} ($src,$projection);
    my ($source_bytes,$projection_bytes) = (-s $src,-s $projection);
    die 'projection must be smaller than source' unless $projection_bytes < $source_bytes;
    die 'source or projection digest mismatch' unless _digest_file($src) eq $expected_src
        && _digest_file($projection) eq $expected_projection;
    my $dir = tempdir('essentia-generation-XXXXXXXX',DIR=>$root,CLEANUP=>0);
    my $file = File::Spec->catfile($dir,'features.sqlite');
    my $ok = eval {
        open my $in,'<:raw',$projection or die 'cannot read projection';
        open my $out,'>:raw',$file or die 'cannot create private compact generation';
        my $total = 0;
        while (1) {
            my $n = read($in,my $chunk,64*1024);
            die 'projection read failed' unless defined($n);
            last unless $n;
            $total += $n;
            die 'projection exceeds bound' if $total > $LIMIT;
            print {$out} $chunk or die 'projection write failed';
        }
        close $out or die 'projection close failed';
        close $in or die 'projection input close failed';
        die 'private projection digest mismatch' unless $total == $projection_bytes
            && _digest_file($file) eq $expected_projection;
        my $counts = _verify_compact_rows($src,$file);
        die 'input or verified copy changed' unless _digest_file($src) eq $expected_src
            && _digest_file($projection) eq $expected_projection
            && _digest_file($file) eq $expected_projection
            && _stamp($src) eq $src_stamp && _stamp($projection) eq $projection_stamp;
        chmod 0400,$file or die 'cannot seal compact generation';
        my $stamp = _stamp($file);
        my $lock = File::Spec->catfile($dir,'lease.lock');
        open my $lease,'>:raw',$lock or die 'cannot create lease lock';
        close $lease or die 'cannot close lease lock';
        my $manifest = File::Spec->catfile($dir,'generation.json');
        my $meta = {schema=>$COMPACT_SCHEMA,generation=>$expected_projection,stamp=>$stamp,
            source_generation=>$expected_src,source_bytes=>$source_bytes,
            projection_bytes=>$projection_bytes,verification_method=>$METHOD,rows_verified=>$counts};
        my $bytes = JSON::PP->new->canonical->utf8->encode($meta);
        die 'compact manifest exceeds bound' if length($bytes)>4096;
        open my $mf,'>:raw',$manifest or die 'cannot create compact manifest';
        print {$mf} $bytes or die 'compact manifest write failed';
        close $mf or die 'compact manifest close failed';
        chmod 0400,$manifest or die 'cannot seal compact manifest';
        1;
    };
    unless ($ok) {
        remove_tree($dir);
        die 'offline compact generation publication failed';
    }
    return $dir;
}

sub _validate_compact_meta {
    my ($meta,$file) = @_;
    my %expected = map {$_=>1} qw(schema generation stamp source_generation source_bytes projection_bytes verification_method rows_verified);
    die 'invalid compact metadata fields' unless keys(%$meta)==keys(%expected)
        && !grep {!$expected{$_}} keys %$meta;
    die 'invalid compact provenance' unless _digest_ok($meta->{source_generation})
        && $meta->{source_generation} ne $meta->{generation}
        && defined($meta->{verification_method}) && !ref($meta->{verification_method})
        && $meta->{verification_method} eq $METHOD;
    for my $key (qw(source_bytes projection_bytes)) {
        die 'invalid compact byte count' unless defined($meta->{$key}) && !ref($meta->{$key})
            && $meta->{$key} =~ /\A[1-9][0-9]{0,9}\z/ && $meta->{$key}<=$LIMIT;
    }
    die 'invalid compact size relationship' unless $meta->{projection_bytes} == -s $file
        && $meta->{source_bytes} > $meta->{projection_bytes};
    my $rows = $meta->{rows_verified};
    die 'invalid compact row counts' unless ref($rows) eq 'HASH' && keys(%$rows)==@COMPACT_TABLES;
    for my $spec (@COMPACT_TABLES) {
        my $value = $rows->{$spec->[0]};
        die 'invalid compact row count' unless defined($value) && !ref($value)
            && $value =~ /\A(?:0|[1-9][0-9]{0,9})\z/ && $value<=$LIMIT;
    }
}

# Return a copy, not mutable lease metadata. No source path, no new SPI
# resource type, and no full source read on the request path.
sub publication_metadata {
    my ($self) = @_;
    $self->resource;
    return JSON::PP->new->decode(JSON::PP->new->encode($self->{meta}));
}

# A compact publication is sealed in an owner-controlled directory.
# Manifest bytes are small and checked again during use of the lease;
# this is cooperative drift detection, not a hostile-owner attestation.
sub _compact_manifest_digest {
    my ($dir,$file,$manifest) = @_;
    my @ds = stat(_path($dir,1));
    die 'compact directory not private' unless @ds && $ds[4]==$> && !($ds[2]&0077);
    for my $path ($file,$manifest) {
        my @s = stat(_path($path,0));
        die 'compact generation not sealed' unless @s && $s[4]==$> && ($s[2]&0777)==0400;
    }
    my $before = _stamp($manifest);
    open my $fh,'<:raw',$manifest or die 'compact manifest unavailable';
    my $n = read($fh,my $bytes,4097);
    close $fh or die 'compact manifest close failed';
    die 'invalid compact manifest' unless defined($n) && $n<=4096 && $n==-s $manifest
        && _stamp($manifest) eq $before;
    return Digest::SHA::sha256_hex($bytes);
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
        && (($meta->{schema} || '') eq 'essentia-owned-generation-v1'
            || ($meta->{schema} || '') eq $COMPACT_SCHEMA)
        && defined($meta->{generation}) && !ref($meta->{generation})
        && $meta->{generation} =~ /\Asha256:[a-f0-9]{64}\z/
        && defined($meta->{stamp}) && !ref($meta->{stamp});
    my $file = File::Spec->catfile($dir, 'features.sqlite');
    die 'generation drift' unless _stamp($file) eq $meta->{stamp};
    my $guard;
    if ($meta->{schema} eq $COMPACT_SCHEMA) {
        _validate_compact_meta($meta,$file);
        $guard = _compact_manifest_digest($dir,$file,$manifest);
        die 'compact manifest changed during acquire' unless $guard eq Digest::SHA::sha256_hex($bytes);
    } else {
        die 'compact metadata cannot use full-copy schema'
            if grep {exists $meta->{$_}} qw(source_generation source_bytes projection_bytes verification_method rows_verified);
    }
    return bless { lock => $lease, path => $file, meta => $meta,
        (defined($guard) ? (compact_manifest=>$manifest,compact_manifest_sha=>$guard,compact_dir=>$dir) : ()) }, __PACKAGE__;
}

sub resource {
    my ($self) = @_;
    die 'generation lease released or drifted' unless $self->{lock}
        && _stamp($self->{path}) eq $self->{meta}{stamp};
    if ($self->{compact_manifest}) {
        die 'compact manifest drift' unless _compact_manifest_digest(
            $self->{compact_dir},$self->{path},$self->{compact_manifest}) eq $self->{compact_manifest_sha};
    }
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
