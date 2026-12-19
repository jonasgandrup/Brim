import Foundation
import Testing
@testable import Brim

@Test func switcherSearchMatchesEveryWordAcrossTitleAndApp() {
    #expect(SwitcherFilter(query: "").matches(title: "Inbox", app: "Mail"))
    #expect(SwitcherFilter(query: "mail inb").matches(title: "Inbox", app: "Mail"))
    #expect(SwitcherFilter(query: "RESUME").matches(title: "Résumé.pdf", app: "Preview"))
    #expect(!SwitcherFilter(query: "mail budget").matches(title: "Inbox", app: "Mail"))
}

@Test func switcherPreviewsMatchByWindowNumberThenByBounds() {
    let frame = CGRect(x: 100, y: 80, width: 900, height: 600)
    let candidates: [ThumbnailMatch.Candidate] = [
        .init(windowID: 11, pid: 7, title: "Inbox", frame: frame),
        .init(windowID: 12, pid: 7, title: "Other", frame: frame.offsetBy(dx: 400, dy: 0)),
        .init(windowID: 13, pid: 8, title: "Inbox", frame: frame),
    ]
    #expect(ThumbnailMatch.pick(windowID: 12, pid: 7, title: "Inbox", frame: frame, from: candidates) == 12)
    // Without a number, a differing title no longer blocks the match; bounds decide.
    #expect(ThumbnailMatch.pick(windowID: nil, pid: 7, title: "Inbox — Mail", frame: frame.offsetBy(dx: 2, dy: 1), from: candidates) == 11)
    // Two equally close windows of the same app are ambiguous, so no preview rather than the wrong one.
    let twins = [ThumbnailMatch.Candidate(windowID: 1, pid: 7, title: nil, frame: frame), .init(windowID: 2, pid: 7, title: nil, frame: frame)]
    #expect(ThumbnailMatch.pick(windowID: nil, pid: 7, title: "A", frame: frame, from: twins) == nil)
}

@Test func largeArtworkRepliesAndSplitUnicodeStayInOrder() {
    var partial = Data()
    var replies: [NowPlayingHelperLine] = []
    let payload = "🎵" + String(repeating: "A", count: 2_000_000)
    let bytes = Data(("listening\n" + payload + "\nchanged\nnext\n").utf8)
    // Split the emoji and the large payload, then deliver several lines in the final chunk.
    for chunk in [bytes[..<12], bytes[12..<100_000], bytes[100_000...]] {
        NowPlayingHelperLine.consume(chunk, partial: &partial) { replies.append($0) }
    }
    #expect(replies == [.listening, .reply(Data(payload.utf8)), .changed, .reply(Data("next".utf8))])
    #expect(partial.isEmpty)
}

@Test func helperAnnouncementsAreToldApartFromAnswers() {
    #expect(NowPlayingHelperLine(Data("listening".utf8)) == .listening)
    #expect(NowPlayingHelperLine(Data("changed".utf8)) == .changed)
    // The script's own empty return value when it ends isn't an answer to anything.
    #expect(NowPlayingHelperLine(Data("".utf8)) == .ignored)
    #expect(NowPlayingHelperLine(Data(#"{"available":true}"#.utf8)) == .reply(Data(#"{"available":true}"#.utf8)))
}

@Test func partialDownloadNamesMapToTheirFinalFiles() {
    let found = TransferScan.partials(in: ["a.zip.crdownload", "movie.mp4.download", "notes.txt", ".hidden.crdownload", "x.part", ".crdownload"])
    #expect(found.map(\.final).sorted() == ["a.zip", "movie.mp4", "x"])
    #expect(TransferScan.safariProgress(["DownloadEntryProgressBytesSoFar": 25, "DownloadEntryProgressTotalToLoad": 100]).fraction == 0.25)
    #expect(TransferScan.safariProgress(["DownloadEntryProgressBytesSoFar": 25]).fraction == nil)
    #expect(TransferScan.safariProgress([:]).bytes == nil)
    #expect(TransferScan.quarantineAgent("0083;5f8e8f1a;sharingd;1234") == "sharingd")
    #expect(TransferScan.quarantineAgent("junk") == nil)
    let known = TransferActivity(kind: .download, name: "a", fraction: 0.5)
    let unknown = TransferActivity(kind: .download, name: "b", fraction: nil)
    #expect(TransferScan.combinedFraction([]) == nil)
    #expect(TransferScan.combinedFraction([known]) == 0.5)
    let complete = TransferActivity(kind: .download, name: "c", fraction: 1)
    #expect(TransferScan.combinedFraction([known, complete]) == 0.75)
    #expect(TransferScan.combinedFraction([known, unknown]) == nil)
}

@Test func aPartialDownloadNobodyWritesToIsStalled() throws {
    let now = Date()
    #expect(TransferScan.isStalled(lastWrite: now.addingTimeInterval(-121), now: now))
    #expect(!TransferScan.isStalled(lastWrite: now.addingTimeInterval(-10), now: now))
    #expect(!TransferScan.isStalled(lastWrite: nil, now: now))
    let package = FileManager.default.temporaryDirectory.appendingPathComponent("brim-\(UUID().uuidString).download")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: package) }
    let old = now.addingTimeInterval(-3600)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: package.path)
    let inside = package.appendingPathComponent("partial")
    try Data("x".utf8).write(to: inside)
    try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: inside.path)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: package.path)
    let newest = try #require(TransferScan.lastWrite(of: package))
    #expect(abs(newest.timeIntervalSince(now)) < 2)
}

@Test func progressReadsOnlyTrackedFilesAndReconcilesARename() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appendingPathComponent("film.part")
    try Data([1]).write(to: first)
    let scanner = DownloadScanner(directory: root)
    let fd = await scanner.openDirectory()
    try #require(fd >= 0)
    defer { close(fd) }
    let initial = await scanner.read(listDirectory: true)
    try Data([1, 2, 3]).write(to: first)
    try Data([1]).write(to: root.appendingPathComponent("other.part"))
    let progress = await scanner.read(listDirectory: false)
    #expect(progress?.running.count == 1 && progress?.running.first?.bytes == 3)
    #expect(initial?.running.first?.id == progress?.running.first?.id)
    try FileManager.default.moveItem(at: first, to: root.appendingPathComponent("film"))
    let renamed = await scanner.read(listDirectory: false)
    #expect(renamed?.running.map(\.name) == ["other"])
    #expect(renamed?.finished.map(\.name) == ["film"])
    let repeated = await scanner.read(listDirectory: true)
    #expect(repeated?.finished.isEmpty == true)
}

@Test func helperFramingWorksAtEveryByteBoundary() {
    let bytes = Data("skip\n🎧\nchanged\n\nnext\ntail".utf8)
    for split in 4...bytes.count {
        var partial = Data(), lines: [NowPlayingHelperLine] = []
        for chunk in [bytes[4..<split], Data(), bytes[split...]] {
            NowPlayingHelperLine.consume(chunk, partial: &partial) { lines.append($0) }
        }
        #expect(lines == [.ignored, .reply(Data("🎧".utf8)), .changed, .ignored, .reply(Data("next".utf8))])
        #expect(partial == Data("tail".utf8))
    }
}

@Test func thumbnailFallbackRespectsTitlesAndAmbiguityInAnyOrder() {
    let frame = CGRect(x: 0, y: 0, width: 900, height: 600)
    func candidate(_ id: UInt32, _ x: CGFloat, _ title: String?) -> ThumbnailMatch.Candidate {
        .init(windowID: id, pid: 7, title: title, frame: frame.offsetBy(dx: x, dy: 0))
    }
    func pick(_ candidates: [ThumbnailMatch.Candidate]) -> UInt32? {
        ThumbnailMatch.pick(windowID: nil, pid: 7, title: "Match", frame: frame, from: candidates)
    }
    let near = candidate(1, 0, nil), titled = candidate(2, 4, "Match")
    #expect(pick([near, titled]) == 2)
    #expect(pick([titled, near]) == 2)
    #expect(pick([near, candidate(3, 12, "Match")]) == 1)
    #expect(pick([titled, candidate(3, 4.5, "Match"), near]) == nil)
    #expect(pick([candidate(3, 5, "Match"), near, titled]) == 2)
    #expect(pick([]) == nil)
}

@Test func downloadOrderTracksStallsResumptionAndReplacement() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let two = root.appendingPathComponent("clip2.part")
    let ten = root.appendingPathComponent("clip10.part")
    try Data([1]).write(to: ten)
    try Data([2]).write(to: two)
    let scanner = DownloadScanner(directory: root)
    let fd = await scanner.openDirectory()
    try #require(fd >= 0)
    defer { close(fd) }
    let initial = await scanner.read(listDirectory: true)
    #expect(initial?.running.map(\.name) == ["clip2", "clip10"])
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: two.path)
    let stalled = await scanner.read(listDirectory: false)
    #expect(stalled?.running.map(\.name) == ["clip10"])
    try Data([3, 4]).write(to: two)
    try FileManager.default.removeItem(at: ten)
    let resumed = await scanner.read(listDirectory: false)
    #expect(resumed?.running.map(\.name) == ["clip2"])
    #expect(resumed?.running.first?.bytes == 2)
    #expect(resumed?.removed == ["clip10.part"])
    #expect(resumed?.finished.isEmpty == true)
}

@Test func safariPackageReadsChangingProgressInsideAnOldDirectory() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let package = root.appendingPathComponent("video.download")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let scanner = DownloadScanner(directory: root)
    let fd = await scanner.openDirectory()
    try #require(fd >= 0)
    defer { close(fd) }
    for bytes in [1, 2] {
        let plist = ["DownloadEntryProgressBytesSoFar": bytes, "DownloadEntryProgressTotalToLoad": 4]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try data.write(to: package.appendingPathComponent("Info.plist"))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: package.path)
        let result = await scanner.read(listDirectory: bytes == 1)
        #expect(result?.running.first?.fraction == Double(bytes) / 4)
    }
    let old = Date().addingTimeInterval(-3600)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: package.appendingPathComponent("Info.plist").path)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: package.path)
    let stopped = try #require(await scanner.read(listDirectory: false))
    #expect(stopped.running.isEmpty && stopped.finished.isEmpty)
    try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: package.path)
    let restarted = try #require(await scanner.read(listDirectory: true))
    #expect(restarted.running.first?.fraction == 0.5)
}

@Test func partialNamesPreserveUnicodeAndMatchExtensionsCaseInsensitively() {
    let names = ["📦.ZIP.Part", ".hidden.part", "ø.crDOWNLOAD", "notes.pdf", "a.b.OpDownload", "c.partial", "no-extension"]
    let found = TransferScan.partials(in: names)
    #expect(found.map(\.final) == ["📦.ZIP", "ø", "a.b", "c"])
}

@Test func downloadListingPreservesUnicodeAndLongNamesAcrossRefreshes() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let names = ["Århus-🍎", "Cafe\u{301}", "東京", String(repeating: "a", count: 230)]
    for name in names + [".hidden"] {
        try Data([1]).write(to: directory.appendingPathComponent(name + ".part"))
    }
    let scanner = DownloadScanner(directory: directory)
    let fd = await scanner.openDirectory()
    defer { if fd >= 0 { close(fd) } }
    let first = try #require(await scanner.read(listDirectory: true))
    #expect(Set(first.running.map(\.name)) == Set(names))
    for name in names {
        try FileManager.default.moveItem(at: directory.appendingPathComponent(name + ".part"),
                                         to: directory.appendingPathComponent(name))
    }
    let next = try #require(await scanner.read(listDirectory: true))
    #expect(next.running.isEmpty)
    #expect(Set(next.finished.map(\.name)) == Set(names))
    #expect(next.removed == Set(names.map { $0 + ".part" }))
}

@Test func directoryRefreshDistinguishesAdditionsFromSameSizeReplacements() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let scanner = DownloadScanner(directory: root)
    let fd = await scanner.openDirectory()
    try #require(fd >= 0)
    defer { close(fd) }
    let first = root.appendingPathComponent("a #%.part")
    try Data([1]).write(to: first)
    let initial = try #require(await scanner.read(listDirectory: true))
    #expect(initial.running.map(\.name) == ["a #%"])
    try Data([1]).write(to: root.appendingPathComponent("b.part"))
    let added = try #require(await scanner.read(listDirectory: true))
    #expect(added.removed.isEmpty && added.running.count == 2)
    try FileManager.default.moveItem(at: first, to: root.appendingPathComponent("c.part"))
    let replaced = try #require(await scanner.read(listDirectory: true))
    #expect(replaced.removed == ["a #%.part"])
    #expect(replaced.running.map(\.name) == ["b", "c"])
    #expect(replaced.finished.isEmpty)
}
