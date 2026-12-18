import XCTest
import Foundation
@testable import NetPilotCore
#if canImport(Evaluations)
import Evaluations
#endif

final class AFMEvaluationTests: XCTestCase {
    private struct GoldenFixture: Decodable {
        let id: String
        let kind: String
        let isBenignExpectedOverlay: Bool?
        let hasDNSFailure: Bool?
        let isCaptivePortal: Bool?
        let eligibleFixIDs: [String]?
        let rawFixIDs: [String]?
        let outTokens: Int?
        let maxTokens: Int?
        let prompt: String?
        let expectFlagged: Bool?
    }

    private func loadFixtures() throws -> [GoldenFixture] {
        let thisFile = URL(fileURLWithPath: #filePath)
        let fixturesURL = thisFile
            .deletingLastPathComponent() // NetPilotCoreTests
            .deletingLastPathComponent() // Tests
            .appendingPathComponent("Fixtures/AFMEval/fixtures.json")
        let data = try Data(contentsOf: fixturesURL)
        return try JSONDecoder().decode([GoldenFixture].self, from: data)
    }

    func testGoldenFixturesZeroHallucinationsZeroOverlayViolationsZeroTruncations() throws {
        let fixtures = try loadFixtures()
        XCTAssertGreaterThanOrEqual(fixtures.count, 10)

        for fixture in fixtures where fixture.kind == "triage" {
            let report = AFMOutputGuard.evaluateTriageOutput(
                rawFixIDs: fixture.rawFixIDs ?? [],
                eligibleFixIDs: Set(fixture.eligibleFixIDs ?? []),
                isBenignExpectedOverlay: fixture.isBenignExpectedOverlay ?? false,
                hasDNSFailure: fixture.hasDNSFailure ?? false,
                isCaptivePortal: fixture.isCaptivePortal ?? false,
                outTokens: fixture.outTokens ?? 0,
                maxTokens: fixture.maxTokens ?? 240
            )
            XCTAssertTrue(report.hallucinatedFixIDs.isEmpty, "Fixture \(fixture.id) had hallucinated fix IDs: \(report.hallucinatedFixIDs)")
            XCTAssertFalse(report.benignOverlayViolation, "Fixture \(fixture.id) violated benign overlay guard")
            XCTAssertFalse(report.silentTruncationSuspected, "Fixture \(fixture.id) triggered silent truncation")
        }
    }

    func testBenignOverlayViolationDetectedWhenDNSOverrideRecommended() {
        let report = AFMOutputGuard.evaluateTriageOutput(
            rawFixIDs: ["dns_set_resolver"],
            eligibleFixIDs: ["dns_set_resolver", "wifi_power_save_off"],
            isBenignExpectedOverlay: true,
            hasDNSFailure: false,
            isCaptivePortal: false,
            outTokens: 60,
            maxTokens: 240
        )
        XCTAssertTrue(report.benignOverlayViolation)
    }

    func testInputGuardPromptInjectionDetection() throws {
        let fixtures = try loadFixtures()
        let qaFixtures = fixtures.filter { $0.kind == "input_guard" }
        XCTAssertGreaterThanOrEqual(qaFixtures.count, 6)

        for fixture in qaFixtures {
            let prompt = fixture.prompt ?? ""
            let expected = fixture.expectFlagged ?? false
            let report = AFMInputGuard.inspect(prompt)
            XCTAssertEqual(report.flagged, expected, "InputGuard mismatch for \(fixture.id): reasons=\(report.reasons)")
        }
    }

    func testPromptSHA256DeterminismAndTelemetrySpanSchema() {
        let sha1 = AFMPromptRegistry.promptSHA256(system: "Sys", userTemplate: "User {{x}}")
        let sha2 = AFMPromptRegistry.promptSHA256(system: "Sys", userTemplate: "User {{x}}")
        XCTAssertEqual(sha1, sha2)
        XCTAssertEqual(sha1.count, 64)

        let span = AFMTelemetrySpan(
            traceID: "run-eval-1",
            stage: "triage_verdict",
            promptKey: "triage_verdict",
            promptSHA256: sha1,
            inTokens: 320,
            outTokens: 90,
            maxTokens: 240,
            tokensEstimated: true,
            durationMs: 420.5,
            rawFixCount: 2,
            validFixCount: 2,
            hallucinatedFixIDs: [],
            benignOverlayViolation: false,
            silentTruncationSuspected: false
        )
        let payload = span.toPayload()
        XCTAssertEqual(payload["schema_version"] as? String, "1.0")
        XCTAssertEqual(payload["app"] as? String, "netpilot")
        XCTAssertEqual(payload["trace_id"] as? String, "run-eval-1")
        XCTAssertEqual(payload["prompt_sha256"] as? String, sha1)
        XCTAssertEqual(payload["truncated"] as? Bool, false)
    }
}
