import Foundation
import os
import IOKit
import IOKit.hid

/// Uses public IOKit calls with the community-documented Apple hinge report format.
/// Only the dedicated hinge device is opened; no keyboard, pointer or other sensor is accessed.
actor LidAngleReader {
    // A cancelled timer may still be completing an IOKit read. Serialize it
    // with foreground reads and close, without passing a HID handle between tasks.
    private let handle = OSAllocatedUnfairLock(uncheckedState: Optional<IOHIDDevice>.none)
    func open() -> String? {
        if handle.withLockUnchecked({ $0 != nil }) { return nil }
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
            handle.withLockUnchecked { $0 = candidate }
            return nil
        }
        return String(localized: "This Mac does not expose a compatible continuous hinge-angle sensor.")
    }
    func read() -> Double? {
        handle.withLockUnchecked { Self.sample($0) }
    }
    private static func sample(_ device: IOHIDDevice?) -> Double? {
        guard let device else { return nil }
        // The report is at most eight bytes. Decode in place at both
        // sampling rates without allocating arrays on every sensor read.
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 8) { bytes in
            var length = bytes.count
            guard let base = bytes.baseAddress,
                  IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, base, &length) == kIOReturnSuccess,
                  (3...bytes.count).contains(length) else { return nil }
            return HingeMotion.decode(id: bytes[0], low: bytes[1], high: bytes[2])
        }
    }

    /// Keep the usual 125 ms detection interval. A steady hinge needs no UI
    /// work between the once-per-second permission and accessibility checks.
    func waitForMovement(from angle: Double) async -> Double? {
        await HingeMotion.waitForMovement(from: angle) { [handle] in
            handle.withLockUnchecked { Self.sample($0) }
        }
    }

    func close() {
        handle.withLockUnchecked { device in
            if let device { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
            device = nil
        }
    }
}

struct HingeMotion {
    static let restingInterval = Duration.milliseconds(125)

    /// One dispatch timer handles a quiet batch on a serial queue. Only a
    /// movement, an error or the one-second health check resumes Swift tasks.
    private static let sampling = DispatchQueue(label: "Brim.Hinge.rest", qos: .utility)
    static func waitForMovement(from angle: Double, interval: Duration = restingInterval,
                                read: @escaping @Sendable () -> Double?) async -> Double? {
        guard !Task.isCancelled else { return nil }
        let (samples, sink) = AsyncStream<Double>.makeStream()
        let timer = DispatchSource.makeTimerSource(queue: sampling)
        var remaining = 8
        timer.setEventHandler {
            guard remaining > 0 else { return }
            remaining -= 1
            let sample = read()
            guard sample != angle || remaining == 0 else { return }
            remaining = 0
            if let sample { sink.yield(sample) }
            sink.finish()
        }
        let parts = interval.components
        let ns = max(1, Int(parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000))
        timer.schedule(deadline: .now() + .nanoseconds(ns), repeating: .nanoseconds(ns), leeway: .milliseconds(2))
        timer.resume()
        defer { timer.cancel() }
        for await sample in samples { return sample }
        return nil
    }

    static func decode(_ report: [UInt8]) -> Double? {
        guard report.count >= 3 else { return nil }
        return decode(id: report[0], low: report[1], high: report[2])
    }
    static func decode(id: UInt8, low: UInt8, high: UInt8) -> Double? {
        guard id == 1 else { return nil }
        let degrees = Int(low) | (Int(high) << 8)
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
