import Foundation

/// Moving and renaming inside the notebook. See docs/roadmap-0.3.0.md, section 5.
///
/// A move takes a note, task, board, whiteboard or folder to a new path inside the notebook. It refuses
/// hidden and special paths, `..`, absolute paths and a destination that exists. A case-only rename is
/// allowed: it goes through a temporary name, because the Mac's disk ignores case.
public enum VaultMove {
    public enum Problem: Error, Equatable, LocalizedError {
        /// Nothing is at the path being moved.
        case missing
        /// The destination is the same path.
        case unchanged
        /// Hidden (`.trash`, `.perch`), special (`.git`, `.attachments`), `..`, absolute or empty.
        case notAllowed
        /// Something already has that path.
        case exists(String)
        /// A folder can't go inside itself.
        case intoItself

        public var errorDescription: String? {
            switch self {
            case .missing: return "It isn't there any more."
            case .unchanged: return "It is already there."
            case .notAllowed: return "Perch can't put it there."
            case let .exists(path):
                let file = VaultFile(path: path)
                return "\(file.name) already exists in \(file.folder.isEmpty ? "the top level" : file.folder)."
            case .intoItself: return "A folder can't go inside itself."
            }
        }
    }

    /// Folder names that never take a moved file, wherever they are.
    static let special: Set<String> = [".git", ".attachments"]

    /// Whether a path may be a move's destination or source: relative, no empty, `.` or `..` parts,
    /// nothing special, and not hidden.
    public static func isAllowed(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for part in parts where part.isEmpty || part == "." || part == ".." || special.contains(part) { return false }
        return !HiddenPaths.contains(path)
    }

    /// The new path of `path` after `from` moved to `to`: itself, or something inside a moved folder.
    /// Nil when the move doesn't touch it.
    public static func moved(_ path: String, from: String, to: String) -> String? {
        if path == from { return to }
        if !from.isEmpty, path.hasPrefix(from + "/") { return to + path.dropFirst(from.count) }
        return nil
    }

    /// Where "Move to" a folder puts a file or folder: the folder, then the same name.
    public static func destination(of path: String, inFolder folder: String) -> String {
        let name = (path as NSString).lastPathComponent
        return folder.isEmpty ? name : "\(folder)/\(name)"
    }

    /// What a dragged note or folder carries on the Mac: its path, marked so that text or a task dropped
    /// on a folder is never taken for one.
    public static func dragToken(_ path: String) -> String { dragPrefix + path }

    /// The path a drag carries, or nil for anything else.
    public static func path(fromDragToken token: String) -> String? {
        token.hasPrefix(dragPrefix) ? String(token.dropFirst(dragPrefix.count)) : nil
    }

    private static let dragPrefix = "perch-move:"

    /// A new folder's name as typed, trimmed. Nil when it can't be one: empty, with a slash, or starting
    /// with a dot (which would hide it, or make it special).
    public static func folderName(_ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { return nil }
        return name
    }
}

public extension Vault {
    /// Whether the path is a folder on disk.
    func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return !path.isEmpty && FileManager.default.fileExists(atPath: url(for: path).path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Checks a move without making it. Throws a `VaultMove.Problem`.
    func checkMove(_ path: String, to newPath: String) throws {
        guard VaultMove.isAllowed(path), VaultMove.isAllowed(newPath) else { throw VaultMove.Problem.notAllowed }
        guard exists(path) else { throw VaultMove.Problem.missing }
        guard newPath != path else { throw VaultMove.Problem.unchanged }
        if newPath.lowercased().hasPrefix(path.lowercased() + "/") { throw VaultMove.Problem.intoItself }
        if exists(newPath) {
            // On a disk that ignores case, "Plan.md" exists when asked for "plan.md": the same file.
            // Only a different file with exactly that name blocks a case-only rename.
            let caseOnly = newPath.lowercased() == path.lowercased()
            if !caseOnly || existsExactly(newPath) { throw VaultMove.Problem.exists(newPath) }
        }
    }

    /// Every file a move takes along, old path to new: the file itself, or each file inside a folder,
    /// attachments and folder markers included.
    func moves(for path: String, to newPath: String) throws -> [String: String] {
        guard isFolder(path) else { return [path: newPath] }
        var result: [String: String] = [:]
        for inside in try filePaths(under: path) {
            result["\(path)/\(inside)"] = "\(newPath)/\(inside)"
        }
        return result
    }

    /// Moves a file or folder after `checkMove`. A case-only rename goes through a temporary name.
    func moveItem(_ path: String, to newPath: String) throws {
        try checkMove(path, to: newPath)
        let manager = FileManager.default
        let target = url(for: newPath)
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if newPath.lowercased() == path.lowercased() {
            let temporary = url(for: path).deletingLastPathComponent()
                .appendingPathComponent(".perch-moving-\(UUID().uuidString)")
            try manager.moveItem(at: url(for: path), to: temporary)
            try manager.moveItem(at: temporary, to: target)
        } else {
            try manager.moveItem(at: url(for: path), to: target)
        }
    }

    /// The files under a folder, relative to it, `.DS_Store` left out.
    func filePaths(under folder: String) throws -> [String] {
        let base = url(for: folder).resolvingSymlinksInPath()
        guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var paths: [String] = []
        for case let item as URL in enumerator {
            guard item.lastPathComponent != ".DS_Store",
                  (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let full = item.resolvingSymlinksInPath().path
            guard full.hasPrefix(base.path + "/") else { continue }
            paths.append(String(full.dropFirst(base.path.count + 1)))
        }
        return paths.sorted()
    }

    /// Whether an item has exactly this name, case included, even on a disk that ignores case.
    func existsExactly(_ path: String) -> Bool {
        let target = url(for: path)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)) ?? []
        return names.contains(target.lastPathComponent)
    }
}
