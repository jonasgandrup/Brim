#if canImport(os)
import os

/// Unified logging. View with `log stream --predicate 'subsystem == "dk.jonasgandrup.Sense"'`.
enum Log {
    private static let subsystem = "dk.jonasgandrup.Sense"
    static let media = Logger(subsystem: subsystem, category: "media")
    static let island = Logger(subsystem: subsystem, category: "island")
    static let system = Logger(subsystem: subsystem, category: "system")
    static let calendar = Logger(subsystem: subsystem, category: "calendar")
    static let shelf = Logger(subsystem: subsystem, category: "shelf")
    static let app = Logger(subsystem: subsystem, category: "app")
}
#endif
