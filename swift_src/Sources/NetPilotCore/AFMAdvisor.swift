import Foundation
import FoundationModels

@Generable
struct AFMRankedFix {
    @Guide(description: "Fix id copied exactly from the CANDIDATE FIXES list")
    var fixID: String
    @Guide(description: "One plain-English sentence tied to a measured number explaining why this helps")
    var why: String
}

@Generable
struct AFMAssessment {
    @Guide(description: "At most two short plain-English sentences: overall verdict, then the biggest bottleneck and whether it is fixable on this Mac")
    var verdict: String
    @Guide(description: "Candidate fixes that would help, most impactful first. Empty if none would help.", .maximumCount(4))
    var fixes: [AFMRankedFix]
}

public struct RankedFix: Codable, Sendable, Identifiable {
    public var id: String { fix.id }
    public var fix: NetFix
    public var why: String
}

public struct Assessment: Codable, Sendable {
    public enum Source: String, Codable, Sendable { case afm = "Apple Foundation Model", rules = "Built-in rules" }
    public var verdict: String
    public var fixes: [RankedFix]
    public var source: Source
    public var latencyMs: Double
    public var note: String?
}

/// On-device Apple Foundation Model advisor. Rules decide what's safe; AFM ranks and explains.
public enum AFMAdvisor {

    public static var availability: String {
        switch SystemLanguageModel.default.availability {
        case .available: return "Ready on Neural Engine"
        case .unavailable(let reason): return "Unavailable (\(reason))"
        }
    }

    public static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    /// Loads the model ahead of time so the first assessment is faster.
    public static func prewarm() {
        guard isAvailable else { return }
        LanguageModelSession(instructions: GeminiAFMPlaybook.assessInstructions).prewarm()
    }

    public static func assess(_ s: HealthSnapshot) async -> Assessment {
        let candidates = FixCatalog.candidates(for: s)
        let start = CFAbsoluteTimeGetCurrent()
        let rules = rulesAssessment(s, candidates)

        guard isAvailable else {
            var r = rules; r.note = "AFM \(availability.lowercased()); using built-in rules."
            return r
        }

        let prompt = GeminiAFMPlaybook.telemetry(s, candidates: candidates)
        let result = await withDeadline(20) { () -> AFMAssessment in
            let session = LanguageModelSession(instructions: GeminiAFMPlaybook.assessInstructions)
            return try await session.respond(to: prompt, generating: AFMAssessment.self,
                                             options: GenerationOptions(temperature: 0.2)).content
        }
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000

        guard let result else {
            var r = rules; r.note = "AFM didn't answer in time; using built-in rules."
            return r
        }

        // Keep only ids that are real candidates; append any it skipped so nothing safe is hidden.
        var ranked: [RankedFix] = []
        for f in result.fixes {
            if let fix = candidates.first(where: { $0.id == f.fixID }), !ranked.contains(where: { $0.id == fix.id }) {
                ranked.append(RankedFix(fix: fix, why: f.why))
            }
        }
        for fix in candidates where !ranked.contains(where: { $0.id == fix.id }) {
            ranked.append(RankedFix(fix: fix, why: fix.expected))
        }
        LogCenter.shared.log(.neural, "AFM assessment in \(Int(elapsed)) ms")
        return Assessment(verdict: result.verdict.trimmingCharacters(in: .whitespacesAndNewlines),
                          fixes: ranked, source: .afm, latencyMs: elapsed, note: nil)
    }

    public static func impact(of fix: NetFix, before: HealthSnapshot, after: HealthSnapshot) async -> String {
        let deltas = MetricDelta.compare(before, after).filter { $0.before != nil || $0.after != nil }
        let fallback = deterministicImpact(deltas, grade: after.grade)
        guard isAvailable else { return fallback }
        let prompt = "Fix applied: \(fix.title)\nGrade: \(before.grade.label) → \(after.grade.label)\n" +
            deltas.map { "\($0.name): \($0.formatted)" }.joined(separator: "\n")
        let text = await withDeadline(12) { () -> String in
            let session = LanguageModelSession(instructions: GeminiAFMPlaybook.impactInstructions)
            return try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2)).content
        }
        return text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? fallback
    }

    // MARK: - Rules fallback

    static func rulesAssessment(_ s: HealthSnapshot, _ candidates: [NetFix]) -> Assessment {
        var verdict = s.grade.label + ". " + s.headline
        if s.isHighLatencyLink { verdict += " The delay comes from the satellite link itself, not this Mac." }
        return Assessment(verdict: verdict,
                          fixes: candidates.map { RankedFix(fix: $0, why: $0.expected) },
                          source: .rules, latencyMs: 0, note: nil)
    }

    static func deterministicImpact(_ deltas: [MetricDelta], grade: HealthGrade) -> String {
        let better = deltas.filter { $0.improved == true }.map { "\($0.name) \($0.formatted)" }
        let worse = deltas.filter { $0.improved == false }.map { "\($0.name) \($0.formatted)" }
        if better.isEmpty && worse.isEmpty { return "No measurable change; connection is \(grade.shortLabel.lowercased())." }
        var parts: [String] = []
        if !better.isEmpty { parts.append("Improved: " + better.joined(separator: ", ")) }
        if !worse.isEmpty { parts.append("Worse: " + worse.joined(separator: ", ")) }
        return parts.joined(separator: ". ") + "."
    }
}
