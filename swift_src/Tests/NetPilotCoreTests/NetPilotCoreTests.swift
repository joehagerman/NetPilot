import Testing
import Foundation
@testable import NetPilotCore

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
        // e.g. -50 dBm is stronger than -65 dBm (diff > 0)
        let trend = calculateTrend(current: -50.0, previous: -65.0, lowerIsBetter: false)
        #expect(trend == .faster)
    }

    @Test("Nil values produce steady state")
    func testNilValuesAreSteady() {
        #expect(calculateTrend(current: nil, previous: 50.0, lowerIsBetter: true) == .steady)
        #expect(calculateTrend(current: 50.0, previous: nil, lowerIsBetter: true) == .steady)
        #expect(calculateTrend(current: nil, previous: nil, lowerIsBetter: true) == .steady)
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

    @Test("No IP address produces offline grade")
    func testNoIPGrade() {
        var snap = HealthSnapshot()
        snap.ip = nil
        HealthGrader.grade(&snap)
        #expect(snap.grade == .offline)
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

    @Test("Healthy low-latency connection (25ms, 0% loss, 12ms DNS) graded as good")
    func testHealthyConnectionGrading() {
        var snap = HealthSnapshot()
        snap.ip = "192.168.1.50"
        snap.internetPing = PingStats(sent: 10, received: 10, minMs: 22, avgMs: 25, maxMs: 30, stddevMs: 2)
        snap.dnsSystemMs = 12
        snap.webReachable = true
        var link = WiFiLink()
        link.powerOn = true
        link.rssi = -50
        snap.wifi = link

        HealthGrader.grade(&snap)
        #expect(snap.grade == .good)
        #expect(snap.issues.isEmpty)
        #expect(snap.headline.contains("All checks passed"))
    }
}

// MARK: - Suite 4: Metric Deltas & Comparatives
@Suite("Metric Delta Tests")
struct MetricDeltaTests {
    @Test("Before and after snapshot comparison produces correct deltas")
    func testDeltaComparison() {
        var before = HealthSnapshot()
        before.internetPing = PingStats(sent: 10, received: 10, minMs: 50, avgMs: 80, maxMs: 120, stddevMs: 15)
        before.dnsSystemMs = 120

        var after = HealthSnapshot()
        after.internetPing = PingStats(sent: 10, received: 10, minMs: 30, avgMs: 40, maxMs: 60, stddevMs: 5)
        after.dnsSystemMs = 15

        let deltas = MetricDelta.compare(before, after)
        #expect(deltas.count == 5)

        let latDelta = deltas.first(where: { $0.name == "Latency" })
        #expect(latDelta?.improved == true)
        #expect(latDelta?.before == 80.0)
        #expect(latDelta?.after == 40.0)

        let dnsDelta = deltas.first(where: { $0.name == "DNS lookup" })
        #expect(dnsDelta?.improved == true)
        #expect(dnsDelta?.before == 120.0)
        #expect(dnsDelta?.after == 15.0)
    }
}

// MARK: - Suite 5: MAC Address Normalization
@Suite("MAC Address Tests")
struct MACAddressTests {
    @Test("Single-digit hex nibbles normalized with leading zeros")
    func testNormalizeMAC() {
        #expect(NetworkProfiles.normalizeMAC("0:a0:bc:dc:e7:e0") == "00:a0:bc:dc:e7:e0")
        #expect(NetworkProfiles.normalizeMAC("00:A0:BC:DC:E7:E0") == "00:a0:bc:dc:e7:e0")
        #expect(NetworkProfiles.normalizeMAC("a:b:c:d:e:f") == "0a:0b:0c:0d:0e:0f")
    }
}

// MARK: - Suite 6: Fix Catalog & Safety Protocol
@Suite("Fix Catalog Safety Tests")
struct FixCatalogSafetyTests {
    @Test("No candidate command disables Wi-Fi radio")
    func testNoRadioPowerOffInFixes() {
        var snap = HealthSnapshot()
        snap.ip = "192.168.1.10"
        snap.issues = [
            HealthIssue(id: "dns_slow", status: .poor, title: "Slow DNS", detail: "DNS is slow", fixable: true),
            HealthIssue(id: "signal", status: .fair, title: "Weak Wi-Fi", detail: "Weak signal", fixable: true)
        ]
        let candidates = FixCatalog.candidates(for: snap)
        for fix in candidates {
            #expect(!fix.command.contains("setairportpower"))
            #expect(!fix.command.contains("ipconfig set"))
        }
    }

    @Test("Captive portal generates captive sign-in fix")
    func testCaptiveFixGenerated() {
        var snap = HealthSnapshot()
        snap.ip = "192.168.1.10"
        snap.issues = [
            HealthIssue(id: "captive", status: .poor, title: "Sign-in required", detail: "Login required", fixable: true)
        ]
        let candidates = FixCatalog.candidates(for: snap)
        #expect(candidates.contains { $0.id == "captive_login" })
        #expect(candidates.first(where: { $0.id == "captive_login" })?.command.contains("captive.apple.com") == true)
    }

    @Test("Dynamic Gemini optimization library loads safely from disk")
    func testGeminiLibraryLoad() {
        let testLib = GeminiOptimizationLibrary(
            generatedAt: "2026-10-30T15:00:00Z",
            model: "gemini-3.8-flash",
            diagnosedEnvironment: "Unit Test Environment",
            fixes: [
                NetFix(id: "test_fix_1", title: "Test Flush", summary: "Test", expected: "Test", command: "echo test", revertCommand: nil, needsAdmin: false, kind: .refresh)
            ]
        )
        FixCatalog.saveCustomLibrary(testLib)
        let loaded = FixCatalog.loadCustomLibrary()
        #expect(loaded.contains { $0.id == "test_fix_1" })
    }
}

// MARK: - Suite 7: Async Shell Runner with Timeout
@Suite("Shell Runner Tests")
struct ShellRunnerTests {
    @Test("Echo command returns success with output")
    func testShellEcho() async {
        let res = await Shell.run("/bin/echo", ["Hello NetPilot"], timeout: 2.0)
        #expect(res.status == 0)
        #expect(res.output.trimmingCharacters(in: .whitespacesAndNewlines) == "Hello NetPilot")
    }

    @Test("Invalid command returns non-zero status")
    func testShellInvalidExecutable() async {
        let res = await Shell.run("/bin/nonexistent_command_12345", [], timeout: 1.0)
        #expect(res.status == -1)
    }

    @Test("Timeout terminates runaway process")
    func testShellTimeout() async {
        let start = CFAbsoluteTimeGetCurrent()
        let res = await Shell.run("/bin/sleep", ["5"], timeout: 0.5)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        #expect(elapsed < 2.0)
        // Sleep was terminated early by the timeout mechanism
        #expect(res.status != 0)
    }
}

@Suite("Autonomous Network Selection Tests")
struct AutoNetworkTests {
    @Test("Scan candidate sorting prioritizes known profiles and strong RSSI")
    func candidateSorting() {
        let c1 = NetworkScanCandidate(ssid: "UnknownFast", bssid: "00:11:22:33:44:55", rssi: -45, channel: 149, band: "5 GHz", isKnownProfile: false, securityType: "WPA2 Personal")
        let c2 = NetworkScanCandidate(ssid: "KnownGood", bssid: "AA:BB:CC:DD:EE:FF", rssi: -60, channel: 157, band: "5 GHz", isKnownProfile: true, securityType: "WPA2 Personal")
        let c3 = NetworkScanCandidate(ssid: "KnownWeak", bssid: "11:22:33:44:55:66", rssi: -82, channel: 1, band: "2.4 GHz", isKnownProfile: true, securityType: "WPA2 Personal")
        
        var list = [c1, c3, c2]
        list.sort { a, b in
            if a.isKnownProfile != b.isKnownProfile {
                return a.isKnownProfile && !b.isKnownProfile
            }
            return a.rssi > b.rssi
        }
        
        #expect(list[0].ssid == "KnownGood")
        #expect(list[1].ssid == "KnownWeak")
        #expect(list[2].ssid == "UnknownFast")
    }

    @Test("Rule-based fallback target selects known profile with acceptable signal")
    func fallbackSelection() async {
        let current = HealthSnapshot()
        let c1 = NetworkScanCandidate(ssid: "Guest", bssid: "00:11", rssi: -45, channel: 6, band: "2.4 GHz", isKnownProfile: false, securityType: "Open")
        let c2 = NetworkScanCandidate(ssid: "Home5G", bssid: "00:22", rssi: -65, channel: 149, band: "5 GHz", isKnownProfile: true, securityType: "WPA3 Personal")
        
        let plan = await AutoNetworkAdvisor.decideLogicalOrder(current: current, candidates: [c2, c1])
        #expect(plan.targetSSID != nil)
        #expect(plan.prioritizedSSIDs.contains("Home5G"))
    }
}
