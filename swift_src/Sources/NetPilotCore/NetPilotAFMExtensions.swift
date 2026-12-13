import CoreGraphics
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum EscalationStyle: String, Codable, Sendable, CaseIterable {
    case ispSupport
    case itHelpdesk
    case plainSummary
}

public struct IncidentHistoryDigest: Sendable, Equatable {
    public let windowLabel: String
    public let totalEvents: Int
    public let flapCount: Int
    public let bssidChangeCount: Int
    public let ssidChangeCount: Int
    public let dnsSlowCount: Int
    public let fixCount: Int
    public let compactSummary: String
}

public enum IncidentHistoryAggregator {
    public static func aggregate(events: [String], windowLabel: String = "recent") -> IncidentHistoryDigest {
        var flapCount = 0
        var bssidChanges = 0
        var ssidChanges = 0
        var dnsSlow = 0
        var fixCount = 0

        for line in events {
            if line.contains("Connection Degraded") || line.contains("Connection Offline") { flapCount += 1 }
            if line.contains("bssid_change") { bssidChanges += 1 }
            if line.contains("ssid_change") { ssidChanges += 1 }
            if line.contains("dnsHighLatency") || line.contains("dns_timeout") { dnsSlow += 1 }
            if line.contains("\"event\":\"fix_verified\"") { fixCount += 1 }
        }

        let summary = "window=\(windowLabel), events=\(events.count), flaps=\(flapCount), bssid_changes=\(bssidChanges), ssid_changes=\(ssidChanges), dns_slow=\(dnsSlow), fixes=\(fixCount)"
        return IncidentHistoryDigest(
            windowLabel: windowLabel,
            totalEvents: events.count,
            flapCount: flapCount,
            bssidChangeCount: bssidChanges,
            ssidChangeCount: ssidChanges,
            dnsSlowCount: dnsSlow,
            fixCount: fixCount,
            compactSummary: summary
        )
    }
}

public struct IncidentPatternReport: Sendable, Equatable {
    public let patternSummary: String
    public let suspectedLayer: String
    public let recommendedNextStep: String
}

public struct FixSafetyVerification: Sendable, Equatable {
    public let proceed: Bool
    public let riskNote: String
    public let saferAlternativeID: String?
}

public struct PreFlightPreview: Sendable, Equatable {
    public let whatItDoes: String
    public let disruptionRisk: String
    public let rollbackPlan: String
}

public enum NetPilotAFMExtensions {
    public static func analyzeIncidentHistory(
        events: [String],
        windowLabel: String = "4h",
        level: ExperienceLevel = .intermediate
    ) async -> IncidentPatternReport {
        let digest = IncidentHistoryAggregator.aggregate(events: events, windowLabel: windowLabel)
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let res = await AFMInferenceGate.shared.withLease(priority: .interactive, deadline: 12.0) {
                let session = LanguageModelSession(instructions: "Summarize recurring network incident patterns concisely for \(level.displayName) level.")
                let prompt = "Incident digest: \(digest.compactSummary)"
                let reply = try await session.respond(to: prompt, options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 220)).content
                return IncidentPatternReport(
                    patternSummary: reply,
                    suspectedLayer: digest.dnsSlowCount > digest.flapCount ? "DNS / WAN" : "Local Link / Wi-Fi",
                    recommendedNextStep: digest.flapCount > 2 ? "Run Wi-Fi Scan & check channel/roam stability" : "Monitor or run Speed & RPM test"
                )
            }
            if let val = res.value { return val }
        }
        #endif
        return IncidentPatternReport(
            patternSummary: "Observed \(digest.flapCount) drops, \(digest.dnsSlowCount) slow DNS events, and \(digest.fixCount) fixes in \(windowLabel).",
            suspectedLayer: digest.dnsSlowCount > digest.flapCount ? "DNS / WAN" : "Local Link",
            recommendedNextStep: "Run Evaluate & Recommend or Speed & RPM to isolate congestion vs. link drops."
        )
    }

    public static func verifyDisruptiveFixPlan(
        verdict: Assessment,
        snapshot: HealthSnapshot,
        fix: CatalogFix
    ) async -> FixSafetyVerification {
        let needsCheck = (verdict.confidence != "high") || snapshot.resolver.isBenignExpectedOverlay
        guard needsCheck else {
            return FixSafetyVerification(proceed: true, riskNote: "High-confidence match.", saferAlternativeID: nil)
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let res = await AFMInferenceGate.shared.withLease(priority: .interactive, deadline: 10.0) {
                let session = LanguageModelSession(instructions: "You are a safety verifier. Assess whether applying \(fix.id) may disrupt active VPN/overlay or healthy connectivity.")
                let prompt = "Fix: \(fix.id) (\(fix.title)), overlay=\(snapshot.resolver.overlayName ?? "none"), transport=\(snapshot.transport.rawValue), confidence=\(verdict.confidence ?? "unknown")"
                let reply = try await session.respond(to: prompt, options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 160)).content
                return FixSafetyVerification(proceed: !snapshot.resolver.isBenignExpectedOverlay, riskNote: reply, saferAlternativeID: nil)
            }
            if let val = res.value { return val }
        }
        #endif
        return FixSafetyVerification(
            proceed: !snapshot.resolver.isBenignExpectedOverlay,
            riskNote: snapshot.resolver.isBenignExpectedOverlay ? "Expected overlay (\(snapshot.resolver.overlayName ?? "VPN")) is active; proceed with caution." : "Standard pre-flight check passed.",
            saferAlternativeID: nil
        )
    }

    public static func generateEscalationTicket(
        snapshot: HealthSnapshot,
        assessment: Assessment?,
        events: [String],
        style: EscalationStyle = .ispSupport
    ) async -> String {
        let digest = IncidentHistoryAggregator.aggregate(events: events, windowLabel: "recent")
        let rawSummary = """
        Style: \(style.rawValue)
        Transport: \(snapshot.transport.rawValue)
        Grade: \(snapshot.grade.label)
        Headline: \(snapshot.headline)
        Gateway RTT: \(snapshot.latencyMs.map { "\(Int($0.rounded())) ms" } ?? "N/A")
        DNS Latency: \(snapshot.effectiveDNSLatencyMs.map { "\(Int($0.rounded())) ms" } ?? "N/A")
        Assessment: \(assessment?.verdict ?? "N/A")
        History: \(digest.compactSummary)
        """
        let scrubbed = NetworkDossierReport.redactText(rawSummary, ssidToScrub: snapshot.wifi?.ssid)

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let res = await AFMInferenceGate.shared.withLease(priority: .interactive, deadline: 12.0) {
                let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
                let session = LanguageModelSession(model: model, instructions: "Format a concise, privacy-safe \(style.rawValue) incident ticket from the redacted telemetry below.")
                let reply = try await session.respond(to: scrubbed, options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 320)).content
                return NetworkDossierReport.redactText(reply, ssidToScrub: snapshot.wifi?.ssid)
            }
            if let val = res.value { return val }
        }
        #endif
        return scrubbed
    }

    public static func explainBeforeRunCommand(
        fix: CatalogFix,
        optionID: String?,
        level: ExperienceLevel = .intermediate
    ) -> PreFlightPreview {
        PreFlightPreview(
            whatItDoes: level == .beginner ? fix.summary : "\(fix.title): \(fix.summary)",
            disruptionRisk: fix.privilegeTier == .root ? "Requires administrator approval; may briefly reset network state." : "Low risk; safe user-space operation.",
            rollbackPlan: fix.revertCommand != nil ? "Automatic rollback captured in RevertStateStore." : "No persistent system state modified."
        )
    }

    public static func explainRoamDecision(plan: AutoNetworkPlan, level: ExperienceLevel = .intermediate) -> String {
        if level == .beginner {
            return plan.action == "connect"
                ? "Found a stronger Wi-Fi network (\(plan.targetSSID ?? "nearby")) that should give you a steadier connection."
                : "Your current Wi-Fi is already the best option available here."
        }
        return plan.explanation
    }

    #if canImport(FoundationModels) && !targetEnvironment(simulator)
    @available(macOS 27.0, *)
    public static func diagnoseNetworkScreenshot(
        image: CGImage,
        snapshot: HealthSnapshot,
        level: ExperienceLevel = .intermediate
    ) async -> String {
        let telemetry = "Transport=\(snapshot.transport.rawValue), Grade=\(snapshot.grade.label), Latency=\(snapshot.latencyMs.map { Int($0.rounded()) } ?? -1)ms"
        if SystemLanguageModel.default.isAvailable {
            let res = await AFMInferenceGate.shared.withLease(priority: .interactive, deadline: 15.0) {
                let session = LanguageModelSession(instructions: "Correlate the network screenshot with live Mac telemetry for \(level.displayName) level.")
                return try await session.respond(to: "Telemetry: \(telemetry). Describe any visible router/modem/captive-portal issue.", options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 240)).content
            }
            if let val = res.value { return val }
        }
        return "Screenshot analysis unavailable; live telemetry: \(telemetry)."
    }
    #endif
}
