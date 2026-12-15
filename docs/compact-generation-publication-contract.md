# Compact generation publication contract (research gate)

## Evidence and boundary

The real physical source/projection A/B passed on Pi 4B with 401
candidates, 1/32 anchors, 12 sessions, 800 signals per session and
bitwise score/confidence parity. Projection 91.17 MiB vs original
287.43 MiB, prepare median 810.859/814.676 ms vs
2535.672/2548.414 ms. Detailed evidence is in native repo
bliss-guidance-essentia at 0348658, docs/guidance-consumer-projection-research.md.
Do not rerun the standalone native test as a prerequisite to this
offline publication work. Actual host deadline/parity remain open.

## Proposed import contract

Keep existing FeatureGeneration::publish_generation full-copy
behaviour and acquire/resource/release_after_reap compatibility.
Add a distinct explicitly research-opted-in offline entrypoint for
compact generations. Do not silently substitute the format or
make it the default. The operator owns closed source and projection
inputs; absence of SQLite companions is not an immutable-source
attestation. No scanner interruption or automatic publication.

Initial route: workstation generates projection (the qualified
Python research script); verify at publication independently using
DBI/SQLite or equivalent existing provider infrastructure. No Python
dependency on Pi or native runtime. A supplied research JSON report
is not sufficient evidence by itself. Compare the three complete
consumer tables' projected columns, primary-key ordering, SQLite
storage classes and values including exact BLOB bytes. No filtering
by model pin, stale state, conflicts, invalid/missing heads or Bliss
eligibility. Preserve all rows and model metadata; refuse malformed
schemas, duplicate/null identity keys, drift, extra/missing consumer
rows or any parity mismatch. Use read-only transactions, bounded
streaming row comparison, pre/post source and projection digests and
stamps, no sidecars. Do not invent a trust claim about audio bytes or
catalog identity. Validate the actual private copy that will be sealed,
not merely the caller's projection pathname. Seal only after parity
and source stability checks. No request-path full source read/hash.

Record source digest and actual projected-byte digest as distinct
immutable identities, projection schema/version and verification
method/row counts in bounded generation metadata. Bind metadata to
publication; retain original source provenance outside the compact
database. Canonical SPI snapshot generation must be the projected
bytes' SHA-256, never the source hash. Native full SHA-256 Prepare
check unchanged. A source change produces a new offline publication;
do not overwrite existing generation. Source relationship evidence
must not be lost at acquire; expose for audit without adding new
generic resource types. Retain prior v1 manifest compatibility,
explicitly validate new manifest schema if introduced.

Use the existing cooperative shared lease, unique private directory,
resource descriptor, authoritative native lifecycle and release
callback. Preserve private files on unconfirmed reader reap. No new
automatic GC or trust in SSH process exit as remote reap. Keep
normal discovery disabled and maintain existing preview consent.
Do not run projection inside V3HostFactory or alter its admitted
frozen cohort. Full original source remains operator-owned.

## Qualification gates

1. Synthetic full analyser-schema/retired/stale/conflicting/missing
   fixtures: exact DBI consumer-row and SQLite type parity, independent
   copy/digest checks, reject modified BLOB, missing/extra rows, wrong
   expected source/projection digest, companions and malformed manifest.
2. Actual V3GenerationBundle and V3HostFactory mapping parity:
   identical frozen identities, allowed_models, abstention, exact
   scores/confidence, all-zero observer and active bounded selection
   across full and compact publication. Existing native binary suffices.
3. Lease/regression: old generation remains available under concurrent
   new publication; authoritative reaped/not_started release only,
   uncertainty retains resources; no source mutation and no runtime
   Python. Existing full-copy publication regression stays mandatory.
4. Actual 401-candidate HTTP test only after generic host resolves
   413 on full frozen payload; no splitting/truncating or workaround.
   Measure factory, transport/native, selection and end-to-end budget.
5. Explicit physical passive Lab pilot only after all gates pass and
   operator authorizes. No release, main merge, live plugin activation
   or timeout relaxation as part of this design.

This document is a design/qualification gate, not implemented
compact publication, host parity or production readiness.

## Implemented offline publisher — 2026-12-15

FeatureGeneration::publish_compact_generation requires offline_import=1,
research_only=1, closed_snapshots_confirmed=1, source_db, projection_db,
private owner directory and explicit expected_source_generation /
expected_projection_generation (both sha256:...). The verified source and
private copied projection are compared using DBI read-only transactions,
streaming ordered typed rows with exact SQLite text/blob bytes, decimal
integer strings and binary64 real comparisons; fields above 1 MiB or
non-text keys refuse publication rather than silently filtering. Source
consumer declared affinities, ordered primary keys and implicit BINARY
collation must match; destination must have exactly the research
exporter's three WITHOUT ROWID tables. Pre/post complete digests and
stamps, quick_check, no companion files, source stability and output
size reduction are required. No runtime source read; only the sealed
projection is leased. Compact manifest schema
`essentia-owned-compact-generation-v1` records source and projection
bytes/digests, verification method and exact row counts; accessor returns
a copy. Compact mode/owner and bounded manifest digest checked under
a held lease. These checks are cooperative and do not authenticate a
malicious owner or prove audio/catalog provenance. Existing v1 writer
and canonical SPI resource remain unchanged; v1 cannot carry compact
metadata. Source/projection remain owner-owned and closed.

Tests first passed at 6d9aab66: provider run 49593420212 all three jobs,
helper job 152716973691 (427 tests; 138 additional staging contract tests),
actual v3 job 152716974079 (487 tests). Full/compact frozen identities,
coverage and exact-key artifact equal; actual native reader and actual
Lab adapter + canonical mixer guidance::score driver both pass 401
candidates with exact decoded signals/confidences for active and
observation. Canonical resource registry retains on missing/uncertain
lifecycle and releases on confirmed reap. This is the synchronous
composed test, not actual HTTP or physical host deadlines. Subsequent
hardening uses the exact pinned analyser v3 storage/history DDL and
adds schema affinity/collation, retired track, manifest drift and active
profile parity tests. New CI pending. No new native build, target test,
main merge, deployment or default change.

## Staging transport extension

At 40155f9 the hardened provider CI 49594642812 passed all three jobs,
including 493 composed-contract assertions (job 152721167697).
Add a separate actual-lab-compact-generation-http matrix phase:
actual official LMS process, three scanned Track objects, two admitted
candidates, 65136 synthetic feature catalog rows per head (background
rows have no audio or LMS objects), independent CI projection exporter,
real Perl compact publisher and canonical resource lease. Verify source
and compact digests, verified row counts, actual projection size >4 MiB,
all three real HTTP requests, expected three signals including stale
Mood abstention, unchanged selection under observation, authoritative
reap and unchanged input/generation bytes. Release build on both sides.
No runtime Python, new native dependency, actual user data or Pi.
The original actual-lab-large-cohort-http 401-candidate gate remains
unchanged and must not be interpreted as passing; small HTTP cohort
is intentionally a separate qualification, not a workaround for 413.
The new staging matrix is pending CI.

## Staging result and guidance handoff (2026-12-15)

At cbbea257, all three provider jobs (49595485972) passed. Actual
Lyrion compact HTTP job 152724189877 in run 49595485980 passed:
65136 synthetic catalog entries per head, 130272 feature rows and
130272 state rows verified, 2 models. Full source 90316800 bytes,
compact 74760192 bytes; independent Perl publication 4312 ms (offline).
Three actual LMS Track objects, two admitted candidates, three actual
HTTP jobs, three expected signals each; all weights produce identical
scores, stale Mood withheld, observer selection unchanged, active one
profile. All three native readers authoritatively reaped, artifacts
released, generation and all source bytes unchanged, separate source
and compact digests preserved. Actual debug lines checked.

| case | elapsed ms | factory ms | HTTP + native ms |
|---|---:|---:|---:|
| disabled | 2 | 0 | 0 |
| observer | 86 | 3 | 71 |
| observer override | 83 | 3 | 70 |
| active | 82 | 3 | 69 |

Linux CI x86_64 release builds, synthetic background rows, not a physical
Pi deadline measurement or actual full DSTM test. Six of seven real
Lyrion jobs passed. The separate 401-candidate full-generation job
152724189248 still returns HTTP 413 for 98221 bytes, no versioned
response/lifecycle; artifact and generation retained, no selection
profiles. Generic branches still mixer 3f6997b, Lab 28bb71e, SPI 2c22d85.
Do not treat small-cohort PASS as scale qualification or reduce the
production cohort. Keep large regression red until provider-neutral host
fix, then rerun full and compact 401-candidate HTTP and qualify physical
host deadlines and passive pilot only with operator approval.

Essentia-specific publication/transport work provisionally complete;
no deployment, release, main merge, extra physical benchmark or generic
host edits. Continue independent similarity/metric learning while the
host owner addresses HTTP 413 and lifecycle/optimizer gaps.
