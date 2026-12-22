import Foundation
import PerchKit

/// New folders, moving, the trash and the switch that turns the last two on.
/// See docs/roadmap-0.3.0.md, sections 3 to 5.
extension AppModel {
    // MARK: The switch

    /// The switch as it is on disk now, so a delete or a move never rests on a scan a few seconds old.
    var currentFeatures: NotebookFeatures { vault.map { NotebookFeatures(vault: $0) } ?? .off }

    /// Settings' "Turn on trash and moving for every device": writes `.perch/features.json`, which
    /// reaches every device with ordinary sync.
    public func turnOnNotebookFeatures() {
        save(NotebookFeatures.allOn.fileText, to: NotebookFeatures.path)
        features = .allOn
        scheduleSync()
        Task { await reload(force: true) }
    }

    /// The message when something needs the switch that is still off.
    static let featuresOffMessage = "Moving isn't turned on yet. Turn on trash and moving in Settings, once every Mac and the iPhone run Perch 0.3.0."

    // MARK: New folders

    /// Makes a folder inside `parent` (empty for the top level), kept by its marker, and opens it.
    /// Returns its path, or nil when the name can't be used.
    @discardableResult
    public func createFolder(named typed: String, in parent: String) -> String? {
        guard let vault else { return nil }
        guard let name = VaultMove.folderName(typed) else {
            banner = "A folder name can't be empty, start with a dot, or contain a slash."
            return nil
        }
        let path = parent.isEmpty ? name : "\(parent)/\(name)"
        guard VaultMove.isAllowed(path) else {
            banner = "Perch can't make a folder there."
            return nil
        }
        guard !vault.exists(path) else {
            banner = "A folder or file named \(name) already exists here."
            return nil
        }
        save("", to: FolderMarker.path(for: path))
        Task { await reload(force: true) }
        route = .folder(path)
        return path
    }

    // MARK: Moving

    /// Move to… and drag and drop: puts a note, board, whiteboard or folder in another folder (empty is
    /// the top level), keeping its name. Only while moving is turned on. Says whether it moved.
    @discardableResult
    public func move(_ path: String, toFolder folder: String) -> Bool {
        guard vault != nil else { return false }
        guard currentFeatures.move else {
            banner = Self.featuresOffMessage
            return false
        }
        return applyMove(path, to: VaultMove.destination(of: path, inFolder: folder), failure: "Couldn't move it")
    }

    /// Whether Move to… may offer this folder for this item: not the folder it is in, not itself or
    /// anything inside it, and not a Tasks folder (a task changes area with its own Move menu).
    public func canMove(_ path: String, toFolder folder: String) -> Bool {
        let destination = VaultMove.destination(of: path, inFolder: folder)
        guard destination != path, VaultMove.moved(folder, from: path, to: "") == nil else { return false }
        return (folder as NSString).lastPathComponent != "Tasks" && VaultMove.isAllowed(destination)
    }

    /// Every folder a file could be moved to, top level first, then in path order: folders holding notes,
    /// boards, whiteboards or notebooks, and empty folders kept by a marker.
    public var moveDestinations: [String] {
        var folders: Set<String> = [""]
        for file in files where FolderListing.browsableKinds.contains(file.kind) || FolderMarker.shownFolder(of: file) != nil {
            var parts = file.path.split(separator: "/").map(String.init).dropLast()
            while !parts.isEmpty {
                folders.insert(parts.joined(separator: "/"))
                parts = parts.dropLast()
            }
        }
        return folders.sorted { $0.isEmpty || (!$1.isEmpty && $0.localizedStandardCompare($1) == .orderedAscending) }
    }

    /// Moves a file or folder and rewrites every other file's links to it (LinkRewrite), saved before the
    /// next sync. Rename and Move to… both end here. Says whether it moved; a refusal sets `banner`.
    func applyMove(_ path: String, to newPath: String, failure: String) -> Bool {
        guard let vault else { return false }
        do {
            try vault.checkMove(path, to: newPath)
        } catch VaultMove.Problem.unchanged {
            return false
        } catch {
            banner = error.localizedDescription
            return false
        }
        let moves: [String: String]
        do {
            moves = try vault.moves(for: path, to: newPath)
        } catch {
            banner = "\(failure): \(error.localizedDescription)"
            return false
        }
        // What open editors hold is saved first, so it moves with the file and its links count.
        for old in moves.keys { NoteSession.saveAll(at: old) }
        let changes = LinkRewrite.changes(for: moves, in: files.map { (file: $0, text: texts[$0.path]) })
        do {
            try vault.moveItem(path, to: newPath)
        } catch {
            banner = "\(failure): \(error.localizedDescription)"
            return false
        }
        for (old, new) in moves {
            // The note's view is built again for the new path. If its editor had the keyboard, the new one
            // takes it; otherwise what is typed next goes to the old editor, which no longer saves.
            if NoteSession.hasKeyboard(at: old) { NoteResume.shared.update(old, typing: true) }
            NoteSession.retire(at: old)
            NoteResume.shared.renamed(from: old, to: new)
        }
        // Keyed by path after the move: a moved file whose own links changed is written at its new path.
        var unwritten: [String] = []
        for (target, text) in changes.sorted(by: { $0.key < $1.key }) {
            do { try vault.write(text, to: target) } catch { unwritten.append(VaultFile(path: target).name) }
        }
        if !unwritten.isEmpty { banner = "Moved, but couldn't update the links in \(unwritten.joined(separator: ", "))." }
        followMove(from: path, to: newPath, files: moves)
        Task { await reload(force: true) }
        scheduleSync()
        return true
    }

    // MARK: The trash

    /// Who the trash names as the deleter: the owner of this build's tasks (`me` unless the build names another owner).
    var trashWho: String { Trash.who(author) }

    /// Moves a file or folder to the trash. `deleteFile` calls this while the trash is on, and does the rest.
    func moveToTrash(_ path: String) throws {
        guard let vault else { return }
        let inside = vault.isFolder(path) ? ((try? vault.filePaths(under: path)) ?? []).map { "\(path)/\($0)" } : [path]
        // The trashed copy keeps what was just typed, and an editor still open can't write the file back.
        for file in inside { NoteSession.saveAll(at: file) }
        try Trash(vault: vault).moveToTrash(path, who: trashWho)
        for file in inside { NoteSession.retire(at: file) }
    }

    /// What is in the trash, newest first.
    public var trashEntries: [Trash.Entry] { Trash.entries(in: files) }

    /// Puts a trashed entry back. A taken path gets "(restored)" in its name, and the banner says so.
    public func restore(_ entry: Trash.Entry) {
        guard let vault else { return }
        do {
            let restored = try Trash(vault: vault).restore(entry)
            noteLocalChange()
            let renamed = restored.filter { $0.value != entry.original(of: $0.key) && !FolderMarker.isMarker($0.value) }
            if renamed.count == 1, let path = renamed.first?.value {
                banner = "Restored as \(VaultFile(path: path).title), because its old name is taken."
            } else if renamed.count > 1 {
                banner = "Restored. \(renamed.count) files have \"(restored)\" in their names, because their old names are taken."
            }
            Task { await reload(force: true) }
            scheduleSync()
        } catch {
            banner = "Couldn't restore: \(error.localizedDescription)"
        }
    }

    /// Deletes a trashed entry for good. The Trash view asks first.
    public func deleteForever(_ entry: Trash.Entry) {
        changeTrash("Couldn't delete it") { try $0.deleteForever(entry) }
    }

    /// Deletes everything in the trash for good. The Trash view asks first.
    public func emptyTrash() {
        changeTrash("Couldn't empty the trash") { try $0.empty() }
    }

    private func changeTrash(_ failure: String, _ change: (Trash) throws -> Void) {
        guard let vault else { return }
        do {
            try change(Trash(vault: vault))
            noteLocalChange()
            Task { await reload(force: true) }
            scheduleSync()
        } catch {
            banner = "\(failure): \(error.localizedDescription)"
        }
    }

    /// The day each notebook's trash was last purged, by folder.
    private static var lastPurgeDay: [String: String] = [:]

    /// Deletes for good what has been in the trash more than 30 days: when a notebook opens, then once a
    /// day. Only while the trash is on. Called after each reload.
    func purgeTrashIfDue() {
        guard let vault, features.trash else { return }
        let key = vault.root.path, day = today
        guard Self.lastPurgeDay[key] != day else { return }
        Self.lastPurgeDay[key] = day
        guard let purged = try? Trash(vault: vault).purge(), !purged.isEmpty else { return }
        noteLocalChange()
        Task { await reload(force: true) }
        scheduleSync()
    }
}
