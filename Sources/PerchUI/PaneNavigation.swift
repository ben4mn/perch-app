import Combine
import Foundation
import PerchKit

/// Back and Forward, Recent, and the pane rule's bookkeeping, for the window `AppModel` drives. On the Mac
/// that is the one main window, so this is "one per window". None of it is ever written to the notebook:
/// the history lives in memory, and the viewed list in UserDefaults (docs/roadmap-0.3.0.md, section 1).
///
/// Every change of `AppModel.route` passes through `AppModel.paneRouteChanged`, which asks `PaneRules`
/// what the task panel does and tells this object where the main pane went.
@MainActor
public final class PaneNavigator: ObservableObject {
    /// Where the main pane has been. Recorded on the Mac only; the iPhone has its navigation stacks.
    @Published public private(set) var history = NavigationHistory<PanePlace>()
    /// The notes, boards and whiteboards viewed on this device, newest first.
    @Published public private(set) var recent: RecentItems
    /// The notes, boards and whiteboards edited most recently on any device, newest first. A few more than
    /// a list shows, so leaving out the one on screen still leaves a full list.
    @Published public private(set) var edited: [VaultFile] = []
    /// How many edited files are kept ready.
    static let editedLimit = 12

    /// Where the next change of route comes from, set by a caller that knows. Taken once.
    var pendingOrigin: PaneRules.Origin?
    private let saves: UserDefaults?
    private var cancellables: Set<AnyCancellable> = []

    /// - Parameters:
    ///   - reads: where the viewed list was saved. Nil starts empty (tests, snapshot and stress runs).
    ///   - saves: where it is saved. Nil saves nothing.
    init(model: AppModel, reads: UserDefaults?, saves: UserDefaults?) {
        // The first use can come while a view is being drawn (the sidebar asks for `panes`), so the starting
        // values are set here, where nothing is published, and only later changes are listened to.
        var items = reads.map(RecentItems.load(from:)) ?? RecentItems()
        items.prune(keeping: model.files)
        recent = items
        edited = RecentItems.edited(model.files, limit: Self.editedLimit)
        self.saves = saves
        // Both arrive before the model's own value changes, so the value handed over is the one to use.
        model.$files.dropFirst().sink { [weak self] files in self?.filesChanged(files) }.store(in: &cancellables)
        model.$lastRename.dropFirst().sink { [weak self] rename in
            if let rename { self?.renamed(from: rename.from, to: rename.to) }
        }.store(in: &cancellables)
    }

    func takeOrigin() -> PaneRules.Origin? {
        defer { pendingOrigin = nil }
        return pendingOrigin
    }

    /// The main pane went to `place`. `before` is where it was, for a history that has nothing yet.
    func moved(to place: PanePlace, from before: PanePlace?, effect: PaneRules.HistoryEffect) {
        var next = history
        next.seed(before)
        switch effect {
        case .visit: next.visit(place)
        case .replace: next.replace(place)
        case .none: break
        }
        if next != history { history = next }
        if let path = place.filePath { viewed(path) }
    }

    /// A file was opened, by whatever means. Anything Recent doesn't list is left out.
    public func viewed(_ path: String) {
        var next = recent
        next.view(path)
        setRecent(next)
    }

    func goBack() -> PanePlace? {
        var next = history
        let place = next.goBack()
        if next != history { history = next }
        return place
    }

    func goForward() -> PanePlace? {
        var next = history
        let place = next.goForward()
        if next != history { history = next }
        return place
    }

    private func renamed(from old: String, to new: String) {
        var next = history
        next.renamed(from: old, to: new)
        if next != history { history = next }
        var items = recent
        items.renamed(from: old, to: new)
        setRecent(items)
    }

    /// Files that have gone leave the history and Recent. Before a notebook has loaded there are no files,
    /// and nothing is dropped.
    private func filesChanged(_ files: [VaultFile]) {
        guard !files.isEmpty else { return }
        var next = history
        next.prune(keeping: files)
        if next != history { history = next }
        var items = recent
        items.prune(keeping: files)
        setRecent(items)
        let newest = RecentItems.edited(files, limit: Self.editedLimit)
        if newest != edited { edited = newest }
    }

    private func setRecent(_ items: RecentItems) {
        guard items != recent else { return }
        recent = items
        if let saves { items.save(to: saves) }
    }
}

// MARK: - The model's side

extension AppModel {
    /// How the task panel sits on this device: beside the main pane on the Mac, over it on the iPhone.
    static var panePlacement: PaneRules.Placement {
        #if os(macOS)
        .beside
        #else
        .over
        #endif
    }

    /// Every change of `route` comes here, after `routeChanged` has noted the section. On the Mac it applies
    /// the pane rule to the task panel and records the place for Back and Recent. On the iPhone a route is a
    /// request the shell takes (`ShellState.take`), which keeps its own rules, so only the origin is used up.
    func paneRouteChanged(from old: Route?) {
        // An area becomes its List inside the first change. That inner change is covered by the outer one.
        if case .area? = old { return }
        let explicit = panes.takeOrigin()
        #if os(macOS)
        guard let route, let place = PanePlace(route) else { return }
        let follows = explicit == nil && followsMovedFile(old)
        let origin = explicit ?? (follows ? .follow : .window)
        let before = old.flatMap(PanePlace.init)
        let next = PaneRules.apply(.open(place, from: origin), to: PaneRules.State(main: before, task: selectedTaskID), placement: .beside)
        if next.task != selectedTaskID { selectedTaskID = next.task }
        // A place that has gone isn't somewhere to go back to.
        panes.moved(to: place, from: follows ? nil : before, effect: PaneRules.history(for: origin))
        #else
        _ = explicit
        #endif
    }

    /// The route moved off a file or folder that is no longer on disk: a rename, a move or a delete made
    /// here, or a remembered place that is gone. The pane follows it; that is not a new place.
    private func followsMovedFile(_ old: Route?) -> Bool {
        guard let vault else { return false }
        switch old {
        case let .file(path)?: return !vault.exists(path)
        case let .folder(path)? where !path.isEmpty: return !vault.exists(path)
        default: return false
        }
    }

    /// Shows a place, saying where the request came from. `model.route = x` is the same as
    /// `show(x, from: .window)`; a link inside a task's details uses `.taskPanel`, and the tabs `.follow`.
    public func show(_ route: Route, from origin: PaneRules.Origin) {
        #if os(iOS)
        // The task sheet covers the content: whatever the request opens must be seen.
        if let place = PanePlace(route) {
            let next = PaneRules.apply(.open(place, from: origin), to: PaneRules.State(main: nil, task: selectedTaskID), placement: .over)
            if next.task != selectedTaskID { selectedTaskID = next.task }
        }
        #endif
        panes.pendingOrigin = origin
        self.route = route
    }

    /// Opens a task's panel. From a list or from outside the window, the main pane stays as it is.
    public func openTask(_ id: String, from origin: PaneRules.TaskOrigin) {
        let state = PaneRules.State(main: route.flatMap(PanePlace.init), task: selectedTaskID)
        let next = PaneRules.apply(.openTask(id, from: origin), to: state, placement: Self.panePlacement)
        if next.task != selectedTaskID { selectedTaskID = next.task }
    }

    public var canGoBack: Bool { panes.history.canGoBack }
    public var canGoForward: Bool { panes.history.canGoForward }

    /// Back, in the main window: the place before this one. Moving through the history records nothing.
    public func goBack() {
        guard let place = panes.goBack(), let route = Route(place) else { return }
        show(route, from: .history)
    }

    public func goForward() {
        guard let place = panes.goForward(), let route = Route(place) else { return }
        show(route, from: .history)
    }
}

// MARK: - Routes and places

public extension PanePlace {
    /// The place a route shows. An area is a scope, not a place, and has none.
    init?(_ route: Route) {
        switch route {
        case .today: self = .tasks(.today)
        case .upcoming: self = .tasks(.upcoming)
        case .list: self = .tasks(.list)
        case .calendar: self = .tasks(.calendar)
        case .board: self = .tasks(.board)
        case .ready: self = .tasks(.ready)
        case .done: self = .tasks(.done)
        case .week: self = .week
        case .area: return nil
        case let .folder(path): self = .folder(path)
        case let .file(path): self = .file(path)
        case .search: self = .search
        case .insights: self = .page("insights")
        case .activity: self = .page("activity")
        case .importer: self = .page("importer")
        case .settings: self = .page("settings")
        }
    }
}

public extension Route {
    init?(_ place: PanePlace) {
        switch place {
        case let .tasks(view):
            switch view {
            case .today: self = .today
            case .upcoming: self = .upcoming
            case .list: self = .list
            case .calendar: self = .calendar
            case .board: self = .board
            case .ready: self = .ready
            case .done: self = .done
            }
        case .week: self = .week
        case let .folder(path): self = .folder(path)
        case let .file(path): self = .file(path)
        case .search: self = .search
        case let .page(name):
            switch name {
            case "insights": self = .insights
            case "activity": self = .activity
            case "importer": self = .importer
            case "settings": self = .settings
            default: return nil
            }
        }
    }
}
