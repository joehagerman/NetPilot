import Foundation

public enum ExperienceLevel: Int, Codable, Sendable, CaseIterable, Comparable {
    case beginner = 0
    case intermediate = 1
    case professional = 2

    public static let defaultsKey = "netpilot.experienceLevel"

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .beginner: return "Beginner"
        case .intermediate: return "Intermediate"
        case .professional: return "Professional"
        }
    }

    public var brandWordmark: String {
        switch self {
        case .beginner: return "netpilot"
        case .intermediate: return "netPILOT"
        case .professional: return "NETPILOT"
        }
    }

    public var shortSubtitle: String {
        switch self {
        case .beginner: return "Simple status & plain-English Q&A"
        case .intermediate: return "Live metrics & guided fixes"
        case .professional: return "Full telemetry, commands & 91-fix library"
        }
    }

    public var showsNumericMetrics: Bool { self >= .intermediate }
    public var showsTechnicalSubtexts: Bool { self == .professional }
    public var showsNetworkDetailsSection: Bool { self == .professional }
    public var showsPipelineTrace: Bool { self == .professional }
    public var showsShellCommands: Bool { self == .professional }
    public var showsOptionPickers: Bool { self >= .intermediate }
    public var showsCandidateTable: Bool { self >= .intermediate }
    public var showsDossierButton: Bool { self >= .intermediate }
    public var showsTelemetryStatusPill: Bool { self == .professional }
    public var showsStaleBadges: Bool { self >= .intermediate }
}

public enum ExperienceCycleDirection: Int, Codable, Sendable, Equatable {
    case ascending = 1
    case descending = -1
}

public struct ExperienceLevelCycler: Sendable, Equatable {
    public private(set) var level: ExperienceLevel
    public private(set) var direction: ExperienceCycleDirection

    public init(level: ExperienceLevel = .intermediate, direction: ExperienceCycleDirection? = nil) {
        self.level = level
        if let direction {
            self.direction = direction
        } else {
            self.direction = (level == .professional) ? .descending : .ascending
        }
    }

    /// Advances along the bounce cycle:
    /// beginner -> intermediate -> professional -> intermediate -> beginner -> ...
    @discardableResult
    public mutating func advance() -> ExperienceLevel {
        switch (level, direction) {
        case (.beginner, _):
            level = .intermediate
            direction = .ascending
        case (.intermediate, .ascending):
            level = .professional
            direction = .descending
        case (.professional, _):
            level = .intermediate
            direction = .descending
        case (.intermediate, .descending):
            level = .beginner
            direction = .ascending
        }
        return level
    }

    /// Synchronizes explicit menu selections without breaking the next bounce step.
    public mutating func select(_ newLevel: ExperienceLevel) {
        level = newLevel
        if newLevel == .beginner {
            direction = .ascending
        } else if newLevel == .professional {
            direction = .descending
        }
    }
}

public enum PacketPathHop: String, Codable, Sendable, CaseIterable, Identifiable {
    case localDevice
    case localLink
    case localNetwork
    case internetEdge
    case appsAndProbes

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .localDevice: return "laptopcomputer"
        case .localLink: return "wifi"
        case .localNetwork: return "network"
        case .internetEdge: return "globe"
        case .appsAndProbes: return "app.connected.to.app.below.fill"
        }
    }

    public func label(for level: ExperienceLevel) -> String {
        switch self {
        case .localDevice: return level == .beginner ? "Your Mac" : "Local Mac"
        case .localLink: return level == .beginner ? "Wi-Fi / Wire" : (level == .intermediate ? "Link" : "L2 Link")
        case .localNetwork: return level == .beginner ? "Router" : (level == .intermediate ? "Router & LAN" : "Gateway / LAN")
        case .internetEdge: return level == .beginner ? "Internet" : (level == .intermediate ? "Internet" : "WAN / DNS")
        case .appsAndProbes: return level == .beginner ? "Apps" : "Apps & Probes"
        }
    }

    public static func healthStatus(
        for hop: PacketPathHop,
        snapshot: HealthSnapshot,
        signals: Set<FaultSignal>
    ) -> MetricStatus {
        switch hop {
        case .localDevice:
            if !snapshot.hasIP && snapshot.transport != .offline { return .fair }
            return .good
        case .localLink:
            if snapshot.transport == .offline { return .poor }
            if signals.contains(.wifiWeakSignal) { return .poor }
            if let w = snapshot.wifi, w.rssi < -70 { return .fair }
            return .good
        case .localNetwork:
            if signals.contains(.gatewayUnreachable) { return .poor }
            if let lat = snapshot.latencyMs, lat > 150 { return .poor }
            if let lat = snapshot.latencyMs, lat > 60 { return .fair }
            return .good
        case .internetEdge:
            if signals.contains(.captivePortalDetected) || signals.contains(.dnsResolutionFailed) { return .poor }
            if signals.contains(.dnsHighLatency) || signals.contains(.externalPacketLoss) { return .fair }
            return .good
        case .appsAndProbes:
            if snapshot.webReachable == false { return .poor }
            return .good
        }
    }
}

public enum QualitativeMetricsFormatter {
    public struct QualitativeTile: Sendable, Equatable {
        public let title: String
        public let value: String
        public let subtext: String
        public let status: MetricStatus
        public let health: Double

        public init(title: String, value: String, subtext: String, status: MetricStatus, health: Double) {
            self.title = title
            self.value = value
            self.subtext = subtext
            self.status = status
            self.health = health
        }
    }

    public static func tiles(for snap: HealthSnapshot, isScanning: Bool) -> [QualitativeTile] {
        // 1. Speed
        let speedTile: QualitativeTile = {
            guard snap.transport != .offline, let lat = snap.latencyMs else {
                return QualitativeTile(title: "Speed", value: "Offline", subtext: "No internet response", status: .poor, health: 0.0)
            }
            if lat < 60 {
                return QualitativeTile(title: "Speed", value: "Fast", subtext: "Responsive connection", status: .good, health: 0.95)
            } else if lat <= 150 {
                return QualitativeTile(title: "Speed", value: "Okay", subtext: "Slight delay", status: .fair, health: 0.65)
            } else {
                return QualitativeTile(title: "Speed", value: "Slow", subtext: "Noticeable lag", status: .poor, health: 0.25)
            }
        }()

        // 2. Stability
        let stabilityTile: QualitativeTile = {
            guard snap.transport != .offline else {
                return QualitativeTile(title: "Stability", value: "Offline", subtext: "Not connected", status: .poor, health: 0.0)
            }
            let loss = snap.lossPct ?? 0
            if loss == 0 {
                return QualitativeTile(title: "Stability", value: "Rock Solid", subtext: "No dropped data", status: .good, health: 1.0)
            } else if loss <= 3 {
                return QualitativeTile(title: "Stability", value: "Minor Drops", subtext: "Occasional hiccups", status: .fair, health: 0.6)
            } else {
                return QualitativeTile(title: "Stability", value: "Unstable", subtext: "Some packets lost", status: .poor, health: 0.2)
            }
        }()

        // 3. Web Lookup
        let lookupTile: QualitativeTile = {
            guard snap.transport != .offline, let dns = snap.dnsSystemMs else {
                return QualitativeTile(title: "Web Lookup", value: "Stuck", subtext: "Cannot look up sites", status: .poor, health: 0.0)
            }
            let cutoff = ScutilDNSParser.healthyDNSThresholdMs(linkLatencyMs: snap.latencyMs)
            if dns <= cutoff {
                return QualitativeTile(title: "Web Lookup", value: "Quick", subtext: "Sites open promptly", status: .good, health: 0.95)
            } else if dns <= 250 {
                return QualitativeTile(title: "Web Lookup", value: "Sluggish", subtext: "Websites wait to start", status: .fair, health: 0.55)
            } else {
                return QualitativeTile(title: "Web Lookup", value: "Stuck", subtext: "Slow address lookup", status: .poor, health: 0.2)
            }
        }()

        // 4. Wi-Fi Signal or Wired Link
        let linkTile: QualitativeTile = {
            if snap.transport == .wiredEthernet {
                let up = snap.grade != .offline
                return QualitativeTile(
                    title: "Wired Link",
                    value: up ? "Connected" : "Unplugged",
                    subtext: up ? "Direct Ethernet cable" : "Check cable connection",
                    status: up ? .good : .poor,
                    health: up ? 1.0 : 0.0
                )
            }
            if isScanning {
                return QualitativeTile(title: "Wi-Fi Signal", value: "Checking", subtext: "Scanning nearby networks", status: .unknown, health: 0.5)
            }
            guard let wifi = snap.wifi else {
                return QualitativeTile(title: "Wi-Fi Signal", value: "Off", subtext: "Wi-Fi is disconnected", status: .poor, health: 0.0)
            }
            if wifi.rssi >= -65 {
                return QualitativeTile(title: "Wi-Fi Signal", value: "Strong", subtext: "Great room coverage", status: .good, health: 0.95)
            } else if wifi.rssi >= -75 {
                return QualitativeTile(title: "Wi-Fi Signal", value: "Fair", subtext: "Moderate coverage", status: .fair, health: 0.65)
            } else {
                return QualitativeTile(title: "Wi-Fi Signal", value: "Weak", subtext: "Move closer to router", status: .poor, health: 0.25)
            }
        }()

        return [speedTile, stabilityTile, lookupTile, linkTile]
    }

    public static func friendlyHeadline(for snap: HealthSnapshot) -> String {
        switch snap.grade {
        case .good:
            return "Your connection is strong and websites are loading smoothly."
        case .captive:
            return "This Wi-Fi requires signing in through a browser page."
        case .offline:
            return "Your Mac isn't connected to the internet right now."
        case .fair, .poor:
            if let first = snap.issues.first {
                let t = first.title.lowercased()
                if t.contains("dns") {
                    return "Your connection is up, but websites are taking a moment to start loading."
                }
                if t.contains("loss") || t.contains("packet") {
                    return "Your connection is dropping some data, which can make calls or streams stutter."
                }
                if t.contains("signal") || t.contains("wi-fi") || t.contains("wifi") {
                    return "Your Wi-Fi signal is weak here—moving closer to the router may help."
                }
                if t.contains("latency") || t.contains("ping") {
                    return "Your connection is experiencing noticeable lag right now."
                }
            }
            return snap.grade == .fair
                ? "Your connection is working, though it's a bit slower than usual."
                : "Your connection is having trouble right now—try one of the suggested fixes below."
        }
    }
}
