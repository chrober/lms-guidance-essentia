# Consolidated integration baseline and physical Pi preflight — 2026-12-11

## Exact source baseline

Wrapper parent 1f7b7316cb4dd254c3f783fb6d46e05895f5120b; new native consolidated pin 7caf1483edf8cd5933ddeb7bd7215837c6479364. Native sources and lock unchanged from paired packaging faf2de8f7f26da6e2a0d4224bf038e80bf451613 and real-sidecar smoke fafb76e6c34cb5f43e2401e86584ce74c465a3ec. All active v3 CI and local stage pins aligned. Historical SPI v2 tests continue to use ed9443725b9112203cb10d72a3efd65de79859ed and the existing corrected v2 host pin. New local staging check verifies the committed lock blob plus LF-normalized SHA-256, accepts only CRLF conversion and limits local build to one job. No new native math or wrapper factory change. Old stacked PRs preserved. Consolidated baseline is a draft for review, not a merge instruction.

Previous successful evidence: actual Track objects (48786305777), wrapper regressions (48796020237), local staging (48796020623), native four-target paired packaging (48794643317), offline real feature result (native docs/real-sidecar-smoke-results-2026-12-11.md). Fresh CI required for consolidated pins. These tests are complementary, not proof of actual live host integration.

## Read-only physical Pi preflight

Run the following on the Pi in an existing SSH shell as ordinary user; no sudo, no installs, no service restart, no data copies:

```sh
printf '\n=== OS / ABI ===\n'
uname -m
getconf LONG_BIT
getconf GNU_LIBC_VERSION 2>/dev/null || true
if command -v dpkg >/dev/null 2>&1; then dpkg --print-architecture; fi
if [ -r /etc/os-release ]; then grep -E '^(ID|VERSION_ID|PRETTY_NAME)=' /etc/os-release; fi
printf '\n=== LOCAL BUILD TOOLS ===\n'
for t in git python3 rustup rustc cargo cc; do
  if command -v "$t" >/dev/null 2>&1; then
    printf '%s: ' "$t"
    "$t" --version 2>/dev/null | sed -n '1p'
  else
    printf '%s: unavailable\n' "$t"
  fi
done
if command -v rustup >/dev/null 2>&1; then rustup toolchain list; fi
printf '\n=== RESOURCES ===\n'
free -m
df -hP "$HOME"
```

Kernel uname alone is insufficient on Pi with 64-bit kernel / 32-bit userspace: check LONG_BIT and package architecture. For local builds choose actual rustc host target, not a guessed binary. If rustup or Python >=3.11 is missing, plan an isolated supported build path before changing the system. No need to install Essentia models or C++ analyser on Pi. Local source build may be expensive; only proceed after checking space and memory. No public binary package upload until separately approved. Run offline native version/conformance gate against a private closed snapshot first, before any real Lyrion install. Use existing 240-track sidecar; preserve its original hashes and verify root-relative keys and source state against Pi files. Do not use the running full-scan DB. Full-library generation replaces the partial import later.

## Integration blockers

Canonical host/kit still expose only historical v2 branches at audit: host f4242cf5df189711b96722aa713b0b7ce3453aaa and kit 7bdeb324ef40daad20cc53995e980d74057aa150. SPI pin 351e6a76c392bd7bee9967e0641e552383aaa817. No shared repository edits. Await actual canonical v3 descriptor, host policy and lease lifecycle before enabling discovery/settings/factory. Physical execution, import provenance, real host-controlled Lab pilot still outstanding. Better Call Bliss after Lab. No new normalization or quality experiments required for this technical pilot.
