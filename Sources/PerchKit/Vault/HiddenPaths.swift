import Foundation

/// Paths the notebook keeps for Perch itself: the trash and Perch's own settings. They sync like any
/// other file, but they are never notes, tasks or boards, and no list, search or link shows them.
/// See docs/roadmap-0.3.0.md, section 2. The Relay's twin is `isHidden` in Relay/src/hidden.ts.
public enum HiddenPaths {
    public static let trash = ".trash"
    public static let perch = ".perch"
    public static let roots: Set<String> = [trash, perch]

    /// True when the path's first component is `.trash` or `.perch`.
    public static func contains(_ path: String) -> Bool {
        var trimmed = Substring(path)
        while trimmed.hasPrefix("/") { trimmed = trimmed.dropFirst() }
        guard let first = trimmed.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first else { return false }
        return roots.contains(String(first))
    }
}

/// The switch in `.perch/features.json` that turns on the parts an older Perch could get wrong.
/// A missing file, a missing key, or JSON that doesn't parse means off. See docs/roadmap-0.3.0.md, section 3.
public struct NotebookFeatures: Equatable, Sendable {
    public static let path = ".perch/features.json"

    public var trash: Bool
    public var move: Bool

    public init(trash: Bool = false, move: Bool = false) {
        self.trash = trash
        self.move = move
    }

    public static let off = NotebookFeatures()
    public static let allOn = NotebookFeatures(trash: true, move: true)

    public init(data: Data?) {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            self = .off
            return
        }
        self.init(trash: object["trash"] as? Bool ?? false, move: object["move"] as? Bool ?? false)
    }

    public init(vault: Vault) {
        self.init(data: try? vault.readData(Self.path))
    }

    /// The file's text, for the Settings button that turns the switch on for every device.
    public var fileText: String {
        "{\n  \"trash\": \(trash),\n  \"move\": \(move)\n}\n"
    }
}
