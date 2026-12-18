import Testing
import Foundation
@testable import NetPilotCore

@Suite("Contextual Help Catalog Tests")
struct ContextualHelpCatalogTests {
    private func makeSnapshot(
        transport: ActiveTransport = .wifi,
        latencyMs: Double? = 60.0,
        dnsMs: Double? = 90.0,
        benignOverlay: Bool = false
    ) -> HealthSnapshot {
        var snap = HealthSnapshot()
        snap.transport = transport
        snap.dnsSystemMs = dnsMs
        snap.resolver = ResolverContext(isBenignExpectedOverlay: benignOverlay)
        if transport == .wifi {
            var w = WiFiLink()
            w.ssid = "TestNet"
            w.bssid = "aa:bb:cc:dd:ee:ff"
            w.rssi = -60
            w.noise = -92
            w.channel = 36
            w.band = "5 GHz"
            w.txRateMbps = 866
            snap.wifi = w
        } else {
            snap.ethernetMetrics = EthernetLinkMetrics(
                bsdDevice: "en0",
                serviceName: "Ethernet",
                isActive: true,
                mediaRaw: "1000baseT <full-duplex>",
                linkSpeedMbps: 1000,
                duplex: .full
            )
        }
        return snap
    }

    @Test("1. Beginner mode has zero raw engineering jargon")
    func testBeginnerJargonFree() {
        let forbidden = ["dBm", "ICMP", "PHY", "SNR", "mDNSResponder", "BSSID"]
        for snap in [makeSnapshot(transport: .wifi), makeSnapshot(transport: .wiredEthernet)] {
            for kind in DashboardMetricKind.allCases {
                let topic = ContextualHelpCatalog.metricHelp(for: kind, snapshot: snap, level: .beginner)
                #expect(!topic.title.isEmpty)
                #expect(!topic.summary.isEmpty)
                #expect(!topic.thresholds.isEmpty)
                let combined = ([topic.title, topic.summary, topic.liveValueNote ?? ""] + topic.bullets).joined(separator: " ")
                for term in forbidden {
                    #expect(!combined.contains(term), "Beginner help for \(kind) leaked '\(term)'")
                }
            }
        }
    }

    @Test("2. DNS help aligns with ScutilDNSParser threshold and benign overlay")
    func testDNSThresholdAndBenignOverlay() {
        let snap = makeSnapshot(latencyMs: nil, dnsMs: 90.0, benignOverlay: true)
        let topic = ContextualHelpCatalog.metricHelp(for: .dnsLookup, snapshot: snap, level: .professional)
        let expectedThreshold = Int(ScutilDNSParser.healthyDNSThresholdMs(linkLatencyMs: snap.latencyMs).rounded())
        #expect(topic.liveValueNote?.contains("\(expectedThreshold) ms") == true)
        #expect(topic.liveValueNote?.contains("Benign overlay") == true)
    }

    @Test("3. Link quality adapts between Wi-Fi and Ethernet")
    func testWiFiVsEthernetLinkHelp() {
        let wifiTopic = ContextualHelpCatalog.metricHelp(for: .linkQuality, snapshot: makeSnapshot(transport: .wifi), level: .professional)
        let ethTopic = ContextualHelpCatalog.metricHelp(for: .linkQuality, snapshot: makeSnapshot(transport: .wiredEthernet), level: .professional)
        #expect(wifiTopic.title.contains("Wi-Fi"))
        #expect(ethTopic.title.contains("Ethernet"))
    }

    @Test("4. 5-hop packet path, experience levels, and fix help")
    func testPacketPathExperienceAndFixHelp() {
        let snap = makeSnapshot()
        let hops = ContextualHelpCatalog.packetPathHelp(snapshot: snap, signals: [], level: .professional)
        #expect(hops.count == 5)

        let expHelp = ContextualHelpCatalog.experienceLevelHelp(current: .professional)
        let expText = ([expHelp.title, expHelp.summary] + expHelp.bullets).joined(separator: " ")
        #expect(expText.contains("netpilot"))
        #expect(expText.contains("NETPILOT"))
        #expect(NetworkDossierReport.redactSSID("Wi-Fi") == "Wi-Fi")
        #expect(NetworkDossierReport.redactSSID("MyHomeNet") == "[REDACTED-SSID]")
        #expect(NetworkDossierReport.redactText("Current Wi-Fi link is healthy", ssidToScrub: "Wi-Fi") == "Current Wi-Fi link is healthy")
    }
}

@Suite("Status Ticker & Connection Spectrum Tests")
struct StatusTickerTests {
    @Test("1. StatusTickerEvaluator handles nil previous, latency/DNS/RSSI deltas, and overall grade")
    func testStatusTickerComparison() {
        var prev = HealthSnapshot()
        prev.transport = .wifi
        prev.grade = .fair
        prev.dnsSystemMs = 110
        var prevWiFi = WiFiLink()
        prevWiFi.rssi = -60
        prev.wifi = prevWiFi

        #expect(StatusTickerEvaluator.compare(current: prev, previous: nil) == .allFlat)

        var cur = HealthSnapshot()
        cur.transport = .wifi
        cur.grade = .good
        cur.dnsSystemMs = 65
        var curWiFi = WiFiLink()
        curWiFi.rssi = -50
        cur.wifi = curWiFi

        let comp = StatusTickerEvaluator.compare(current: cur, previous: prev)
        #expect(comp.overall.direction == .up)
        #expect(comp.dns.direction == .up)
        #expect(comp.signal.direction == .up)
        #expect(comp.signal.deltaLabel == "+10 dB")
    }

    @Test("2. Disjoint union of all 5 PacketPathHop buckets equals 91 fixes")
    func testDisjoint91FixPartition() {
        let allFixes = OptimizationCatalog.shared.loadFixes()
        #expect(allFixes.count == 91)
        var seenIDs = Set<String>()
        for hop in PacketPathHop.allCases {
            let hopFixes = PacketPathHop.fixes(for: hop, from: allFixes)
            #expect(!hopFixes.isEmpty, "Hop \(hop.rawValue) should not be empty")
            for fix in hopFixes {
                #expect(PacketPathHop.hop(for: fix) == hop)
                #expect(!seenIDs.contains(fix.id), "Duplicate fix \(fix.id) across hops")
                seenIDs.insert(fix.id)
            }
        }
        #expect(seenIDs.count == 91)
    }

    @Test("3. PersistedSnapshotData round-trips all Wi-Fi and latency/DNS metrics")
    func testPersistedSnapshotDataRoundTrip() {
        var snap = HealthSnapshot()
        snap.transport = .wifi
        snap.grade = .good
        snap.headline = "61 ms latency, 0% loss, DNS 83 ms"
        snap.dnsSystemMs = 82.7
        snap.resolver.systemDNSLatencyMs = 82.7
        var w = WiFiLink()
        w.ssid = "TestNet"
        w.rssi = -43
        w.band = "5 GHz"
        w.channel = 157
        w.txRateMbps = 1080
        snap.wifi = w

        let persisted = PersistedSnapshotData(from: snap)
        let restored = persisted.toHealthSnapshot()
        #expect(restored.dnsSystemMs == 82.7)
        #expect(restored.resolver.systemDNSLatencyMs == 82.7)
        #expect(restored.wifi?.rssi == -43)
        #expect(restored.wifi?.band == "5 GHz")
        #expect(restored.wifi?.channel == 157)
        #expect(restored.wifi?.ssid == "TestNet")
    }

    @Test("4. FeedHistoryPolicy.isCorrectionActionExpired enforces 10-minute threshold")
    func testCorrectionActionExpiration() {
        let now = Date()
        #expect(!FeedHistoryPolicy.isCorrectionActionExpired(recordedAt: now.addingTimeInterval(-599), now: now))
        #expect(FeedHistoryPolicy.isCorrectionActionExpired(recordedAt: now.addingTimeInterval(-600), now: now))
        #expect(FeedHistoryPolicy.isCorrectionActionExpired(recordedAt: now.addingTimeInterval(-3600), now: now))
    }
}
