import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Run with scripts/benchmark.sh. Synthetic inputs only, no media or Downloads access.
@main @MainActor enum Benchmarks {
    static func measure(_ name: String, _ work: () async -> Int) async {
        var times = [Double]()
        var expected: Int?
        for _ in 0..<22 {
            let start = DispatchTime.now().uptimeNanoseconds
            let count = await work()
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            if let expected {
                precondition(count == expected)
                times.append(Double(elapsed) / 1e6)
            }
            expected = count
        }
        print(name, String(format: "%.4f ms", times.sorted()[10]), "check", expected!)
    }

    static func main() async throws {
        // Sample both sides of the hour rollover, including fractional seconds.
        let times = (0..<1000).map { 3575.0 + Double($0) / 20 }
        let labels: [(String, Int, (TimeInterval) -> String)] = [
            ("Stopwatch", 9000, { IslandTime.stopwatch($0, fractions: true) }),
            ("Countdown", 6038, IslandTime.countdown),
            ("Playback", 6000, IslandTime.playback)
        ]
        for (name, expected, label) in labels {
            await measure("\(name), 1000 island labels") {
                var bytes = 0
                for time in times { bytes += label(time).utf8.count }
                precondition(bytes == expected)
                return bytes
            }
        }
        let keys = ["read", "", ""] + (0..<24).map { "com.apple.Music\n🎵 Song \($0) / Title\nID \($0)" }
        await measure("Encode 100 requests, 24 cover keys") {
            var bytes = 0
            for _ in 0..<100 { bytes += NowPlayingHelper.requestLine(keys)!.count }
            return bytes
        }
        // Rebuild each request as the bridge does. Include the first encode
        // and compare stable cover lists against a changing player.
        let covers = Array(keys.dropFirst(3))
        for changes in [false, true] {
            await measure("Frame 100 media reads, changing player=\(changes)") {
                var encoder = NowPlayingHelper.ReadLine()
                var bytes = 0
                for index in 0..<100 {
                    let player = changes && index.isMultiple(of: 2) ? "Music" : "Video"
                    let line = encoder.encode(["read", player, "7"] + covers)!
                    precondition(line.last == 10)
                    bytes += line.count
                }
                precondition(bytes == 112900)
                return bytes
            }
        }
        let chunks = Array(repeating: Data(repeating: 65, count: 4096), count: 512) + [Data("\nchanged\n".utf8)]
        await measure("Media pipe, 2 MiB") {
            var partial = Data(), size = 0
            for chunk in chunks {
                NowPlayingHelperLine.consume(chunk, partial: &partial) { line in
                    if case .reply(let data) = line { size += data.count }
                    if line == .changed { size += 1 }
                }
            }
            precondition(size == 2_097_153 && partial.isEmpty)
            return size
        }
        let json = [Data(#"{"available":true,"title":"Music","artwork":""#.utf8)] + chunks.dropLast() + [Data("\"}\n".utf8)]
        await measure("Media pipe through JSON decode, 2 MiB") {
            var partial = Data(), reply: Data?
            for chunk in json {
                NowPlayingHelperLine.consume(chunk, partial: &partial) { line in
                    if case .reply(let data) = line { reply = data }
                }
            }
            let snapshot = try! JSONDecoder().decode(SystemMediaSnapshot.self, from: reply!)
            precondition(snapshot.title == "Music" && snapshot.artwork?.utf8.count == 2_097_152)
            return snapshot.artwork!.utf8.count
        }
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        for count in [20, 500] {
            typealias Event = (id: String, title: String, start: Date, end: Date, allDay: Bool, meetingURL: URL?)
            var events = [Event]()
            for i in 0..<count {
                let start = now.addingTimeInterval(Double(i * 37 % count) * 60 - 60)
                events.append((String(i), "Meeting", start, start + 1800, false, nil))
            }
            await measure("Calendar selection, \(count) events") {
                var result = CalendarChoice<Event>(now: now)
                for event in events {
                    result.consider(event, start: event.start, end: event.end, allDay: event.allDay)
                }
                precondition(result.shown?.start == now - 60 && result.upcoming?.start == now + 60)
                return result.shown!.title.count + result.upcoming!.title.count
            }
        }
        await benchmarkSwitcher()
        let frame = CGRect(x: 10, y: 10, width: 800, height: 600)
        let candidates = (1...300).map { ThumbnailMatch.Candidate(windowID: UInt32($0), pid: 7, title: "Editor", frame: frame) }
        await measure("Ambiguous previews, 100 of 300") {
            var rejected = 0
            for i in 0..<100 {
                if ThumbnailMatch.pick(windowID: nil, pid: 7, title: "Editor", frame: frame.offsetBy(dx: CGFloat(i % 5), dy: 0), from: candidates) == nil {
                    rejected += 1
                }
            }
            precondition(rejected == 100)
            return rejected
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<2000 { try Data().write(to: root.appendingPathComponent("file-\(i).txt")) }
        let urls = (0..<1000).map { root.appendingPathComponent("file-\($0).txt", isDirectory: false) }
        for count in [5, 1000] {
            let batch = Array(urls.prefix(count))
            await measure("Shelf drop, \(count) files") {
                let files = ShelfFile.adding(batch, to: [])
                precondition(files.count == count && files.last?.url == batch.last?.standardizedFileURL)
                return files.count
            }
        }
        await measure("Finder drop preparation, 1000 files without bookmarks") {
            let prepared = await ShelfFile.prepareDrop(urls, existing: []) { _ in nil }
            precondition(prepared.count == urls.count && prepared.last?.file.url == urls.last?.standardizedFileURL)
            return prepared.count
        }
        let existing = ShelfFile.adding(urls, to: [])
        let extra = root.appendingPathComponent("file-1000.txt", isDirectory: false)
        await measure("Shelf add one file to 1000 existing files") {
            let files = ShelfFile.adding([extra], to: existing)
            precondition(files.count == 1001 && files.last?.url == extra.standardizedFileURL)
            return files.count
        }
        await measure("Shelf re-drop, 1000 existing files") {
            let files = ShelfFile.adding(urls, to: existing)
            precondition(files == existing)
            return files.count
        }
        var bookmarks = ShelfBookmarks()
        let reference = Data(repeating: 1, count: 512)
        for file in existing { bookmarks.restore(reference, for: file.url, isStale: false) }
        await measure("Shelf snapshot, 1000 cached bookmarks") {
            let data = bookmarks.snapshot(for: existing) { _ in preconditionFailure() }
            precondition(data.count == existing.count)
            return data.count
        }
        let extended = existing + [ShelfFile(url: extra.standardizedFileURL)]
        await measure("Shelf append and remove, 1000 cached bookmarks") {
            let added = bookmarks.snapshot(for: extended) { _ in reference }
            let kept = bookmarks.snapshot(for: existing) { _ in preconditionFailure() }
            precondition(added.count == extended.count && kept.count == existing.count)
            return added.count + kept.count
        }
        let package = root.appendingPathComponent("film.download", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        let plist = ["DownloadEntryProgressBytesSoFar": 120, "DownloadEntryProgressTotalToLoad": 240]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try data.write(to: package.appendingPathComponent("Info.plist"))
        try Data([1]).write(to: package.appendingPathComponent("film"))
        let safari = DownloadScanner(directory: root)
        let packageFD = await safari.openDirectory()
        precondition(packageFD >= 0)
        defer { close(packageFD) }
        _ = await safari.read(listDirectory: true)
        for age in [0, 3600] {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(age))], ofItemAtPath: package.path)
            await measure("Safari progress, package age \(age)s") {
                let result = await safari.read(listDirectory: false)!
                precondition(result.running.count == 1 && result.running.first?.fraction == 0.5)
                return Int(result.running.first!.bytes!)
            }
        }
        try FileManager.default.removeItem(at: package)
        let scanner = DownloadScanner(directory: root)
        let fd = await scanner.openDirectory()
        precondition(fd >= 0)
        defer { close(fd) }
        for count in [1, 50] {
            for i in 0..<count { try Data([1]).write(to: root.appendingPathComponent("clip-\(i).part")) }
            let initial = await scanner.read(listDirectory: true)!
            precondition(initial.running.count == count)
            for list in [true, false] {
                await measure("Downloads, \(count) active, list=\(list)") {
                    let result = await scanner.read(listDirectory: list)!
                    precondition(result.running == initial.running && result.finished.isEmpty)
                    return result.running.count
                }
            }
        }
    }

    static func benchmarkSwitcher() async {
        let count = 200
        let ids = (0..<count).map { $0.isMultiple(of: 7) ? nil : UInt32($0) }
        let ranks = (0..<count).map { $0 % 20 }
        let stack = Dictionary(uniqueKeysWithValues: (0..<count).map { (UInt32($0), ($0 * 37) % count) })
        await measure("Order 200 windows and prioritize previews") {
            let order = SwitcherOrder.positions(windowIDs: ids, appRanks: ranks, stack: stack)
            let jobs = PreviewQueue.positions(count: order.count, selection: 90)
            precondition(order.count == count && jobs.first == 90)
            return jobs.reduce(0) { $0 + order[$1] }
        }
        for separator in ["-", "—"] {
            let titles = (0..<count).map { "Proposal \($0) \(separator) Budget draft \(separator) September" }
            await measure("Filter 200 window titles across six keystrokes (\(separator))") {
                let prepared = titles.map { SwitcherFilter.Text(title: $0, app: "TextEdit") }
                var matches = 0
                for query in ["b", "bu", "bud", "budg", "budge", "budget"] {
                    let filter = SwitcherFilter(query: query)
                    matches += prepared.filter(filter.matches).count
                }
                precondition(matches == 6 * count)
                return matches
            }
        }
        // Deterministic service times model uneven capture latency. No screen access.
        await measure("Schedule 16 simulated captures with four workers") {
            var finished = 0
            await PreviewQueue.run(count: 16, limit: 4) { index in
                try? await Task.sleep(for: .milliseconds(index.isMultiple(of: 4) ? 8 : 1))
                finished += 1
            }
            precondition(finished == 16)
            return finished
        }
    }
}
