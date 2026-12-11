package Plugins::EssentiaGuidance::V3ExperimentalBundle;

use strict;
use warnings;
use JSON::PP ();
use Plugins::EssentiaGuidance::ImportedSidecarPilot ();
use Plugins::EssentiaGuidance::V3PassiveBundle ();

# Trusted explicit offline pilot only. NOT a discovery factory or runtime.
# Ownership/cleanup remains with the caller until all readers are reaped.
sub assemble_pilot_bundle {
    my (%arg) = @_;
    die 'explicit experimental guidance opt-in required'
        unless defined($arg{experimental_guidance_opt_in})
            && !ref($arg{experimental_guidance_opt_in})
            && "$arg{experimental_guidance_opt_in}" eq '1';
    die 'ambiguous passive/experimental options'
        if grep { exists($arg{$_}) } qw(passive_only model_id metric expected_model_key);
    my $selected = $arg{selected_channels};
    die 'one or two explicit channel selections required'
        unless ref($selected) eq 'ARRAY' && @$selected >= 1 && @$selected <= 2;
    my %channel_model = (essentia_genre => 'genre', essentia_mood => 'moodtheme');
    my (@models, @selection, %seen, %options);
    for my $entry (@$selected) {
        die 'invalid selected channel'
            unless ref($entry) eq 'HASH' && keys(%$entry) == 3
                && defined($entry->{channel}) && !ref($entry->{channel})
                && exists($channel_model{$entry->{channel}}) && !$seen{$entry->{channel}}++
                && defined($entry->{policy}) && $entry->{policy} eq 'bounded_influence'
                && defined($entry->{weight}) && !ref($entry->{weight})
                && "$entry->{weight}" =~ /\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)\z/
                && $entry->{weight} >= -1 && $entry->{weight} <= 1;
        my $model = $channel_model{$entry->{channel}};
        my $key = $arg{"${model}_model_key"};
        die 'missing pinned channel model key' unless defined($key) && !ref($key)
            && $key =~ /\A[A-Za-z0-9._:-]{1,128}\z/;
        push @models, {model_id => $model, expected_model_key => $key};
        push @selection, {channel => $entry->{channel}, policy => 'bounded_influence',
            weight => 0 + $entry->{weight}};
        $options{"${model}_model_key"} = $key;
    }
    my $first = shift @models;
    my $bundle = Plugins::EssentiaGuidance::ImportedSidecarPilot::_assemble_pilot_bundle(
        \@models, %arg, %$first, passive_only => 1, metric => 'affine_centered_cosine_v1');
    $bundle = Plugins::EssentiaGuidance::V3PassiveBundle::_seal_bundle($bundle);
    $options{experimental_guidance_opt_in} = JSON::PP::true;
    $options{experimental_preview_opt_in} = $bundle->{options}{experimental_preview_opt_in};
    $bundle->{options} = \%options;
    $bundle->{selected_channels} = \@selection;
    $bundle->{passive_only} = JSON::PP::false;
    return $bundle;
}

1;
