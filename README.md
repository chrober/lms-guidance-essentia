# Bliss Guidance: Essentia — Lyrion provider

**Consolidated experimental host integration handover, 12 December 2026.** The native implementation and provider-specific resource builder are verified in CI and in bounded physical Pi tests. The normal Lyrion discovery facade remains unavailable; no production activation or release.

This plugin owns trusted exact LMS/Bliss/Essentia identities, immutable generation publication, resource leases and future provider-specific settings. The native scoring provider is [bliss-guidance-essentia](https://github.com/chrober/bliss-guidance-essentia/tree/7caf1483edf8cd5933ddeb7bd7215837c6479364), pinned to 7caf1483edf8cd5933ddeb7bd7215837c6479364. The generic host admits candidates, resolves controls and applies influence; no duplicated host or playback runtime. The independent [essentia-similarity](https://github.com/chrober/essentia-similarity) engine and [essentia-analyser](https://github.com/chrober/essentia-analyser) remain separately maintained.

## Implemented and verified

- Standard default-disabled plugin layout and status-only settings page. The existing v1 discovery descriptor intentionally still advertises historical SPI v2; its factory rejects all calls. Do not send v2 requests to the native v3 executable.
- Explicit offline v3 generation builder: single canonical root, exact unignored Bliss keys, actual Track object URL/path/urlmd5 binding, pinned model and stored source state, per-head eligibility. Up to 4096 job identities, 32 anchors and 200 candidates per scoring batch. Source byte identity and shared catalog generation are not attested by these checks.
- Reusable immutable SQLite-v3 generations, explicit release after native reaping. Missing/stale heads abstain; no library scans or audio inference on the server. No automatic generation retirement.
- Native signed centered-cosine Genre and Mood channels; provisional mean over usable anchors and coverage confidence. Provider-specific control declarations default to zero and are not exposed through legacy discovery.
- Separate real Lyrion 9.1.2 in-process Track-object test with synthetic features passed; separate actual Windows feature conformance test passed. Neither proves a real-library canonical host session.
- Qualified four-target native packaging with source/notices; a limited explicitly authorized ARM64 research artifact passed physical Pi execution. Local native staging tool builds from the exact pin in a new private directory, not into live LMS.

## Next steps

[Host integration handover and analyser coordination](docs/host-integration-handover-2026-12-12.md) — physical target qualification is complete for the bounded pilot; canonical v3 host migration is the next gate. Full library analysis can continue independently. No change to your active scanner or Lyrion configuration.

## Technical documentation

- [Physical Pi generation publication](docs/physical-generation-publication-2026-12-12.md) and [physical catalog scoring](docs/physical-catalog-identity-results-2026-12-12.md).
- [Generation resources](docs/spi-v3-generation-resources.md)
- [Experimental bundle](docs/spi-v3-experimental-bundle.md)
- [Real Lyrion object gate](docs/real-lyrion-v3-track-object-gate.md)
- [Local deployment preparation](docs/local-deployment-preflight.md)
- [Source content provenance](docs/audio-content-provenance-20261031.md) and [catalog generation contract](docs/catalog-generation-and-root-contract-20261031.md)
- [Historical v2 design](https://github.com/chrober/lms-guidance-essentia/blob/becfb0cca3c71385b8f7a23dc46787694a949e41/README.md): v2 regression tests and passive probe intentionally preserved with historical pins.

No automatic scanner hooks, public binary distribution, plugin feed changes, main merge or playlist mutation.
