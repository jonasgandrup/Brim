/// The two sides of the camera always describe the same activity. A second live activity can
/// occupy the detached circle. Retained files and pins never demand a circle of their own.
enum IslandTab { case music, files, clipboard, timer, transfers }

struct CompactActivities: Equatable {
    enum Activity: Equatable {
        case media, countdown, stopwatch, alarm, transfers, files, clipboard, sleep, drag

        var tab: IslandTab {
            switch self {
            case .media, .sleep: .music
            case .countdown, .stopwatch, .alarm: .timer
            case .transfers: .transfers
            case .files, .drag: .files
            case .clipboard: .clipboard
            }
        }
    }

    enum Bubble: Equatable {
        case countdown, transfers
        var tab: IslandTab { self == .countdown ? .timer : .transfers }
    }

    let primary: Activity?
    let bubble: Bubble?

    init(media: Bool, countdown: Bool = false, stopwatch: Bool = false, alarm: Bool = false,
         transfers: Bool = false, files: Bool = false, clipboard: Bool = false,
         sleep: Bool = false, dragging: Bool = false, selection: IslandTab = .music) {
        if dragging {
            primary = .drag
            bubble = nil
            return
        }
        // Keep a countdown readable when the player steps aside. A ringing alarm always takes priority.
        if alarm { primary = .alarm }
        else if countdown { primary = media ? .media : .countdown }
        else if stopwatch { primary = .stopwatch }
        else if transfers { primary = media ? .media : .transfers }
        else if selection == .files && files { primary = .files }
        else if selection == .clipboard && clipboard { primary = .clipboard }
        else if media { primary = .media }
        else if files { primary = .files }
        else if clipboard { primary = .clipboard }
        else { primary = sleep ? .sleep : nil }

        if primary == .media && countdown { bubble = .countdown }
        else if transfers && primary != .transfers { bubble = .transfers }
        else { bubble = nil }
    }
}
