package Plugins::EssentiaGuidance::GenerationProfiles;

use strict;
use warnings;
use JSON::PP ();
use Digest::SHA;
use Plugins::EssentiaGuidance::FeatureGeneration ();
use Plugins::EssentiaGuidance::BoundedSnapshot ();

# Explicit offline inventory of a published generation, NOT a per-job lookup,
# analyser profile-report replacement, catalog audit or launch permission.
my $MAX_PROFILES = 128;
my $JSON = JSON::PP->new->allow_nonref;

sub _pin {
    defined($_[0]) && !ref($_[0]) && $_[0] =~ /\A[A-Za-z0-9._:-]{1,128}\z/;
}

sub _digest {
    open my $fh, '<:raw', $_[0] or die 'generation unreadable';
    my $sha = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh or die 'generation close failed';
    return 'sha256:'.$sha;
}

sub _metadata {
    my ($db,$key,$dim) = @_;
    my $row = $db->selectrow_hashref(q{
        SELECT preprocessing_version, aggregation, classes_json, validated_against_essentia
        FROM feature_models WHERE model_key=? COLLATE BINARY
    },undef,$key);
    return unless $row && defined($row->{preprocessing_version}) && length($row->{preprocessing_version})
        && defined($row->{aggregation}) && length($row->{aggregation})
        && defined($row->{validated_against_essentia})
        && "$row->{validated_against_essentia}" =~ /\A[01]\z/
        && defined($row->{classes_json}) && length($row->{classes_json})<=128*1024;
    my $labels = eval { JSON::PP->new->decode($row->{classes_json}) };
    return unless ref($labels) eq 'ARRAY' && @$labels==$dim;
    my %seen;
    for my $label (@$labels) {
        return unless defined($label) && !ref($label) && $JSON->encode($label) =~ /\A"/
            && length($label) && !$seen{$label}++;
    }
    return $row;
}

sub _head {
    my ($db,$model,$cap,$dim,$pin,$preview) = @_;
    # Aggregate current rows only. Do not select vectors, paths, history or
    # diagnostic text. Structural counts deliberately do not validate f32s.
    my $rows = $db->selectall_arrayref(q{
        SELECT t.model_key,COUNT(*) AS current_rows,
            SUM(CASE WHEN t.capability=? AND typeof(t.scores_f32_le)='blob'
                AND length(t.scores_f32_le)=CAST(? AS INTEGER)
                AND length(t.audio_sha256)=64
                AND t.audio_sha256 NOT GLOB '*[^0-9a-f]*'
                AND s.model_key=t.model_key COLLATE BINARY
                AND typeof(s.file_size)='integer' AND s.file_size>0
                THEN 1 ELSE 0 END) AS structural_rows
        FROM feature_tracks t LEFT JOIN feature_track_state s
          ON s.track_file=t.track_file COLLATE BINARY AND s.model_id=t.model_id COLLATE BINARY
        WHERE t.model_id=? COLLATE BINARY
        GROUP BY t.model_key COLLATE BINARY
        ORDER BY t.model_key COLLATE BINARY LIMIT ?
    },{Slice=>{}},$cap,$dim*4,$model,$MAX_PROFILES+1);
    die 'too many current exact profiles for bounded inventory' if @$rows>$MAX_PROFILES;
    my (@profiles,$total,$chosen);
    $total=0;
    for my $row (@$rows) {
        die 'invalid current exact fingerprint' unless _pin($row->{model_key});
        my $meta = _metadata($db,$row->{model_key},$dim);
        my $valid = defined($meta);
        my $p = {
            model_key=>$row->{model_key},
            current_rows=>0+$row->{current_rows},
            structural_rows=>$valid ? 0+$row->{structural_rows} : 0,
            metadata_valid=>$valid ? JSON::PP::true : JSON::PP::false,
            validated_against_essentia=>$valid
                ? ($meta->{validated_against_essentia} ? JSON::PP::true : JSON::PP::false) : undef,
        };
        $total += $p->{current_rows};
        push @profiles,$p;
        $chosen=$p if defined($pin) && $p->{model_key} eq $pin;
    }
    my $status = !defined($pin) ? 'explicit_pin_required'
        : !$chosen ? 'requested_pin_absent'
        : !$chosen->{metadata_valid} ? 'invalid_metadata'
        : !$chosen->{validated_against_essentia} && !$preview ? 'preview_opt_in_required'
        : !$chosen->{structural_rows} ? 'no_structural_rows'
        : 'structural_rows_available';
    return {
        current_rows=>$total,
        exact_profile_count=>scalar(@profiles),
        profiles=>\@profiles,
        requested_model_key=>$pin,
        selected_current_rows=>$chosen ? $chosen->{current_rows} : 0,
        other_exact_key_rows=>$chosen ? $total-$chosen->{current_rows} : $total,
        selected_structural_rows=>$chosen ? $chosen->{structural_rows} : 0,
        selection_status=>$status,
    };
}

sub inspect_generation {
    my (%arg)=@_;
    die 'explicit offline inventory required' unless defined($arg{offline_inventory})
        && !ref($arg{offline_inventory}) && "$arg{offline_inventory}" eq '1';
    for my $name (qw(genre_model_key moodtheme_model_key)) {
        die 'invalid exact requested pin' if exists($arg{$name}) && !_pin($arg{$name});
    }
    my $preview=$arg{experimental_preview_opt_in}//0;
    die 'invalid preview opt-in' unless !ref($preview) && "$preview" =~ /\A[01]\z/;
    my $lease=Plugins::EssentiaGuidance::FeatureGeneration::acquire($arg{generation_directory});
    my ($db,$report);
    my $ok=eval {
        my $r=$lease->resource;
        my $expected=$r->{consistency}{generation};
        die 'generation digest mismatch' unless _digest($r->{path}) eq $expected;
        $db=Plugins::EssentiaGuidance::BoundedSnapshot::open_source($r->{path});
        die 'feature schema v3 required' unless $db->selectrow_array('PRAGMA user_version')==3;
        my $integrity=$db->selectcol_arrayref('PRAGMA quick_check(1)');
        die 'generation integrity check failed' unless @$integrity==1 && $integrity->[0] eq 'ok';
        my %heads;
        $heads{genre}=_head($db,'genre','genre',87,$arg{genre_model_key},$preview);
        $heads{moodtheme}=_head($db,'moodtheme','mood_theme',56,$arg{moodtheme_model_key},$preview);
        $db->do('ROLLBACK');$db->disconnect;undef $db;
        die 'generation drift' unless $lease->resource->{consistency}{generation} eq $expected
            && _digest($r->{path}) eq $expected;
        $report={
            schema=>'essentia-generation-profile-inventory-v1',
            generation=>$expected,
            generation_bytes=>0+(-s $r->{path}),
            sqlite_quick_check_passed=>JSON::PP::true,
            generation_digest_verified=>JSON::PP::true,
            heads=>\%heads,
            experimental_preview_opt_in=>$preview?JSON::PP::true:JSON::PP::false,
            vector_values_verified=>JSON::PP::false,
            source_bytes_verified=>JSON::PP::false,
            catalog_generation_verified=>JSON::PP::false,
            publication_or_activation_authorized=>JSON::PP::false,
        };
        1;
    };
    if ($db) { eval {$db->do('ROLLBACK')};eval {$db->disconnect}; }
    # This operation launches no child. A lease is retained throughout.
    $lease->release_after_reap(readers_reaped=>1);
    die 'generation profile inventory refused' unless $ok;
    return $report;
}

1;
