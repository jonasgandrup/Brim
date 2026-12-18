import Foundation
import Testing
@testable import Brim

private func feed(_ version: String = "0.10.0", draft: Bool = false, preview: Bool = false,
                  digest: String = String(repeating: "a", count: 64), name: String? = nil) -> Data {
    Data("""
    {"tag_name":"v\(version)","draft":\(draft),"prerelease":\(preview),
      "assets":[{"name":"\(name ?? "Brim-\(version).dmg")","digest":"sha256:\(digest)","state":"uploaded",
      "browser_download_url":"https://example.com/other.dmg"}]}
    """.utf8)
}

@Test func stableReleaseOrderingAndLinks() throws {
    let next = try #require(try BrimRelease.newer(in: feed(), than: "0.9.9"))
    #expect(next.version == "0.10.0")
    #expect(next.download.absoluteString == "https://github.com/jonasgandrup/Brim/releases/download/v0.10.0/Brim-0.10.0.dmg")
    #expect(try BrimRelease.newer(in: feed(), than: "0.10.0") == nil)
    #expect(try BrimRelease.newer(in: feed(), than: "1.0.0") == nil)
}

@Test func rejectIncompleteOrUntrustedReleaseMetadata() {
    for data in [feed(draft: true), feed(preview: true), feed("0.5.0-rc"), feed("0.5.0/other"),
                 feed("0.05.0"), feed(digest: "bad"), feed(name: "Other.dmg"), Data()] {
        #expect(throws: (any Error).self) { try BrimRelease.newer(in: data, than: "0.4.2") }
    }
}

@Test @MainActor func dailyChecksCacheOnlySuccessfulResponsesAndCanBeDisabled() async throws {
    let suite = "BrimUpdates.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let updates = SoftwareUpdates(defaults: defaults, version: "0.4.2") { feed() }
    #expect(!updates.message.contains(updates.version))
    updates.setAutomatic(true)
    for _ in 0..<100 where updates.checked == nil { try await Task.sleep(for: .milliseconds(10)) }
    updates.setAutomatic(false)
    #expect(updates.status == .available)
    #expect(updates.message.contains("0.10.0"))
    let date = try #require(updates.checked)
    let cached = SoftwareUpdates(defaults: defaults, version: "0.10.0") { throw URLError(.notConnectedToInternet) }
    #expect(cached.status == .current)
    #expect(!cached.message.contains(cached.version))
    cached.setAutomatic(true)
    await Task.yield()
    #expect(cached.status == .current)
    await cached.check()?.value
    #expect(cached.status == .failed)
    #expect(cached.checked == date)
    cached.setAutomatic(false)
    let settings = Preferences(defaults: defaults)
    settings.automaticUpdateChecks = false
    #expect(!Preferences(defaults: defaults).automaticUpdateChecks)
}

@Test func updateIntegrityAndAtomicReplacement() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: folder) }
    let old = folder.appendingPathComponent("old"), new = folder.appendingPathComponent("new")
    try Data("abc".utf8).write(to: old)
    try UpdateInstaller.verify(old, digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(throws: UpdateInstaller.Failure.self) { try UpdateInstaller.verify(old, digest: String(repeating: "0", count: 64)) }
    #expect(throws: UpdateInstaller.Failure.self) { try UpdateInstaller.swap(old, new) }
    #expect(try Data(contentsOf: old) == Data("abc".utf8))
    try Data("next".utf8).write(to: new)
    try UpdateInstaller.swap(old, new)
    #expect(try Data(contentsOf: old) == Data("next".utf8))
    #expect(try Data(contentsOf: new) == Data("abc".utf8))
    #expect(!UpdateInstaller.supported)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BRIM_TEST_GITHUB"] == "1"))
func liveGitHubRelease() async throws {
    let data = try await BrimRelease.fetch()
    let release = try #require(try BrimRelease.newer(in: data, than: "0.0.0"))
    print("Latest published Brim release", release.version)
    #expect(try BrimRelease.newer(in: data, than: release.version) == nil)
}

@Test @MainActor func offlineRelaunchRespectsRetryAndManualCheckBypassesIt() async throws {
    let suite = "BrimUpdates.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let offline = SoftwareUpdates(defaults: defaults, version: "0.4.2") { throw URLError(.notConnectedToInternet) }
    await offline.check()?.value
    #expect(offline.checked == nil)
    let relaunched = SoftwareUpdates(defaults: defaults, version: "0.4.2") { feed() }
    #expect((3500...3600).contains(relaunched.nextDelay))
    relaunched.setAutomatic(true)
    defer { relaunched.setAutomatic(false) }
    await Task.yield()
    #expect(relaunched.status == .idle)
    await relaunched.check()?.value
    #expect(relaunched.status == .available)
    #expect(defaults.object(forKey: "lastReleaseFailure") == nil)
    #expect((86300...86400).contains(relaunched.nextDelay))
}

@Test @MainActor func switchingAutomaticChecksOffCancelsInflightWork() async throws {
    let suite = "BrimUpdates.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let updates = SoftwareUpdates(defaults: defaults, version: "0.4.2") {
        try await Task.sleep(for: .seconds(30))
        return feed()
    }
    updates.setAutomatic(true)
    for _ in 0..<100 where updates.status == .idle { try await Task.sleep(for: .milliseconds(10)) }
    #expect(updates.status == .checking)
    updates.setAutomatic(false)
    await Task.yield()
    #expect(updates.status == .idle && updates.nextDelay == 0)
}

@Test @MainActor func automaticChecksRequireOptInAndKeepExplicitChoices() throws {
    let suite = "BrimUpdates.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = Preferences(defaults: defaults)
    #expect(!settings.automaticUpdateChecks)
    settings.automaticUpdateChecks = true
    #expect(Preferences(defaults: defaults).automaticUpdateChecks)
    settings.automaticUpdateChecks = false
    #expect(!Preferences(defaults: defaults).automaticUpdateChecks)
}
