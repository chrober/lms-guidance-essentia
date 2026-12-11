package Plugins::EssentiaGuidance::ExperimentalControls;

use strict;
use warnings;

# Provider-specific semantic declarations for the future canonical v3 adapter.
# NOT registered by Provider.pm. The generic host resolves sparse overrides,
# converts percentages to weights, negotiates policies and applies influence.
# No provider-local weight math or alternate settings persistence.
sub controls {
    return [
        {
            key => 'genre_influence', type => 'integer', render_as => 'slider',
            minimum => -100, maximum => 100, step => 1, factory_default => 0,
            host_overridable => 1, guidance_channel => 'essentia_genre',
            label => 'Genre influence',
            help => 'Positive favors similar genre profiles; negative favors contrasting profiles. Experimental.',
        },
        {
            key => 'mood_influence', type => 'integer', render_as => 'slider',
            minimum => -100, maximum => 100, step => 1, factory_default => 0,
            host_overridable => 1, guidance_channel => 'essentia_mood',
            label => 'Mood influence',
            help => 'Positive favors similar mood profiles; negative favors contrasting profiles. Experimental.',
        },
    ];
}

sub factory_defaults {
    return { map { $_->{key} => $_->{factory_default} } @{controls()} };
}

1;
