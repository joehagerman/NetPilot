import Foundation

// MARK: - Core Transport, Fault Signals & Resolver Context

public enum ActiveTransport: String, Codable, Sendable, CaseIterable {
    case wiredEthernet
    case wifi
    case vpnOverEthernet
    case vpnOverWiFi
    case offline

    public var usesWiFi: Bool {
        self == .wifi || self == .vpnOverWiFi
    }

    public var usesVPN: Bool {
        self == .vpnOverEthernet || self == .vpnOverWiFi
    }
}

public enum FaultSignal: String, Hashable, Codable, Sendable, CaseIterable {
    case dnsHighLatency
    case dnsResolutionFailed
    case gatewayUnreachable
    case externalPacketLoss
    case wifiWeakSignal
    case ethernetLinkDegraded
    case ethernetPacketErrors
    case captivePortalDetected
    case staleProxyOrWPAD
    case brokenGlobalIPv6
    case pathMTUSuspected
}

public struct ResolverContext: Codable, Sendable, Equatable {
    public var systemDNSLatencyMs: Double?
    public var scopedSplitDNSDomains: [String]
    public var activeVPNInterfaces: [String]
    public var localLoopbackResolvers: [String]
    public var usesLocalLoopbackResolver: Bool
    public var isBenignExpectedOverlay: Bool
    public var overlayName: String?

    public init(
        systemDNSLatencyMs: Double? = nil,
        scopedSplitDNSDomains: [String] = [],
        activeVPNInterfaces: [String] = [],
        localLoopbackResolvers: [String] = [],
        usesLocalLoopbackResolver: Bool = false,
        isBenignExpectedOverlay: Bool = false,
        overlayName: String? = nil
    ) {
        self.systemDNSLatencyMs = systemDNSLatencyMs
        self.scopedSplitDNSDomains = scopedSplitDNSDomains
        self.activeVPNInterfaces = activeVPNInterfaces
        self.localLoopbackResolvers = localLoopbackResolvers
        self.usesLocalLoopbackResolver = usesLocalLoopbackResolver || !localLoopbackResolvers.isEmpty
        self.isBenignExpectedOverlay = isBenignExpectedOverlay
        self.overlayName = overlayName
    }

    /// Pure parser for `scutil --dns` (and optional `ifconfig` output) with zero OS calls.
    public static func parse(
        scutilDNS: String,
        ifconfigOutput: String = "",
        systemDNSLatencyMs: Double?,
        linkLatencyMs: Double? = nil,
        captivePortal: Bool?
    ) -> ResolverContext {
        ScutilDNSParser.parse(
            scutilDNS,
            ifconfigOutput: ifconfigOutput,
            systemDNSLatencyMs: systemDNSLatencyMs,
            linkLatencyMs: linkLatencyMs,
            captivePortal: captivePortal
        )
    }
}

public enum ScutilDNSParser {
    /// Shared link-latency-aware healthy DNS threshold across `ScutilDNSParser`, `FaultClassifier`, and `HealthGrader`.
    public static func healthyDNSThresholdMs(linkLatencyMs: Double?) -> Double {
        guard let linkLatencyMs else { return 180.0 }
        return max(180.0, linkLatencyMs * 3.0 + 40.0)
    }

    public static func parse(
        _ scutilDNS: String,
        ifconfigOutput: String = "",
        systemDNSLatencyMs: Double?,
        linkLatencyMs: Double? = nil,
        captivePortal: Bool?
    ) -> ResolverContext {
        var domains: [String] = []
        var vpnIfaces: [String] = []
        var localResolvers: [String] = []
        var usesGlobalLocalOrOverlay = false
        var detectedOverlays: [String] = []

        func addOverlay(_ name: String) {
            if !detectedOverlays.contains(name) {
                detectedOverlays.append(name)
            }
        }

        let blocks = scutilDNS.components(separatedBy: "resolver #")
        for block in blocks.dropFirst() {
            let lines = block.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }

            // First pass: check whether this resolver block is domain-scoped (e.g. `domain : corp.internal`).
            var blockIsScoped = false
            for line in lines {
                if line.hasPrefix("domain   :") || line.hasPrefix("domain :") {
                    if let idx = line.firstIndex(of: ":") {
                        let dom = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                        if !dom.isEmpty, dom != ".", dom != "local", !dom.hasSuffix(".arpa") {
                            blockIsScoped = true
                            if !domains.contains(dom) {
                                domains.append(dom)
                            }
                        } else if dom == "local" || dom.hasSuffix(".arpa") {
                            blockIsScoped = true
                        }
                    }
                }
            }

            // Second pass: inspect nameservers, VPN interfaces, and DNSProxy only in context of scoping.
            for line in lines {
                if line.hasPrefix("nameserver[") {
                    if let idx = line.firstIndex(of: ":") {
                        let ns = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces).lowercased()
                        if ns == "100.100.100.100" || ns == "fd7a:115c:a1e0::53" {
                            if !blockIsScoped {
                                usesGlobalLocalOrOverlay = true
                                if !localResolvers.contains(ns) { localResolvers.append(ns) }
                                addOverlay("Tailscale MagicDNS")
                            }
                        } else if ns.hasPrefix("127.") || ns == "::1" {
                            if !blockIsScoped {
                                usesGlobalLocalOrOverlay = true
                                if !localResolvers.contains(ns) { localResolvers.append(ns) }
                                addOverlay("Local DNS Proxy (\(ns))")
                            }
                        }
                    }
                } else if line.contains("if_index"), let r = line.range(of: #"\((utun\d+|ipsec\d+|ppp\d+)\)"#, options: .regularExpression) {
                    let iface = String(line[r].dropFirst().dropLast())
                    if !vpnIfaces.contains(iface) {
                        vpnIfaces.append(iface)
                    }
                    if !blockIsScoped {
                        addOverlay("VPN Tunnel DNS (\(iface))")
                    }
                } else if line.localizedCaseInsensitiveContains("DNSProxy") {
                    if !blockIsScoped {
                        usesGlobalLocalOrOverlay = true
                        addOverlay("macOS Encrypted DNS Profile")
                    }
                }
            }
        }

        if !ifconfigOutput.isEmpty {
            for rawLine in ifconfigOutput.split(separator: "\n") {
                let line = String(rawLine)
                if line.hasPrefix("utun"), let colon = line.firstIndex(of: ":") {
                    let utun = String(line[..<colon])
                    if line.contains("UP") && line.contains("RUNNING") && !vpnIfaces.contains(utun) {
                        vpnIfaces.append(utun)
                    }
                }
            }
        }

        // Collapse redundant VPN Tunnel DNS label if Tailscale MagicDNS already identified the same tunnel
        if detectedOverlays.contains("Tailscale MagicDNS") {
            detectedOverlays.removeAll { $0.hasPrefix("VPN Tunnel DNS (") }
        }
        let combinedOverlayName = detectedOverlays.isEmpty ? nil : detectedOverlays.joined(separator: " + ")

        let hasGlobalOverlay = usesGlobalLocalOrOverlay || combinedOverlayName != nil
        let threshold = healthyDNSThresholdMs(linkLatencyMs: linkLatencyMs)
        let resolvesCleanly = (systemDNSLatencyMs != nil) && ((systemDNSLatencyMs ?? 999_999) < threshold) && (captivePortal != true)
        return ResolverContext(
            systemDNSLatencyMs: systemDNSLatencyMs,
            scopedSplitDNSDomains: domains,
            activeVPNInterfaces: vpnIfaces,
            localLoopbackResolvers: localResolvers,
            usesLocalLoopbackResolver: usesGlobalLocalOrOverlay,
            isBenignExpectedOverlay: hasGlobalOverlay && resolvesCleanly,
            overlayName: combinedOverlayName
        )
    }
}

// MARK: - Health Grading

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

// MARK: - Raw Measurements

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
    public var transport: ActiveTransport = .offline
    public var activeTarget: ActiveNetworkTarget? = nil
    public var ethernetMetrics: EthernetLinkMetrics? = nil
    public var resolver: ResolverContext = ResolverContext()
    public var wifi: WiFiLink?

    public var ip: String?
    public var ipv6: String?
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
    public var probeResults: ProbeResults? = nil
    public var isConstrained: Bool = false
    public var dhcpServer: String? = nil
    public var activeEthernetInterface: String? = nil
    public var currentIPv6Mode: String? = nil
    public var currentMTU: Int? = nil

    // Filled by HealthGrader
    public var grade: HealthGrade = .offline
    public var headline = ""
    public var issues: [HealthIssue] = []

    public var targetInterface: String { interface }
    public var latencyMs: Double? { internetPing?.avgMs }
    public var jitterMs: Double? { internetPing?.stddevMs }
    public var lossPct: Double? { internetPing.map { $0.lossPct } }
    public var packetLossPct: Double { lossPct ?? 0 }
    public var hasRoutableIPv4: Bool {
        guard let v4 = ip, !v4.isEmpty else { return false }
        return !v4.hasPrefix("169.254.")
    }
    public var hasRoutableIPv6: Bool {
        guard let v6 = ipv6?.lowercased(), !v6.isEmpty else { return false }
        return !v6.hasPrefix("fe80:") && v6 != "::1"
    }
    public var hasIP: Bool { hasRoutableIPv4 || hasRoutableIPv6 }

    public var effectiveDNSLatencyMs: Double? {
        resolver.systemDNSLatencyMs ?? dnsSystemMs
    }

    /// Satellite / in-flight style link: very high but steady latency with little loss.
    public var isHighLatencyLink: Bool {
        guard let l = latencyMs, let loss = lossPct else { return false }
        return l >= 450 && loss < 10
    }

    public init() {}
}

// MARK: - Before / After Comparison & Deterministic Verification

public struct MetricDelta: Codable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var unit: String
    public var before: Double?
    public var after: Double?
    public var lowerIsBetter: Bool
    public var minAbsTolerance: Double

    public init(
        name: String,
        unit: String,
        before: Double?,
        after: Double?,
        lowerIsBetter: Bool,
        minAbsTolerance: Double = 0.5
    ) {
        self.name = name
        self.unit = unit
        self.before = before
        self.after = after
        self.lowerIsBetter = lowerIsBetter
        self.minAbsTolerance = minAbsTolerance
    }

    public var improved: Bool? {
        guard let b = before, let a = after, abs(a - b) > minAbsTolerance else { return nil }
        return lowerIsBetter ? a < b : a > b
    }

    public var formatted: String {
        func f(_ v: Double?) -> String { v.map { String(format: "%.0f", $0) } ?? "—" }
        var s = "\(f(before)) → \(f(after)) \(unit)"
        if unit == "dBm" {
            if let b = before, let a = after, abs(a - b) >= minAbsTolerance {
                let diff = a - b
                s += String(format: " (%@%.0f dB)", diff > 0 ? "+" : "−", abs(diff))
            }
        } else if unit == "%" {
            if let b = before, let a = after, abs(a - b) >= minAbsTolerance {
                let diff = a - b
                s += String(format: " (%@%.0f pp)", diff > 0 ? "+" : "−", abs(diff))
            }
        } else if let b = before, let a = after, b > 0, abs(a - b) > minAbsTolerance {
            let pct = (a - b) / b * 100
            s += String(format: " (%@%.0f%%)", pct > 0 ? "+" : "−", abs(pct))
        }
        return s
    }

    public static func compare(_ before: HealthSnapshot, _ after: HealthSnapshot) -> [MetricDelta] {
        [
            MetricDelta(name: "Latency", unit: "ms", before: before.latencyMs, after: after.latencyMs, lowerIsBetter: true, minAbsTolerance: 8.0),
            MetricDelta(name: "Jitter", unit: "ms", before: before.jitterMs, after: after.jitterMs, lowerIsBetter: true, minAbsTolerance: 5.0),
            MetricDelta(name: "Packet loss", unit: "%", before: before.lossPct, after: after.lossPct, lowerIsBetter: true, minAbsTolerance: 1.0),
            MetricDelta(name: "DNS lookup", unit: "ms", before: before.dnsSystemMs, after: after.dnsSystemMs, lowerIsBetter: true, minAbsTolerance: 8.0),
            MetricDelta(name: "Web response", unit: "ms", before: before.webResponseMs, after: after.webResponseMs, lowerIsBetter: true, minAbsTolerance: 25.0),
        ]
    }
}

public struct PostFixVerificationResult: Codable, Sendable {
    public let verdict: String        // "keep" | "revert" | "followup"
    public let summary: String
    public let nextFixID: String?
    public let deltaSummary: String
    public let isAFM: Bool
    public let outcomeKind: String    // "improved" | "unchanged" | "regressed" | "divergent"

    public init(
        verdict: String,
        summary: String,
        nextFixID: String? = nil,
        deltaSummary: String,
        isAFM: Bool,
        outcomeKind: String = "unchanged"
    ) {
        self.verdict = verdict
        self.summary = summary
        self.nextFixID = nextFixID
        self.deltaSummary = deltaSummary
        self.isAFM = isAFM
        self.outcomeKind = outcomeKind
    }
}

public typealias Stage5VerificationResult = PostFixVerificationResult

// MARK: - Pipeline Trace & Static About Copy

public struct TriageStageTrace: Codable, Sendable, Identifiable {
    public let id: String
    public let stage: String
    public let summary: String
    public let source: String
    public let durationMs: Double

    public init(stage: String, summary: String, source: String, durationMs: Double = 0) {
        self.id = stage
        self.stage = stage
        self.summary = summary
        self.source = source
        self.durationMs = durationMs
    }
}

public enum NetPilotAbout {
    public static let oneLiner = "A deterministic-first macOS network diagnostics and optimization tool pairing native Swift telemetry gating with single-pass Apple Foundation Model synthesis."

    public static let technicalPitch = "NetPilot monitors macOS Wi-Fi and wired Ethernet connectivity natively using CoreWLAN, SCDynamicStore, and POSIX interface telemetry with zero background subprocess bloat. Healthy connections fast-path in milliseconds with zero AI calls. When a fault signal fires, Swift runs targeted typed probes, pre-filters an audited 91-entry (32 actionable fixes, 59 read-only diagnostics; schema 2.3.0) privilege-tiered optimization catalog through deterministic safety and telemetry gates, captures pre-fix system state for true one-click rollback, and invokes a single bounded Apple Foundation Model pass on Apple Silicon to synthesize the root cause and rank eligible fixes."
}

// MARK: - Trends

public enum ChangeTrend: String, Codable, Sendable {
    case faster
    case slower
    case steady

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

public func calculateTrend(
    current: Double?,
    previous: Double?,
    lowerIsBetter: Bool,
    thresholdPct: Double = 3.0,
    minAbsDelta: Double = 0.0
) -> ChangeTrend {
    guard let c = current, let p = previous else { return .steady }
    if p == 0 && c == 0 { return .steady }

    let base = abs(p) > 0.001 ? abs(p) : 1.0
    let diff = c - p
    let pct = (diff / base) * 100.0

    if abs(diff) < minAbsDelta || abs(pct) < thresholdPct {
        return .steady
    }

    if lowerIsBetter {
        return diff < 0 ? .faster : .slower
    } else {
        return diff > 0 ? .faster : .slower
    }
}

/// Pure dB delta trend for Wi-Fi RSSI (e.g., >= 6 dB change).
public func calculateRSSITrend(current: Int?, previous: Int?, minAbsDbDelta: Int = 6) -> ChangeTrend {
    guard let c = current, let p = previous, c != 0, p != 0 else { return .steady }
    let diff = c - p
    if abs(diff) < minAbsDbDelta { return .steady }
    return diff > 0 ? .faster : .slower
}

// MARK: - Command Execution

public struct CommandExecutionResult: Codable, Sendable {
    public var exitCode: Int32
    public var output: String
    public var durationMs: Double
    public var succeeded: Bool
    public init(exitCode: Int32, output: String, durationMs: Double, succeeded: Bool) {
        self.exitCode = exitCode; self.output = output; self.durationMs = durationMs; self.succeeded = succeeded
    }
}

public extension HealthSnapshot {
    var displayNetworkLabel: String {
        if transport == .wiredEthernet {
            return serviceName.isEmpty ? "Ethernet" : serviceName
        }
        if let ssid = wifi?.ssid?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ssid.isEmpty,
           !ssid.hasPrefix("<"),
           ssid != "[REDACTED-SSID]" {
            return ssid
        }
        if transport == .wifi {
            return "Wi-Fi"
        }
        return serviceName.isEmpty ? "Network" : serviceName
    }
}
