import Foundation
import PerchKit

/// Piece D of 0.3.0: title checks on create and rename, and Link Health. Kept out of AppModel.swift so the
/// changes there stay one line each.
extension AppModel {
    /// Shows a warning, without stopping anything, when another file already has this title or alias.
    /// `path` is the note being named, which never clashes with itself.
    func warnIfTitleTaken(_ title: String, besides path: String?) {
        if let warning = NoteNaming.duplicateWarning(for: title, besides: path, in: links) { banner = warning }
    }

    /// Whether a new file's title is already used anywhere in the notebook, so "New Note" skips it.
    func titleIsTaken(_ path: String) -> Bool {
        !NoteNaming.othersNamed(VaultFile(path: path).title, besides: nil, in: links).isEmpty
    }

    /// Link Health for the notebook as it is loaded: broken and ambiguous links, and orphans.
    public func linkHealth() -> LinkHealth {
        LinkHealth(entries: files.map { ($0, texts[$0.path]) }, index: links)
    }
}
