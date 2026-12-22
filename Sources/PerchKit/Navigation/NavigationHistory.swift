import Foundation

/// Where one window's main pane has been, for Back and Forward. Kept in memory on the device, never in the
/// notebook (docs/roadmap-0.3.0.md, section 1).
///
/// - A visit puts the place before it on the back list and clears the forward list.
/// - Going to where it already is changes nothing, so there are never two of the same place in a row.
/// - Moving through the history doesn't visit anything: `goBack` and `goForward` move the history first,
///   and the window then shows the place without recording it again.
/// - Each list keeps at most `limit` places; the oldest go first.
public struct NavigationHistory<Place: Hashable & Sendable>: Equatable, Sendable {
    public let limit: Int
    /// The places before this one, the newest last.
    public private(set) var back: [Place] = []
    /// What the pane shows. Nil before the first visit, or once the place it showed is gone.
    public private(set) var current: Place?
    /// The places Back left, the next one last.
    public private(set) var forward: [Place] = []

    public init(limit: Int = 100) {
        self.limit = max(1, limit)
    }

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    /// Gives an empty history its first place: where the window was before anything was recorded.
    public mutating func seed(_ place: Place?) {
        guard current == nil, back.isEmpty, forward.isEmpty, let place else { return }
        current = place
    }

    /// The pane went somewhere new.
    public mutating func visit(_ place: Place) {
        guard place != current else { return }
        if let current { back.append(current) }
        if back.count > limit { back.removeFirst(back.count - limit) }
        forward = []
        current = place
    }

    /// The pane shows something in place of the current one (the same file under a new path, or a deleted
    /// file's folder). Nothing is added, and Back goes where it went before.
    public mutating func replace(_ place: Place) {
        current = place
        collapse()
    }

    @discardableResult
    public mutating func goBack() -> Place? {
        guard let previous = back.popLast() else { return nil }
        if let current { forward.append(current) }
        if forward.count > limit { forward.removeFirst(forward.count - limit) }
        current = previous
        return previous
    }

    @discardableResult
    public mutating func goForward() -> Place? {
        guard let next = forward.popLast() else { return nil }
        if let current { back.append(current) }
        if back.count > limit { back.removeFirst(back.count - limit) }
        current = next
        return next
    }

    /// Changes or drops every place: nil drops it. Two places made the same in a row become one.
    public mutating func compactMap(_ transform: (Place) -> Place?) {
        back = back.compactMap(transform)
        current = current.flatMap(transform)
        forward = forward.compactMap(transform)
        collapse()
    }

    /// No two places the same in a row, reading back, then the current place, then forward.
    private mutating func collapse() {
        back = Self.withoutRepeats(back)
        forward = Self.withoutRepeats(forward)
        if let current {
            while back.last == current { back.removeLast() }
            while forward.last == current { forward.removeLast() }
        } else if let last = back.last, forward.last == last {
            forward.removeLast()
        }
    }

    private static func withoutRepeats(_ places: [Place]) -> [Place] {
        var result: [Place] = []
        for place in places where place != result.last { result.append(place) }
        return result
    }
}

public extension NavigationHistory where Place == PanePlace {
    /// A file or folder was renamed or moved: every place showing it, or something inside it, follows.
    mutating func renamed(from old: String, to new: String) {
        compactMap { $0.renamed(from: old, to: new) }
    }

    /// Drops files and folders that are no longer in the notebook. A folder stays while anything is in it.
    mutating func prune(keeping files: [VaultFile]) {
        let paths = Set(files.map(\.path))
        var folders: Set<String> = [""]
        for path in paths {
            var parts = path.split(separator: "/").dropLast()
            while !parts.isEmpty {
                let folder = parts.joined(separator: "/")
                if !folders.insert(folder).inserted { break }
                parts = parts.dropLast()
            }
        }
        compactMap { place in
            switch place {
            case let .file(path): return paths.contains(path) ? place : nil
            case let .folder(path): return folders.contains(path) ? place : nil
            default: return place
            }
        }
    }
}
