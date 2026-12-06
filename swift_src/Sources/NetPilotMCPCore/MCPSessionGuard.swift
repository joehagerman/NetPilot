import Foundation
import NetPilotCore

public struct MCPServerPolicy: Sendable, Equatable {
    public var maxPrivilege: PrivilegeLevel
    public var redactOutput: Bool
    public var allowWiFiScan: Bool
    public var diagnosisTTLSeconds: TimeInterval
    public var planTTLSeconds: TimeInterval

    public init(
        maxPrivilege: PrivilegeLevel = .none,
        redactOutput: Bool = true,
        allowWiFiScan: Bool = false,
        diagnosisTTLSeconds: TimeInterval = 120,
        planTTLSeconds: TimeInterval = 60
    ) {
        self.maxPrivilege = maxPrivilege
        self.redactOutput = redactOutput
        self.allowWiFiScan = allowWiFiScan
        self.diagnosisTTLSeconds = diagnosisTTLSeconds
        self.planTTLSeconds = planTTLSeconds
    }
}

public enum MCPGuardError: LocalizedError, Sendable, Equatable {
    case invalidOrExpiredToken(String)
    case fixNotEligible(String)
    case optionNotEligible(fixID: String, optionID: String)
    case privilegeExceeded(fixID: String, required: PrivilegeLevel, maxAllowed: PrivilegeLevel)
    case unsafeCommandBlocked(String)
    case transportDrifted(expected: String, actual: String)
    case revertCaptureRequiredButUnavailable(String)
    case revertSnapshotNotFound(String)
    case probeNotAllowed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidOrExpiredToken(let tok):
            return "Invalid or expired token '\(tok)'. Run netpilot_diagnose (or netpilot_plan_fix) again."
        case .fixNotEligible(let id):
            return "Fix '\(id)' is not eligible under FixEligibilityEngine for the diagnosed snapshot."
        case .optionNotEligible(let fixID, let optionID):
            return "Option '\(optionID)' is not eligible for fix '\(fixID)'."
        case .privilegeExceeded(let id, let req, let maxAllowed):
            return "Fix '\(id)' requires privilege '\(req.rawValue)', exceeding server policy ceiling '\(maxAllowed.rawValue)'."
        case .unsafeCommandBlocked(let id):
            return "Command for '\(id)' failed FixCatalogValidator.isSafeCommand."
        case .transportDrifted(let expected, let actual):
            return "Active network target drifted since planning (expected \(expected), got \(actual)). Re-diagnose before applying."
        case .revertCaptureRequiredButUnavailable(let id):
            return "Fix '\(id)' requires pre-fix RevertStateStore capture, which failed or returned nil; aborting without mutating OS."
        case .revertSnapshotNotFound(let id):
            return "No RevertStateStore baseline snapshot found for '\(id)'."
        case .probeNotAllowed(let id):
            return "Probe '\(id)' is not a read-only privilege=none diagnostic probe."
        }
    }
}

public struct PlannedFix: Sendable {
    public let planToken: String
    public let diagnosisToken: String
    public let fix: CatalogFix
    public let resolvedOptionID: String?
    public let commandPreview: String
    public let privilegeTier: PrivilegeLevel
    public let requiresRevertCapture: Bool
    public let snapshot: HealthSnapshot
    public let target: ActiveNetworkTarget?
    public let mintedAt: Date
}

public actor MCPSessionGuard {
    public nonisolated let policy: MCPServerPolicy

    private struct DiagnosisRecord {
        let evaluation: PipelineEvaluation
        let target: ActiveNetworkTarget?
        let mintedAt: Date
    }

    private var diagnoses: [String: DiagnosisRecord] = [:]
    private var plans: [String: PlannedFix] = [:]

    public init(policy: MCPServerPolicy = MCPServerPolicy()) {
        self.policy = policy
    }

    private func pruneExpired(now: Date = Date()) {
        diagnoses = diagnoses.filter { now.timeIntervalSince($0.value.mintedAt) <= policy.diagnosisTTLSeconds }
        plans = plans.filter { now.timeIntervalSince($0.value.mintedAt) <= policy.planTTLSeconds }
    }

    private static func makeToken(prefix: String) -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
        return "\(prefix)_\(hex)"
    }

    public func mintDiagnosisToken(
        evaluation: PipelineEvaluation,
        targetOverride: ActiveNetworkTarget? = nil,
        mintedAt: Date = Date()
    ) -> String {
        pruneExpired(now: mintedAt)
        let token = Self.makeToken(prefix: "diag")
        let target = targetOverride ?? evaluation.snapshot.activeTarget
        diagnoses[token] = DiagnosisRecord(evaluation: evaluation, target: target, mintedAt: mintedAt)
        return token
    }

    public func planFix(
        diagnosisToken: String,
        fixID: String,
        optionID: String? = nil,
        now: Date = Date()
    ) throws -> PlannedFix {
        pruneExpired(now: now)
        guard let diag = diagnoses[diagnosisToken] else {
            throw MCPGuardError.invalidOrExpiredToken(diagnosisToken)
        }
        guard let fix = diag.evaluation.eligibleFixes.first(where: { $0.id == fixID }) else {
            throw MCPGuardError.fixNotEligible(fixID)
        }
        guard fix.privilegeTier.rank <= policy.maxPrivilege.rank else {
            throw MCPGuardError.privilegeExceeded(fixID: fix.id, required: fix.privilegeTier, maxAllowed: policy.maxPrivilege)
        }

        var resolvedOptID: String? = nil
        if let opts = fix.options, !opts.isEmpty {
            if let reqOpt = optionID?.trimmingCharacters(in: .whitespacesAndNewlines), !reqOpt.isEmpty {
                guard opts.contains(where: { $0.id == reqOpt }) else {
                    throw MCPGuardError.optionNotEligible(fixID: fix.id, optionID: reqOpt)
                }
                resolvedOptID = reqOpt
            } else {
                resolvedOptID = fix.defaultOptionId ?? opts.first?.id
            }
        }

        let snap = diag.evaluation.snapshot
        let rawCmd = fix.resolvedCommand(optionID: resolvedOptID, revert: false)
        let substitutedCmd = CommandExecutor.previewSubstitutedCommand(
            fix,
            optionID: resolvedOptID,
            revert: false,
            targetService: snap.serviceName,
            targetInterface: snap.targetInterface
        )
        guard !rawCmd.isEmpty,
              FixCatalogValidator.isSafeCommand(rawCmd),
              FixCatalogValidator.isSafeCommand(substitutedCmd) else {
            throw MCPGuardError.unsafeCommandBlocked(fix.id)
        }

        let preview = policy.redactOutput
            ? MCPRedactor.redactCommandPreview(substitutedCmd, snapshot: snap)
            : substitutedCmd

        let planToken = Self.makeToken(prefix: "plan")
        let requiresCapture = RevertStateStore.effectiveCaptureMode(for: fix) != nil
        let planned = PlannedFix(
            planToken: planToken,
            diagnosisToken: diagnosisToken,
            fix: fix,
            resolvedOptionID: resolvedOptID,
            commandPreview: preview,
            privilegeTier: fix.privilegeTier,
            requiresRevertCapture: requiresCapture,
            snapshot: snap,
            target: diag.target,
            mintedAt: now
        )
        plans[planToken] = planned
        return planned
    }

    public typealias FixExecutor = @Sendable (PlannedFix) async -> FixExecutionOutcome
    public typealias RevertCaptureProvider = @Sendable (CatalogFix, String, String) async -> RevertSnapshot?

    public func applyPlannedFix(
        planToken: String,
        now: Date = Date(),
        liveTargetProvider: @Sendable () -> ActiveNetworkTarget? = { NetworkTargetResolver.shared.resolveActiveTarget() },
        revertCaptureProvider: RevertCaptureProvider = { fix, svc, iface in
            await RevertStateStore.shared.capture(for: fix, serviceName: svc, interfaceName: iface)
        },
        executor: FixExecutor = { planned in
            await DiagnosticPipeline.shared.applyFix(
                planned.fix,
                optionID: planned.resolvedOptionID,
                revert: false,
                snapshot: planned.snapshot,
                runPostFixLiveCheck: true,
                allowAFMOnDivergence: false
            )
        }
    ) async throws -> FixExecutionOutcome {
        // Atomic single-use consumption before pruning/checks so retries can never double-execute
        guard let planned = plans.removeValue(forKey: planToken) else {
            throw MCPGuardError.invalidOrExpiredToken(planToken)
        }
        guard now.timeIntervalSince(planned.mintedAt) <= policy.planTTLSeconds else {
            throw MCPGuardError.invalidOrExpiredToken(planToken)
        }

        if let expected = planned.target {
            guard let actual = liveTargetProvider() else {
                throw MCPGuardError.transportDrifted(
                    expected: "\(expected.serviceName) (\(expected.bsdDevice), \(expected.physicalTransport.rawValue))",
                    actual: "none (offline)"
                )
            }
            if expected.bsdDevice != actual.bsdDevice
                || expected.serviceID != actual.serviceID
                || expected.physicalTransport != actual.physicalTransport {
                throw MCPGuardError.transportDrifted(
                    expected: "\(expected.serviceName) (\(expected.bsdDevice), \(expected.physicalTransport.rawValue))",
                    actual: "\(actual.serviceName) (\(actual.bsdDevice), \(actual.physicalTransport.rawValue))"
                )
            }
        }

        if planned.requiresRevertCapture {
            let captured = await revertCaptureProvider(
                planned.fix,
                planned.snapshot.serviceName,
                planned.snapshot.targetInterface
            )
            guard captured != nil else {
                throw MCPGuardError.revertCaptureRequiredButUnavailable(planned.fix.id)
            }
        }

        return await executor(planned)
    }

    public typealias SnapshotProvider = @Sendable () async -> HealthSnapshot
    public typealias RevertLookupProvider = @Sendable (String, String) async -> RevertSnapshot?
    public typealias RevertExecutor = @Sendable (CatalogFix, HealthSnapshot) async -> FixExecutionOutcome

    public func revertFix(
        fixID: String,
        serviceName: String? = nil,
        snapshotProvider: SnapshotProvider = { await HealthEngine.check() },
        revertLookup: RevertLookupProvider = { id, svc in RevertStateStore.shared.snapshot(for: id, serviceName: svc) },
        executor: RevertExecutor = { fix, snap in
            await DiagnosticPipeline.shared.applyFix(
                fix,
                revert: true,
                snapshot: snap,
                runPostFixLiveCheck: true,
                allowAFMOnDivergence: false
            )
        }
    ) async throws -> FixExecutionOutcome {
        guard let fix = OptimizationCatalog.shared.fix(withID: fixID) else {
            throw MCPGuardError.revertSnapshotNotFound(fixID)
        }
        guard fix.privilegeTier.rank <= policy.maxPrivilege.rank else {
            throw MCPGuardError.privilegeExceeded(fixID: fix.id, required: fix.privilegeTier, maxAllowed: policy.maxPrivilege)
        }
        let snap = await snapshotProvider()
        let targetService = (serviceName?.isEmpty == false ? serviceName! : snap.serviceName)
        guard let saved = await revertLookup(fixID, targetService),
              let restoreCmd = saved.restorationCommand(),
              FixCatalogValidator.isSafeCommand(restoreCmd) else {
            throw MCPGuardError.revertSnapshotNotFound(fixID)
        }

        var revertTargetSnap = snap
        revertTargetSnap.serviceName = saved.serviceName
        revertTargetSnap.interface = saved.interfaceName

        return await executor(fix, revertTargetSnap)
    }

    public func validateProbe(probeID: String) throws -> CatalogFix {
        guard let fix = OptimizationCatalog.shared.fix(withID: probeID),
              fix.isSafeAutomatedProbe,
              FixCatalogValidator.isSafeCommand(fix.resolvedCommand()) else {
            throw MCPGuardError.probeNotAllowed(probeID)
        }
        return fix
    }
}
