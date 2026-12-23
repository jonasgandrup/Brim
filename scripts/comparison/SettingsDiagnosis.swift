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
    private static func open(_ prefix: String, _ model: BrimAppModel, ready: BrimSettingsWindow? = nil) async -> NSWindow {
        let start = DispatchTime.now().uptimeNanoseconds
        time(prefix + "activate") { NSApp.activate() }
        var window: BrimSettingsWindow! = ready
        if window == nil {
            time(prefix + "menu") { model.prepareWindowCommands?() }
            time(prefix + "window") { window = makeWindow() }
            var hosting: NSHostingView<SettingsView>!
            time(prefix + "hosting") { hosting = NSHostingView(rootView: SettingsView(model: model)); hosting.sizingOptions = []; hosting.frame = window.contentView!.bounds }
            time(prefix + "attach") { window.contentView = hosting }
            time(prefix + "layout") { hosting.layoutSubtreeIfNeeded() }
        }
        time(prefix + "present") { window.present() }
        time(prefix + "display") { window.displayIfNeeded() }
        time(prefix + "flush") { CATransaction.flush() }
        say("STAGE \(prefix)total \(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6) 0")
        return window
    }
    static func run(_ model: BrimAppModel) async throws {
        let variant = CommandLine.arguments.last!
        try await Task.sleep(for: .seconds(2))
        say("STAGE footprint_before \(footprint()) 0")
        var ready: BrimSettingsWindow?
        switch variant {
        case "controls":
            time("warm") {
                let view = NSHostingView(rootView: Form {
                    Section("A") {
                        Toggle(isOn: .constant(true)) { SettingsLabel(title: "Open at Login", detail: "Ready when your Mac is.") }
                        Picker("Appearance", selection: .constant(1)) { Text(verbatim: "A").tag(1); Text(verbatim: "B").tag(2) }
                        LabeledContent { Button("Show") {} } label: { Text(verbatim: "A") }
                    }
                }.formStyle(.grouped))
                view.sizingOptions = []; view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
                view.layoutSubtreeIfNeeded()
            }
        case "settings":
            time("warm") {
                let view = NSHostingView(rootView: SettingsView(model: model))
                view.sizingOptions = []; view.frame = NSRect(x: 0, y: 0, width: 900, height: 690)
                view.layoutSubtreeIfNeeded()
            }
        case "window":
            time("warm") {
                let window = makeWindow()
                let view = NSHostingView(rootView: SettingsView(model: model))
                view.sizingOptions = []; view.frame = window.contentView!.bounds
                window.contentView = view; view.layoutSubtreeIfNeeded()
                ready = window
            }
        default: break
        }
        try await Task.sleep(for: .seconds(1))
        say("STAGE footprint_warm \(footprint()) 0")
        say("OPENING")
        try await Task.sleep(for: .milliseconds(CommandLine.arguments.contains("--sampled") ? 1500 : 100))
        let first = await open("first_", model, ready: ready)
        let wait = DispatchTime.now().uptimeNanoseconds
        model.login.refresh(); await model.login.waitForInitialStatus()
        say("STAGE login \(Double(DispatchTime.now().uptimeNanoseconds - wait) / 1e6) 0")
        try await Task.sleep(for: .seconds(1))
        first.orderOut(nil); first.contentView = nil
        try await Task.sleep(for: .milliseconds(300))
        let second = await open("rebuilt_", model)
        second.orderOut(nil)
    }
}
