import Foundation

// MARK: - Typed Probe Evidence (Replaces Raw Stdout Slicing)

public struct ParsedEvidence: Codable, Sendable, Equatable {
    public var hasPathMTUBlackhole: Bool
    public var hasReducedPathMTU: Bool
    public var hasStaleProxy: Bool
    public var hasBrokenGlobalIPv6: Bool
    public var gatewayReachable: Bool?
    public var gatewayRTTMs: Double?
    public var cloudflareDNSMs: Double?
    public var googleDNSMs: Double?
    public var tlsHandshakeSucceeded: Bool?
    public var awdlActive: Bool
    public var executedProbes: [String]

    public init(
        hasPathMTUBlackhole: Bool = false,
        hasReducedPathMTU: Bool = false,
        hasStaleProxy: Bool = false,
        hasBrokenGlobalIPv6: Bool = false,
        gatewayReachable: Bool? = nil,
        gatewayRTTMs: Double? = nil,
        cloudflareDNSMs: Double? = nil,
        googleDNSMs: Double? = nil,
        tlsHandshakeSucceeded: Bool? = nil,
        awdlActive: Bool = false,
        executedProbes: [String] = []
    ) {
        self.hasPathMTUBlackhole = hasPathMTUBlackhole
        self.hasReducedPathMTU = hasReducedPathMTU
        self.hasStaleProxy = hasStaleProxy
        self.hasBrokenGlobalIPv6 = hasBrokenGlobalIPv6
        self.gatewayReachable = gatewayReachable
        self.gatewayRTTMs = gatewayRTTMs
        self.cloudflareDNSMs = cloudflareDNSMs
        self.googleDNSMs = googleDNSMs
        self.tlsHandshakeSucceeded = tlsHandshakeSucceeded
        self.awdlActive = awdlActive
        self.executedProbes = executedProbes
    }
}

// MARK: - Deterministic Fault Classifier (< 1 ms, Zero OS Calls)

public enum FaultClassifier {

    public static func classify(_ snapshot: HealthSnapshot) -> Set<FaultSignal> {
        var signals = Set<FaultSignal>()

        // 1. Offline / DHCP / Gateway reachability
        if snapshot.transport == .offline || !snapshot.hasIP || snapshot.grade == .offline {
            signals.insert(.gatewayUnreachable)
            if snapshot.wifi?.powerOn == true, let rssi = snapshot.wifi?.rssi, rssi != 0, rssi < -72 {
                signals.insert(.wifiWeakSignal)
            }
            return signals
        }

        if let gw = snapshot.gatewayPing, !gw.reachable, snapshot.internetPing?.reachable != true {
            signals.insert(.gatewayUnreachable)
        }

        // 2. Captive portal
        if snapshot.captivePortal == true || snapshot.grade == .captive {
            signals.insert(.captivePortalDetected)
        }

        // 3. DNS resolution & latency (respecting benign expected VPN/loopback overlays & link latency)
        let dnsMs = snapshot.resolver.systemDNSLatencyMs ?? snapshot.dnsSystemMs
        let edgeReachable = (snapshot.internetPing?.reachable == true) || snapshot.webReachable
        if dnsMs == nil && edgeReachable {
            signals.insert(.dnsResolutionFailed)
        } else if let ms = dnsMs {
            let slowThreshold = ScutilDNSParser.healthyDNSThresholdMs(linkLatencyMs: snapshot.latencyMs)
            if ms >= slowThreshold && !snapshot.resolver.isBenignExpectedOverlay {
                signals.insert(.dnsHighLatency)
            }
        }

        // 4. External packet loss
        if snapshot.packetLossPct >= 2.0 {
            signals.insert(.externalPacketLoss)
        }

        // 5. Layer 1 transport-specific signals
        let phys = snapshot.activeTarget?.physicalTransport ?? (snapshot.transport.usesWiFi ? .wifi : .ethernet)
        if phys == .ethernet {
            if let eth = snapshot.ethernetMetrics {
                if !eth.isActive || eth.duplex == .half || (eth.linkSpeedMbps ?? 1000) < 1000 {
                    signals.insert(.ethernetLinkDegraded)
                }
                if eth.totalErrorDelta > 0 {
                    signals.insert(.ethernetPacketErrors)
                }
            }
        } else if snapshot.transport.usesWiFi, let rssi = snapshot.wifi?.rssi, rssi != 0, rssi < -72 {
            signals.insert(.wifiWeakSignal)
        }

        // 6. Stale proxy / WPAD
        if snapshot.probeResults?.hasStaleProxy == true {
            signals.insert(.staleProxyOrWPAD)
        }

        // 7. Broken Global IPv6
        if snapshot.probeResults?.hasBrokenIPv6 == true {
            signals.insert(.brokenGlobalIPv6)
        }

        // 8. Path MTU blackhole suspected (explicit probe OR ICMP works while HTTPS/web fails without captive portal)
        if snapshot.probeResults?.hasPathMTUBlackhole == true {
            signals.insert(.pathMTUSuspected)
        } else if snapshot.internetPing?.reachable == true && !snapshot.webReachable && snapshot.captivePortal != true && dnsMs != nil {
            signals.insert(.pathMTUSuspected)
            signals.insert(.staleProxyOrWPAD)
        }

        return signals
    }
}

// MARK: - Deterministic Signal-to-Probe Map & Typed Execution (Replaces Stage 2 AFM)

public enum StructuredProbes {

    /// Pure deterministic map from `FaultSignal`s to logical probe identifiers.
    public static func probePlan(for signals: Set<FaultSignal>) -> [String] {
        var plan: [String] = []
        func add(_ id: String) {
            if !plan.contains(id) { plan.append(id) }
        }

        if signals.contains(.dnsHighLatency) || signals.contains(.dnsResolutionFailed) {
            add("dns_check_scutil")
            add("dns_benchmark_resolver")
        }
        if signals.contains(.staleProxyOrWPAD) {
            add("proxy_check_scutil")
        }
        if signals.contains(.brokenGlobalIPv6) {
            add("route_check_ipv6_default")
        }
        if signals.contains(.pathMTUSuspected) {
            add("probe_https_tls")
            add("tcp_check_mtu")
        }
        if signals.contains(.wifiWeakSignal) || signals.contains(.externalPacketLoss) {
            add("wifi_check_awdl_state")
            add("probe_ping_gateway")
        }
        if signals.contains(.gatewayUnreachable) {
            add("dhcp_check_packet")
            add("route_check_default")
        }
        if signals.contains(.captivePortalDetected) {
            add("captive_probe_http")
            add("dns_check_wifi_servers")
        }
        return plan
    }

    /// Executes only the targeted probes warranted by `signals` and parses typed `ParsedEvidence`.
    public static func collectEvidence(
        for snapshot: HealthSnapshot,
        signals: Set<FaultSignal>,
        runID: String? = nil
    ) async -> (evidence: ParsedEvidence, updatedSignals: Set<FaultSignal>, updatedSnapshot: HealthSnapshot) {
        var snap = snapshot
        var activeSignals = signals
        let planned = probePlan(for: signals)
        var ev = ParsedEvidence(
            hasPathMTUBlackhole: snapshot.probeResults?.hasPathMTUBlackhole ?? false,
            hasReducedPathMTU: snapshot.probeResults?.hasReducedPathMTU ?? false,
            hasStaleProxy: snapshot.probeResults?.hasStaleProxy ?? false,
            hasBrokenGlobalIPv6: snapshot.probeResults?.hasBrokenIPv6 ?? false,
            gatewayReachable: snapshot.gatewayPing?.reachable,
            gatewayRTTMs: snapshot.gatewayPing?.avgMs,
            cloudflareDNSMs: snapshot.dnsCloudflareMs,
            googleDNSMs: snapshot.dnsGoogleMs,
            tlsHandshakeSucceeded: snapshot.webReachable ? true : nil,
            awdlActive: false,
            executedProbes: planned
        )

        guard snap.hasIP else {
            return (ev, activeSignals, snap)
        }

        let needDNSBench = signals.contains(.dnsHighLatency) || signals.contains(.dnsResolutionFailed)
        let needMTU = signals.contains(.pathMTUSuspected)
        let needProxy = signals.contains(.staleProxyOrWPAD) || !snap.webReachable
        let needIPv6 = signals.contains(.brokenGlobalIPv6) || (snap.latencyMs ?? 0) > 180
        let needAWDL = signals.contains(.wifiWeakSignal) || signals.contains(.externalPacketLoss)
        let iface = snap.interface
        let router = snap.router

        let prevCFMs = snap.dnsCloudflareMs
        let prevGMs = snap.dnsGoogleMs
        let prevMTU = (blackhole: ev.hasPathMTUBlackhole, reduced: ev.hasReducedPathMTU)
        let prevProxy = ev.hasStaleProxy
        let prevV6 = ev.hasBrokenGlobalIPv6
        let prevGW = snap.gatewayPing

        let curLatency = snap.latencyMs
        async let cfMs: Double? = needDNSBench ? HealthEngine.dig(server: "1.1.1.1") : prevCFMs
        async let gMs: Double? = needDNSBench ? HealthEngine.dig(server: "8.8.8.8") : prevGMs
        async let mtuDetails: (blackhole: Bool, reduced: Bool) = needMTU ? NetworkProbes.detectPathMTUDetails(latencyMs: curLatency) : prevMTU
        async let staleProxy: Bool = needProxy ? NetworkProbes.detectStaleProxy() : prevProxy
        async let brokenV6: Bool = needIPv6 ? NetworkProbes.detectBrokenIPv6(interfaceName: iface) : prevV6
        async let awdlCheck: Bool = needAWDL ? checkAWDLActive() : false
        async let gwPing: PingStats? = (prevGW == nil && router != nil) ? HealthEngine.ping(router!, count: 2, deadline: 2) : prevGW

        ev.cloudflareDNSMs = await cfMs
        ev.googleDNSMs = await gMs
        let mtu = await mtuDetails
        ev.hasPathMTUBlackhole = mtu.blackhole
        ev.hasReducedPathMTU = mtu.reduced
        ev.hasStaleProxy = await staleProxy
        ev.hasBrokenGlobalIPv6 = await brokenV6
        ev.awdlActive = await awdlCheck
        if let gw = await gwPing {
            snap.gatewayPing = gw
            ev.gatewayReachable = gw.reachable
            ev.gatewayRTTMs = gw.avgMs
        }

        snap.dnsCloudflareMs = ev.cloudflareDNSMs
        snap.dnsGoogleMs = ev.googleDNSMs
        snap.probeResults = ProbeResults(
            hasPathMTUBlackhole: ev.hasPathMTUBlackhole,
            hasReducedPathMTU: ev.hasReducedPathMTU,
            hasStaleProxy: ev.hasStaleProxy,
            hasBrokenIPv6: ev.hasBrokenGlobalIPv6,
            encryptedDNSOverrideName: snap.resolver.overlayName
        )

        if ev.hasStaleProxy { activeSignals.insert(.staleProxyOrWPAD) }
        else if !(snapshot.probeResults?.hasStaleProxy ?? false) { activeSignals.remove(.staleProxyOrWPAD) }

        if ev.hasBrokenGlobalIPv6 { activeSignals.insert(.brokenGlobalIPv6) }
        if ev.hasPathMTUBlackhole { activeSignals.insert(.pathMTUSuspected) }
        else if needMTU && !ev.hasPathMTUBlackhole { activeSignals.remove(.pathMTUSuspected) }

        HealthGrader.grade(&snap)

        NetPilotLogger.shared.log(.info, .probe, run: runID, fields: [
            LogField("probes", LogFmt.list(planned)),
            LogField("mtu_bh", ev.hasPathMTUBlackhole ? "true" : "false"),
            LogField("stale_proxy", ev.hasStaleProxy ? "true" : "false"),
            LogField("broken_v6", ev.hasBrokenGlobalIPv6 ? "true" : "false"),
            LogField("awdl", ev.awdlActive ? "true" : "false"),
        ])

        return (ev, activeSignals, snap)
    }

    public static func parseAWDLActive(ifconfigOutput: String) -> Bool {
        let lower = ifconfigOutput.lowercased()
        return lower.contains("status: active") || (lower.contains("<up,") && lower.contains("running"))
    }

    private static func checkAWDLActive() async -> Bool {
        let r = await Shell.run("/sbin/ifconfig", ["awdl0"], timeout: 1.5)
        guard r.status == 0 else { return false }
        return parseAWDLActive(ifconfigOutput: r.output)
    }
}

// MARK: - Deterministic Eligibility Engine (Replaces Stage 4 Prompt Rules)

public struct FixEligibilityEngine: Sendable {

    public static func eligibleFixes(
        from catalog: [CatalogFix],
        snapshot: HealthSnapshot,
        signals: Set<FaultSignal>,
        evidence: ParsedEvidence
    ) -> [CatalogFix] {
        guard !signals.isEmpty else { return [] }

        let resolvedDNSLatency = snapshot.resolver.systemDNSLatencyMs ?? snapshot.dnsSystemMs
        let bestPublicDNS = [evidence.cloudflareDNSMs ?? snapshot.dnsCloudflareMs,
                             evidence.googleDNSMs ?? snapshot.dnsGoogleMs]
            .compactMap { $0 }
            .min()

        var eligible: [CatalogFix] = []

        for var fix in catalog {
            // 0. Never include read-only diagnostics as actionable fixes
            guard fix.fixKind != .diagnostic else { continue }

            // 1. Transport compatibility (e.g., never offer wifi_soft_bounce on wired Ethernet)
            guard fix.supportedTransports.contains(snapshot.transport) else { continue }

            // 2. Hard telemetry gates previously buried in LLM prompts
            if fix.categoryEnum == .dns,
               let dnsMs = resolvedDNSLatency,
               dnsMs < 40,
               !signals.contains(.dnsResolutionFailed),
               !signals.contains(.captivePortalDetected) {
                continue
            }

            // Benign VPN / encrypted DNS overlay protection
            if snapshot.resolver.isBenignExpectedOverlay,
               !signals.contains(.dnsResolutionFailed),
               !signals.contains(.captivePortalDetected),
               (fix.id == "dns_set_resolver" || fix.id == "dns_clear_search_domains") {
                continue
            }

            if fix.id == "wifi_soft_bounce",
               let rssi = snapshot.wifi?.rssi, rssi != 0, rssi >= -67,
               snapshot.packetLossPct == 0 {
                continue
            }

            if fix.categoryEnum == .ipv6 || fix.id == "route_set_ipv6_mode" {
                let hasBrokenV6 = evidence.hasBrokenGlobalIPv6 || (snapshot.probeResults?.hasBrokenIPv6 == true)
                if !hasBrokenV6 && !snapshot.isHighLatencyLink {
                    continue
                }
            }

            if fix.id == "tcp_set_mtu" {
                let hasMTU = evidence.hasPathMTUBlackhole || (snapshot.probeResults?.hasPathMTUBlackhole == true)
                if !hasMTU { continue }
            }

            if fix.id == "iface_set_priority" && snapshot.activeEthernetInterface == nil {
                continue
            }

            if (fix.id == "wifi_set_awdl" || fix.id == "wifi_open_airdrop_settings") && !evidence.awdlActive {
                // Only offer AWDL fixes if AWDL is active or jitter is elevated
                if (snapshot.jitterMs ?? 0) < 25 { continue }
            }

            // 3. Signal relevance
            guard !fix.triggerSignals.isDisjoint(with: signals) else { continue }

            // 4. Parameterized option pruning (strip no-ops and slower DNS resolvers)
            if fix.id == "dns_set_resolver", let opts = fix.options {
                let publicAllowed: Bool
                if let cur = resolvedDNSLatency {
                    if cur < 40 {
                        publicAllowed = false
                    } else if let best = bestPublicDNS {
                        publicAllowed = best < cur * 0.7 && (cur - best) >= 15
                    } else {
                        // Allow public DNS options when benchmark hasn't run or timed out on high DNS latency
                        publicAllowed = cur >= 80
                    }
                } else {
                    publicAllowed = true
                }
                let dhcpAllowed = !snapshot.customDNS.isEmpty || signals.contains(.captivePortalDetected)
                let filteredOpts = opts.filter { opt in
                    opt.id == "dhcp" ? dhcpAllowed : publicAllowed
                }
                if filteredOpts.isEmpty { continue }
                fix.options = filteredOpts
                if let bestCF = evidence.cloudflareDNSMs ?? snapshot.dnsCloudflareMs,
                   let bestG = evidence.googleDNSMs ?? snapshot.dnsGoogleMs,
                   bestG + 10 < bestCF,
                   filteredOpts.contains(where: { $0.id == "google" }) {
                    fix.defaultOptionId = "google"
                } else if signals.contains(.captivePortalDetected), filteredOpts.contains(where: { $0.id == "dhcp" }) {
                    fix.defaultOptionId = "dhcp"
                }
            }

            if fix.id == "route_set_ipv6_mode", let opts = fix.options {
                let filteredOpts = opts.filter { $0.id != snapshot.currentIPv6Mode }
                if filteredOpts.isEmpty { continue }
                fix.options = filteredOpts
            }

            if fix.id == "tcp_set_mtu", let opts = fix.options, let curMTU = snapshot.currentMTU {
                let filteredOpts = opts.filter { $0.id != "\(curMTU)" }
                if filteredOpts.isEmpty { continue }
                fix.options = filteredOpts
            }

            eligible.append(fix)
        }

        return eligible
            .sorted { a, b in
                if a.deterministicPriority != b.deterministicPriority {
                    return a.deterministicPriority > b.deterministicPriority
                }
                return a.id < b.id
            }
            .prefix(8)
            .map { $0 }
    }
}
