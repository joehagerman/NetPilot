<p align="center">
  <img src="Resources/AppIcon.icns" width="120" alt="NetPilot Logo" />
</p>

<h1 align="center">NetPilot</h1>

<p align="center">
  <strong>Native macOS Network Diagnostics, Deterministic Triage &amp; Apple Intelligence Optimization</strong>
</p>

<p align="center">
  <a href="https://github.com/joehagerman/NetPilot/releases/latest/download/NetPilot-v4.0.0-macOS.dmg">
    <img src="https://img.shields.io/badge/Download-NetPilot_v4.0.0_(DMG)-blue?style=for-the-badge&logo=apple" alt="Download DMG">
  </a>
  &nbsp;&nbsp;
  <a href="https://github.com/joehagerman/NetPilot/releases/latest/download/NetPilot-v4.0.0-macOS.zip">
    <img src="https://img.shields.io/badge/Download-ZIP_Archive-lightgrey?style=for-the-badge&logo=apple" alt="Download ZIP">
  </a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Version-4.0.0-blue?style=flat-square" alt="Version 4.0.0">
  <img src="https://img.shields.io/badge/Platform-macOS_26.0+-lightgrey?style=flat-square" alt="Platform: macOS 26.0+">
  <img src="https://img.shields.io/badge/Architecture-Native_Apple_Silicon_(arm64)-lightgrey?style=flat-square" alt="Architecture: Apple Silicon">
  <img src="https://img.shields.io/badge/Language-Swift_6-orange?style=flat-square" alt="Language: Swift 6">
  <img src="https://img.shields.io/badge/Notarized-Apple_Developer_ID-green?style=flat-square" alt="Notarized: Apple Developer ID">
</p>

---

## Overview

**NetPilot** is a native macOS Swift 6 application, CLI (`netpilot`), and MCP server (`netpilot-mcp`) for real-time Wi-Fi and Ethernet diagnostics, deterministic fault classification, and safe, reversible network optimizations.

- **Traffic-Light Health Dashboard**: Instant `Good` / `Fair` / `Poor` / `Offline` / `Captive` status with latency, jitter, packet loss, and DNS resolver health.
- **Deterministic Triage + Apple Foundation Model (AFM)**: Fast-paths healthy links in `<50 ms` with zero AI calls; escalates degraded links through structured probes, a 91-entry optimization catalog, and on-device AFM synthesis.
- **Reversible Fixes**: Captures pre-fix state in `RevertStateStore` before applying any change, with post-fix verification.
- **One-Click Debug Info (`⇧⌘D`)**: Copies a redacted, size-bounded diagnostic bundle with runtime, polling, telemetry, AFM trace, and dual-stream JSONL logs.
- **MCP Server (`netpilot-mcp`)**: Exposes read-only diagnostics and bounded fix execution over `stdio` JSON-RPC.

---

## Direct Download

- **Disk Image (Recommended):** [NetPilot-v4.0.0-macOS.dmg](https://github.com/joehagerman/NetPilot/releases/latest/download/NetPilot-v4.0.0-macOS.dmg)
- **ZIP Archive:** [NetPilot-v4.0.0-macOS.zip](https://github.com/joehagerman/NetPilot/releases/latest/download/NetPilot-v4.0.0-macOS.zip)

Signed with **Developer ID Application** and **notarized by Apple** for macOS 26.0+ (Apple Silicon `arm64`).

---

## Building & Releasing Locally

```bash
cd swift_src
swift build && swift test
```

To build, sign, notarize, and staple a release `.dmg` and `.zip`:

```bash
./scripts/release.sh
```
