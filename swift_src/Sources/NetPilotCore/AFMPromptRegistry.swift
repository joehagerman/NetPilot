import Foundation
import CryptoKit

public struct AFMPromptSpec: Codable, Sendable {
    public let maxTokens: Int
    public let systemInstruction: String
    public let userTemplate: String
}

public struct AFMPromptDefaults: Codable, Sendable {
    public let maxCandidateFixes: Int
    public let maxVisibleSsids: Int
    public let triageDeadlineSeconds: Double

    public init(maxCandidateFixes: Int = 8, maxVisibleSsids: Int = 8, triageDeadlineSeconds: Double = 10.0) {
        self.maxCandidateFixes = maxCandidateFixes
        self.maxVisibleSsids = maxVisibleSsids
        self.triageDeadlineSeconds = triageDeadlineSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case maxCandidateFixes, maxVisibleSsids, triageDeadlineSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.maxCandidateFixes = try c.decodeIfPresent(Int.self, forKey: .maxCandidateFixes) ?? 8
        self.maxVisibleSsids = try c.decodeIfPresent(Int.self, forKey: .maxVisibleSsids) ?? 8
        self.triageDeadlineSeconds = try c.decodeIfPresent(Double.self, forKey: .triageDeadlineSeconds) ?? 10.0
    }
}

public struct AFMPromptRegistryFile: Codable, Sendable {
    public let schemaVersion: String
    public let defaults: AFMPromptDefaults
    public let prompts: [String: AFMPromptSpec]
}

/// Hot-reloadable prompt registry reading `~/.netpilot/afm_prompts.json` (schema >= 2.0.0) first,
/// falling back to the bundled/repo `afm_prompts.json`, cached by mtime.
/// Uses single-pass placeholder substitution so JSON braces `{...}` inside values are never clobbering.
public final class AFMPromptRegistry: @unchecked Sendable {
    public static let shared = AFMPromptRegistry()

    public static let requiredSchemaPrefix = "2."

    private let lock = NSLock()
    private var cachedURL: URL?
    private var cachedMTime: Date?
    private var cachedRegistry: AFMPromptRegistryFile?

    public let userPromptsURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".netpilot/afm_prompts.json")

    private init() {}

    private func candidateURLs() -> [URL] {
        var urls: [URL] = []
        let fm = FileManager.default
        if !NetPilotLogger.isRunningTests && fm.fileExists(atPath: userPromptsURL.path) {
            urls.append(userPromptsURL)
        }
        if let bundled = Bundle.main.url(forResource: "afm_prompts", withExtension: "json") {
            urls.append(bundled)
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        for repoCandidate in [
            cwd.appendingPathComponent("afm_prompts.json"),
            cwd.deletingLastPathComponent().appendingPathComponent("afm_prompts.json"),
        ] where fm.fileExists(atPath: repoCandidate.path) {
            urls.append(repoCandidate)
        }
        return urls
    }

    private static func decodeValidatedFile(at url: URL) -> AFMPromptRegistryFile? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            NetPilotLogger.shared.log(.error, .config, "afm_prompts_read_failed", fields: [
                LogField("path", url.path),
                LogField("error", String(describing: error)),
            ])
            return nil
        }

        let decoded: AFMPromptRegistryFile
        do {
            decoded = try JSONDecoder().decode(AFMPromptRegistryFile.self, from: data)
        } catch {
            NetPilotLogger.shared.log(.error, .config, "afm_prompts_decode_failed", fields: [
                LogField("path", url.path),
                LogField("error", String(describing: error)),
            ])
            return nil
        }

        guard decoded.schemaVersion.hasPrefix(requiredSchemaPrefix) else {
            NetPilotLogger.shared.log(.error, .config, "afm_prompts_unsupported_schema", fields: [
                LogField("path", url.path),
                LogField("schemaVersion", decoded.schemaVersion),
            ])
            return nil
        }
        return decoded
    }

    public func load(from explicitURL: URL? = nil) -> AFMPromptRegistryFile? {
        if let explicitURL {
            return Self.decodeValidatedFile(at: explicitURL)
        }

        lock.lock()
        defer { lock.unlock() }

        for url in candidateURLs() {
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if cachedURL == url, cachedMTime == mtime, let cachedRegistry {
                return cachedRegistry
            }
            guard let decoded = Self.decodeValidatedFile(at: url) else {
                continue
            }
            cachedURL = url
            cachedMTime = mtime
            cachedRegistry = decoded
            NetPilotLogger.shared.logConfigLoaded(name: "afm_prompts.json", url: url, count: decoded.prompts.count, countKey: "prompts")
            return decoded
        }
        return cachedRegistry
    }

    public func spec(for promptKey: String, explicitURL: URL? = nil) -> AFMPromptSpec? {
        if let explicitURL {
            if let s = load(from: explicitURL)?.prompts[promptKey] {
                return s
            }
            return bundledFallbackSpec(for: promptKey, overridePath: explicitURL.path)
        }
        if let s = load()?.prompts[promptKey] {
            return s
        }
        return bundledFallbackSpec(for: promptKey, overridePath: userPromptsURL.path)
    }

    private func bundledFallbackSpec(for promptKey: String, overridePath: String) -> AFMPromptSpec? {
        let fm = FileManager.default
        var fallbackURLs: [URL] = []
        if let bundled = Bundle.main.url(forResource: "afm_prompts", withExtension: "json") {
            fallbackURLs.append(bundled)
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        for repoCandidate in [
            cwd.appendingPathComponent("afm_prompts.json"),
            cwd.deletingLastPathComponent().appendingPathComponent("afm_prompts.json"),
        ] where fm.fileExists(atPath: repoCandidate.path) {
            fallbackURLs.append(repoCandidate)
        }
        for url in fallbackURLs {
            if let spec = Self.decodeValidatedFile(at: url)?.prompts[promptKey] {
                NetPilotLogger.shared.log(.warn, .config, "afm_prompts_stale_override_fallback", fields: [
                    LogField("key", promptKey),
                    LogField("override", overridePath),
                    LogField("fallback", url.path),
                ])
                return spec
            }
        }
        return nil
    }

    public func defaults() -> AFMPromptDefaults? {
        load()?.defaults
    }

    /// Single-pass template renderer: matches `{placeholder}` tokens once in `template` and substitutes
    /// values without ever rescanning substituted content (preventing `{word}` JSON brace clobbering).
    public static func renderTemplate(_ template: String, values: [String: String], promptName: String = "inline") -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\{([a-zA-Z0-9_]+)\}"#) else {
            return template
        }
        let nsTemplate = template as NSString
        let matches = regex.matches(in: template, range: NSRange(location: 0, length: nsTemplate.length))
        guard !matches.isEmpty else { return template }

        var result = ""
        var cursor = 0
        var missingKeys: [String] = []

        for match in matches {
            let fullRange = match.range(at: 0)
            let keyRange = match.range(at: 1)
            if fullRange.location > cursor {
                result += nsTemplate.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
            }
            let key = nsTemplate.substring(with: keyRange)
            if let rawVal = values[key] {
                let trimmed = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
                result += trimmed.isEmpty ? "None" : rawVal
            } else {
                missingKeys.append(key)
                result += "None"
            }
            cursor = fullRange.location + fullRange.length
        }

        if cursor < nsTemplate.length {
            result += nsTemplate.substring(from: cursor)
        }

        if !missingKeys.isEmpty {
            NetPilotLogger.shared.log(.warn, .config, "prompt_placeholder_missing", fields: [
                LogField("prompt", promptName),
                LogField("missing", LogFmt.list(missingKeys)),
            ])
        }

        return result
    }

    public struct RenderedPrompt: Sendable, Equatable {
        public let system: String
        public let user: String
        public let maxTokens: Int
        public let promptSHA256: String

        public init(system: String, user: String, maxTokens: Int, promptSHA256: String) {
            self.system = system
            self.user = user
            self.maxTokens = maxTokens
            self.promptSHA256 = promptSHA256
        }
    }

    public static func promptSHA256(system: String, userTemplate: String) -> String {
        let combined = system + "\n---\n" + userTemplate
        let digest = SHA256.hash(data: Data(combined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func render(_ promptKey: String, values: [String: String], from explicitURL: URL? = nil) -> (system: String, user: String, maxTokens: Int)? {
        guard let versioned = renderVersioned(promptKey, values: values, from: explicitURL) else { return nil }
        return (versioned.system, versioned.user, versioned.maxTokens)
    }

    public func renderVersioned(_ promptKey: String, values: [String: String], from explicitURL: URL? = nil) -> RenderedPrompt? {
        guard let spec = spec(for: promptKey, explicitURL: explicitURL) else { return nil }
        let body = Self.renderTemplate(spec.userTemplate, values: values, promptName: promptKey)
        let sha = Self.promptSHA256(system: spec.systemInstruction, userTemplate: spec.userTemplate)
        return RenderedPrompt(
            system: spec.systemInstruction,
            user: body,
            maxTokens: spec.maxTokens,
            promptSHA256: sha
        )
    }
}
