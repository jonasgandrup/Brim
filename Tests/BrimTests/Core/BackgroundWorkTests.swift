import Foundation
import Testing
@testable import Brim

@Test(.timeLimit(.minutes(1))) @MainActor func delayedCallbacksCanReplaceCancelAndReschedule() async {
    let delay = MainActorDelay()
    let finished = AsyncStream<Void>.makeStream()
    var events = [Int]()
    delay.schedule(after: .zero) { events.append(1) }
    delay.schedule(after: .zero) { events.append(2) }
    delay.cancel()
    #expect(!delay.pending)
    delay.schedule(after: .zero) {
        #expect(!delay.pending)
        events.append(3)
        delay.schedule(after: .zero) {
            events.append(4)
            finished.continuation.finish()
        }
    }
    for await _ in finished.stream {}
    #expect(events == [3, 4] && !delay.pending)
}

@Test @MainActor func hoverOnlyMountsWhenDwellActuallyRestarts() {
    let hover = IslandHover { _ in Issue.record("Cancelled hover prepared") }
    var mounts = 0
    func move(_ x: CGFloat) {
        hover.moved(to: CGPoint(x: x, y: 0), target: { .music }, mount: { mounts += 1 },
                    canPrepare: { false }, open: { _, _ in Issue.record("Cancelled hover opened") })
    }
    move(0)
    move(10)
    move(11)
    #expect(mounts == 2)
    hover.cancel()
    hover.spend()
    move(40)
    #expect(mounts == 2)
    hover.left()
    move(40)
    hover.cancel()
    #expect(mounts == 3 && !hover.preparing)
}

@Test(.timeLimit(.minutes(1))) @MainActor func mediaBurstsLeaveExactlyOnePendingRead() async {
    let queue = MediaReadQueue()
    var count = 0
    queue.start {
        count += 1
        for _ in 0..<100 { queue.request() }
        queue.start(read: { Issue.record("Overlapping read") }, completed: {})
    } completed: {
        #expect(!queue.running && queue.pending)
        queue.start(read: { count += 1 }, completed: {})
    }
    await queue.waitForCurrentRead()
    await queue.waitForCurrentRead()
    #expect(count == 2 && !queue.running && !queue.pending)
}

@Test(.timeLimit(.minutes(1))) @MainActor func cancelledMediaReadCannotClearItsReplacement() async {
    let queue = MediaReadQueue()
    let entered = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    var oldReturned = false
    queue.start {
        entered.continuation.finish()
        for await _ in release.stream {}
        oldReturned = true
    } completed: { Issue.record("Cancelled reader delivered a completion") }
    for await _ in entered.stream {}
    queue.cancel(retry: true)
    #expect(queue.pending && !queue.running)
    queue.start {
        release.continuation.finish()
        while !oldReturned { await Task.yield() }
        #expect(queue.running && !queue.pending)
    } completed: {}
    await queue.waitForCurrentRead()
    queue.request()
    queue.cancel()
    #expect(oldReturned && !queue.running && !queue.pending)
}

@Test(.timeLimit(.minutes(1))) @MainActor func shelfReadPreservesAnOptionalFailureForEarlyEdits() async {
    let ready = AsyncStream<Void>.makeStream()
    let read = ShelfRead<Int?>(load: { nil }) { result in
        #expect(result.value() == nil)
        ready.continuation.finish()
    }
    #expect(read.value() == nil)
    for await _ in ready.stream {}
}

@Test func clipboardWriterOrdersRapidEditsBeforeErase() throws {
    let store = ClipboardPinStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    defer { store.erase() }
    let writer = ClipboardWriter()
    let image = ClipboardPin(payload: .image(Data(repeating: 3, count: 65536)))
    let text = ClipboardPin(payload: .text("Final"))
    writer.save([image], to: store)
    writer.save([text, image], to: store)
    writer.save([text], to: store)
    writer.flush()
    #expect(store.load() == [text])
    let names = try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
    #expect(names == ["pins.json"])
    store.erase()
    #expect(store.load() == [])
}

@Test func shelfSelectionChecksKeepOrderAndSkipMissingFiles() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let urls = (0..<40).map { root.appendingPathComponent("file-\($0)") }
    let expected = urls.enumerated().compactMap { $0.offset.isMultiple(of: 3) ? $0.element : nil }
    for url in expected { try Data().write(to: url) }
    #expect(await ShelfFile.accessible(urls) == expected)
}

@Test @MainActor func releasingADelayCancelsItsCallback() async {
    var delay: MainActorDelay? = MainActorDelay()
    weak var owner = delay
    delay?.schedule(after: .zero) { Issue.record("Callback outlived its owner") }
    delay = nil
    #expect(owner == nil)
    await Task.yield()
}
