import Foundation

/// A meeting can start during a longer block. Keep the event to show and the
/// next one to announce separately, preserving calendar order for tied starts.
struct CalendarChoice<Event> {
    let now: Date
    private(set) var shown: Event?
    private(set) var upcoming: Event?
    private var shownStart: Date?
    private var upcomingStart: Date?

    init(now: Date) { self.now = now }

    mutating func consider(_ event: Event, start: Date, end: Date, allDay: Bool) {
        guard !allDay else { return }
        if end > now, shownStart.map({ start < $0 }) ?? true {
            shown = event
            shownStart = start
        }
        if start > now, upcomingStart.map({ start < $0 }) ?? true {
            upcoming = event
            upcomingStart = start
        }
    }
}
