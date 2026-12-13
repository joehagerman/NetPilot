# NetPilot v4.1.0

**Native macOS 26.0+ (Apple Silicon `arm64`) Network Diagnostics, 100% On-Device Apple Foundation Models & Reversible Remediation**

## Architecture & Highlights
- **100% On-Device Apple Foundation Models (`FoundationModels` / `SystemLanguageModel`):** Zero cloud dependency, zero `PrivateCloudCompute`, and full offline diagnostics.
- **Lease-Based `AFMInferenceGate` & `AFMErrorClassifier`:** Eliminates back-to-back `gate_busy` races with priority-aware bounded waiting (`.interactive` vs `.background`) and structured macOS 26/27 error classification.
- **New Local AFM Capabilities (`NetPilotAFMExtensions`):**
  - `analyzeIncidentHistory(...)`: Multi-hour JSONL pattern aggregation and diagnosis.
  - `verifyDisruptiveFixPlan(...)`: Isolated safety verifier before disruptive or `root`-tier fixes.
  - `generateEscalationTicket(...)`: Privacy-scrubbed incident ticket generation using `.permissiveContentTransformations`.
  - `explainBeforeRunCommand(...)` & `explainRoamDecision(...)`: Plain-English pre-flight and Wi-Fi roam explanations.
  - `diagnoseNetworkScreenshot(...)` (`macOS 27.0+`): Local screenshot + telemetry correlation.
- **Pinned 5-Zone Dashboard & Persistent Activity Feed:** Live 5-hop `PinnedPacketPathStrip`, `getifaddrs` throughput load, `networkQuality` RPM/bufferbloat testing, and `~/.netpilot/feed_history.json` (`0o600`, redacted).

## Verification
- **Offline Test Suite:** `103/103` tests passing across `17` suites (`0` failures).
- **Code Signing & Notarization:** Signed with `Developer ID Application`, notarized by Apple (`notary-profile`), stapled, and verified with `codesign --verify --strict` and `spctl --assess`.
