# Canonical v3 lease compatibility audit — 2026-12-12

Update: Lab 848c8e5 provides the previously missing frozen job-context handoff. See [bounded research factory](canonical-v3-frozen-job-factory.md) for the new integration and remaining limits. The missing-handoff findings below are historical.

## Pinned upstream evidence

- SPI fa81aebac6169504bb4c42780a0431ad40852241: optional reader_lifecycle_v1
  with reaped/not_started/unconfirmed; missing proof retains resources.
- Native mixer 7e330f3e88e4d1fa2d537d1658549efd481cf06e: actual exit status
  and kill/wait result reported, including unsuccessful protocol sessions.
- Shared host b63f5aa3051706f9354f4b1dc2c38e3c49056ff9: canonical
  register_resource_lease_v1 hook and ResourceLease registry.
- Lab 21082105de6ab527cabad067c9a6935126ec7993: registry in generic async
  Guidance scoring path, rejects unleased snapshots, retains uncertain
  HTTP/timeout leases. No automatically reconciled orphan leases.
- Better Call Bliss bd248d6c6a41a514975d3644d3a3f2b92ba73a1e and
  optimizer d77910f841eb903c54b45757db94dc462c0b3972 remain separate gates.

SPI and mixer feature-branch CI success observed at the audit; no
completed CI for the exact shared host/Lab pins established in this audit.
No release or deployment. All generic changes are owned by the other agent.

## Provider-owned implementation

The existing FeatureGeneration and V3GenerationBundle already use
CLEANUP=>0, no destructor-based removal and no automatic retirement.
A cooperative flock alone is NOT durable across process exit. Durability
here specifically relies on persistent owner-controlled generation and
job directories, no automatic retirement/cleanup, and explicit release
only after authoritative evidence. The owner must not put these in a
temporary workspace subject to reboot or automatic cleanup, nor remove
them just because no lock is held. There is no orphan recovery yet.

V3GenerationBundle::register_host_lease(bundle, trusted_context)
registers the already prepared generation and private artifact using
the exact upstream hook, strong bundle guard, durable=>1, independent
descriptor values, and an idempotent release callback. Refuse missing
hook, duplicate registration, descriptor drift and unsafe artifact
paths. On ambiguous registration failure retain files. The callback
uses existing release_after_reap and propagates cleanup errors so the
canonical host registry can retain unsettled entries. No provider
HTTP client, native runtime, scoring or host lifecycle imitation.

This is an offline integration primitive only. Provider.pm normal
discovery/factory remains deliberately unavailable. CI checks the real
upstream ResourceLease registry with existing generation fixture:
descriptor equality, missing/unconfirmed proof, reaped and not_started,
lost in-memory registry and ambiguous registration failure. These
tests do not establish OS crash durability or actual Lyrion restart
reconciliation. Persistent filesystem policy remains an owner
requirement.

## New concrete generic job-context blocker

At Lab pin above, Plugin.pm::_runGenericGuidance receives real seeds
and candidate Track objects but calls Discovery::acquire_artifacts
with source_tracks=>$seeds only, plus trusted context derived by
GuidanceProviderAdapter::trusted_context_from_mix_request. That helper
only supplies track_identity_snapshot (artist identity snapshot).
The score_from_provider_async factory receives provider_artifacts,
as_of_unix_seconds and register_resource_lease_v1, but does not receive
the same frozen admitted Track objects, exact anchor bindings or job
identity. It constructs wire anchors/candidates AFTER invoking the
factory. No exact ordered candidate cohort is available at the time
Essentia must build its own allowed_models artifact. Do not infer this
cohort from all library rows, decode a private unrelated artifact,
or trust unqualified file paths.

Request the generic owner to define and pass the same frozen job
context (job identity, original admitted Track objects, exact emitted
candidate IDs/urlmd5, anchor IDs and corresponding original source
objects, negotiated selected channels), before provider preparation.
Ensure the same identities survive the wire and the provider has a
trusted root/generation witness. Job ID must match exact identity
artifact; allow repeated occurrences only if the existing contract
defines their binding. Keep selected channels/weights host-owned.
Provider-local resource paths, pins and preview opt-in must come
from explicit trusted local configuration, not browser/mix payloads.
Avoid provider-specific host exceptions. Coordinate a generic passive
observation mode: zero influence currently excludes channels in
_guidanceHostPayload, so zero is not proof of actual native execution.

Also coordinate a budget/session gate: the native provider hashes
the entire immutable DB when preparing, and Lab uses short deadlines.
No unqualified full-library latency or bypass of digest checks.

After generic job-context contract is available, implement the explicit
research factory on the Essentia feature branch, qualify actual generic
Lab path with real native mixer and synthetic fixture, then bounded
physical Pi passive pilot. Active influence remains separately gated.
No further standalone Pi tests, no scanner or main changes.
