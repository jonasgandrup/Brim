import Foundation
import IOKit
import IOKit.hid

/// Uses public IOKit calls with the community-documented Apple hinge report format.
/// Only the dedicated hinge device is opened; no keyboard, pointer or other sensor is accessed.
actor LidAngleReader {
    private var device: IOHIDDevice?
    func open() -> String? {
        if device != nil { return nil }
        guard let matching = IOServiceMatching("IOHIDDevice") else { return String(localized: "Hinge sensor unavailable.") }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return String(localized: "Could not inspect hinge hardware.") }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func number(_ key: String) -> Int? {
                (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
            }
            guard number("VendorID") == 0x05ac, number("ProductID") == 0x8104,
                  number("PrimaryUsagePage") == 0x20, number("PrimaryUsage") == 0x8a,
                  let candidate = IOHIDDeviceCreate(kCFAllocatorDefault, service) else { continue }
            let result = IOHIDDeviceOpen(candidate, IOOptionBits(kIOHIDOptionsTypeNone))
            guard result == kIOReturnSuccess else { return String(localized: "Hinge sensor access unavailable (\(result)).") }
            device = candidate
            return nil
        }
        return String(localized: "This Mac does not expose a compatible continuous hinge-angle sensor.")
    }
    func read() -> Double? {
        guard let device else { return nil }
        var bytes = [UInt8](repeating: 0, count: 8)
        var length = bytes.count
        guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &bytes, &length) == kIOReturnSuccess else { return nil }
        return HingeMotion.decode(Array(bytes.prefix(length)))
    }

    /// Keep the usual 125 ms detection interval. A steady hinge needs no UI
    /// work between the once-per-second permission and accessibility checks.
    func waitForMovement(from angle: Double) async -> Double? {
        await HingeMotion.waitForMovement(from: angle) { self.read() }
    }

    func close() {
        if let device { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
        device = nil
    }
}

struct HingeMotion {
    static let restingInterval = Duration.milliseconds(125)

    static func waitForMovement(from angle: Double, interval: Duration = restingInterval,
                                isolation: isolated (any Actor)? = #isolation, read: () -> Double?) async -> Double? {
        for _ in 0..<8 {
            do { try await Task.sleep(for: interval) } catch { return nil }
            guard !Task.isCancelled, let sample = read() else { return nil }
            if sample != angle { return sample }
        }
        return angle
    }

    static func decode(_ report: [UInt8]) -> Double? {
        guard report.count >= 3, report[0] == 1 else { return nil }
        let degrees = Int(report[1]) | (Int(report[2]) << 8)
        guard (0...180).contains(degrees) else { return nil }
        return Double(degrees)
    }
    /// The first reading after wake can arrive before the lid reaches its working angle.
    /// Follow opening movement, then retain that peak while the lid closes.
    static func openReference(angle: Double, previous: Double?) -> Double {
        guard let previous, previous.isFinite, previous > 0 else { return angle }
        return max(previous, angle)
    }
    /// A lid that has rested at a working angle for a while defines the new open position,
    /// so lowering the screen a little and leaving it there never counts as closing.
    static func settledReference(angle: Double, reference: Double, stillFor seconds: TimeInterval) -> Double {
        angle >= 40 && seconds >= 2 && angle < reference ? angle : reference
    }
    static func progress(angle: Double, reference: Double) -> Double {
        guard angle.isFinite, reference.isFinite, reference > 20 else { return 0 }
        return min(1, max(0, (reference - angle - 6) / (reference - 18)))
    }
}
