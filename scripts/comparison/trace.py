"""Instrument a disposable snapshot. No timers in shipped builds."""
import runpy, subprocess, tempfile, os
from pathlib import Path
cmp = runpy.run_path(str(Path(__file__).with_name("compare-mac.py")))
def mark(file, anchor, tag):
    cmp['replace'](src/file,anchor,anchor+'\n        AppMeasurements.mark("'+tag+'")')
with tempfile.TemporaryDirectory() as t:
    root = Path(t)/"trace"
    cmp['prepare'](root,"HEAD",isolated=True)
    src=root/"Sources/Brim"
    entry='App/BrimApp.swift'
    for anchor,tag in [('static func main() {','main'),('func applicationDidFinishLaunching(_ notification: Notification) {','delegate'),('let model = BrimAppModel.shared','model'),('AppMeasurements.prepareOpening(model)','preset'),('statusBar = StatusBarController(model: model)','bar'),('model.start()','started'),('servicePlan = next','plan'),('if old == nil || old?.watchAudio != next.watchAudio {','permissions'),('if old == nil || old?.island != next.island {','power'),('if old == nil || old?.media != next.media {','notch'),('if old == nil || old?.shortcuts != next.shortcuts {','media'),('if old == nil || old?.switcher != next.switcher {','shortcuts'),('if old == nil || old?.lid != next.lid {','switcher')]:
        mark(entry,anchor,tag)
    for anchor,tag in [('if !notifications.active { installObservers() }','observers'),('lastScreenPreferences = screenPreferences','screen'),('configureShelfPersistence(preferences.keepShelf)','services')]:
        mark('Features/Notch/NotchController.swift',anchor,tag)
    for anchor,tag in [('hasContent = true','mount'),('let hosting = IslandHostingView(rootView: content())','init'),('panel.contentView = hosting','attach'),('hosting.layoutSubtreeIfNeeded()','closed')]:
        mark('Features/Notch/IslandWindowHost.swift',anchor,tag)
    for anchor,tag in [('let picker = AVRoutePickerView()', 'picker'),('picker.setAccessibilityLabel("AirPlay")','colors')]:
        mark("Features/Notch/MediaPlayerControls.swift",anchor,tag)
    for anchor,tag in [('item = NSStatusBar.system.statusItem(withLength: 28)','statusItem'),('item.isVisible = true','autoSave'),('button.setAccessibilityLabel("Brim")','button'),('item.menu = menu','menu'),('rebuildMenu(forDisplay: false)','rebuildMenu'),('        installApplicationMenu()','installMenu')]:
        mark('App/StatusBarController.swift',anchor,tag)
    mark(entry,'        let application = NSApplication.shared','app')
    mark(entry,'        application.delegate = delegate','delegateSet')
    mark(entry,'        ready = true; follow(waitingLinks); waitingLinks = []','links')
    f='AppMeasurements.swift'
    for anchor,tag in [('signal("BACKGROUND_READY")','ready'),('private static func expandIsland(_ model: BrimAppModel) -> Double {','open'),('model.notch.setExpanded(true)\n        model.notch.panel?.contentView?.layoutSubtreeIfNeeded()','layout'),('CATransaction.flush()\n        let display','display')]:
        if tag=='display':continue
        mark(f,anchor,tag)
    cmp['replace'](src/f,'model.notch.setExpanded(true)\n        model.notch.panel?', 'model.notch.setExpanded(true)\n        mark("expanded")\n        model.notch.panel?')
    cmp['replace'](src/f,'@MainActor enum AppMeasurements {','''@MainActor enum AppMeasurements {
    static var times: [(String,UInt64)] = []
    static func mark(_ name: String) { times.append((name, DispatchTime.now().uptimeNanoseconds)) }
    static func dumpMarks() {
        mark("display")
        var last = times[0].1
        for (name,now) in times {
            print(name, Double(now-last)/1e6)
            last = now
        }
    }''')
    mark(f,'signal("DISPLAYED \\(display)")','flush')
    cmp['replace'](src/f,'AppMeasurements.mark("flush")','dumpMarks()')
    subprocess.run(["./build.sh","release"],cwd=root,env=dict(os.environ,BRIM_SIGN_IDENTITY="-"),check=True)
    for i in range(5):
        for mode in ('island-first','player-first'):
            print(mode, i, flush=True)
            subprocess.run([root/"dist/Brim.app/Contents/MacOS/Brim","--smoke-test","--measure-background","--"+mode],check=True)
