import Foundation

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
    public let networkLabel: String
    public let title: String
    public let summary: String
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
        toLevelRaw: Int? = nil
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
            return Array(envelope.records.prefix(FeedHistoryPolicy.maxEntries))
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
