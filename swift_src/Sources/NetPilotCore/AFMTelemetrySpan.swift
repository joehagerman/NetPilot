import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct AFMTelemetrySpan: Sendable {
    public let schemaVersion: String = "1.0"
    public let app: String = "netpilot"
    public let traceID: String
    public let spanID: String
    public let parentSpanID: String?
    public let stage: String
    public let promptKey: String
    public let promptSHA256: String

    public let modelVariant: String
    public let contextSize: Int
    public let inTokens: Int
    public let cachedTokens: Int
    public let outTokens: Int
    public let maxTokens: Int
    public let tokensEstimated: Bool

    public let ttftMs: Double?
    public let durationMs: Double
    public let gateWaitMs: Double

    public let errorKind: String?
    public let fallbackUsed: Bool

    // Optional Guardrail ("Protect") fields
    public var inputGuardFlagged: Bool?
    public var inputGuardReasons: [String]?
    public var rawFixCount: Int?
    public var validFixCount: Int?
    public var hallucinatedFixIDs: [String]?
    public var hallucinatedOptionIDs: [String]?
    public var hallucinatedDossierSections: [String]?
    public var benignOverlayViolation: Bool?
    public var silentTruncationSuspected: Bool?

    public var contextUtilization: Double {
        guard contextSize > 0 else { return 0 }
        return Double(inTokens + outTokens) / Double(contextSize)
    }

    public var truncated: Bool {
        guard maxTokens > 2 else { return false }
        return outTokens >= (maxTokens - 2)
    }

    public var tokensPerSec: Double {
        guard durationMs > 0, outTokens > 0 else { return 0 }
        return Double(outTokens) / (durationMs / 1000.0)
    }

    public init(
        traceID: String,
        spanID: String = UUID().uuidString,
        parentSpanID: String? = nil,
        stage: String,
        promptKey: String,
        promptSHA256: String,
        modelVariant: String = AFMTelemetryEmitter.currentModelVariant(),
        contextSize: Int = AFMTelemetryEmitter.currentContextSize(),
        inTokens: Int,
        cachedTokens: Int = 0,
        outTokens: Int,
        maxTokens: Int,
        tokensEstimated: Bool = false,
        ttftMs: Double? = nil,
        durationMs: Double,
        gateWaitMs: Double = 0,
        errorKind: String? = nil,
        fallbackUsed: Bool = false,
        inputGuardFlagged: Bool? = nil,
        inputGuardReasons: [String]? = nil,
        rawFixCount: Int? = nil,
        validFixCount: Int? = nil,
        hallucinatedFixIDs: [String]? = nil,
        hallucinatedOptionIDs: [String]? = nil,
        hallucinatedDossierSections: [String]? = nil,
        benignOverlayViolation: Bool? = nil,
        silentTruncationSuspected: Bool? = nil
    ) {
        self.traceID = traceID
        self.spanID = spanID
        self.parentSpanID = parentSpanID
        self.stage = stage
        self.promptKey = promptKey
        self.promptSHA256 = promptSHA256
        self.modelVariant = modelVariant
        self.contextSize = contextSize
        self.inTokens = inTokens
        self.cachedTokens = cachedTokens
        self.outTokens = outTokens
        self.maxTokens = maxTokens
        self.tokensEstimated = tokensEstimated
        self.ttftMs = ttftMs
        self.durationMs = durationMs
        self.gateWaitMs = gateWaitMs
        self.errorKind = errorKind
        self.fallbackUsed = fallbackUsed
        self.inputGuardFlagged = inputGuardFlagged
        self.inputGuardReasons = inputGuardReasons
        self.rawFixCount = rawFixCount
        self.validFixCount = validFixCount
        self.hallucinatedFixIDs = hallucinatedFixIDs
        self.hallucinatedOptionIDs = hallucinatedOptionIDs
        self.hallucinatedDossierSections = hallucinatedDossierSections
        self.benignOverlayViolation = benignOverlayViolation
        self.silentTruncationSuspected = silentTruncationSuspected
    }

    public func toPayload() -> [String: Any] {
        var payload: [String: Any] = [
            "schema_version": schemaVersion,
            "app": app,
            "trace_id": traceID,
            "span_id": spanID,
            "stage": stage,
            "prompt_key": promptKey,
            "prompt_sha256": promptSHA256,
            "model_variant": modelVariant,
            "context_size": contextSize,
            "in_tokens": inTokens,
            "cached_tokens": cachedTokens,
            "out_tokens": outTokens,
            "max_tokens": maxTokens,
            "tokens_estimated": tokensEstimated,
            "context_utilization": (contextUtilization * 10000).rounded() / 10000,
            "truncated": truncated,
            "duration_ms": (durationMs * 100).rounded() / 100,
            "tokens_per_sec": (tokensPerSec * 100).rounded() / 100,
            "gate_wait_ms": (gateWaitMs * 100).rounded() / 100,
            "thermal_state": AFMTelemetryEmitter.thermalStateString(),
            "low_power_mode": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "os_version": ProcessInfo.processInfo.operatingSystemVersionString,
            "fallback_used": fallbackUsed
        ]
        if let parentSpanID { payload["parent_span_id"] = parentSpanID }
        if let ttftMs { payload["ttft_ms"] = (ttftMs * 100).rounded() / 100 }
        if let errorKind { payload["error_kind"] = errorKind }
        if let inputGuardFlagged { payload["input_guard_flagged"] = inputGuardFlagged }
        if let inputGuardReasons, !inputGuardReasons.isEmpty {
            payload["input_guard_reasons"] = inputGuardReasons
        }
        if let rawFixCount { payload["raw_fix_count"] = rawFixCount }
        if let validFixCount { payload["valid_fix_count"] = validFixCount }
        if let hallucinatedFixIDs, !hallucinatedFixIDs.isEmpty {
            payload["hallucinated_fix_ids"] = hallucinatedFixIDs
        }
        if let hallucinatedOptionIDs, !hallucinatedOptionIDs.isEmpty {
            payload["hallucinated_option_ids"] = hallucinatedOptionIDs
        }
        if let hallucinatedDossierSections, !hallucinatedDossierSections.isEmpty {
            payload["hallucinated_dossier_sections"] = hallucinatedDossierSections
        }
        if let benignOverlayViolation { payload["benign_overlay_violation"] = benignOverlayViolation }
        if let silentTruncationSuspected { payload["silent_truncation_suspected"] = silentTruncationSuspected }
        return payload
    }
}

public enum AFMTelemetryEmitter {
    public static func emit(_ span: AFMTelemetrySpan, logger: NetPilotLogger = .shared) {
        logger.logDataEvent(
            category: .afm,
            event: "afm_span",
            runID: span.traceID,
            durationMs: span.durationMs,
            payload: span.toPayload()
        )
    }

    public static func exportTranscriptIfExtensive(
        runID: String,
        stage: String,
        entries: [[String: String]],
        logger: NetPilotLogger = .shared,
        activeSSID: String? = nil
    ) {
        guard logger.verbosity == .extensive else { return }
        let transcriptsDir = logger.logsDirectory.appendingPathComponent("transcripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: transcriptsDir, withIntermediateDirectories: true)
        let safeStage = stage.replacingOccurrences(of: "/", with: "_")
        let fileURL = transcriptsDir.appendingPathComponent("\(runID)_\(safeStage).json")

        let scrubbedEntries: [[String: String]] = entries.map { entry in
            var out: [String: String] = [:]
            for (k, v) in entry {
                out[k] = logger.redactSensitive
                    ? NetworkDossierReport.redactText(v, ssidToScrub: activeSSID)
                    : v
            }
            return out
        }

        let envelope: [String: Any] = [
            "schema_version": "1.0",
            "run_id": runID,
            "stage": stage,
            "exported_at": ISO8601DateFormatter().string(from: Date()),
            "entries": scrubbedEntries
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: envelope, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    public static func thermalStateString() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    public static func currentModelVariant() -> String {
        #if canImport(FoundationModels)
        if #available(macOS 27.0, *) {
            return String(describing: SystemLanguageModel.default.variant)
        }
        if #available(macOS 26.0, *) {
            return "system_os26"
        }
        #endif
        return "unavailable"
    }

    public static func currentContextSize() -> Int {
        #if canImport(FoundationModels)
        if #available(macOS 27.0, *) {
            return SystemLanguageModel.default.contextSize
        }
        #endif
        return 4096
    }

    public static func classifyError(_ error: Error) -> String {
        let desc = String(describing: error).lowercased()
        if desc.contains("gate_busy") || desc.contains("busy") { return "gate_busy" }
        if desc.contains("timeout") || desc.contains("timed out") { return "timeout" }
        if desc.contains("context") || desc.contains("exceededcontext") { return "context_window_exceeded" }
        if desc.contains("guardrail") { return "guardrail_violation" }
        if desc.contains("refusal") { return "refusal" }
        if desc.contains("cancel") { return "cancelled" }
        return "generation_error"
    }
}
