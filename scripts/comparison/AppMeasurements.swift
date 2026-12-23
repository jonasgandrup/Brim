import AppKit
import QuartzCore

/// Compiled only in the temporary release bundles created by compare-mac.py.
@MainActor enum AppMeasurements {
    static func measure(_ name: String, _ work: () async throws -> Int) async rethrows {
        var samples: [UInt64] = []
        var expected: Int?
        for _ in 0..<10 {
            let start = DispatchTime.now().uptimeNanoseconds
            let check = try await work()
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            if let expected {
                precondition(expected == check)
                samples.append(elapsed)
            }
            expected = check
        }
        print("SAMPLE", name, Double(samples.sorted()[4]) / 1e6, expected!)
    }

    private static func signal(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// Keep incoming player events from changing the pane halfway through
    /// a paired UI comparison. Idle and sensor runs still use the real feed.
    static func prepareOpening(_ model: BrimAppModel) {
        let args = CommandLine.arguments
        guard ["--essentials-first", "--island-first", "--settings-first", "--hover-first", "--player-first", "--island-memory", "--island-stress", "--clipboard-images", "--frozen-app"].contains(where: args.contains) else { return }
        let player = args.contains("--player-first")
        model.media.playersReader = { [] }
        model.media.snapshotReader = {
            if player {
                return SystemMediaSnapshot(available: true, title: "Test", artist: "Brim",
                    source: "dk.jonasgandrup.Brim.Fixture", sourceName: "Benchmark",
                    rate: 0, duration: 180, position: 60)
            }
            return SystemMediaSnapshot(available: true)
        }
    }

    /// A callback is an opportunity to submit a frame, not proof that the
    /// compositor displayed it. Report the actual cadence and long gaps.
    @MainActor private final class FrameProbe: NSObject {
        var times = [CFTimeInterval]()

        @objc func tick(_ link: CADisplayLink) {
            times.append(CACurrentMediaTime())
        }

        func report(rate: Int) {
            let gaps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }.sorted()
            guard gaps.count >= 10 else {
                AppMeasurements.signal("NO_LINK \(rate)")
                return
            }
            let median = gaps[gaps.count / 2]
            let p95 = gaps[(gaps.count * 95 - 1) / 100]
            let long = gaps.filter { $0 > 1500 / Double(rate) }.count
            AppMeasurements.signal("CADENCE \(rate) \(median) \(p95) \(long) \(gaps.count)")
        }
    }

    /// Keep display-link overhead and memory checkpoints out of the primary
    /// transition benchmarks. Use the same display and workload in both apps.
    private static func stress(_ island: NotchController) async throws {
        guard let panel = island.panel, let screen = panel.screen ?? NSScreen.main else {
            signal("INTERRUPTED screen")
            return
        }
        let process = ProcessInfo.processInfo
        let activity = process.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                             reason: "Measuring island transitions")
        defer { process.endActivity(activity) }
        let maximum = screen.maximumFramesPerSecond
        signal("MAX_HZ \(maximum)")
        island.setExpanded(true)
        try await Task.sleep(for: .seconds(1))
        for rate in [60, 120] where rate <= maximum {
            let probe = FrameProbe()
            let link = screen.displayLink(target: probe, selector: #selector(FrameProbe.tick(_:)))
            defer { link.invalidate() }
            let hz = Float(rate)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
            link.add(to: .main, forMode: .common)
            try await Task.sleep(for: .milliseconds(250))
            probe.times.removeAll(keepingCapacity: true)
            for _ in 0..<10 {
                island.setExpanded(false)
                try await Task.sleep(for: .milliseconds(250))
                island.setExpanded(true)
                try await Task.sleep(for: .milliseconds(400))
            }
            probe.report(rate: rate)
        }

        island.setExpanded(false)
        for block in 0...4 {
            try await Task.sleep(for: .seconds(1))
            guard !island.expanded, !panel.isVisible else { signal("INTERRUPTED stress"); return }
            signal("FOOTPRINT cycles_\(block * 50)")
            try await Task.sleep(for: .milliseconds(300))
            guard block < 4 else { break }
            let start = cpuSeconds()
            for _ in 0..<50 {
                island.setExpanded(true)
                try await Task.sleep(for: .milliseconds(60))
                guard island.expanded, panel.isVisible else { signal("INTERRUPTED stress"); return }
                island.setExpanded(false)
                try await Task.sleep(for: .milliseconds(60))
            }
            signal("BLOCK_CPU \((cpuSeconds() - start) * 1000)")
        }
        island.discardIdleSurface()
        try await Task.sleep(for: .seconds(1))
        guard panel.contentView == nil else { signal("INTERRUPTED eviction"); return }
        signal("FOOTPRINT released")
        try await Task.sleep(for: .milliseconds(300))
    }

    /// The longest the main thread keeps other work waiting. This is what a frozen island, or a key held by the
    /// switcher's event tap, amounts to, whichever part of the app caused it.
    private final class StallProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var worst: UInt64 = 0
        private var running = true
        init() {
            let thread = Thread { [self] in
                while lock.withLock({ running }) {
                    let start = DispatchTime.now().uptimeNanoseconds
                    DispatchQueue.main.sync {}
                    let waited = DispatchTime.now().uptimeNanoseconds - start
                    lock.withLock { worst = max(worst, waited) }
                    usleep(500)
                }
            }
            thread.qualityOfService = .userInteractive
            thread.start()
        }
        func finish() -> Double { lock.withLock { running = false; return Double(worst) / 1e6 } }
    }

    /// A 5K screenshot's worth of windows, text and photo, so it compresses and decodes like one.
    private static func screenshot(seed: UInt64) -> NSBitmapImageRep {
        var state = seed
        func random(_ limit: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 33) % limit
        }
        let size = NSSize(width: 5120, height: 2880)
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 5120, pixelsHigh: 2880, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        NSGradient(starting: .systemIndigo, ending: .systemTeal)!.draw(in: NSRect(origin: .zero, size: size), angle: 35)
        NSColor.white.setFill(); NSRect(x: 300, y: 300, width: 2600, height: 2200).fill()
        for line in 0..<70 {
            let text = (0..<18).map { _ in String(random(900_000_000), radix: 36) }.joined(separator: " ")
            (text as NSString).draw(at: NSPoint(x: 340, y: 340 + line * 30), withAttributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.black])
        }
        for _ in 0..<60_000 {
            NSColor(deviceHue: CGFloat(random(360)) / 360, saturation: 0.5, brightness: 0.8, alpha: 0.5).setFill()
            NSRect(x: 3100 + random(1700), y: 500 + random(1700), width: 4 + random(30), height: 4 + random(30)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        return image
    }

    private static func clipboardImages(_ island: NotchController) async throws {
        let shelf = island.clipboard
        let images = (1...3).map { screenshot(seed: $0) }
        // Everything but the images is warm, so what's left is the images.
        func open(_ stay: Duration) async throws {
            island.selectedTab = .clipboard
            island.setExpanded(true)
            try await Task.sleep(for: stay)
            guard island.expanded, island.displayedTab == .clipboard else { signal("INTERRUPTED clipboard"); throw CancellationError() }
            island.setExpanded(false)
            try await Task.sleep(for: .seconds(1))
        }
        try await open(.milliseconds(500))
        for image in images {
            let png = image.representation(using: .png, properties: [:])!
            precondition(shelf.add(.image(png)), "The sample image is too large to pin")
        }
        try await Task.sleep(for: .milliseconds(500))
        let opening = StallProbe()
        try await open(.seconds(2))
        signal("STALL clipboard_open \(opening.finish())")

        shelf.clear()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(images[0].tiffRepresentation!, forType: .tiff)
        try await Task.sleep(for: .milliseconds(500))
        let pinning = StallProbe()
        let start = DispatchTime.now().uptimeNanoseconds
        precondition(shelf.pin(from: board))
        while shelf.pins.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        let ready = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        try await Task.sleep(for: .milliseconds(100))
        signal("STALL image_pin \(pinning.finish())")
        signal("STALL image_pin_ready \(ready)")
        shelf.clear()
    }

    /// Switch to and close a window of an app that has stopped answering. Uses its own copy of TextEdit, so nothing
    /// anyone has open is touched.
    private static func frozenApp(_ switcher: WindowSwitcher) async throws {
        guard AXIsProcessTrusted() else { signal("INTERRUPTED accessibility"); return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit"), let screen = NSScreen.main else {
            signal("INTERRUPTED textedit"); return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        let pid = app.processIdentifier
        guard pid > 0 else { signal("INTERRUPTED textedit"); return }
        defer { kill(pid, SIGKILL) }
        try await Task.sleep(for: .seconds(2))
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { signal("INTERRUPTED frontmost"); return }
        var reads = [Double](), items = 0
        for _ in 0..<21 {
            let start = DispatchTime.now().uptimeNanoseconds
            items = MenuBarClearance.itemSpans(on: screen.frame).count
            reads.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        signal("MENU_ITEMS \(items)")
        signal("STALL menu_read \(reads.sorted()[10])")

        kill(pid, SIGSTOP)
        try await Task.sleep(for: .milliseconds(200))
        func offer() {
            switcher.windows = [SwitcherWindow(element: AXUIElementCreateApplication(pid), app: app, title: "Frozen",
                                               frame: CGRect(x: 0, y: 0, width: 800, height: 600), minimized: false)]
            switcher.selected = 0
        }
        offer()
        switcher.visible = true
        let closing = StallProbe()
        for down in [true, false] {
            guard let key = CGEvent(keyboardEventSource: nil, virtualKey: 13, keyDown: down) else { continue }
            key.flags = .maskCommand
            _ = switcher.handle(type: down ? .keyDown : .keyUp, event: key)
        }
        try await Task.sleep(for: .seconds(1))
        signal("STALL frozen_close \(closing.finish())")
        guard switcher.windows.isEmpty else { signal("INTERRUPTED close"); return }
        offer()
        let switching = StallProbe()
        switcher.choose(0)
        try await Task.sleep(for: .seconds(4))
        signal("STALL frozen_switch \(switching.finish())")
    }

    private static func idle(_ phase: String, model: BrimAppModel, settle: Duration) async throws {
        try await Task.sleep(for: settle)
        guard model.settingsWindow?.isVisible != true && !model.notch.expanded else {
            signal("INTERRUPTED idle")
            throw CancellationError()
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let cpu = cpuSeconds()
        try await Task.sleep(for: .seconds(8))
        let used = cpuSeconds() - cpu
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        guard !model.notch.expanded, (7.9...10).contains(elapsed) else {
            signal("INTERRUPTED idle")
            throw CancellationError()
        }
        signal("IDLE \(phase) \(used) \(elapsed)")
        // Let the parent sample RSS before changing the window or exiting.
        try await Task.sleep(for: .milliseconds(500))
    }

    static func background(_ model: BrimAppModel) async throws {
        precondition(model.settingsWindow == nil && model.notch.displayFrame != nil)
        signal("BACKGROUND_READY")
        if CommandLine.arguments.contains("--startup-only") {
            try await Task.sleep(for: .milliseconds(500))
            signal("LAUNCH_CPU \(cpuSeconds() * 1000)")
            return
        }
        if CommandLine.arguments.contains("--hover-first") {
            try await hoverFirst(model.notch)
            return
        }
        let args = CommandLine.arguments
        if args.contains("--island-stress") {
            try await stress(model.notch)
            return
        }
        if args.contains("--clipboard-images") {
            try await clipboardImages(model.notch)
            return
        }
        if args.contains("--frozen-app") {
            try await frozenApp(model.switcher)
            return
        }
        if args.contains("--island-memory") {
            try await idle("before_open", model: model, settle: .seconds(4))
            let elapsed = expandIsland(model)
            signal("ISLAND_FIRST \(elapsed)")
            let interruptedCPU = try await reverseTransitions(model.notch)
            try await settledTransitions(model.notch, interruptedCPU: interruptedCPU)
            try await idle("after_idle", model: model, settle: .seconds(17))
            signal("LIFETIME_CPU \(cpuSeconds() * 1000)")
            guard model.notch.panel?.isVisible == false else { signal("INTERRUPTED idle"); return }
            signal("RETAINED \(model.notch.panel?.contentView == nil ? 0 : 1)")
            _ = expandIsland(model, marker: "IDLE_REOPEN")
            try await Task.sleep(for: .milliseconds(500))
            model.notch.setExpanded(false)
            try await Task.sleep(for: .seconds(1))
            // Exercise the same explicit discard path on both snapshots.
            model.notch.discardIdleSurface()
            guard model.notch.panel?.contentView == nil else { signal("INTERRUPTED eviction"); return }
            try await Task.sleep(for: .milliseconds(500))
            signal("FOOTPRINT after_eviction")
            try await Task.sleep(for: .milliseconds(250))
            _ = expandIsland(model, marker: "COLD_REOPEN")
            return
        }
        if args.contains("--essentials-first") || args.contains("--island-first") || args.contains("--settings-first") || args.contains("--player-first") {
            precondition(model.preferences.level == (args.contains("--essentials-first") ? .essentials : .everything))
            try await Task.sleep(for: .milliseconds(500))
            if args.contains("--settings-first") {
                _ = await showSettings(model)
                try await Task.sleep(for: .seconds(1))
                model.settingsWindow?.close()
                try await Task.sleep(for: .milliseconds(500))
            }
            guard (model.media.source != nil) == args.contains("--player-first") else {
                signal("INTERRUPTED media")
                return
            }
            let elapsed = expandIsland(model)
            signal("ISLAND_FIRST \(elapsed)")
            return
        }
        try await idle("background", model: model, settle: .seconds(4))
        try await idle("settled", model: model, settle: .zero)
        if CommandLine.arguments.contains("--lid-only") {
            guard model.lid.angle != nil, model.permissions.screenRecording,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                signal("INTERRUPTED sensor")
                return
            }
            return
        }
        let first = await showSettings(model)
        try await Task.sleep(for: .seconds(1))
        model.settingsWindow?.close()
        try await Task.sleep(for: .seconds(1))
        let reopen = await showSettings(model)
        model.settingsWindow?.close()
        try await idle("after_close", model: model, settle: .seconds(18))
        let later = await showSettings(model)
        model.settingsWindow?.close()
        try await Task.sleep(for: .milliseconds(500))
        let expand = expandIsland(model)
        signal("INTERACTIONS \(first) \(reopen) \(later) \(expand)")
        // Sample real media discovery separately from the fixed empty session.
        try await Task.sleep(for: .seconds(1))
        guard model.notch.expanded else { signal("INTERRUPTED live_open"); return }
        signal("FOOTPRINT live_open")
        try await Task.sleep(for: .milliseconds(250))
        model.notch.setExpanded(false)
        try await Task.sleep(for: .milliseconds(800))
        signal("FOOTPRINT live_closed")
        try await Task.sleep(for: .milliseconds(250))
    }

    /// Reproduce active input in the test bundle only. A background app can
    /// otherwise have its 16 ms probes coalesced by App Nap. Advance by elapsed
    /// time so a delayed probe doesn't stretch each reversal into a full open.
    private static func reverseTransitions(_ island: NotchController) async throws -> Double {
        let process = ProcessInfo.processInfo
        let activity = process.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                             reason: "Measuring rapid island reversals")
        defer { process.endActivity(activity) }
        let start = DispatchTime.now().uptimeNanoseconds
        var last = start, worstGap: UInt64 = 0
        let cpu = cpuSeconds()
        for step in 0..<24 {
            let deadline = ContinuousClock.now + .milliseconds(192)
            if step > 0 { island.setExpanded(step.isMultiple(of: 2)) }
            repeat {
                try await Task.sleep(until: min(deadline, .now + .milliseconds(16)),
                                     tolerance: .milliseconds(1), clock: .continuous)
                let now = DispatchTime.now().uptimeNanoseconds
                worstGap = max(worstGap, now - last)
                last = now
            } while ContinuousClock.now < deadline
        }
        let used = cpuSeconds() - cpu
        signal("TRANSITION_GAP \(Double(worstGap) / 1e6)")
        signal("REVERSAL_DURATION \(Double(last - start) / 1e6)")
        return used
    }

    /// Time each direction through the display request. Leave the app running
    /// through both animations and the deferred pane teardown for the CPU sample.
    private static func settledTransitions(_ island: NotchController, interruptedCPU: Double) async throws {
        guard let panel = island.panel else { throw CancellationError() }
        func transition(open: Bool) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            island.setExpanded(open)
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            CATransaction.flush()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }

        try await Task.sleep(for: .seconds(1))
        var openings = [Double](), closings = [Double]()
        let start = cpuSeconds()
        for index in 0..<7 {
            guard !island.expanded, !panel.isVisible else { signal("INTERRUPTED close"); throw CancellationError() }
            openings.append(transition(open: true))
            try await Task.sleep(for: .milliseconds(500))
            guard island.expanded, panel.isVisible else { signal("INTERRUPTED open"); throw CancellationError() }
            if index == 3 {
                signal("FOOTPRINT open")
                try await Task.sleep(for: .milliseconds(250))
            }
            closings.append(transition(open: false))
            try await Task.sleep(for: .milliseconds(800))
        }
        let used = cpuSeconds() - start
        guard !island.expanded, !panel.isVisible else { signal("INTERRUPTED close"); throw CancellationError() }
        signal("TRANSITIONS \(openings.sorted()[3]) \(closings.sorted()[3]) \(used * 1000) \(interruptedCPU * 1000)")
        signal("FOOTPRINT closed")
    }

    /// Test the real dwell path on a fresh process. The synthetic events are
    /// passed directly to Brim and never posted to the user's event stream.
    private static func hoverFirst(_ island: NotchController) async throws {
        guard let screen = island.displayFrame,
              let release = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [],
                  timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)
        else { fatalError("Missing test display or mouse event") }
        island.previewPointer = CGPoint(x: screen.midX, y: screen.midY)
        island.updateInteraction()
        try await Task.sleep(for: .milliseconds(500))
        let releases = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<1000 { island.trackMouseEvent(release) }
        let releaseMS = Double(DispatchTime.now().uptimeNanoseconds - releases) / 1e6
        precondition(!island.expanded && !island.pointerInside)
        let target = island.layout.idleHoverFrame(on: screen)
        island.previewPointer = CGPoint(x: target.midX, y: target.midY)
        let start = DispatchTime.now().uptimeNanoseconds
        island.updateInteraction()
        let deadline = ContinuousClock.now + .seconds(4)
        while !island.expanded && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5), tolerance: .milliseconds(1))
        }
        island.panel?.contentView?.layoutSubtreeIfNeeded()
        let hoverMS = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        guard island.expanded && island.panel?.isVisible == true else {
            signal("INTERRUPTED hover")
            return
        }
        signal("HOVER_FIRST \(hoverMS) \(releaseMS)")
    }

    private static func expandIsland(_ model: BrimAppModel, marker: String = "DISPLAYED") -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        model.notch.setExpanded(true)
        model.notch.panel?.contentView?.layoutSubtreeIfNeeded()
        let expand = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        precondition(model.notch.expanded && model.notch.panel?.isVisible == true)
        model.notch.panel?.displayIfNeeded()
        CATransaction.flush()
        let display = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        signal("\(marker) \(display)")
        return expand
    }

    // Older builds query the login item synchronously before showing the window.
    private static func waitForSettingsControls(_ model: BrimAppModel) async {
        #if ASYNC_LOGIN_ITEM
        if model.page.showsLogin {
            await model.login.waitForInitialStatus()
            precondition(model.login.status != nil)
        }
        #endif
    }

    private static func showSettings(_ model: BrimAppModel) async -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        model.openSettings()
        precondition(model.settingsWindow?.isVisible == true)
        await waitForSettingsControls(model)
        model.settingsWindow?.displayIfNeeded()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    static func run(_ model: BrimAppModel) async throws {
        guard let window = model.settingsWindow, window.isVisible, let screen = model.notch.displayFrame else {
            fatalError("Expected settings and island on the test display")
        }
        await waitForSettingsControls(model)
        window.displayIfNeeded()
        FileHandle.standardOutput.write(Data("SETTINGS_READY\n".utf8))
        try await Task.sleep(for: .milliseconds(500))
        let island = model.notch
        let target = CGPoint(x: screen.midX, y: screen.maxY - 16)
        await measure("island_layout_10") {
            for _ in 0..<10 {
                island.setExpanded(true)
                island.panel?.contentView?.layoutSubtreeIfNeeded()
                island.setExpanded(false)
                island.panel?.contentView?.layoutSubtreeIfNeeded()
            }
            return island.expanded ? 0 : 10
        }
        island.setExpanded(true)
        await measure("pointer_hits_1000") {
            var hits = 0
            for i in 0..<1000 {
                if island.containsPointer(CGPoint(x: target.x + CGFloat(i % 20), y: target.y)) { hits += 1 }
            }
            precondition(hits == 1000)
            return hits
        }
        island.setExpanded(false)
        let times = (0..<1000).map { 3575.0 + Double($0) / 20 }
        await measure("stopwatch_labels_1000") {
            let bytes = times.reduce(0) { $0 + ClockTools.label($1, fractions: true).utf8.count }
            precondition(bytes == 9000)
            return bytes
        }
        await measure("countdown_labels_1000") {
            let bytes = times.reduce(0) { $0 + IslandTimer.label($1).utf8.count }
            precondition(bytes == 6038)
            return bytes
        }
        await measure("playback_labels_1000") {
            let bytes = times.reduce(0) { $0 + MediaTimeline.label($1).utf8.count }
            precondition(bytes == 6000)
            return bytes
        }
        try await files()
        await media()
        await windows()
    }

    static func files() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = (0..<2000).map { root.appendingPathComponent("file-\($0).txt", isDirectory: false) }
        for url in urls { try Data().write(to: url) }
        for count in [5, 1000] {
            let batch = Array(urls.prefix(count))
            await measure("shelf_add_\(count)") {
                let shelf = FileShelf()
                precondition(shelf.add(batch) == count)
                return shelf.files.count
            }
        }
        let largeShelf = FileShelf()
        precondition(largeShelf.add(Array(urls.prefix(1000))) == 1000)
        await measure("shelf_select_20_of_1000") {
            var selected = 0
            for i in 0..<20 {
                largeShelf.select([urls[i], urls[999 - i]])
                selected += largeShelf.availableSelection.count
            }
            precondition(selected == 40)
            return selected
        }
        let suite = "Brim.Bench." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let shelf = FileShelf()
        shelf.persistence = defaults
        precondition(shelf.add(Array(urls.prefix(100))) == 100)
        await measure("bookmark_edit_100") {
            precondition(shelf.add([urls[100]]) == 1)
            shelf.remove(shelf.files.last!)
            return shelf.files.count
        }
        precondition((defaults.array(forKey: FileShelf.storageKey) as? [Data])?.count == 100)
        let scanner = DownloadScanner(directory: root)
        let fd = await scanner.openDirectory()
        precondition(fd >= 0)
        defer { close(fd) }
        for i in 0..<50 { try Data([1]).write(to: root.appendingPathComponent("clip-\(i).part")) }
        let initial = await scanner.read(listDirectory: true)!
        precondition(initial.running.count == 50)
        for full in [true, false] {
            await measure(full ? "download_scan_50" : "download_tick_50") {
                let result = await scanner.read(listDirectory: full)!
                precondition(result.running == initial.running && result.finished.isEmpty)
                return result.running.count
            }
        }
    }

    static func media() async {
        let keys = ["read", "", ""] + (0..<24).map { "com.apple.Music\n🎵 Song \($0) / Title\nID \($0)" }
        await measure("encode_100") {
            var bytes = 0
            for _ in 0..<100 { bytes += NowPlayingHelper.requestLine(keys)!.count }
            return bytes
        }
        let chunks = [Data(#"{"available":true,"title":"Music","artwork":""#.utf8)]
            + Array(repeating: Data(repeating: 65, count: 4096), count: 512) + [Data("\"}\n".utf8)]
        for decode in [false, true] {
            await measure(decode ? "media_decode_2MiB" : "media_frame_2MiB") {
                var partial = Data(), reply: Data?, size = 0
                for chunk in chunks {
                    NowPlayingHelperLine.consume(chunk, partial: &partial) { line in
                        guard case .reply(let value) = line else { return }
                        #if ORIGINAL_BRIM
                        size = value.utf8.count
                        if decode { reply = value.data(using: .utf8) }
                        #else
                        size = value.count
                        if decode { reply = value }
                        #endif
                    }
                }
                precondition(size > 2_097_152 && partial.isEmpty)
                if decode {
                    let snapshot = try! JSONDecoder().decode(SystemMediaSnapshot.self, from: reply!)
                    precondition(snapshot.title == "Music" && snapshot.artwork?.utf8.count == 2_097_152)
                }
                return size
            }
        }
    }

    static func windows() async {
        let frame = CGRect(x: 10, y: 10, width: 800, height: 600)
        let candidates = (1...300).map { ThumbnailMatch.Candidate(windowID: UInt32($0), pid: 7, title: "Editor", frame: frame) }
        await measure("match_100_of_300") {
            var rejected = 0
            for i in 0..<100 {
                if ThumbnailMatch.pick(windowID: nil, pid: 7, title: "Editor", frame: frame.offsetBy(dx: CGFloat(i % 5), dy: 0), from: candidates) == nil {
                    rejected += 1
                }
            }
            precondition(rejected == 100)
            return rejected
        }
        let titles = (0..<200).map { "Proposal \($0) - Budget draft - September" }
        await measure("search_200") {
            #if !ORIGINAL_BRIM
            let prepared = titles.map { SwitcherFilter.Text(title: $0, app: "TextEdit") }
            #endif
            var matches = 0
            for query in ["b", "bu", "bud", "budg", "budge", "budget"] {
                #if ORIGINAL_BRIM
                matches += titles.filter { SwitcherFilter.matches(query: query, title: $0, app: "TextEdit") }.count
                #else
                let filter = SwitcherFilter(query: query)
                matches += prepared.filter(filter.matches).count
                #endif
            }
            precondition(matches == 1200)
            return matches
        }
    }
}
