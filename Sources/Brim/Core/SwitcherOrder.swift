import Foundation

enum SwitcherSelection {
    static func next(_ current: Int, count: Int, backwards: Bool) -> Int {
        guard count > 0 else { return 0 }
        return (current + (backwards ? -1 : 1) + count) % count
    }
    /// One Tab reaches the previous window, unless the first in the list isn't the one you're already in.
    static func initial(count: Int, firstIsCurrent: Bool, backwards: Bool) -> Int {
        guard count > 0 else { return 0 }
        return backwards ? count - 1 : (firstIsCurrent ? min(1, count - 1) : 0)
    }
}

struct SwitcherOrder: Sendable {
    private let ranks: [pid_t: Int]
    private let unknown: Int

    init(frontmost: pid_t?, recent: [pid_t]) {
        var ranks = Dictionary(recent.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: { first, _ in first })
        if let frontmost { ranks[frontmost] = 0 }
        self.ranks = ranks
        unknown = recent.count + 1
    }
    func rank(_ pid: pid_t) -> Int { ranks[pid] ?? unknown }

    /// Resolve the stack once per window. Stable sorting preserves the app's
    /// accessibility order among minimized or otherwise unranked windows.
    static func positions(windowIDs: [UInt32?], appRanks: [Int], stack: [UInt32: Int]) -> [Int] {
        let depths = windowIDs.map { id in id.flatMap { stack[$0] } }
        return windowIDs.indices.sorted { first, second in
            switch (depths[first], depths[second]) {
            case let (a?, b?): a < b
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): appRanks[first] < appRanks[second]
            }
        }
    }
}

enum PreviewQueue {
    /// Selected tile first, alternating left and right until the ends of the row.
    static func positions(count: Int, selection: Int) -> [Int] {
        guard count > 0 else { return [] }
        let center = min(max(selection, 0), count - 1)
        var result = [center]
        result.reserveCapacity(count)
        for distance in 1..<max(center + 1, count - center) {
            if center >= distance { result.append(center - distance) }
            if center + distance < count { result.append(center + distance) }
        }
        return result
    }

    /// Keep a bounded number of asynchronous captures in flight. One slow
    /// window mustn't stall the entire row. Children share the panel's cancellation.
    @MainActor static func run(count: Int, limit: Int, perform: @escaping @MainActor @Sendable (Int) async -> Void) async {
        guard count > 0, limit > 0 else { return }
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<count {
                if index >= limit { _ = await group.next() }
                guard !Task.isCancelled else { break }
                group.addTask {
                    guard !Task.isCancelled else { return }
                    await perform(index)
                }
            }
        }
    }
}
