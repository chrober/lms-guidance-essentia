#!/usr/bin/env perl
# Explicit offline inspection, not an installed plugin endpoint.
use strict;
use warnings;
use Getopt::Long qw(GetOptions);
use JSON::PP ();
use Plugins::EssentiaGuidance::GenerationProfiles ();

my %a;
GetOptions(\%a,'generation-directory=s','genre-model-key=s','moodtheme-model-key=s',
    'experimental-preview-opt-in','offline-inventory') or die "invalid arguments\n";
die "explicit offline inventory required\n" if @ARGV || !$a{'offline-inventory'};
my %args=(generation_directory=>$a{'generation-directory'},offline_inventory=>1,
    experimental_preview_opt_in=>$a{'experimental-preview-opt-in'}?1:0);
for my $m (qw(genre moodtheme)) {
    $args{$m.'_model_key'}=$a{$m.'-model-key'} if exists($a{$m.'-model-key'});
}
my $r=Plugins::EssentiaGuidance::GenerationProfiles::inspect_generation(%args);
print JSON::PP->new->canonical->pretty->utf8->encode($r);
