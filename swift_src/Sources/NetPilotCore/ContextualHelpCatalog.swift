import Foundation

public struct MetricThresholdBand: Sendable, Equatable {
    public let label: String
    public let range: String
    public let status: MetricStatus

    public init(label: String, range: String, status: MetricStatus) {
        self.label = label
        self.range = range
        self.status = status
    }
}

public struct ContextualHelpTopic: Sendable, Equatable {
    public let title: String
    public let summary: String
    public let liveValueNote: String?
    public let thresholds: [MetricThresholdBand]
    public let bullets: [String]

    public init(
        title: String,
        summary: String,
        liveValueNote: String? = nil,
        thresholds: [MetricThresholdBand] = [],
        bullets: [String] = []
    ) {
        self.title = title
        self.summary = summary
        self.liveValueNote = liveValueNote
        self.thresholds = thresholds
        self.bullets = bullets
    }
}

public enum DashboardMetricKind: String, CaseIterable, Sendable {
    case latency
    case packetLoss
    case dnsLookup
    case linkQuality
}

public enum ContextualHelpCatalog {
    public static func metricHelp(
        for kind: DashboardMetricKind,
        snapshot: HealthSnapshot,
        level: ExperienceLevel
    ) -> ContextualHelpTopic {
        if level == .beginner {
            return beginnerMetricHelp(for: kind, snapshot: snapshot)
        }
        return technicalMetricHelp(for: kind, snapshot: snapshot, level: level)
    }

    private static func beginnerMetricHelp(
        for kind: DashboardMetricKind,
        snapshot: HealthSnapshot
    ) -> ContextualHelpTopic {
        switch kind {
        case .latency:
            return ContextualHelpTopic(
                title: "Speed",
                summary: "How quickly your Mac gets a response back from the internet.",
                liveValueNote: snapshot.latencyMs.map { "Current response time: \(Int($0.rounded())) ms" },
                thresholds: [
                    MetricThresholdBand(label: "Fast", range: "Quick responses for calls & browsing", status: .good),
                    MetricThresholdBand(label: "Okay", range: "Slight delay on busy networks", status: .fair),
                    MetricThresholdBand(label: "Slow", range: "Noticeable lag on video calls", status: .poor)
                ],
                bullets: [
                    "Large downloads or backups can temporarily slow responses.",
                    "Moving closer to your Wi-Fi router often improves speed."
                ]
            )
        case .packetLoss:
            return ContextualHelpTopic(
                title: "Stability",
                summary: "Whether your connection delivers every piece of data without dropping it.",
                liveValueNote: snapshot.lossPct.map { String(format: "Current dropped data: %.1f%%", $0) },
                thresholds: [
                    MetricThresholdBand(label: "Rock Solid", range: "No dropped data", status: .good),
                    MetricThresholdBand(label: "Minor Drops", range: "Occasional hiccups", status: .fair),
                    MetricThresholdBand(label: "Unstable", range: "Calls freeze or pages stall", status: .poor)
                ],
                bullets: [
                    "Wi-Fi interference from walls or nearby routers can drop data.",
                    "A wired Ethernet cable is the most stable option."
                ]
            )
        case .dnsLookup:
            return ContextualHelpTopic(
                title: "Web Lookup",
                summary: "How fast your Mac turns a website name into a network address before loading it.",
                liveValueNote: snapshot.dnsSystemMs.map { "Current lookup time: \(Int($0.rounded())) ms" },
                thresholds: [
                    MetricThresholdBand(label: "Quick", range: "Websites start opening right away", status: .good),
                    MetricThresholdBand(label: "Sluggish", range: "Brief pause before pages load", status: .fair),
                    MetricThresholdBand(label: "Stuck", range: "Sites fail or take too long to start", status: .poor)
                ],
                bullets: [
                    "Heavy downloads or slow router settings can delay lookups.",
                    "Switching to a faster public lookup service can help."
                ]
            )
        case .linkQuality:
            let isWired = snapshot.transport == .wiredEthernet
            if isWired {
                return ContextualHelpTopic(
                    title: "Wired Link",
                    summary: "The health of the physical cable connection between your Mac and router.",
                    liveValueNote: snapshot.ethernetMetrics.map { "Cable link: \($0.linkSpeedMbps.map { "\($0) Mbps" } ?? "Connected")" },
                    thresholds: [
                        MetricThresholdBand(label: "Connected", range: "Clean full-speed cable link", status: .good),
                        MetricThresholdBand(label: "Degraded", range: "Cable or port running below full speed", status: .fair),
                        MetricThresholdBand(label: "Disconnected", range: "No active cable signal", status: .poor)
                    ],
                    bullets: [
                        "Unplugging and re-seating the cable or trying another port can fix link drops."
                    ]
                )
            }
            return ContextualHelpTopic(
                title: "Wi-Fi Signal",
                summary: "How clearly your Mac hears your Wi-Fi router.",
                liveValueNote: snapshot.wifi.map { "Signal strength: \($0.rssi) dBm" }
                    .map { _ in "Connected to \(snapshot.wifi?.ssid ?? "Wi-Fi")" },
                thresholds: [
                    MetricThresholdBand(label: "Strong", range: "Great room coverage", status: .good),
                    MetricThresholdBand(label: "Fair", range: "Usable, but farther from router", status: .fair),
                    MetricThresholdBand(label: "Weak", range: "Move closer or switch Wi-Fi band", status: .poor)
                ],
                bullets: [
                    "Thick walls, microwaves, and distance weaken Wi-Fi.",
                    "5 GHz is faster nearby; 2.4 GHz reaches farther."
                ]
            )
        }
    }

    private static func technicalMetricHelp(
        for kind: DashboardMetricKind,
        snapshot: HealthSnapshot,
        level: ExperienceLevel
    ) -> ContextualHelpTopic {
        switch kind {
        case .latency:
            let note: String? = {
                guard let rtt = snapshot.latencyMs else { return nil }
                let jit = snapshot.jitterMs.map { String(format: " ± %.1f ms jitter", $0) } ?? ""
                let sat = snapshot.isHighLatencyLink ? " (high-latency / satellite grading active)" : ""
                return String(format: "Live ICMP RTT: %.1f ms%@%@", rtt, jit, sat)
            }()
            return ContextualHelpTopic(
                title: "Latency & Jitter",
                summary: "Measures 3-packet ICMP RTT to 1.1.1.1 (or 2606:4700:4700::1111) and inter-packet jitter (stddev).",
                liveValueNote: note,
                thresholds: [
                    MetricThresholdBand(label: "Good", range: snapshot.isHighLatencyLink ? "< 120 ms" : "< 25 ms", status: .good),
                    MetricThresholdBand(label: "Fair", range: snapshot.isHighLatencyLink ? "120–650 ms" : "25–80 ms", status: .fair),
                    MetricThresholdBand(label: "Poor", range: snapshot.isHighLatencyLink ? "> 650 ms" : "> 80 ms", status: .poor)
                ],
                bullets: [
                    "High jitter (> 15 ms) causes choppy voice/video even when average RTT looks acceptable.",
                    "Bufferbloat during uploads spikes RTT; run Speed & RPM (networkQuality) to isolate."
                ]
            )
        case .packetLoss:
            return ContextualHelpTopic(
                title: "Packet Loss",
                summary: "Percentage of ICMP echo probes that received no reply.",
                liveValueNote: snapshot.lossPct.map { String(format: "Live loss: %.1f%%", $0) },
                thresholds: [
                    MetricThresholdBand(label: "Good", range: "0%", status: .good),
                    MetricThresholdBand(label: "Fair", range: "0.1% – 1.9%", status: .fair),
                    MetricThresholdBand(label: "Poor", range: ">= 2.0% (triggers externalPacketLoss)", status: .poor)
                ],
                bullets: [
                    "Wi-Fi co-channel interference, low SNR, or ISP uplink congestion.",
                    "If loss is 0% on LAN but > 2% externally, the issue is upstream of your router."
                ]
            )
        case .dnsLookup:
            let threshold = ScutilDNSParser.healthyDNSThresholdMs(linkLatencyMs: snapshot.latencyMs)
            var note = String(format: "Healthy ceiling at current RTT: < %.0f ms", threshold)
            if let dns = snapshot.dnsSystemMs {
                note = String(format: "Live mDNSResponder: %.0f ms · %@", dns, note)
            }
            if snapshot.resolver.isBenignExpectedOverlay {
                note += " · Benign overlay detected (e.g., Tailscale MagicDNS)"
            }
            return ContextualHelpTopic(
                title: "DNS Lookup (mDNSResponder)",
                summary: "Uncached dnssd resolution latency through macOS mDNSResponder, graded relative to your base link RTT.",
                liveValueNote: note,
                thresholds: [
                    MetricThresholdBand(label: "Good", range: String(format: "< %.0f ms (RTT-scaled)", threshold), status: .good),
                    MetricThresholdBand(label: "Fair", range: String(format: "%.0f – %.0f ms", threshold, threshold * 1.5), status: .fair),
                    MetricThresholdBand(label: "Poor", range: String(format: "> %.0f ms or timeout", threshold * 1.5), status: .poor)
                ],
                bullets: [
                    "DNS naturally rises under heavy interface load (NetworkLoadSampler) or higher base RTT.",
                    "Benign overlays (Tailscale MagicDNS, corporate split-DNS) are preserved unless DNS actually fails."
                ]
            )
        case .linkQuality:
            if snapshot.transport == .wiredEthernet {
                let eth = snapshot.ethernetMetrics
                let note = eth.map { "\(snapshot.interface): \($0.linkSpeedMbps.map { "\($0) Mbps" } ?? "link") \($0.duplex.rawValue) · error delta: \($0.totalErrorDelta)" }
                return ContextualHelpTopic(
                    title: "Ethernet Link",
                    summary: "Physical ifconfig media speed/duplex (1000baseT / 2.5G / 10G full-duplex) and interface frame error deltas.",
                    liveValueNote: note,
                    thresholds: [
                        MetricThresholdBand(label: "Good", range: "Full-duplex, 0 error delta", status: .good),
                        MetricThresholdBand(label: "Fair", range: "Minor error delta or < 1G", status: .fair),
                        MetricThresholdBand(label: "Poor", range: "Half-duplex or link down", status: .poor)
                    ],
                    bullets: [
                        "Half-duplex negotiation or rising ierrors/oerrors indicates a bad cable, adapter, or switch port."
                    ]
                )
            }
            let wifi = snapshot.wifi
            let note: String? = wifi.map { w in
                let snrText = (w.rssi != 0 && w.noise != 0) ? "\(w.rssi - w.noise) dB SNR" : "noise floor unavailable"
                return "RSSI \(w.rssi) dBm · \(snrText) · PHY \(Int(w.txRateMbps.rounded())) Mbps"
            }
            return ContextualHelpTopic(
                title: "Wi-Fi Signal & PHY",
                summary: "Measures RSSI, noise floor, positive SNR (rssi - noise), and negotiated PHY transmit rate.",
                liveValueNote: note,
                thresholds: [
                    MetricThresholdBand(label: "Good", range: ">= -67 dBm", status: .good),
                    MetricThresholdBand(label: "Fair", range: "-68 to -75 dBm", status: .fair),
                    MetricThresholdBand(label: "Poor", range: "< -75 dBm", status: .poor)
                ],
                bullets: [
                    "Low SNR (< 20 dB) causes retries and lower PHY rates even when RSSI looks moderate.",
                    "5 GHz / 6 GHz channels offer higher throughput with less interference than 2.4 GHz."
                ]
            )
        }
    }

    public static func telemetryAndAFMHelp(
        snapshot: HealthSnapshot,
        pollingMode: PollingMode,
        pollingIntervalSeconds: TimeInterval?,
        afmStateLabel: String,
        loadSummary: String?,
        level: ExperienceLevel
    ) -> ContextualHelpTopic {
        let intervalText = pollingIntervalSeconds.map { "\(Int($0.rounded()))s" } ?? "paused"
        let loadText = loadSummary ?? "Idle"
        return ContextualHelpTopic(
            title: level == .beginner ? "Live Monitor & On-Device AI" : "Telemetry, Polling & On-Device AFM",
            summary: "NetPilot samples interface throughput (NetworkLoadSampler), adapts polling cadence to power/focus state, and runs Apple Foundation Models strictly on-device.",
            liveValueNote: "Load: \(loadText) · Polling: \(pollingMode.displayLabel) (\(intervalText)) · AFM: \(afmStateLabel)",
            bullets: [
                "NetworkLoadSampler: Distinguishes an idle link from active ↓/↑ transfers that can inflate latency or DNS.",
                "Adaptive Polling: Scales across AC, Battery, Low Power Mode, Passive, and Review Hold.",
                "On-Device AI: AFMInferenceGate serializes Apple Silicon inference with zero cloud calls; healthy links use 0 AI calls."
            ]
        )
    }

    public static func packetPathHelp(
        snapshot: HealthSnapshot,
        signals: Set<FaultSignal>,
        level: ExperienceLevel
    ) -> [(hop: PacketPathHop, label: String, status: MetricStatus, description: String)] {
        PacketPathHop.allCases.map { hop in
            let status = PacketPathHop.healthStatus(for: hop, snapshot: snapshot, signals: signals)
            let label = hop.label(for: level)
            let desc: String
            switch hop {
            case .localDevice:
                desc = level == .beginner ? "Your Mac's network settings, proxy, and lookup cache." : "Local interface, DNS cache, proxy, and MTU settings."
            case .localLink:
                desc = level == .beginner ? "Your Wi-Fi signal or Ethernet cable to the router." : "Wi-Fi RSSI/SNR/PHY or Ethernet duplex & frame errors."
            case .localNetwork:
                desc = level == .beginner ? "Your home or office router." : "Default gateway reachability, ARP/LAN RTT, and captive portal."
            case .internetEdge:
                desc = level == .beginner ? "Your internet provider and path to websites." : "External ICMP RTT, jitter, packet loss, and ISP/public DNS."
            case .appsAndProbes:
                desc = level == .beginner ? "How smoothly video calls and apps respond." : "End-to-end responsiveness under load (RPM / bufferbloat)."
            }
            return (hop: hop, label: label, status: status, description: desc)
        }
    }

    public static func experienceLevelHelp(current: ExperienceLevel) -> ContextualHelpTopic {
        ContextualHelpTopic(
            title: "View Mode: \(current.brandWordmark) (\(current.displayName))",
            summary: "Click the titlebar wordmark to toggle between netpilot (Simple) and NETPILOT (Pro), or pick a mode below.",
            liveValueNote: "Active: \(current.displayName) — \(current.shortSubtitle)",
            bullets: [
                "netpilot (Simple, ⌥⌘1): Plain-English health & Q&A.",
                "NETPILOT (Pro, ⌥⌘2): Full telemetry, commands & 91-fix library."
            ]
        )
    }

    public static func fixHelp(
        for fix: CatalogFix,
        hasCapturedRevert: Bool,
        level: ExperienceLevel
    ) -> ContextualHelpTopic {
        let kindLabel = fix.fixKind.rawValue == "probe" ? "Read-Only Probe" : "Configuration Fix"
        let revertText: String
        if hasCapturedRevert {
            revertText = "Pre-fix baseline captured"
        } else if fix.revertCommand != nil {
            revertText = "Auto-captures baseline before apply"
        } else {
            revertText = "Stateless / non-destructive"
        }

        var bullets = [
            "Type: \(kindLabel) · Privilege: \(fix.effectivePrivilege)",
            "Category: \(fix.category ?? "General")",
            "Revertability: \(revertText)",
            "Expected Impact: \(fix.expectedImpact)"
        ]
        if level == .professional {
            bullets.append("Fix ID: \(fix.id)")
        }
        if let auth = fix.authNote, !auth.isEmpty {
            bullets.append("Auth Note: \(auth)")
        }

        return ContextualHelpTopic(
            title: fix.title,
            summary: fix.summary,
            liveValueNote: nil,
            thresholds: [],
            bullets: bullets
        )
    }
}
