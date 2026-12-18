import Foundation

/// The current macOS Now Playing feed is not a public API. Keep compatibility access
/// isolated in a scripting process; failure leaves the native adapters usable.
struct SystemMediaSnapshot: Decodable, Sendable {
    var available: Bool
    var title: String?
    var artist: String?
    var source: String?
    var sourceName: String?
    var rate: Double?
    var duration: Double?
    var position: Double?
    var artwork: String?
    var identifier: String? = nil
    var canSeek: Bool? = nil
    var playerPath: String? = nil
    var changing: Bool? = nil
    /// There's a cover, left out because the read said Brim already has it.
    var coverHeld: Bool? = nil
    var processID: Int32? = nil
    /// The app behind a helper process that publishes media on its behalf.
    var parentSource: String? = nil
    var hasMedia: Bool { available && !(title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    var isPlaying: Bool { hasMedia && (rate ?? 0) > 0 }
}

struct MediaTimeline: Sendable {
    let duration: TimeInterval
    let position: TimeInterval
    let rate: Double
    let measuredAt: Date
    var usable: Bool { duration.isFinite && duration > 0 && position.isFinite && position >= 0 && rate.isFinite && rate >= 0 }
    func elapsed(at date: Date) -> TimeInterval {
        guard usable else { return 0 }
        return min(duration, max(0, position + max(0, date.timeIntervalSince(measuredAt)) * rate))
    }
    static func label(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "—" }
        let value = Int(min(864000, max(0, seconds)))
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%d:%02d", value / 60, value % 60)
    }
}

enum MediaScriptRunner {
    static func run(_ script: String, javaScript: Bool = false, arguments: [String] = [], timeout: TimeInterval = 4) async -> (String, Bool) {
        let result = await ProcessRunner.run("/usr/bin/osascript", arguments: (javaScript ? ["-l", "JavaScript"] : []) + ["-e", script] + arguments, timeout: timeout)
        if !result.succeeded { Log.media.debug("Media script failed (status \(result.status), timed out: \(result.timedOut))") }
        return (result.text, result.succeeded)
    }
}

/// A line from the helper: an answer to the oldest waiting read, or one of its own announcements.
enum NowPlayingHelperLine: Equatable {
    case reply(String), listening, changed, ignored
    init(_ line: String) {
        switch line {
        case "listening": self = .listening
        case "changed": self = .changed
        case "": self = .ignored
        default: self = .reply(line)
        }
    }

    /// A cover can span hundreds of chunks. Search only new bytes and decode UTF-8 once per line.
    static func consume(_ chunk: Data, partial: inout Data, handle: (Self) -> Void) {
        var start = chunk.startIndex
        while let newline = chunk[start...].firstIndex(of: 0x0A) {
            partial.append(chunk[start..<newline])
            let line = String(decoding: partial, as: UTF8.self)
            // Reuse small metadata buffers without holding onto megabytes after an artwork reply.
            if partial.count > 16_384 { partial = Data() }
            else { partial.removeAll(keepingCapacity: true) }
            handle(Self(line))
            start = chunk.index(after: newline)
        }
        partial.append(chunk[start...])
    }
}

/// One long-lived scripting process answers Now Playing reads over stdin/stdout, instead of a new
/// `osascript` launch per poll. Requests are answered in order. It also says when playback changes, so Brim
/// reads then instead of asking at all. A helper that hangs or quits comes back by itself, and a periodic
/// one-shot comparison stops trusting its answers if it ever disagrees.
final class NowPlayingHelper: @unchecked Sendable {
    static let shared = NowPlayingHelper()
    private let lock = NSLock()
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private struct Request {
        let id: Int
        let continuation: CheckedContinuation<String?, Never>
        let timeout: Task<Void, Never>
    }
    private var pending: [Request] = []
    private let writer = DispatchQueue(label: "Brim.NowPlaying.write", qos: .userInitiated)
    private let writeLine: @Sendable (FileHandle, Data) throws -> Void

    init(writeLine: @escaping @Sendable (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }) {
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
        Log.media.error("Now Playing helper answers not trusted: \(reason, privacy: .public)")
        let failed = lock.withLock { distrustedUntil = ProcessInfo.processInfo.systemUptime + Self.distrustFor; let failed = tearDownLocked(); relaunchLaterLocked(); return failed }
        failed.forEach { $0.resume(returning: nil) }
    }
    /// MediaService requests the initial snapshot itself. Only a *restart* needs a catch-up.
    func keepListening() {
        lock.withLock {
            guard !keepAlive else { return }
            keepAlive = true
            quickExits = 0
            _ = launchIfNeededLocked()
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
    /// The helper frames complete lines as bytes before decoding UTF-8.
    static func requestLine(_ arguments: [String]) -> Data? {
        try? JSONSerialization.data(withJSONObject: arguments, options: .withoutEscapingSlashes)
    }
    func read(_ arguments: [String]) async -> String? {
        guard !Task.isCancelled, let line = Self.requestLine(arguments) else { return nil }
        return await withCheckedContinuation { continuation in
            let queued = lock.withLock {
                guard let input = launchIfNeededLocked() else { return false }
                nextID += 1
                let id = nextID
                let timeout = Task.detached(priority: .utility) { [weak self] in
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    self?.failRequest(id, timedOut: true)
                }
                pending.append(Request(id: id, continuation: continuation, timeout: timeout))
                // A full pipe must never keep the timeout, reply handler or stop() from taking
                // the lock. Enqueue in request order and only ever write to this launch's pipe.
                writer.async { [weak self] in
                    guard let self, self.lock.withLock({ self.input === input }) else { return }
                    do { try self.writeLine(input, line + Data([0x0A])) }
                    catch { self.failRequest(id, timedOut: false) }
                }
                return true
            }
            if !queued { continuation.resume(returning: nil) }
        }
    }
    private func failRequest(_ id: Int, timedOut: Bool) {
        let failed: [CheckedContinuation<String?, Never>] = lock.withLock {
            guard pending.contains(where: { $0.id == id }) else { return [] }
            if timedOut { Log.media.notice("Now Playing helper didn’t answer in time; restarting it") }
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
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", SystemMediaBridge.serveScript]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { self?.receive(chunk, from: launch) }
        }
        process.terminationHandler = { [weak self] ended in self?.ended(ended) }
        do { try process.run() } catch {
            Log.media.error("Couldn’t start the Now Playing helper: \(error.localizedDescription, privacy: .public)")
            relaunchLaterLocked(); return nil
        }
        self.process = process; self.input = stdin.fileHandleForWriting; served = 0; buffer.removeAll()
        lastVerified = launchedAt
        return input
    }
    private func receive(_ chunk: Data, from launch: Int) {
        var replies: [(CheckedContinuation<String?, Never>, String)] = []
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
                case .reply(let text):
                    guard !pending.isEmpty else { return }
                    served += 1
                    let request = pending.removeFirst()
                    request.timeout.cancel()
                    replies.append((request.continuation, text))
                }
            }
        }
        replies.forEach { $0.0.resume(returning: $0.1) }
        changed?()
    }
    private func ended(_ process: Process) {
        let failed: [CheckedContinuation<String?, Never>] = lock.withLock {
            guard process === self.process else { return [] }
            let failed = tearDownLocked(); relaunchLaterLocked(); return failed
        }
        failed.forEach { $0.resume(returning: nil) }
    }
    /// Stops the helper and hands back every waiting request so the caller can fail them outside the lock.
    private func tearDownLocked() -> [CheckedContinuation<String?, Never>] {
        let waiting = pending.map { request in
            request.timeout.cancel()
            return request.continuation
        }
        pending.removeAll()
        if let process, process.isRunning { process.terminate() }
        if let input { writer.async { try? input.close() } }
        process = nil; input = nil; buffer.removeAll()
        return waiting
    }
    func stop() {
        let failed = lock.withLock {
            keepAlive = false
            restart?.cancel(); restart = nil; catchUpOnLaunch = false
            return tearDownLocked()
        }
        failed.forEach { $0.resume(returning: nil) }
    }
}

enum SystemMediaBridge {
    static let bootstrap = #"""
    ObjC.import('Foundation');
    function scalar(object, key) {
        try { const value = ObjC.unwrap(object.valueForKey(key)); return value === undefined ? null : value; }
        catch (_) { return null; }
    }
    function pathData(path) {
        try { return ObjC.unwrap(path.data.base64EncodedStringWithOptions(0)); } catch (_) { return ''; }
    }
    function targetedController(path) {
        const request = requestClass.alloc.initWithPlayerPath(path);
        const controller = $.NSClassFromString('MRNowPlayingController').alloc.initWithDestination(request.destination);
        // Never fall back to the route controller if this runtime cannot bind a player.
        if (!controller.playerPath.isEqual(path)) return null;
        return controller;
    }
    // Cache the class only. The route, player path and capabilities can all
    // change between reads, including between showing and using a control.
    let requestClass;
    function frameworkReady() {
        if (requestClass) return true;
        const bundle = $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework');
        if (bundle.load) requestClass=$.NSClassFromString('MRNowPlayingRequest');
        return !!requestClass;
    }
    """#
    static let playerFunctions = #"""
    function identity(info) {
        const k = 'kMRMediaRemoteNowPlayingInfo';
        return String(scalar(info,k+'ContentItemIdentifier') || scalar(info,k+'UniqueIdentifier') || '');
    }
    function pathFromData(encoded) {
        const data = $.NSData.alloc.initWithBase64EncodedStringOptions(encoded,0);
        return $.NSClassFromString('MRPlayerPath').alloc.initWithData(data);
    }
    // Only targeted reads and commands need AppKit. Resolve the one class we use
    // without importing the whole framework's scripting metadata into the helper.
    let runningApplication;
    function runningPlayer(pid) {
        if (!runningApplication) {
            if (!$.NSBundle.bundleWithPath('/System/Library/Frameworks/AppKit.framework').load) return null;
            runningApplication = $.NSClassFromString('NSRunningApplication');
        }
        return runningApplication.runningApplicationWithProcessIdentifier(pid);
    }
    function bound(path) {
        const source = String(scalar(path.client,'bundleIdentifier') || '');
        const pid = Number(scalar(path.client,'processIdentifier'));
        const app = runningPlayer(pid);
        if (!app || !app.bundleIdentifier || ObjC.unwrap(app.bundleIdentifier) !== source || app.terminated) return null;
        const request = requestClass;
        if (request.localNowPlayingPlayerPath.isEqual(path)) {
            return {path:path, info:request.localNowPlayingItem.nowPlayingInfo, commands:request.localSupportedCommands, close:function(){}};
        }
        const controller = targetedController(path);
        if (!controller) return null;
        controller.beginLoadingUpdates;
        const end = Date.now()+700;
        let response, info;
        do {
            $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.025));
            response = controller.response;
            try { info = response.playbackQueue.nowPlayingInfo; if (scalar(info,'kMRMediaRemoteNowPlayingInfoTitle')) break; } catch (_) {}
        } while (Date.now()<end);
        if (!response || !info) { controller.endLoadingUpdates; return null; }
        return {path:response.playerPath, info:info, commands:response.supportedCommands,
                rate:scalar(response,'playbackRate'), close:function(){controller.endLoadingUpdates;}};
    }
    // Some players publish an artwork ID and dimensions, but no bytes. Ask for the
    // current item only, on the same player path. No URL fetch or lasting subscription.
    let missedCover = '', missedTwice = false;
    function requestedCover(path, result, artworkID) {
        const k='kMRMediaRemoteNowPlayingInfo';
        if (!result.title || !artworkID || !result.playerPath) return null;
        const key=JSON.stringify([result.playerPath,result.identifier,result.title,artworkID]);
        // A later announcement can complete a late cover. Repeated position updates
        // must not keep asking for an image the player cannot supply.
        if (key===missedCover && missedTwice) return null;
        missedTwice = key===missedCover;
        missedCover = key;
        const destination=requestClass.alloc.initWithPlayerPath(path).destination;
        const config=$.NSClassFromString('MRNowPlayingControllerConfiguration').alloc.initWithDestination(destination);
        const queue=$.NSClassFromString('MRPlaybackQueueRequest').defaultPlaybackQueueRequest;
        queue.artworkWidth=128; queue.artworkHeight=128;
        config.requestPlaybackQueue=true; config.playbackQueueRequest=queue;
        const controller=$.NSClassFromString('MRNowPlayingController').alloc.initWithConfiguration(config);
        if (!controller.playerPath.isEqual(path)) return null;
        try {
            controller.beginLoadingUpdates;
            for (const delay of [0.005,0.030]) {
                $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(delay));
                const response=controller.response;
                if (!response || response.isNil()) continue;
                if (!response.playerPath.isEqual(path)) return null;
                const info=response.playbackQueue.nowPlayingInfo;
                if (!info || info.isNil()) continue;
                if (identity(info)!==result.identifier || scalar(info,k+'Title')!==result.title ||
                    scalar(info,k+'ArtworkIdentifier')!==artworkID) return null;
                const data=info.objectForKey(k+'ArtworkData');
                if (data && data.length>0 && data.length<2000000) {
                    missedCover=''; missedTwice=false;
                    return data;
                }
            }
        } finally { controller.endLoadingUpdates; }
        return null;
    }
    function supportsSeek(commands) {
        try {
            const count=Number(commands.count);
            for (let i=0;i<count;i++) {
                const c=commands.objectAtIndex(i);
                if (Number(scalar(c,'command'))===24 && scalar(c,'enabled')===true) return true;
            }
        } catch(_) {}
        return false;
    }
    function snapshotFrom(value, held) {
        const path=value.path, client=path.client, info=value.info, k='kMRMediaRemoteNowPlayingInfo';
        let rate=scalar(info,k+'PlaybackRate');
        if (rate===null) rate=value.rate;
        if (rate===undefined || rate===null) rate=0;
        let position=scalar(info,k+'ElapsedTime');
        const timestamp=scalar(info,k+'Timestamp');
        if (position!==null && rate>0 && timestamp && typeof timestamp.getTime==='function') position+=Math.max(0,(Date.now()-timestamp.getTime())/1000)*rate;
        const result={available:true,title:scalar(info,k+'Title'),artist:scalar(info,k+'Artist'),source:scalar(client,'bundleIdentifier'),parentSource:scalar(client,'parentApplicationBundleIdentifier'),sourceName:scalar(client,'displayName'),
                      processID:Number(scalar(client,'processIdentifier')), playerPath:pathData(path),identifier:identity(info),rate:rate,duration:scalar(info,k+'Duration'),position:position,canSeek:supportsSeek(value.commands)};
        if (held===null) return result; // Sleep timer checks need no image.
        // A held cover costs no additional request or image transfer. Use inline data first.
        try {
            const key=String(result.source||'system.nowplaying')+'\n'+result.title+'\n'+result.identifier;
            if (held && held(key)) result.coverHeld=true;
            else {
                const inline=info.objectForKey(k+'ArtworkData');
                const art=inline && inline.length>0 && inline.length<2000000 ? inline :
                    requestedCover(path,result,scalar(info,k+'ArtworkIdentifier'));
                if (art) result.artwork=ObjC.unwrap(art.base64EncodedStringWithOptions(0));
            }
        } catch(_) {} // Older runtimes can still supply metadata and use the native adapters.
        return result;
    }
    """#
    static let readFunction = #"""
    function readOnce(argv, held) {
        if (!frameworkReady()) return JSON.stringify({available:false});
        let value;
        try {
            const request=requestClass;
            if (argv.length>=2) {
                const app=runningPlayer(Number(argv[1]));
                if (!app || !app.bundleIdentifier || ObjC.unwrap(app.bundleIdentifier)!==argv[0] || app.terminated) return JSON.stringify({available:true});
                const client=$.NSClassFromString('MRClient').alloc.initWithProcessIdentifierBundleIdentifier(Number(argv[1]),argv[0]);
                const path=$.NSClassFromString('MRPlayerPath').alloc.initWithOriginClientPlayer(request.localNowPlayingPlayerPath.origin,client,$());
                value=bound(path);
            } else {
                const path=request.localNowPlayingPlayerPath;
                const item=request.localNowPlayingItem;
                if (!path.isEqual(request.localNowPlayingPlayerPath)) return JSON.stringify({available:true,changing:true});
                value={path:path,info:item.nowPlayingInfo,commands:request.localSupportedCommands,rate:scalar(item.metadata,'playbackRate'),close:function(){}};
            }
            return JSON.stringify(value ? snapshotFrom(value, held) : {available:true});
        } catch(_){return JSON.stringify({available:false});}
        finally {if(value)value.close();}
    }
    """#
    static let readScript = bootstrap + playerFunctions + readFunction + "\nfunction run(argv) { return readOnce(argv); }"
    private static let timingScript = bootstrap + playerFunctions + readFunction + "\nfunction run(argv) { return readOnce(argv, null); }"
    /// Avoid allocating an NSString per pipe read in JavaScript for Automation.
    /// Keep only an incomplete line. Most reads are one complete request.
    static let requestFraming = #"""
    function requestReader(receive) {
        const newline=$('\n').dataUsingEncoding($.NSUTF8StringEncoding);
        let partial=null;
        return function(data) {
            const size=Number(data.length);
            let start=0;
            while (start<size) {
                const end=data.rangeOfDataOptionsRange(newline,0,$.NSMakeRange(start,size-start));
                if (!Number(end.length)) {
                    if (!partial) partial=$.NSMutableData.data;
                    partial.appendData(start===0 ? data : data.subdataWithRange($.NSMakeRange(start,size-start)));
                    break;
                }
                const next=Number(end.location)+1;
                let line=start===0 && next===size ? data : data.subdataWithRange($.NSMakeRange(start,next-start));
                start=next;
                if (partial) {
                    partial.appendData(line);
                    line=partial;
                    partial=null;
                }
                receive(line);
            }
        };
    }
    """#
    /// The helper: one JSON argument array per input line, one JSON reply per output line, in order. A read is
    /// `["read", source, process, covers held...]`, with no source for whatever macOS shows. It also listens
    /// for MediaRemote's change notifications, which macOS delivers to this Apple tool but not to Brim, and writes
    /// `changed` once a burst of them settles, so Brim reads when something happens instead of asking every few seconds.
    /// `listening` on its first line says the notifications are on.
    static let serveScript = bootstrap + playerFunctions + readFunction + commandFunction + seekFunction + requestFraming + #"""
    function run() {
        const input=$.NSFileHandle.fileHandleWithStandardInput, output=$.NSFileHandle.fileHandleWithStandardOutput;
        let done=false, changedAt=0, lastAt=0, announcedAt=0;
        function write(text) { output.writeData($(String(text).replace(/\n/g,' ')+'\n').dataUsingEncoding($.NSUTF8StringEncoding)); }
        const answer=requestReader(function(line) {
            // Let MediaRemote deliver queued updates before answering.
            $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.01));
            let reply;
            try {
                const request=$.NSJSONSerialization.JSONObjectWithDataOptionsError(line,0,null);
                const tag=ObjC.unwrap(request.firstObject);
                switch (tag) {
                case 'command': reply=sendCommand(ObjC.deepUnwrap(request).slice(1)); break;
                case 'seek': reply=sendSeek(ObjC.deepUnwrap(request).slice(1)); break;
                case 'read':
                case 'timing':
                    const source=ObjC.unwrap(request.objectAtIndex(1));
                    const target=source?[source,ObjC.unwrap(request.objectAtIndex(2))]:[];
                    // Cover keys contain two newlines and cannot equal a read header field.
                    // Check them in place instead of copying every cached title into JavaScript.
                    reply=readOnce(target,tag==='timing'?null:key=>request.containsObject(key));
                    break;
                default: reply=JSON.stringify({available:false});
                }
            } catch(_) { reply=JSON.stringify({available:false}); }
            write(reply);
        });
        ObjC.registerSubclass({name:'BrimNowPlayingHelper', methods:{
            'received:':{types:['void',['id']], implementation:function(note) {
                const data=note.userInfo.objectForKey('NSFileHandleNotificationDataItem');
                if (!data || !Number(data.length)) { done=true; return; }
                answer(data);
                input.readInBackgroundAndNotify;
            }},
            'changed:':{types:['void',['id']], implementation:function(note) {
                lastAt=nowMS(); if (!changedAt) changedAt=lastAt;
            }}
        }});
        // Selector registrations are weak. Keep the receiver live through the last turn of the run loop:
        // losing it silences both playback events and stdin without exiting the helper.
        const observer=$.BrimNowPlayingHelper.alloc.init;
        const processInfo=$.NSProcessInfo.processInfo;
        function nowMS() { return processInfo.systemUptime * 1000; }
        const center=$.NSNotificationCenter.defaultCenter;
        center.addObserverSelectorNameObject(observer,'received:',$('NSFileHandleReadCompletionNotification'),input);
        // Keep per-player events for pinned and background players. The global events handle
        // changes of route or session. Ignore duplicate origin, queue and display-name events.
        for (const name of [
            'kMRMediaRemoteNowPlayingInfoDidChangeNotification',
            'kMRMediaRemotePlayerNowPlayingInfoDidChangeNotification',
            'kMRMediaRemoteNowPlayingApplicationDidChangeNotification',
            'kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification',
            'kMRMediaRemoteNowPlayingApplicationPlaybackStateDidChangeNotification',
            'kMRMediaRemotePlayerIsPlayingDidChangeNotification',
            '_MRMediaRemotePlayerPlaybackStateDidChangeNotification',
            'kMRMediaRemoteActivePlayerPathsDidChange',
            'kMRMediaRemoteNowPlayingPlayerDidChange',
            'kMRMediaRemoteActivePlayerDidChange'
        ]) center.addObserverSelectorNameObject(observer,'changed:',$(name),$());
        try {
            if (frameworkReady()) {
                ObjC.bindFunction('MRMediaRemoteRegisterForNowPlayingNotifications',['void',['id']]);
                $.MRMediaRemoteRegisterForNowPlayingNotifications($.NSOperationQueue.mainQueue.underlyingQueue);
                write('listening');
            }
        } catch(_) {}
        input.readInBackgroundAndNotify;
        // A change arrives as a burst of notifications: say so once it has been quiet for 0.15 seconds, so a track
        // change is read when it's done rather than halfway; a burst that goes on is still reported every 0.6
        // seconds, and never more than every 0.3.
        while (!done) {
            let deadline=$.NSDate.distantFuture;
            if (changedAt) {
                const due=Math.max(Math.min(lastAt+150,changedAt+600),announcedAt+300);
                deadline=$.NSDate.dateWithTimeIntervalSinceNow(Math.max(10,due-nowMS())/1000);
            }
            $.NSRunLoop.currentRunLoop.runModeBeforeDate($.NSDefaultRunLoopMode,deadline);
            if (!changedAt) continue;
            const later=nowMS();
            if ((later-lastAt>=150 || later-changedAt>=600) && later-announcedAt>=300) { write('changed'); changedAt=0; announcedAt=later; }
        }
        $.NSNotificationCenter.defaultCenter.removeObserver(observer);
        return '';
    }
    """#
    static let commandFunction = #"""
    function sendCommand(argv) {
        if(!frameworkReady())return 'unavailable';
        const command=Number(argv[0]);
        if([0,1,4,5].indexOf(command)<0)return 'unsupported';
        if(!argv[4])return 'item-changed';
        let value;
        try {
            const path=pathFromData(argv[4]);
            if(String(scalar(path.client,'bundleIdentifier'))!==argv[1])return 'source-changed';
            value=bound(path);
            if(!value)return 'unavailable';
            if(!value.path.isEqual(path) || String(scalar(value.info,'kMRMediaRemoteNowPlayingInfoTitle') || '')!==argv[2] || identity(value.info)!==argv[3])return 'item-changed';
            const controller=targetedController(path);
            if(!controller)return 'unavailable';
            if(argv[5]==='validate')return 'validated';
            controller.sendCommandOptionsCompletion(command,$.NSDictionary.dictionary,null);
            return 'submitted';
        } catch(_){return 'failed';} finally {if(value)value.close();}
    }
    """#
    static let commandScript = bootstrap + playerFunctions + commandFunction + "\nfunction run(argv) { return sendCommand(argv); }"
    /// Through the helper when it's up, so a click doesn't wait for a scripting launch. A helper that doesn't answer is
    /// a failure, never a reason to try again: the first attempt may have worked, and skipping twice is worse.
    private static func perform(_ tag: String, script: String, arguments: [String]) async -> (String, Bool) {
        let helper = NowPlayingHelper.shared
        guard helper.isRunning else { return await MediaScriptRunner.run(script, javaScript: true, arguments: arguments) }
        guard let reply = await helper.read([tag] + arguments) else { return ("", false) }
        return (reply, true)
    }
    static func send(_ request: MediaPlaybackRequest, validateOnly: Bool = false) async -> MediaCommandResult {
        let (result, success) = await perform("command", script: commandScript,
            arguments: [String(request.action.code), request.item.source, request.item.title, request.item.identifier,
                        request.item.playerPath, validateOnly ? "validate" : "send"])
        return success ? MediaCommandResult(rawValue: result) ?? .failed : .failed
    }
    static let seekFunction = #"""
    function sendSeek(argv) {
        if(!frameworkReady())return 'unavailable';
        if(!argv[5])return 'item-changed';
        let value;
        try {
            const path=pathFromData(argv[5]);
            if(String(scalar(path.client,'bundleIdentifier'))!==argv[0])return 'source-changed';
            value=bound(path);
            if(!value)return 'unavailable';
            if(!value.path.isEqual(path) || String(scalar(value.info,'kMRMediaRemoteNowPlayingInfoTitle') || '')!==argv[1] || identity(value.info)!==argv[2])return 'item-changed';
            const duration=Number(scalar(value.info,'kMRMediaRemoteNowPlayingInfoDuration')),position=Number(argv[3]);
            if(!Number.isFinite(duration)||duration<=0||!Number.isFinite(position)||position<0||position>duration)return 'invalid';
            if(!supportsSeek(value.commands))return 'unsupported';
            const controller=targetedController(path);if(!controller)return 'unavailable';
            const options=$.NSDictionary.dictionaryWithObjectForKey($.NSNumber.numberWithDouble(position),'kMRMediaRemoteOptionPlaybackPosition');
            if(argv[4]==='validate')return 'validated';
            controller.sendCommandOptionsCompletion(24,options,null);return 'submitted';
        }catch(_){return 'failed';}finally{if(value)value.close();}
    }
    """#
    static let seekScript = bootstrap + playerFunctions + seekFunction + "\nfunction run(argv) { return sendSeek(argv); }"
    static func seek(_ request: MediaSeekRequest, validateOnly: Bool = false) async -> Bool {
        guard request.position.isFinite, request.position >= 0 else { return false }
        let (result, success) = await perform("seek", script: seekScript,
            arguments: [request.item.source, request.item.title, request.item.identifier, String(request.position), validateOnly ? "validate" : "send", request.item.playerPath])
        return success && result == (validateOnly ? "validated" : "submitted")
    }
    /// `coversHeld`: keys of the covers the caller already has (`MediaCoverCache.key`), which the helper leaves out.
    static func snapshot(for player: MediaPlayer, coversHeld: [String] = []) async -> SystemMediaSnapshot? {
        await read([player.source, String(player.processID)], coversHeld: coversHeld)
    }
    static func snapshot(coversHeld: [String] = []) async -> SystemMediaSnapshot? { await read([], coversHeld: coversHeld) }
    static func timingSnapshot(for player: MediaPlayer) async -> SystemMediaSnapshot? {
        await read([player.source, String(player.processID)], coversHeld: nil)
    }
    private static func decode(_ text: String?) -> SystemMediaSnapshot? {
        guard let data = text?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SystemMediaSnapshot.self, from: data)
    }
    private static func oneShotSnapshot(_ arguments: [String], artwork: Bool) async -> SystemMediaSnapshot? {
        guard !Task.isCancelled else { return nil }
        let (text, success) = await MediaScriptRunner.run(artwork ? readScript : timingScript, javaScript: true, arguments: arguments)
        return success ? decode(text) : nil
    }
    /// A nil cover list requests timing and identity only, including on the fallback path.
    private static func read(_ arguments: [String], coversHeld: [String]?) async -> SystemMediaSnapshot? {
        let helper = NowPlayingHelper.shared
        let artwork = coversHeld != nil
        let request = [artwork ? "read" : "timing"] + (arguments.isEmpty ? ["", ""] : arguments) + (coversHeld ?? [])
        guard !Task.isCancelled else { return nil }
        guard helper.trusted else { return await oneShotSnapshot(arguments, artwork: artwork) }
        guard let fromHelper = decode(await helper.read(request)) else { return await oneShotSnapshot(arguments, artwork: artwork) }
        guard helper.dueForVerification(), let fresh = await oneShotSnapshot(arguments, artwork: artwork), !agrees(fromHelper, fresh) else { return fromHelper }
        // Playback can change between the two reads, so one mismatch proves nothing: compare a second pair. Not trusting
        // the helper sends every later read through a scripting launch of its own.
        guard let again = decode(await helper.read(request)), let confirm = await oneShotSnapshot(arguments, artwork: artwork) else {
            return fresh.available ? fresh : fromHelper
        }
        if agrees(again, confirm) { return again }
        // During rapid skips both pairs can span different tracks. Only quarantine
        // a helper that stayed put while two fresh reads agreed on a different state.
        if confirmsStaleHelper(first: fromHelper, fresh: fresh, second: again, confirm: confirm) {
            helper.distrust(reason: "two stable reads disagreed with matching fresh snapshots")
        }
        return confirm.available ? confirm : again
    }
    static func confirmsStaleHelper(first: SystemMediaSnapshot, fresh: SystemMediaSnapshot,
                                    second: SystemMediaSnapshot, confirm: SystemMediaSnapshot) -> Bool {
        guard fresh.available, confirm.available,
              ![first, fresh, second, confirm].contains(where: { $0.changing == true }) else { return false }
        return agrees(first, second) && agrees(fresh, confirm) && !agrees(second, confirm)
    }
    /// The parts that would make the island show the wrong thing. Position naturally drifts between reads.
    static func agrees(_ a: SystemMediaSnapshot, _ b: SystemMediaSnapshot) -> Bool {
        a.available == b.available && a.title == b.title && a.source == b.source && a.identifier == b.identifier
            && ((a.rate ?? 0) > 0) == ((b.rate ?? 0) > 0)
    }
    static func command(_ command: String, source: String) async -> Bool {
        guard ["playpause", "next track", "previous track"].contains(command),
              let snapshot = await snapshot(), snapshot.hasMedia, snapshot.source == source else { return false }
        let action: MediaPlaybackAction = command == "playpause" ? ((snapshot.rate ?? 0) > 0 ? .pause : .play) : command == "next track" ? .next : .previous
        let item = MediaItemIdentity(source: source, title: snapshot.title ?? "", identifier: snapshot.identifier ?? "", playerPath: snapshot.playerPath ?? "")
        return await send(.init(item: item, action: action)) == .submitted
    }
}

struct MediaItemIdentity: Equatable, Sendable {
    let source: String
    let title: String
    let identifier: String
    var playerPath: String = ""
}

struct MediaSeekRequest: Sendable {
    let item: MediaItemIdentity
    let position: Double
    static func make(item: MediaItemIdentity?, timeline: MediaTimeline?, position: Double, supported: Bool) -> Self? {
        guard supported, let item, let timeline, timeline.usable, position.isFinite else { return nil }
        return Self(item: item, position: min(timeline.duration, max(0, position)))
    }
}

enum MediaPlaybackAction: String, Sendable {
    case play, pause, next, previous
    var code: Int { switch self { case .play: 0; case .pause: 1; case .next: 4; case .previous: 5 } }
    var appleScript: String { switch self { case .play: "play"; case .pause: "pause"; case .next: "next track"; case .previous: "previous track" } }
}
struct MediaPlaybackRequest: Sendable {
    let item: MediaItemIdentity
    let action: MediaPlaybackAction
}
enum MediaCommandResult: String, Sendable {
    case submitted, validated, unavailable, unsupported, failed
    case sourceChanged = "source-changed", itemChanged = "item-changed"
    var stale: Bool { self == .sourceChanged || self == .itemChanged }
}
