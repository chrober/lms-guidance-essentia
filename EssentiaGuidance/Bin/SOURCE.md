# Native executable provenance — experimental baseline

No native executable is committed or bundled. Current experimental native source pin: [7caf1483edf8cd5933ddeb7bd7215837c6479364](https://github.com/chrober/bliss-guidance-essentia/tree/7caf1483edf8cd5933ddeb7bd7215837c6479364), SPI v3. Build and verify with the repository's [local deployment preflight](../../docs/local-deployment-preflight.md) in a private staging directory. Binary upload/distribution remains disabled; no installation into a running LMS. The historical SPI v2 native executable ed9443725b9112203cb10d72a3efd65de79859ed remains the pin for the legacy passive probe and regression tests ONLY. Do not interchange v2 and v3 binaries.

Normal discovery remains unavailable and the factory rejects, irrespective of file existence. The native executable is not a scanner and requires no ONNX model or audio worker. Canonical host integration is pending.
