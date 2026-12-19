import Foundation
import Observation
import Testing
import os
@testable import Brim

@Test @MainActor func stationaryHingeDoesNotInvalidateSettingsOrOverlay() {
    let lid = LidEffectService()
    lid.hasScreenAccess = { false }
    lid.update(angle: 108)
    let changed = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
        _ = (lid.angle, lid.status, lid.referenceAngle, lid.progress, lid.renderedProgress, lid.snapshot)
    } onChange: {
        changed.withLock { $0 = true }
    }
    for _ in 0..<32 { lid.update(angle: 108) }
    #expect(changed.withLock { $0 } == false)
    lid.update(angle: 97)
    #expect(changed.withLock { $0 })
    #expect(lid.angle == 97)
    #expect(lid.referenceAngle == 108)
    #expect(lid.snapshot == nil)
    lid.update(angle: 108)
    #expect(lid.progress == 0)
}

@Test @MainActor func stationaryHingeReestablishesReferenceAfterWake() {
    let lid = LidEffectService()
    lid.hasScreenAccess = { false }
    lid.update(angle: 103)
    lid.referenceAngle = nil
    lid.update(angle: 103)
    #expect(lid.referenceAngle == 103)
    #expect(lid.progress == 0)
}

@Test @MainActor func stationaryPartialFoldStillLearnsANewReference() {
    let lid = LidEffectService()
    lid.hasScreenAccess = { false }
    let start = Date()
    lid.update(angle: 108, now: start)
    lid.update(angle: 90, now: start.addingTimeInterval(1))
    lid.update(angle: 90, now: start.addingTimeInterval(2))
    #expect(lid.referenceAngle == 108)
    lid.update(angle: 90, now: start.addingTimeInterval(3))
    #expect(lid.referenceAngle == 90)
    #expect(lid.progress == 0)
}

@Test func restingHingeReturnsOnTheFirstChangeOrReadError() async {
    for expected: Double? in [99, 101, nil] {
        var count = 0
        let sample = await HingeMotion.waitForMovement(from: 100, interval: .zero) {
            count += 1
            return count == 3 ? expected : 100
        }
        #expect(sample == expected)
        #expect(count == 3)
    }
}

@Test func restingHingePeriodicallyRechecksAccessAndStopsOnCancellation() async {
    var count = 0
    let sample = await HingeMotion.waitForMovement(from: 100, interval: .zero) {
        count += 1
        return 100
    }
    #expect(sample == 100)
    #expect(count == 8)
    #expect(HingeMotion.restingInterval * count == .seconds(1))
    let pending = Task {
        await HingeMotion.waitForMovement(from: 100, interval: .seconds(10)) {
            Issue.record("Read the hinge after cancellation")
            return 100
        }
    }
    pending.cancel()
    #expect(await pending.value == nil)
}
