import Foundation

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
        let chunks = Array(repeating: Data(repeating: 65, count: 4096), count: 512) + [Data("\nchanged\n".utf8)]
        await measure("Media pipe, 2 MiB") {
            var partial = Data(), size = 0
            for chunk in chunks {
                NowPlayingHelperLine.consume(chunk, partial: &partial) { line in
                    if case .reply(let text) = line { size += text.utf8.count }
                    if line == .changed { size += 1 }
                }
            }
            precondition(size == 2_097_153 && partial.isEmpty)
            return size
        }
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
}
