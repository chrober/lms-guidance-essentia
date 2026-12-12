use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/..";
require 'EssentiaGuidance/ExperimentalControls.pm';
require 'EssentiaGuidance/Provider.pm';
my $controls = Plugins::EssentiaGuidance::ExperimentalControls::controls();
is_deeply([map { $_->{guidance_channel} } @$controls],
    [qw(essentia_genre essentia_mood)], 'exact native channel IDs');
is_deeply(Plugins::EssentiaGuidance::ExperimentalControls::factory_defaults(),
    {genre_influence=>0,mood_influence=>0}, 'zero independent factory defaults');
for my $c (@$controls) {
    is_deeply([@$c{qw(type render_as minimum maximum step host_overridable)}],
        ['integer','slider',-100,100,1,1], 'shared signed control convention');
}
$controls->[0]{factory_default}=100;
is(Plugins::EssentiaGuidance::ExperimentalControls::factory_defaults()->{genre_influence},
    0,'returned declarations do not mutate factory defaults');
is_deeply(Plugins::EssentiaGuidance::Provider::guidance_provider_descriptor_v1()->{controls},
    [], 'not registered in legacy host descriptor');
ok(!Plugins::EssentiaGuidance::Provider::guidance_provider_status_v1()->{available},
    'normal factory stays unavailable');
done_testing();
