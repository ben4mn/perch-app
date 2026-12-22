import Foundation

/// An empty folder is kept with a `.gitkeep` file inside it, because Git keeps files, not folders.
///
/// `Vault.scan()` returns markers like any other file (kind `.other`), so they sync to every device.
/// They are never listed as files: folder lists and the sidebar only use them to show the folder.
public enum FolderMarker {
    public static let name = ".gitkeep"

    /// The marker's path for a folder. The top level has none.
    public static func path(for folder: String) -> String {
        folder.isEmpty ? name : "\(folder)/\(name)"
    }

    public static func isMarker(_ path: String) -> Bool {
        (path as NSString).lastPathComponent == name
    }

    /// The folder a marker keeps, when that folder shows in lists: not hidden, and not an attachments
    /// folder. Nil for anything else.
    public static func shownFolder(of file: VaultFile) -> String? {
        guard file.kind == .other, isMarker(file.path) else { return nil }
        let folder = file.folder
        return folder.isEmpty ? nil : folder
    }
}
