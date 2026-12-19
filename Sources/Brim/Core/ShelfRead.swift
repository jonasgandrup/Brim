import Foundation

/// Start disk work before publishing the shelf. Only an edit racing startup
/// needs to join the read synchronously to preserve the saved order.
final class ShelfRead<Value: Sendable>: @unchecked Sendable {
    // All access to the result is serialized on this queue. The read is
    // enqueued before init returns, and delivery never blocks the worker.
    private let queue = DispatchQueue(label: "Brim.Shelf.restore", qos: .userInitiated)
    private var result: Value?

    init(load: @escaping @Sendable () -> Value, ready: @escaping @MainActor (ShelfRead) -> Void) {
        queue.async { [self] in
            result = load()
            DispatchQueue.main.async { ready(self) }
        }
    }

    @MainActor func value() -> Value {
        queue.sync { result! }
    }
}
