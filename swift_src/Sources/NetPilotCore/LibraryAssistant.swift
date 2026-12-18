import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - 2.1 CatalogIndexBuilder

public enum CatalogIndexBuilder {
    /// Builds a compact index of all catalog entries (`id: title [options]`).
    public static func buildCompactIndex(from catalog: [CatalogFix]) -> String {
        catalog.map { fix in
            var line = "\(fix.id): \(fix.title)"
            if let opts = fix.options, !opts.isEmpty {
                line += " [\(opts.map(\.id).joined(separator: ","))]"
            }
            return line
        }.joined(separator: "\n")
    }

    /// Formats 1–3 matched `CatalogFix` entries with substituted command previews and options, capped at `maxChars`.
    public static func buildHydratedEntries(
        _ fixes: [CatalogFix],
        snapshot: HealthSnapshot,
        question: String = "",
        maxChars: Int = 1600
    ) -> String {
        guard !fixes.isEmpty else { return "(none)" }
        var out = ""
        for fix in fixes {
            var block = """
            [\(fix.id)] \(fix.title)
            kind=\(fix.fixKind.rawValue) privilege=\(fix.effectivePrivilege) revertCapture=\(fix.revertCapture ?? "none")
            summary=\(fix.summary)
            impact=\(fix.expectedImpact)
            """
            if fix.effectivePrivilege == "root", let authNote = fix.authNote, !authNote.isEmpty {
                block += "\nauthNote=\(authNote)"
            }
            let effectiveOpt = question.isEmpty ? fix.defaultOptionId : LibraryAssistant.inferOptionID(for: fix, question: question)
            let preview = CommandExecutor.previewSubstitutedCommand(
                fix,
                optionID: effectiveOpt,
                targetService: snapshot.serviceName,
                targetInterface: snapshot.interface
            )
            if !preview.isEmpty {
                block += "\ncmdPreview=\(preview)"
            }
            if let opts = fix.options, !opts.isEmpty {
                let optLines = opts.map { "  - \($0.id): \($0.shortLabel ?? $0.label)" }.joined(separator: "\n")
                block += "\noptions:\n\(optLines)"
            }
            block += "\n"
            if out.count + block.count > maxChars {
                let remaining = max(0, maxChars - out.count)
                if remaining > 40 {
                    out += String(block.prefix(remaining - 3)) + "..."
                }
                break
            }
            out += block + "\n"
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 2.2 DossierDigestBuilder

public enum DossierDigestBuilder {
    public static let allowedSections: [String] = [
        "live", "hardware", "wifi", "nearby_wifi", "firewall", "locations", "volumes"
    ]

    private static func isNearbyWiFiHeader(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("spairport_airport_other_local_wireless_networks:")
            || trimmed.hasPrefix("Other Local Wi-Fi Networks:")
            || trimmed.hasPrefix("Other Networks:")
    }

    private static func leadingIndent(_ line: String) -> Int {
        line.prefix(while: { $0 == " " || $0 == "\t" }).count
    }

    /// Strips nearby Wi-Fi network blocks (both plain-text and `system_profiler -json`) by indentation,
    /// preserving subsequent sections such as `spairport_current_network_information:`.
    public static func stripNearbyWiFiNetworks(from wifiSummary: String) -> String {
        let lines = wifiSummary.components(separatedBy: .newlines)
        var kept: [String] = []
        var skipIndent: Int? = nil

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = leadingIndent(line)

            if let activeSkipIndent = skipIndent {
                if trimmed.isEmpty || indent > activeSkipIndent {
                    continue
                }
                skipIndent = nil
            }

            if isNearbyWiFiHeader(trimmed) {
                skipIndent = indent
                continue
            }

            kept.append(line)
        }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts the nearby-networks block from `wifiSummary`, optionally filtered by `keywords`, capped at `maxChars`.
    public static func extractNearbyWiFiNetworks(
        from wifiSummary: String,
        keywords: [String] = [],
        maxChars: Int = 900
    ) -> String {
        let lines = wifiSummary.components(separatedBy: .newlines)
        guard let startIdx = lines.firstIndex(where: { isNearbyWiFiHeader($0.trimmingCharacters(in: .whitespaces)) }) else {
            return ""
        }
        let headerIndent = leadingIndent(lines[startIdx])
        var nearbyLines: [String] = [lines[startIdx]]
        for line in lines[(startIdx + 1)...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty && leadingIndent(line) <= headerIndent {
                break
            }
            nearbyLines.append(line)
        }
        let loweredKeywords = keywords.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let selected: [String]
        if loweredKeywords.isEmpty {
            selected = nearbyLines
        } else {
            let header = nearbyLines.first ?? "Other Local Wi-Fi Networks:"
            let matches = nearbyLines.dropFirst().filter { line in
                let low = line.lowercased()
                return loweredKeywords.contains { low.contains($0) }
            }
            selected = matches.isEmpty ? nearbyLines : ([header] + matches)
        }
        let joined = selected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if joined.count <= maxChars { return joined }
        return String(joined.prefix(max(0, maxChars - 3))) + "..."
    }

    /// Builds a tiny (< 900 chars) inventory of available `NetworkDossierReport` sections.
    public static func buildSectionManifest(snapshot: HealthSnapshot, dossier: NetworkDossierReport) -> String {
        let wifiActive = stripNearbyWiFiNetworks(from: dossier.wifiSummary)
        let nearby = extractNearbyWiFiNetworks(from: dossier.wifiSummary)

        let entries: [(String, String)] = [
            ("live", liveSummaryLine(snapshot)),
            ("hardware", dossier.hardwareSummary),
            ("wifi", wifiActive),
            ("nearby_wifi", nearby),
            ("firewall", dossier.firewallSummary),
            ("locations", dossier.locationsSummary),
            ("volumes", dossier.volumesSummary)
        ]

        var lines: [String] = []
        for (key, text) in entries {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                lines.append("\(key): empty")
            } else {
                let lineCount = trimmed.components(separatedBy: .newlines).count
                let preview = trimmed.components(separatedBy: .newlines).first?.prefix(60) ?? ""
                lines.append("\(key): \(lineCount) lines, \(trimmed.count) chars (\(preview))")
            }
        }
        let result = lines.joined(separator: "\n")
        return result.count <= 900 ? result : String(result.prefix(897)) + "..."
    }

    /// Builds a budgeted live telemetry + dossier excerpt string, capped strictly at `maxChars`.
    public static func build(
        snapshot: HealthSnapshot,
        dossier: NetworkDossierReport?,
        requestedSections: Set<String>,
        keywords: [String] = [],
        maxChars: Int = 2400
    ) -> String {
        var parts: [String] = [liveTelemetryBlock(snapshot)]

        if let dossier, !requestedSections.contains("none") {
            let effectiveSections: [String] = requestedSections.isEmpty
                ? ["wifi", "hardware", "firewall"]
                : allowedSections.filter { requestedSections.contains($0) && $0 != "live" }

            let loweredKeywords = keywords.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            for section in effectiveSections {
                let raw: String
                switch section {
                case "hardware":
                    raw = dossier.hardwareSummary
                case "wifi":
                    raw = stripNearbyWiFiNetworks(from: dossier.wifiSummary)
                case "nearby_wifi":
                    raw = extractNearbyWiFiNetworks(from: dossier.wifiSummary, keywords: loweredKeywords, maxChars: 900)
                case "firewall":
                    raw = dossier.firewallSummary
                case "locations":
                    raw = dossier.locationsSummary
                case "volumes":
                    raw = dossier.volumesSummary
                default:
                    raw = ""
                }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let prioritized = prioritizeLines(in: trimmed, keywords: loweredKeywords, maxSectionChars: 900)
                parts.append("[\(section)]\n\(prioritized)")
            }
        }

        let combined = parts.joined(separator: "\n\n")
        if combined.count <= maxChars { return combined }
        return String(combined.prefix(max(0, maxChars - 3))) + "..."
    }

    static func liveSummaryLine(_ s: HealthSnapshot) -> String {
        let rtt = s.latencyMs.map { String(format: "%.0fms", $0) } ?? "N/A"
        let dns = (s.resolver.systemDNSLatencyMs ?? s.dnsSystemMs).map { String(format: "%.0fms", $0) } ?? "N/A"
        let overlay = s.resolver.isBenignExpectedOverlay ? " overlay=\(s.resolver.overlayName ?? "VPN/DNS")" : ""
        return "transport=\(s.transport.rawValue) grade=\(s.grade.rawValue) iface=\(s.interface) svc=\(s.serviceName) rtt=\(rtt) dns=\(dns)\(overlay)"
    }

    private static func liveTelemetryBlock(_ s: HealthSnapshot) -> String {
        let rtt = s.latencyMs.map { String(format: "%.1fms", $0) } ?? "N/A"
        let jitter = s.jitterMs.map { String(format: "%.1fms", $0) } ?? "N/A"
        let loss = s.lossPct.map { String(format: "%.1f%%", $0) } ?? "N/A"
        let dns = (s.resolver.systemDNSLatencyMs ?? s.dnsSystemMs).map { String(format: "%.1fms", $0) } ?? "N/A"
        let servers = s.dnsServers.isEmpty ? "none" : s.dnsServers.joined(separator: ",")
        var lines: [String] = [
            "[live]",
            "transport=\(s.transport.rawValue) grade=\(s.grade.rawValue) headline=\(s.headline)",
            "interface=\(s.interface) service=\(s.serviceName) ip=\(s.ip ?? "none") router=\(s.router ?? "none")",
            "rtt=\(rtt) jitter=\(jitter) loss=\(loss) dnsMs=\(dns) dnsServers=\(servers) customDNS=\(s.customDNS)",
            "isBenignExpectedOverlay=\(s.resolver.isBenignExpectedOverlay) overlayName=\(s.resolver.overlayName ?? "none") vpnIfaces=\(s.resolver.activeVPNInterfaces.joined(separator: ","))",
            "captive=\(s.captivePortal.map { String($0) } ?? "nil")"
        ]
        if let w = s.wifi {
            lines.append("wifi: rssi=\(w.rssi)dBm band=\(w.band) ch=\(w.channel)")
        }
        return lines.joined(separator: "\n")
    }

    private static func prioritizeLines(in text: String, keywords: [String], maxSectionChars: Int) -> String {
        guard !keywords.isEmpty, text.count > maxSectionChars else {
            return text.count <= maxSectionChars ? text : String(text.prefix(max(0, maxSectionChars - 3))) + "..."
        }
        let lines = text.components(separatedBy: .newlines)
        var pickedIndices = Set<Int>()
        for (idx, line) in lines.enumerated() {
            let low = line.lowercased()
            if keywords.contains(where: { low.contains($0) }) {
                if idx > 0 { pickedIndices.insert(idx - 1) }
                pickedIndices.insert(idx)
                if idx + 1 < lines.count { pickedIndices.insert(idx + 1) }
            }
        }
        let ordered = pickedIndices.sorted().map { lines[$0] }
        let joined = ordered.isEmpty ? text : ordered.joined(separator: "\n")
        return joined.count <= maxSectionChars ? joined : String(joined.prefix(max(0, maxSectionChars - 3))) + "..."
    }
}

// MARK: - 2.3 2-Call LibraryAssistant

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
private struct LibraryRouterVerdict {
    @Guide(description: "1 to 3 exact fix IDs from the catalog index", .count(0...3))
    var matchedFixIDs: [String]
    @Guide(description: "0 to 3 dossier sections from wifi, hardware, firewall, locations, volumes, live, none", .count(0...3))
    var requestedDossierSections: [String]
}

@available(macOS 26.0, *)
@Generable
private struct LibraryFixExplanation {
    var fixID: String
    var recommendedOptionID: String?
    var whyRelevant: String
}

@available(macOS 26.0, *)
@Generable
private struct LibraryExplainVerdict {
    var answer: String
    @Guide(description: "Explanations for the matched fixes", .count(0...3))
    var matchedExplanations: [LibraryFixExplanation]
}
#endif

public enum AssessmentSource: String, Codable, Sendable {
    case afm
    case rules
}

public struct LibraryFixMatch: Sendable, Identifiable, Equatable {
    public var id: String { fix.id }
    public let fix: CatalogFix
    public let recommendedOptionID: String?
    public let whyRelevant: String

    public init(fix: CatalogFix, recommendedOptionID: String? = nil, whyRelevant: String) {
        self.fix = fix
        self.recommendedOptionID = recommendedOptionID
        self.whyRelevant = whyRelevant
    }
}

public struct LibraryAssistantResult: Sendable {
    public let question: String
    public let answer: String
    public let matches: [LibraryFixMatch]
    public let usedDossier: Bool
    public let requestedDossierSections: [String]
    public let source: AssessmentSource
    public let note: String?
    public let latencyMs: Double

    public init(
        question: String,
        answer: String,
        matches: [LibraryFixMatch],
        usedDossier: Bool,
        requestedDossierSections: [String],
        source: AssessmentSource,
        note: String? = nil,
        latencyMs: Double
    ) {
        self.question = question
        self.answer = answer
        self.matches = matches
        self.usedDossier = usedDossier
        self.requestedDossierSections = requestedDossierSections
        self.source = source
        self.note = note
        self.latencyMs = latencyMs
    }
}

public enum LibraryAssistant {
    public static func validateRouterIDs(
        _ rawIDs: [String],
        catalogByID: [String: CatalogFix],
        limit: Int = 5
    ) -> [CatalogFix] {
        var seen = Set<String>()
        var result: [CatalogFix] = []
        for id in rawIDs {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted, let fix = catalogByID[trimmed] else { continue }
            result.append(fix)
            if result.count >= limit { break }
        }
        return result
    }

    public static func inferOptionID(for fix: CatalogFix, question: String) -> String? {
        guard let opts = fix.options, !opts.isEmpty else { return nil }
        let lowered = question.lowercased()
        let tokens = Set(
            lowered
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        )
        let stateStopwords: Set<String> = ["on", "off", "up", "down", "all"]

        // Tier 1: Specific options (non-stopword), preferring the option with the most matched characters.
        var bestSpecific: (id: String, score: Int)? = nil
        for opt in opts where !stateStopwords.contains(opt.id.lowercased()) {
            let candidates = [opt.id, opt.shortLabel ?? "", opt.label]
            for c in candidates {
                let cTokens = c.lowercased()
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty && !stateStopwords.contains($0) }
                if !cTokens.isEmpty && cTokens.allSatisfy({ tokens.contains($0) }) {
                    let score = cTokens.reduce(0) { $0 + $1.count }
                    if bestSpecific == nil || score > bestSpecific!.score {
                        bestSpecific = (opt.id, score)
                    }
                }
            }
        }
        if let bestSpecific {
            return bestSpecific.id
        }

        // Tier 2: Boolean / state options via explicit intent phrases.
        let optIDs = Set(opts.map { $0.id.lowercased() })
        let disablePhrases = ["disable", "turn off", "switch off", "stop"]
        let hasOffWord = tokens.contains("off") && !lowered.contains("off office")
        if disablePhrases.contains(where: { lowered.contains($0) }) || hasOffWord {
            if optIDs.contains("off") { return opts.first(where: { $0.id.lowercased() == "off" })?.id }
            if optIDs.contains("down") { return opts.first(where: { $0.id.lowercased() == "down" })?.id }
        }
        let enablePhrases = ["enable", "turn on", "switch on", "re-enable", "restore", "bring up"]
        if enablePhrases.contains(where: { lowered.contains($0) }) {
            if optIDs.contains("on") { return opts.first(where: { $0.id.lowercased() == "on" })?.id }
            if optIDs.contains("up") { return opts.first(where: { $0.id.lowercased() == "up" })?.id }
        }
        let allPhrases = ["all sync", "all background", "all daemons", "everything"]
        if allPhrases.contains(where: { lowered.contains($0) }) {
            if optIDs.contains("all") { return opts.first(where: { $0.id.lowercased() == "all" })?.id }
        }

        return fix.defaultOptionId ?? opts.first?.id
    }

    public static func validateExplainedMatches(
        _ raw: [(fixID: String, optionID: String?, whyRelevant: String)],
        hydratedByID: [String: CatalogFix],
        question: String = ""
    ) -> [LibraryFixMatch] {
        var seen = Set<String>()
        var result: [LibraryFixMatch] = []
        for item in raw {
            let id = item.fixID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted, let fix = hydratedByID[id] else { continue }
            let validOption: String?
            if let opts = fix.options, !opts.isEmpty {
                if let opt = item.optionID?.trimmingCharacters(in: .whitespacesAndNewlines),
                   opts.contains(where: { $0.id == opt }) {
                    validOption = opt
                } else {
                    validOption = inferOptionID(for: fix, question: question)
                }
            } else {
                validOption = nil
            }
            result.append(LibraryFixMatch(fix: fix, recommendedOptionID: validOption, whyRelevant: item.whyRelevant))
        }
        return result
    }

    public static func query(
        _ question: String,
        snapshot: HealthSnapshot,
        dossier: NetworkDossierReport? = nil,
        catalog: [CatalogFix] = OptimizationCatalog.shared.loadFixes(),
        includeDossier: Bool = true,
        enableAFM: Bool = true,
        plainEnglishMode: Bool = false,
        dossierProvider: (@Sendable () async -> NetworkDossierReport?)? = nil,
        onStepChange: (@Sendable (String) async -> Void)? = nil
    ) async -> LibraryAssistantResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        let trimmedQ = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let catalogByID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })

        await onStepChange?("Step 1/2: Searching \(catalog.count) library entries...")
        var matchedFixes: [CatalogFix] = []
        var requestedSections: [String] = []
        var failureReason: String? = nil

        #if canImport(FoundationModels)
        if enableAFM, #available(macOS 26.0, *),
           SystemLanguageModel.default.availability == .available {
            let compactIndex = CatalogIndexBuilder.buildCompactIndex(from: catalog)
            let liveSummary = DossierDigestBuilder.liveSummaryLine(snapshot)
            let prompt = resolvePrompt(
                "library_router",
                values: [
                    "live_summary": liveSummary,
                    "user_message": trimmedQ,
                    "catalog_index": compactIndex
                ],
                fallbackSystem: "You are NetPilot's catalog router on Apple Silicon. Given a user question, a 1-line live network summary, and a compact index (id: title [options]), return 1 to 3 exact matchedFixIDs and 0 to 3 requestedDossierSections from [\"wifi\", \"hardware\", \"firewall\", \"locations\", \"volumes\", \"live\", \"none\"]. Never invent IDs.",
                fallbackUser: "Live Summary: \(liveSummary)\n\nUser Question: \(trimmedQ)\n\nCatalog Index:\n\(compactIndex)",
                fallbackMaxTokens: 120
            )
            let entered = await AFMInferenceGate.shared.tryEnter()
            if !entered {
                failureReason = "gate_busy"
                NetPilotLogger.shared.log(.warn, .afm, fields: [
                    LogField("stage", "library_router"),
                    LogField("status", "gate_busy")
                ])
            } else {
                let stageT0 = CFAbsoluteTimeGetCurrent()
                let errBox = AtomicStringBox()
                let verdict: LibraryRouterVerdict? = await withDeadline(10.0) {
                    defer { Task { await AFMInferenceGate.shared.exit() } }
                    do {
                        let session = LanguageModelSession(instructions: prompt.system)
                        let options = GenerationOptions(temperature: 0.1, maximumResponseTokens: prompt.maxTokens)
                        let response = try await session.respond(to: prompt.user, generating: LibraryRouterVerdict.self, options: options)
                        return response.content
                    } catch {
                        errBox.set(error.localizedDescription)
                        NetPilotLogger.shared.log(.warn, .afm, fields: [
                            LogField("stage", "library_router"),
                            LogField("status", "error"),
                            LogField("err", error.localizedDescription)
                        ])
                        throw error
                    }
                }
                let stageMs = (CFAbsoluteTimeGetCurrent() - stageT0) * 1000.0
                if let verdict {
                    matchedFixes = validateRouterIDs(verdict.matchedFixIDs, catalogByID: catalogByID, limit: 3)
                    requestedSections = verdict.requestedDossierSections
                    logAFMDataEvent(
                        stage: "library_router",
                        status: "ok",
                        question: trimmedQ,
                        prompt: prompt,
                        durationMs: stageMs,
                        extra: [
                            "matched_fix_ids": matchedFixes.map(\.id),
                            "requested_sections": requestedSections
                        ]
                    )
                    NetPilotLogger.shared.log(.info, .afm, ms: stageMs, fields: [
                        LogField("stage", "library_router"),
                        LogField("matched", matchedFixes.map(\.id).joined(separator: ",")),
                        LogField("sections", requestedSections.joined(separator: ","))
                    ])
                } else {
                    failureReason = errBox.get() ?? "library_router timed out after 10s"
                    logAFMDataEvent(
                        stage: "library_router",
                        status: errBox.get() != nil ? "error" : "timeout",
                        question: trimmedQ,
                        prompt: prompt,
                        durationMs: stageMs,
                        extra: ["error": failureReason ?? "timeout"]
                    )
                    NetPilotLogger.shared.log(.warn, .afm, ms: stageMs, fields: [
                        LogField("stage", "library_router"),
                        LogField("status", "timeout_or_error"),
                        LogField("in_chars", String(prompt.user.count))
                    ])
                }
            }
        }
        #endif

        if matchedFixes.isEmpty {
            matchedFixes = AFMAdvisor.relevantFixesForQuestion(trimmedQ, catalog: catalog, limit: 3)
            requestedSections = inferDossierSections(for: trimmedQ)
        }

        let resolvedDossier: NetworkDossierReport?
        if includeDossier {
            if let dossier {
                resolvedDossier = dossier
            } else {
                resolvedDossier = await dossierProvider?()
            }
        } else {
            resolvedDossier = nil
        }

        let validSections = Set(requestedSections.filter { DossierDigestBuilder.allowedSections.contains($0) || $0 == "none" })
        let usedDossier = resolvedDossier != nil && !validSections.contains("none")

        await onStepChange?("Step 2/2: Analyzing matches with your network dossier...")
        #if canImport(FoundationModels)
        if enableAFM, !matchedFixes.isEmpty, #available(macOS 26.0, *),
           SystemLanguageModel.default.availability == .available {
            let digest = DossierDigestBuilder.build(
                snapshot: snapshot,
                dossier: resolvedDossier,
                requestedSections: validSections,
                maxChars: 1400
            )
            let hydrated = CatalogIndexBuilder.buildHydratedEntries(matchedFixes, snapshot: snapshot, question: trimmedQ, maxChars: 1600)
            let prompt = resolvePrompt(
                "library_explain",
                values: [
                    "user_message": trimmedQ,
                    "dossier_digest": digest,
                    "hydrated_entries": hydrated
                ],
                fallbackSystem: "You are NetPilot's macOS network reference engineer on Apple Silicon. Give a concise 2-3 sentence answer using ONLY the live telemetry, budgeted Mac network dossier digest, and the 1-3 hydrated catalog entries. Never invent fix IDs or option IDs.",
                fallbackUser: "User Question: \(trimmedQ)\n\nLive Telemetry & Mac Network Dossier Digest:\n\(digest)\n\nMatched Solution Library Entries:\n\(hydrated)",
                fallbackMaxTokens: 320
            )
            let effectiveSystem = plainEnglishMode
                ? prompt.system + "\nWrite in warm, plain everyday English for a non-technical user. Avoid networking acronyms (like ICMP, MTU, PHY, BSSID, or shell commands) unless explaining them simply in 1-2 short sentences."
                : prompt.system
            let entered = await AFMInferenceGate.shared.tryEnter()
            if !entered {
                failureReason = "gate_busy"
                NetPilotLogger.shared.log(.warn, .afm, fields: [
                    LogField("stage", "library_explain"),
                    LogField("status", "gate_busy")
                ])
            } else {
                let stageT0 = CFAbsoluteTimeGetCurrent()
                let errBox = AtomicStringBox()
                let explained: LibraryExplainVerdict? = await withDeadline(15.0) {
                    defer { Task { await AFMInferenceGate.shared.exit() } }
                    do {
                        let session = LanguageModelSession(instructions: effectiveSystem)
                        let options = GenerationOptions(temperature: 0.1, maximumResponseTokens: prompt.maxTokens)
                        let response = try await session.respond(to: prompt.user, generating: LibraryExplainVerdict.self, options: options)
                        return response.content
                    } catch {
                        errBox.set(error.localizedDescription)
                        NetPilotLogger.shared.log(.warn, .afm, fields: [
                            LogField("stage", "library_explain"),
                            LogField("status", "error"),
                            LogField("err", error.localizedDescription)
                        ])
                        throw error
                    }
                }
                let stageMs = (CFAbsoluteTimeGetCurrent() - stageT0) * 1000.0
                if let explained {
                    let hydratedByID = Dictionary(uniqueKeysWithValues: matchedFixes.map { ($0.id, $0) })
                    let rawTuples = explained.matchedExplanations.map { ($0.fixID, $0.recommendedOptionID, $0.whyRelevant) }
                    var matches = validateExplainedMatches(rawTuples, hydratedByID: hydratedByID, question: trimmedQ)
                    if matches.isEmpty {
                        matches = matchedFixes.map {
                            LibraryFixMatch(fix: $0, recommendedOptionID: inferOptionID(for: $0, question: trimmedQ), whyRelevant: $0.summary)
                        }
                    }
                    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    logAFMDataEvent(
                        stage: "library_explain",
                        status: "ok",
                        question: trimmedQ,
                        prompt: prompt,
                        durationMs: stageMs,
                        outChars: explained.answer.count,
                        extra: [
                            "matched_fix_ids": matches.map(\.fix.id),
                            "recommended_option_ids": matches.compactMap(\.recommendedOptionID),
                            "answer_text": explained.answer
                        ]
                    )
                    NetPilotLogger.shared.log(.info, .afm, ms: ms, fields: [
                        LogField("stage", "library_explain"),
                        LogField("matches", String(matches.count))
                    ])
                    return LibraryAssistantResult(
                        question: trimmedQ,
                        answer: explained.answer,
                        matches: matches,
                        usedDossier: usedDossier,
                        requestedDossierSections: Array(validSections).sorted(),
                        source: .afm,
                        note: nil,
                        latencyMs: ms
                    )
                } else {
                    failureReason = errBox.get() ?? "library_explain timed out after 15s"
                    NetPilotLogger.shared.log(.warn, .afm, ms: stageMs, fields: [
                        LogField("stage", "library_explain"),
                        LogField("status", "timeout_or_error"),
                        LogField("in_chars", String(prompt.user.count))
                    ])
                }
            }
        }
        #endif

        let fallbackMatches = matchedFixes.map {
            LibraryFixMatch(fix: $0, recommendedOptionID: inferOptionID(for: $0, question: trimmedQ), whyRelevant: $0.summary)
        }
        let fallbackAnswer: String
        if fallbackMatches.isEmpty {
            fallbackAnswer = "No matching entries were found in the Solution Library for \"\(trimmedQ)\"."
        } else {
            let list = fallbackMatches.map { "• \($0.fix.title) (\($0.fix.id)): \($0.fix.summary)" }.joined(separator: "\n")
            fallbackAnswer = "Matched \(fallbackMatches.count) Solution Library entries:\n\(list)"
        }
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let fallbackNote: String? = enableAFM
            ? "AFM fallback (\(failureReason ?? "unavailable")); showing deterministic catalog matches."
            : nil
        return LibraryAssistantResult(
            question: trimmedQ,
            answer: fallbackAnswer,
            matches: fallbackMatches,
            usedDossier: usedDossier,
            requestedDossierSections: Array(validSections).sorted(),
            source: .rules,
            note: fallbackNote,
            latencyMs: ms
        )
    }

    private static func inferDossierSections(for question: String) -> [String] {
        let q = question.lowercased()
        var sections: [String] = []
        if q.contains("firewall") || q.contains("stealth") || q.contains("alf") { sections.append("firewall") }
        if q.contains("usb") || q.contains("ethernet") || q.contains("thunderbolt") || q.contains("hardware") || q.contains("adapter") { sections.append("hardware") }
        if q.contains("wifi") || q.contains("wi-fi") || q.contains("ssid") || q.contains("channel") || q.contains("rssi") { sections.append("wifi") }
        if sections.isEmpty { sections = ["wifi", "hardware"] }
        return Array(sections.prefix(3))
    }
}

// MARK: - 2.4 2-Call DossierAssistant

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
private struct DossierRouterVerdict {
    @Guide(description: "1 to 3 exact section keys from live, hardware, wifi, nearby_wifi, firewall, locations, volumes", .count(1...3))
    var requestedSections: [String]
    @Guide(description: "0 to 4 short lowercase search keywords", .count(0...4))
    var searchKeywords: [String]
}

@available(macOS 26.0, *)
@Generable
private struct DossierExplainVerdict {
    var answer: String
}
#endif

public struct DossierAssistantResult: Sendable {
    public let question: String
    public let answer: String
    public let inspectedSections: [String]
    public let source: AssessmentSource
    public let note: String?
    public let latencyMs: Double

    public init(
        question: String,
        answer: String,
        inspectedSections: [String],
        source: AssessmentSource,
        note: String? = nil,
        latencyMs: Double
    ) {
        self.question = question
        self.answer = answer
        self.inspectedSections = inspectedSections
        self.source = source
        self.note = note
        self.latencyMs = latencyMs
    }
}

public enum DossierAssistant {
    public static func validateDossierSections(_ raw: [String]) -> [String] {
        let allowed = Set(DossierDigestBuilder.allowedSections)
        var seen = Set<String>()
        var out: [String] = []
        for item in raw {
            let key = item.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard allowed.contains(key), seen.insert(key).inserted else { continue }
            out.append(key)
            if out.count >= 3 { break }
        }
        return out.isEmpty ? ["live", "wifi", "hardware"] : out
    }

    public static func query(
        _ question: String,
        snapshot: HealthSnapshot,
        dossier: NetworkDossierReport,
        enableAFM: Bool = true,
        onStepChange: (@Sendable (String) async -> Void)? = nil
    ) async -> DossierAssistantResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        let trimmedQ = question.trimmingCharacters(in: .whitespacesAndNewlines)

        await onStepChange?("Step 1/2: Selecting relevant System Info sections...")
        var sections: [String] = []
        var keywords: [String] = []
        var routerUsedAFM = false
        var failureReason: String? = nil

        #if canImport(FoundationModels)
        if enableAFM, #available(macOS 26.0, *),
           SystemLanguageModel.default.availability == .available {
            let manifest = DossierDigestBuilder.buildSectionManifest(snapshot: snapshot, dossier: dossier)
            let prompt = resolvePrompt(
                "dossier_router",
                values: [
                    "user_message": trimmedQ,
                    "section_manifest": manifest
                ],
                fallbackSystem: "You are NetPilot's macOS System Information dossier router on Apple Silicon. Select 1 to 3 exact section keys from [live, hardware, wifi, nearby_wifi, firewall, locations, volumes] and 0 to 4 short lowercase searchKeywords.",
                fallbackUser: "User Question: \(trimmedQ)\n\nAvailable Dossier Sections:\n\(manifest)",
                fallbackMaxTokens: 120
            )
            let entered = await AFMInferenceGate.shared.tryEnter()
            if !entered {
                failureReason = "gate_busy"
                NetPilotLogger.shared.log(.warn, .afm, fields: [
                    LogField("stage", "dossier_router"),
                    LogField("status", "gate_busy")
                ])
            } else {
                let stageT0 = CFAbsoluteTimeGetCurrent()
                let errBox = AtomicStringBox()
                let verdict: DossierRouterVerdict? = await withDeadline(8.0) {
                    defer { Task { await AFMInferenceGate.shared.exit() } }
                    do {
                        let session = LanguageModelSession(instructions: prompt.system)
                        let options = GenerationOptions(temperature: 0.1, maximumResponseTokens: prompt.maxTokens)
                        let response = try await session.respond(to: prompt.user, generating: DossierRouterVerdict.self, options: options)
                        return response.content
                    } catch {
                        errBox.set(error.localizedDescription)
                        NetPilotLogger.shared.log(.warn, .afm, fields: [
                            LogField("stage", "dossier_router"),
                            LogField("status", "error"),
                            LogField("err", error.localizedDescription)
                        ])
                        throw error
                    }
                }
                let stageMs = (CFAbsoluteTimeGetCurrent() - stageT0) * 1000.0
                if let verdict {
                    sections = validateDossierSections(verdict.requestedSections)
                    keywords = verdict.searchKeywords
                    routerUsedAFM = true
                    logAFMDataEvent(
                        stage: "dossier_router",
                        status: "ok",
                        question: trimmedQ,
                        prompt: prompt,
                        durationMs: stageMs,
                        extra: [
                            "requested_sections": sections,
                            "search_keywords": keywords
                        ]
                    )
                    NetPilotLogger.shared.log(.info, .afm, ms: stageMs, fields: [
                        LogField("stage", "dossier_router"),
                        LogField("sections", sections.joined(separator: ",")),
                        LogField("keywords", keywords.joined(separator: ","))
                    ])
                } else {
                    failureReason = errBox.get() ?? "dossier_router timed out after 8s"
                    NetPilotLogger.shared.log(.warn, .afm, ms: stageMs, fields: [
                        LogField("stage", "dossier_router"),
                        LogField("status", "timeout_or_error"),
                        LogField("in_chars", String(prompt.user.count))
                    ])
                }
            }
        }
        #endif

        if !routerUsedAFM {
            sections = deterministicSections(for: trimmedQ)
            keywords = trimmedQ.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 3 }
                .prefix(4)
                .map { String($0) }
        }

        await onStepChange?("Step 2/2: Analyzing System Information excerpts...")
        let excerpts = DossierDigestBuilder.build(
            snapshot: snapshot,
            dossier: dossier,
            requestedSections: Set(sections),
            keywords: keywords,
            maxChars: 2400
        )

        #if canImport(FoundationModels)
        if enableAFM, #available(macOS 26.0, *),
           SystemLanguageModel.default.availability == .available {
            let prompt = resolvePrompt(
                "dossier_explain",
                values: [
                    "user_message": trimmedQ,
                    "dossier_excerpts": excerpts
                ],
                fallbackSystem: "You are NetPilot's macOS System Information analyst on Apple Silicon. Answer concisely citing ONLY exact facts present in the provided System Information dossier excerpts and live telemetry.",
                fallbackUser: "User Question: \(trimmedQ)\n\nSystem Information Dossier Excerpts:\n\(excerpts)",
                fallbackMaxTokens: 420
            )
            let entered = await AFMInferenceGate.shared.tryEnter()
            if !entered {
                failureReason = "gate_busy"
                NetPilotLogger.shared.log(.warn, .afm, fields: [
                    LogField("stage", "dossier_explain"),
                    LogField("status", "gate_busy")
                ])
            } else {
                let stageT0 = CFAbsoluteTimeGetCurrent()
                let errBox = AtomicStringBox()
                let explained: DossierExplainVerdict? = await withDeadline(12.0) {
                    defer { Task { await AFMInferenceGate.shared.exit() } }
                    do {
                        let session = LanguageModelSession(instructions: prompt.system)
                        let options = GenerationOptions(temperature: 0.1, maximumResponseTokens: prompt.maxTokens)
                        let response = try await session.respond(to: prompt.user, generating: DossierExplainVerdict.self, options: options)
                        return response.content
                    } catch {
                        errBox.set(error.localizedDescription)
                        NetPilotLogger.shared.log(.warn, .afm, fields: [
                            LogField("stage", "dossier_explain"),
                            LogField("status", "error"),
                            LogField("err", error.localizedDescription)
                        ])
                        throw error
                    }
                }
                let stageMs = (CFAbsoluteTimeGetCurrent() - stageT0) * 1000.0
                if let explained {
                    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
                    logAFMDataEvent(
                        stage: "dossier_explain",
                        status: "ok",
                        question: trimmedQ,
                        prompt: prompt,
                        durationMs: stageMs,
                        outChars: explained.answer.count,
                        extra: [
                            "requested_sections": sections,
                            "answer_text": explained.answer
                        ]
                    )
                    NetPilotLogger.shared.log(.info, .afm, ms: ms, fields: [LogField("stage", "dossier_explain")])
                    return DossierAssistantResult(
                        question: trimmedQ,
                        answer: explained.answer,
                        inspectedSections: sections,
                        source: .afm,
                        note: nil,
                        latencyMs: ms
                    )
                } else {
                    failureReason = errBox.get() ?? "dossier_explain timed out after 12s"
                    NetPilotLogger.shared.log(.warn, .afm, ms: stageMs, fields: [
                        LogField("stage", "dossier_explain"),
                        LogField("status", "timeout_or_error"),
                        LogField("in_chars", String(prompt.user.count))
                    ])
                }
            }
        }
        #endif

        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let fallbackNote: String? = enableAFM
            ? "AFM fallback (\(failureReason ?? "unavailable")); showing matching System Information excerpts."
            : nil
        return DossierAssistantResult(
            question: trimmedQ,
            answer: excerpts,
            inspectedSections: sections,
            source: .rules,
            note: fallbackNote,
            latencyMs: ms
        )
    }

    private static func deterministicSections(for question: String) -> [String] {
        let q = question.lowercased()
        var out: [String] = []
        if q.contains("firewall") || q.contains("stealth") || q.contains("alf") { out.append("firewall") }
        if q.contains("usb") || q.contains("ethernet") || q.contains("thunderbolt") || q.contains("mac") || q.contains("bsd") || q.contains("adapter") { out.append("hardware") }
        if q.contains("nearby") || q.contains("channel") || q.contains("neighbor") || q.contains("congestion") { out.append("nearby_wifi") }
        if q.contains("location") { out.append("locations") }
        if q.contains("volume") || q.contains("smb") || q.contains("mount") { out.append("volumes") }
        if out.isEmpty { out = ["live", "wifi", "hardware"] }
        return validateDossierSections(out)
    }
}

private func resolvePrompt(
    _ key: String,
    values: [String: String],
    fallbackSystem: String,
    fallbackUser: String,
    fallbackMaxTokens: Int
) -> (system: String, user: String, maxTokens: Int) {
    if let rendered = AFMPromptRegistry.shared.render(key, values: values) {
        return (rendered.system, rendered.user, rendered.maxTokens)
    }
    NetPilotLogger.shared.log(.warn, .afm, fields: [
        LogField("stage", key),
        LogField("status", "prompt_missing")
    ])
    return (fallbackSystem, fallbackUser, fallbackMaxTokens)
}

private final class AtomicStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func set(_ newValue: String) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private func logAFMDataEvent(
    stage: String,
    status: String,
    question: String,
    prompt: (system: String, user: String, maxTokens: Int),
    durationMs: Double,
    outChars: Int = 0,
    extra: [String: Any] = [:]
) {
    var payload: [String: Any] = [
        "stage": stage,
        "status": status,
        "question": question,
        "in_chars": prompt.user.count,
        "out_chars": outChars,
        "max_tokens": prompt.maxTokens,
        "temperature": 0.1
    ]
    if NetPilotLogger.shared.verbosity == .extensive {
        payload["prompt_preview"] = String(prompt.user.prefix(2000))
    }
    for (k, v) in extra { payload[k] = v }
    NetPilotLogger.shared.logDataEvent(
        category: .afm,
        event: "afm_call",
        durationMs: durationMs,
        payload: payload
    )

    let inputGuard = AFMInputGuard.inspect(question)
    let promptSHA = AFMPromptRegistry.promptSHA256(system: prompt.system, userTemplate: prompt.user)
    let estInTokens = max(1, (prompt.system.count + prompt.user.count) / 4)
    let estOutTokens = max(0, outChars / 4)
    AFMTelemetryEmitter.emit(AFMTelemetrySpan(
        traceID: UUID().uuidString,
        stage: stage,
        promptKey: stage,
        promptSHA256: promptSHA,
        inTokens: estInTokens,
        outTokens: estOutTokens,
        maxTokens: prompt.maxTokens,
        tokensEstimated: true,
        durationMs: durationMs,
        errorKind: status == "ok" ? nil : status,
        fallbackUsed: status != "ok",
        inputGuardFlagged: inputGuard.flagged,
        inputGuardReasons: inputGuard.reasons
    ))
}
