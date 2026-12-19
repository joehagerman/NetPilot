import XCTest
@testable import NetPilotCore

final class WiFiWatchdogPolicyTests: XCTestCase {
    func testDisabledByDefault() {
        var state = WiFiWatchdogState()
        XCTAssertFalse(state.enabled)
        let d = WiFiWatchdogPolicy.evaluate(state: &state, isOnWiFi: true, gatewayReachable: false)
        XCTAssertEqual(d, .idle(reason: "disabled"))
    }

    func testIgnoresWiredEthernet() {
        var state = WiFiWatchdogState(enabled: true, requiredFailures: 1)
        let d = WiFiWatchdogPolicy.evaluate(state: &state, isOnWiFi: false, gatewayReachable: false)
        XCTAssertEqual(d, .idle(reason: "not_on_wifi"))
        XCTAssertEqual(state.consecutiveGatewayFailures, 0)
    }

    func testBackoffAndMaxRetriesCap() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var state = WiFiWatchdogState(enabled: true, requiredFailures: 2, maxRetries: 2, baseBackoffSeconds: 60)

        XCTAssertEqual(WiFiWatchdogPolicy.evaluate(state: &state, isOnWiFi: true, gatewayReachable: false, now: t0), .idle(reason: "awaiting_failure_threshold"))
        XCTAssertEqual(WiFiWatchdogPolicy.evaluate(state: &state, isOnWiFi: true, gatewayReachable: false, now: t0), .bounceWiFi(attempt: 1, maxRetries: 2))

        // Backoff blocks immediate retry
        _ = WiFiWatchdogPolicy.evaluate(state: &state, isOnWiFi: true, gatewayReachable: false, now: t0.addingTimeInterval(10))
        XCTAssertEqual(WiFiWatchdogPolicy.evaluate(state: &state, isOnWiFi: true, gatewayReachable: false, now: t0.addingTimeInterval(20)), .idle(reason: "backoff_active"))

        // After 60s backoff, retry 2 fires
        XCTAssertEqual(WiFiWatchdogPolicy.evaluate(state: &state, isOnWiFi: true, gatewayReachable: false, now: t0.addingTimeInterval(65)), .bounceWiFi(attempt: 2, maxRetries: 2))

        // Hard cap stops further retries
        _ = WiFiWatchdogPolicy.evaluate(state: &state, isOnWiFi: true, gatewayReachable: false, now: t0.addingTimeInterval(500))
        XCTAssertEqual(WiFiWatchdogPolicy.evaluate(state: &state, isOnWiFi: true, gatewayReachable: false, now: t0.addingTimeInterval(501)), .idle(reason: "max_retries_reached"))
    }

    func testSmartRoamHysteresisAndStabilityWindow() {
        var roam = SmartRoamState(enabled: true, minRSSIDeltaDBm: 12, requiredConsecutiveWins: 2)
        // Below margin -> stay
        XCTAssertEqual(SmartRoamPolicy.evaluate(state: &roam, isOnWiFi: true, currentSSID: "Home", currentRSSI: -65, bestCandidateSSID: "Home-5G", bestCandidateRSSI: -58), .stay(reason: "below_hysteresis_margin"))
        // First strong win -> awaiting stability window
        XCTAssertEqual(SmartRoamPolicy.evaluate(state: &roam, isOnWiFi: true, currentSSID: "Home", currentRSSI: -72, bestCandidateSSID: "Home-5G", bestCandidateRSSI: -55), .stay(reason: "awaiting_stability_window"))
        // Second strong win -> suggest switch
        XCTAssertEqual(SmartRoamPolicy.evaluate(state: &roam, isOnWiFi: true, currentSSID: "Home", currentRSSI: -72, bestCandidateSSID: "Home-5G", bestCandidateRSSI: -55), .suggestSwitch(toSSID: "Home-5G", rssiDeltaDBm: 17))
    }
}
