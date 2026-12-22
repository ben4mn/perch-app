import Foundation

/// What the Mac window's main pane can show. The area in scope is not part of it: an area filters every
/// task view at once. The app's `Route` maps onto this; see docs/navigation-rules.md.
public enum PanePlace: Hashable, Sendable {
    case tasks(TaskViewKind)
    /// The calendar's week mode, kept for anything that still asks for it.
    case week
    /// A folder in Notes. The empty path is the top level.
    case folder(String)
    /// A note, board, whiteboard or a task's own file.
    case file(String)
    case search
    /// A screen that belongs to neither section, by name: insights, activity, importer, settings.
    case page(String)

    /// A task view: the task panel is its side panel, so it stays when the main pane changes to one.
    public var isTaskList: Bool {
        switch self {
        case .tasks, .week: return true
        default: return false
        }
    }

    /// The file this shows, when it shows one.
    public var filePath: String? {
        if case let .file(path) = self { return path }
        return nil
    }

    /// The same place after a file or folder was renamed or moved: the file itself, or anything inside
    /// the folder. The top level and the places with no path never move.
    public func renamed(from old: String, to new: String) -> PanePlace {
        switch self {
        case let .file(path): return PanePlace.moved(path, from: old, to: new).map { .file($0) } ?? self
        case let .folder(path) where !path.isEmpty: return PanePlace.moved(path, from: old, to: new).map { .folder($0) } ?? self
        default: return self
        }
    }

    /// `path` after `old` became `new`: itself, or something inside it. Nil when it isn't either.
    static func moved(_ path: String, from old: String, to new: String) -> String? {
        guard !old.isEmpty, old != new else { return nil }
        if path == old { return new }
        if path.hasPrefix(old + "/") { return new + path.dropFirst(old.count) }
        return nil
    }
}

/// The one rule for the Mac window's panes. The main pane shows one thing. The task panel is a side panel
/// beside it, shown while `selectedTaskID` is set. Every way of opening, creating or going back ends here,
/// so the cases in docs/navigation-rules.md are decided in one place.
public enum PaneRules {
    /// What is showing: the main pane's place, and the task in the side panel.
    public struct State: Equatable, Sendable {
        public var main: PanePlace?
        public var task: String?

        public init(main: PanePlace?, task: String?) {
            self.main = main
            self.task = task
        }
    }

    /// Where a move of the main pane came from.
    public enum Origin: Equatable, Sendable {
        /// The window itself: the sidebar, a folder, a search result, a link in the note showing, a menu
        /// or a shortcut.
        case window
        /// A link inside the open task's details.
        case taskPanel
        /// Back or Forward.
        case history
        /// The pane keeps showing what it showed: a renamed or moved file under its new path, a deleted
        /// file's folder, a remembered place that is gone, another tab or pane brought forward.
        case follow
    }

    /// Where a task was opened from.
    public enum TaskOrigin: Equatable, Sendable {
        /// A task list, calendar or board in the main pane, a search result, Activity or Insights.
        case list
        /// Somewhere outside the main pane: the notch, a `perch://task` link, another app.
        case outside
    }

    /// How the task panel sits. The Mac's is beside the main pane; the iPhone's task sheet covers it.
    public enum Placement: Equatable, Sendable {
        case beside, over
    }

    public enum Action: Equatable, Sendable {
        case open(PanePlace, from: Origin)
        /// A new note, board or whiteboard.
        case create(PanePlace, from: Origin)
        case openTask(String, from: TaskOrigin)
        case closeTask
    }

    /// What the history does with a move of the main pane.
    public enum HistoryEffect: Equatable, Sendable {
        /// A new place: the one before goes on the back list.
        case visit
        /// The same place under another name: no new entry.
        case replace
        /// Moving through the history itself, which already knows.
        case none
    }

    public static func apply(_ action: Action, to state: State, placement: Placement = .beside) -> State {
        var next = state
        switch action {
        case let .open(place, origin), let .create(place, origin):
            next.main = place
            next.task = keepsTask(going: place, from: origin, placement: placement) ? state.task : nil
        case let .openTask(id, _):
            // From a list or from outside alike, the main pane stays as it is and the task opens beside it.
            next.task = id
        case .closeTask:
            next.task = nil
        }
        return next
    }

    public static func history(for origin: Origin) -> HistoryEffect {
        switch origin {
        case .window, .taskPanel: return .visit
        case .history: return .none
        case .follow: return .replace
        }
    }

    private static func keepsTask(going place: PanePlace, from origin: Origin, placement: Placement) -> Bool {
        switch origin {
        case .follow: return true
        // A sheet over the content would hide whatever the link opened.
        case .taskPanel: return placement == .beside
        // The task panel belongs beside the task lists. Anything else the window opens takes the room.
        case .window, .history: return placement == .beside && place.isTaskList
        }
    }
}
