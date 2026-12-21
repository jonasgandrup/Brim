import Foundation
import Testing
@testable import Brim

@Test func islandTimesKeepRoundingAndPadding() {
    #expect(IslandTime.stopwatch(-1, fractions: true) == "0:00.00")
    #expect(IslandTime.stopwatch(9.0625, fractions: true) == "0:09.06")
    #expect(IslandTime.stopwatch(3599.999, fractions: true) == "59:59.99")
    #expect(IslandTime.stopwatch(3600.25, fractions: true) == "1:00:00.25")
    #expect(IslandTime.stopwatch(360001) == "100:00:01")
    #expect(IslandTime.countdown(-0.2) == "0:00")
    #expect(IslandTime.countdown(59.01) == "1:00")
    #expect(IslandTime.countdown(3599.01) == "1:00:00")
    #expect(IslandTime.playback(3599.99) == "59:59")
    #expect(IslandTime.playback(1e20) == "240:00:00")
    #expect(IslandTime.playback(.nan) == "—")
    #expect(IslandTime.playback(.infinity) == "—")
}

@Test func islandTimesAgreeWithTheOriginalFormats() {
    for tick in 0..<1000 {
        let value = 3575 + Double(tick) / 20
        let whole = Int(value)
        let text = whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
        #expect(IslandTime.playback(value) == text)
        #expect(IslandTime.countdown(Double(whole)) == text)
        #expect(IslandTime.stopwatch(value, fractions: true) == text + String(format: ".%02d", Int(value * 100) % 100))
    }
}
