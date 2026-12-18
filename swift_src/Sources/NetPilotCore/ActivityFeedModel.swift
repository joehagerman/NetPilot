import Foundation

public enum FeedCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case all
    case metrics
    case evaluations
    case afm
    case wifi
    case speed
    case fixes
    case events

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "All"
        case .metrics: return "Metrics"
        case .evaluations: return "Evaluations"
        case .afm: return "AFM"
        case .wifi: return "Wi-Fi"
        case .speed: return "Speed"
        case .fixes: return "Fixes"
        case .events: return "Events"
        }
    }
}

public struct FeedRecordMetadata: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let category: FeedCategory
    public let networkLabel: String
    public let title: String
    public let summary: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        category: FeedCategory,
        networkLabel: String,
        title: String,
        summary: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.networkLabel = networkLabel
        self.title = title
        self.summary = summary
    }
}

public struct FeedHistoryPolicy {
    public static let maxEntries = 150
    public static let correctionActionExpirationSeconds: TimeInterval = 600

    public static func isCorrectionActionExpired(
        recordedAt: Date,
        now: Date = Date(),
        thresholdSeconds: TimeInterval = correctionActionExpirationSeconds
    ) -> Bool {
        now.timeIntervalSince(recordedAt) >= thresholdSeconds
    }

    public static func prepend<T>(_ item: T, to list: [T], maxCount: Int = maxEntries) -> [T] {
        guard maxCount > 0 else { return [] }
        var next = [item]
        next.append(contentsOf: list.prefix(maxCount - 1))
        return next
    }

    public static func shouldRecordConnectionChange(
        previous: HealthSnapshot?,
        current: HealthSnapshot
    ) -> (shouldRecord: Bool, title: String, detail: String) {
        guard let prev = previous else {
            return (false, "", "")
        }

        if prev.transport != current.transport || (!prev.interface.isEmpty && !current.interface.isEmpty && prev.interface != current.interface) {
            let fromLabel = prev.transport == .wifi ? (prev.wifi?.ssid ?? prev.transport.rawValue) : prev.transport.rawValue
            let toLabel = current.transport == .wifi ? (current.wifi?.ssid ?? current.transport.rawValue) : current.transport.rawValue
            return (true, "Switched Network", "\(fromLabel) → \(toLabel)")
        }

        if let prevSSID = prev.wifi?.ssid, let curSSID = current.wifi?.ssid,
           !prevSSID.isEmpty, !curSSID.isEmpty, prevSSID != curSSID {
            return (true, "Switched Network", "\(prevSSID) → \(curSSID)")
        }

        if prev.grade != current.grade {
            let title: String
            switch current.grade {
            case .good:
                title = "Connection Recovered"
            case .captive:
                title = "Captive Portal Detected"
            case .offline:
                title = "Connection Offline"
            case .fair, .poor:
                title = "Connection Degraded"
            }
            return (true, title, "\(prev.grade.label) → \(current.grade.label): \(current.headline)")
        }

        return (false, "", "")
    }
}
