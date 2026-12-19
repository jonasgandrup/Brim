import Foundation
import Testing
@testable import Brim

@Test func switcherWrapsBothDirections() {
    #expect(SwitcherSelection.next(2, count: 3, backwards: false) == 0)
    #expect(SwitcherSelection.next(0, count: 3, backwards: true) == 2)
    #expect(SwitcherSelection.next(0, count: 0, backwards: false) == 0)
    #expect(SwitcherSelection.next(0, count: 1, backwards: true) == 0)
}

@Test func switcherOrdersFrontmostThenMostRecentlyUsed() {
    let recent: [pid_t] = [10, 30, 20]
    let ranks = SwitcherOrder(frontmost: 10, recent: recent)
    let order: [pid_t] = [20, 40, 30, 10].sorted { ranks.rank($0) < ranks.rank($1) }
    #expect(order == [10, 30, 20, 40])
}

@Test func switcherOrdersWindowsFrontToBackAcrossApps() {
    // Two apps with two windows each: the stack says which was used last, not which app.
    let ids: [UInt32?] = [11, 12, 21, 22, nil, 31]
    let ranks = [0, 0, 1, 1, 2, 3]
    #expect(SwitcherOrder.positions(windowIDs: ids, appRanks: ranks, stack: [11: 0, 21: 1, 12: 2, 22: 3]) == [0, 2, 1, 3, 4, 5])
    #expect(SwitcherOrder.positions(windowIDs: ids, appRanks: ranks, stack: [:]) == [0, 1, 2, 3, 4, 5])
    #expect(SwitcherSelection.initial(count: 3, firstIsCurrent: true, backwards: false) == 1)
    #expect(SwitcherSelection.initial(count: 3, firstIsCurrent: false, backwards: false) == 0)
    #expect(SwitcherSelection.initial(count: 1, firstIsCurrent: true, backwards: false) == 0)
    #expect(SwitcherSelection.initial(count: 3, firstIsCurrent: true, backwards: true) == 2)
    #expect(SwitcherSelection.initial(count: 0, firstIsCurrent: true, backwards: false) == 0)
}

@Test func switcherKeepsFirstRankAndStableTies() {
    let order = SwitcherOrder(frontmost: 2, recent: [1, 2, 1, 3])
    #expect(order.rank(1) == 1)
    #expect(order.rank(2) == 0)
    #expect(order.rank(3) < order.rank(42))
    #expect(SwitcherOrder.positions(windowIDs: [nil, 2, 3, 4, nil], appRanks: [1, 1, 1, 0, 1],
                                    stack: [3: 0]) == [2, 3, 0, 1, 4])
}

@Test func switcherPrioritizesClosestPreviews() {
    for count in 0...40 {
        for selection in -1...count {
            let expected = (0..<count).sorted { abs($0 - selection) < abs($1 - selection) }
            #expect(PreviewQueue.positions(count: count, selection: selection) == expected)
        }
    }
}

@Test @MainActor func switcherRefillsPreviewSlotsAsTheyFinish() async throws {
    var active = 0
    var peak = 0
    var finished: [Int] = []
    let gate = AsyncStream<Void>.makeStream()
    // Bound a failure if the queue ever goes back to waiting for an entire batch.
    let timeout = Task {
        try? await Task.sleep(for: .seconds(2))
        gate.continuation.finish()
    }
    defer { timeout.cancel() }
    await PreviewQueue.run(count: 12, limit: 2) { index in
        active += 1
        peak = max(active, peak)
        if index == 0 { for await _ in gate.stream {} }
        finished.append(index)
        active -= 1
        if index == 2 { gate.continuation.finish() }
    }
    #expect(peak <= 2)
    #expect(finished.sorted() == Array(0..<12))
    let third = try #require(finished.firstIndex(of: 2))
    let first = try #require(finished.firstIndex(of: 0))
    #expect(third < first)
}

@Test @MainActor func switcherCancelsQueuedPreviews() async {
    let ready = AsyncStream<Void>.makeStream()
    var started = 0
    let task = Task {
        await PreviewQueue.run(count: 100, limit: 2) { _ in
            started += 1
            if started == 2 { ready.continuation.finish() }
            try? await Task.sleep(for: .seconds(2))
        }
        ready.continuation.finish()
    }
    for await _ in ready.stream {}
    task.cancel()
    await task.value
    #expect(started == 2)
}

@Test func preparedSearchMatchesFoundationAcrossCharacterSets() {
    let titles = ["", "BUDGET-v2.1 (Q1)", "A/B+A? 100%", "Århus", "Re\u{301}sume\u{301}",
                  "東京", "Å\u{0}B", "A\u{0}B", "İstanbul", "Straße", "🍏"]
    for title in titles {
        let text = SwitcherFilter.Text(title: title, app: "TextEdit")
        let joined = title + " TextEdit"
        for query in ["", "  ", "text B", "a/b+a?", "budget v2.1", "100%", "resume", "århus",
                      "a", "straße", "STRASSE", "a\u{0}b", "東", "🍏", "İ", "a B"] {
            let expected = query.split(separator: " ").allSatisfy {
                joined.range(of: String($0), options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            #expect(SwitcherFilter(query: query).matches(text) == expected)
        }
    }
}

@Test func titleSeparatorsPreserveFoundationSearchBoundaries() {
    for separator in "·‐‑‒–—―‘’“”•…" {
        let title = "Draft\(separator)Budget"
        let text = SwitcherFilter.Text(title: title, app: "TextEdit")
        for query in ["budget", "DRAFT bu", "tB", "t-b", "t.b", "t'b", "t\"b", "...", String(separator), "\u{1}"] {
            let expected = query.split(separator: " ").allSatisfy {
                (title + " TextEdit").range(of: String($0), options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            #expect(SwitcherFilter(query: query).matches(text) == expected)
        }
    }
}

@Test func previewAmbiguityCanOnlyBeFinalInThePreferredGroup() {
    let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
    func candidate(_ id: UInt32, _ x: CGFloat, _ title: String = "A") -> ThumbnailMatch.Candidate {
        .init(windowID: id, pid: 7, title: title, frame: frame.offsetBy(dx: x, dy: 0))
    }
    func pick(_ first: ThumbnailMatch.Candidate, _ second: ThumbnailMatch.Candidate) -> UInt32? {
        ThumbnailMatch.pick(windowID: nil, pid: 7, title: "A", frame: frame, from: [first, second, candidate(3, 0)])
    }
    #expect(pick(candidate(1, 0.3), candidate(2, 0.8)) == nil)
    #expect(pick(candidate(1, 0, "B"), candidate(2, 0, "C")) == 3)
    #expect(pick(candidate(1, 1), candidate(2, 1)) == 3)
}
