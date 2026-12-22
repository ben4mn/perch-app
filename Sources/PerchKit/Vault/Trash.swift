import Foundation

/// The notebook's trash. See docs/roadmap-0.3.0.md, section 4.
///
/// A deleted file or folder moves to `.trash/<stamp> <who>/<original path>`, where `<stamp>` is the
/// deleter's local time as `YYYY-MM-DD HHmmss` and `<who>` is who deleted it (the build's owner in the apps, the
/// agent's name in the Relay). The path is the record: there is no index file, so two devices deleting
/// at once can't conflict. A folder moves as a whole under one stamp. Links to a trashed note are not
/// rewritten; they show as broken until it is restored.
public struct Trash: Sendable {
    public static let folder = HiddenPaths.trash
    /// A stamp folder older than this many days before today is deleted for good by `purge`.
    public static let keepDays = 30

    public let vault: Vault

    public init(vault: Vault) { self.vault = vault }

    public enum Problem: Error, Equatable, LocalizedError {
        case missing, notAllowed

        public var errorDescription: String? {
            switch self {
            case .missing: return "It isn't there any more."
            case .notAllowed: return "Perch can't put that in the trash."
            }
        }
    }

    // MARK: Stamps

    /// The stamp for a moment, in the deleter's local time: `2026-12-16 164830`.
    public static func stamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter(timeZone).string(from: date)
    }

    /// A name made fit for a stamp folder: lower case letters, digits and hyphens. "me" when nothing is left.
    public static func who(_ name: String) -> String {
        var result = ""
        var pendingHyphen = false
        for character in name.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber || character == "-" {
                if pendingHyphen, !result.isEmpty { result.append("-") }
                pendingHyphen = false
                result.append(character)
            } else {
                pendingHyphen = true
            }
        }
        return result.isEmpty ? "me" : result
    }

    /// Reads a stamp folder's name. Nil when it isn't one.
    public static func parse(_ folderName: String, timeZone: TimeZone = .current) -> (date: Date, who: String)? {
        let parts = folderName.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0].count == 10, parts[1].count == 6, parts[1].allSatisfy(\.isNumber),
              !parts[2].isEmpty, parts[2].allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }),
              let date = formatter(timeZone).date(from: "\(parts[0]) \(parts[1])") else { return nil }
        return (date, parts[2])
    }

    private static func formatter(_ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        formatter.isLenient = false
        return formatter
    }

    // MARK: What is in the trash

    /// One delete: a stamp folder and everything in it.
    public struct Entry: Identifiable, Equatable, Sendable {
        /// The stamp folder, such as `.trash/2026-12-16 164830 me`.
        public var folder: String
        /// When it was deleted, and by whom. Nil for a folder whose name isn't a stamp.
        public var date: Date?
        public var who: String?
        /// Every file inside, by its path in the trash.
        public var files: [String]
        /// What was deleted, by its original path: a file, or a folder. Empty when the stamp holds several
        /// unrelated files (two deletes in the same second).
        public var item: String
        public var isFolder: Bool

        public var id: String { folder }
        /// The note's title, or the folder's name.
        public var title: String {
            if item.isEmpty { return FolderListing.counted(fileCount, "file") }
            return isFolder ? (item as NSString).lastPathComponent : VaultFile(path: item).title
        }
        /// The folder it was deleted from. Empty is the top level.
        public var originalFolder: String { (item as NSString).deletingLastPathComponent }
        /// How many files it holds, not counting folder markers.
        public var fileCount: Int { files.filter { !FolderMarker.isMarker($0) }.count }
        /// The kind of what was deleted, for its icon.
        public var kind: VaultFileKind? { isFolder || item.isEmpty ? nil : VaultFile.classify(item) }

        /// A trashed file's original path.
        public func original(of trashPath: String) -> String {
            String(trashPath.dropFirst(folder.count + 1))
        }
    }

    /// Everything in the trash, newest first, one entry per stamp folder.
    public static func entries(in files: [VaultFile], timeZone: TimeZone = .current) -> [Entry] {
        var byFolder: [String: [String]] = [:]
        let prefix = folder + "/"
        // The sidebar asks on each redraw, so everything outside the trash is skipped cheaply.
        for file in files where file.path.hasPrefix(prefix) {
            let parts = file.path.split(separator: "/", maxSplits: 2).map(String.init)
            guard parts.first == folder, parts.count == 3 else { continue }
            byFolder["\(folder)/\(parts[1])", default: []].append(file.path)
        }
        let entries = byFolder.map { stampFolder, paths -> Entry in
            let name = (stampFolder as NSString).lastPathComponent
            let parsed = parse(name, timeZone: timeZone)
            let originals = paths.map { String($0.dropFirst(stampFolder.count + 1)) }
            let (item, isFolder) = Self.item(originals)
            return Entry(folder: stampFolder, date: parsed?.date, who: parsed?.who, files: paths.sorted(), item: item, isFolder: isFolder)
        }
        return entries.sorted { a, b in
            switch (a.date, b.date) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.folder < b.folder
            }
        }
    }

    /// What one delete took: a lone file, or the folder all its files share. A trashed folder always
    /// holds its marker (see `moveToTrash`), so a folder of one note still reads as the folder.
    private static func item(_ originals: [String]) -> (String, Bool) {
        if originals.count == 1, let only = originals.first, !FolderMarker.isMarker(only) { return (only, false) }
        let paths = originals.map { path -> [String] in
            let parts = path.split(separator: "/").map(String.init)
            return FolderMarker.isMarker(path) ? Array(parts.dropLast()) : parts
        }
        guard var common = paths.first else { return ("", false) }
        for parts in paths.dropFirst() {
            var count = 0
            while count < min(common.count, parts.count), common[count] == parts[count] { count += 1 }
            common = Array(common.prefix(count))
        }
        return (common.joined(separator: "/"), !common.isEmpty)
    }

    // MARK: Deleting, restoring, purging

    /// Moves a file or folder to the trash and returns where each file went, original path to trash path.
    @discardableResult
    public func moveToTrash(_ path: String, who: String, now: Date = Date(), timeZone: TimeZone = .current) throws -> [String: String] {
        guard VaultMove.isAllowed(path) else { throw Problem.notAllowed }
        guard vault.exists(path) else { throw Problem.missing }
        let isFolder = vault.isFolder(path)
        // A folder keeps its marker in the trash, so it reads as a folder there and comes back whole.
        if isFolder, !vault.exists(FolderMarker.path(for: path)) {
            try vault.write("", to: FolderMarker.path(for: path))
        }
        let name = Self.who(who)
        var moment = now
        var stampFolder = "\(Self.folder)/\(Self.stamp(moment, timeZone: timeZone)) \(name)"
        // Each delete is one entry: a second delete in the same second goes a second later.
        while vault.exists(stampFolder) {
            moment += 1
            stampFolder = "\(Self.folder)/\(Self.stamp(moment, timeZone: timeZone)) \(name)"
        }
        let target = "\(stampFolder)/\(path)"
        let inside = isFolder ? try vault.filePaths(under: path) : []
        try vault.move(path, to: target)
        guard isFolder else { return [path: target] }
        var moves: [String: String] = [:]
        for file in inside { moves["\(path)/\(file)"] = "\(target)/\(file)" }
        return moves
    }

    /// Puts an entry's files back where they were. A taken path gets `(restored)` in its name instead.
    /// Returns where each file went, trash path to restored path. The emptied stamp folder is removed.
    @discardableResult
    public func restore(_ entry: Entry) throws -> [String: String] {
        var restored: [String: String] = [:]
        for file in entry.files where vault.exists(file) {
            let original = entry.original(of: file)
            if FolderMarker.isMarker(original), vault.exists(original) {
                try vault.delete(file)
                continue
            }
            let target = vault.exists(original) ? Self.restoredPath(for: original, taken: vault.exists) : original
            try vault.move(file, to: target)
            restored[file] = target
        }
        try removeIfEmpty(entry.folder)
        return restored
    }

    /// Deletes an entry for good.
    public func deleteForever(_ entry: Entry) throws {
        if vault.exists(entry.folder) { try vault.delete(entry.folder) }
    }

    /// Deletes everything in the trash for good.
    public func empty() throws {
        if vault.exists(Self.folder) { try vault.delete(Self.folder) }
    }

    /// Deletes for good each stamp folder whose day is more than `keepDays` before today's. Folders whose
    /// names aren't stamps are left alone. Returns the folders deleted.
    @discardableResult
    public func purge(now: Date = Date(), timeZone: TimeZone = .current) throws -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: vault.url(for: Self.folder).path)) ?? []
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        var purged: [String] = []
        for name in names.sorted() {
            guard let stamp = Self.parse(name, timeZone: timeZone),
                  let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: stamp.date), to: today).day,
                  days > Self.keepDays else { continue }
            let path = "\(Self.folder)/\(name)"
            try vault.delete(path)
            purged.append(path)
        }
        return purged
    }

    /// `<title> (restored).md`, then `(restored 2)` and on, in the same folder, keeping the format suffix.
    public static func restoredPath(for original: String, taken: (String) -> Bool) -> String {
        let file = VaultFile(path: original)
        let suffix = String(file.name.dropFirst(file.title.count))
        var counter = 1
        while true {
            let name = "\(file.title) (restored\(counter == 1 ? "" : " \(counter)"))\(suffix)"
            let path = file.folder.isEmpty ? name : "\(file.folder)/\(name)"
            if !taken(path) { return path }
            counter += 1
        }
    }

    /// Removes a folder that holds no files any more, empty folders inside it included.
    private func removeIfEmpty(_ folder: String) throws {
        guard vault.isFolder(folder), try vault.filePaths(under: folder).isEmpty else { return }
        try vault.delete(folder)
    }
}
