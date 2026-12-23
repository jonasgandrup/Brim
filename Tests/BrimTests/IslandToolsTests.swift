import Foundation
import AppKit
import Testing
import UniformTypeIdentifiers
@testable import Brim

/// Runs scripts/brim against stand-ins for `open` and `pgrep`, and reads back the links it would have sent to the app.
private func runBrimCommand(_ arguments: [String], brimRunning: Bool = true) throws -> (status: Int32, links: [String]) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("brim-cli-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let log = folder.appendingPathComponent("links"), stub = folder.appendingPathComponent("open")
    try "#!/bin/sh\nprintf '%s %s\\n' \"$1\" \"$2\" >> \"\(log.path)\"\n".write(to: stub, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
    let running = folder.appendingPathComponent("pgrep")
    try "#!/bin/sh\nexit \(brimRunning ? 0 : 1)\n".write(to: running, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: running.path)
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/brim")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [script.path] + arguments
    process.environment = ["PATH": "\(folder.path):/usr/bin:/bin"]
    process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
    try process.run(); process.waitUntilExit()
    let lines = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    // Always in the background, so the app you're working in keeps the front.
    #expect(lines.allSatisfy { $0.hasPrefix("-g brim://") })
    return (process.terminationStatus, lines.map { String($0.dropFirst(3)) })
}

@Test func brimRunShowsACommandAndKeepsItsExitCode() throws {
    // Brim isn't running: the command runs all the same, and no link starts the app.
    let alone = try runBrimCommand(["run", "/usr/bin/true"], brimRunning: false)
    #expect(alone.status == 0 && alone.links.isEmpty)
    let done = try runBrimCommand(["run", "/usr/bin/true"])
    #expect(done.status == 0 && done.links.count == 2)
    let start = try #require(URL(string: done.links[0])), end = try #require(URL(string: done.links[1]))
    guard case .activity(let id, let title, let symbol, nil)? = BrimCommand(url: start) else { Issue.record("Not an activity: \(start)"); return }
    #expect(title == "true" && symbol == "terminal.fill")
    #expect(BrimCommand(url: end) == .endActivity(id: id, title: "true", finished: true))

    // Spaces, quotes and accents survive the trip through the link.
    let named = try runBrimCommand(["run", "--title", "Sikkerhedskopi \"nat\" & co", "--", "/usr/bin/true"])
    let namedStart = try #require(URL(string: named.links[0]))
    guard case .activity(_, let name, _, _)? = BrimCommand(url: namedStart) else { Issue.record("Not an activity"); return }
    #expect(name == "Sikkerhedskopi \"nat\" & co")

    // A failure keeps its own exit code, ends the activity quietly and says so with a cross.
    let failed = try runBrimCommand(["run", "/bin/sh", "-c", "exit 3"])
    #expect(failed.status == 3 && failed.links.count == 3)
    let cancelled = try #require(URL(string: failed.links[1])), cross = try #require(URL(string: failed.links[2]))
    guard case .endActivity(_, nil, false)? = BrimCommand(url: cancelled) else { Issue.record("Not a quiet end"); return }
    guard case .message(let text, "xmark.circle.fill")? = BrimCommand(url: cross) else { Issue.record("Not a cross"); return }
    #expect(text.hasPrefix("sh"))

    // Stopping it on purpose isn't a failure, so there's no cross.
    let stopped = try runBrimCommand(["run", "/bin/sh", "-c", "exit 130"])
    #expect(stopped.status == 130 && stopped.links.count == 2)

    // Missing commands fail normally, and misuse shows the usage without running anything.
    #expect(try runBrimCommand(["run", "/no/such/command"]).status == 127)
    let misuse = try runBrimCommand(["run"])
    #expect(misuse.status == 2 && misuse.links.isEmpty)
    #expect(try runBrimCommand(["help"]).status == 0)
}

@Test func countdownPreservesRemainingTimeWhilePausedAndFinishesAcrossSleep() {
    let start = Date(timeIntervalSince1970: 1000)
    var timer = CountdownState()
    timer.start(seconds: 300, at: start)
    #expect(timer.remaining(at: start.addingTimeInterval(100)) == 200)
    timer.pause(at: start.addingTimeInterval(100))
    #expect(timer.phase == .paused)
    #expect(timer.remaining(at: start.addingTimeInterval(3600)) == 200)
    timer.resume(at: start.addingTimeInterval(3600))
    #expect(timer.remaining(at: start.addingTimeInterval(3700)) == 100)
    let didFinish = timer.update(at: start.addingTimeInterval(4000))
    #expect(didFinish)
    #expect(timer.phase == .finished)
    #expect(timer.remaining(at: start.addingTimeInterval(4000)) == 0)
    let repeatedFinish = timer.update(at: start.addingTimeInterval(5000))
    #expect(!repeatedFinish)
    timer.cancel()
    #expect(timer.phase == .idle)
    for seconds in [0, -1, Double.infinity, Double.nan, 86401] {
        timer.start(seconds: seconds, at: start)
        #expect(timer.phase == .idle)
    }
}

@Test func pausingExpiredTimerDoesNotResurrectIt() {
    let date = Date()
    var timer = CountdownState()
    timer.start(seconds: 1, at: date)
    timer.pause(at: date.addingTimeInterval(2))
    #expect(timer.phase == .finished)
    timer.resume(at: date.addingTimeInterval(3))
    #expect(timer.phase == .finished)
}

@Test @MainActor func timerTaskFinishesOnceAndCancelStopsCallbacks() async throws {
    let timer = IslandTimer()
    var finishes = 0
    timer.onFinish = { finishes += 1 }
    timer.start(seconds: 0.05)
    for _ in 0..<100 {
        if finishes > 0 { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(finishes == 1)
    #expect(timer.state.phase == .finished)
    #expect(timer.label == "0:00")
    timer.pause(); timer.resume()
    try await Task.sleep(for: .milliseconds(300))
    #expect(finishes == 1)
    timer.start(seconds: 0.05); timer.cancel()
    try await Task.sleep(for: .milliseconds(300))
    #expect(finishes == 1)
    #expect(!timer.active)
}

@Test @MainActor func copiedTextIsPinnedAsTextAndPasswordsNotAtAll() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let shelf = ClipboardShelf()
    // Pages and Word add a PDF picture of the text: it's still text.
    let label = NSTextField(labelWithString: "A paragraph")
    label.frame = NSRect(x: 0, y: 0, width: 120, height: 20)
    board.declareTypes([.string, .pdf], owner: nil)
    board.setString("A paragraph", forType: .string)
    board.setData(label.dataWithPDF(inside: label.bounds), forType: .pdf)
    #expect(shelf.pin(from: board))
    #expect(shelf.pins.last?.payload == .text("A paragraph"))
    let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    board.declareTypes([.string, concealed], owner: nil)
    board.setString("hunter2", forType: .string); board.setString("", forType: concealed)
    #expect(!shelf.pin(from: board))
    #expect(shelf.pins.count == 1)
}

@Test @MainActor func imagesCopiedOnlyAsTIFFArePinnedAsPNG() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 16, bitsPerPixel: 32))
    let shelf = ClipboardShelf()
    board.clearContents(); board.setData(try #require(bitmap.tiffRepresentation), forType: .tiff)
    #expect(shelf.pin(from: board))
    for _ in 0..<200 where shelf.pins.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    guard case .image(let data) = shelf.pins.first?.payload else { Issue.record("The image wasn't pinned"); return }
    #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    // Something that only claims to be an image falls back to its text.
    board.clearContents(); board.setData(Data([0, 1]), forType: .tiff); board.setString("Caption", forType: .string)
    #expect(shelf.pin(from: board))
    for _ in 0..<200 where shelf.pins.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(shelf.pins.last?.payload == .text("Caption"))
}

@Test @MainActor func clipboardRoundTripsOnlyExplicitlyPinnedItems() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let shelf = ClipboardShelf()
    #expect(shelf.pins.isEmpty)
    board.setString("A note\nwith two lines", forType: .string)
    #expect(shelf.pins.isEmpty)
    #expect(shelf.pin(from: board))
    #expect(!shelf.pin(from: board))
    let note = try #require(shelf.pins.first)
    board.clearContents()
    #expect(shelf.copy(note, to: board))
    #expect(board.string(forType: .string) == "A note\nwith two lines")
    board.clearContents()
    board.setString("https://example.com/a?q=hello", forType: .string)
    #expect(shelf.pin(from: board))
    let link = try #require(shelf.pins.last)
    #expect(link.payload == .link(URL(string: "https://example.com/a?q=hello")!))
    #expect(shelf.copy(link, to: board))
    #expect((board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first == URL(string: "https://example.com/a?q=hello"))
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 16, bitsPerPixel: 32))
    for x in 0..<4 { for y in 0..<4 { bitmap.setColor(NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1), atX: x, y: y) } }
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    board.clearContents(); board.setData(png, forType: .png)
    #expect(shelf.pin(from: board))
    let image = try #require(shelf.pins.last)
    #expect(image.provider().hasItemConformingToTypeIdentifier(UTType.png.identifier))
    #expect(shelf.copy(image, to: board))
    #expect(NSImage(pasteboard: board) != nil)
    shelf.remove(note)
    #expect(shelf.pins.count == 2)
    shelf.clear()
    #expect(shelf.pins.isEmpty)
    #expect(!shelf.add(.link(URL(fileURLWithPath: "/tmp/example"))))
    #expect(!shelf.add(.text("")))
    #expect(!shelf.add(.image(Data([0, 1]))))
    for index in 0..<20 { #expect(shelf.add(.text("Note \(index)"))) }
    #expect(!shelf.add(.text("Overflow")))
}

@Test @MainActor func imagePinsShowASmallPreviewAndStayOnDiskUntilUsed() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BrimPins-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 600, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4800, bitsPerPixel: 32))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let shelf = ClipboardShelf()
    #expect(shelf.add(.image(png)))
    let pin = try #require(shelf.pins.first)
    func preview(_ shelf: ClipboardShelf, _ pin: ClipboardPin) -> NSImage? {
        if case .image(let image) = shelf.preview(for: pin) { image } else { nil }
    }
    // Drawing never decodes: the card waits for its picture.
    guard case .loading = shelf.preview(for: pin) else { Issue.record("The preview should still be loading"); return }
    await shelf.loadPreviews()
    let first = try #require(preview(shelf, pin))
    #expect(max(first.size.width, first.size.height) <= 108)
    await shelf.loadPreviews()
    #expect(preview(shelf, pin) === first)
    let store = ClipboardPinStore(directory: directory)
    try store.save(shelf.pins)
    let restored = ClipboardShelf()
    restored.restore(from: store)
    let saved = try #require(restored.pins.first)
    #expect(saved.payload == pin.payload)
    await restored.loadPreviews()
    #expect(preview(restored, saved) != nil)
    restored.remove(saved)
    #expect(restored.pins.isEmpty)
}

@Test func onlyTheSwitcherShortcutNeedsBrimWhileTheSwitcherIsClosed() {
    let tab: Int64 = 48
    #expect(SwitcherKeyTap.isTrigger(code: tab, flags: .maskCommand, modifier: .maskCommand))
    #expect(SwitcherKeyTap.isTrigger(code: tab, flags: [.maskCommand, .maskShift], modifier: .maskCommand))
    #expect(!SwitcherKeyTap.isTrigger(code: tab, flags: [], modifier: .maskCommand))
    #expect(!SwitcherKeyTap.isTrigger(code: 0, flags: .maskCommand, modifier: .maskCommand))
    #expect(!SwitcherKeyTap.isTrigger(code: tab, flags: [.maskCommand, .maskAlternate], modifier: .maskCommand))
    #expect(SwitcherKeyTap.isTrigger(code: tab, flags: .maskAlternate, modifier: .maskAlternate))
    #expect(!SwitcherKeyTap.isTrigger(code: tab, flags: .maskCommand, modifier: .maskAlternate))
}

/// One key press as the switcher's event tap hands it over, with ⌘ held.
@MainActor private func press(_ switcher: WindowSwitcher, _ code: CGKeyCode, down: Bool = true) -> Bool {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { Issue.record("No key event"); return false }
    event.flags = .maskCommand
    return switcher.handle(type: down ? .keyDown : .keyUp, event: event)
}

@Test @MainActor func theSwitcherKeepsBothHalvesOfEveryKeyItTakesAndNoOthers() {
    let switcher = WindowSwitcher()
    let arrow: CGKeyCode = 124, down: CGKeyCode = 125, escape: CGKeyCode = 53, letter: CGKeyCode = 0
    // Closed, every key goes to the app.
    #expect(!press(switcher, arrow)); #expect(!press(switcher, arrow, down: false))
    switcher.visible = true
    // A release whose press went to the app before the switcher opened goes to the app as well.
    #expect(!press(switcher, down, down: false))
    // A key it uses is kept, release included; a key it doesn't use reaches the app, press and release.
    #expect(press(switcher, arrow))
    #expect(!press(switcher, letter)); #expect(!press(switcher, letter, down: false))
    #expect(press(switcher, arrow, down: false))
    #expect(!press(switcher, arrow, down: false))
    // Escape closes it, and its release is still kept from the app that's now in front.
    #expect(press(switcher, escape)); #expect(!switcher.visible)
    #expect(press(switcher, escape, down: false))
    // Stopped halfway, as when macOS turns the tap off, nothing is held back afterwards.
    switcher.visible = true
    #expect(press(switcher, down))
    switcher.stop()
    #expect(!switcher.visible)
    #expect(!press(switcher, down, down: false))
}

@Test @MainActor func aCancelledIslandPresentationSkipsDeviceDiscovery() async {
    let motion = DesktopMotionMonitor()
    motion.start { _ in }
    motion.setWanted(true)
    #expect(!motion.listening)
    motion.setWanted(false)
    await Task.yield()
    #expect(!motion.listening)
    motion.setWanted(true)
    motion.stop()
    await Task.yield()
    #expect(!motion.listening)
}

@Test @MainActor func theTrackpadIsLeftAloneUntilTheIslandWantsIt() {
    let motion = DesktopMotionMonitor()
    motion.start { _ in }
    #expect(!motion.listening)
    motion.spaceDidChange()
    #expect(!motion.listening)
    motion.setWanted(false)
    #expect(!motion.listening)
}

@Test @MainActor func clipboardAcceptsNativeDropProviders() async throws {
    let shelf = ClipboardShelf()
    #expect(shelf.accept([NSItemProvider(object: "Dropped note" as NSString), NSItemProvider(object: URL(string: "https://example.com")! as NSURL)]))
    for _ in 0..<100 {
        if shelf.pins.count == 2 { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(Set(shelf.pins.map(\.title)) == ["Dropped note", "example.com"])
}

@Test @MainActor func fileShelfMultipleSelectionUsesNativeFileURLsAndKeepsOriginals() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BrimSelection-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let urls = ["one.txt", "two.txt", "three.txt"].map { directory.appendingPathComponent($0).standardizedFileURL }
    for url in urls { try Data(url.lastPathComponent.utf8).write(to: url) }
    let shelf = FileShelf()
    #expect(shelf.add(urls) == 3)
    shelf.select(Set(urls.prefix(2)))
    #expect(shelf.availableSelection == Array(urls.prefix(2)))
    let coordinator = FileCollection.Coordinator(shelf: shelf)
    coordinator.files = shelf.files
    let collection = ShelfCollectionView()
    let writers = (0..<2).compactMap { coordinator.collectionView(collection, pasteboardWriterForItemAt: IndexPath(item: $0, section: 0)) }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    #expect(board.writeObjects(writers))
    #expect((board.readObjects(forClasses: [NSURL.self]) as? [URL]) == Array(urls.prefix(2)))
    try FileManager.default.removeItem(at: urls[0])
    #expect(shelf.availableSelection == [urls[1]])
    shelf.removeSelection()
    #expect(shelf.files.map(\.url) == [urls[2]])
    #expect(FileManager.default.fileExists(atPath: urls[1].path))
    shelf.clear()
    #expect(FileManager.default.fileExists(atPath: urls[2].path))
}

@Test func chargingFeedbackIsSilentAtStartupAndAnnouncesOncePerPowerCycle() {
    var tracker = PowerFeedbackTracker()
    #expect(tracker.receive(.init(percent: 70, externalPower: false), target: 80) == nil)
    #expect(tracker.receive(.init(percent: 70, externalPower: true), target: 80) == .connected(70))
    #expect(tracker.receive(.init(percent: 79, externalPower: true), target: 80) == nil)
    #expect(tracker.receive(.init(percent: 80, externalPower: true), target: 80) == .targetReached(80))
    #expect(tracker.receive(.init(percent: 81, externalPower: true), target: 80) == nil)
    #expect(tracker.receive(.init(percent: 79, externalPower: true), target: 80) == nil)
    #expect(tracker.receive(.init(percent: 80, externalPower: true), target: 80) == nil)
    #expect(tracker.receive(.init(percent: 80, externalPower: false), target: 80) == nil)
    #expect(tracker.receive(.init(percent: 80, externalPower: true), target: 80) == .connected(80))
    #expect(tracker.receive(.init(percent: 80, externalPower: true), target: 90) == nil)
    #expect(tracker.receive(.init(percent: nil, externalPower: false), target: 90) == nil)
    #expect(tracker.receive(.init(percent: 90, externalPower: true), target: 90) == .targetReached(90))
    var alreadyCharged = PowerFeedbackTracker()
    #expect(alreadyCharged.receive(.init(percent: 95, externalPower: true), target: 80) == nil)
    #expect(alreadyCharged.receive(.init(percent: 96, externalPower: true), target: 80) == nil)
}

@Test @MainActor func batchCopyUsesOnlySelectedFilesAndPreservesSources() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("BrimCopy-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let urls = ["one.txt", "two.txt", "three.txt"].map { directory.appendingPathComponent($0).standardizedFileURL }
    for url in urls { try Data(url.lastPathComponent.utf8).write(to: url) }
    let shelf = FileShelf(); shelf.add(urls); shelf.select(Set(urls.suffix(2)))
    let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
    #expect(shelf.actions.copy(to: board))
    #expect(board.readObjects(forClasses: [NSURL.self]) as? [URL] == Array(urls.suffix(2)))
    for url in urls { #expect(try String(contentsOf: url, encoding: .utf8) == url.lastPathComponent) }
}

@Test @MainActor func compressionIncludesSelectionAndHandlesDuplicateNamesWithoutChangingOriginals() async throws {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent("BrimZipTest-\(UUID())")
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: directory) }
    let first = directory.appendingPathComponent("a/report.txt")
    let second = directory.appendingPathComponent("b/report.txt")
    let omitted = directory.appendingPathComponent("omit.txt")
    for url in [first, second, omitted] {
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(url.path.utf8).write(to: url)
    }
    let shelf = FileShelf(); shelf.add([first, second, omitted]); shelf.select([first, second])
    let zip = directory.appendingPathComponent("Archive.zip")
    await shelf.actions.compress(to: zip)
    #expect(!shelf.compressing); #expect(!shelf.systemUIActive)
    #expect(manager.fileExists(atPath: zip.path))
    #expect(shelf.selectedURLs == [zip.standardizedFileURL])
    let unpack = directory.appendingPathComponent("unpack")
    let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-x", "-k", zip.path, unpack.path]
    try process.run(); process.waitUntilExit(); #expect(process.terminationStatus == 0)
    #expect(try String(contentsOf: unpack.appendingPathComponent("report.txt"), encoding: .utf8) == first.path)
    #expect(try String(contentsOf: unpack.appendingPathComponent("report (2).txt"), encoding: .utf8) == second.path)
    #expect(!manager.fileExists(atPath: unpack.appendingPathComponent("omit.txt").path))
    for url in [first, second, omitted] { #expect(try String(contentsOf: url, encoding: .utf8) == url.path) }
}

@Test func archiveRejectsOverwritingAnOriginal() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("BrimOriginal-\(UUID()).zip")
    try Data("Original".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    do { try await ShelfArchive.create(urls: [file], destination: file); Issue.record("Overwrote source") }
    catch { #expect(try String(contentsOf: file, encoding: .utf8) == "Original") }
}

@Test func batteryFillIsGreenChargingYellowInLowPowerAndRedAtTwentyPercent() {
    #expect(BatteryTint.color(level: 15, charging: true, lowPower: true) == .green)
    #expect(BatteryTint.color(level: 15, charging: false, lowPower: true) == .yellow)
    #expect(BatteryTint.color(level: 20, charging: false, lowPower: false) == .red)
    #expect(BatteryTint.color(level: 21, charging: false, lowPower: false) == .white)
}

@Test @MainActor func anAlarmRingsAtItsTimeWithoutWatchingTheClock() async {
    let suite = "BrimAlarmTest-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let clock = ClockTools(defaults: defaults, notificationsEnabled: false)
    // Exercise both sides of the deadline without yielding the main actor.
    let deadline = Date().addingTimeInterval(3600)
    var rang = 0
    clock.onAlarm = { rang += 1 }
    clock.arm(at: deadline)
    clock.checkAlarm(at: deadline.addingTimeInterval(-0.001))
    #expect(!clock.ringing && rang == 0)
    clock.checkAlarm(at: deadline)
    clock.checkAlarm(at: deadline.addingTimeInterval(1))
    #expect(clock.ringing && rang == 1)
    clock.stopAlarm()

    // Also check the real ticker. Wait for its callback, with a bound for a broken ticker.
    let (events, continuation) = AsyncStream<Date>.makeStream()
    let timeout = Task {
        try? await Task.sleep(for: .seconds(10))
        continuation.finish()
    }
    defer { timeout.cancel(); continuation.finish() }
    clock.onAlarm = { continuation.yield(Date()) }
    let scheduled = Date().addingTimeInterval(0.2)
    clock.arm(at: scheduled)
    var iterator = events.makeAsyncIterator()
    let fired = await iterator.next()
    #expect(clock.ringing && (fired ?? .distantPast) >= scheduled)
    clock.stopAlarm()
    #expect(!clock.ringing)
    clock.stop()
}

@Test func theIslandsOwnWindowsDoNotCountAsMenuBarIcons() {
    func window(_ number: CGWindowID, x: CGFloat) -> [String: Any] {
        [kCGWindowLayer as String: Int(CGWindowLevelForKey(.statusWindow)), kCGWindowNumber as String: number,
         kCGWindowBounds as String: CGRect(x: x, y: 0, width: 30, height: 24).dictionaryRepresentation]
    }
    let frames = MenuBarClearance.statusIconFrames(in: [window(7, x: 100), window(8, x: 200)], excluding: [7])
    #expect(frames.map(\.minX) == [200])
}

private func alarmDefaults(saved: Date, repeating: AlarmRepeat) throws -> (UserDefaults, String) {
    let suite = "BrimClockTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.set(saved, forKey: "clockAlarmDate"); defaults.set(repeating.rawValue, forKey: "clockAlarmRepeat")
    return (defaults, suite)
}

@Test @MainActor func aRepeatingAlarmMissedWhileQuitCarriesOn() throws {
    let (defaults, suite) = try alarmDefaults(saved: Date().addingTimeInterval(-3600), repeating: .daily)
    defer { defaults.removePersistentDomain(forName: suite) }
    let clock = ClockTools(defaults: defaults, notificationsEnabled: false)
    let next = try #require(clock.alarmDate)
    #expect(next > Date()); #expect(defaults.object(forKey: "clockAlarmDate") as? Date == next)
    clock.stop()
}

@Test @MainActor func aOnceAlarmMissedWhileQuitIsGone() throws {
    let (defaults, suite) = try alarmDefaults(saved: Date().addingTimeInterval(-3600), repeating: .once)
    defer { defaults.removePersistentDomain(forName: suite) }
    let clock = ClockTools(defaults: defaults, notificationsEnabled: false)
    #expect(clock.alarmDate == nil); #expect(defaults.object(forKey: "clockAlarmDate") == nil)
    clock.stop()
}

@Test @MainActor func aSnoozeLeftWhenBrimQuitDoesNotMoveTheDailyAlarm() throws {
    let (defaults, suite) = try alarmDefaults(saved: Date().addingTimeInterval(120), repeating: .daily)
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(7 * 60, forKey: "clockAlarmMinutes")
    let clock = ClockTools(defaults: defaults, notificationsEnabled: false)
    let parts = Calendar.current.dateComponents([.hour, .minute], from: clock.alarmTime)
    #expect(parts.hour == 7 && parts.minute == 0)
    #expect(clock.alarmDate == defaults.object(forKey: "clockAlarmDate") as? Date)
    clock.cancelAlarm(); clock.stop()
}

@Test @MainActor func cancellingASnoozeKeepsTheDailyAlarm() throws {
    let (defaults, suite) = try alarmDefaults(saved: Date().addingTimeInterval(3600), repeating: .daily)
    defer { defaults.removePersistentDomain(forName: suite) }
    let clock = ClockTools(defaults: defaults, notificationsEnabled: false)
    // Set for a minute ago, as if it just rang: its next time is tomorrow.
    clock.alarmTime = Date().addingTimeInterval(-60); clock.arm()
    let date = try #require(clock.alarmDate)
    clock.checkAlarm(at: date); clock.snooze()
    #expect(clock.snoozed && !clock.ringing)
    clock.cancelPending()
    let next = try #require(clock.alarmDate)
    #expect(!clock.snoozed && next > Date().addingTimeInterval(23 * 3600))
    clock.cancelAlarm(); clock.stop()
}

@Test func stopwatchLapsKeepCountingPastTheOnesKept() {
    var stopwatch = StopwatchState()
    stopwatch.start(at: 0)
    for second in 1...25 { stopwatch.lap(at: TimeInterval(second)) }
    #expect(stopwatch.lapCount == 25); #expect(stopwatch.laps.count == 20); #expect(stopwatch.laps.first == 25)
}

@Test @MainActor func aRepeatingAlarmStaysOnRecordWhileItRings() throws {
    let date = Date().addingTimeInterval(3600)
    let (defaults, suite) = try alarmDefaults(saved: date, repeating: .daily)
    defer { defaults.removePersistentDomain(forName: suite) }
    let clock = ClockTools(defaults: defaults, notificationsEnabled: false)
    clock.checkAlarm(at: date)
    #expect(clock.ringing); #expect(defaults.object(forKey: "clockAlarmDate") != nil)
    clock.cancelAlarm(); clock.stop()
}

@Test @MainActor func repeatRunsTheTimerThatJustEndedNotThePickerValue() throws {
    let suite = "BrimTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let timer = IslandTimer(defaults: defaults)
    timer.minutes = 5
    timer.start(seconds: 90)
    timer.repeatLast()
    #expect(timer.state.duration == 90)
    timer.cancel()
}

@Test @MainActor func addingToTheShelfSkipsRepeatsAndMissingFiles() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("brim-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("one.txt").standardizedFileURL
    try Data("x".utf8).write(to: file)
    let shelf = FileShelf()
    let missing = directory.appendingPathComponent("missing.txt")
    #expect(shelf.add([file, file, missing]) == 1)
    #expect(shelf.add([file]) == 0)
    #expect(shelf.files.map(\.url) == [file])
    shelf.clear()
}

@Test @MainActor func shelfSelectionKeepsOrderThroughEditsAndIgnoresMissingFiles() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let urls = (0..<14).map { directory.appendingPathComponent("item-\($0)").standardizedFileURL }
    for url in urls { try Data().write(to: url) }

    let shelf = FileShelf()
    #expect(shelf.add(Array(urls.prefix(12))) == 12)
    shelf.select([urls[9], directory.appendingPathComponent("./item-2"), urls[12]])
    #expect(shelf.selectedIndexes == [2, 9])
    #expect(shelf.availableSelection == [urls[2], urls[9]])
    shelf.remove(shelf.files[0])
    #expect(shelf.selectedIndexes == [1, 8])
    shelf.replace(urls[9], with: urls[12])
    #expect(shelf.availableSelection == [urls[2], urls[12]])
    #expect(shelf.add([urls[13]]) == 1)
    shelf.select([urls[9], urls[13], urls[12]])
    #expect(shelf.selectedIndexes == [8, 11])
    try FileManager.default.removeItem(at: urls[12])
    #expect(shelf.availableSelection == [urls[13]])
    shelf.select(Set(urls))
    #expect(shelf.selectedIndexes == Array(shelf.files.indices))
    shelf.removeSelection()
    shelf.select([urls[1]])
    #expect(shelf.selectedURLs.isEmpty && shelf.availableSelection.isEmpty)
}

@Test @MainActor func providerBatchesMergeInOrderAndRespectClear() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let urls = (0..<12).map { directory.appendingPathComponent("file-\($0)").standardizedFileURL }
    for url in urls { try Data().write(to: url) }
    let suite = "BrimTests.Drops." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shelf = FileShelf()
    shelf.persistence = defaults
    let providers = urls.map { NSItemProvider(object: $0 as NSURL) }
    #expect(shelf.accept(providers) { _ in Issue.record("Cleared drop completed") })
    shelf.clear()
    let reversed = Array(providers.reversed())
    var completed = 0
    #expect(shelf.accept(reversed) { _ in completed += 1 })
    #expect(shelf.accept(reversed) { _ in completed += 1 })
    shelf.add([urls[0]])
    for _ in 0..<200 where completed < 2 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(completed == 2)
    let expected = [urls[0]] + urls.dropFirst().reversed()
    #expect(shelf.files.map(\.url) == expected)
    let restored = FileShelf()
    restored.restore(from: defaults)
    #expect(restored.files.map(\.url) == expected)
}

@Test @MainActor func attachingClipboardStoreDoesNotRewriteUntouchedPins() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = ClipboardPinStore(directory: dir)
    defer { store.erase() }
    let empty = ClipboardShelf()
    empty.persistence = store
    #expect(!FileManager.default.fileExists(atPath: dir.path))
    empty.add(.text("saved"))
    empty.flush()
    let index = dir.appendingPathComponent("pins.json")
    // An atomic save replaces the file. A hard link keeps its original inode alive.
    let link = dir.appendingPathComponent("initial")
    try FileManager.default.linkItem(at: index, to: link)
    let shelf = ClipboardShelf()
    shelf.persistence = store
    #expect(shelf.pins == empty.pins)
    let attributes = try FileManager.default.attributesOfItem(atPath: link.path)
    #expect((attributes[.referenceCount] as? NSNumber)?.intValue == 2)
    shelf.persistence = nil
    shelf.add(.text("in memory"))
    shelf.persistence = store
    shelf.flush()
    #expect(store.load() == shelf.pins)
}

@Test @MainActor func failedClipboardRestoreStaysDetachedAfterAnEdit() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = ClipboardPinStore(directory: dir)
    defer { store.erase() }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let index = dir.appendingPathComponent("pins.json")
    let bytes = Data("invalid index".utf8)
    try bytes.write(to: index)
    let shelf = ClipboardShelf()
    shelf.persistence = store
    shelf.add(.text("new pin"))
    shelf.persistence = store
    #expect(shelf.persistence == nil)
    #expect(try Data(contentsOf: index) == bytes)
}

@Test @MainActor func attachingBookmarksRepairsDuplicatesAndPreservesUnsavedEdits() throws {
    let suite = "BrimTests.Bookmarks." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data().write(to: file)
    let data = try file.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    defaults.set([data, data], forKey: FileShelf.storageKey)
    let shelf = FileShelf()
    shelf.persistence = defaults
    #expect(shelf.files.count == 1)
    #expect(defaults.array(forKey: FileShelf.storageKey)?.count == 1)
    shelf.persistence = nil
    #expect(defaults.object(forKey: FileShelf.storageKey) == nil)
    shelf.persistence = defaults
    #expect(defaults.array(forKey: FileShelf.storageKey)?.count == 1)
    let copy = FileShelf()
    copy.persistence = defaults
    #expect(copy.files == shelf.files)
}

@Test @MainActor func editingDuringShelfRestoreKeepsSavedOrderAndHonorsClear() async throws {
    let suite = "BrimTests.Restore." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appendingPathComponent("first"), last = root.appendingPathComponent("last")
    try Data().write(to: first)
    try Data().write(to: last)
    let seed = FileShelf()
    seed.persistence = defaults
    seed.add([first])
    let shelf = FileShelf()
    shelf.attach(defaults)
    #expect(shelf.add([first, last]) == 1)
    #expect(shelf.files.map(\.url) == [first, last].map(\.standardizedFileURL))
    shelf.select([first, last])
    try FileManager.default.removeItem(at: first)
    await shelf.checkSelection()
    #expect(shelf.menuSelection == [last.standardizedFileURL])
    shelf.select([first])
    await shelf.checkSelection()
    #expect(shelf.menuSelection.isEmpty)
    let clearing = FileShelf()
    clearing.attach(defaults)
    clearing.clear()
    await Task.yield()
    #expect(clearing.files.isEmpty && defaults.object(forKey: FileShelf.storageKey) == nil)
}

@Test @MainActor func clipboardRestoreAndEraseAreOrderedWithEdits() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = ClipboardPinStore(directory: directory)
    defer { store.erase() }
    let original = ClipboardPin(payload: .text("Saved"))
    try store.save([original])
    let shelf = ClipboardShelf()
    shelf.attach(store)
    #expect(shelf.add(.text("New")))
    #expect(shelf.pins.map(\.payload) == [original.payload, .text("New")])
    shelf.persistence = nil
    #expect(!FileManager.default.fileExists(atPath: directory.path))
}

@Test @MainActor func unreadableClipboardIndexSurvivesImmediateDetach() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = ClipboardPinStore(directory: directory)
    defer { store.erase() }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let index = directory.appendingPathComponent("pins.json")
    let bytes = Data("damaged index".utf8)
    try bytes.write(to: index)
    let shelf = ClipboardShelf()
    shelf.attach(store)
    shelf.persistence = nil
    #expect(try Data(contentsOf: index) == bytes)
}
