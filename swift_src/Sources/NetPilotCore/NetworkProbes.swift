import Foundation
import CFNetwork
import Network

public struct ProbeResults: Codable, Sendable {
    public let hasPathMTUBlackhole: Bool
    public let hasReducedPathMTU: Bool
    public let hasStaleProxy: Bool
    public let hasBrokenIPv6: Bool
    public let encryptedDNSOverrideName: String?

    public init(
        hasPathMTUBlackhole: Bool,
        hasReducedPathMTU: Bool = false,
        hasStaleProxy: Bool,
        hasBrokenIPv6: Bool,
        encryptedDNSOverrideName: String?
    ) {
        self.hasPathMTUBlackhole = hasPathMTUBlackhole
        self.hasReducedPathMTU = hasReducedPathMTU
        self.hasStaleProxy = hasStaleProxy
        self.hasBrokenIPv6 = hasBrokenIPv6
        self.encryptedDNSOverrideName = encryptedDNSOverrideName
    }
}

public enum NetworkProbes {

    /// Runs all four diagnostic probes concurrently.
    public static func runAll(interfaceName: String = "en0", latencyMs: Double? = nil) async -> ProbeResults {
        async let mtu = detectPathMTUDetails(latencyMs: latencyMs)
        async let proxy = detectStaleProxy()
        async let ipv6 = detectBrokenIPv6(interfaceName: interfaceName)
        async let scutilOut = Shell.run("/usr/sbin/scutil", ["--dns"], timeout: 2.0)

        let mtuRes = await mtu
        let scutil = await scutilOut
        let overlayName: String?
        if scutil.status == 0 {
            overlayName = ScutilDNSParser.parse(
                scutil.output,
                systemDNSLatencyMs: nil,
                linkLatencyMs: latencyMs,
                captivePortal: false
            ).overlayName
        } else {
            overlayName = nil
        }

        return await ProbeResults(
            hasPathMTUBlackhole: mtuRes.blackhole,
            hasReducedPathMTU: mtuRes.reduced,
            hasStaleProxy: proxy,
            hasBrokenIPv6: ipv6,
            encryptedDNSOverrideName: overlayName
        )
    }

    // MARK: - 1. Path MTU Blackhole Probe

    /// Evaluates Path MTU results deterministically from probe outcomes (exposed for pure isolated unit tests).
    public static func evaluatePathMTUResults(
        baselinePingOK: Bool,
        fullDF1472OK: Bool,
        clampedDF1352OK: Bool,
        tlsHandshakeOK: () async -> Bool
    ) async -> (blackhole: Bool, reduced: Bool) {
        guard baselinePingOK else { return (false, false) }
        if fullDF1472OK {
            return (false, false)
        }
        guard clampedDF1352OK else { return (false, false) }
        // Reduced MTU (common on WireGuard/Tailscale/PPPoE/5G) is NOT a blackhole when PMTUD/TCP MSS clamping works!
        // Flag `blackhole = true` ONLY when a real HTTPS/TLS handshake stalls or fails.
        let tlsOK = await tlsHandshakeOK()
        return (blackhole: !tlsOK, reduced: true)
    }

    /// Computes latency-aware HTTPS/TLS verification timeout (`max(4.0, (latencyMs * 4.0) / 1000.0)`).
    public static func tlsVerificationTimeoutSeconds(latencyMs: Double?) -> TimeInterval {
        max(4.0, ((latencyMs ?? 50.0) * 4.0) / 1000.0)
    }

    public static func verifyTLSHandshake(url: URL = URL(string: "https://www.apple.com")!, timeout: TimeInterval) async -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = timeout
        do {
            let (_, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse {
                return (100...499).contains(http.statusCode)
            }
            return true
        } catch {
            return false
        }
    }

    public static func detectPathMTUDetails(
        target: String = "1.1.1.1",
        latencyMs: Double? = nil
    ) async -> (blackhole: Bool, reduced: Bool) {
        let pingWaitMs = Int(max(1000.0, (latencyMs ?? 50.0) * 2.5))
        let procTimeout = max(2.5, Double(pingWaitMs) * 2.5 / 1000.0)

        let baseline = await runProcess("/sbin/ping", args: ["-c", "1", "-W", "\(pingWaitMs)", target], timeout: procTimeout)
        guard baseline.exitCode == 0 else { return (false, false) }

        let fullMTU = await runProcess(
            "/sbin/ping",
            args: ["-D", "-s", "1472", "-c", "2", "-i", "0.2", "-W", "\(pingWaitMs)", target],
            timeout: procTimeout
        )
        if fullMTU.exitCode == 0 {
            return (false, false)
        }

        let clampedMTU = await runProcess(
            "/sbin/ping",
            args: ["-D", "-s", "1352", "-c", "2", "-i", "0.2", "-W", "\(pingWaitMs)", target],
            timeout: procTimeout
        )
        let tlsTimeout = tlsVerificationTimeoutSeconds(latencyMs: latencyMs)
        return await evaluatePathMTUResults(
            baselinePingOK: true,
            fullDF1472OK: false,
            clampedDF1352OK: clampedMTU.exitCode == 0,
            tlsHandshakeOK: { await verifyTLSHandshake(timeout: tlsTimeout) }
        )
    }

    /// Confirms small ICMP works, 1500B Don't-Fragment fails, 1380B DF succeeds, AND real HTTPS/TLS stalls.
    public static func detectPathMTUBlackhole(target: String = "1.1.1.1", latencyMs: Double? = nil) async -> Bool {
        await detectPathMTUDetails(target: target, latencyMs: latencyMs).blackhole
    }

    // MARK: - 2. Stale System Proxy Probe

    /// Inspects macOS CFNetwork proxy settings and tests whether an enabled proxy is unreachable.
    public static func detectStaleProxy() async -> Bool {
        guard let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
            return false
        }

        let httpEnabled = (raw[kCFNetworkProxiesHTTPEnable as String] as? Int) == 1
        let httpsEnabled = (raw[kCFNetworkProxiesHTTPSEnable as String] as? Int) == 1
        let socksEnabled = (raw[kCFNetworkProxiesSOCKSEnable as String] as? Int) == 1
        let pacEnabled = (raw[kCFNetworkProxiesProxyAutoConfigEnable as String] as? Int) == 1
        let wpadEnabled = (raw[kCFNetworkProxiesProxyAutoDiscoveryEnable as String] as? Int) == 1

        guard httpEnabled || httpsEnabled || socksEnabled || pacEnabled || wpadEnabled else {
            return false
        }

        var proxyEndpoints: [(String, UInt16)] = []
        if httpEnabled,
           let host = raw[kCFNetworkProxiesHTTPProxy as String] as? String,
           let port = raw[kCFNetworkProxiesHTTPPort as String] as? Int,
           let uPort = UInt16(exactly: port) {
            proxyEndpoints.append((host, uPort))
        }
        if httpsEnabled,
           let host = raw[kCFNetworkProxiesHTTPSProxy as String] as? String,
           let port = raw[kCFNetworkProxiesHTTPSPort as String] as? Int,
           let uPort = UInt16(exactly: port) {
            proxyEndpoints.append((host, uPort))
        }
        if socksEnabled,
           let host = raw[kCFNetworkProxiesSOCKSProxy as String] as? String,
           let port = raw[kCFNetworkProxiesSOCKSPort as String] as? Int,
           let uPort = UInt16(exactly: port) {
            proxyEndpoints.append((host, uPort))
        }

        for (host, port) in proxyEndpoints {
            let reachable = await canConnectTCP(host: host, port: port, timeout: 1.5)
            if !reachable {
                return true
            }
        }

        if pacEnabled || wpadEnabled {
            let pingOK = await runProcess("/sbin/ping", args: ["-c", "1", "-W", "1000", "1.1.1.1"], timeout: 2.0).exitCode == 0
            if pingOK {
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 2.5
                let session = URLSession(configuration: config)
                defer { session.finishTasksAndInvalidate() }
                // Use a hostname URL rather than a raw IP (corporate PACs often block raw IPs or return 407)
                guard let url = URL(string: "https://captive.apple.com/hotspot-detect.html") else { return false }
                do {
                    let (_, response) = try await session.data(from: url)
                    if let http = response as? HTTPURLResponse,
                       (200...399).contains(http.statusCode) || http.statusCode == 407 {
                        return false
                    }
                    return true
                } catch {
                    return true
                }
            }
        }

        return false
    }

    // MARK: - 3. Broken IPv6 Probe

    /// Detects interfaces with a global non-ULA, non-deprecated, non-tentative IPv6 address and default IPv6 route that fails or stalls relative to IPv4.
    public static func detectBrokenIPv6(interfaceName: String = "en0") async -> Bool {
        let ifconfig = await runProcess("/sbin/ifconfig", args: [interfaceName], timeout: 1.5)
        guard hasRoutableIPv6(in: ifconfig.stdout) else {
            return false
        }

        let v6Route = await runProcess("/sbin/route", args: ["-n", "get", "-inet6", "default"], timeout: 1.5)
        guard v6Route.exitCode == 0, v6Route.stdout.contains("gateway:") || v6Route.stdout.contains("interface:") else {
            return false
        }

        async let v4 = runProcess("/sbin/ping", args: ["-c", "2", "-i", "0.2", "-W", "1000", "1.1.1.1"], timeout: 2.5)
        async let v6 = runProcess("/sbin/ping6", args: ["-c", "2", "-i", "0.2", "2606:4700:4700::1111"], timeout: 2.5)

        let (v4Res, v6Res) = await (v4, v6)

        if v4Res.exitCode == 0 && v6Res.exitCode != 0 {
            return true
        }

        if let v4Ms = parseAvgRTT(v4Res.stdout), let v6Ms = parseAvgRTT(v6Res.stdout) {
            if v6Ms > v4Ms + 300.0 {
                return true
            }
        }

        return false
    }

    // MARK: - Helpers

    public static func hasRoutableIPv6(in ifconfigOutput: String) -> Bool {
        let pattern = #"inet6\s+([23][0-9a-fA-F]{3}:)"#
        for rawLine in ifconfigOutput.split(separator: "\n") {
            let line = String(rawLine)
            let lower = line.lowercased()
            if lower.contains("deprecated") || lower.contains("tentative") {
                continue
            }
            if line.range(of: pattern, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    private static func parseAvgRTT(_ pingOutput: String) -> Double? {
        let pattern = #"=\s*[\d.]+/([\d.]+)/"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: pingOutput, range: NSRange(pingOutput.startIndex..., in: pingOutput)),
              let range = Range(match.range(at: 1), in: pingOutput) else {
            return nil
        }
        return Double(pingOutput[range])
    }

    private final class OnceContinuation<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Never>?
        private var timeoutWork: DispatchWorkItem?

        init(_ continuation: CheckedContinuation<T, Never>) {
            self.continuation = continuation
        }

        func setTimeoutWork(_ work: DispatchWorkItem) {
            lock.lock()
            if continuation == nil {
                lock.unlock()
                work.cancel()
            } else {
                timeoutWork = work
                lock.unlock()
            }
        }

        func resume(returning value: T) {
            lock.lock()
            let cont = continuation
            continuation = nil
            let work = timeoutWork
            timeoutWork = nil
            lock.unlock()
            work?.cancel()
            cont?.resume(returning: value)
        }
    }

    private static let tcpProbeQueue = DispatchQueue(label: "netpilot.proxy.probe")

    public static func canConnectTCP(host: String, port: UInt16, timeout: TimeInterval) async -> Bool {
        guard port > 0, let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        return await withCheckedContinuation { continuation in
            let once = OnceContinuation(continuation)
            let endpoint = NWEndpoint.hostPort(
                host: NWEndpoint.Host(host),
                port: nwPort
            )
            let conn = NWConnection(to: endpoint, using: .tcp)
            let timeoutWork = DispatchWorkItem {
                conn.cancel()
                once.resume(returning: false)
            }
            once.setTimeoutWork(timeoutWork)

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.cancel()
                    once.resume(returning: true)
                case .failed, .cancelled, .waiting:
                    conn.cancel()
                    once.resume(returning: false)
                default:
                    break
                }
            }

            conn.start(queue: tcpProbeQueue)
            tcpProbeQueue.asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
        }
    }

    private static func runProcess(_ path: String, args: [String], timeout: TimeInterval) async -> (stdout: String, exitCode: Int32) {
        let res = await Shell.run(path, args, timeout: timeout)
        return (res.output, res.status)
    }
}
