import Foundation
import Testing
@testable import Brim

@Test func shelfDropsDeduplicateNormalizedPathsAndPreserveOrder() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let a = directory.appendingPathComponent("a"), b = directory.appendingPathComponent("b")
    try Data().write(to: a)
    try Data().write(to: b)
    let web = try #require(URL(string: "https://example.com"))
    let first = ShelfFile.adding([b, web, b, directory.appendingPathComponent("missing")], to: [])
    let result = ShelfFile.adding([a, directory.appendingPathComponent("./b"), a], to: first)
    #expect(result.map(\.url) == [b.standardizedFileURL, a.standardizedFileURL])
    let large = ShelfFile.adding(Array(repeating: a, count: 100) + [b], to: first)
    #expect(large == result)
}

@Test func shelfOnlyCreatesBookmarksForNewOrStaleReferences() {
    var cache = ShelfBookmarks()
    let files = (0..<1000).map { ShelfFile(url: URL(fileURLWithPath: "/sample/file-\($0)", isDirectory: false)) }
    var writes = 0
    func create(_ url: URL) -> Data? {
        writes += 1
        return Data(url.lastPathComponent.utf8)
    }
    let first = cache.snapshot(for: files, create: create)
    #expect(writes == 1000)
    let kept = cache.snapshot(for: Array(files.dropFirst()), create: create)
    #expect(writes == 1000 && kept == Array(first.dropFirst()))
    let again = cache.snapshot(for: files, create: create)
    #expect(writes == 1001 && again == first)
    cache.restore(Data([1]), for: files[0].url, isStale: true)
    let failed = cache.snapshot(for: files) { _ in nil }
    #expect(failed.first == Data([1]))
    let retried = cache.snapshot(for: files, create: create)
    #expect(writes == 1002 && retried == first)
}

@Test func calendarSelectionKeepsStableTiesAndBoundaryTimes() {
    let now = Date(timeIntervalSinceReferenceDate: 1234)
    var choice = CalendarChoice<String>(now: now)
    choice.consider("Ended", start: now - 60, end: now, allDay: false)
    choice.consider("Holiday", start: now - 60, end: now + 60, allDay: true)
    #expect(choice.shown == nil && choice.upcoming == nil)
    choice.consider("Later", start: now + 300, end: now + 400, allDay: false)
    choice.consider("First", start: now + 30, end: now + 60, allDay: false)
    choice.consider("Tied", start: now + 30, end: now + 40, allDay: false)
    #expect(choice.shown == "First" && choice.upcoming == "First")
    choice.consider("Starting", start: now, end: now + 60, allDay: false)
    #expect(choice.shown == "Starting" && choice.upcoming == "First")
}

@Test func shelfSingleAndBatchDropsAgreeOnExistingAndAliasedPaths() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let urls = (0..<20).map { root.appendingPathComponent("file-\($0)", isDirectory: false) }
    for url in urls { try Data().write(to: url) }
    let initial = ShelfFile.adding(Array(urls.prefix(18)), to: [])
    let drop = [urls[3], root.appendingPathComponent("./file-7"), urls[19], urls[19], urls[18]]
    let oneAtATime = drop.reduce(initial) { ShelfFile.adding([$1], to: $0) }
    #expect(oneAtATime.map(\.url) == (Array(urls.prefix(18)) + [urls[19], urls[18]]).map(\.standardizedFileURL))
    #expect(ShelfFile.adding(drop, to: initial) == oneAtATime)
}
