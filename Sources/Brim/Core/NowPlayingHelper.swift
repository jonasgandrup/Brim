import Foundation

/// One long-lived scripting process answers Now Playing reads over stdin/stdout, instead of a new
/// `osascript` launch per poll. Requests are answered in order. It also says when playback changes, so Brim
/// reads then instead of asking at all. A helper that hangs or quits comes back by itself, and a periodic
/// one-shot comparison stops trusting its answers if it ever disagrees.
final class NowPlayingHelper: @unchecked Sendable {
    enum Diagnostic: Sendable { case distrusted(String), timeout, launchFailed(String) }
    private let executable: URL
    private let arguments: [String]
    private let report: @Sendable (Diagnostic) -> Void
    private let lock = NSLock()
    private var process: Process?
    private var input: FileHandle?
    private var reader: DispatchSourceRead?
    private var buffer = Data()
    private struct Request {
        let id: Int
        let continuation: CheckedContinuation<Data?, Never>
        let timeout: Task<Void, Never>
    }
    private var pending: [Request] = []
    private let writer = DispatchQueue(label: "Brim.NowPlaying.write", qos: .userInitiated)
    private let writeLine: @Sendable (FileHandle, Data) throws -> Void

    init(executable: URL, arguments: [String], report: @escaping @Sendable (Diagnostic) -> Void,
         writeLine: @escaping @Sendable (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }) {
        self.executable = executable
        self.arguments = arguments
        self.report = report
        self.writeLine = writeLine
    }
    private var restart: Task<Void, Never>?
    private var catchUpOnLaunch = false
    private var nextID = 0
    private var served = 0
    /// Until when the helper's answers aren't used after failing its check. It keeps running for its announcements, so
    /// Brim still reads only when something changes, through a one-shot launch. Trusted again later: one bad moment
    /// shouldn't cost a scripting launch per change for as long as Brim runs.
    private var distrustedUntil: TimeInterval = 0
    static let distrustFor: TimeInterval = 1800
    private var trustedLocked: Bool { ProcessInfo.processInfo.systemUptime >= distrustedUntil }
    private var lastVerified: TimeInterval = -.infinity
    /// Bounds memory growth inside the scripting runtime.
    private let recycleAfter = 600
    private var changeHandler: (@Sendable () -> Void)?
    /// Brim is relying on the announcements, so a helper that quits or hangs is started again without being asked.
    private var keepAlive = false
    private var launchedAt: TimeInterval = 0
    /// Counts helpers started, so output is matched to the one that wrote it.
    private var launches = 0
    private var quickExits = 0

    var trusted: Bool { lock.withLock { trustedLocked } }
    /// Already up and trusted with a request.
    var isRunning: Bool { lock.withLock { trustedLocked && process?.isRunning == true } }
    /// Called, off the main thread, when the helper sees playback change in any player.
    var onChange: (@Sendable () -> Void)? {
        get { lock.withLock { changeHandler } }
        set { lock.withLock { changeHandler = newValue } }
    }
    /// Starts over with a fresh process, used only for its announcements until it's trusted again.
    func distrust(reason: String) {
        report(.distrusted(reason))
        let failed = lock.withLock { distrustedUntil = ProcessInfo.processInfo.systemUptime + Self.distrustFor; let failed = tearDownLocked(); relaunchLaterLocked(); return failed }
        failed.forEach { $0.resume(returning: nil) }
    }
    /// MediaService requests the initial snapshot itself. Only a *restart* needs a catch-up.
    func keepListening(inBackground: Bool = false) {
        lock.withLock {
            guard !keepAlive else { return }
            keepAlive = true
            quickExits = 0
            if inBackground {
                // Commit the listening intent before returning. An immediate read
                // can win this race and start the same helper. A stop wins too,
                // since launchIfNeededLocked checks keepAlive under the same lock.
                writer.async { [weak self] in
                    guard let self else { return }
                    self.lock.withLock { _ = self.launchIfNeededLocked() }
                }
            } else {
                _ = launchIfNeededLocked()
            }
        }
    }

    /// Reads during backoff can use the one-shot adapter but must not launch additional listeners.
    private func relaunchLaterLocked() {
        guard keepAlive, restart == nil else { return }
        quickExits = ProcessInfo.processInfo.systemUptime - launchedAt < 30 ? min(quickExits + 1, 6) : 0
        let delay = min(60, 1 << quickExits)
        restart = Task.detached(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            self.lock.withLock {
                guard !Task.isCancelled, self.keepAlive else { return }
                self.restart = nil
                self.catchUpOnLaunch = true
                _ = self.launchIfNeededLocked()
            }
        }
    }
    /// Only verify an established helper on a real read. Starting a second copy at launch
    /// would compare two equally fresh instances and delay the first frame.
    static let verificationInterval: TimeInterval = 600
    func dueForVerification(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.withLock {
            guard now - lastVerified >= Self.verificationInterval else { return false }
            lastVerified = now; return true
        }
    }
    private static let requestEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return encoder
    }()
    static func requestLine(_ arguments: [String]) -> Data? {
        try? requestEncoder.encode(arguments)
    }

    /// Consecutive playback changes often carry the same list of cover keys.
    /// Reuse only the outgoing bytes. Every call still gets a fresh reply.
    struct ReadLine {
        private var previous: (arguments: [String], line: Data)?

        // JavaScript compares exact spellings, whereas Swift String equality
        // folds composed and decomposed forms. Re-encode noncontiguous input.
        private func matches(_ a: [String], _ b: [String]) -> Bool {
            guard a.count == b.count else { return false }
            for index in a.indices {
                let same = a[index].utf8.withContiguousStorageIfAvailable { lhs in
                    b[index].utf8.withContiguousStorageIfAvailable { rhs in
                        lhs.count == rhs.count && (lhs.baseAddress == rhs.baseAddress || lhs.elementsEqual(rhs))
                    } ?? false
                }
                guard same == true else { return false }
            }
            return true
        }

        mutating func encode(_ arguments: [String]) -> Data? {
            if let previous, matches(arguments, previous.arguments) {
                return previous.line
            }
            guard var line = NowPlayingHelper.requestLine(arguments) else { return nil }
            line.append(0x0A)
            if arguments.first == "read", arguments.count > 3, line.count <= 16_384 {
                previous = (arguments, line)
            } else { previous = nil }
            return line
        }
    }

    private var readLine = ReadLine()
    func read(_ arguments: [String]) async -> Data? {
        guard !Task.isCancelled else { return nil }
        // Copy the last frame under the lock, then compare and encode outside
        // it so a large request cannot hold up replies, timeout or stop.
        let reading = arguments.first == "read"
        var encoder = reading && arguments.count > 3 ? lock.withLock { readLine } : ReadLine()
        guard let line = encoder.encode(arguments) else { return nil }
        return await withCheckedContinuation { continuation in
            let queued = lock.withLock {
                guard let input = launchIfNeededLocked() else { return false }
                if reading { readLine = encoder }
                nextID += 1
                let id = nextID
                let timeout = Task.detached(priority: .utility) { [weak self] in
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    self?.failRequest(id, timedOut: true)
                }
                pending.append(Request(id: id, continuation: continuation, timeout: timeout))
                // A full pipe must never keep the timeout, reply handler or stop() from taking
                // the lock. Enqueue in request order and only ever write to this launch's pipe.
                writer.async { [weak self, line] in
                    guard let self, self.lock.withLock({ self.input === input }) else { return }
                    do { try self.writeLine(input, line) }
                    catch { self.failRequest(id, timedOut: false) }
                }
                return true
            }
            if !queued { continuation.resume(returning: nil) }
        }
    }
    private func failRequest(_ id: Int, timedOut: Bool) {
        let failed: [CheckedContinuation<Data?, Never>] = lock.withLock {
            guard pending.contains(where: { $0.id == id }) else { return [] }
            if timedOut { report(.timeout) }
            let failed = tearDownLocked(); relaunchLaterLocked(); return failed
        }
        failed.forEach { $0.resume(returning: nil) }
    }
    private func launchIfNeededLocked() -> FileHandle? {
        guard keepAlive, restart == nil else { return nil }
        if served >= recycleAfter, pending.isEmpty { _ = tearDownLocked() }
        if let process, process.isRunning, let input { return input }
        // A helper that died before its end was handled leaves requests nothing will answer now.
        let orphaned = tearDownLocked()
        if !orphaned.isEmpty { DispatchQueue.global(qos: .utility).async { orphaned.forEach { $0.resume(returning: nil) } } }
        launchedAt = ProcessInfo.processInfo.systemUptime
        launches += 1
        let launch = launches
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] ended in
            #if os(Linux)
            // Corelibs Foundation releases the launch run loop here. The child has already exited.
            ended.waitUntilExit()
            #endif
            self?.ended(ended)
        }
        do { try process.run() } catch {
            report(.launchFailed(error.localizedDescription))
            relaunchLaterLocked(); return nil
        }
        self.process = process; self.input = stdin.fileHandleForWriting; served = 0; buffer.removeAll()
        // Each launch owns one read source. Closing in the cancellation handler keeps
        // the descriptor valid until any in-flight read has finished.
        let output = stdout.fileHandleForReading
        let source = DispatchSource.makeReadSource(fileDescriptor: output.fileDescriptor, queue: .global(qos: .userInitiated))
        source.setEventHandler { [weak self, weak process] in
            let chunk = output.availableData
            if !chunk.isEmpty { self?.receive(chunk, from: launch) }
            else if let process { self?.ended(process) }
        }
        source.setCancelHandler { try? output.close() }
        reader = source
        source.resume()
        lastVerified = launchedAt
        return input
    }
    private func receive(_ chunk: Data, from launch: Int) {
        var replies: [(CheckedContinuation<Data?, Never>, Data)] = []
        var changed: (@Sendable () -> Void)?
        lock.withLock {
            // Late output from a helper already replaced would answer the new one's requests.
            guard launch == launches, process != nil else { return }
            NowPlayingHelperLine.consume(chunk, partial: &buffer) { line in
                switch line {
                case .listening:
                    if catchUpOnLaunch { changed = changeHandler; catchUpOnLaunch = false }
                case .changed: changed = changeHandler
                case .ignored: break
                case .reply(let data):
                    guard !pending.isEmpty else { return }
                    served += 1
                    let request = pending.removeFirst()
                    request.timeout.cancel()
                    replies.append((request.continuation, data))
                }
            }
        }
        replies.forEach { $0.0.resume(returning: $0.1) }
        changed?()
    }
    private func ended(_ process: Process) {
        let failed: [CheckedContinuation<Data?, Never>] = lock.withLock {
            guard process === self.process else { return [] }
            let failed = tearDownLocked(); relaunchLaterLocked(); return failed
        }
        failed.forEach { $0.resume(returning: nil) }
    }
    /// Stops the helper and hands back every waiting request so the caller can fail them outside the lock.
    private func tearDownLocked() -> [CheckedContinuation<Data?, Never>] {
        let waiting = pending.map { request in
            request.timeout.cancel()
            return request.continuation
        }
        pending.removeAll()
        reader?.cancel(); reader = nil
        if let process, process.isRunning { process.terminate() }
        if let input { writer.async { try? input.close() } }
        process = nil; input = nil; buffer.removeAll()
        return waiting
    }
    func stop() {
        let failed = lock.withLock {
            readLine = ReadLine()
            keepAlive = false
            restart?.cancel(); restart = nil; catchUpOnLaunch = false
            return tearDownLocked()
        }
        failed.forEach { $0.resume(returning: nil) }
    }
}
