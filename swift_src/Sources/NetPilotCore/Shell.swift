import Foundation

/// Async, timeout-bounded subprocess runner. Never blocks Swift's cooperative thread pool.
public enum Shell {
    private final class Box: @unchecked Sendable {
        let process = Process()
        let pipe = Pipe()
    }

    public struct Result: Sendable {
        public let status: Int32
        public let output: String
        public let durationMs: Double
    }

    public static func run(_ path: String, _ args: [String], timeout: Double = 5) async -> Result {
        let start = CFAbsoluteTimeGetCurrent()
        return await withCheckedContinuation { (cont: CheckedContinuation<Result, Never>) in
            let box = Box()
            box.process.executableURL = URL(fileURLWithPath: path)
            box.process.arguments = args
            box.process.standardOutput = box.pipe
            box.process.standardError = box.pipe
            do {
                try box.process.run()
            } catch {
                cont.resume(returning: Result(status: -1, output: "", durationMs: 0))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if box.process.isRunning { box.process.terminate() }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let data = box.pipe.fileHandleForReading.readDataToEndOfFile()
                box.process.waitUntilExit()
                let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
                cont.resume(returning: Result(status: box.process.terminationStatus,
                                              output: String(decoding: data, as: UTF8.self),
                                              durationMs: ms))
            }
        }
    }
}

/// Runs an async operation with a deadline; returns nil on timeout or error.
public func withDeadline<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask { try? await op() }
        group.addTask {
            try? await Task.sleep(for: .seconds(seconds))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}
