import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum GatePriority: Sendable {
    case interactive
    case background
}

public actor AFMInferenceGate {
    public static let shared = AFMInferenceGate()

    private var activeLease: UUID? = nil

    public init() {}

    public func tryEnter() -> Bool {
        guard activeLease == nil else { return false }
        activeLease = UUID()
        return true
    }

    public func exit() {
        activeLease = nil
    }

    public func acquire(priority: GatePriority, waitUpTo: Duration = .seconds(1.5)) async -> UUID? {
        if activeLease == nil {
            let id = UUID()
            activeLease = id
            return id
        }
        guard priority == .interactive, waitUpTo > .zero else {
            return nil
        }
        let deadline = ContinuousClock.now + waitUpTo
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return nil }
            if activeLease == nil {
                let id = UUID()
                activeLease = id
                return id
            }
        }
        return nil
    }

    public func release(_ leaseID: UUID) {
        if activeLease == leaseID {
            activeLease = nil
        }
    }

    public func withLease<T: Sendable>(
        priority: GatePriority = .interactive,
        waitUpTo: Duration = .seconds(1.5),
        deadline: TimeInterval,
        operation: @Sendable @escaping () async throws -> T
    ) async -> (value: T?, gateBusy: Bool, error: Error?) {
        guard let leaseID = await acquire(priority: priority, waitUpTo: waitUpTo) else {
            return (nil, true, nil)
        }
        let errBox = LeaseErrorBox()
        let result: T? = await withDeadline(deadline) {
            do {
                return try await operation()
            } catch {
                errBox.set(error)
                throw error
            }
        }
        release(leaseID)
        return (result, false, errBox.get())
    }
}

private final class LeaseErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var err: Error?
    func set(_ e: Error) {
        lock.lock()
        err = e
        lock.unlock()
    }
    func get() -> Error? {
        lock.lock()
        defer { lock.unlock() }
        return err
    }
}

public struct AFMErrorClassification: Sendable, Equatable {
    public let errorKind: String
    public let tokenCount: Int?
    public let contextSize: Int?

    public init(errorKind: String, tokenCount: Int? = nil, contextSize: Int? = nil) {
        self.errorKind = errorKind
        self.tokenCount = tokenCount
        self.contextSize = contextSize
    }
}

public enum AFMErrorClassifier {
    public static func classify(_ error: Error?) -> AFMErrorClassification {
        guard let error else {
            return AFMErrorClassification(errorKind: "timeout")
        }
        #if canImport(FoundationModels)
        if #available(macOS 27.0, *) {
            if let lmErr = error as? LanguageModelError {
                switch lmErr {
                case .contextSizeExceeded:
                    return AFMErrorClassification(errorKind: "context_size_exceeded")
                case .guardrailViolation:
                    return AFMErrorClassification(errorKind: "guardrail_violation")
                case .refusal:
                    return AFMErrorClassification(errorKind: "refusal")
                case .rateLimited:
                    return AFMErrorClassification(errorKind: "rate_limited")
                case .unsupportedCapability:
                    return AFMErrorClassification(errorKind: "unsupported_capability")
                case .timeout:
                    return AFMErrorClassification(errorKind: "timeout")
                case .unsupportedTranscriptContent:
                    return AFMErrorClassification(errorKind: "unsupported_transcript_content")
                case .unsupportedGenerationGuide:
                    return AFMErrorClassification(errorKind: "unsupported_generation_guide")
                case .unsupportedLanguageOrLocale:
                    return AFMErrorClassification(errorKind: "unsupported_language_or_locale")
                @unknown default:
                    return AFMErrorClassification(errorKind: "language_model_error")
                }
            }
        }
        if #available(macOS 26.0, *) {
            if let genErr = error as? LanguageModelSession.GenerationError {
                switch genErr {
                case .exceededContextWindowSize:
                    return AFMErrorClassification(errorKind: "context_size_exceeded")
                case .guardrailViolation:
                    return AFMErrorClassification(errorKind: "guardrail_violation")
                case .refusal:
                    return AFMErrorClassification(errorKind: "refusal")
                default:
                    return AFMErrorClassification(errorKind: "generation_error")
                }
            }
        }
        #endif
        let desc = error.localizedDescription.lowercased()
        if desc.contains("timeout") || desc.contains("timed out") {
            return AFMErrorClassification(errorKind: "timeout")
        }
        if desc.contains("rate") {
            return AFMErrorClassification(errorKind: "rate_limited")
        }
        return AFMErrorClassification(errorKind: "error")
    }
}
