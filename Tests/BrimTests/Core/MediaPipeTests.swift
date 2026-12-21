import Foundation
import Testing
@testable import Brim

/// Echo requests over real OS pipes without needing a live media session.
@Test func helperDeliversConcurrentRepliesToTheirOwnRequestsAcrossRestarts() async {
    let helper = NowPlayingHelper(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], report: { _ in })
    defer { helper.stop() }
    for _ in 0..<2 {
        helper.keepListening()
        let matched = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<24 {
                group.addTask {
                    let request = ["read", "🎵\n\(index)", String(repeating: "A", count: index == 1 ? 250_000 : index)]
                    let reply = await helper.read(request)
                    return reply != nil && reply == NowPlayingHelper.requestLine(request)
                }
            }
            var count = 0
            for await match in group where match { count += 1 }
            return count
        }
        #expect(matched == 24)
        helper.stop()
        #expect(!helper.isRunning)
        #expect(await helper.read(["stopped"]) == nil)
    }
}

@Test func mediaSnapshotsDecodeDirectlyFromOffsetAndFragmentedReplies() throws {
    let json = #"{"available":true,"title":"🎵","artwork":"AAAA"}"#
    let bytes = Data(("discardchanged\n" + json + "\n" + json + "\n").utf8)
    var partial = Data(), replies: [Data] = []
    for chunk in [bytes[7..<bytes.count - 5], bytes.suffix(5)] {
        NowPlayingHelperLine.consume(chunk, partial: &partial) { if case .reply(let data) = $0 { replies.append(data) } }
    }
    #expect(replies.count == 2)
    for reply in replies {
        let snapshot = try JSONDecoder().decode(SystemMediaSnapshot.self, from: reply)
        #expect(snapshot.hasMedia && snapshot.title == "🎵" && snapshot.artwork == "AAAA")
    }
}

@Test func helperRequestsKeepUnicodeInsideOneLine() throws {
    let arguments = ["read", "", "", "com.spotify.client\nBlåbærsyltetøj 🎵\nid"]
    let line = try #require(NowPlayingHelper.requestLine(arguments))
    #expect(!line.contains(0x0A))
    #expect(try JSONSerialization.jsonObject(with: line) as? [String] == arguments)
}

@Test func asciiCoverHintsRoundTripWithoutChangingFraming() throws {
    let arguments = ["read", "", ""] + (1...24).map { "app\nSong \($0)\nidentifier" }
    let line = try #require(NowPlayingHelper.requestLine(arguments))
    #expect(!line.contains(10))
    #expect(try JSONSerialization.jsonObject(with: line) as? [String] == arguments)
}

@Test func backgroundListenerCanBeStoppedOrReadImmediately() async {
    let helper = NowPlayingHelper(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], report: { _ in })
    defer { helper.stop() }
    for i in 0..<4 {
        helper.keepListening(inBackground: true)
        helper.stop()
        #expect(await helper.read(["stopped"]) == nil)
        helper.keepListening(inBackground: true)
        let request = ["read", String(i)]
        let result = await helper.read(request)
        #expect(result == NowPlayingHelper.requestLine(request))
        #expect(helper.isRunning)
        helper.stop()
    }
    #expect(!helper.isRunning)
}

@Test func repeatedReadLinesUseExactCoverKeysAndPlayer() throws {
    var encoder = NowPlayingHelper.ReadLine()
    let prefix = ["read", "Music", "1"]
    let inputs: [[String]] = [prefix + ["Café\n🎵"], prefix + ["Café\n🎵"], prefix + ["Cafe\u{301}\n🎵"],
                              prefix + ["a\0b"], prefix + ["a\0c"], ["read", "Video", "2", "a\0c"],
                              ["command", "next"], prefix, prefix + [String(repeating: "A", count: 20_000)]]
    for input in inputs {
        var expected = try #require(NowPlayingHelper.requestLine(input))
        expected.append(10)
        #expect(encoder.encode(input) == expected)
    }
}
