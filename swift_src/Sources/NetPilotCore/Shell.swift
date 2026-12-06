import Foundation
import Darwin

/// Async, timeout-bounded subprocess runner using `posix_spawn` with atomic process-group creation
/// (`POSIX_SPAWN_SETPGROUP`, `pgroup = 0`) and non-blocking `DispatchSourceRead` EOF pipe draining.
/// Never blocks Swift's cooperative thread pool, closes the pipe read FD exclusively inside `cancelHandler`,
/// kills the entire process group (`-pid`) on timeout, and reaps children cleanly via `waitpid`.
public enum Shell {
    public struct Result: Sendable {
        public let status: Int32
        public let output: String
        public let durationMs: Double
    }

    private final class SpawnController: @unchecked Sendable {
        private let ioQueue = DispatchQueue(label: "netpilot.shell.io")
        private var continuation: CheckedContinuation<Result, Never>?
        private let startTime: CFAbsoluteTime
        private let readFD: Int32
        private var pid: pid_t = 0

        private var buffer = Data()
        private var readSource: DispatchSourceRead?
        private var procSource: DispatchSourceProcess?
        private var timeoutTimer: DispatchSourceTimer?
        private var postExitDrainTimer: DispatchSourceTimer?
        private var killTimer: DispatchSourceTimer?

        private var childExited = false
        private var exitStatus: Int32 = 0
        private var timedOut = false
        private var readCancelled = false
        private var readClosed = false
        private var completed = false
        private var reaped = false

        init(readFD: Int32, startTime: CFAbsoluteTime, continuation: CheckedContinuation<Result, Never>) {
            self.readFD = readFD
            self.startTime = startTime
            self.continuation = continuation
        }

        private func cancelReadSourceOnce() {
            guard !readCancelled else { return }
            readCancelled = true
            readSource?.cancel()
        }

        func start(pid: pid_t, timeout: Double) {
            ioQueue.async { [self] in
                self.pid = pid

                // 1. Non-blocking read source on serial ioQueue; FD closed ONLY in cancelHandler.
                let rs = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: ioQueue)
                self.readSource = rs

                rs.setEventHandler { [self] in
                    self.drainAvailableBytes()
                }
                rs.setCancelHandler { [self] in
                    if !self.readClosed {
                        Darwin.close(self.readFD)
                        self.readClosed = true
                    }
                    self.readSource = nil
                    self.tryFinalize()
                }
                rs.resume()

                // 2. Process exit monitor on the same serial ioQueue.
                let ps = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: ioQueue)
                self.procSource = ps
                ps.setEventHandler { [self] in
                    self.handleProcessExitEvent()
                }
                ps.resume()

                // Handle ultra-fast children that already exited before procSource armed
                self.reapIfExitedNonBlocking()

                // 3. Overall command timeout timer
                if !self.completed {
                    let tt = DispatchSource.makeTimerSource(queue: ioQueue)
                    self.timeoutTimer = tt
                    tt.schedule(deadline: .now() + max(0.05, timeout))
                    tt.setEventHandler { [self] in
                        self.handleTimeout()
                    }
                    tt.resume()
                }
            }
        }

        private func drainAvailableBytes() {
            guard !readClosed, !readCancelled else { return }
            var temp = [UInt8](repeating: 0, count: 65_536)
            while true {
                let n = Darwin.read(readFD, &temp, temp.count)
                if n > 0 {
                    buffer.append(temp, count: n)
                } else if n == 0 {
                    // Clean EOF — all writers closed the pipe!
                    postExitDrainTimer?.cancel()
                    postExitDrainTimer = nil
                    reapIfExitedNonBlocking()
                    cancelReadSourceOnce()
                    return
                } else {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        return
                    }
                    postExitDrainTimer?.cancel()
                    postExitDrainTimer = nil
                    cancelReadSourceOnce()
                    return
                }
            }
        }

        private func reapIfExitedNonBlocking() {
            guard !reaped, pid > 0 else { return }
            var rawStatus: Int32 = 0
            let res = waitpid(pid, &rawStatus, WNOHANG)
            if res == pid {
                recordReapedStatus(rawStatus)
                onChildReaped()
            } else if res == -1 && errno == ECHILD {
                reaped = true
                childExited = true
                onChildReaped()
            }
        }

        private func reapBlockingIfNeeded() {
            guard !reaped, pid > 0 else { return }
            var rawStatus: Int32 = 0
            while true {
                let res = waitpid(pid, &rawStatus, 0)
                if res == pid {
                    recordReapedStatus(rawStatus)
                    break
                } else if res == -1 && errno == EINTR {
                    continue
                } else {
                    reaped = true
                    childExited = true
                    break
                }
            }
        }

        private func recordReapedStatus(_ rawStatus: Int32) {
            reaped = true
            childExited = true
            let sig = rawStatus & 0x7f
            if sig == 0 {
                exitStatus = (rawStatus >> 8) & 0xff
            } else {
                exitStatus = 128 + sig
            }
        }

        private func handleProcessExitEvent() {
            procSource?.cancel()
            procSource = nil
            reapIfExitedNonBlocking()
            if !reaped {
                reapBlockingIfNeeded()
                onChildReaped()
            }
        }

        private func onChildReaped() {
            timeoutTimer?.cancel()
            timeoutTimer = nil
            // Drain any bytes currently sitting in kernel pipe buffer
            drainAvailableBytes()
            guard !readClosed, !readCancelled, readSource != nil else {
                tryFinalize()
                return
            }
            // If a background grandchild inherited stdout/stderr and keeps writeFD open,
            // bound post-exit pipe draining to 350 ms and then cancel readSource cleanly.
            if postExitDrainTimer == nil {
                let dt = DispatchSource.makeTimerSource(queue: ioQueue)
                postExitDrainTimer = dt
                dt.schedule(deadline: .now() + 0.35)
                dt.setEventHandler { [self] in
                    self.drainAvailableBytes()
                    self.postExitDrainTimer?.cancel()
                    self.postExitDrainTimer = nil
                    self.cancelReadSourceOnce()
                }
                dt.resume()
            }
        }

        private func handleTimeout() {
            guard !completed, !childExited else { return }
            timedOut = true
            timeoutTimer?.cancel()
            timeoutTimer = nil

            // Drain partial output already written before signalling process group
            drainAvailableBytes()

            if pid > 0 {
                // Signal entire process group (-pid) atomically created via POSIX_SPAWN_SETPGROUP
                _ = Darwin.kill(-pid, SIGTERM)
            }

            // Escalate to SIGKILL after 150 ms, reap child, and only then cancel readSource / finalize
            // so caller observes zero surviving descendants on return.
            let kt = DispatchSource.makeTimerSource(queue: ioQueue)
            killTimer = kt
            kt.schedule(deadline: .now() + 0.15)
            kt.setEventHandler { [self] in
                self.killTimer?.cancel()
                self.killTimer = nil
                guard !self.completed, !self.reaped else { return }
                self.drainAvailableBytes()
                if self.pid > 0 {
                    _ = Darwin.kill(-self.pid, SIGKILL)
                }
                self.reapIfExitedNonBlocking()
                if !self.reaped && self.pid > 0 {
                    DispatchQueue.global(qos: .utility).async { [pid = self.pid] in
                        var st: Int32 = 0
                        _ = waitpid(pid, &st, 0)
                    }
                }
                self.procSource?.cancel()
                self.procSource = nil
                self.cancelReadSourceOnce()
                self.tryFinalize()
            }
            kt.resume()
        }

        private func tryFinalize() {
            guard !completed, readClosed, (childExited || timedOut) else { return }
            completed = true
            timeoutTimer?.cancel()
            timeoutTimer = nil
            postExitDrainTimer?.cancel()
            postExitDrainTimer = nil
            killTimer?.cancel()
            killTimer = nil
            procSource?.cancel()
            procSource = nil

            let ms = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
            let finalStatus: Int32 = timedOut ? -2 : exitStatus
            let outString = String(decoding: buffer, as: UTF8.self)
            let cont = continuation
            continuation = nil
            cont?.resume(returning: Result(status: finalStatus, output: outString, durationMs: ms))
        }
    }

    public static func run(_ path: String, _ args: [String], timeout: Double = 5) async -> Result {
        let start = CFAbsoluteTimeGetCurrent()

        guard FileManager.default.isExecutableFile(atPath: path) else {
            return Result(status: -1, output: "", durationMs: 0)
        }

        var pipeFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&pipeFDs) == 0 else {
            return Result(status: -1, output: "", durationMs: 0)
        }
        let readFD = pipeFDs[0]
        let writeFD = pipeFDs[1]

        // Set FD_CLOEXEC on both parent descriptors and O_NONBLOCK on readFD
        _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeFD, F_SETFD, FD_CLOEXEC)
        let curFlags = fcntl(readFD, F_GETFL)
        if curFlags >= 0 {
            _ = fcntl(readFD, F_SETFL, curFlags | O_NONBLOCK)
        }

        var fileActions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fileActions)
        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, readFD)
        posix_spawn_file_actions_addclose(&fileActions, writeFD)

        var spawnAttr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&spawnAttr)
        posix_spawnattr_setflags(&spawnAttr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&spawnAttr, 0)

        let allArgs = [path] + args
        let cArgs: [UnsafeMutablePointer<CChar>?] = allArgs.map { strdup($0) } + [nil]

        let envDict = ProcessInfo.processInfo.environment
        let envStrings = envDict.map { "\($0.key)=\($0.value)" }
        let cEnv: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]

        defer {
            for ptr in cArgs where ptr != nil { free(ptr) }
            for ptr in cEnv where ptr != nil { free(ptr) }
            posix_spawn_file_actions_destroy(&fileActions)
            posix_spawnattr_destroy(&spawnAttr)
        }

        var spawnedPID: pid_t = 0
        let spawnErr = cArgs.withUnsafeBufferPointer { argvBuf in
            cEnv.withUnsafeBufferPointer { envBuf in
                posix_spawn(
                    &spawnedPID,
                    path,
                    &fileActions,
                    &spawnAttr,
                    argvBuf.baseAddress,
                    envBuf.baseAddress
                )
            }
        }

        // Parent never writes to pipe write end
        Darwin.close(writeFD)

        if spawnErr != 0 || spawnedPID <= 0 {
            Darwin.close(readFD)
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
            return Result(status: -1, output: "", durationMs: ms)
        }

        return await withCheckedContinuation { (cont: CheckedContinuation<Result, Never>) in
            let controller = SpawnController(readFD: readFD, startTime: start, continuation: cont)
            controller.start(pid: spawnedPID, timeout: timeout)
        }
    }
}

final class DeadlineGate<V: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<V, Never>?
    private var resolved = false
    private var tasks: [Task<Void, Never>] = []

    init(_ continuation: CheckedContinuation<V, Never>) {
        self.continuation = continuation
    }

    func track(_ task: Task<Void, Never>) {
        lock.lock()
        if resolved {
            lock.unlock()
            task.cancel()
        } else {
            tasks.append(task)
            lock.unlock()
        }
    }

    func resumeOnce(_ value: V) {
        lock.lock()
        guard !resolved, let cont = continuation else {
            lock.unlock()
            return
        }
        resolved = true
        continuation = nil
        let toCancel = tasks
        tasks.removeAll()
        lock.unlock()
        toCancel.forEach { $0.cancel() }
        cont.resume(returning: value)
    }
}

/// Runs an async operation with a deadline; returns nil on timeout or error without waiting for hung tasks to unwind.
public func withDeadline<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async -> T? {
    await withCheckedContinuation { continuation in
        let gate = DeadlineGate<T?>(continuation)
        let opTask = Task {
            let result = try? await op()
            gate.resumeOnce(result)
        }
        let timerTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            gate.resumeOnce(nil)
        }
        gate.track(opTask)
        gate.track(timerTask)
    }
}
