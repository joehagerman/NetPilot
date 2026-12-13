# Changelog

## [4.1.0] - 2026-12-12

### Added
- **Lease-Based `AFMInferenceGate` & `AFMErrorClassifier` (`AFMCoreHelpers.swift`):** Eliminates spurious `gate_busy` races on back-to-back interactive AFM calls and classifies macOS 26/27 `LanguageModelError` / `GenerationError` cases.
- **100% Local AFM Extensions (`NetPilotAFMExtensions.swift`):** `analyzeIncidentHistory`, `verifyDisruptiveFixPlan`, `generateEscalationTicket` (with `.permissiveContentTransformations` and pre-scrubbing), `explainBeforeRunCommand`, `explainRoamDecision`, and `#available(macOS 27.0, *)` `diagnoseNetworkScreenshot`.
- **`HealthSnapshot.effectiveDNSLatencyMs`:** Unifies `resolver.systemDNSLatencyMs ?? dnsSystemMs` across `MetricDelta.compare` and diagnostics.

### Fixed
- **Wi-Fi SNR Calculation:** Returns `nil` instead of negative SNR when `noise == 0`.
- **Thermal State Gating:** Background heartbeat escalations skip local AFM when `thermalState` is `.serious` or `.critical`.

## [4.0.0] - 2026-12-12

### Added
- **5-Zone Pinned Live Dashboard & Activity Feed:** Pinned 4-column `MetricsGrid`, traffic-light `StatusGlanceCard` (with live `getifaddrs` throughput load & stoplight sum), and 5-hop `PinnedPacketPathStrip` above a unified action bar and 2-tab lower pane (`Activity Feed` + searchable 91-entry `Solutions Library`).
- **Clickable Titlebar Wordmark Mode Switcher:** Cycles `netpilot` (Beginner) → `netPILOT` (Intermediate) → `NETPILOT` (Professional) → `netPILOT` → `netpilot`, progressively disclosing qualitative vs. technical telemetry.
- **Persistent Activity Feed (`~/.netpilot/feed_history.json`):** `FeedHistoryStore` actor with `0o700` directory / `0o600` file permissions, 150-entry cap, and automatic redaction of SSIDs, MACs, private IPs, and `/Users/<username>/` paths.
- **macOS `networkQuality` Integration:** On-demand responsiveness (RPM), capacity (Mbps), idle/loaded latency, and bufferbloat (`< 200 RPM`) testing with mutual exclusion against background polling.
- **Bounded MCP Server (`netpilot-mcp`):** `stdio` JSON-RPC 2.0 server with 6 bounded tools, 3 read-only resources, TTL single-use tokens, transport-drift aborts, privilege ceilings, and `RevertStateStore` baselines.
- **One-Click Diagnostics:** `Edit → Copy Debug Info` (`⇧⌘D`) redacted bundle and `Edit → Copy Interface` (`⇧⌥⌘C`) full-window Retina PNG capture.

### Changed
- **Congestion-Aware DNS Threshold:** Raised `ScutilDNSParser.healthyDNSThresholdMs(linkLatencyMs:)` to `max(180.0, linkLatencyMs * 3.0 + 40.0)` to prevent false-positive DNS slowdowns during link congestion.
- **Stale Feed Action Protection:** Action buttons in Activity Feed cards older than 120 seconds automatically disable and gray out with `"Refresh for New Recommendations"`.
- **Consolidated Menu Bar:** Strict allowlist (`NetPilot`, `Edit`, `Network`, `Help`) with `Show Menu Bar Icon` opt-in (off by default).

### Security & Privacy
- Owner-only `0o600` permissions on JSONL logs, `RevertStateStore`, and `feed_history.json`.
- Idempotent `NetworkDossierReport.redactText` scrubbing for active/neighbor SSIDs, partial-MAC BSSIDs, IPv4/IPv6, `/Users/<username>/`, and `NetBIOSName`.
