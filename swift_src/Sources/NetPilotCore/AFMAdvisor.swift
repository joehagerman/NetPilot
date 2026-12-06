import Foundation
import FoundationModels

public struct RankedFix: Codable, Sendable, Identifiable {
    public var id: String { fix.id }
    public var fix: CatalogFix
    public var why: String
    public var recommendedOptionID: String?

    public init(fix: CatalogFix, why: String, recommendedOptionID: String? = nil) {
        self.fix = fix
        self.why = why
        self.recommendedOptionID = recommendedOptionID
    }
}

public struct Assessment: Codable, Sendable {
    public enum Source: String, Codable, Sendable {
        case afm = "Apple Foundation Model"
        case rules = "Built-in rules"
    }
    public var verdict: String
    public var evidencePoints: [String]
    public var confidence: String?
    public var fixes: [RankedFix]
    public var source: Source
    public var latencyMs: Double
    public var note: String?

    public init(
        verdict: String,
        evidencePoints: [String] = [],
        confidence: String? = nil,
        fixes: [RankedFix],
        source: Source,
        latencyMs: Double,
        note: String? = nil
    ) {
        self.verdict = verdict
        self.evidencePoints = evidencePoints
        self.confidence = confidence
        self.fixes = fixes
        self.source = source
        self.latencyMs = latencyMs
        self.note = note
    }
}

/// On-device Apple Foundation Model advisor for interactive Q&A (completely decoupled from active Wi-Fi scanning).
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

    /// Checks whether `keyword` appears as a standalone word/token inside `lowercasedQuestion` (`\b...\b`),
    /// preventing collisions like `"packet"` matching `"pac"` or `"skip"` matching `"ip"`.
    private static func containsWordBoundary(_ lowercasedQuestion: String, keyword: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: keyword.lowercased())
        let pattern = #"(?<![a-z0-9])"# + escaped + #"(?![a-z0-9])"#
        return lowercasedQuestion.range(of: pattern, options: .regularExpression) != nil
    }

    /// Selects relevant actionable fixes for a user's natural-language question without truncating the catalog alphabetically.
    public static func relevantFixesForQuestion(
        _ question: String,
        catalog: [CatalogFix],
        sessionEligible: [CatalogFix] = [],
        limit: Int = 14
    ) -> [CatalogFix] {
        let actionable = catalog.filter { $0.fixKind != .diagnostic }
        let q = question.lowercased()

        let categoryKeywords: [(FixCategory, [String])] = [
            (.dns, ["dns", "domain", "domains", "lookup", "lookups", "resolve", "resolver", "cloudflare", "1.1.1.1", "tailscale", "magicdns", "hosts"]),
            (.wifi, ["wifi", "wi-fi", "signal", "rssi", "dbm", "channel", "5 ghz", "6 ghz", "2.4", "roam", "roaming", "awdl", "airdrop", "jitter"]),
            (.captive, ["captive", "portal", "hotel", "airport", "airline", "login", "sign in", "sign-in"]),
            (.proxy, ["proxy", "proxies", "pac", "wpad", "socks", "socks5", "mitm", "charles", "fiddler"]),
            (.routing, ["ipv6", "route", "routes", "routing", "gateway", "arp", "ndp", "stalls", "stall"]),
            (.tcp, ["mtu", "blackhole", "tls", "https", "window", "satellite", "sysctl", "ecn", "tcp", "packet", "packets"]),
            (.dhcp, ["dhcp", "ip", "169.254", "lease", "bootp"]),
            (.bandwidth, ["slow", "upload", "icloud", "sync", "cloudd", "bandwidth", "hotspot", "bufferbloat"]),
            (.vpn, ["vpn", "utun", "tunnel", "split", "warp", "wireguard"]),
            (.printers, ["print", "printer", "printers", "cups", "airprint", "smb"]),
            (.interface, ["ethernet", "dock", "priority", "order", "duplex"]),
            (.location, ["location"]),
        ]

        var matchedCategories = Set<FixCategory>()
        for (cat, words) in categoryKeywords where words.contains(where: { containsWordBoundary(q, keyword: $0) }) {
            matchedCategories.insert(cat)
        }

        var chosen: [CatalogFix] = []
        var seen = Set<String>()
        for f in sessionEligible where seen.insert(f.id).inserted {
            chosen.append(f)
        }

        let candidates = actionable.sorted { $0.deterministicPriority > $1.deterministicPriority }
        if !matchedCategories.isEmpty {
            for f in candidates where matchedCategories.contains(f.categoryEnum) && seen.insert(f.id).inserted {
                chosen.append(f)
                if chosen.count >= limit { break }
            }
        }

        // Fill remaining budget with highest-priority fixes across distinct categories
        if chosen.count < limit {
            for f in candidates where seen.insert(f.id).inserted {
                chosen.append(f)
                if chosen.count >= limit { break }
            }
        }

        return Array(chosen.prefix(limit))
    }

    /// Answers a user's free-form network question with live telemetry context via AFM (zero Wi-Fi scans).
    public static func ask(
        _ question: String,
        context s: HealthSnapshot,
        sessionEligible: [CatalogFix] = [],
        knownScannedSSIDs: [String] = []
    ) async -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return "Please enter a question." }
        guard isAvailable else {
            return "Apple Foundation Model is currently unavailable (\(availability)). Current status: \(s.grade.label) — \(s.headline)"
        }

        let catalog = OptimizationCatalog.shared.actionableFixes()
        let validFixIDs = Set(catalog.map(\.id))
        let matchedFixes = relevantFixesForQuestion(q, catalog: catalog, sessionEligible: sessionEligible)
        let relevantText = matchedFixes.map { f in
            "\(f.id) [\(f.categoryEnum.rawValue), \(f.effectivePrivilege)]: \(f.title) — \(f.summary)"
        }.joined(separator: "\n")

        var visibleSSIDs = Set(knownScannedSSIDs)
        if let active = s.wifi?.ssid, !active.isEmpty { visibleSSIDs.insert(active) }

        let linkLine: String
        if !s.transport.usesWiFi {
            if let eth = s.ethernetMetrics {
                linkLine = "- Ethernet: \(eth.serviceName) (\(eth.bsdDevice)), Link: \(eth.formattedSpeedAndDuplex), Frame Error Delta: \(eth.totalErrorDelta) (total errors: \(eth.inputErrors + eth.outputErrors + eth.collisions))"
            } else {
                linkLine = "- Ethernet: \(s.serviceName) (\(s.interface))"
            }
        } else {
            linkLine = "- Wi-Fi: \(s.wifi?.displayName ?? "None"), RSSI: \(s.wifi?.rssi ?? 0) dBm, Tx: \(Int(s.wifi?.txRateMbps ?? 0)) Mbps"
        }

        let ctx = """
        - Transport: \(s.transport.rawValue) | Grade: \(s.grade.label) (\(s.headline))
        - Interface: \(s.interface) (\(s.serviceName)) | IP: \(s.ip ?? s.ipv6 ?? "None") | Gateway: \(s.router ?? "None")
        \(linkLine)
        - Latency: \(s.latencyMs.map { "\(Int($0)) ms" } ?? "N/A"), Loss: \(Int(s.packetLossPct))%
        - DNS: \(s.dnsSystemMs.map { "\(Int($0)) ms" } ?? "N/A"), Resolvers: \(s.dnsServers.joined(separator: ", ")), isBenignExpectedOverlay=\(s.resolver.isBenignExpectedOverlay)
        """

        let maxSSIDs = max(1, AFMPromptRegistry.shared.defaults()?.maxVisibleSsids ?? 8)
        let cappedVisibleSSIDs = Array(visibleSSIDs.sorted().prefix(maxSSIDs))
        let allowedSSIDSet = Set(cappedVisibleSSIDs)

        let rendered = AFMPromptRegistry.shared.render("interactive_chat", values: [
            "context_summary": ctx,
            "relevant_fixes": relevantText,
            "visible_ssids": cappedVisibleSSIDs.isEmpty ? "None" : cappedVisibleSSIDs.joined(separator: ", "),
            "user_message": q,
        ])
        let sysInst = rendered?.system ?? "You are NetPilot, a concise macOS network engineer running on Apple Silicon. Use the provided telemetry to answer clearly."
        let userPrompt = rendered?.user ?? "\(ctx)\n\nRelevant Fixes:\n\(relevantText)\n\nUser Question: \(q)"
        let maxTok = rendered?.maxTokens ?? 512

        let entered = await AFMInferenceGate.shared.tryEnter()
        guard entered else {
            NetPilotLogger.shared.log(.info, .afm, fields: [
                LogField("stage", "interactive_chat"),
                LogField("status", "gate_busy"),
            ])
            return "Apple Foundation Model is currently busy with another diagnostic pass (gate_busy). Please retry in a few seconds."
        }

        let t0 = CFAbsoluteTimeGetCurrent()
        let text = await withDeadline(15) { () -> String in
            defer { Task { await AFMInferenceGate.shared.exit() } }
            let session = LanguageModelSession(instructions: sysInst)
            return try await session.respond(
                to: userPrompt,
                options: GenerationOptions(temperature: 0.2, maximumResponseTokens: maxTok)
            ).content
        }
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        guard var answer = text?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            NetPilotLogger.shared.log(.warn, .afm, ms: ms, fields: [
                LogField("stage", "interactive_chat"),
                LogField("status", "timeout_or_error"),
            ])
            return "AFM did not respond in time."
        }
        NetPilotLogger.shared.log(.info, .afm, ms: ms, fields: [
            LogField("stage", "interactive_chat"),
            LogField("status", "ok"),
            LogField("ms", String(format: "%.0f", ms)),
        ])

        // Strip any hallucinated [FIX:<id>] or [CONNECT:<ssid>] tags not in allowlists
        if let fixRegex = try? NSRegularExpression(pattern: #"\[FIX:([^\]]+)\]"#) {
            let matches = fixRegex.matches(in: answer, range: NSRange(answer.startIndex..., in: answer)).reversed()
            for m in matches {
                if let r = Range(m.range(at: 1), in: answer), !validFixIDs.contains(String(answer[r])),
                   let full = Range(m.range, in: answer) {
                    answer.removeSubrange(full)
                }
            }
        }
        if let connRegex = try? NSRegularExpression(pattern: #"\[CONNECT:([^\]]+)\]"#) {
            let matches = connRegex.matches(in: answer, range: NSRange(answer.startIndex..., in: answer)).reversed()
            for m in matches {
                if let r = Range(m.range(at: 1), in: answer), !allowedSSIDSet.contains(String(answer[r])),
                   let full = Range(m.range, in: answer) {
                    answer.removeSubrange(full)
                }
            }
        }
        return answer.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
