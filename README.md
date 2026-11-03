# NetPilot 🛸

**NetPilot** is an intelligent, native macOS network monitor, diagnostic advisor, and autonomous connection roaming assistant powered by Apple Foundation Models (AFM) and Gemini-authored optimization playbooks.

---

## Features
- **Native macOS Modern HIG Interface**: Clean SF Pro typography, SF Symbols, dynamic progress bars, and subtle trend indicators (`arrow.up.right` faster / `arrow.down.right` slower).
- **Autonomous Network Roaming & AFM Reasoning**: Real-time 802.11 environment scanning with Apple Foundation Model on-device reasoning to select and prioritize optimal network targets.
- **One-Click Safe Network Optimizations**: Native DNS resolver cache flushing, route table resets, DHCP renewals, and Wi-Fi interface power toggling.
- **Gemini 3.8 Flash Optimization Synthesis**: Dynamic library generator analyzing system diagnostic records and network telemetry to synthesize bespoke network fix strategies.
- **Universal macOS Binary**: Native Apple Silicon (`arm64`) and Intel (`x86_64`) architecture support for macOS 14.0 Sonoma and later.

---

## Architecture
- **`NetPilotCore`**: Core Swift package providing health grading, metrics telemetry (`ping`, packet loss, jitter, DNS, RSSI, Tx rate), trend delta calculators, and safe catalog fix executors.
- **`NetPilotApp` / `NetPilotGUI`**: SwiftUI application featuring native window materials, real-time metric cards, autonomous scanning views, and AFM reasoning status badges.
- **`netpilot` CLI**: Command-line interface for headless network diagnostics, automated health snapshots, and JSON telemetry export.

---

## Building from Source

### Prerequisites
- macOS 14.0+
- Xcode 15.0+ or Swift 5.9+ Command Line Tools

### Universal Release Build
```bash
./build_app.sh
```

Or via Swift Package Manager:
```bash
cd swift_src
swift build -c release --arch arm64 --arch x86_64
```

### Running Tests
```bash
cd swift_src
swift test
```

---

## License
MIT License
