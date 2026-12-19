import AppKit
import Darwin

struct MediaPlayer: Identifiable, Codable, Equatable, Sendable {
    let source: String
    let name: String
    let processID: Int32
    var id: String { "\(source):\(processID)" }
}

private typealias ClientsReply = @convention(block) (NSArray?) -> Void
private typealias ReadClients = @convention(c) (UnsafeRawPointer, ClientsReply) -> Void

@MainActor private final class DiscoveryCompletion {
    private var continuation: CheckedContinuation<[MediaPlayer], Never>?
    private var timeout: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<[MediaPlayer], Never>) {
        self.continuation = continuation
        timeout = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self.finish([])
        }
    }
    func finish(_ players: [MediaPlayer]) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel(); timeout = nil
        continuation.resume(returning: players)
    }
}

@MainActor enum MediaPlayerDiscovery {
    // Keep the image resident while asynchronous framework replies can be in flight.
    private static let framework = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY | RTLD_LOCAL)
    private typealias Register = @convention(c) (UnsafeRawPointer) -> Void
    private typealias Unregister = @convention(c) () -> Void

    static func observeChanges(_ changed: @escaping @MainActor @Sendable () -> Void) -> [NSObjectProtocol]? {
        guard let framework, let register = dlsym(framework, "MRMediaRemoteRegisterForNowPlayingNotifications"),
              dlsym(framework, "MRMediaRemoteUnregisterForNowPlayingNotifications") != nil,
              let queue = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_dispatch_main_q") else { return nil }
        let tokens = SystemMediaBridge.notificationNames.map { name in
            NotificationCenter.default.addObserver(forName: .init(name), object: nil, queue: .main) { _ in
                Task { @MainActor in changed() }
            }
        }
        unsafeBitCast(register, to: Register.self)(UnsafeRawPointer(queue))
        return tokens
    }

    static func stopObservingChanges() {
        guard let framework, let unregister = dlsym(framework, "MRMediaRemoteUnregisterForNowPlayingNotifications") else { return }
        unsafeBitCast(unregister, to: Unregister.self)()
    }

    /// Only resolve an explicitly pinned app. A running app is not by itself
    /// evidence of a playable session, so this never populates the picker.
    static func runningPin(_ pin: MediaPlayer) -> MediaPlayer? {
        let matches = NSRunningApplication.runningApplications(withBundleIdentifier: pin.source).filter { !$0.isTerminated }
        guard matches.count == 1, let app = matches.first, app.processIdentifier > 0 else { return nil }
        return MediaPlayer(source: pin.source, name: app.localizedName ?? pin.name, processID: app.processIdentifier)
    }
    static func players() async -> [MediaPlayer] {
        guard let framework, let pointer = dlsym(framework, "MRMediaRemoteGetNowPlayingClients"),
              let queue = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_dispatch_main_q") else { return [] }
        return await withCheckedContinuation { continuation in
            let completion = DiscoveryCompletion(continuation)
            let reply: ClientsReply = { clients in
                // The explicit main dispatch queue owns these borrowed Objective-C objects.
                MainActor.assumeIsolated {
                    let values = clients?.compactMap { value -> MediaPlayer? in
                        // A private class: asking it for a key it no longer has would raise, not return nil.
                        guard let client = value as? NSObject, ["bundleIdentifier", "processIdentifier"].allSatisfy({ client.responds(to: NSSelectorFromString($0)) }),
                              let source = client.value(forKey: "bundleIdentifier") as? String,
                              let process = client.value(forKey: "processIdentifier") as? NSNumber,
                              !source.isEmpty, process.int32Value > 0,
                              let app = NSRunningApplication(processIdentifier: process.int32Value), !app.isTerminated else { return nil }
                        return MediaPlayer(source: source, name: app.localizedName ?? source, processID: process.int32Value)
                    } ?? []
                    var seen: Set<String> = []
                    completion.finish(values.filter { seen.insert($0.id).inserted }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
                }
            }
            unsafeBitCast(pointer, to: ReadClients.self)(UnsafeRawPointer(queue), reply)
        }
    }
}
