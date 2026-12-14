package EssentiaCILabProbe;
# Disposable CI only. No plugin initialization, player or queue mutation.
use strict;
use warnings;
use JSON::PP ();
use Digest::SHA;
use Scalar::Util qw(blessed);
use Time::HiRes ();
use Slim::Schema ();
use Slim::Utils::Timers ();
use Slim::Utils::Prefs;
use Slim::Utils::Log;
use Plugins::EssentiaGuidance::FeatureGeneration ();
use Plugins::EssentiaGuidance::Provider ();

my $root='/probe';
my $json=JSON::PP->new->canonical->utf8;
my ($deadline,$stage,$finished);
my (@objects,@wire,@reply,@transport);
my ($gen,$private,$digest,@source_hash);
my ($prefs,$original_payload,$original_diagnostics,$original_score);
sub check { die "$stage: $_[1]" unless $_[0] }
sub sha {
    open my $f,'<:raw',$_[0] or die 'hash input';
    my $s=Digest::SHA->new(256)->addfile($f)->hexdigest;
    close $f; return $s;
}
sub save {
    my ($path,$data)=@_;
    open my $f,'>:raw',"$root/$path.tmp" or die 'write result';
    print {$f} $json->encode($data); close $f or die 'close result';
    rename "$root/$path.tmp","$root/$path" or die 'publish result';
}
sub finish {
    my ($result)=@_;
    return if $finished++;
    save('result.json',$result);
}
sub guarded {
    my ($code)=@_;
    return if $finished;
    eval { $code->(); 1 } or do {
        warn "Essentia Lab CI probe failed: $@";
        finish({status=>'FAIL',stage=>$stage,error=>substr("$@",0,500)});
    };
}
sub start {
    return unless ($ENV{ESSENTIA_CI_LAB_PROBE}||'') eq 'true';
    $deadline=Time::HiRes::time()+300;
    save('lms-ready',{ready=>JSON::PP::true});
    Slim::Utils::Timers::setTimer(__PACKAGE__,Time::HiRes::time()+1,\&poll);
}
sub poll {
    if (!-f "$root/request.json") {
        Slim::Utils::Timers::setTimer(__PACKAGE__,Time::HiRes::time()+1,\&poll)
            if Time::HiRes::time()<$deadline;
        return;
    }
    guarded(\&begin_probe);
}
sub begin_probe {
    $stage='actual_catalog_objects';
    open my $f,'<:raw',"$root/request.json" or die 'request unavailable';
    my $n=read($f,my $bytes,65537); close $f;
    check(defined($n) && $n<=65536,'request bound');
    my $req=$json->decode($bytes);
    check(ref($req->{tracks}) eq 'ARRAY' && @{$req->{tracks}}==3,'three fixture tracks');
    my @names=qw(seed.wav candidate-a.wav candidate-b.wav);
    for my $i (0..2) {
        my $r=$req->{tracks}[$i];
        check($r->{lms_track_id}=~/\A[1-9][0-9]*\z/,'track ID');
        my $t=Slim::Schema->find('Track',0+$r->{lms_track_id});
        check(blessed($t) && $t->isa('Slim::Schema::Track'),'actual LMS object');
        check($t->url eq $r->{source_url} && $t->path eq "/music/essentia-staging/$names[$i]",'catalog binding');
        check($t->urlmd5=~/\A[a-f0-9]{32}\z/i,'URL-MD5');
        push @objects,$t;
    }
    $stage='load_pinned_lab';
    # Load the actual Lab module, not its initPlugin (no player/mixer setup).
    # All modules and dependencies are the real ones; no Perl stubs.
    unshift @INC,$root;
    require Plugins::BlissMixerLab::Plugin;
    require Plugins::BlissMixer::CandidateSelection;
    require Slim::Networking::SimpleAsyncHTTP;
    Slim::Utils::Log->setLogLevelForCategory('plugin.blissmixerlab','DEBUG');
    Slim::Utils::Log->setLogLevelForCategory('network.asynchttp','DEBUG');
    Slim::Utils::Log->setLogLevelForCategory('network.asyncdns','DEBUG');
    Slim::Utils::Log->reInit();
    $prefs=preferences('plugin.blissmixerlab');
    $stage='configure_research_generation';
    @source_hash=map {sha("$root/$_")} qw(bliss.sqlite features.sqlite mixer.sqlite);
    $private="$root/work/lab-private";
    mkdir($private,0700) or die 'private workspace';
    $gen=Plugins::EssentiaGuidance::FeatureGeneration::publish_generation(
        source_db=>"$root/features.sqlite",directory=>$private,offline_import=>1);
    $digest='sha256:'.sha("$gen/features.sqlite");
    Plugins::EssentiaGuidance::Provider::configure_research_v3({
        research_only=>1,experimental_guidance_opt_in=>1,experimental_preview_opt_in=>1,
        persistent_storage_confirmed=>1,root_witness_confirmed=>1,
        directory=>$private,generation_directory=>$gen,music_root=>'/music',
        bliss_db=>"$root/bliss.sqlite",program=>"$root/provider",expected_generation=>$digest,
        timeout_ms=>1500,genre_model_key=>'genre-fixture',moodtheme_model_key=>'moodtheme-fixture',
    });
    # Transparent instrumentation: call upstream functions unchanged, capture
    # their actual payload/response and artifact existence. No fake HTTP.
    $original_payload=\&Plugins::BlissMixerLab::Plugin::_guidanceHostPayload;
    $original_diagnostics=\&Plugins::BlissMixerLab::Plugin::_dispatchGuidanceDiagnostics;
    $original_score=\&Plugins::BlissMixerLab::Plugin::_scoreGuidanceThroughMixerAsync;
    {
        no warnings 'redefine';
        *Plugins::BlissMixerLab::Plugin::_guidanceHostPayload=sub {
            my $p=$original_payload->(@_);
            my $artifact=$p->{provider}{artifacts}[0]{path};
            push @wire,{payload=>$json->decode(Plugins::BlissMixerLab::Plugin::to_json($p)),artifact_before=>-f $artifact ? 1:0};
            return $p;
        };
        *Plugins::BlissMixerLab::Plugin::_scoreGuidanceThroughMixerAsync=sub {
            my @args=@_;
            my $callback=$args[5];
            $args[5]=sub {
                my $response=$_[0];
                push @transport,{type=>'callback',valid=>$response->{valid}?1:0,
                    diagnostic=>substr($response->{diagnostic}||'',0,400)};
                return $callback->(@_);
            };
            my $ok=eval {$original_score->(@args);1};
            unless ($ok) {
                my $error=$@;
                push @transport,{type=>'exception',diagnostic=>substr("$error",0,400)};
                die $error;
            }
        };
        *Plugins::BlissMixerLab::Plugin::_dispatchGuidanceDiagnostics=sub {
            my ($provider,$response)=@_;
            my $artifact=$wire[-1]{payload}{provider}{artifacts}[0]{path};
            push @reply,{response=>$json->decode(Plugins::BlissMixerLab::Plugin::to_json($response)),artifact_at_response=>-f $artifact ? 1:0};
            return $original_diagnostics->(@_);
        };
    }
    run_case(0);
}
my @cases=(
    {name=>'disabled',enabled=>0,observe=>1,genre=>0,mood=>0},
    {name=>'observer',enabled=>1,observe=>1,genre=>0,mood=>0},
    {name=>'observer_override',enabled=>1,observe=>1,genre=>-75,mood=>90},
    {name=>'active',enabled=>1,observe=>0,genre=>20,mood=>20},
);
my @results;
sub run_case {
    my ($i)=@_;
    return validate() if $i>=@cases;
    my $c=$cases[$i];
    $stage=$c->{name};
    $prefs->set('guidance_provider_state',{schema_version=>1,providers=>{
        essentia=>{enabled=>$c->{enabled},overrides=>{genre_influence=>$c->{genre},mood_influence=>$c->{mood}}}}});
    $prefs->set('guidance_observation_providers',$c->{observe}?{essentia=>1}:{});
    my $ctx=Plugins::BlissMixerLab::Plugin::_genericGuidanceContexts();
    check(@$ctx==($c->{enabled}?1:0),'provider context count');
    my $active=Plugins::BlissMixerLab::Plugin::_hasActiveGenericGuidance($ctx);
    check(($active?1:0)==($c->{enabled}&&!$c->{observe}?1:0),'active selection classification');
    my $before=@wire;
    my $begin=Time::HiRes::time();
    Plugins::BlissMixerLab::Plugin::_runGenericGuidance(12001,$ctx,[$objects[0]],[@objects[1,2]],{},
        sub {!$finished},sub {
        my ($p)=@_;
        guarded(sub {
            check(ref($p) eq 'ARRAY','profiles array');
            check(@$p==($c->{enabled}&&!$c->{observe}?1:0),'observer must not contribute selection profiles');
            check(@wire==$before+($c->{enabled}?1:0),'actual wire count');
            if ($c->{enabled}) {
                check(@reply==@wire,'native response delivered; transport='.$json->encode(\@transport));
                my ($w,$r)=($wire[-1],$reply[-1]);
                my $payload=$w->{payload};
                my $response=$r->{response};
                check($w->{artifact_before} && $r->{artifact_at_response},'lease before authoritative response');
                check($response->{valid} && $response->{reader_lifecycle_v1} eq 'reaped','actual valid native reap');
                check(!-e $payload->{provider}{artifacts}[0]{path},'host settled job artifact');
                check(-f "$gen/features.sqlite",'generation retained');
                for my $flag (qw(experimental_guidance_opt_in experimental_preview_opt_in
                        large_snapshot_opt_in verified_head_coverage_opt_in)) {
                    check(JSON::PP::is_bool($payload->{provider}{options}{$flag})
                        && $payload->{provider}{options}{$flag},'actual wire boolean: '.$flag);
                }
                check(!@{$payload->{provider}{resources}},'empty legacy resources');
                check($payload->{provider}{resources_v3}[0]{consistency}{kind} eq 'snapshot','snapshot preserved');
                check($payload->{provider}{resources_v3}[0]{consistency}{generation} eq $digest,'generation digest preserved');
                check(@{$payload->{anchors}}==1 && @{$payload->{candidates}}==2,'exact cohort');
                check($payload->{anchors}[0]{anchor_id} eq 'seed-1','anchor ID');
                for my $j (0..2) {
                    my $id=$j==0?$payload->{anchors}[0]:$payload->{candidates}[$j-1];
                    check($id->{candidate_id} eq $objects[$j]->url && $id->{lms_urlmd5} eq $objects[$j]->urlmd5,'frozen wire binding');
                }
                check(@{$payload->{policy}{selected_channels}}==2,'both selected heads');
                for my $s (@{$payload->{policy}{selected_channels}}) {
                    check($s->{weight}==($c->{observe}?0:0.2),'host-owned weight');
                }
                my %signals;
                for my $s (@{$response->{v3_signals}}) {
                    check($s->{confidence}==1 && $s->{scope} eq 'global','confidence/scope');
                    check(!exists($signals{$s->{candidate_id}}{$s->{channel}}),'unique native signal');
                    $signals{$s->{candidate_id}}{$s->{channel}}=$s->{score};
                }
                my ($a,$b)=map {$_->url} @objects[1,2];
                check(@{$response->{v3_signals}}==3 && $signals{$a}{essentia_genre}>0.999
                    && $signals{$a}{essentia_mood}<-0.999 && $signals{$b}{essentia_genre}>0.999
                    && !exists($signals{$b}{essentia_mood}),'signed scores and stale-head abstention');
            }
            # Real Lab selection helper on identical admitted cohort; not
            # the full DSTM retrieval/player branch. Fixed random stream.
            my $selected=Plugins::BlissMixerLab::Plugin::_selectWeightedCandidates(
                [@objects[1,2]],1,0,undef,0,sub {0.41},undef,0,'ci-lab',
                undef,0,0,undef,$p);
            check(ref($selected) eq 'ARRAY' && @$selected==1,'one selected URL');
            push @results,{name=>$c->{name},profiles=>scalar(@$p),selected=>$selected,
                elapsed_ms=>int((Time::HiRes::time()-$begin)*1000)};
            Slim::Utils::Timers::setTimer(__PACKAGE__,Time::HiRes::time()+0.1,sub { guarded(sub {run_case($i+1)}) });
        });
    });
}
sub validate {
    $stage='final_validation';
    check(@results==4 && @wire==3 && @reply==3,'all cases completed');
    check($json->encode($results[0]{selected}) eq $json->encode($results[1]{selected})
        && $json->encode($results[0]{selected}) eq $json->encode($results[2]{selected}),'same controlled selection');
    my @maps;
    for my $r (@reply) {
        my %map;
        for my $s (@{$r->{response}{v3_signals}}) {
            $map{join('|',@$s{qw(candidate_id channel)})}=[@$s{qw(score confidence)}];
        }
        push @maps,$json->encode(\%map);
    }
    check($maps[0] eq $maps[1] && $maps[0] eq $maps[2],'identical native signals across weights');
    check(sha("$gen/features.sqlite") eq substr($digest,7),'generation bytes unchanged');
    my @after=map {sha("$root/$_")} qw(bliss.sqlite features.sqlite mixer.sqlite);
    check(join(':',@source_hash) eq join(':',@after),'source databases unchanged');
    my @jobs=glob("$private/essentia-generation-job-*");
    check(!@jobs,'all job directories released');
    # No real library/player, no raw identities or paths in result.
    delete $_->{selected} for @results;
    finish({status=>'PASS',actual_lms_track_objects=>3,real_lab_http_requests=>3,
        native_reaped=>3,observer_profiles=>0,active_profiles=>1,
        identical_native_signals=>JSON::PP::true,controlled_selection_equal=>JSON::PP::true,
        frozen_identity_and_digest_preserved=>JSON::PP::true,
        source_databases_unchanged=>JSON::PP::true,all_job_artifacts_released=>JSON::PP::true,
        generation_retained=>JSON::PP::true,cases=>\@results,full_dstm_test=>JSON::PP::false});
}
1;
