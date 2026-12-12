# Explicit local analyser supervision prototype

This is a provider-owned, isolated future management component, not a change
to the passive provider lifecycle, settings page, or Windows-first analysis
contract. No dispatch, scan hook, process launch on plugin initialization,
remote agent, or scoring path is registered. No public binary is packaged.

LocalAnalyserSupervisor.pm uses the Lyrion-bundled Proc::Background
(list-form argv, private stdout/stderr files). An explicit trusted caller
supplies a locally installed executable and validated scan-features arguments.
It adds quiet mode, JSON summary, unique per-run structured progress JSONL
and cancellation marker. It never interprets human-readable logs.
A private persistent exclusive guard prevents a second supervisor using the
same control root from starting a concurrent job; unresolved launch/lost
supervisor ownership requires manual reconciliation. This is not a global
lock across different roots or arbitrary standalone analyser invocations.
The caller must validate the executable and database/model/source paths and
ensure sole writer ownership. Do not accept arbitrary browser arguments.

A polling caller receives sanitized structured status, strictly increasing
same-run events and independently observed process exit status. Bounded tail
reads ignore an incomplete final record. A terminal event while the child is
alive is "finishing", not proof of death. A mismatch or missing terminal is
not success. Proc::Background can lose an exit status on external reaping;
a matching event and observed exit are necessary but not a full integrity
attestation. The future production supervisor must test ownership and
reaping in the actual Lyrion runtime. It must not publish the DB solely on
process success. JSONL is a local IPC option independent of the existing
loopback JSON-RPC sender; a network dispatch receiver still needs auth,
run admission and independent end-to-end tests.

Stop requests create the unique marker, never kill the process or native
children. The scanner drains admitted work. No auto restart, automatic
reanalysis, or process termination on object destruction. The future
plugin must retain ownership, poll via a timer even with no browser open,
and define shutdown/restart reconciliation before production use.

CI tests real Proc::Background from Lyrion public/9.2 commit
22303c945722627900ee9fbf20cb615803d1eeff with a synthetic child (no audio,
models, network or live Lyrion). This is not real Lyrion dispatch,
Windows/Pi ABI qualification, or actual ONNX cancellation. Browser controls,
same-origin authorization, settings persistence, log export, local launch
admission and authenticated remote monitoring remain follow-up.
