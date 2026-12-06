import Foundation
import os

// MARK: - Levels, categories, fields

public enum LogVerbosity: String, Codable, Sendable, CaseIterable {
    case standard
    case extensive
}

public enum LogLevel: Int, Sendable, Comparable, CaseIterable {
    case debug = 0, info, notice, warn, error

    public static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }

    /// Fixed-width (5) tag used in the human-readable log.
    public var tag: String {
        switch self {
        case .debug: "DEBUG"
        case .info: "INFO "
        case .notice: "NOTE "
        case .warn: "WARN "
        case .error: "ERROR"
        }
    }

    public var name: String { tag.trimmingCharacters(in: .whitespaces) }
}

public enum LogCategory: String, Sendable, CaseIterable {
    case lifecycle, telemetry, afm, probe, exec, roam, config

    /// Fixed-width (9) tag used in the human-readable log.
    public var tag: String { rawValue.uppercased().padding(toLength: 9, withPad: " ", startingAt: 0) }
}

public struct LogField: Sendable, Equatable {
    public let key: String
    public let value: String
    public init(_ key: String, _ value: String) { self.key = key; self.value = value }
}

// MARK: - Formatting helpers

public enum LogFmt {
    private static let localStyle = Date.VerbatimFormatStyle(
        format: "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    private static let isoStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    public static func local(_ d: Date) -> String { d.formatted(localStyle) }
    public static func iso(_ d: Date) -> String { d.formatted(isoStyle) }

    /// key=value formatting: quotes values containing whitespace, quotes or '='.
    public static func value(_ v: String) -> String {
        let needsQuote = v.isEmpty || v.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "=" })
        guard needsQuote else { return v }
        let escaped = v
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }

    /// Collapses multi-line output to one trimmed line, truncated to `max` characters.
    public static func oneLine(_ s: String, max: Int = 200) -> String {
        let collapsed = s
            .split(whereSeparator: { $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
        guard collapsed.count > max else { return collapsed }
        return String(collapsed.prefix(max - 1)) + "…"
    }

    public static func ms(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "-" }
    public static func list(_ items: [String]) -> String { "[" + items.joined(separator: ",") + "]" }
}

public enum RunID {
    /// Correlation ID with 12 hex chars, e.g. "r4f8a9c12b3d4".
    public static func make() -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        return "r" + hex
    }
}

// MARK: - Entry

public struct LogEntry: Identifiable, Sendable {
    public let id = UUID()
    public let date: Date
    public let level: LogLevel
    public let category: LogCategory
    public let runID: String?
    public let message: String
    public let durationMs: Double?
    public let fields: [LogField]

    public init(date: Date = Date(), level: LogLevel, category: LogCategory, runID: String? = nil,
                message: String = "", durationMs: Double? = nil, fields: [LogField] = []) {
        self.date = date
        self.level = level
        self.category = category
        self.runID = runID
        self.message = message
        self.durationMs = durationMs
        self.fields = fields
    }

    /// Body of the line (everything after the category tag).
    public var body: String {
        var parts: [String] = []
        if let runID { parts.append("run=\(runID)") }
        if !message.isEmpty { parts.append(message) }
        for f in fields { parts.append("\(f.key)=\(LogFmt.value(f.value))") }
        return parts.joined(separator: " ")
    }

    /// `2026-11-28 20:45:30.112 [INFO ] [LIFECYCLE] run=r4f8a key=value ...`
    public var textLine: String {
        "\(LogFmt.local(date)) [\(level.tag)] [\(category.tag)] \(body)"
    }

    /// One compact JSON object (no trailing newline).
    public var jsonLine: String {
        var obj: [String: Any] = [
            "timestamp": LogFmt.iso(date),
            "level": level.name,
            "category": category.rawValue,
            "event": message,
            "fields": Dictionary(fields.map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last })
        ]
        if let runID { obj["run_id"] = runID }
        if let durationMs { obj["duration_ms"] = (durationMs * 10).rounded() / 10 }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }
}

// MARK: - Shared in-memory hub (sync access for UI, ordering, redaction, dedupe)

final class LogHub: @unchecked Sendable {
    private let lock = NSLock()
    private var _history: [LogEntry] = []
    private var listeners: [UUID: @Sendable (LogEntry) -> Void] = [:]
    private var reportedConfigs: [String: String] = [:]
    private var _redact = true
    private let maxHistory = 3000

    var redact: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _redact }
        set { lock.lock(); _redact = newValue; lock.unlock() }
    }

    var history: [LogEntry] {
        lock.lock(); defer { lock.unlock() }
        return _history
    }

    func append(_ entry: LogEntry) {
        lock.lock()
        _history.append(entry)
        if _history.count > maxHistory { _history.removeFirst(_history.count - maxHistory + 500) }
        let current = Array(listeners.values)
        lock.unlock()
        for l in current { l(entry) }
    }

    func clear() { lock.lock(); _history.removeAll(); lock.unlock() }

    func addListener(_ l: @escaping @Sendable (LogEntry) -> Void) -> UUID {
        let id = UUID()
        lock.lock(); listeners[id] = l; lock.unlock()
        return id
    }

    func removeListener(_ id: UUID) { lock.lock(); listeners[id] = nil; lock.unlock() }

    /// Returns true if this (name, key) pair has not been reported yet.
    func markConfigReported(_ name: String, key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if reportedConfigs[name] == key { return false }
        reportedConfigs[name] = key
        return true
    }
}

// MARK: - Logger

private enum PendingWrite: Sendable {
    case entry(LogEntry)
    case flush(CheckedContinuation<Void, Never>)
}

/// Centralized, thread-safe logger. One call fans out to Apple Unified Logging,
/// a rotating human-readable log and a rotating JSONL log.
public actor NetPilotLogger {
    public static let subsystem = "computer.netpilot.app"
    public static let maxFileBytes: UInt64 = 5 * 1024 * 1024
    public static let maxRotatedFiles = 5
    private static let sensitiveKeys: Set<String> = ["ssid", "bssid", "mac", "ip", "router_mac", "target_ssid", "target_bssid", "from_ssid", "to_ssid"]

    public static let shared = NetPilotLogger(
        directory: NetPilotLogger.defaultDirectory(),
        persistSettings: !NetPilotLogger.isRunningTests
    )

    // MARK: Nonisolated (synchronous) surface

    public nonisolated let logsDirectory: URL
    public nonisolated var textLogURL: URL { logsDirectory.appendingPathComponent("netpilot.log") }
    public nonisolated var jsonLogURL: URL { logsDirectory.appendingPathComponent("netpilot.jsonl") }
    nonisolated let hub = LogHub()
    private nonisolated let continuation: AsyncStream<PendingWrite>.Continuation
    private nonisolated let osLoggers: [LogCategory: Logger]
    private nonisolated let osLogEnabled: Bool

    /// True when running under `swift test` / XCTest, so tests never touch ~/.netpilot/logs.
    public static var isRunningTests: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil || env["XCTestSessionIdentifier"] != nil {
            return true
        }
        let name = ProcessInfo.processInfo.processName.lowercased()
        if name.contains("xctest") || name.contains("swiftpm-testing") || name.contains("testing-helper") { return true }
        return CommandLine.arguments.contains { $0.hasSuffix(".xctest") || $0.contains(".xctest/") }
    }

    public static func defaultDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["NETPILOT_LOG_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        if isRunningTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("netpilot-test-logs-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".netpilot/logs", isDirectory: true)
    }

    // MARK: Actor-isolated file state

    private struct Sink {
        let url: URL
        var handle: FileHandle?
        var size: UInt64 = 0
    }
    private var textSink: Sink
    private var jsonSink: Sink

    // MARK: Structured JSONL Data Stream (dedicated .utility serial queue)
    private let dataQueue = DispatchQueue(label: "com.netpilot.data-logger", qos: .utility)
    private let dataMaxFileBytes: UInt64
    private let dataMaxTotalBytes: UInt64
    private let dataMaxRetentionDays: Int
    private let persistSettings: Bool
    private let settingsLock = NSLock()
    private nonisolated(unsafe) var _verbosity: LogVerbosity? = nil
    private nonisolated(unsafe) var _redactSensitive: Bool? = nil

    public nonisolated var redactSensitive: Bool {
        get {
            settingsLock.lock()
            defer { settingsLock.unlock() }
            if let cached = _redactSensitive { return cached }
            if persistSettings {
                if ProcessInfo.processInfo.environment["NETPILOT_LOG_REDACT"] == "0" {
                    _redactSensitive = false
                    return false
                }
                if UserDefaults.standard.object(forKey: "netpilot.redactSensitive") != nil {
                    let v = UserDefaults.standard.bool(forKey: "netpilot.redactSensitive")
                    _redactSensitive = v
                    return v
                }
            }
            _redactSensitive = true
            return true
        }
        set {
            settingsLock.lock()
            _redactSensitive = newValue
            settingsLock.unlock()
            hub.redact = newValue
            if persistSettings {
                UserDefaults.standard.set(newValue, forKey: "netpilot.redactSensitive")
            }
        }
    }

    public nonisolated var verbosity: LogVerbosity {
        get {
            settingsLock.lock()
            defer { settingsLock.unlock() }
            if let cached = _verbosity { return cached }
            if persistSettings {
                if let env = ProcessInfo.processInfo.environment["NETPILOT_LOG_VERBOSITY"]?.lowercased(),
                   let parsed = LogVerbosity(rawValue: env) {
                    _verbosity = parsed
                    return parsed
                }
                if let stored = UserDefaults.standard.string(forKey: "netpilot.logVerbosity"),
                   let parsed = LogVerbosity(rawValue: stored) {
                    _verbosity = parsed
                    return parsed
                }
            }
            _verbosity = .extensive
            return .extensive
        }
        set {
            settingsLock.lock()
            _verbosity = newValue
            settingsLock.unlock()
            if persistSettings {
                UserDefaults.standard.set(newValue.rawValue, forKey: "netpilot.logVerbosity")
            }
        }
    }

    public init(
        directory: URL,
        osLog: Bool = true,
        persistSettings: Bool = false,
        dataMaxFileBytes: UInt64 = 10 * 1024 * 1024,
        dataMaxTotalBytes: UInt64 = 50 * 1024 * 1024,
        dataMaxRetentionDays: Int = 7
    ) {
        self.logsDirectory = directory
        self.persistSettings = persistSettings
        self.dataMaxFileBytes = dataMaxFileBytes
        self.dataMaxTotalBytes = dataMaxTotalBytes
        self.dataMaxRetentionDays = dataMaxRetentionDays
        self.textSink = Sink(url: directory.appendingPathComponent("netpilot.log"))
        self.jsonSink = Sink(url: directory.appendingPathComponent("netpilot.jsonl"))
        self.osLogEnabled = osLog
        var loggers: [LogCategory: Logger] = [:]
        for c in LogCategory.allCases { loggers[c] = Logger(subsystem: Self.subsystem, category: c.rawValue) }
        self.osLoggers = loggers

        let (stream, cont) = AsyncStream<PendingWrite>.makeStream(bufferingPolicy: .unbounded)
        self.continuation = cont
        Task { [weak self] in
            for await item in stream {
                guard let self else { break }
                await self.handle(item)
            }
        }
    }

    // MARK: Public logging API

    public nonisolated func log(_ level: LogLevel, _ category: LogCategory, _ message: String = "",
                                run: String? = nil, ms: Double? = nil, fields: [LogField]) {
        let entry = LogEntry(level: level, category: category, runID: run, message: message,
                             durationMs: ms, fields: redacted(fields))
        hub.append(entry)
        continuation.yield(.entry(entry))
    }

    public nonisolated func log(_ level: LogLevel, _ category: LogCategory, _ message: String = "",
                                run: String? = nil, ms: Double? = nil,
                                _ kv: KeyValuePairs<String, String> = [:]) {
        log(level, category, message, run: run, ms: ms, fields: kv.map { LogField($0.key, $0.value) })
    }

    /// Waits until every previously logged entry has been written to disk.
    public func flush() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            continuation.yield(.flush(c))
        }
    }

    public nonisolated var history: [LogEntry] { hub.history }
    public nonisolated func clearHistory() { hub.clear() }
    public nonisolated func addListener(_ l: @escaping @Sendable (LogEntry) -> Void) -> UUID { hub.addListener(l) }
    public nonisolated func removeListener(_ id: UUID) { hub.removeListener(id) }

    public nonisolated func entryStream() -> AsyncStream<LogEntry> {
        AsyncStream { continuation in
            let id = hub.addListener { entry in
                continuation.yield(entry)
            }
            continuation.onTermination = { [hub] _ in
                hub.removeListener(id)
            }
        }
    }
    public nonisolated var redactIdentifiers: Bool {
        get { hub.redact }
        set {
            hub.redact = newValue
            settingsLock.lock()
            _redactSensitive = newValue
            settingsLock.unlock()
            if persistSettings {
                UserDefaults.standard.set(newValue, forKey: "netpilot.redactSensitive")
            }
        }
    }

    // MARK: Session + config reporting

    public nonisolated func logSessionStart(locationAuth: String) {
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "dev"
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let afmOK = AFMAdvisor.isAvailable
        var fields: [LogField] = [
            LogField("app", "NetPilot"),
            LogField("v", version),
            LogField("macOS", "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"),
            LogField("arch", Self.archName),
            LogField("chip", Self.chipModel()),
            LogField("afm", afmOK ? "available" : "unavailable"),
        ]
        if !afmOK { fields.append(LogField("afm_reason", AFMAdvisor.availability)) }
        fields.append(LogField("location_auth", locationAuth))
        fields.append(LogField("log_dir", logsDirectory.path))
        log(.info, .lifecycle, fields: fields)
        // Touch both configs so their load lines appear right after the banner.
        _ = FixCatalog.loadCustomLibrary()
        _ = AFMPromptRegistry.shared.load()
    }

    /// Logs a CONFIG line only when the file path / modification date / item count changed.
    public nonisolated func logConfigLoaded(name: String, url: URL?, count: Int, countKey: String) {
        guard let url else {
            if hub.markConfigReported(name, key: "missing") {
                log(.warn, .config, fields: [LogField("loaded", "none"), LogField("file", name), LogField("reason", "not found in ~/.netpilot or app bundle")])
            }
            return
        }
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(mtime)|\(count)"
        guard hub.markConfigReported(name, key: key) else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".netpilot").path
        let source = url.path.hasPrefix(home) ? "~/.netpilot" : "bundle"
        log(.info, .config, fields: [LogField("loaded", name), LogField(countKey, "\(count)"), LogField("source", source)])
    }

    private nonisolated static var archName: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "unsupported"
        #endif
    }

    private nonisolated static func chipModel() -> String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "Apple Silicon" }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0) == 0 else { return "Apple Silicon" }
        return String(decoding: buf.prefix { $0 != 0 }, as: UTF8.self)
    }

    // MARK: Redaction

    public nonisolated static func redactFields(_ fields: [LogField], enabled: Bool = true) -> [LogField] {
        guard enabled else { return fields }
        let knownSSIDs = fields
            .filter { ["ssid", "target_ssid", "from_ssid", "to_ssid"].contains($0.key) && !$0.value.isEmpty && !$0.value.hasPrefix("<") }
            .map(\.value)

        return fields.map { f in
            switch f.key {
            case "ssid", "target_ssid", "from_ssid", "to_ssid":
                return LogField(f.key, "<redacted-ssid>")
            case "bssid", "mac", "router_mac", "target_bssid":
                let parts = f.value.split(separator: ":")
                return parts.count == 6
                    ? LogField(f.key, "\(parts[0]):\(parts[1]):\(parts[2]):xx:xx:xx")
                    : LogField(f.key, "<redacted>")
            case "ip":
                return LogField(f.key, NetworkDossierReport.redactIP(f.value))
            case "cmd", "out", "summary":
                var scrubbed = NetworkDossierReport.redactText(f.value)
                for s in knownSSIDs {
                    scrubbed = scrubbed.replacingOccurrences(of: s, with: "<redacted-ssid>")
                }
                return LogField(f.key, scrubbed)
            default:
                return f
            }
        }
    }

    private nonisolated func redacted(_ fields: [LogField]) -> [LogField] {
        Self.redactFields(fields, enabled: hub.redact)
    }

    // MARK: Writing

    private func handle(_ item: PendingWrite) {
        switch item {
        case .flush(let c):
            c.resume()
        case .entry(let entry):
            emitOSLog(entry)
            ensureDirectory()
            append(entry.textLine, to: &textSink)
            append(entry.jsonLine, to: &jsonSink)
        }
    }

    private func emitOSLog(_ entry: LogEntry) {
        guard osLogEnabled, let logger = osLoggers[entry.category] else { return }
        let publicPart = LogEntry(date: entry.date, level: entry.level, category: entry.category, runID: entry.runID,
                                  message: entry.message, durationMs: entry.durationMs,
                                  fields: entry.fields.filter { !Self.sensitiveKeys.contains($0.key) }).body
        let privatePart = entry.fields.filter { Self.sensitiveKeys.contains($0.key) }
            .map { "\($0.key)=\(LogFmt.value($0.value))" }.joined(separator: " ")
        switch entry.level {
        case .debug: logger.debug("\(publicPart, privacy: .public) \(privatePart, privacy: .private)")
        case .info: logger.info("\(publicPart, privacy: .public) \(privatePart, privacy: .private)")
        case .notice: logger.notice("\(publicPart, privacy: .public) \(privatePart, privacy: .private)")
        case .warn: logger.warning("\(publicPart, privacy: .public) \(privatePart, privacy: .private)")
        case .error: logger.error("\(publicPart, privacy: .public) \(privatePart, privacy: .private)")
        }
    }

    private func ensureDirectory() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: logsDirectory.path) {
            try? fm.createDirectory(at: logsDirectory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        }
    }

    private func openSink(_ sink: inout Sink) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: sink.url.path) {
            fm.createFile(atPath: sink.url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sink.url.path)
        sink.size = ((try? fm.attributesOfItem(atPath: sink.url.path))?[.size] as? UInt64) ?? 0
        sink.handle = try? FileHandle(forWritingTo: sink.url)
        _ = try? sink.handle?.seekToEnd()
    }

    private func rotate(_ sink: inout Sink) {
        try? sink.handle?.close()
        sink.handle = nil
        let fm = FileManager.default
        let base = sink.url.path
        try? fm.removeItem(atPath: "\(base).\(Self.maxRotatedFiles)")
        for i in stride(from: Self.maxRotatedFiles - 1, through: 1, by: -1) {
            let src = "\(base).\(i)"
            if fm.fileExists(atPath: src) { try? fm.moveItem(atPath: src, toPath: "\(base).\(i + 1)") }
        }
        try? fm.moveItem(atPath: base, toPath: "\(base).1")
        sink.size = 0
    }

    private func append(_ line: String, to sink: inout Sink) {
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if sink.handle == nil { openSink(&sink) }
        if sink.size > 0, sink.size + UInt64(data.count) > Self.maxFileBytes {
            rotate(&sink)
            openSink(&sink)
        }
        try? sink.handle?.write(contentsOf: data)
        sink.size += UInt64(data.count)
    }

    // MARK: - Extensive Structured JSONL Data Logging

    public nonisolated var currentDataLogURL: URL {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        let day = df.string(from: Date())
        return logsDirectory.appendingPathComponent("netpilot-data-\(day).jsonl")
    }

    public nonisolated func recentDataEvents(limit: Int = 200) -> [String] {
        dataQueue.sync {
            let url = currentDataLogURL
            guard let content = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            let lines = content.components(separatedBy: .newlines).filter { !$0.isEmpty }
            if lines.count <= limit { return lines }
            return Array(lines.suffix(limit))
        }
    }

    public nonisolated func flushDataEvents() {
        dataQueue.sync {}
    }

    public nonisolated func logDataEvent(
        category: LogCategory,
        event: String,
        runID: String? = nil,
        durationMs: Double? = nil,
        payload: [String: Any],
        extensiveOnly: Bool = false
    ) {
        let currentVerbosity = self.verbosity
        if extensiveOnly && currentVerbosity != .extensive { return }

        let shouldRedact = self.redactSensitive
        let scrubbed = Self.sanitizePayload(payload, redact: shouldRedact)

        var envelope: [String: Any] = [
            "timestamp": LogFmt.iso(Date()),
            "app_version": NetPilotCore.version(),
            "category": category.rawValue,
            "event": event,
            "verbosity": currentVerbosity.rawValue,
            "payload": scrubbed
        ]
        if let runID, !runID.isEmpty { envelope["run_id"] = runID }
        if let durationMs { envelope["duration_ms"] = (durationMs * 100.0).rounded() / 100.0 }

        guard JSONSerialization.isValidJSONObject(envelope),
              let jsonData = try? JSONSerialization.data(withJSONObject: envelope, options: []),
              var lineData = String(data: jsonData, encoding: .utf8)?.appending("\n").data(using: .utf8) else {
            self.log(.warn, .config, "jsonl_serialization_failed", fields: [LogField("event", event)])
            return
        }
        if lineData.isEmpty { return }
        let bytesToWrite = lineData
        lineData = Data()

        let dir = self.logsDirectory
        let maxFile = self.dataMaxFileBytes
        let maxTotal = self.dataMaxTotalBytes
        let maxDays = self.dataMaxRetentionDays
        let targetURL = self.currentDataLogURL

        dataQueue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

            let writeURL = Self.resolveActiveDataFileURL(baseURL: targetURL, incomingBytes: UInt64(bytesToWrite.count), maxFileBytes: maxFile)
            if !fm.fileExists(atPath: writeURL.path) {
                fm.createFile(atPath: writeURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            } else {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: writeURL.path)
            }
            if let handle = try? FileHandle(forWritingTo: writeURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: bytesToWrite)
                try? handle.close()
            }
            Self.pruneDataFiles(in: dir, maxTotalBytes: maxTotal, maxRetentionDays: maxDays)
        }
    }

    private static func resolveActiveDataFileURL(baseURL: URL, incomingBytes: UInt64, maxFileBytes: UInt64) -> URL {
        let fm = FileManager.default
        let baseSize = (try? fm.attributesOfItem(atPath: baseURL.path)[.size] as? UInt64) ?? 0
        if baseSize == 0 || baseSize + incomingBytes <= maxFileBytes {
            return baseURL
        }
        let stem = baseURL.deletingPathExtension().path
        var idx = 1
        while idx < 1000 {
            let candidate = URL(fileURLWithPath: "\(stem).\(idx).jsonl")
            let size = (try? fm.attributesOfItem(atPath: candidate.path)[.size] as? UInt64) ?? 0
            if size == 0 || size + incomingBytes <= maxFileBytes {
                return candidate
            }
            idx += 1
        }
        return baseURL
    }

    private static func pruneDataFiles(in dir: URL, maxTotalBytes: UInt64, maxRetentionDays: Int) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = Date().addingTimeInterval(-Double(maxRetentionDays) * 86_400)
        var dataFiles: [(url: URL, size: UInt64, mtime: Date)] = []

        for url in urls where url.lastPathComponent.hasPrefix("netpilot-data-") && url.pathExtension == "jsonl" {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let mtime = vals?.contentModificationDate ?? Date()
            if mtime < cutoff {
                try? fm.removeItem(at: url)
                continue
            }
            let size = UInt64(vals?.fileSize ?? 0)
            dataFiles.append((url, size, mtime))
        }

        var total = dataFiles.reduce(UInt64(0)) { $0 + $1.size }
        if total <= maxTotalBytes { return }

        dataFiles.sort { $0.mtime < $1.mtime }
        for item in dataFiles {
            if total <= maxTotalBytes { break }
            try? fm.removeItem(at: item.url)
            total = total >= item.size ? (total - item.size) : 0
        }
    }

    private static func sanitizePayload(_ dict: [String: Any], redact: Bool, inheritedSSIDs: [String] = []) -> [String: Any] {
        var ssids = inheritedSSIDs
        if redact {
            for k in ["ssid", "target_ssid", "from_ssid", "to_ssid"] {
                if let s = dict[k] as? String, !s.isEmpty, !s.hasPrefix("<"), !s.hasPrefix("[REDACTED"), !ssids.contains(s) {
                    ssids.append(s)
                }
            }
        }
        var out: [String: Any] = [:]
        for (key, val) in dict {
            let unwrapped = unwrapOptional(val)
            if unwrapped is NSNull {
                out[key] = NSNull()
            } else if let s = unwrapped as? String {
                var scrubbed: String
                if redact {
                    if ["ssid", "target_ssid", "from_ssid", "to_ssid"].contains(key) {
                        scrubbed = NetworkDossierReport.redactSSID(s)
                    } else if ["bssid", "mac", "router_mac", "target_bssid"].contains(key) {
                        scrubbed = NetworkDossierReport.redactMAC(s)
                    } else if ["ip", "ipv6", "router", "gateway"].contains(key) {
                        scrubbed = NetworkDossierReport.redactIP(s)
                    } else {
                        scrubbed = NetworkDossierReport.redactText(s)
                        for ssid in ssids {
                            scrubbed = NetworkDossierReport.redactText(scrubbed, ssidToScrub: ssid)
                        }
                    }
                } else {
                    scrubbed = s
                }
                if scrubbed.count > 4096 {
                    out[key] = String(scrubbed.prefix(4096))
                    out["\(key)_truncated"] = true
                    out["\(key)_orig_chars"] = scrubbed.count
                } else {
                    out[key] = scrubbed
                }
            } else {
                out[key] = sanitizeValue(unwrapped, redact: redact, inheritedSSIDs: ssids)
            }
        }
        return out
    }

    private static func unwrapOptional(_ val: Any) -> Any {
        let m = Mirror(reflecting: val)
        guard m.displayStyle == .optional else { return val }
        guard let first = m.children.first else { return NSNull() }
        return unwrapOptional(first.value)
    }

    private static func sanitizeValue(_ val: Any, redact: Bool, inheritedSSIDs: [String] = []) -> Any {
        let unwrapped = unwrapOptional(val)
        if unwrapped is NSNull { return NSNull() }
        if let s = unwrapped as? String {
            var scrubbed = redact ? NetworkDossierReport.redactText(s) : s
            if redact {
                for ssid in inheritedSSIDs {
                    scrubbed = NetworkDossierReport.redactText(scrubbed, ssidToScrub: ssid)
                }
            }
            return scrubbed.count > 4096 ? String(scrubbed.prefix(4096)) : scrubbed
        }
        if let d = unwrapped as? Double {
            return d.isFinite ? d : NSNull()
        }
        if let f = unwrapped as? Float {
            return f.isFinite ? Double(f) : NSNull()
        }
        if unwrapped is Bool || unwrapped is Int || unwrapped is Int8 || unwrapped is Int16 || unwrapped is Int32 || unwrapped is Int64
            || unwrapped is UInt || unwrapped is UInt8 || unwrapped is UInt16 || unwrapped is UInt32 || unwrapped is UInt64
            || unwrapped is NSNumber {
            return unwrapped
        }
        if let dict = unwrapped as? [String: Any] {
            return sanitizePayload(dict, redact: redact, inheritedSSIDs: inheritedSSIDs)
        }
        if let arr = unwrapped as? [Any] {
            return arr.map { sanitizeValue($0, redact: redact, inheritedSSIDs: inheritedSSIDs) }
        }
        let desc = String(describing: unwrapped)
        if redact {
            var scrubbed = NetworkDossierReport.redactText(desc)
            for ssid in inheritedSSIDs {
                scrubbed = NetworkDossierReport.redactText(scrubbed, ssidToScrub: ssid)
            }
            return scrubbed
        }
        return desc
    }
}
