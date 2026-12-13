# NetPilot v4.0.0

**Native macOS 26.0+ (Apple Silicon `arm64`) Network Diagnostics, Live Monitoring & Reversible Remediation**

NetPilot v4.0.0 pairs deterministic Swift telemetry and probes with on-device **Apple Foundation Models (AFM)** for fast, private, zero-cloud root-cause analysis.

## Highlights
- **Pinned 5-Zone Dashboard & Persistent Activity Feed:** Live 4-column metrics with individual red/yellow/green stoplights, `getifaddrs` throughput load, 5-hop `PinnedPacketPathStrip`, and a reverse-chronological Activity Feed persisted to `~/.netpilot/feed_history.json` (`0o600`, redacted).
- **Clickable Titlebar Wordmark (`netpilot` ↔ `netPILOT` ↔ `NETPILOT`):** Smoothly switches between Beginner, Intermediate, and Professional detail levels.
- **macOS `networkQuality` Responsiveness & Bufferbloat Testing:** On-demand RPM, capacity, and loaded-latency diagnostics with automatic polling exclusion.
- **Bounded MCP Server (`netpilot-mcp`):** Pure `stdio` JSON-RPC 2.0 server with 6 tools, 3 resources, TTL single-use tokens, and `RevertStateStore` rollback safety.
- **One-Click Diagnostics:** `Edit → Copy Debug Info` (`⇧⌘D`) and `Edit → Copy Interface` (`⇧⌥⌘C`).

## Verification
- **Offline Test Suite:** `98/98` tests passing across `16` suites (`0` compiler warnings).
- **Signing & Gatekeeper:** Signed and verified with `codesign --verify --strict --verbose=2`.
