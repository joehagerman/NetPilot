import Foundation

public enum LogLevel: String, Sendable {
    case info = "INFO"
    case core = "CORE"
    case radio = "RADIO"
    case speed = "SPEED"
    case radar = "RADAR"
    case print = "PRINT"
    case neural = "NEURAL"
    case exec = "EXEC"
    case warn = "WARN"
    case error = "ERROR"
}

public struct LogEntry: Identifiable, Sendable {
    public let id = UUID()
    public let date: Date = Date()
    public let level: LogLevel
    public let message: String
    
    public var timestampFormatted: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: date)
    }
    
    public init(level: LogLevel, message: String) {
        self.level = level
        self.message = message
    }
}

public final class LogCenter: @unchecked Sendable {
    public static let shared = LogCenter()
    
    private var lock = NSLock()
    private var listeners: [@Sendable (LogEntry) -> Void] = []
    public private(set) var history: [LogEntry] = []
    
    private init() {}
    
    public func log(_ level: LogLevel, _ message: String) {
        let entry = LogEntry(level: level, message: message)
        lock.lock()
        history.append(entry)
        if history.count > 500 {
            history.removeFirst(100)
        }
        let currentListeners = listeners
        lock.unlock()
        
        for listener in currentListeners {
            listener(entry)
        }
    }
    
    public func addListener(_ listener: @escaping @Sendable (LogEntry) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        listeners.append(listener)
    }
    
    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        history.removeAll()
    }
}
