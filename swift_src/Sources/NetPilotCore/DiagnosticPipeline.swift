import Foundation
import FoundationModels

// MARK: - Single @Generable Output (Replaces Old Stages 1–4)

@Generable(description: "Synthesized root cause and ranked recommendations from pre-validated fixes.")
public struct TriageVerdict: Sendable {
    @Guide(description: "Concise 1-sentence root cause directly grounded in the provided telemetry and probe facts.")
    public var rootCauseSummary: String

    @Guide(description: "2-3 short bullet explanations translating the evidence for the user without jargon.")
    @Guide(.count(1...3))
    public var evidencePoints: [String]

    @Guide(description: "Confidence level based on whether probe evidence directly confirms the fault.")
    public var confidence: ConfidenceLevel

    @Guide(description: "0 to 3 fix IDs selected strictly from the provided eligible_fixes list, ordered highest impact first.")
    @Guide(.count(0...3))
    public var recommendedFixes: [RankedFixChoice]
}

@Generable
public enum ConfidenceLevel: String, Codable, Sendable {
    case high, medium, low
}

@Generable
public struct RankedFixChoice: Sendable {
    @Guide(description: "Exact ID from eligible_fixes. Never invent an ID.")
    public var fixID: String

    @Guide(description: "Exact option ID from validOptionIDs if provided for this fix, otherwise nil or empty.")
    public var optionID: String?

    @Guide(description: "One short sentence explaining how this fix addresses the diagnosed fault.")
    public var rationale: String
}

@Generable
private struct AmbiguousPostFixVerdict: Sendable {
    @Guide(description: "Either 'keep' or 'revert' based on whether the net tradeoff benefits the user.")
    var verdict: String

    @Guide(description: "1-2 short plain-English sentences explaining the metric tradeoff.")
    var summary: String
}

// MARK: - Compact Structured Payload (< 1,000 Input Tokens)

public struct TriagePromptPayload: Codable, Sendable {
    public struct MetricsSummary: Codable, Sendable {
        public let interface: String
        public let serviceName: String
        public let ip: String?
        public let gateway: String?
        public let wifiSSID: String?
        public let wifiBand: String?
        public let wifiChannel: Int?
        public let rssiDbm: Int?
        public let snrDb: Int?
        public let ethernetLinkSpeedMbps: Int?
        public let ethernetDuplex: String?
        public let ethernetErrorDelta: UInt64?
        public let latencyMs: Double?
        public let jitterMs: Double?
        public let packetLossPct: Double
        public let systemDNSMs: Double?
        public let webReachable: Bool
        public let captivePortal: Bool
        public let isConstrained: Bool
        public let currentIPv6Mode: String?
        public let currentMTU: Int?
    }

    public struct EligibleFixItem: Codable, Sendable {
        public let id: String
        public let title: String
        public let privilegeTier: String
        public let effect: String
        public let validOptionIDs: [String]
    }

    public let transport: String
    public let metrics: MetricsSummary
    public let resolverContext: ResolverContext
    public let faultSignals: [String]
    public let parsedProbeEvidence: ParsedEvidence
    public let eligible_fixes: [EligibleFixItem]

    public static func make(
        snapshot s: HealthSnapshot,
        signals: Set<FaultSignal>,
        evidence: ParsedEvidence,
        eligibleFixes: [CatalogFix]
    ) -> TriagePromptPayload {
        let snr: Int? = s.wifi.flatMap { ($0.rssi != 0 && $0.noise != 0) ? ($0.rssi - $0.noise) : nil }
        let metrics = MetricsSummary(
            interface: s.interface,
            serviceName: s.serviceName,
            ip: s.ip ?? s.ipv6,
            gateway: s.router,
            wifiSSID: s.wifi?.ssid,
            wifiBand: s.wifi?.band,
            wifiChannel: s.wifi?.channel,
            rssiDbm: s.wifi?.rssi,
            snrDb: snr,
            ethernetLinkSpeedMbps: s.ethernetMetrics?.linkSpeedMbps,
            ethernetDuplex: s.ethernetMetrics.map { $0.duplex.rawValue },
            ethernetErrorDelta: s.ethernetMetrics?.totalErrorDelta,
            latencyMs: s.latencyMs,
            jitterMs: s.jitterMs,
            packetLossPct: s.packetLossPct,
            systemDNSMs: s.resolver.systemDNSLatencyMs ?? s.dnsSystemMs,
            webReachable: s.webReachable,
            captivePortal: s.captivePortal ?? false,
            isConstrained: s.isConstrained,
            currentIPv6Mode: s.currentIPv6Mode,
            currentMTU: s.currentMTU
        )
        let maxCandidates = max(1, AFMPromptRegistry.shared.defaults()?.maxCandidateFixes ?? 8)
        let fixItems = eligibleFixes.prefix(maxCandidates).map { f in
            EligibleFixItem(
                id: f.id,
                title: f.title,
                privilegeTier: f.effectivePrivilege,
                effect: f.expectedImpact,
                validOptionIDs: (f.options ?? []).map(\.id)
            )
        }
        return TriagePromptPayload(
            transport: s.transport.rawValue,
            metrics: metrics,
            resolverContext: s.resolver,
            faultSignals: signals.map(\.rawValue).sorted(),
            parsedProbeEvidence: evidence,
            eligible_fixes: fixItems
        )
    }

    public func encodedJSON() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(self), let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

// MARK: - Deterministic Post-Fix Evaluator (0 AFM Calls Unless Divergent)

public enum PostFixEvaluator {

    public static func deltaSummary(before: HealthSnapshot, after: HealthSnapshot) -> String {
        var parts: [String] = []
        if let b = before.latencyMs, let a = after.latencyMs {
            parts.append("RTT \(Int(b))→\(Int(a))ms")
        }
        if let b = before.lossPct, let a = after.lossPct {
            parts.append("Loss \(Int(b))→\(Int(a))%")
        }
        if let b = before.dnsSystemMs, let a = after.dnsSystemMs {
            parts.append("DNS \(Int(b))→\(Int(a))ms")
        }
        if let b = before.wifi?.rssi, let a = after.wifi?.rssi, b != 0, a != 0 {
            parts.append("RSSI \(b)→\(a)dBm")
        }
        return parts.isEmpty ? "\(before.grade.shortLabel)→\(after.grade.shortLabel)" : parts.joined(separator: ", ")
    }

    /// Evaluates pre- vs post-fix telemetry deterministically; invokes Optional AFM Call 2 ONLY when metrics diverge.
    public static func evaluate(
        fix: CatalogFix,
        optionID: String? = nil,
        hasCapturedRevert: Bool = false,
        before: HealthSnapshot,
        after: HealthSnapshot,
        deltas: [MetricDelta],
        remainingEligibleIDs: [String] = [],
        allowAFMOnDivergence: Bool = true,
        runID: String? = nil
    ) async -> PostFixVerificationResult {
        let dSummary = deltaSummary(before: before, after: after)
        let hasRevert = hasCapturedRevert || !fix.resolvedCommand(optionID: optionID, revert: true).isEmpty

        var improvedNames: [String] = []
        var regressedNames: [String] = []

        for d in deltas {
            if d.improved == true {
                improvedNames.append("\(d.name) (\(d.formatted))")
            } else if d.improved == false {
                regressedNames.append("\(d.name) (\(d.formatted))")
            }
        }

        // Pure dB check for Wi-Fi RSSI (±4 dB threshold)
        if let bRSSI = before.wifi?.rssi, let aRSSI = after.wifi?.rssi, bRSSI != 0, aRSSI != 0 {
            let diff = aRSSI - bRSSI
            if diff >= 4 {
                improvedNames.append("Wi-Fi Signal (\(bRSSI) → \(aRSSI) dBm, +\(diff) dB)")
            } else if diff <= -4 {
                regressedNames.append("Wi-Fi Signal (\(bRSSI) → \(aRSSI) dBm, \(diff) dB)")
            }
        }

        // Grade-level recovery check (e.g., Captive/Offline -> Good)
        if after.grade < before.grade {
            improvedNames.append("Grade (\(before.grade.shortLabel) → \(after.grade.shortLabel))")
        } else if after.grade > before.grade {
            regressedNames.append("Grade (\(before.grade.shortLabel) → \(after.grade.shortLabel))")
        }

        // Case 1: Clearly Improved (0 AFM calls)
        if !improvedNames.isEmpty && regressedNames.isEmpty {
            return PostFixVerificationResult(
                verdict: "keep",
                summary: "Improved: \(improvedNames.joined(separator: "; ")).",
                nextFixID: nil,
                deltaSummary: dSummary,
                isAFM: false,
                outcomeKind: "improved"
            )
        }

        // Case 2: Clearly Regressed (0 AFM calls)
        if improvedNames.isEmpty && !regressedNames.isEmpty {
            return PostFixVerificationResult(
                verdict: hasRevert ? "revert" : "followup",
                summary: "Metrics regressed after applying \(fix.title): \(regressedNames.joined(separator: "; ")).\(hasRevert ? " Consider clicking Revert." : "")",
                nextFixID: remainingEligibleIDs.first,
                deltaSummary: dSummary,
                isAFM: false,
                outcomeKind: "regressed"
            )
        }

        // Case 3: Unchanged within tolerance (0 AFM calls)
        if improvedNames.isEmpty && regressedNames.isEmpty {
            let next = after.grade == .good ? nil : remainingEligibleIDs.first
            return PostFixVerificationResult(
                verdict: next != nil ? "followup" : "keep",
                summary: after.grade == .good
                    ? "Applied \(fix.title); connection metrics are healthy (\(dSummary))."
                    : "Metrics remained within normal tolerance (\(dSummary)).",
                nextFixID: next,
                deltaSummary: dSummary,
                isAFM: false,
                outcomeKind: "unchanged"
            )
        }

        // Case 4: Divergent / Mixed Tradeoff -> Optional AFM Call 2!
        let fallbackSummary = "Mixed outcome — improved \(improvedNames.joined(separator: ", ")), while \(regressedNames.joined(separator: ", ")) regressed."
        guard allowAFMOnDivergence, AFMAdvisor.isAvailable else {
            return PostFixVerificationResult(
                verdict: after.grade <= before.grade ? "keep" : (hasRevert ? "revert" : "keep"),
                summary: fallbackSummary,
                nextFixID: nil,
                deltaSummary: dSummary,
                isAFM: false,
                outcomeKind: "divergent"
            )
        }

        let deltaText = (improvedNames.map { "+ \($0)" } + regressedNames.map { "- \($0)" }).joined(separator: "\n")
        let rendered = AFMPromptRegistry.shared.render("post_fix_ambiguous", values: [
            "fix_id": fix.id,
            "fix_title": fix.title,
            "has_revert": hasRevert ? "true" : "false",
            "delta_json": deltaText,
        ])
        let sys = rendered?.system ?? "Explain the metric tradeoff concisely and choose verdict='keep' or 'revert'."
        let usr = rendered?.user ?? deltaText
        let maxTok = rendered?.maxTokens ?? 256

        let t0 = CFAbsoluteTimeGetCurrent()
        let entered = await AFMInferenceGate.shared.tryEnter()
        let decision: (String, String)?
        if entered {
            decision = await withDeadline(8.0, { () -> (String, String) in
                defer { Task { await AFMInferenceGate.shared.exit() } }
                let session = LanguageModelSession(instructions: sys)
                let resp = try await session.respond(
                    to: usr,
                    generating: AmbiguousPostFixVerdict.self,
                    options: GenerationOptions(temperature: 0.1, maximumResponseTokens: maxTok)
                ).content
                return (resp.verdict, resp.summary)
            })
        } else {
            decision = nil
            NetPilotLogger.shared.log(.info, .afm, run: runID, ms: 0, fields: [
                LogField("stage", "post_fix_ambiguous"),
                LogField("status", "gate_busy"),
            ])
        }
        if let decision {
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let cleanVerdict = decision.0.lowercased().contains("revert") && hasRevert ? "revert" : "keep"
            NetPilotLogger.shared.log(.info, .afm, run: runID, ms: ms, fields: [
                LogField("stage", "post_fix_ambiguous"),
                LogField("status", "ok"),
                LogField("verdict", cleanVerdict),
                LogField("ms", String(format: "%.0f", ms)),
            ])
            return PostFixVerificationResult(
                verdict: cleanVerdict,
                summary: decision.1.trimmingCharacters(in: .whitespacesAndNewlines),
                nextFixID: nil,
                deltaSummary: dSummary,
                isAFM: true,
                outcomeKind: "divergent"
            )
        }

        return PostFixVerificationResult(
            verdict: after.grade <= before.grade ? "keep" : (hasRevert ? "revert" : "keep"),
            summary: fallbackSummary,
            nextFixID: nil,
            deltaSummary: dSummary,
            isAFM: false,
            outcomeKind: "divergent"
        )
    }
}

// MARK: - Single-Flight DiagnosticPipeline Actor

public struct FixExecutionOutcome: Sendable {
    public let runID: String
    public let commandResult: CommandExecutionResult
    public let beforeSnapshot: HealthSnapshot
    public let afterSnapshot: HealthSnapshot
    public let deltas: [MetricDelta]
    public let verification: PostFixVerificationResult
    public let revertSnapshot: RevertSnapshot?
}

public struct PipelineEvaluation: Sendable {
    public let runID: String
    public let snapshot: HealthSnapshot
    public let signals: Set<FaultSignal>
    public let evidence: ParsedEvidence
    public let eligibleFixes: [CatalogFix]
    public let assessment: Assessment
    public let trace: [TriageStageTrace]
    public let isHealthyFastPath: Bool
    public let totalMs: Double
}

/// Decides whether a fresh sample differs meaningfully from the previous baseline.
public enum NetworkStateChange {
    public static let lossThresholdPct = 2.0
    public static let edgeJumpMs = 40.0
    public static let edgeAbsoluteMs = 120.0
    public static let dnsJumpMs = 40.0
    public static let dnsAbsoluteMs = 80.0
    public static let rssiDropDbm = 10

    public static func reasons(from base: HealthSnapshot?, to new: HealthSnapshot) -> [String] {
        guard let base else { return ["initial"] }
        var out: [String] = []
        if let a = base.wifi?.ssid, let b = new.wifi?.ssid, !a.isEmpty, !b.isEmpty, a != b { out.append("ssid_change") }
        if let a = base.wifi?.bssid, let b = new.wifi?.bssid, !a.isEmpty, !b.isEmpty, a != b { out.append("bssid_change") }
        if base.interface != new.interface { out.append("iface_switch") }

        let hadGW = !(base.router ?? "").isEmpty
        let hasGW = !(new.router ?? "").isEmpty
        if hadGW && !hasGW { out.append("gateway_lost") }
        if !hadGW && hasGW { out.append("gateway_restored") }

        if let loss = new.lossPct, loss > lossThresholdPct, (base.lossPct ?? 0) <= lossThresholdPct { out.append("loss_gt_2pct") }
        if let e = new.latencyMs {
            if let b = base.latencyMs, e - b > edgeJumpMs { out.append("edge_rtt_jump") }
            else if e > edgeAbsoluteMs, (base.latencyMs ?? 0) <= edgeAbsoluteMs { out.append("edge_rtt_gt_120ms") }
        }
        let newDNS = new.resolver.systemDNSLatencyMs ?? new.dnsSystemMs
        let baseDNS = base.resolver.systemDNSLatencyMs ?? base.dnsSystemMs
        if let nd = newDNS {
            if let bd = baseDNS, nd - bd >= dnsJumpMs { out.append("dns_rtt_jump") }
            else if nd >= dnsAbsoluteMs, (baseDNS ?? 0) < dnsAbsoluteMs { out.append("dns_rtt_gt_80ms") }
        } else if baseDNS != nil {
            out.append("dns_timeout")
        }

        if let bEth = base.ethernetMetrics, let nEth = new.ethernetMetrics {
            if let bs = bEth.linkSpeedMbps, let ns = nEth.linkSpeedMbps, ns < bs {
                out.append("eth_speed_drop")
            }
            if bEth.duplex == .full && nEth.duplex == .half {
                out.append("eth_half_duplex")
            }
            if nEth.totalErrorDelta > 0 && bEth.totalErrorDelta == 0 {
                out.append("eth_error_delta")
            }
        } else if let nEth = new.ethernetMetrics, nEth.totalErrorDelta > 0 {
            out.append("eth_error_delta")
        }

        if new.probeResults?.hasStaleProxy == true && base.probeResults?.hasStaleProxy != true {
            out.append("stale_proxy_detected")
        }
        if new.probeResults?.hasBrokenIPv6 == true && base.probeResults?.hasBrokenIPv6 != true {
            out.append("broken_ipv6_detected")
        }
        if new.probeResults?.hasPathMTUBlackhole == true && base.probeResults?.hasPathMTUBlackhole != true {
            out.append("mtu_blackhole_detected")
        }

        if let a = base.wifi, let b = new.wifi, a.rssi != 0, b.rssi != 0, a.rssi - b.rssi > rssiDropDbm { out.append("rssi_drop") }
        if new.captivePortal == true, base.captivePortal != true { out.append("captive_portal") }
        if base.captivePortal == true, new.captivePortal == false { out.append("captive_cleared") }
        if base.grade != .good, new.grade == .good { out.append("recovered_to_good") }
        return out
    }
}

public actor DiagnosticPipeline {
    public static let shared = DiagnosticPipeline()

    public enum Phase: Sendable, Equatable {
        case idle
        case heartbeating
        case triaging
        case scanningWiFi
        case executingFix(fixID: String)
    }

    private var phase: Phase = .idle
    private var lastBaseline: HealthSnapshot?
    private var lastSignals: Set<FaultSignal> = []
    private var lastEvaluation: PipelineEvaluation?
    private var pendingFixWaiters: [CheckedContinuation<Void, Never>] = []
    private var pendingExplicitWaiters: [(snapshot: HealthSnapshot?, trigger: String, runLiveProbes: Bool, enableLocalAFM: Bool, continuation: CheckedContinuation<PipelineEvaluation, Never>)] = []

    public init() {}

    public var currentPhase: Phase { phase }

    private func finishPhaseAndDrain() async {
        phase = .idle
        if !pendingFixWaiters.isEmpty {
            pendingFixWaiters.removeFirst().resume()
            return
        }
        await drainExplicitWaitersIfNeeded()
        if phase == .idle, !pendingFixWaiters.isEmpty {
            pendingFixWaiters.removeFirst().resume()
        }
    }

    // MARK: - 15s Periodic Heartbeat (Healthy Fast-Path = 0 Heavy Probes, 0 AFM Calls)

    public func runPeriodicHeartbeat(overrideSnapshot: HealthSnapshot? = nil, enableLocalAFM: Bool = true) async -> PipelineEvaluation? {
        guard case .idle = phase else { return nil }
        phase = .heartbeating

        let t0 = CFAbsoluteTimeGetCurrent()
        let runID = RunID.make()
        let snapshot = if let overrideSnapshot { overrideSnapshot } else { await HeartbeatCollector.collectNative() }
        Self.logSnapshotDataEvent(snapshot, trigger: "periodic", runID: runID, durationMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000)
        let signals = FaultClassifier.classify(snapshot)
        let changes = NetworkStateChange.reasons(from: lastBaseline, to: snapshot)

        if signals.isEmpty {
            let total = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let eval = makeHealthyEvaluation(snapshot: snapshot, runID: runID, totalMs: total, trigger: "periodic")
            lastBaseline = snapshot
            lastSignals = []
            lastEvaluation = eval
            NetPilotLogger.shared.log(.debug, .telemetry, fields: [
                LogField("event", "heartbeat_healthy"),
                LogField("transport", snapshot.transport.rawValue),
                LogField("ms", String(format: "%.0f", total)),
            ])
            await finishPhaseAndDrain()
            return eval
        }

        // Degraded link: only re-run probes + AFM Call 1 if signals or network state changed since last triage
        if signals == lastSignals, changes.isEmpty, let cached = lastEvaluation {
            lastBaseline = snapshot
            let cachedEval = PipelineEvaluation(
                runID: cached.runID,
                snapshot: snapshot,
                signals: signals,
                evidence: cached.evidence,
                eligibleFixes: cached.eligibleFixes,
                assessment: cached.assessment,
                trace: cached.trace,
                isHealthyFastPath: false,
                totalMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000
            )
            await finishPhaseAndDrain()
            return cachedEval
        }

        phase = .triaging
        let thermal = ProcessInfo.processInfo.thermalState
        let effectiveAllowAFM = enableLocalAFM && (thermal != .serious && thermal != .critical)
        let eval = await escalateToTriage(
            snapshot: snapshot,
            initialSignals: signals,
            trigger: "heartbeat_escalation",
            startTime: t0,
            runLiveProbes: overrideSnapshot == nil,
            enableLocalAFM: effectiveAllowAFM
        )
        await finishPhaseAndDrain()
        return eval
    }

    // MARK: - Explicit Evaluation (Launch / Manual / Post-Fix)

    public func evaluate(
        snapshot explicitSnapshot: HealthSnapshot? = nil,
        trigger: String = "manual",
        runLiveProbes: Bool = true,
        enableLocalAFM: Bool = true
    ) async -> PipelineEvaluation {
        if phase != .idle {
            return await withCheckedContinuation { cont in
                pendingExplicitWaiters.append((explicitSnapshot, trigger, runLiveProbes, enableLocalAFM, cont))
            }
        }

        phase = .triaging
        let eval = await performExplicitEvaluation(
            explicitSnapshot: explicitSnapshot,
            trigger: trigger,
            runLiveProbes: runLiveProbes,
            enableLocalAFM: enableLocalAFM
        )
        await finishPhaseAndDrain()
        return eval
    }

    private func drainExplicitWaitersIfNeeded() async {
        while !pendingExplicitWaiters.isEmpty {
            let batch = pendingExplicitWaiters
            pendingExplicitWaiters.removeAll()

            // Coalesce ONLY waiters whose explicitSnapshot == nil; run explicit-snapshot waiters individually.
            let liveWaiters = batch.filter { $0.snapshot == nil }
            let explicitWaiters = batch.filter { $0.snapshot != nil }

            for waiter in explicitWaiters {
                phase = .triaging
                let eval = await performExplicitEvaluation(
                    explicitSnapshot: waiter.snapshot,
                    trigger: waiter.trigger,
                    runLiveProbes: waiter.runLiveProbes,
                    enableLocalAFM: waiter.enableLocalAFM
                )
                phase = .idle
                waiter.continuation.resume(returning: eval)
            }

            if let lastLive = liveWaiters.last {
                phase = .triaging
                let anyWantsProbes = liveWaiters.contains { $0.runLiveProbes }
                let anyWantsAFM = liveWaiters.contains { $0.enableLocalAFM }
                let eval = await performExplicitEvaluation(
                    explicitSnapshot: nil,
                    trigger: lastLive.trigger,
                    runLiveProbes: anyWantsProbes,
                    enableLocalAFM: anyWantsAFM
                )
                phase = .idle
                for waiter in liveWaiters {
                    waiter.continuation.resume(returning: eval)
                }
            }
        }
    }

    private func performExplicitEvaluation(explicitSnapshot: HealthSnapshot?, trigger: String, runLiveProbes: Bool, enableLocalAFM: Bool = true) async -> PipelineEvaluation {
        let t0 = CFAbsoluteTimeGetCurrent()
        let runID = RunID.make()
        let snapshot: HealthSnapshot
        if let explicitSnapshot {
            var copy = explicitSnapshot
            if copy.grade == .offline && copy.headline.isEmpty {
                HealthGrader.grade(&copy)
            }
            if copy.hasIP && copy.transport == .offline {
                copy.transport = copy.activeEthernetInterface != nil ? .wiredEthernet : .wifi
            }
            snapshot = copy
        } else {
            snapshot = await HealthEngine.check()
        }

        Self.logSnapshotDataEvent(snapshot, trigger: trigger, runID: runID, durationMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000)
        let signals = FaultClassifier.classify(snapshot)

        // Healthy links NEVER invoke AFM or heavy probes!
        if signals.isEmpty {
            let total = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            let eval = makeHealthyEvaluation(snapshot: snapshot, runID: runID, totalMs: total, trigger: trigger)
            lastBaseline = snapshot
            lastSignals = []
            lastEvaluation = eval
            NetPilotLogger.shared.log(.info, .telemetry, run: runID, ms: total, fields: [
                LogField("trigger", trigger),
                LogField("event", "healthy_fast_path"),
                LogField("transport", snapshot.transport.rawValue),
                LogField("ms", String(format: "%.0f", total)),
            ])
            return eval
        }

        return await escalateToTriage(
            snapshot: snapshot,
            initialSignals: signals,
            trigger: trigger,
            runID: runID,
            startTime: t0,
            runLiveProbes: runLiveProbes && (explicitSnapshot == nil),
            enableLocalAFM: enableLocalAFM
        )
    }

    // MARK: - Escalate Degraded Link -> Targeted Probes -> Eligibility -> Single AFM Call 1

    private func escalateToTriage(
        snapshot: HealthSnapshot,
        initialSignals: Set<FaultSignal>,
        trigger: String,
        runID: String = RunID.make(),
        startTime: CFAbsoluteTime,
        runLiveProbes: Bool,
        enableLocalAFM: Bool = true
    ) async -> PipelineEvaluation {
        var trace: [TriageStageTrace] = []
        let classifySummary = "Transport=\(snapshot.transport.rawValue), Signals=[\(initialSignals.map(\.rawValue).sorted().joined(separator: ", "))]"
        trace.append(TriageStageTrace(stage: "1. FaultClassifier", summary: classifySummary, source: "Swift (<1 ms)", durationMs: 0.2))

        // Step 2: Targeted Typed Probes
        let probeStart = CFAbsoluteTimeGetCurrent()
        let evidence: ParsedEvidence
        let signals: Set<FaultSignal>
        let updatedSnapshot: HealthSnapshot

        if runLiveProbes {
            let collected = await StructuredProbes.collectEvidence(for: snapshot, signals: initialSignals, runID: runID)
            evidence = collected.evidence
            signals = collected.updatedSignals
            updatedSnapshot = collected.updatedSnapshot
        } else {
            evidence = ParsedEvidence(
                hasPathMTUBlackhole: snapshot.probeResults?.hasPathMTUBlackhole ?? false,
                hasReducedPathMTU: snapshot.probeResults?.hasReducedPathMTU ?? false,
                hasStaleProxy: snapshot.probeResults?.hasStaleProxy ?? false,
                hasBrokenGlobalIPv6: snapshot.probeResults?.hasBrokenIPv6 ?? false,
                gatewayReachable: snapshot.gatewayPing?.reachable,
                gatewayRTTMs: snapshot.gatewayPing?.avgMs,
                cloudflareDNSMs: snapshot.dnsCloudflareMs,
                googleDNSMs: snapshot.dnsGoogleMs,
                tlsHandshakeSucceeded: snapshot.webReachable,
                awdlActive: false,
                executedProbes: StructuredProbes.probePlan(for: initialSignals)
            )
            signals = initialSignals
            updatedSnapshot = snapshot
        }
        let probeMs = (CFAbsoluteTimeGetCurrent() - probeStart) * 1000
        trace.append(TriageStageTrace(
            stage: "2. StructuredProbes",
            summary: evidence.executedProbes.isEmpty ? "No deep probes required" : "Executed: \(evidence.executedProbes.joined(separator: ", "))",
            source: "Swift (\(Int(probeMs)) ms)",
            durationMs: probeMs
        ))

        // If targeted probes cleared a suspected fault (e.g. TLS succeeded so no MTU blackhole / stale proxy), check fast-path!
        if signals.isEmpty && updatedSnapshot.grade == .good {
            let total = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
            let eval = makeHealthyEvaluation(snapshot: updatedSnapshot, runID: runID, totalMs: total, extraTrace: trace)
            lastBaseline = updatedSnapshot
            lastSignals = []
            lastEvaluation = eval
            return eval
        }

        // Step 3: Deterministic FixEligibilityEngine
        let catalog = OptimizationCatalog.shared.loadFixes()
        let eligible = FixEligibilityEngine.eligibleFixes(
            from: catalog,
            snapshot: updatedSnapshot,
            signals: signals,
            evidence: evidence
        )
        trace.append(TriageStageTrace(
            stage: "3. FixEligibilityEngine",
            summary: eligible.isEmpty ? "0 eligible fixes passed safety/telemetry gates" : "\(eligible.count) eligible: \(eligible.map(\.id).joined(separator: ", "))",
            source: "Swift (<1 ms)",
            durationMs: 0.3
        ))

        // Step 4: Single @Generable AFM Call 1 (10s deadline) or Deterministic Delegation (MCP)
        let assessment: Assessment
        if enableLocalAFM {
            let payload = TriagePromptPayload.make(
                snapshot: updatedSnapshot,
                signals: signals,
                evidence: evidence,
                eligibleFixes: eligible
            )
            assessment = await runSingleCallAFM(
                payload: payload,
                snapshot: updatedSnapshot,
                eligibleFixes: eligible,
                trace: &trace,
                runID: runID,
                totalStart: startTime
            )
        } else {
            let total = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
            let picks = eligible.prefix(3).map { fix in
                RankedFix(fix: fix, why: fix.summary, recommendedOptionID: fix.defaultOptionId ?? fix.options?.first?.id)
            }
            trace.append(TriageStageTrace(
                stage: "4. Synthesis",
                summary: "Skipped local AFM (delegated to external caller).",
                source: "Deterministic (MCP)",
                durationMs: 0
            ))
            assessment = Assessment(
                verdict: updatedSnapshot.headline,
                evidencePoints: updatedSnapshot.issues.map { "\($0.title): \($0.detail)" },
                confidence: "high",
                fixes: Array(picks),
                source: .rules,
                latencyMs: total,
                note: "Local AFM skipped; deterministic eligibility ranking returned."
            )
        }

        let total = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
        let eval = PipelineEvaluation(
            runID: runID,
            snapshot: updatedSnapshot,
            signals: signals,
            evidence: evidence,
            eligibleFixes: eligible,
            assessment: assessment,
            trace: trace,
            isHealthyFastPath: false,
            totalMs: total
        )
        lastBaseline = updatedSnapshot
        lastSignals = signals
        lastEvaluation = eval
        NetPilotLogger.shared.logDataEvent(
            category: .telemetry,
            event: "triage_completed",
            runID: runID,
            durationMs: total,
            payload: [
                "trigger": trigger,
                "is_healthy_fast_path": false,
                "active_signals": signals.map(\.rawValue),
                "eligible_fix_ids": eligible.map(\.id),
                "assessment_source": assessment.source.rawValue,
                "verdict": assessment.verdict,
                "confidence": assessment.confidence ?? "",
                "recommended_fixes": assessment.fixes.map {
                    ["id": $0.fix.id, "option_id": $0.recommendedOptionID ?? "", "why": $0.why]
                },
                "trace": trace.map {
                    ["stage": $0.stage, "source": $0.source, "duration_ms": $0.durationMs, "summary": $0.summary]
                }
            ]
        )
        return eval
    }

    private func runSingleCallAFM(
        payload: TriagePromptPayload,
        snapshot: HealthSnapshot,
        eligibleFixes: [CatalogFix],
        trace: inout [TriageStageTrace],
        runID: String,
        totalStart: CFAbsoluteTime
    ) async -> Assessment {
        let eligibleByID = Dictionary(uniqueKeysWithValues: eligibleFixes.map { ($0.id, $0) })

        guard AFMAdvisor.isAvailable else {
            let fallbackFixes = eligibleFixes.prefix(3).map { fix in
                RankedFix(fix: fix, why: fix.summary, recommendedOptionID: fix.defaultOptionId ?? fix.options?.first?.id)
            }
            let total = (CFAbsoluteTimeGetCurrent() - totalStart) * 1000
            trace.append(TriageStageTrace(stage: "4. Synthesis", summary: "AFM unavailable; ranked deterministically.", source: "Swift Fallback", durationMs: 0))
            return Assessment(
                verdict: snapshot.headline,
                evidencePoints: snapshot.issues.map { "\($0.title): \($0.detail)" },
                confidence: "high",
                fixes: Array(fallbackFixes),
                source: .rules,
                latencyMs: total,
                note: "AFM \(AFMAdvisor.availability.lowercased()); using deterministic eligibility ranking."
            )
        }

        let payloadJSON = payload.encodedJSON()
        let rendered = AFMPromptRegistry.shared.renderVersioned("triage_verdict", values: ["payload_json": payloadJSON])
        let sysInst = rendered?.system ?? "Synthesize root cause from JSON facts and choose 0-3 fixIDs strictly from eligible_fixes. Treat isBenignExpectedOverlay: true as normal user software."
        let userPrompt = rendered?.user ?? payloadJSON
        let maxTok = rendered?.maxTokens ?? 240
        let promptSHA = rendered?.promptSHA256 ?? AFMPromptRegistry.promptSHA256(system: sysInst, userTemplate: userPrompt)
        var deadline = AFMPromptRegistry.shared.defaults()?.triageDeadlineSeconds ?? 15.0
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            deadline = max(deadline + 5.0, 18.0)
        }

        final class ErrorBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: String?
            func set(_ msg: String) {
                lock.lock()
                value = msg
                lock.unlock()
            }
            func get() -> String? {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }
        let errorBox = ErrorBox()

        let afmStart = CFAbsoluteTimeGetCurrent()
        let entered = await AFMInferenceGate.shared.tryEnter()
        let rawOut: (summary: String, points: [String], confidence: String, choices: [(String, String?, String)])?
        if entered {
            rawOut = await withDeadline(deadline) {
                defer { Task { await AFMInferenceGate.shared.exit() } }
                do {
                    let session = LanguageModelSession(instructions: sysInst)
                    let v = try await session.respond(
                        to: userPrompt,
                        generating: TriageVerdict.self,
                        options: GenerationOptions(temperature: 0.1, maximumResponseTokens: maxTok)
                    ).content
                    let mapped = v.recommendedFixes.map { ($0.fixID, $0.optionID, $0.rationale) }
                    return (v.rootCauseSummary, v.evidencePoints, v.confidence.rawValue, mapped)
                } catch {
                    errorBox.set(error.localizedDescription)
                    throw error
                }
            }
        } else {
            rawOut = nil
        }
        let afmMs = (CFAbsoluteTimeGetCurrent() - afmStart) * 1000
        let total = (CFAbsoluteTimeGetCurrent() - totalStart) * 1000

        if let out = rawOut {
            let rawFixIDs = out.choices.map(\.0)
            let estInTokens = max(1, (sysInst.count + userPrompt.count) / 4)
            let estOutTokens = max(1, (out.summary.count + out.points.joined().count + rawFixIDs.joined().count) / 4)
            let hasDNSFailure = snapshot.issues.contains(where: { $0.title.lowercased().contains("dns") })
            let guardReport = AFMOutputGuard.evaluateTriageOutput(
                rawFixIDs: rawFixIDs,
                eligibleFixIDs: Set(eligibleByID.keys),
                isBenignExpectedOverlay: snapshot.resolver.isBenignExpectedOverlay,
                hasDNSFailure: hasDNSFailure,
                isCaptivePortal: snapshot.captivePortal ?? false,
                outTokens: estOutTokens,
                maxTokens: maxTok
            )
            let validatedFixes = Self.validateChoices(out.choices, eligibleByID: eligibleByID)
            AFMTelemetryEmitter.emit(AFMTelemetrySpan(
                traceID: runID,
                stage: "triage_verdict",
                promptKey: "triage_verdict",
                promptSHA256: promptSHA,
                inTokens: estInTokens,
                outTokens: estOutTokens,
                maxTokens: maxTok,
                tokensEstimated: true,
                durationMs: afmMs,
                fallbackUsed: false,
                rawFixCount: guardReport.rawFixCount,
                validFixCount: guardReport.validFixCount,
                hallucinatedFixIDs: guardReport.hallucinatedFixIDs,
                benignOverlayViolation: guardReport.benignOverlayViolation,
                silentTruncationSuspected: guardReport.silentTruncationSuspected
            ))
            trace.append(TriageStageTrace(
                stage: "4. AFM TriageVerdict",
                summary: "\(out.summary) (confidence: \(out.confidence), picks: \(validatedFixes.count))",
                source: "AFM (\(Int(afmMs)) ms)",
                durationMs: afmMs
            ))
            NetPilotLogger.shared.log(.info, .afm, run: runID, ms: afmMs, fields: [
                LogField("stage", "triage_verdict"),
                LogField("status", "ok"),
                LogField("in_chars", "\(sysInst.count + userPrompt.count)"),
                LogField("confidence", out.confidence),
                LogField("fixes", LogFmt.list(validatedFixes.map(\.fix.id))),
                LogField("ms", String(format: "%.0f", afmMs)),
            ])
            NetPilotLogger.shared.logDataEvent(
                category: .afm,
                event: "afm_call",
                runID: runID,
                durationMs: afmMs,
                payload: [
                    "stage": "triage_verdict",
                    "status": "ok",
                    "in_chars": sysInst.count + userPrompt.count,
                    "max_tokens": maxTok,
                    "temperature": 0.1,
                    "confidence": out.confidence,
                    "fixes": validatedFixes.map(\.fix.id)
                ]
            )
            return Assessment(
                verdict: out.summary,
                evidencePoints: out.points,
                confidence: out.confidence,
                fixes: validatedFixes,
                source: .afm,
                latencyMs: total,
                note: nil
            )
        }

        // Clean deterministic fallback on gate_busy, timeout, or error without touching legacy catalogs
        let fallbackFixes = eligibleFixes.prefix(3).map { fix in
            RankedFix(fix: fix, why: fix.summary, recommendedOptionID: fix.defaultOptionId ?? fix.options?.first?.id)
        }
        let caughtErr = errorBox.get()
        let statusTag = !entered ? "gate_busy" : (caughtErr != nil ? "error" : "timeout")
        let traceSummary = !entered
            ? "AFM gate_busy (another Neural Engine pass in flight); fell back to top deterministic candidates."
            : (caughtErr != nil ? "AFM errored after \(Int(afmMs)) ms; fell back to top deterministic candidates." : "Timed out after \(Int(afmMs)) ms; fell back to top deterministic candidates.")
        let noteText = !entered
            ? "AFM busy (gate_busy); showing pre-validated deterministic fixes."
            : "AFM \(statusTag) (\(Int(deadline))s deadline); showing pre-validated deterministic fixes."
        trace.append(TriageStageTrace(
            stage: "4. AFM TriageVerdict",
            summary: traceSummary,
            source: "Swift Fallback",
            durationMs: afmMs
        ))
        NetPilotLogger.shared.log(.warn, .afm, run: runID, ms: afmMs, fields: [
            LogField("stage", "triage_verdict"),
            LogField("status", statusTag),
            LogField("fallback_fixes", LogFmt.list(fallbackFixes.map(\.fix.id))),
        ])
        var failPayload: [String: Any] = [
            "stage": "triage_verdict",
            "status": statusTag,
            "in_chars": sysInst.count + userPrompt.count,
            "max_tokens": maxTok,
            "temperature": 0.1,
            "deadline_s": deadline,
            "fallback_fixes": fallbackFixes.map(\.fix.id)
        ]
        if let caughtErr {
            failPayload["error"] = caughtErr
        }
        NetPilotLogger.shared.logDataEvent(
            category: .afm,
            event: "afm_call",
            runID: runID,
            durationMs: afmMs,
            payload: failPayload
        )
        AFMTelemetryEmitter.emit(AFMTelemetrySpan(
            traceID: runID,
            stage: "triage_verdict",
            promptKey: "triage_verdict",
            promptSHA256: promptSHA,
            inTokens: max(1, (sysInst.count + userPrompt.count) / 4),
            outTokens: 0,
            maxTokens: maxTok,
            tokensEstimated: true,
            durationMs: afmMs,
            errorKind: statusTag,
            fallbackUsed: true
        ))
        return Assessment(
            verdict: snapshot.headline,
            evidencePoints: snapshot.issues.map { "\($0.title): \($0.detail)" },
            confidence: "medium",
            fixes: Array(fallbackFixes),
            source: .rules,
            latencyMs: total,
            note: noteText
        )
    }

    /// Pure one-pass validation of AFM `RankedFixChoice` entries against `eligibleByID` and valid `optionID`s.
    public static func validateChoices(
        _ choices: [(fixID: String, optionID: String?, rationale: String)],
        eligibleByID: [String: CatalogFix]
    ) -> [RankedFix] {
        var seen = Set<String>()
        var out: [RankedFix] = []
        for c in choices {
            guard let fix = eligibleByID[c.fixID], seen.insert(fix.id).inserted else { continue }
            var resolvedOptID: String? = nil
            if let opts = fix.options, !opts.isEmpty {
                if let candidateOpt = c.optionID?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !candidateOpt.isEmpty,
                   opts.contains(where: { $0.id == candidateOpt }) {
                    resolvedOptID = candidateOpt
                } else {
                    resolvedOptID = fix.defaultOptionId ?? opts.first?.id
                }
            }
            out.append(RankedFix(fix: fix, why: c.rationale, recommendedOptionID: resolvedOptID))
            if out.count >= 3 { break }
        }
        return out
    }

    private func makeHealthyEvaluation(
        snapshot: HealthSnapshot,
        runID: String,
        totalMs: Double,
        trigger: String = "manual",
        extraTrace: [TriageStageTrace] = []
    ) -> PipelineEvaluation {
        let overlayNote: String
        if snapshot.resolver.isBenignExpectedOverlay, let name = snapshot.resolver.overlayName {
            overlayNote = " (\(name) active & healthy)"
        } else {
            overlayNote = ""
        }
        let verdict = "\(snapshot.headline)\(overlayNote)"
        let trace = [
            TriageStageTrace(
                stage: "1. FaultClassifier",
                summary: "0 fault signals on \(snapshot.transport.rawValue) — skipped heavy probes & AFM.",
                source: "Healthy Fast-Path",
                durationMs: totalMs
            )
        ] + extraTrace
        let assessment = Assessment(
            verdict: verdict,
            evidencePoints: [],
            confidence: "high",
            fixes: [],
            source: .rules,
            latencyMs: totalMs,
            note: "Healthy fast-path (\(Int(totalMs)) ms) — zero AI calls needed."
        )
        NetPilotLogger.shared.logDataEvent(
            category: .telemetry,
            event: "triage_completed",
            runID: runID,
            durationMs: totalMs,
            payload: [
                "trigger": trigger,
                "is_healthy_fast_path": true,
                "active_signals": [String](),
                "verdict": verdict,
                "trace": trace.map {
                    ["stage": $0.stage, "source": $0.source, "duration_ms": $0.durationMs, "summary": $0.summary]
                }
            ]
        )
        return PipelineEvaluation(
            runID: runID,
            snapshot: snapshot,
            signals: [],
            evidence: ParsedEvidence(),
            eligibleFixes: [],
            assessment: assessment,
            trace: trace,
            isHealthyFastPath: true,
            totalMs: totalMs
        )
    }

    // MARK: - Fix Execution + Pre-Fix RevertStateStore + Post-Fix Verification

    public func applyFix(
        _ fix: CatalogFix,
        optionID: String? = nil,
        revert: Bool = false,
        snapshot: HealthSnapshot,
        runPostFixLiveCheck: Bool = true,
        allowAFMOnDivergence: Bool? = nil
    ) async -> FixExecutionOutcome {
        while phase != .idle {
            await withCheckedContinuation { cont in
                pendingFixWaiters.append(cont)
            }
        }
        phase = .executingFix(fixID: fix.id)

        let runID = RunID.make()
        let revertSnap: RevertSnapshot?
        if revert {
            revertSnap = await RevertStateStore.shared.snapshot(for: fix.id, serviceName: snapshot.serviceName)
        } else {
            revertSnap = await RevertStateStore.shared.capture(
                for: fix,
                serviceName: snapshot.serviceName,
                interfaceName: snapshot.targetInterface
            )
        }

        let res = await CommandExecutor.execute(
            fix,
            optionID: optionID,
            revert: revert,
            targetService: snapshot.serviceName,
            targetInterface: snapshot.targetInterface,
            revertSnapshot: revertSnap,
            runID: runID
        )

        if revert && res.succeeded {
            await RevertStateStore.shared.clear(fixID: fix.id, serviceName: snapshot.serviceName)
        }

        let disruptiveFixes: Set<String> = ["wifi_soft_bounce", "eth_soft_bounce", "dhcp_renew_en0", "dhcp_bootp_reset_en0", "captive_full_reset"]
        if runPostFixLiveCheck && res.succeeded && disruptiveFixes.contains(fix.id) {
            let iface = snapshot.targetInterface
            for _ in 0..<12 {
                let ipOut = await Shell.run("/usr/sbin/ipconfig", ["getifaddr", iface], timeout: 1.0).output.trimmingCharacters(in: .whitespacesAndNewlines)
                let gwOut = await Shell.run("/usr/sbin/ipconfig", ["getoption", iface, "router"], timeout: 1.0).output.trimmingCharacters(in: .whitespacesAndNewlines)
                if !ipOut.isEmpty && !gwOut.isEmpty { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }

        if runPostFixLiveCheck, res.succeeded, let probeID = fix.verifyProbeId,
           let probeFix = OptimizationCatalog.shared.fix(withID: probeID),
           probeFix.isSafeAutomatedProbe {
            _ = await CommandExecutor.execute(probeFix, targetService: snapshot.serviceName, targetInterface: snapshot.targetInterface, runID: runID, asProbe: true)
        }

        let after = if runPostFixLiveCheck { await HealthEngine.check() } else { snapshot }
        if runPostFixLiveCheck {
            Self.logSnapshotDataEvent(after, trigger: "post_fix_after", runID: runID, durationMs: nil)
        }
        let deltas = MetricDelta.compare(snapshot, after)
        let remaining = (lastEvaluation?.eligibleFixes ?? []).map(\.id).filter { $0 != fix.id }

        let verification: PostFixVerificationResult
        if res.succeeded {
            verification = await PostFixEvaluator.evaluate(
                fix: fix,
                optionID: optionID,
                hasCapturedRevert: !revert && revertSnap != nil,
                before: snapshot,
                after: after,
                deltas: deltas,
                remainingEligibleIDs: remaining,
                allowAFMOnDivergence: allowAFMOnDivergence ?? runPostFixLiveCheck,
                runID: runID
            )
        } else {
            verification = PostFixVerificationResult(
                verdict: "keep",
                summary: "Execution note: \(res.output)",
                nextFixID: nil,
                deltaSummary: PostFixEvaluator.deltaSummary(before: snapshot, after: after),
                isAFM: false,
                outcomeKind: "unchanged"
            )
        }

        NetPilotLogger.shared.log(res.succeeded ? .info : .warn, .exec, run: runID, fields: [
            LogField("event", "fix_delta"),
            LogField("id", fix.id),
            LogField("outcome", verification.outcomeKind),
            LogField("delta", verification.deltaSummary),
        ])

        await finishPhaseAndDrain()
        return FixExecutionOutcome(
            runID: runID,
            commandResult: res,
            beforeSnapshot: snapshot,
            afterSnapshot: after,
            deltas: deltas,
            verification: verification,
            revertSnapshot: revertSnap
        )
    }

    // MARK: - Explicit Detached Wi-Fi Scanning (Never Called During Polling, Triage, or Chat)

    public func scanNearbyNetworks(
        currentSnapshot: HealthSnapshot,
        overrideCandidates: [NetworkScanCandidate]? = nil
    ) async -> AutoNetworkPlan? {
        guard case .idle = phase else { return nil }
        phase = .scanningWiFi

        let candidates: [NetworkScanCandidate]
        if let overrideCandidates {
            candidates = overrideCandidates
        } else {
            candidates = await Task.detached(priority: .userInitiated) {
                await AutoNetworkAdvisor.scanNetworksAsync()
            }.value
        }

        let plan = await AutoNetworkAdvisor.decideLogicalOrder(current: currentSnapshot, candidates: candidates)
        NetPilotLogger.shared.logDataEvent(
            category: .roam,
            event: "wifi_scan_completed",
            payload: [
                "candidate_count": candidates.count,
                "prioritized_ssids": plan.candidates.map(\.ssid),
                "action": plan.action,
                "target_ssid": plan.targetSSID ?? "",
                "source": plan.source.rawValue
            ]
        )
        await finishPhaseAndDrain()
        return plan
    }

    public static func logSnapshotDataEvent(
        _ s: HealthSnapshot,
        trigger: String,
        runID: String? = nil,
        durationMs: Double? = nil
    ) {
        var payload: [String: Any] = [
            "trigger": trigger,
            "transport": s.transport.rawValue,
            "grade": s.grade.rawValue,
            "headline": s.headline,
            "interface": s.interface,
            "service_name": s.serviceName,
            "ip": s.ip ?? "",
            "router": s.router ?? "",
            "router_mac": s.routerMAC ?? "",
            "dns_servers": s.dnsServers,
            "custom_dns": s.customDNS,
            "web_reachable": s.webReachable,
            "captive_portal": s.captivePortal ?? false,
            "resolver": [
                "is_benign_overlay": s.resolver.isBenignExpectedOverlay,
                "overlay_name": s.resolver.overlayName ?? "",
                "vpn_interfaces": s.resolver.activeVPNInterfaces
            ],
            "issues": s.issues.map(\.title)
        ]
        if let l = s.latencyMs { payload["latency_ms"] = l }
        if let j = s.jitterMs { payload["jitter_ms"] = j }
        if let p = s.lossPct { payload["loss_pct"] = p }
        if let d = s.dnsSystemMs { payload["dns_system_ms"] = d }
        if let w = s.wifi {
            payload["wifi"] = [
                "ssid": w.ssid ?? "",
                "bssid": w.bssid ?? "",
                "rssi": w.rssi,
                "noise": w.noise,
                "channel": w.channel,
                "band": w.band,
                "tx_rate_mbps": w.txRateMbps,
                "power_on": w.powerOn
            ]
        }
        if let e = s.ethernetMetrics {
            payload["ethernet"] = [
                "bsd_device": e.bsdDevice,
                "is_active": e.isActive,
                "link_speed_mbps": e.linkSpeedMbps ?? 0,
                "duplex": e.duplex,
                "error_delta": e.totalErrorDelta
            ]
        }
        NetPilotLogger.shared.logDataEvent(
            category: .telemetry,
            event: "snapshot_collected",
            runID: runID,
            durationMs: durationMs,
            payload: payload
        )
    }
}
