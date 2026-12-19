import Foundation

/// Runs a short-lived helper process without blocking a Swift concurrency thread.
/// Output is collected by a dispatch source and completion arrives through the termination handler,
/// so a slow or hung child only costs its timeout, never a thread from the shared pool.
enum ProcessRunner {
    struct Result: Sendable {
        let output: Data
        let status: Int32
        let timedOut: Bool
        var succeeded: Bool { status == 0 && !timedOut }
        var text: String { String(data: output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var discardOutput = false
        private var continuation: CheckedContinuation<Result, Never>?
        private var finished = false
        private var timedOut = false
        // Exactly one deadline: while running it limits the process, after
        // exit it limits a pipe still held open by a descendant.
        private var deadline: Task<Void, Never>?
        private var reader: DispatchSourceRead?
        private var reachedEnd = false
        private var exitStatus: Int32?
        let limit: Int
        init(limit: Int, continuation: CheckedContinuation<Result, Never>) { self.limit = limit; self.continuation = continuation }
        // The source owns the handle until its last in-flight read completes.
        // Retain the collector until EOF, including when a child outlives its parent.
        func startReading(_ handle: FileHandle) -> Bool {
            let fd = handle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { return false }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .utility))
            source.setEventHandler { [self] in drain(fd) }
            source.setCancelHandler { try? handle.close() }
            reader = source
            source.resume()
            return true
        }
        // Dispatch can coalesce the last write and EOF into one notification.
        // Consume everything available without ever waiting on the writer.
        private func drain(_ fd: Int32) {
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 16_384) { buffer in
                while true {
                    let count = read(fd, buffer.baseAddress!, buffer.count)
                    if count == 0 { endOfFile(); return }
                    if count < 0 {
                        if errno == EINTR { continue }
                        if errno == EAGAIN || errno == EWOULDBLOCK { return }
                        lock.withLock { discardOutput = true }
                        endOfFile()
                        return
                    }
                    let more = lock.withLock {
                        guard !finished else { return false }
                        guard !discardOutput else { return true }
                        if count > limit - data.count {
                            discardOutput = true
                            data = Data()
                        } else { data.append(buffer.baseAddress!, count: count) }
                        return true
                    }
                    if !more { return }
                }
            }
        }
        func watch(_ process: Process, timeout: TimeInterval, executable: String) {
            lock.withLock {
                // Very short commands can exit before run() returns.
                guard exitStatus == nil else { return }
                deadline = Task.detached(priority: .utility) { [weak self] in
                    do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                    guard let self, process.isRunning, self.claimTimeout() else { return }
                    #if os(macOS)
                    Log.system.notice("\(executable, privacy: .public) timed out after \(timeout, privacy: .public) s")
                    #endif
                    process.terminate()
                }
            }
        }
        private func claimTimeout() -> Bool {
            lock.withLock {
                guard exitStatus == nil else { return false }
                timedOut = true
                return true
            }
        }
        /// Completes once both the pipe reached end-of-file and the process exited, so no output is lost.
        private func endOfFile() {
            lock.withLock {
                reachedEnd = true
                reader?.cancel()
                reader = nil
            }
            deliverIfDone()
        }
        func exited(_ status: Int32) {
            lock.withLock {
                exitStatus = status
                deadline?.cancel()
                deadline = nil
                guard !reachedEnd else { return }
                deadline = Task.detached(priority: .utility) { [weak self] in
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.endOfFile()
                }
            }
            deliverIfDone()
        }
        func launchFailed() {
            lock.withLock { exitStatus = -1 }
            endOfFile()
        }
        private func deliverIfDone() {
            let delivery: (CheckedContinuation<Result, Never>, Result)? = lock.withLock {
                guard !finished, reachedEnd, let status = exitStatus, let continuation else { return nil }
                finished = true
                self.continuation = nil
                deadline?.cancel()
                deadline = nil
                defer { data = Data() }
                return (continuation, Result(output: discardOutput ? Data() : data, status: discardOutput ? -1 : status, timedOut: timedOut))
            }
            if let (continuation, result) = delivery { continuation.resume(returning: result) }
        }
    }

    private static func launch(_ process: Process) throws {
        #if os(Linux)
        // Linux children inherit the spawning worker's blocked SIGTERM. Let
        // Process.terminate reach them and restore the worker before returning.
        var term = sigset_t(), previous = sigset_t()
        sigemptyset(&term)
        sigaddset(&term, SIGTERM)
        let changed = pthread_sigmask(SIG_UNBLOCK, &term, &previous) == 0
        defer { if changed { pthread_sigmask(SIG_SETMASK, &previous, nil) } }
        #endif
        try process.run()
    }

    static func run(_ executable: String, arguments: [String], timeout: TimeInterval, outputLimit: Int = 4_000_000) async -> Result {
        await withCheckedContinuation { continuation in
            let collector = Collector(limit: outputLimit, continuation: continuation)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            guard collector.startReading(pipe.fileHandleForReading) else { collector.launchFailed(); return }
            process.terminationHandler = { finished in
                #if os(Linux)
                finished.waitUntilExit()
                #endif
                collector.exited(finished.terminationStatus)
            }
            do { try launch(process) } catch {
                #if os(macOS)
                Log.system.error("Couldn’t start \(executable, privacy: .public): \(error.localizedDescription, privacy: .public)")
                #endif
                collector.launchFailed()
                return
            }
            collector.watch(process, timeout: timeout, executable: executable)
        }
    }
}
