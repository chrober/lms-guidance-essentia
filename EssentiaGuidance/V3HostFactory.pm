package Plugins::EssentiaGuidance::V3HostFactory;

use strict;
use warnings;
use Cwd qw(abs_path);
use File::Spec ();
use JSON::PP ();
use Plugins::EssentiaGuidance::V3GenerationBundle ();
use Plugins::EssentiaGuidance::ExperimentalControls ();

# Only an explicitly initialized, owner-controlled research instance can use
# this factory. No paths or pins are accepted from the job or host policy.
sub new {
    my ($class,$local) = @_;
    die 'explicit local research configuration required' unless ref($local) eq 'HASH';
    for my $flag (qw(research_only experimental_guidance_opt_in persistent_storage_confirmed root_witness_confirmed)) {
        die 'explicit local research ownership required' unless defined($local->{$flag})
            && !ref($local->{$flag}) && "$local->{$flag}" eq '1';
    }
    die 'explicit preview opt-in value required' unless defined($local->{experimental_preview_opt_in})
        && !ref($local->{experimental_preview_opt_in}) && "$local->{experimental_preview_opt_in}" =~ /\A[01]\z/;
    die 'explicit generation digest required' unless defined($local->{expected_generation})
        && !ref($local->{expected_generation}) && $local->{expected_generation} =~ /\Asha256:[a-f0-9]{64}\z/;
    die 'explicit bounded native deadline required' unless defined($local->{timeout_ms})
        && !ref($local->{timeout_ms}) && "$local->{timeout_ms}" =~ /\A[0-9]+\z/
        && $local->{timeout_ms} >= 100 && $local->{timeout_ms} <= 1500;
    for my $field (qw(directory generation_directory music_root bliss_db program)) {
        my $path = $local->{$field};
        die 'canonical local research path required' unless defined($path) && !ref($path)
            && File::Spec->file_name_is_absolute($path) && !-l $path
            && defined(abs_path($path)) && abs_path($path) eq $path
            && ($field =~ /\A(?:directory|generation_directory|music_root)\z/ ? -d $path : -f $path);
    }
    die 'native program not executable' unless -x $local->{program};
    my @workspace = stat($local->{directory});
    die 'private workspace permissions required' unless @workspace && $workspace[4] == $>
        && !($workspace[2] & 0077);
    for my $field (qw(genre_model_key moodtheme_model_key)) {
        die 'explicit pinned head required' unless defined($local->{$field}) && !ref($local->{$field})
            && $local->{$field} =~ /\A[A-Za-z0-9._:-]{1,128}\z/;
    }
    my %copy = map { $_ => $local->{$_} } qw(research_only experimental_guidance_opt_in
        experimental_preview_opt_in directory generation_directory music_root bliss_db program
        expected_generation timeout_ms genre_model_key moodtheme_model_key);
    return bless \%copy,$class;
}

sub descriptor {
    return {
        protocol_version=>1, provider_id=>'essentia',
        display_name=>'Bliss Guidance: Essentia (research)',
        settings_uri=>'plugins/EssentiaGuidance/settings/essentiaguidance.html',
        capabilities=>['essentia_genre','essentia_mood'], scopes=>['global_candidate'],
        settings_schema_version=>1,
        controls=>Plugins::EssentiaGuidance::ExperimentalControls::controls(),
        native_spi=>{
            provider_id=>'essentia-guidance',spi_version=>3,protocol=>'bliss-guidance-jsonl-v3',
            channels=>{essentia_genre=>'essentia_genre',essentia_mood=>'essentia_mood'},
            artifact_kinds=>['essentia-exact-track-keys-v1'],
            resource_kinds=>['essentia-feature-sqlite-v3'],
        },
    };
}

# The host identity and binding arrays must be identical in order and ID;
# live objects may change, so read both URL and URL-MD5 again.
sub _tracks {
    my ($context,$anchor) = @_;
    my ($ids,$bindings) = $anchor ? @$context{qw(anchors anchor_tracks)}
                                 : @$context{qw(candidates candidate_tracks)};
    my $max = $anchor ? 32 : 4095;
    die 'unsupported bounded frozen cohort' unless ref($ids) eq 'ARRAY'
        && ref($bindings) eq 'ARRAY' && @$ids == @$bindings && @$ids >= 1 && @$ids <= $max;
    my (%seen,@tracks);
    for my $i (0..$#$ids) {
        my ($id,$binding) = ($ids->[$i],$bindings->[$i]);
        die 'invalid frozen identity binding' unless ref($id) eq 'HASH' && ref($binding) eq 'HASH';
        for my $field (qw(candidate_id lms_urlmd5),($anchor ? 'anchor_id' : ())) {
            die 'mismatched frozen identity binding' unless defined($id->{$field}) && !ref($id->{$field})
                && length($id->{$field}) && defined($binding->{$field}) && !ref($binding->{$field})
                && $binding->{$field} eq $id->{$field};
        }
        die 'invalid frozen URL-MD5' unless $id->{lms_urlmd5} =~ /\A[a-f0-9]{32}\z/i;
        die 'duplicate frozen identity' if $seen{$id->{candidate_id}}++;
        my $track = $binding->{track};
        die 'live track identity drift' unless ref($track) && defined(eval {$track->url})
            && $track->url eq $id->{candidate_id} && defined(eval {$track->urlmd5})
            && $track->urlmd5 eq $id->{lms_urlmd5};
        push @tracks,$track;
    }
    return \@tracks;
}

# Only the already validated, provider-owned JSON options cross this
# boundary. Older JSON::XS in LMS cannot encode JSON::PP Boolean objects.
# Use the same backend as LMS's JSON::XS::VersionOneAndTwo wrapper when
# that backend is loaded; retain the PP-only offline helper contract.
# Never enable allow_blessed/convert_blessed or turn booleans into integers.
sub _host_options {
    my ($options) = @_;
    return $options unless $INC{'JSON/XS.pm'};
    my $decode = JSON::XS->can('decode_json') || JSON::XS->can('from_json')
        or die 'loaded host JSON backend cannot decode options';
    return $decode->(JSON::PP->new->utf8->encode($options));
}

sub native_config {
    my ($self,$policy,$context) = @_;
    die 'canonical frozen job and lease hook required' unless ref($context) eq 'HASH'
        && ref($context->{register_resource_lease_v1}) eq 'CODE';
    my $anchors = _tracks($context,1);
    my $candidates = _tracks($context,0);
    die 'generation identity cohort exceeds bound' if @$anchors + @$candidates > 4096;
    die 'host-selected channels required' unless ref($context->{selected_channels}) eq 'ARRAY'
        && @{$context->{selected_channels}};
    my %controls = (essentia_genre=>'genre_influence',essentia_mood=>'mood_influence');
    die 'host effective policy required' unless ref($policy) eq 'HASH';
    my ($zero,$active) = (0,0);
    for my $s (@{$context->{selected_channels}}) {
        die 'invalid host selection' unless ref($s) eq 'HASH'
            && defined($s->{channel}) && !ref($s->{channel}) && exists($controls{$s->{channel}})
            && defined($s->{weight}) && !ref($s->{weight})
            && "$s->{weight}" =~ /\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)\z/
            && $s->{weight} >= -1 && $s->{weight} <= 1;
        $s->{weight} == 0 ? $zero++ : $active++;
        # Lab's observer context selects all supported channels at zero,
        # even when stored effective percentages are nonzero. The host
        # owns mode/selection; the factory only prepares requested heads.
        # Active selections still have to match the effective percentage.
        my $effective = $policy->{$controls{$s->{channel}}};
        die 'host selection and effective control disagree' unless defined($effective)
            && !ref($effective) && "$effective" =~ /\A-?\d+\z/
            && $effective >= -100 && $effective <= 100
            && ($s->{weight} == 0 || abs($effective/100 - $s->{weight}) < 1e-12);
    }
    # The pinned Lab contract emits either all-zero observation selections
    # or all-nonzero active selections for one provider, never a mixture.
    die 'mixed observation and active host selection' if $zero && $active;
    my $bundle = Plugins::EssentiaGuidance::V3GenerationBundle::assemble_pilot_bundle(
        %$self, media_dirs=>[$self->{music_root}], job_id=>$context->{job_id},
        anchors=>$anchors, host_anchors=>$context->{anchors}, candidates=>$candidates,
        selected_channels=>$context->{selected_channels},
    );
    my $host_options;
    my $ok = eval {
        _tracks($context,1); _tracks($context,0);
        die 'generation differs from local pin' unless
            $bundle->{resources}[0]{consistency}{generation} eq $self->{expected_generation};
        $host_options = _host_options($bundle->{options});
        1;
    };
    unless ($ok) {
        Plugins::EssentiaGuidance::V3GenerationBundle::release_after_reap($bundle,readers_reaped=>1);
        die 'frozen job or generation changed before registration';
    }
    my $config = {
        id=>'essentia-guidance', spi_version=>3, program=>$self->{program}, argv=>[],
        timeout_ms=>0+$self->{timeout_ms}, options=>$host_options,
        artifacts=>$bundle->{artifacts}, resources=>[], resources_v3=>$bundle->{resources},
    };
    # Once registration is attempted, only the canonical lifecycle settles it.
    Plugins::EssentiaGuidance::V3GenerationBundle::register_host_lease($bundle,$context);
    return $config;
}

1;
