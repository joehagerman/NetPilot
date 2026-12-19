<p align="center">
  <img src="Resources/AppIcon.png" width="120" alt="NetPilot Logo" />
</p>

<h1 align="center">NetPilot</h1>

<p align="center">
  <strong>Native macOS Network Diagnostics, Deterministic Triage &amp; 100% On-Device Apple Foundation Models</strong>
</p>

<p align="center">
  <a href="https://github.com/joehagerman/NetPilot/releases/latest/download/NetPilot-v4.1.0-macOS.dmg">
    <img src="https://img.shields.io/badge/Download-NetPilot_v4.1.0_(DMG)-blue?style=for-the-badge&logo=apple" alt="Download DMG">
  </a>
  &nbsp;&nbsp;
  <a href="https://github.com/joehagerman/NetPilot/releases/latest/download/NetPilot-v4.1.0-macOS.zip">
    <img src="https://img.shields.io/badge/Download-ZIP_Archive-lightgrey?style=for-the-badge&logo=apple" alt="Download ZIP">
  </a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Version-4.1.0-blue?style=flat-square" alt="Version 4.1.0">
  <img src="https://img.shields.io/badge/Platform-macOS_26.0+-lightgrey?style=flat-square" alt="Platform: macOS 26.0+">
  <img src="https://img.shields.io/badge/Architecture-Native_Apple_Silicon_(arm64)-lightgrey?style=flat-square" alt="Architecture: Apple Silicon">
  <img src="https://img.shields.io/badge/Language-Swift_6-orange?style=flat-square" alt="Language: Swift 6">
  <img src="https://img.shields.io/badge/Notarized-Apple_Developer_ID-green?style=flat-square" alt="Notarized: Apple Developer ID">
  <img src="https://img.shields.io/badge/Tests-103%2F103_Passing-brightgreen?style=flat-square" alt="Tests: 103/103 Passing">
</p>

---

## Overview & Philosophy

**NetPilot** is a native Apple Silicon (`arm64`) macOS network diagnostics, live monitoring, and safe remediation suite written in Swift 6 and SwiftUI. It pairs deterministic Swift telemetry and probes with **100% on-device Apple Foundation Models (`FoundationModels` / `SystemLanguageModel`)**—zero cloud APIs, zero `PrivateCloudCompute`, and full offline operation even when your internet connection is broken.

### Three Ways to Run NetPilot
1. **Desktop App (`NetPilot.app`)** — Pinned 5-zone live dashboard, persistent reverse-chronological Activity Feed, clickable titlebar wordmark mode switcher (`netpilot` → `netPILOT` → `NETPILOT`), live 5-hop Packet-Path strip, and searchable 91-entry Solutions Library.
2. **CLI (`netpilot`)** — Fast native terminal diagnostics, probes, and fixes.
3. **Bounded MCP Server (`netpilot-mcp`)** — Pure `stdio` JSON-RPC 2.0 server for AI coding/assistant clients with 6 bounded tools, 3 read-only resources, TTL single-use `diagnosis_token` / `plan_token` gating, transport-drift aborts, privilege ceilings (`--max-privilege none|admin_conditional|root`), and fail-closed `RevertStateStore` baselines.

---

## Direct Download

- **Disk Image (Recommended):** [NetPilot-v4.1.0-macOS.dmg](https://github.com/joehagerman/NetPilot/releases/latest/download/NetPilot-v4.1.0-macOS.dmg)
- **ZIP Archive:** [NetPilot-v4.1.0-macOS.zip](https://github.com/joehagerman/NetPilot/releases/latest/download/NetPilot-v4.1.0-macOS.zip)
- **All Releases & Notes:** [GitHub Releases](https://github.com/joehagerman/NetPilot/releases)

Signed with **Developer ID Application** and **notarized by Apple** (`stapler` validated) for macOS 26.0+ (Apple Silicon `arm64`).

---

## Architecture & Core Pillars

### 1. 5-Zone Pinned Dashboard & Wordmark Mode Switcher
- **Zone 1 (Titlebar):** Clickable brand wordmark cycling `netpilot` (Beginner) → `netPILOT` (Intermediate) → `NETPILOT` (Professional) → `netPILOT` → `netpilot`, paired with a fixed-size icon-only `Refresh` button.
- **Zone 2 (Control Strip):** Active network name, `(i)` System Information `.spx` Dossier trigger, and `Net: Idle • AFM: Ready` telemetry pill.
- **Zone 3 (Pinned Live Dashboard):**
  - 4-column `MetricsGrid` with individual red/yellow/green stoplights (Latency, Packet Loss, DNS Lookup, Wi-Fi Signal / Ethernet Link).
  - Full-width traffic-light `StatusGlanceCard` with stoplight sum pill and zero-subprocess `getifaddrs` live throughput (`Load: Idle / Light / Moderate / Heavy`).
  - Live 5-hop `PinnedPacketPathStrip` (`Your Mac` → `Wi-Fi / Wire` → `Router & LAN` → `Internet` → `Apps`) with click-to-diagnose navigation into Tab 2.
- **Zone 4 (Unified Action Bar):** `Ask AFM` (`⌘K`), `Evaluate & Recommend` (`⌘R`), `Scan Wi-Fi` (`⇧⌘S`), and `Speed & RPM` (`networkQuality`), plus segmented `Activity Feed` / `Solutions Library` switcher.
- **Zone 5 (Two-Tab Lower Pane):**
  - **Tab 1 — Activity Feed:** Reverse-chronological history persisted to `~/.netpilot/feed_history.json` (`0o600`, redacted, 150-entry cap). Action buttons in cards older than 120 seconds automatically disable and gray out with `"Refresh for New Recommendations"`.
  - **Tab 2 — Solutions Library:** Searchable, categorized 91-entry catalog (`optimization_library.json` schema 2.3.0).

### 2. Deterministic-First Triage & 100% On-Device AFM
- **Deterministic-First, Neuro-Symbolic Architecture (AI Selects Among Verified Engineering Solutions):**
  - Instead of asking a generative LLM to improvise shell commands or "solve networking from scratch" on every failure, NetPilot separates **symbolic verification** from **neural semantic selection**:
    - **Deterministic Symbolic Core (Swift 6):** All telemetry acquisition, RTT/jitter/loss grading, congestion-aware DNS thresholding, `FixEligibilityEngine` gating, privilege ceilings, and `RevertStateStore` baselines execute deterministically with zero stochastic variance and `<50 ms` healthy fast-path latency (**0 AI calls** when healthy).
    - **Bounded On-Device Neural Layer (`SystemLanguageModel`):** Uses **constrained decoding** (`@Generable` enums + logit masking), **`.greedy` sampling** for routing/classification, **XML data fencing** against semantic prompt injection, **live `contextSize` budgeting**, **lease-safe `AFMInferenceGate`** serialization, and **post-flight allowlist validation** to rank and explain pre-vetted solutions from the 91-entry engineering catalog.
    - **Zero Cloud & Full Local Observability:** Strictly zero `PrivateCloudCompute` or remote LLM endpoints. Every AFM call emits a redacted OTel-style `afm_span` JSONL event (`0700` dir / `0600` file) for offline DuckDB analytics and `apple_fm_sdk` prompt regression testing (`evals/netpilot_eval.py`).
- **Opt-In Resilience & Everyday Utilities (v4.1.x+):**
  - **Wi-Fi Auto-Reconnect Watchdog (`WiFiWatchdogPolicy`):** Off by default; fires **only** on Wi-Fi after repeated gateway failures (ignores DNS/ISP-only outages and Wired Ethernet) with exponential backoff (`60s → 900s`) and a hard `maxRetries = 3` cap.
  - **Smart Roam Hysteresis (`SmartRoamPolicy`):** Off by default; requires a clear RSSI delta (`≥ 12 dBm`) across 3 consecutive polls before suggesting a switch (ignored on Ethernet).
  - **Local-Only Wi-Fi QR Share (`WiFiQRShareSheet`):** Generates Wi-Fi QR codes in memory via `CIQRCodeGenerator` — never persists or logs passwords.
  - **TN3179 Local Network Privacy:** Declares `NSLocalNetworkUsageDescription` alongside macOS Location Services keys for clean privacy compliance.
- **Healthy Fast-Path:** Healthy links complete in `<50 ms` with **0 heavy probes** and **0 AI calls**.
- **Escalated Triage:** Degraded links run `StructuredProbes`, `FixEligibilityEngine`, and single-call `@Generable` `TriageVerdict` synthesis.
- **Lease-Based `AFMInferenceGate`:** Priority-aware bounded waiting (`.interactive` waits up to `1.5s`; `.background` skips immediately) eliminates spurious `gate_busy` races.
- **`AFMErrorClassifier`:** Classifies macOS 27 `LanguageModelError` and macOS 26 `GenerationError` into structured `error_kind` telemetry.
- **Local AFM Extensions (`NetPilotAFMExtensions`):**
  - `analyzeIncidentHistory(...)`: Multi-hour JSONL pattern aggregation and diagnosis.
  - `verifyDisruptiveFixPlan(...)`: Isolated safety verifier before disruptive or `root`-tier fixes.
  - `generateEscalationTicket(...)`: Privacy-scrubbed incident ticket generation using `SystemLanguageModel(guardrails: .permissiveContentTransformations)`.
  - `explainBeforeRunCommand(...)` & `explainRoamDecision(...)`: Plain-English pre-flight and Wi-Fi roam explanations.
  - `diagnoseNetworkScreenshot(...)` (`macOS 27.0+`): Local screenshot + telemetry correlation.

### 3. macOS `networkQuality` & Congestion-Aware DNS
- **On-Demand `networkQuality -c`:** Measures Downlink/Uplink capacity (Mbps), Responsiveness (RPM + `High`/`Medium`/`Low`), Idle/Loaded latency, and bufferbloat (`< 200 RPM`), while pausing background DNS/ping polling so test traffic never skews DNS latency.
- **Congestion-Aware DNS Threshold:** `ScutilDNSParser.healthyDNSThresholdMs(linkLatencyMs:)` scales as `max(180.0, linkLatencyMs * 3.0 + 40.0)` so link congestion is not misdiagnosed as a DNS server fault.

### 4. Privacy, Redaction & Observability
- **Owner-Only `0o600` Storage:** JSONL logs (`~/.netpilot/logs/netpilot-data-YYYY-MM-DD.jsonl`), `RevertStateStore`, and `feed_history.json` are written with `0o700` directory and `0o600` file permissions.
- **Idempotent Redaction:** `NetworkDossierReport.redactText` scrubs active/neighbor SSIDs, BSSIDs, MACs, private/public IPv4/IPv6, `/Users/<username>/`, and `NetBIOSName` while preserving `1.1.1.1`, `8.8.8.8`, `9.9.9.9`, and ISO timestamps.
- **One-Click Diagnostics:** `Edit → Copy Debug Info` (`⇧⌘D`) and `Edit → Copy Interface` (`⇧⌥⌘C`).

---

## Building, Testing & MCP Setup

```bash
cd swift_src
swift build && swift test
```

To build, sign, notarize, and staple a release `.dmg` and `.zip`:

```bash
VERSION=4.1.0 ./scripts/release.sh
```

### MCP Client Configuration (`netpilot-mcp`)
```json
{
  "mcpServers": {
    "netpilot": {
      "command": "/Applications/NetPilot.app/Contents/MacOS/netpilot-mcp",
      "args": ["--max-privilege", "none"]
    }
  }
}
```
