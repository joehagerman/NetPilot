import Foundation

// MARK: - Health grading

/// Overall verdict shown in the menu bar. Ordered from best to worst.
public enum HealthGrade: Int, Codable, Sendable, Comparable {
    case good = 0, fair, poor, captive, offline

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .good: "Internet is Good"
        case .fair: "Internet is Usable"
        case .poor: "Internet Needs Work"
        case .captive: "Wi-Fi Sign-in Required"
        case .offline: "No Internet"
        }
    }

    public var shortLabel: String {
        switch self {
        case .good: "Good"
        case .fair: "Usable"
        case .poor: "Needs work"
        case .captive: "Sign in"
        case .offline: "Offline"
        }
    }
}

/// Per-metric traffic light.
public enum MetricStatus: String, Codable, Sendable {
    case good, fair, poor, unknown
}

public struct HealthIssue: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var status: MetricStatus
    public var title: String
    public var detail: String
    /// False when nothing on this Mac can improve it (e.g. satellite latency).
    public var fixable: Bool

    public init(id: String, status: MetricStatus, title: String, detail: String, fixable: Bool) {
        self.id = id; self.status = status; self.title = title; self.detail = detail; self.fixable = fixable
    }
}

// MARK: - Raw measurements

public struct PingStats: Codable, Sendable, Equatable {
    public var sent: Int
    public var received: Int
    public var minMs: Double?
    public var avgMs: Double?
    public var maxMs: Double?
    public var stddevMs: Double?

    public var lossPct: Double { sent == 0 ? 100 : Double(sent - received) / Double(sent) * 100 }
    public var reachable: Bool { received > 0 }

    /// Parses macOS `ping` summary output.
    public static func parse(_ out: String) -> PingStats? {
        var sent = 0, recv = 0
        var found = false
        for line in out.split(separator: "\n") {
            if line.contains("packets transmitted") {
                let nums = line.split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
                if nums.count >= 2 { sent = Int(nums[0]); recv = Int(nums[1]); found = true }
            }
        }
        guard found else { return nil }
        var s = PingStats(sent: sent, received: recv)
        if let r = out.range(of: #"= [\d.]+/[\d.]+/[\d.]+/[\d.]+"#, options: .regularExpression) {
            let parts = out[r].dropFirst(2).split(separator: "/").compactMap { Double($0) }
            if parts.count == 4 { s.minMs = parts[0]; s.avgMs = parts[1]; s.maxMs = parts[2]; s.stddevMs = parts[3] }
        }
        return s
    }

    public init(sent: Int, received: Int, minMs: Double? = nil, avgMs: Double? = nil, maxMs: Double? = nil, stddevMs: Double? = nil) {
        self.sent = sent; self.received = received; self.minMs = minMs; self.avgMs = avgMs; self.maxMs = maxMs; self.stddevMs = stddevMs
    }
}

public struct WiFiLink: Codable, Sendable, Equatable {
    public var powerOn: Bool = true
    public var ssid: String?
    /// Where the name came from: "CoreWLAN", "Known-network match", etc.
    public var ssidSource: String = ""
    public var bssid: String?
    public var rssi: Int = 0
    public var noise: Int = 0
    public var txRateMbps: Double = 0
    public var channel: Int = 0
    public var band: String = ""
    public var associated: Bool { rssi != 0 }
    public var displayName: String { ssid ?? (associated ? "Wi-Fi (\(band), ch \(channel))" : "Not connected") }
    public init() {}
}

/// History macOS already keeps about the joined network (no NetPilot data store).
public struct NetworkProfileInfo: Codable, Sendable, Equatable {
    public var ssid: String
    public var firstJoined: Date?
    public var lastJoined: Date?
    public var knownAccessPoints: Int
    public var matchedBy: String
    public init(ssid: String, firstJoined: Date?, lastJoined: Date?, knownAccessPoints: Int, matchedBy: String) {
        self.ssid = ssid; self.firstJoined = firstJoined; self.lastJoined = lastJoined
        self.knownAccessPoints = knownAccessPoints; self.matchedBy = matchedBy
    }
}

// MARK: - Snapshot

public struct HealthSnapshot: Codable, Sendable {
    public var checkedAt = Date()
    public var durationMs: Double = 0

    public var interface = "en0"
    public var serviceName = "Wi-Fi"
    public var wifi: WiFiLink?

    public var ip: String?
    public var router: String?
    public var routerMAC: String?
    public var dnsServers: [String] = []
    /// Manually configured DNS for the service; empty means "automatic from network".
    public var customDNS: [String] = []

    public var gatewayPing: PingStats?
    public var internetPing: PingStats?
    public var dnsSystemMs: Double?
    public var dnsCloudflareMs: Double?
    public var dnsGoogleMs: Double?
    public var webResponseMs: Double?
    public var webReachable = false
    public var captivePortal: Bool?

    public var profile: NetworkProfileInfo?

    // Filled by HealthGrader
    public var grade: HealthGrade = .offline
    public var headline = ""
    public var issues: [HealthIssue] = []

    public var latencyMs: Double? { internetPing?.avgMs }
    public var jitterMs: Double? { internetPing?.stddevMs }
    public var lossPct: Double? { internetPing.map { $0.lossPct } }
    public var hasIP: Bool { (ip?.isEmpty == false) && !(ip ?? "").hasPrefix("169.254.") }

    /// Satellite / in-flight style link: very high but steady latency with little loss.
    public var isHighLatencyLink: Bool {
        guard let l = latencyMs, let loss = lossPct else { return false }
        return l >= 450 && loss < 10
    }

    public init() {}
}

// MARK: - Before / after comparison

public struct MetricDelta: Codable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var unit: String
    public var before: Double?
    public var after: Double?
    public var lowerIsBetter: Bool

    public var improved: Bool? {
        guard let b = before, let a = after, abs(a - b) > 0.5 else { return nil }
        return lowerIsBetter ? a < b : a > b
    }

    public var formatted: String {
        func f(_ v: Double?) -> String { v.map { String(format: unit == "%" ? "%.0f" : "%.0f", $0) } ?? "—" }
        var s = "\(f(before)) → \(f(after)) \(unit)"
        if let b = before, let a = after, b > 0, abs(a - b) > 0.5 {
            let pct = (a - b) / b * 100
            s += String(format: " (%@%.0f%%)", pct > 0 ? "+" : "−", abs(pct))
        }
        return s
    }

    public static func compare(_ before: HealthSnapshot, _ after: HealthSnapshot) -> [MetricDelta] {
        [
            MetricDelta(name: "Latency", unit: "ms", before: before.latencyMs, after: after.latencyMs, lowerIsBetter: true),
            MetricDelta(name: "Jitter", unit: "ms", before: before.jitterMs, after: after.jitterMs, lowerIsBetter: true),
            MetricDelta(name: "Packet loss", unit: "%", before: before.lossPct, after: after.lossPct, lowerIsBetter: true),
            MetricDelta(name: "DNS lookup", unit: "ms", before: before.dnsSystemMs, after: after.dnsSystemMs, lowerIsBetter: true),
            MetricDelta(name: "Web response", unit: "ms", before: before.webResponseMs, after: after.webResponseMs, lowerIsBetter: true),
        ]
    }
}

// MARK: - Scan

public struct ScannedWiFiNetwork: Codable, Sendable, Identifiable {
    public var id: String { "\(ssid)_\(bssid)_\(channel)" }
    public var ssid: String
    public var bssid: String
    public var rssi: Int
    public var channel: Int
    public var band: String
    public var isCurrent: Bool

    public var signalQuality: String {
        if rssi >= -55 { return "Excellent" }
        if rssi >= -67 { return "Good" }
        if rssi >= -75 { return "Fair" }
        return "Weak"
    }

    public init(ssid: String, bssid: String = "", rssi: Int, channel: Int, band: String, isCurrent: Bool = false) {
        self.ssid = ssid; self.bssid = bssid; self.rssi = rssi; self.channel = channel; self.band = band; self.isCurrent = isCurrent
    }
}

// MARK: - Trend Direction

public enum ChangeTrend: String, Codable, Sendable {
    case faster   // Green Up (Performance improved / faster)
    case slower   // Red Down (Performance degraded / slower)
    case steady   // Neutral (No substantial change)
    
    public var sfSymbol: String {
        switch self {
        case .faster: return "arrow.up.right"
        case .slower: return "arrow.down.right"
        case .steady: return "minus"
        }
    }
    
    public var menuSymbol: String {
        switch self {
        case .faster: return "▲"
        case .slower: return "▼"
        case .steady: return "—"
        }
    }
}

public func calculateTrend(current: Double?, previous: Double?, lowerIsBetter: Bool, thresholdPct: Double = 3.0) -> ChangeTrend {
    guard let c = current, let p = previous else { return .steady }
    if p == 0 && c == 0 { return .steady }
    
    let base = abs(p) > 0.001 ? abs(p) : 1.0
    let diff = c - p
    let pct = (diff / base) * 100.0
    
    if abs(pct) < thresholdPct {
        return .steady
    }
    
    if lowerIsBetter {
        return diff < 0 ? .faster : .slower
    } else {
        return diff > 0 ? .faster : .slower
    }
}

// MARK: - Command execution

public struct CommandExecutionResult: Codable, Sendable {
    public var exitCode: Int32
    public var output: String
    public var durationMs: Double
    public var succeeded: Bool
    public init(exitCode: Int32, output: String, durationMs: Double, succeeded: Bool) {
        self.exitCode = exitCode; self.output = output; self.durationMs = durationMs; self.succeeded = succeeded
    }
}
