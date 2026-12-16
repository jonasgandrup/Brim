import Foundation

struct ScaleCalibration {
    /// Beyond this the trackpad's force reading is no longer worth trusting.
    static let maxKnownGrams: Double = 500
    static func factor(knownGrams: Double, pressure: Double, baseline: Double) -> Double? {
        let delta = pressure - baseline
        guard knownGrams.isFinite, knownGrams > 0, knownGrams <= maxKnownGrams,
              delta.isFinite, delta > 0.01 else { return nil }
        return knownGrams / delta
    }
}
