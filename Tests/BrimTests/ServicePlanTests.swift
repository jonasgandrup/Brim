import Foundation
import Testing
@testable import Brim

@Test @MainActor func servicePlanIsolatesChangesAndResumesWithLatestSettings() throws {
    let name = "BrimTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let p = Preferences(defaults: defaults)
    let original = ServicePlan(p)
    p.lidEffectEnabled = true
    let fold = ServicePlan(p)
    #expect(fold.lid != nil)
    #expect(fold.media == original.media)
    #expect(fold.island == original.island)
    #expect(fold.shortcuts == original.shortcuts)
    p.notchEnabled = false
    let disabled = ServicePlan(p)
    #expect(disabled.media == nil && disabled.island == nil && disabled.shortcuts == nil)
    #expect(disabled.watchAudio == nil)
    p.level = .everything
    p.playerAccess = true
    #expect(ServicePlan(p) == disabled)
    p.menuBarStatus = .battery
    #expect(ServicePlan(p).watchAudio == false)
    p.notchEnabled = true
    let restored = ServicePlan(p)
    #expect(restored.media?.playerAccess == true)
    #expect(restored.island?.files == true)
    #expect(restored.shortcuts?.sections == true)
    #expect(restored.watchAudio == true)
}

@Test @MainActor func mediaObserverRequiresConfirmedSilenceAndNoSessionToRetire() {
    #expect(MediaSessionMonitor.maySleep(output: false, busy: false))
    #expect(!MediaSessionMonitor.maySleep(output: nil, busy: false))
    #expect(!MediaSessionMonitor.maySleep(output: true, busy: false))
    #expect(!MediaSessionMonitor.maySleep(output: false, busy: true))
    #expect(!MediaSessionMonitor.maySleep(output: true, busy: true))
    #expect(!MediaSessionMonitor.maySleep(output: nil, busy: true))
}

@Test @MainActor func idleMediaChecksCoalesceThroughTheListenerGracePeriod() {
    let monitor = MediaSessionMonitor()
    let start = ContinuousClock.now
    #expect(monitor.canProbe(at: start))
    monitor.probed(at: start)
    #expect(!monitor.canProbe(at: start + .milliseconds(1999)))
    #expect(monitor.canProbe(at: start + .seconds(2)))
}
