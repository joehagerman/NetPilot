import Foundation

public struct PersistedSnapshotData: Codable, Sendable, Equatable {
    public let gradeRaw: String
    public let headline: String
    public let issues: [String]
    public let transportRaw: String
    public let serviceName: String
    public let interfaceName: String
    public let latencyMs: Double?
    public let jitterMs: Double?
    public let packetLossPct: Double
    public let dnsSystemMs: Double?
    public let resolverSystemDNSLatencyMs: Double?
    public let wifiSSID: String?
    public let wifiBSSID: String?
    public let wifiRSSI: Int?
    public let wifiNoise: Int?
    public let wifiChannel: Int?
    public let wifiBand: String?
    public let wifiTxRateMbps: Double?
    public let wifiPowerOn: Bool?
    public let ethernetActive: Bool?
    public let ethernetSpeedMbps: Int?
    public let ethernetDuplexRaw: String?
    public let ethernetErrorDelta: UInt64?
    public let webReachable: Bool
    public let captivePortal: Bool

    public init(from snapshot: HealthSnapshot) {
        self.gradeRaw = String(snapshot.grade.rawValue)
        self.headline = snapshot.headline
        self.issues = snapshot.issues.map { "\($0.title): \($0.detail)" }
        self.transportRaw = snapshot.transport.rawValue
        self.serviceName = snapshot.serviceName
        self.interfaceName = snapshot.interface
        self.latencyMs = snapshot.latencyMs
        self.jitterMs = snapshot.jitterMs
        self.packetLossPct = snapshot.lossPct ?? 0.0
        self.dnsSystemMs = snapshot.dnsSystemMs
        self.resolverSystemDNSLatencyMs = snapshot.resolver.systemDNSLatencyMs
        self.wifiSSID = snapshot.wifi?.ssid
        self.wifiBSSID = snapshot.wifi?.bssid
        self.wifiRSSI = snapshot.wifi?.rssi
        self.wifiNoise = snapshot.wifi?.noise
        self.wifiChannel = snapshot.wifi?.channel
        self.wifiBand = snapshot.wifi?.band
        self.wifiTxRateMbps = snapshot.wifi?.txRateMbps
        self.wifiPowerOn = snapshot.wifi?.powerOn
        self.ethernetActive = snapshot.ethernetMetrics?.isActive
        self.ethernetSpeedMbps = snapshot.ethernetMetrics?.linkSpeedMbps
        self.ethernetDuplexRaw = snapshot.ethernetMetrics?.duplex.rawValue
        self.ethernetErrorDelta = snapshot.ethernetMetrics?.totalErrorDelta
        self.webReachable = snapshot.webReachable
        self.captivePortal = snapshot.captivePortal ?? false
    }

    public func toHealthSnapshot() -> HealthSnapshot {
        var snap = HealthSnapshot()
        snap.grade = HealthGrade(rawValue: Int(gradeRaw) ?? 0) ?? .good
        snap.headline = headline
        snap.transport = ActiveTransport(rawValue: transportRaw) ?? .wifi
        snap.serviceName = serviceName
        snap.interface = interfaceName
        snap.dnsSystemMs = dnsSystemMs
        snap.resolver.systemDNSLatencyMs = resolverSystemDNSLatencyMs ?? dnsSystemMs
        snap.webReachable = webReachable
        snap.captivePortal = captivePortal

        if wifiRSSI != nil || wifiSSID != nil || wifiChannel != nil || wifiBand != nil || wifiTxRateMbps != nil {
            var w = WiFiLink()
            w.ssid = wifiSSID
            w.bssid = wifiBSSID
            w.rssi = wifiRSSI ?? 0
            w.noise = wifiNoise ?? 0
            w.channel = wifiChannel ?? 0
            w.band = wifiBand ?? ""
            w.txRateMbps = wifiTxRateMbps ?? 0
            w.powerOn = wifiPowerOn ?? true
            snap.wifi = w
        }

        if let active = ethernetActive {
            snap.ethernetMetrics = EthernetLinkMetrics(
                bsdDevice: interfaceName,
                serviceName: serviceName,
                isActive: active,
                linkSpeedMbps: ethernetSpeedMbps,
                duplex: DuplexMode(rawValue: ethernetDuplexRaw ?? "unknown") ?? .unknown
            )
        }
        return snap
    }
}

public struct PersistedFeedRecord: Codable, Sendable, Equatable, Identifiable {
    public enum RecordKind: String, Codable, Sendable {
        case metricsSample
        case evaluation
        case wifiScan
        case speedTest
        case afmAnswer
        case fixImpact
        case connectionEvent
        case modeChanged
    }

    public let id: UUID
    public let timestamp: Date
    public let kind: RecordKind
    public var networkLabel: String
    public var title: String
    public var summary: String
    public let gradeRaw: String?
    public let trigger: String?
    public let latencyMs: Double?
    public let lossPct: Double?
    public let dnsMs: Double?
    public let rssi: Int?
    public let dlMbps: Double?
    public let ulMbps: Double?
    public let rpm: Int?
    public let bufferbloatLikely: Bool?
    public let question: String?
    public let answer: String?
    public let fixID: String?
    public let optionID: String?
    public let revert: Bool?
    public let fromLevelRaw: Int?
    public let toLevelRaw: Int?
    public var snapshot: PersistedSnapshotData?
    public var previousSnapshot: PersistedSnapshotData?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: RecordKind,
        networkLabel: String,
        title: String,
        summary: String,
        gradeRaw: String? = nil,
        trigger: String? = nil,
        latencyMs: Double? = nil,
        lossPct: Double? = nil,
        dnsMs: Double? = nil,
        rssi: Int? = nil,
        dlMbps: Double? = nil,
        ulMbps: Double? = nil,
        rpm: Int? = nil,
        bufferbloatLikely: Bool? = nil,
        question: String? = nil,
        answer: String? = nil,
        fixID: String? = nil,
        optionID: String? = nil,
        revert: Bool? = nil,
        fromLevelRaw: Int? = nil,
        toLevelRaw: Int? = nil,
        snapshot: PersistedSnapshotData? = nil,
        previousSnapshot: PersistedSnapshotData? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.networkLabel = networkLabel
        self.title = title
        self.summary = summary
        self.gradeRaw = gradeRaw
        self.trigger = trigger
        self.latencyMs = latencyMs
        self.lossPct = lossPct
        self.dnsMs = dnsMs
        self.rssi = rssi
        self.dlMbps = dlMbps
        self.ulMbps = ulMbps
        self.rpm = rpm
        self.bufferbloatLikely = bufferbloatLikely
        self.question = question
        self.answer = answer
        self.fixID = fixID
        self.optionID = optionID
        self.revert = revert
        self.fromLevelRaw = fromLevelRaw
        self.toLevelRaw = toLevelRaw
        self.snapshot = snapshot
        self.previousSnapshot = previousSnapshot
    }

    public func redacted() -> PersistedFeedRecord {
        let safeNet = NetworkDossierReport.redactText(networkLabel, ssidToScrub: networkLabel)
        let safeTitle = NetworkDossierReport.redactText(title, ssidToScrub: networkLabel)
        let safeSummary = NetworkDossierReport.redactText(summary, ssidToScrub: networkLabel)
        let safeQ = question.map { NetworkDossierReport.redactText($0, ssidToScrub: networkLabel) }
        let safeA = answer.map { NetworkDossierReport.redactText($0, ssidToScrub: networkLabel) }
        return PersistedFeedRecord(
            id: id,
            timestamp: timestamp,
            kind: kind,
            networkLabel: safeNet,
            title: safeTitle,
            summary: safeSummary,
            gradeRaw: gradeRaw,
            trigger: trigger,
            latencyMs: latencyMs,
            lossPct: lossPct,
            dnsMs: dnsMs,
            rssi: rssi,
            dlMbps: dlMbps,
            ulMbps: ulMbps,
            rpm: rpm,
            bufferbloatLikely: bufferbloatLikely,
            question: safeQ,
            answer: safeA,
            fixID: fixID,
            optionID: optionID,
            revert: revert,
            fromLevelRaw: fromLevelRaw,
            toLevelRaw: toLevelRaw
        )
    }
}

public struct PersistedFeedEnvelope: Codable, Sendable {
    public let schemaVersion: Int
    public let savedAt: Date
    public let records: [PersistedFeedRecord]

    public init(schemaVersion: Int = 1, savedAt: Date = Date(), records: [PersistedFeedRecord]) {
        self.schemaVersion = schemaVersion
        self.savedAt = savedAt
        self.records = records
    }
}

public actor FeedHistoryStore {
    public static let shared = FeedHistoryStore()

    public let storageURL: URL

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else if NetPilotLogger.isRunningTests {
            self.storageURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("netpilot-test-feed-\(UUID().uuidString).json")
        } else {
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".netpilot", isDirectory: true)
            self.storageURL = dir.appendingPathComponent("feed_history.json")
        }
    }

    public func load() -> [PersistedFeedRecord] {
        guard FileManager.default.fileExists(atPath: storageURL.path) else {
            return []
        }
        do {
            let data = try Data(contentsOf: storageURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let envelope = try decoder.decode(PersistedFeedEnvelope.self, from: data)
            guard envelope.schemaVersion == 1 else {
                NetPilotLogger.shared.log(.warn, .config, "feed_history_schema_mismatch", fields: [
                    LogField("schema", "\(envelope.schemaVersion)")
                ])
                return []
            }
            return Array(envelope.records.prefix(FeedHistoryPolicy.maxEntries)).map { rec in
                var cleaned = rec
                cleaned.networkLabel = cleaned.networkLabel.replacingOccurrences(of: "[REDACTED-SSID]", with: "Wi-Fi")
                cleaned.title = cleaned.title.replacingOccurrences(of: "[REDACTED-SSID]", with: "Wi-Fi")
                cleaned.summary = cleaned.summary.replacingOccurrences(of: "[REDACTED-SSID]", with: "Wi-Fi")
                return cleaned
            }
        } catch {
            NetPilotLogger.shared.log(.warn, .config, "feed_history_corrupt", fields: [
                LogField("error", error.localizedDescription)
            ])
            return []
        }
    }

    public func save(_ records: [PersistedFeedRecord], redact: Bool = NetPilotLogger.shared.redactSensitive) {
        let trimmed = Array(records.prefix(FeedHistoryPolicy.maxEntries))
        let finalRecords = redact ? trimmed.map { $0.redacted() } : trimmed
        let envelope = PersistedFeedEnvelope(records: finalRecords)
        do {
            let dir = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(envelope)
            try data.write(to: storageURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
        } catch {
            NetPilotLogger.shared.log(.warn, .config, "feed_history_save_failed", fields: [
                LogField("error", error.localizedDescription)
            ])
        }
    }

    public func clear() {
        try? FileManager.default.removeItem(at: storageURL)
    }

    public func storageStats() -> (count: Int, bytes: UInt64) {
        let records = load()
        let attrs = try? FileManager.default.attributesOfItem(atPath: storageURL.path)
        let bytes = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        return (records.count, bytes)
    }
}
