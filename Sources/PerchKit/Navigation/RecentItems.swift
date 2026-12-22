import Foundation

/// Recent, in the Mac's sidebar and at the top of the iPhone's Notes: the notes, boards and whiteboards
/// viewed on this device, newest first, and the ones edited most recently on any device.
///
/// What was viewed is kept in UserDefaults on each device, never in the notebook (docs/roadmap-0.3.0.md,
/// section 1). What was edited is read from each file's `lastEdited`, which on the Mac comes from Git's
/// history and so includes edits made on other devices and by agents.
public struct RecentItems: Equatable, Sendable {
    /// The most viewed files remembered.
    public static let limit = 30
    public static let key = "recentViewed"
    /// The kinds Recent lists. Tasks have their own views; hidden files and attachments are never shown.
    public static let kinds: Set<VaultFileKind> = [.note, .board, .whiteboard]

    /// Paths, the newest view first.
    public private(set) var viewed: [String]

    public init(viewed: [String] = []) {
        self.viewed = []
        for path in viewed.reversed() { view(path) }
    }

    public static func lists(_ path: String) -> Bool {
        !path.isEmpty && kinds.contains(VaultFile.classify(path))
    }

    /// A file was opened. It goes to the front; anything Recent doesn't list is left out.
    public mutating func view(_ path: String) {
        guard Self.lists(path) else { return }
        if viewed.first == path { return }
        viewed.removeAll { $0 == path }
        viewed.insert(path, at: 0)
        if viewed.count > Self.limit { viewed.removeLast(viewed.count - Self.limit) }
    }

    /// A file or folder was renamed or moved: entries for it, or for anything inside it, follow. A move
    /// somewhere Recent doesn't list (the trash) drops the entry, and two entries made one are one.
    public mutating func renamed(from old: String, to new: String) {
        var result: [String] = []
        for path in viewed {
            let path = PanePlace.moved(path, from: old, to: new) ?? path
            if Self.lists(path), !result.contains(path) { result.append(path) }
        }
        viewed = result
    }

    /// Drops files that are no longer in the notebook. Before it has loaded (no files) nothing is dropped.
    public mutating func prune(keeping files: [VaultFile]) {
        guard !files.isEmpty else { return }
        let paths = Set(files.map(\.path))
        viewed.removeAll { !paths.contains($0) }
    }

    /// The viewed files to show, leaving out the one showing now.
    public func viewedFiles(excluding showing: String?, limit: Int) -> [VaultFile] {
        Array(viewed.lazy.filter { $0 != showing }.prefix(limit).map { VaultFile(path: $0) })
    }

    /// The notes, boards and whiteboards edited most recently, on any device, newest first.
    public static func edited(_ files: [VaultFile], limit: Int) -> [VaultFile] {
        let dated = files.filter { kinds.contains($0.kind) && $0.lastEdited != nil }
        let sorted = dated.sorted { a, b in
            let (x, y) = (a.lastEdited ?? .distantPast, b.lastEdited ?? .distantPast)
            return x != y ? x > y : a.path.localizedStandardCompare(b.path) == .orderedAscending
        }
        return Array(sorted.prefix(limit))
    }

    public static func load(from defaults: UserDefaults) -> RecentItems {
        RecentItems(viewed: defaults.stringArray(forKey: key) ?? [])
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(viewed, forKey: Self.key)
    }
}
