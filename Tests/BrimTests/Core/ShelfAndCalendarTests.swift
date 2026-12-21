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

@Test func shelfTailEditsPreserveOrderAndRetryMissingBookmarks() {
    var cache = ShelfBookmarks()
    let files = (0..<5).map { ShelfFile(url: URL(fileURLWithPath: "/sample/file-\($0)", isDirectory: false)) }
    let data = (0..<5).map { Data([UInt8($0)]) }
    let first = Array(files.prefix(2))
    cache.restore(data[0], for: files[0].url, isStale: false)
    cache.restore(data[1], for: files[1].url, isStale: false)
    #expect(cache.snapshot(for: first) { _ in preconditionFailure() } == Array(data.prefix(2)))
    let incomplete = cache.snapshot(for: files) { url in
        if url == files[2].url { return data[2] }
        if url == files[4].url { return data[4] }
        return nil
    }
    #expect(incomplete == [data[0], data[1], data[2], data[4]])
    let complete = cache.snapshot(for: files) { url in
        #expect(url == files[3].url)
        return data[3]
    }
    #expect(complete == data)
    #expect(cache.snapshot(for: first) { _ in preconditionFailure() } == Array(data.prefix(2)))
    #expect(complete == data)
    let replaced = cache.snapshot(for: first + [files[2]]) { _ in Data([99]) }
    #expect(replaced == [data[0], data[1], Data([99])])
    cache.restore(Data([77]), for: files[0].url, isStale: false)
    let reordered = cache.snapshot(for: [files[1], files[0]]) { _ in preconditionFailure() }
    #expect(reordered == [data[1], Data([77])])
    #expect(cache.snapshot(for: []) { _ in preconditionFailure() }.isEmpty)
    #expect(cache.snapshot(for: first) { _ in nil }.isEmpty)
}

@Test func parallelDropMatchesSerialOrderAcrossChunkBoundaries() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let urls = (0..<265).map { root.appendingPathComponent("📁 \($0)", isDirectory: false) }
    for url in urls { try Data().write(to: url) }
    let existing = ShelfFile.adding([urls[2], urls[100]], to: [])
    var drop = urls
    drop.insert(root.appendingPathComponent("./📁 250"), at: 4)
    drop.append(urls[0])
    drop.append(root.appendingPathComponent("missing"))
    drop.append(try #require(URL(string: "https://example.com")))
    let expected = Array(ShelfFile.adding(drop, to: existing).dropFirst(existing.count))
    let prepared = await ShelfFile.prepareDrop(drop, existing: existing) { Data($0.path.utf8) }
    #expect(prepared.map(\.file) == expected)
    #expect(prepared.allSatisfy { $0.bookmark == Data($0.file.url.path.utf8) })
    let repeated = await ShelfFile.prepareDrop(drop, existing: existing + expected) { _ in preconditionFailure() }
    #expect(repeated.isEmpty)
}
