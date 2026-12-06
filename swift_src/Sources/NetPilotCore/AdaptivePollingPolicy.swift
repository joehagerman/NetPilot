import Foundation

public enum PollingMode: String, Codable, Sendable, Equatable {
    case pausedAsleep
    case pausedBusy
    case passiveBackground
    case lowPowerPassive
    case reviewHold
    case activeFocused

    public var displayLabel: String {
        switch self {
        case .pausedAsleep: return "Paused (Sleep)"
        case .pausedBusy: return "Paused (Busy)"
        case .passiveBackground: return "Passive"
        case .lowPowerPassive: return "Low Power Passive"
        case .reviewHold: return "Review Hold"
        case .activeFocused: return "Active"
        }
    }
}

public struct PollingContext: Sendable, Equatable {
    public var isDisplayAsleep: Bool
    public var isAppActive: Bool
    public var isWindowVisible: Bool
    public var isOnBattery: Bool
    public var isLowPowerMode: Bool
    public var isBusy: Bool
    /// Seconds elapsed since the most recent interactive user result
    /// (Evaluate & Recommend, Smart Wi-Fi Ranking, Ask AFM Library, Dossier Q&A, or Fix Apply).
    public var secondsSinceInteractiveAction: TimeInterval?

    public init(
        isDisplayAsleep: Bool = false,
        isAppActive: Bool = true,
        isWindowVisible: Bool = true,
        isOnBattery: Bool = false,
        isLowPowerMode: Bool = false,
        isBusy: Bool = false,
        secondsSinceInteractiveAction: TimeInterval? = nil
    ) {
        self.isDisplayAsleep = isDisplayAsleep
        self.isAppActive = isAppActive
        self.isWindowVisible = isWindowVisible
        self.isOnBattery = isOnBattery
        self.isLowPowerMode = isLowPowerMode
        self.isBusy = isBusy
        self.secondsSinceInteractiveAction = secondsSinceInteractiveAction
    }
}

public struct PollingDecision: Sendable, Equatable {
    public let intervalSeconds: TimeInterval?
    public let toleranceSeconds: TimeInterval
    public let mode: PollingMode

    public init(intervalSeconds: TimeInterval?, toleranceSeconds: TimeInterval, mode: PollingMode) {
        self.intervalSeconds = intervalSeconds
        self.toleranceSeconds = toleranceSeconds
        self.mode = mode
    }
}

public struct NetworkPathFingerprint: Sendable, Equatable {
    public let status: String
    public let interfaceNames: [String]
    public let isExpensive: Bool
    public let isConstrained: Bool

    public init(status: String, interfaceNames: [String], isExpensive: Bool, isConstrained: Bool) {
        self.status = status
        self.interfaceNames = interfaceNames
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }
}

public enum AdaptivePollingPolicy {
    public static func decide(_ ctx: PollingContext) -> PollingDecision {
        if ctx.isDisplayAsleep {
            return PollingDecision(intervalSeconds: nil, toleranceSeconds: 0, mode: .pausedAsleep)
        }
        if ctx.isBusy {
            return PollingDecision(intervalSeconds: nil, toleranceSeconds: 0, mode: .pausedBusy)
        }
        if !ctx.isAppActive || !ctx.isWindowVisible {
            if ctx.isLowPowerMode {
                return PollingDecision(intervalSeconds: 180, toleranceSeconds: 45, mode: .lowPowerPassive)
            }
            if ctx.isOnBattery {
                return PollingDecision(intervalSeconds: 120, toleranceSeconds: 30, mode: .passiveBackground)
            }
            return PollingDecision(intervalSeconds: 60, toleranceSeconds: 15, mode: .passiveBackground)
        }

        let baseInterval: TimeInterval
        let baseTolerance: TimeInterval
        if ctx.isLowPowerMode {
            baseInterval = 60
            baseTolerance = 15
        } else if ctx.isOnBattery {
            baseInterval = 30
            baseTolerance = 8
        } else {
            baseInterval = 15
            baseTolerance = 4
        }

        if let s = ctx.secondsSinceInteractiveAction, s >= 0 && s < 120 {
            if s < 60 {
                let elasticInterval = max(baseInterval, 60)
                let tolerance = max(12, elasticInterval * 0.2)
                return PollingDecision(intervalSeconds: elasticInterval, toleranceSeconds: tolerance, mode: .reviewHold)
            } else {
                let elasticInterval = max(baseInterval, 45)
                let tolerance = max(10, elasticInterval * 0.2)
                return PollingDecision(intervalSeconds: elasticInterval, toleranceSeconds: tolerance, mode: .reviewHold)
            }
        }

        return PollingDecision(intervalSeconds: baseInterval, toleranceSeconds: baseTolerance, mode: .activeFocused)
    }

    public static func shouldTriggerCatchUpOnFocus(
        lastSnapshotAt: Date?,
        secondsSinceInteractiveAction: TimeInterval?,
        now: Date = Date()
    ) -> Bool {
        if let s = secondsSinceInteractiveAction, s >= 0 && s < 60 {
            return false
        }
        guard let lastSnapshotAt else { return false }
        return now.timeIntervalSince(lastSnapshotAt) > 20
    }
}
