import Foundation

/// Deterministic, instant health grading. Runs on every check (no AI latency),
/// so the menu bar can turn green / orange / red immediately.
public enum HealthGrader {

    // MARK: Metric thresholds (shared by UI tiles and grading)

    public static func latencyStatus(_ ms: Double?, highLatencyLink: Bool = false) -> MetricStatus {
        guard let ms else { return .unknown }
        if ms < 100 { return .good }
        if ms < 250 || highLatencyLink { return .fair }
        return .poor
    }

    public static func jitterStatus(_ ms: Double?) -> MetricStatus {
        guard let ms else { return .unknown }
        if ms < 30 { return .good }
        if ms < 80 { return .fair }
        return .poor
    }

    public static func lossStatus(_ pct: Double?) -> MetricStatus {
        guard let pct else { return .unknown }
        if pct == 0 { return .good }
        if pct <= 10 { return .fair }
        return .poor
    }

    /// DNS is judged relative to link latency: on a 700 ms satellite link a
    /// resolver beyond the dish can't answer faster than the round trip.
    public static func dnsStatus(_ ms: Double?, latency: Double?) -> MetricStatus {
        guard let ms else { return .unknown }
        let goodCutoff = ScutilDNSParser.healthyDNSThresholdMs(linkLatencyMs: latency)
        let base = max(0, (latency ?? 0) - 50)
        if ms < goodCutoff { return .good }
        if ms < 250 + base * 1.5 { return .fair }
        return .poor
    }

    public static func signalStatus(_ rssi: Int?) -> MetricStatus {
        guard let rssi, rssi != 0 else { return .unknown }
        if rssi >= -67 { return .good }
        if rssi >= -75 { return .fair }
        return .poor
    }

    public static func webStatus(_ ms: Double?, highLatencyLink: Bool) -> MetricStatus {
        guard let ms else { return .unknown }
        let scale = highLatencyLink ? 4.0 : 1.0
        if ms < 400 * scale { return .good }
        if ms < 1200 * scale { return .fair }
        return .poor
    }

    // MARK: Grade

    public static func grade(_ s: inout HealthSnapshot) {
        var issues: [HealthIssue] = []
        defer { s.issues = issues }

        if let w = s.wifi, !w.powerOn, !s.hasIP {
            s.grade = .offline
            s.headline = "Wi-Fi is turned off."
            issues.append(.init(id: "wifi_off", status: .poor, title: "Wi-Fi is off",
                                detail: "Turn Wi-Fi on from Control Center.", fixable: true))
            return
        }
        if let ip = s.ip, ip.hasPrefix("169.254."), !s.hasRoutableIPv6 {
            s.grade = .offline
            s.headline = "The router didn't assign an address (self-assigned 169.254.x.x)."
            issues.append(.init(id: "dhcp_failed", status: .poor, title: "DHCP failed",
                                detail: "Rejoin the network or move closer to the router.", fixable: true))
            return
        }
        guard s.hasIP else {
            s.grade = .offline
            let joined = s.wifi?.associated == true
            s.headline = joined ? "Joined Wi-Fi but no IP address was assigned." : "Not connected to any network."
            issues.append(.init(id: "no_ip", status: .poor, title: joined ? "No IP address" : "Not connected",
                                detail: joined ? "The network didn't hand out an address (DHCP)." : "Join a Wi-Fi or Ethernet network.",
                                fixable: true))
            return
        }
        if s.captivePortal == true {
            s.grade = .captive
            s.headline = "This network needs you to sign in or accept terms in a browser."
            issues.append(.init(id: "captive", status: .poor, title: "Sign-in page blocking internet",
                                detail: "Open the network's login page to finish connecting.", fixable: true))
            if !s.customDNS.isEmpty {
                issues.append(.init(id: "custom_dns_captive", status: .poor, title: "Custom DNS can block sign-in pages",
                                    detail: "DNS is manually set to \(s.customDNS.joined(separator: ", ")). Reverting to automatic often makes the login page appear.",
                                    fixable: true))
            }
            return
        }
        let pingOK = s.internetPing?.reachable == true
        let dnsOK = s.dnsCloudflareMs != nil || s.dnsGoogleMs != nil || s.dnsSystemMs != nil
        if !pingOK && !s.webReachable && !dnsOK {
            s.grade = .offline
            s.headline = "Connected to the local network, but the internet isn't reachable."
            issues.append(.init(id: "no_internet", status: .poor, title: "No internet beyond the router",
                                detail: s.gatewayPing?.reachable == true ? "The router answers, but nothing past it does." : "Neither the router nor the internet responded.",
                                fixable: false))
            return
        }

        let sat = s.isHighLatencyLink

        // Latency
        switch latencyStatus(s.latencyMs, highLatencyLink: sat) {
        case .poor:
            issues.append(.init(id: "latency", status: .poor, title: "High latency (\(fmt(s.latencyMs)) ms)",
                                detail: "Pages and calls will feel sluggish.", fixable: false))
        case .fair where sat:
            issues.append(.init(id: "latency_sat", status: .fair, title: "Satellite-style latency (\(fmt(s.latencyMs)) ms)",
                                detail: "Typical of in-flight or satellite Wi-Fi. Nothing on this Mac can shorten that trip; browsing works, video calls will lag.",
                                fixable: false))
        case .fair:
            issues.append(.init(id: "latency", status: .fair, title: "Elevated latency (\(fmt(s.latencyMs)) ms)",
                                detail: "Usable, but slower than a healthy connection (< 100 ms).", fixable: false))
        default: break
        }

        // Loss
        let loss = lossStatus(s.lossPct)
        if loss != .good && loss != .unknown {
            issues.append(.init(id: "loss", status: loss, title: "Packet loss \(fmt(s.lossPct))%",
                                detail: "Dropped packets cause stalls and choppy calls. Usually from weak signal or a congested network.",
                                fixable: signalStatus(s.wifi?.rssi) != .good))
        }

        // Jitter (meaningless on satellite links, where it's naturally high)
        if !sat, case let j = jitterStatus(s.jitterMs), j == .poor || j == .fair {
            issues.append(.init(id: "jitter", status: j, title: "Unstable latency (±\(fmt(s.jitterMs)) ms)",
                                detail: "Response times are bouncing around, which hurts calls and games.", fixable: false))
        }

        // DNS
        if s.dnsSystemMs == nil && s.webReachable {
            issues.append(.init(id: "dns_fail", status: .poor, title: "DNS isn't answering",
                                detail: "Names aren't resolving even though the internet is reachable.", fixable: true))
        } else {
            let d = dnsStatus(s.dnsSystemMs, latency: s.latencyMs)
            if d == .fair || d == .poor {
                issues.append(.init(id: "dns_slow", status: d, title: "Slow DNS lookups (\(fmt(s.dnsSystemMs)) ms)",
                                    detail: "Every new website waits on this before loading.", fixable: true))
            }
        }

        // Layer 1: Branch by physical transport (Ethernet vs Wi-Fi)
        let phys = s.activeTarget?.physicalTransport ?? (s.transport.usesWiFi ? .wifi : .ethernet)
        if phys == .ethernet {
            if let eth = s.ethernetMetrics {
                if !eth.isActive {
                    issues.append(.init(id: "eth_inactive", status: .poor, title: "Ethernet link inactive",
                                        detail: "Check the Ethernet cable or dock connection on \(eth.bsdDevice).", fixable: true))
                } else {
                    if eth.duplex == .half {
                        issues.append(.init(id: "eth_half_duplex", status: .poor, title: "Ethernet running at Half Duplex",
                                            detail: "Half-duplex negotiation causes collisions and severe throughput drops.", fixable: true))
                    }
                    if let spd = eth.linkSpeedMbps, spd < 1000 {
                        issues.append(.init(id: "eth_slow_link", status: .fair, title: "Ethernet link negotiated \(spd) Mbps",
                                            detail: "Expected 1 Gbps+; a damaged Cat5e/Cat6 cable or port may be limiting speed.", fixable: false))
                    }
                    if eth.totalErrorDelta > 0 {
                        issues.append(.init(id: "eth_packet_errors", status: .fair, title: "Ethernet frame errors (+\(eth.totalErrorDelta))",
                                            detail: "Input/output errors or collisions detected on \(eth.bsdDevice).", fixable: true))
                    }
                }
            }
        } else {
            // Wi-Fi Signal
            let sig = signalStatus(s.wifi?.rssi)
            if sig == .fair || sig == .poor {
                issues.append(.init(id: "signal", status: sig, title: "Weak Wi-Fi signal (\(s.wifi?.rssi ?? 0) dBm)",
                                    detail: "Move closer to the access point or switch to a stronger network.", fixable: true))
            }
        }

        // Web fallback when ICMP is blocked
        if !pingOK, s.webReachable {
            let w = webStatus(s.webResponseMs, highLatencyLink: sat)
            if w == .fair || w == .poor {
                issues.append(.init(id: "web_slow", status: w, title: "Slow web response (\(fmt(s.webResponseMs)) ms)",
                                    detail: "This network blocks ping, so latency is measured from a web request.", fixable: false))
            }
        }

        if let pr = s.probeResults {
            if pr.hasStaleProxy {
                issues.append(.init(id: "stale_proxy", status: .poor, title: "Stale or unreachable proxy",
                                    detail: "A configured HTTP/HTTPS/SOCKS proxy is unreachable and blocking web traffic.", fixable: true))
            }
            if pr.hasBrokenIPv6 {
                issues.append(.init(id: "broken_ipv6", status: .fair, title: "Broken IPv6 path",
                                    detail: "IPv6 is configured but unreachable, causing 1-2s connection stalls.", fixable: true))
            }
            if pr.hasPathMTUBlackhole {
                issues.append(.init(id: "mtu_blackhole", status: .fair, title: "Path MTU blackhole",
                                    detail: "Large packets are being dropped; clamping MTU to 1280 or 1400 stabilizes TLS.", fixable: true))
            }
            if let enc = pr.encryptedDNSOverrideName, !enc.isEmpty {
                let dnsImpaired = (s.dnsSystemMs == nil) || ((s.dnsSystemMs ?? 0) > 120) || (s.captivePortal == true)
                if dnsImpaired {
                    issues.append(.init(id: "encrypted_dns_override", status: .fair, title: "Encrypted DNS override (\(enc))",
                                        detail: "A third-party DoH/DoT or VPN DNS profile is active while DNS lookups are impaired.", fixable: true))
                }
            }
        }

        let worst = issues.map(\.status)
        if worst.contains(.poor) { s.grade = .poor }
        else if worst.contains(.fair) { s.grade = .fair }
        else { s.grade = .good }

        if issues.isEmpty {
            var parts: [String] = []
            if let l = s.latencyMs { parts.append("\(fmt(l)) ms latency") }
            if let p = s.lossPct { parts.append("\(fmt(p))% loss") }
            if let d = s.dnsSystemMs { parts.append("DNS \(fmt(d)) ms") }
            s.headline = "All checks passed: " + parts.joined(separator: ", ") + "."
        } else {
            let top = issues.sorted { ($0.status == .poor ? 0 : 1) < ($1.status == .poor ? 0 : 1) }.first!
            s.headline = top.title + ". " + top.detail
        }
    }

    static func fmt(_ v: Double?) -> String {
        guard let v else { return "—" }
        return v >= 10 || v == 0 ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }
}
