import AppKit
import Observation

/// Stable GitHub releases only. Neither links nor shell arguments come from arbitrary release text.
struct BrimRelease: Equatable, Sendable {
    let version: String
    let digest: String
    var fileName: String { "Brim-\(version).dmg" }
    var page: URL { URL(string: "https://github.com/jonasgandrup/Brim/releases/tag/v\(version)")! }
    var download: URL { URL(string: "https://github.com/jonasgandrup/Brim/releases/download/v\(version)/\(fileName)")! }
    static let feed = URL(string: "https://api.github.com/repos/jonasgandrup/Brim/releases/latest")!
    private struct Release: Codable {
        struct Asset: Codable {
            let name: String
            let digest: String?
            let state: String
        }
        let tag_name: String
        let draft, prerelease: Bool
        let assets: [Asset]
    }

    static func components(_ value: String) throws -> [Int] {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init).joined(separator: ".") == value else { throw URLError(.cannotParseResponse) }
        return numbers
    }

    static func newer(in data: Data, than current: String) throws -> Self? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease, release.tag_name.first == "v" else { throw URLError(.cannotParseResponse) }
        let version = String(release.tag_name.dropFirst())
        guard try components(current).lexicographicallyPrecedes(components(version)) else { return nil }
        guard let raw = release.assets.first(where: { $0.name == "Brim-\(version).dmg" && $0.state == "uploaded" })?.digest,
              raw.hasPrefix("sha256:"), raw.utf8.count == 71,
              raw.dropFirst(7).allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw URLError(.resourceUnavailable) }
        return Self(version: version, digest: String(raw.dropFirst(7)).lowercased())
    }

    // Keep only the version and asset metadata. Release notes and contributor data stay out of preferences.
    static func cacheData(_ data: Data) throws -> Data {
        try JSONEncoder().encode(JSONDecoder().decode(Release.self, from: data))
    }

    static func fetch() async throws -> Data {
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Brim-macOS", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard response.url == feed, (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= 2_000_000 else { throw URLError(.badServerResponse) }
        return data
    }
}

@MainActor @Observable
final class SoftwareUpdates {
    enum Status: Equatable { case idle, checking, current, available, failed, installing, installFailed }
    private(set) var status = Status.idle
    private(set) var release: BrimRelease?
    private(set) var checked: Date?
    let version: String
    private let defaults: UserDefaults
    private let fetch: @Sendable () async throws -> Data
    @ObservationIgnored private var schedule: Task<Void, Never>?
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var automaticRequest = false
    private static let interval: TimeInterval = 86400
    private static let retry: TimeInterval = 3600
    var busy: Bool { status == .checking || status == .installing }

    init(defaults: UserDefaults = AppEnvironment.defaults,
         version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         fetch: @escaping @Sendable () async throws -> Data = BrimRelease.fetch) {
        self.defaults = defaults
        self.version = version
        self.fetch = fetch
        if let data = defaults.data(forKey: "lastReleaseCheck"),
           let date = defaults.object(forKey: "lastReleaseDate") as? Date, date <= Date(),
           let result = try? CachedResult(data, version) {
            checked = date
            release = result.release
            status = release == nil ? .current : .available
        }
    }

    private struct CachedResult {
        let release: BrimRelease?
        init(_ data: Data, _ version: String) throws { release = try BrimRelease.newer(in: data, than: version) }
    }

    func setAutomatic(_ enabled: Bool) {
        guard enabled != (schedule != nil) else { return }
        if !enabled {
            schedule?.cancel(); schedule = nil
            if automaticRequest {
                request?.cancel(); request = nil; automaticRequest = false
                status = release != nil ? .available : (checked == nil ? .idle : .current)
            }
            return
        }
        schedule = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = self?.nextDelay else { return }
                if delay > 0 { try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(60)) }
                guard !Task.isCancelled, let self else { return }
                if self.nextDelay <= 0 { self.check(automatic: true) }
                await self.request?.value
                // An install or a cancelled request may have left no new deadline.
                if self.nextDelay <= 0 { try? await Task.sleep(for: .seconds(Self.retry)) }
            }
        }
    }
    /// Remember failed attempts across launches without moving the last successful check.
    /// A manual check always bypasses the cooldown. Ignore future stamps after a clock change.
    var nextDelay: TimeInterval {
        let now = Date()
        func remaining(_ date: Date?, _ interval: TimeInterval) -> TimeInterval {
            guard let date, date <= now else { return 0 }
            return max(0, interval + date.timeIntervalSince(now))
        }
        let failure = defaults.object(forKey: "lastReleaseFailure") as? Date
        return max(remaining(checked, Self.interval), remaining(failure, Self.retry))
    }

    @discardableResult func check(automatic: Bool = false) -> Task<Void, Never>? {
        guard !busy else { return request }
        status = .checking
        automaticRequest = automatic
        let task = Task { [weak self, fetch] in
            do {
                let data = try await fetch()
                guard let self, !Task.isCancelled else { return }
                release = try BrimRelease.newer(in: data, than: version)
                let metadata = try BrimRelease.cacheData(data)
                checked = Date()
                defaults.removeObject(forKey: "lastReleaseFailure")
                defaults.set(metadata, forKey: "lastReleaseCheck")
                defaults.set(checked, forKey: "lastReleaseDate")
                status = release == nil ? .current : .available
            } catch {
                if !Task.isCancelled {
                    self?.defaults.set(Date(), forKey: "lastReleaseFailure")
                    self?.status = .failed
                }
            }
            if !Task.isCancelled { self?.request = nil; self?.automaticRequest = false }
        }
        request = task
        return task
    }

    var message: String {
        switch status {
        case .idle: String(localized: "No update checks yet.")
        case .checking: String(localized: "Checking for updates…")
        case .current: String(localized: "Brim is up to date.")
        case .available: String(localized: "Brim \(release?.version ?? "") is available.")
        case .failed: String(localized: "Couldn’t check for updates. Try again later.")
        case .installing: String(localized: "Verifying the update…")
        case .installFailed: String(localized: "Couldn’t install the update. Download it from GitHub.")
        }
    }
}

extension SoftwareUpdates {
    func install(restart: @escaping @MainActor () throws -> Void) {
        guard let release, !busy else { return }
        guard UpdateInstaller.supported else { status = .installFailed; return }
        status = .installing
        request = Task {
            defer { request = nil }
            do {
                try await UpdateInstaller.install(release)
                try restart()
            } catch { status = .installFailed }
        }
    }
}
