import Foundation

/// Opt-in Wi-Fi auto-reconnect watchdog inspired by `martinsoft/wifi-auto-reconnect`,
/// hardened with strict gateway-only gating, Ethernet exclusion, exponential backoff, and max-retry cap.
public struct WiFiWatchdogState: Sendable, Equatable {
    public var enabled: Bool
    public var consecutiveGatewayFailures: Int
    public var recoveryAttempts: Int
    public var lastRecoveryAttemptAt: Date?

    public let requiredFailures: Int
    public let maxRetries: Int
    public let baseBackoffSeconds: TimeInterval
    public let maxBackoffSeconds: TimeInterval

    public init(
        enabled: Bool = false,
        consecutiveGatewayFailures: Int = 0,
        recoveryAttempts: Int = 0,
        lastRecoveryAttemptAt: Date? = nil,
        requiredFailures: Int = 3,
        maxRetries: Int = 3,
        baseBackoffSeconds: TimeInterval = 60,
        maxBackoffSeconds: TimeInterval = 900
    ) {
        self.enabled = enabled
        self.consecutiveGatewayFailures = consecutiveGatewayFailures
        self.recoveryAttempts = recoveryAttempts
        self.lastRecoveryAttemptAt = lastRecoveryAttemptAt
        self.requiredFailures = max(1, requiredFailures)
        self.maxRetries = max(1, maxRetries)
        self.baseBackoffSeconds = max(10, baseBackoffSeconds)
        self.maxBackoffSeconds = max(self.baseBackoffSeconds, maxBackoffSeconds)
    }
}

public enum WiFiWatchdogDecision: Sendable, Equatable {
    case idle(reason: String)
    case bounceWiFi(attempt: Int, maxRetries: Int)
}

public enum WiFiWatchdogPolicy {
    public static func currentBackoffSeconds(for state: WiFiWatchdogState) -> TimeInterval {
        guard state.recoveryAttempts > 0 else { return 0 }
        let exp = pow(2.0, Double(state.recoveryAttempts - 1))
        return min(state.maxBackoffSeconds, state.baseBackoffSeconds * exp)
    }

    public static func evaluate(
        state: inout WiFiWatchdogState,
        isOnWiFi: Bool,
        gatewayReachable: Bool,
        now: Date = Date()
    ) -> WiFiWatchdogDecision {
        guard state.enabled else {
            return .idle(reason: "disabled")
        }
        guard isOnWiFi else {
            state.consecutiveGatewayFailures = 0
            return .idle(reason: "not_on_wifi")
        }
        if gatewayReachable {
            state.consecutiveGatewayFailures = 0
            state.recoveryAttempts = 0
            state.lastRecoveryAttemptAt = nil
            return .idle(reason: "gateway_reachable")
        }

        state.consecutiveGatewayFailures += 1
        guard state.consecutiveGatewayFailures >= state.requiredFailures else {
            return .idle(reason: "awaiting_failure_threshold")
        }
        guard state.recoveryAttempts < state.maxRetries else {
            return .idle(reason: "max_retries_reached")
        }
        if let last = state.lastRecoveryAttemptAt {
            let wait = currentBackoffSeconds(for: state)
            if now.timeIntervalSince(last) < wait {
                return .idle(reason: "backoff_active")
            }
        }

        state.recoveryAttempts += 1
        state.lastRecoveryAttemptAt = now
        state.consecutiveGatewayFailures = 0
        return .bounceWiFi(attempt: state.recoveryAttempts, maxRetries: state.maxRetries)
    }
}

/// Optional hysteresis-based Smart Roam / Auto-Switch evaluator inspired by `coderask/auto-wifi`.
public struct SmartRoamState: Sendable, Equatable {
    public var enabled: Bool
    public var minRSSIDeltaDBm: Int
    public var requiredConsecutiveWins: Int
    public var candidateSSID: String?
    public var consecutiveWins: Int

    public init(
        enabled: Bool = false,
        minRSSIDeltaDBm: Int = 12,
        requiredConsecutiveWins: Int = 3,
        candidateSSID: String? = nil,
        consecutiveWins: Int = 0
    ) {
        self.enabled = enabled
        self.minRSSIDeltaDBm = max(5, minRSSIDeltaDBm)
        self.requiredConsecutiveWins = max(1, requiredConsecutiveWins)
        self.candidateSSID = candidateSSID
        self.consecutiveWins = consecutiveWins
    }
}

public enum SmartRoamDecision: Sendable, Equatable {
    case stay(reason: String)
    case suggestSwitch(toSSID: String, rssiDeltaDBm: Int)
}

public enum SmartRoamPolicy {
    public static func evaluate(
        state: inout SmartRoamState,
        isOnWiFi: Bool,
        currentSSID: String?,
        currentRSSI: Int?,
        bestCandidateSSID: String?,
        bestCandidateRSSI: Int?
    ) -> SmartRoamDecision {
        guard state.enabled else { return .stay(reason: "disabled") }
        guard isOnWiFi else {
            state.consecutiveWins = 0
            state.candidateSSID = nil
            return .stay(reason: "not_on_wifi")
        }
        guard let curSSID = currentSSID,
              let curRSSI = currentRSSI,
              let candSSID = bestCandidateSSID,
              let candRSSI = bestCandidateRSSI,
              !candSSID.isEmpty,
              candSSID != curSSID else {
            state.consecutiveWins = 0
            state.candidateSSID = nil
            return .stay(reason: "no_alternative")
        }

        let delta = candRSSI - curRSSI
        guard delta >= state.minRSSIDeltaDBm else {
            state.consecutiveWins = 0
            state.candidateSSID = nil
            return .stay(reason: "below_hysteresis_margin")
        }

        if state.candidateSSID == candSSID {
            state.consecutiveWins += 1
        } else {
            state.candidateSSID = candSSID
            state.consecutiveWins = 1
        }

        if state.consecutiveWins >= state.requiredConsecutiveWins {
            state.consecutiveWins = 0
            state.candidateSSID = nil
            return .suggestSwitch(toSSID: candSSID, rssiDeltaDBm: delta)
        }
        return .stay(reason: "awaiting_stability_window")
    }
}
