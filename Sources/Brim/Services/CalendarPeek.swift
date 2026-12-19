import AppKit
import EventKit

/// The next timed event in the next day, read locally with EventKit. Opt-in; nothing leaves the Mac.
struct NextEvent: Equatable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    var meetingURL: URL? = nil
    /// Every occurrence of a repeating event shares one `eventIdentifier`; the start time tells them apart.
    var occurrenceKey: String { "\(id)@\(Int(start.timeIntervalSinceReferenceDate))" }
    func isUnderway(at now: Date) -> Bool { start <= now && now < end }
    /// "in 12 min", "in 2 h", or "now".
    func relative(at now: Date) -> String {
        if isUnderway(at: now) { return String(localized: "now") }
        let minutes = max(1, Int((start.timeIntervalSince(now) / 60).rounded(.up)))
        return String(localized: "in \(BatteryDetails.duration(minutes: minutes))")
    }
    /// Between calendar edits only the clock moves things on: look again five minutes before the event (or the one
    /// coming up after it), when it ends, and hourly as the next day's window moves forward.
    static func nextLook(after event: NextEvent?, upcoming: NextEvent? = nil, now: Date) -> TimeInterval {
        let moments = [event?.start.addingTimeInterval(-300), upcoming?.start.addingTimeInterval(-300), event?.end, now.addingTimeInterval(3600)].compactMap { $0 }
        return (moments.filter { $0 > now }.min() ?? now.addingTimeInterval(3600)).timeIntervalSince(now) + 0.5
    }
}

/// Finds a video-call link in an event's URL, location or notes. Only well-known meeting hosts count,
/// so an ordinary web link in the notes never becomes a "Join" button.
enum MeetingLink {
    static let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com",
                        "whereby.com", "meet.jit.si", "facetime.apple.com", "chime.aws", "gotomeeting.com"]
    static func isMeeting(_ url: URL) -> Bool {
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), let host = url.host?.lowercased() else {
            return url.scheme?.lowercased() == "zoommtg" || url.scheme?.lowercased() == "msteams"
        }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
    static func find(url: URL?, location: String?, notes: String?) -> URL? {
        if let url, isMeeting(url) { return url }
        guard location?.isEmpty == false || notes?.isEmpty == false else { return nil }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for text in [location, notes].compactMap({ $0 }) where !text.isEmpty {
            let range = NSRange(text.startIndex..., in: text)
            let links = detector?.matches(in: text, range: range).compactMap(\.url) ?? []
            if let match = links.first(where: isMeeting) { return match }
        }
        return nil
    }
}

@MainActor @Observable final class CalendarPeek {
    enum Access: Equatable { case off, requesting, granted, denied }
    private(set) var access = Access.off
    private(set) var next: NextEvent?
    @ObservationIgnored var onSoon: (NextEvent) -> Void = { _ in }
    private var store: EKEventStore?
    private var task: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var lookTask: Task<Void, Never>?
    private var announced: Set<String> = []

    func start() {
        guard task == nil else { return }
        access = .requesting
        let store = EKEventStore(); self.store = store
        task = Task { [weak self] in
            let granted: Bool
            do { granted = try await store.requestFullAccessToEvents() }
            catch { Log.calendar.error("Calendar access request failed: \(error.localizedDescription, privacy: .public)"); granted = false }
            guard let self, !Task.isCancelled else { return }
            self.access = granted ? .granted : .denied
            guard granted else { Log.calendar.notice("Calendar access denied"); return }
            // Told when the calendar, the clock or the day changes, or the Mac wakes; otherwise asleep until the next event.
            for name in [Notification.Name.EKEventStoreChanged, .NSSystemClockDidChange, .NSCalendarDayChanged] {
                self.observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                })
            }
            self.observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
            self.refresh()
        }
    }
    func stop() {
        task?.cancel(); task = nil; lookTask?.cancel(); lookTask = nil; store = nil; next = nil; access = .off; announced.removeAll()
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
    }
    func refresh() {
        guard let store, access == .granted else { return }
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(86_400), calendars: nil)
        var choice = CalendarChoice<EKEvent>(now: now)
        for event in store.events(matching: predicate) {
            guard event.status != .canceled, event.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined else { continue }
            choice.consider(event, start: event.startDate ?? now, end: event.endDate ?? now, allDay: event.isAllDay)
        }
        // Only read titles, identifiers and potentially long notes for the selected events.
        func linked(_ event: EKEvent) -> NextEvent {
            NextEvent(id: event.eventIdentifier ?? UUID().uuidString, title: event.title ?? String(localized: "Event"),
                      start: event.startDate ?? now, end: event.endDate ?? now,
                      meetingURL: MeetingLink.find(url: event.url, location: event.location, notes: event.notes))
        }
        let pick = choice.shown.map(linked)
        let soon = choice.upcoming === choice.shown ? pick : choice.upcoming.map(linked)
        if pick != next { next = pick }
        announceIfSoon(soon, at: now)
        let wait = NextEvent.nextLook(after: pick, upcoming: soon, now: now)
        lookTask?.cancel()
        lookTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }
    /// Access turned on in System Settings after it was refused is picked up when Brim comes forward again.
    func recheckAccess() {
        guard access == .denied, EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        stop(); start()
    }
    /// Tells the island once per occurrence, five minutes ahead.
    func announceIfSoon(_ event: NextEvent?, at now: Date) {
        guard let event, !event.isUnderway(at: now), event.start.timeIntervalSince(now) <= 300,
              announced.insert(event.occurrenceKey).inserted else { return }
        if announced.count > 200 { announced = [event.occurrenceKey] }
        onSoon(event)
    }
}
