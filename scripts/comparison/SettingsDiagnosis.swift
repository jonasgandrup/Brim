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
        if CommandLine.arguments.contains("--sampled") { try await Task.sleep(for: .seconds(4)) }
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
        @MainActor func rows(@ViewBuilder _ view: @MainActor () -> some View) {
            let content = AnyView(view())
            let hosting = host(AnyView(Form { Section { content } }.formStyle(.grouped)))
            time("attach") { window.contentView = hosting }
        }
        switch variant {
        case "late":
            let hosting = host(AnyView(EmptyView()))
            time("attach") { window.contentView = hosting; hosting.layoutSubtreeIfNeeded(); hosting.rootView = AnyView(SettingsView(model: model)) }
        case "permissions": model.page = .permissions; time("attach") { window.contentView = host(SettingsView(model: model)) }
        case "labs": model.page = .labs; time("attach") { window.contentView = host(SettingsView(model: model)) }
        case "form": rows { Text(verbatim: "A") }
        case "toggles": rows { ForEach(0..<6, id: \.self) { _ in Toggle(isOn: .constant(true)) { Text(verbatim: "A") } } }
        case "pickers": rows { ForEach(0..<2, id: \.self) { _ in Picker(selection: .constant(1)) { Text(verbatim: "A").tag(1); Text(verbatim: "B").tag(2) } label: { Text(verbatim: "A") } } }
        case "buttons": rows { ForEach(0..<3, id: \.self) { _ in LabeledContent { Button {} label: { Text(verbatim: "A") } } label: { Text(verbatim: "A") } } }
        case "labels": rows { ForEach(0..<10, id: \.self) { _ in SettingsLabel(title: "Open at Login", detail: "Ready when your Mac is.") } }
        case "header": rows { SettingsPageHeader(symbol: model.page.symbol, tint: model.page.tint, title: .verbatim("A"), detail: .verbatim("B")) }
        case "lock": time("lock") { _ = LockScreenService.available }
            time("attach") { window.contentView = host(SettingsView(model: model)) }
        default: time("attach") { window.contentView = host(SettingsView(model: model)) }
        }
        time("layout") { window.contentView?.layoutSubtreeIfNeeded() }
        time("layout2") { window.contentView?.layoutSubtreeIfNeeded() }
        time("present") { window.present() }
        time("display") { window.displayIfNeeded() }
        time("flush") { CATransaction.flush() }
        say("STAGE total \(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6) 0")
        try await Task.sleep(for: .milliseconds(300))
        if CommandLine.arguments.contains("--sampled") { try await Task.sleep(for: .seconds(14)) }
        window.orderOut(nil)
    }
}
