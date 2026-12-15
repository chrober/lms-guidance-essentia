# Frozen Lab job context: bounded research factory

Lab 848c8e5bb4b423fd18550ad66ae913da6dbc15d0 introduced the frozen job context; the composed gate now pins 28bb71e53ae6136dbddab500aa2cfb525041c353. Lab passes job_id,
frozen anchors/candidates, original Track bindings and selected policies
before native configuration. This closes the missing job-context gate
described in the [earlier audit](canonical-v3-lease-audit-2026-12-12.md).
The native provider uses the exact-key artifact; absent database_file
in the host wire identity is supported. Preserve host's frozen wire
identities; no substitution, additional candidate admission or policy
resolution in the provider.

V3HostFactory checks both frozen arrays against original live objects
(URL and 32-hex LMS URL-MD5, in order), before and after bounded bundle
construction. Existing V3GenerationBundle verifies canonical root,
exact Bliss eligibility and matching current feature pins/state/file
size. Mixed or missing heads abstain. No claim of source audio byte
attestation or joint catalog-generation proof. The caller must attest
the root relationship, closed Bliss copy, persistent owner-controlled
workspace, local native executable and explicit generation/model pins.
The generation digest in the bundle must equal the configured pin;
native provider verifies actual generation bytes. No live scanner DB.

The factory is reachable through existing Provider.pm methods after
an explicit **process-local** configure_research_v3 call by a trusted
local owner. No startup call, preference, web action, environment
variable or automatic activation; normal unconfigured discovery remains
unavailable with unchanged v2 placeholder. The existing controls are
declared only in configured research mode, both default zero. No
normal deployment mechanism or permissions UI. Configuration fields:
research_only=1, experimental_guidance_opt_in=1,
persistent_storage_confirmed=1, root_witness_confirmed=1, explicit
experimental_preview_opt_in 0/1, canonical absolute directory (private
mode, owned by the running user), generation_directory, music_root, bliss_db, program, exact
expected_generation (sha256:...), genre_model_key, moodtheme_model_key,
timeout_ms 100..1500. Caller-owned proof/flags are not independent
provenance verification. No per-job configuration overrides.

Factory returns empty legacy resources plus exact resources_v3,
options, artifacts and canonical lease registration. No selected_channels
in returned config: the host owns those. For active channels check the selected
weight against its effective host percentage. The pinned Lab observation
contract (5a0e777 and 28bb71e) supplies all-zero bounded-influence selections,
including when stored effective controls are nonzero. Accept these as head
requests without changing any weights, enabling native scoring for observation.
Reject mixed zero/nonzero selections (not emitted by this Lab contract). No
provider-side observation preference or automatic enablement. No release without authoritative
reader lifecycle. Uncertain registration/transport outcomes retain files.

Current pinned mixer sends a single score request, native active provider
supports 1..200 candidates and 1..32 anchors. Reject larger cohorts before
preparation; never truncate or split behind the host's back. Generic
batching and native session reuse remain separate host work. Native
preparation hashes the full generation, so even the 1500 ms bounded
research deadline does not prove real-library feasibility.

CI adds a composed integration gate with the real Lab adapter/discovery,
canonical lease registry, unchanged actual mixer guidance::score,
actual native child and synthetic SQLite/Track fixtures. A test driver
bridges the synchronous call instead of actual HTTP/Lyrion and uses
the host's frozen wire identities. It tests positive results, generation
digest transport, exact head coverage, real lifecycle settlement, no
source writes and refusal of mismatched/overlarge cohorts. Full
Lab/Lyrion process, physical Pi test, persistent local configuration and
crash reconciliation remain open.

## Observation qualification extension

The composed gate now exercises active and all-zero observation selections
with zero and nonzero stored controls using the actual pinned adapter and
native host. It checks matching raw scores/confidences, frozen identities,
empty legacy resources, preserved snapshot digest, retention on missing or
unconfirmed lifecycle and cleanup only after native reap. Actual Lab runner
consumes those real results: observer-only profiles empty, observations
nonzero with zero contribution, mixed active selection profiles unchanged.
The test uses synthetic Track objects and synchronous test transport glue,
not the actual Plugin.pm HTTP callback, preference resolution, debug logger,
playlist path or asynchronous Lyrion lifecycle. No full end-to-end passivity
claim. Existing active gate and real-Lyrion Track-object staging were green
at 24ea354; fresh CI required for this increment. Full-library hashing,
200-candidate single-score limit, timing/side-effect isolation and orphan
lease reconciliation remain separate gates. Observation logs can contain
private candidate URLs; do not share raw real-library logs.

## In-process random-number isolation

Per-job creation previously used File::Temp::tempdir/tempfile. Perl's
File::Temp can consume the process-global rand stream, changing subsequent
host random selection even when influence is zero. Replace only this job
preparation path with atomic mkdir(0700), collision retries using a hashed
process/time/serial/job token (no rand), and an exclusive artifact creation
(0600, then sealed 0400). Names are not secrets; the owner-private workspace
is required. Offline generation publication is unchanged. The regression
seeds Perl RNG and compares the next value with and without bundle/factory
preparation and confirmed cleanup. This covers the measured RNG side effect,
not all possible provider callbacks, Track methods, host logging, or async
timing effects. Do not equate RNG neutrality with end-to-end passivity.

## Real Lab HTTP staging gate

All seven earlier jobs passed at 09cd8b1 (provider run 49339656161,
real-Lyrion run 49339656168), including active/observation native results
and RNG neutrality. The next matrix phase uses the official pinned Lyrion
container, actual catalog Track objects, pinned Lab 28bb71e source, actual
unmodified mixer 7e330f3 listening on loopback in the same container network
namespace, and the pinned native Essentia process. The mixer uses a
synthetic separate startup DB and Ubuntu 24.04 runtime container (tag,
not digest-pinned); both processes share the private fixture mount and UID.
No external service, production config or player. Load Lab's actual module
without initPlugin (which would register DSTM and start other services).
Call real preference resolution, generic async HTTP path, transparent
payload/response instrumentation, real registry settlement and actual Lab
selection helper on the same admitted cohort with fixed RNG callback.
Disabled, observer zero, observer with nonzero stored controls, active cases;
verify zero selection profiles, signed native scores, identical signals,
lease and identity/digest preservation, unchanged bytes and actual debug
log. This is a bounded real Lyrion/Lab HTTP guidance gate, not the full
DSTM retrieval/queue/player pipeline or proof of timing isolation. CI pending.

## Batching update (2026-12-14)

The earlier 200-candidate **cohort** limit is superseded by negotiated
bounded_score_batches_v1: SPI 2c22d85, mixer 3f6997b, native provider
5e78e820e6c86eeb51c8bc60265cb62011192e3f. The provider manifest advertises 200 per score, not per job.
The factory keeps the existing 4096 total identity cap (anchors plus
candidates), max 32 anchors, 4 MiB artifact bound and snapshot lease.
No provider-side truncation, no host policy rewriting. The composed
fixture now passes 401 candidates with scoreable tracks at positions
201 and 401, compares exact scores/coverage and zero-weight observation
against the small reference, and retains the same digest and lifecycle
assertions. It calls the actual mixer scoring function; transport glue
is not the real HTTP callback. The upstream mixer transcript test checks
one prepare, batch lengths and invalid later batch rejection. Later-batch
non-log diagnostics are not complete; do not infer total coverage from
first-batch details or sum cumulative provider request counters.
The prior HTTP test at b1d72d5 failed with no native response delivered
in observer case (run 49341477917); no end-to-end passivity claim.
New CI uses the batching pins. Preparation budget, optimizer batching,
Pi and full DSTM qualification are still open.

Composed batching gate passed at 592d510 (run 49345760952, 369
assertions across three test files). All seven expected signals including
positions 201 and 401 passed exact identity/score/confidence checks in
both active and observation cases; resource digest and release passed.
The real-Lyrion HTTP probe still failed before a native response
(run 49345760949, observer case). No cause established from the original
bounded logs; add transparent callback/exception capture and actual
server.log collection. This is diagnostic instrumentation, not a bypass
or production fix. Repin native test inputs to 64c0a1e8cf8aaaade73ce538eedc52ea7eb269a4 (format/harness changes only).

## LMS JSON encoder compatibility

Run 49346551709 isolated the actual HTTP failure to Lab Plugin.pm line
2091: JSON::XS rejected blessed JSON::PP booleans (before POST). The
factory now converts only its already validated native options through
the loaded XS decoder, preserving genuine booleans; offline bundles
remain PP-based. No global JSON settings, host changes, arbitrary blessed
serialization or weakening of explicit opt-ins. Conversion happens before
lease registration so a failure can clean up the unlaunched job. The
composed test uses XS for the native request and tests false as well as
true. Real LMS instrumentation captures JSON using Lab's actual encoder
without altering the payload and verifies the four wire booleans.
Re-pin the native provider to 448519e (distribution inventory review,
all five native workflows successful). Fresh HTTP CI required.

## Qualified real HTTP path and scale gate (2026-12-14)

The JSON XS conversion at 67716d3 fixed the real Lab HTTP failure.
Run 49356447357/job 151891444638 passed actual LMS catalog Track objects,
actual async HTTP, valid positive/negative native observations and debug
logging, exact frozen bindings/digest, confirmed reap cleanup, and equal
controlled selection. Tiny fixture end-to-end single samples 37/33/35 ms
(observer/override/active); disabled 2 ms. No Pi performance inference.
All five staging jobs and all three composed jobs passed.

Add a separate large-cohort matrix phase with 402 real scanned synthetic
WAV Track objects (one anchor, 401 admitted candidates) and a synthetic
indexed feature database of 65,136 two-head track records. Background
rows are not audio files, not Lyrion objects and never admitted; this is
not a production-schema or real-audio benchmark. Actual fixture signals
are present in all three score batches (801 expected signals including
negative Mood at positions 201 and 401; one stale head withheld). Require
all identities, exact signed scores, native reap, observation/active
agreement, debug logging, unchanged source bytes, unchanged controlled
selection. Preserve the small existing gate. Large phase uses release
native builds; small phase debug builds. Report actual generation bytes,
once-only publication ms, real factory ms, combined HTTP/native response
ms and end-to-end case elapsed ms. These timings include test observation
instrumentation and are single samples without forced cache eviction;
not a per-native-stage decomposition, full DSTM or Pi/NAS qualification.
No deadline relaxation. Fresh CI required.

## Scaled HTTP result and transport boundary (2026-12-14)

At b012b99 all three provider jobs and five smaller Lyrion matrix
phases passed. The large HTTP job 151896553173 (run 49357785369)
failed at the first observer: `413 Payload Too Large`, valid=false,
no native response. Actual mixer 3f6997b pins Actix Web 3.3.3 and
registers `/api/guidance/score` with web::Json<GuidanceHostRequestV1>
without a route-specific JsonConfig limit. This is a generic transport
boundary; do not truncate the admitted cohort, weaken identities, send
independent HTTP batches or infer not_started from an unversioned HTTP
error. Keep the scale gate failing until the generic host supports it.
The next run captures exact encoded body byte count and retained-artifact,
generation digest and neutral-profile evidence on the failure path;
no host modifications or bypass. Separate small debug fixture measured
33/33/30 ms end-to-end (observer/override/active), 2/3/2 ms factory,
22/20/20 ms HTTP/native, 28,672-byte generation. Large-scale latency
remains unqualified. Native Release benchmark 49358406437 passed on a
77,774,848-byte synthetic generation: 1/32 anchor median native session
65.066/78.433 ms, prepare 51.105/51.449 ms, independent hash 49.776 ms.
ARM64 cloud qualification is next, not Pi or NAS performance proof.

### Confirmed large HTTP failure evidence

Run 49371298929/job 151944522316: 401 candidates, 98,221 encoded
request bytes, HTTP 413, no response_version or reader_lifecycle,
valid=false, no selection profiles, artifact and generation retained,
generation digest unchanged. All five smaller matrix jobs and all
three provider jobs passed. The large gate remains intentionally red;
no truncation or HTTP workaround. Shared mixer/Lab/SPI pins remained
3f6997b/28bb71e/2c22d85 at audit. Native ARM64 measurement on Neoverse-N2
confirmed preparation dominated by full digest verification, not by
scoring. See native run 49371184159. No production or Pi claim.

## Compact consumer generation — next gated work

Native physical paired research at bliss-guidance-essentia 0348658
confirmed 301387776 -> 95600640 bytes, 3.13x faster Prepare (~811/815 ms
for 1/32 anchors), bitwise equal score/confidence for 401 candidates.
See its docs/guidance-consumer-projection-research.md for complete
scope, measurements and limitations. Actual host deadline and parity
not exercised; one of six compact SSH sessions exceeded 1500 ms.
Do not treat this as host qualification or change the deadline.

The next implementation is an opt-in offline compact generation import
under FeatureGeneration, not a per-job projection. See
[publication contract](compact-generation-publication-contract.md).
Existing full-copy path remains default. No generic host changes;
401-candidate HTTP 413 at mixer 3f6997b remains separate.
