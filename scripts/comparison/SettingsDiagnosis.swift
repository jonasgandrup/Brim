import AppKit
import SwiftUI

/// Temporary: where the first Settings opening spends its time.
@MainActor enum SettingsDiagnosis {
    private static func say(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
    private static func cpu() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) * 1e3 + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e3
    }
    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1048576
    }
    private static func time(_ name: String, _ work: () -> Void) {
        let c = cpu(), t = DispatchTime.now().uptimeNanoseconds
        work()
        say("STAGE \(name) \(Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6) \(cpu() - c)")
    }
    private static func makeWindow() -> BrimSettingsWindow {
        let w = BrimSettingsWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 690), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true
        w.minSize = NSSize(width: 820, height: 600); w.isReleasedWhenClosed = false
        w.center()
        return w
    }
    static func run(_ model: BrimAppModel) async throws {
        let variant = CommandLine.arguments.last!
        try await Task.sleep(for: .milliseconds(1300))
        say("OPENING")
        if CommandLine.arguments.contains("--sampled") { try await Task.sleep(for: .seconds(8)) }
        let start = DispatchTime.now().uptimeNanoseconds
        NSApp.activate()
        if variant != "latemenu" { time("menu") { model.prepareWindowCommands?() } }
        let bounds = NSRect(x: 0, y: 0, width: 900, height: 690)
        var window: BrimSettingsWindow!
        time("window") { window = makeWindow() }
        func host<V: View>(_ view: V) -> NSHostingView<V> {
            let hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []; hosting.frame = bounds
            return hosting
        }
        switch variant {
        case "late":
            let hosting = host(AnyView(EmptyView()))
            time("attach") { window.contentView = hosting; hosting.layoutSubtreeIfNeeded() }
            time("root") { hosting.rootView = AnyView(SettingsView(model: model)) }
        case "container":
            let hosting = host(SettingsView(model: model))
            let container = NSView(frame: bounds)
            hosting.autoresizingMask = [.width, .height]
            time("attach") { window.contentView = container; container.addSubview(hosting) }
        case "bare":
            let hosting = NSHostingView(rootView: SettingsView(model: model)); hosting.sizingOptions = []
            time("attach") { window.contentView = hosting }
        case "sidebar": time("attach") { window.contentView = host(SettingsSidebar(model: model)) }
        case "empty": time("attach") { window.contentView = host(Text(verbatim: "A").frame(maxWidth: .infinity, maxHeight: .infinity)) }
        case "form": time("attach") { window.contentView = host(Form { Section { Text(verbatim: "A") } }.formStyle(.grouped)) }
        case "prelaid":
            let hosting = host(SettingsView(model: model))
            time("prelayout") { hosting.layoutSubtreeIfNeeded() }
            time("attach") { window.contentView = hosting }
        default: time("attach") { window.contentView = host(SettingsView(model: model)) }
        }
        time("layout") { window.contentView?.layoutSubtreeIfNeeded() }
        time("layout2") { window.contentView?.layoutSubtreeIfNeeded() }
        time("present") { window.present() }
        time("display") { window.displayIfNeeded() }
        time("flush") { CATransaction.flush() }
        say("STAGE total \(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6) 0")
        try await Task.sleep(for: .milliseconds(300))
        window.orderOut(nil)
    }
}
