import AppKit
import SwiftUI
import Testing
@testable import Brim

@Test @MainActor func repeatedSendsKeepDistinctRowsInRecentHistory() {
    let tracker = TransferTracker()
    for count in 1...8 {
        tracker.beginAirDropSend(count: count)
        let id = tracker.running.first?.id
        tracker.endAirDropSend(error: nil)
        #expect(tracker.recent.first?.id == id)
    }
    #expect(tracker.recent.count == 5)
    #expect(Set(tracker.recent.map(\.id)).count == 5)
}

@Test @MainActor func replacingAWatchCannotPublishThePreviousDirectory() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let tracker = TransferTracker()
    defer { tracker.stop() }
    for name in ["former", "current"] {
        let directory = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([1]).write(to: directory.appendingPathComponent(name + ".part"))
        tracker.stop()
        tracker.start(directory: directory)
    }
    await tracker.scan()
    #expect(tracker.running.map(\.name) == ["current"])
    let id = try #require(tracker.running.first?.id)
    await tracker.scan()
    #expect(tracker.running.first?.id == id)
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

/// Render the native tab strip and pane together. Include the Clear button in
/// the measurement, especially when two visible rows turn into a scroll view.
@Test @MainActor func transferQueueFitsAcrossHistoryAndTabConfigurations() throws {
    let tracker = TransferTracker()
    let activities = ScriptActivities()
    defer { tracker.stop(); activities.clear() }
    for history in [false, true] {
        if history {
            tracker.beginAirDropSend(count: 2)
            tracker.endAirDropSend(error: nil)
        }
        for tabs in [true, false] {
            for jobs in 1...4 {
                activities.clear()
                for index in 0..<jobs {
                    activities.update(id: String(index), title: String(repeating: "Video ", count: 15),
                                      symbol: "film", progress: 0.4)
                }
                let width: CGFloat = jobs == 1 && !history ? 300 : 364
                let content = VStack(spacing: IslandLayout.tabGap) {
                    if tabs {
                        IslandTabBar(selection: .constant(.transfers), tabs: IslandTabBar.items(for: [.music, .transfers]))
                    }
                    TransfersPaneView(transfers: tracker, activities: activities, enabled: true, enable: {},
                                      addToShelf: nil, showsTabs: tabs)
                }.frame(width: width).fixedSize(horizontal: false, vertical: true)
                let size = NSHostingView(rootView: content).fittingSize
                #expect(size.height > 0 && size.height <= IslandLayout.paneMaxHeight)
                #expect(size.width == width)
                if history && tabs && jobs >= 2 { #expect(size.height == 176) }
            }
        }
    }
}

/// Optional local measurement. Timing is diagnostic only, never a pass/fail threshold.
@Test func measureDownloadProgressReads() async throws {
    guard ProcessInfo.processInfo.environment["BRIM_PROFILE_TRANSFERS"] == "1" else { return }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for i in 0..<2000 { try Data().write(to: root.appendingPathComponent("file-\(i).txt")) }
    try Data([1]).write(to: root.appendingPathComponent("sample.part"))
    let scanner = DownloadScanner(directory: root)
    let fd = await scanner.openDirectory()
    try #require(fd >= 0)
    defer { close(fd) }
    let baseline = await scanner.read(listDirectory: true)
    for list in [true, false] {
        var times: [Double] = []
        for _ in 0..<21 {
            let start = ProcessInfo.processInfo.systemUptime
            let sample = await scanner.read(listDirectory: list)
            times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            #expect(sample?.running == baseline?.running && sample?.running.count == 1)
        }
        print("BrimProfile listDirectory=\(list) medianMilliseconds=\(times.sorted()[10])")
    }
}

@Test @MainActor func deletingACompletedDownloadRetiresOnlyItsActions() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let tracker = TransferTracker()
    defer { tracker.stop() }
    let part = root.appendingPathComponent("clip.part")
    let final = root.appendingPathComponent("clip")
    try Data([1]).write(to: part)
    tracker.start(directory: root)
    await tracker.scan()
    try FileManager.default.moveItem(at: part, to: final)
    await tracker.scan()
    let finished = try #require(tracker.recent.first)
    #expect(finished.url?.lastPathComponent == "clip")
    try FileManager.default.removeItem(at: final)
    await tracker.scan()
    #expect(tracker.recent.first?.id == finished.id)
    #expect(tracker.recent.first?.url == nil)
}
