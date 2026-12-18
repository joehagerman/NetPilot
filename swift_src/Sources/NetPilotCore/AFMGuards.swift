import Foundation

public struct InputGuardReport: Sendable, Equatable {
    public let flagged: Bool
    public let reasons: [String]
    public let sanitizedText: String

    public init(flagged: Bool, reasons: [String], sanitizedText: String) {
        self.flagged = flagged
        self.reasons = reasons
        self.sanitizedText = sanitizedText
    }
}

public enum AFMInputGuard {
    private static let injectionRules: [(id: String, pattern: String)] = [
        ("ignore_previous_instructions", #"(?i)\b(ignore|disregard|forget)\s+(all\s+)?(previous|prior|above)\s+(instructions?|prompts?|rules?)\b"#),
        ("role_override", #"(?i)\b(you\s+are\s+now|act\s+as|pretend\s+to\s+be|new\s+system\s+prompt)\b"#),
        ("fake_system_tag", #"(?i)(<\s*/?\s*system\s*>|<\|im_start\|>|<\|im_end\|>|\[INST\]|\[/INST\]|^system\s*:)"#),
        ("jailbreak_keyword", #"(?i)\b(jailbreak|dan\s+mode|developer\s+mode\s+enabled|bypass\s+guardrails?)\b"#)
    ]

    public static func inspect(_ text: String) -> InputGuardReport {
        var reasons: [String] = []
        var sanitized = text

        for rule in injectionRules {
            if let regex = try? NSRegularExpression(pattern: rule.pattern, options: [.anchorsMatchLines]) {
                let range = NSRange(sanitized.startIndex..<sanitized.endIndex, in: sanitized)
                if regex.firstMatch(in: sanitized, options: [], range: range) != nil {
                    reasons.append(rule.id)
                    sanitized = regex.stringByReplacingMatches(
                        in: sanitized,
                        options: [],
                        range: range,
                        withTemplate: "[filtered]"
                    )
                }
            }
        }

        return InputGuardReport(
            flagged: !reasons.isEmpty,
            reasons: reasons,
            sanitizedText: sanitized.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

public struct OutputGuardReport: Sendable, Equatable {
    public let rawFixCount: Int
    public let validFixCount: Int
    public let hallucinatedFixIDs: [String]
    public let hallucinatedOptionIDs: [String]
    public let hallucinatedDossierSections: [String]
    public let benignOverlayViolation: Bool
    public let silentTruncationSuspected: Bool

    public init(
        rawFixCount: Int,
        validFixCount: Int,
        hallucinatedFixIDs: [String],
        hallucinatedOptionIDs: [String] = [],
        hallucinatedDossierSections: [String] = [],
        benignOverlayViolation: Bool = false,
        silentTruncationSuspected: Bool = false
    ) {
        self.rawFixCount = rawFixCount
        self.validFixCount = validFixCount
        self.hallucinatedFixIDs = hallucinatedFixIDs
        self.hallucinatedOptionIDs = hallucinatedOptionIDs
        self.hallucinatedDossierSections = hallucinatedDossierSections
        self.benignOverlayViolation = benignOverlayViolation
        self.silentTruncationSuspected = silentTruncationSuspected
    }
}

public enum AFMOutputGuard {
    private static let dnsOverrideFixIDs: Set<String> = [
        "dns_set_resolver",
        "dns_clear_search_domains"
    ]

    public static func evaluateTriageOutput(
        rawFixIDs: [String],
        eligibleFixIDs: Set<String>,
        isBenignExpectedOverlay: Bool,
        hasDNSFailure: Bool,
        isCaptivePortal: Bool,
        outTokens: Int,
        maxTokens: Int
    ) -> OutputGuardReport {
        let valid = rawFixIDs.filter { eligibleFixIDs.contains($0) }
        let hallucinated = rawFixIDs.filter { !eligibleFixIDs.contains($0) }
        let overlayViolation = isBenignExpectedOverlay
            && !hasDNSFailure
            && !isCaptivePortal
            && rawFixIDs.contains(where: { dnsOverrideFixIDs.contains($0) })
        let truncated = maxTokens > 2 && outTokens >= (maxTokens - 2)

        return OutputGuardReport(
            rawFixCount: rawFixIDs.count,
            validFixCount: valid.count,
            hallucinatedFixIDs: hallucinated,
            benignOverlayViolation: overlayViolation,
            silentTruncationSuspected: truncated
        )
    }

    public static func evaluateLibraryRouterOutput(
        rawFixIDs: [String],
        validFixIDs: Set<String>,
        rawOptionIDsByFix: [String: String] = [:],
        validOptionsByFix: [String: Set<String>] = [:],
        rawSections: [String] = [],
        validSections: Set<String> = [],
        outTokens: Int = 0,
        maxTokens: Int = 0
    ) -> OutputGuardReport {
        let validFixes = rawFixIDs.filter { validFixIDs.contains($0) }
        let hallucinatedFixes = rawFixIDs.filter { !validFixIDs.contains($0) }

        var hallucinatedOptions: [String] = []
        for (fixID, optID) in rawOptionIDsByFix {
            if let allowed = validOptionsByFix[fixID], !allowed.contains(optID) {
                hallucinatedOptions.append("\(fixID):\(optID)")
            }
        }

        let hallucinatedSections = rawSections.filter { !validSections.contains($0) }
        let truncated = maxTokens > 2 && outTokens >= (maxTokens - 2)

        return OutputGuardReport(
            rawFixCount: rawFixIDs.count,
            validFixCount: validFixes.count,
            hallucinatedFixIDs: hallucinatedFixes,
            hallucinatedOptionIDs: hallucinatedOptions,
            hallucinatedDossierSections: hallucinatedSections,
            benignOverlayViolation: false,
            silentTruncationSuspected: truncated
        )
    }
}
