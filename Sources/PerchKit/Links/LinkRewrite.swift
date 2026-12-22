import Foundation

/// Decides how other files' links change when files move or are renamed.
/// See docs/roadmap-0.3.0.md, section 5, and the `move` cases in Fixtures/link-rules.json.
/// The Relay has a twin in TypeScript that passes the same cases.
public enum LinkRewrite {
    /// The files whose text must change when `moves` (old path to new path) happen, with their new text,
    /// keyed by each file's path after the move. A moved file is in the result only when its own text changes:
    /// a link to another moved file, or a relative Markdown link that must be written again from its new folder.
    /// - Parameter moves: every file that moves. For a folder, every file under it, attachments included.
    /// - Parameter entries: every file in the notebook before the move, with its text where it has one.
    ///
    /// The rules, in short:
    /// - A wiki link to a moved file changes only if it pointed at that file before the move, from that source.
    /// - Path form (`[[Folder/Note]]`) gets the new path, keeping a `.md` it had. Title form gets the new
    ///   title, and only when the title changed. An alias link stays: the alias moved with the file.
    /// - A wiki link to a file that stays, which the move would make mean another file or several (a title
    ///   taken, or the same-folder preference), is pinned to its file by path, keeping what the reader sees:
    ///   `[[Alpha]]` becomes `[[Projects/Alpha|Alpha]]`. This holds in moved files too.
    /// - A link to a folder that moved as a whole gets the folder's new path.
    /// - Spaces inside the brackets, the label, a `#heading` and the separator (`|` or `\|`) stay as written.
    /// - A relative Markdown link gets the path that reaches the same file from where the source now is, in the
    ///   form it was written in. Links with a scheme (`https:`, `mailto:`…) and `#` links never change.
    public static func changes(for moves: [String: String], in entries: [(file: VaultFile, text: String?)]) -> [String: String] {
        guard !moves.isEmpty else { return [:] }
        let index = LinkIndex(entries: entries)
        // The notebook as it will be, to see what each link means after the move.
        let afterMove = LinkIndex(entries: entries.map { (file: VaultFile(path: moves[$0.file.path] ?? $0.file.path), text: $0.text) }, namesOnly: true)
        let folders = movedFolders(moves, entries: entries)
        let files = KnownFiles(entries)
        var result: [String: String] = [:]
        for (file, text) in entries {
            guard let text, file.kind == .note || file.kind == .task || file.kind == .board else { continue }
            let after = moves[file.path] ?? file.path
            let wiki = WikiLinks.parse(text)
            var edits: [(range: Range<String.Index>, replacement: String)] = wiki.compactMap { link in
                (pinned(link, in: text, source: file.path, movedTo: after, index: index, afterMove: afterMove, moves: moves)
                    ?? rewritten(link, in: text, source: file.path, index: index, moves: moves, folders: folders)).map { (link.range, $0) }
            }
            edits += MarkdownLinks.edits(in: text, skipping: wiki.map(\.range), from: file.path, to: after, moves: moves, files: files)
            let updated = WikiLinks.replacing(in: text, edits)
            if updated != text { result[after] = updated }
        }
        return result
    }

    /// A link to a file that stays put, written by that file's path when the move would make it mean another
    /// file, or several: `[[Alpha#Goals]]` becomes `[[Projects/Alpha#Goals|Alpha#Goals]]`. The reader sees the
    /// same words: a label stays as written, and without one the target becomes the label, after `\|` in a
    /// table row. Nil when the link meant a moved file (`rewritten` decides those), when it still means its
    /// file after the move, or when no path reaches that file (a note at the top of the notebook).
    private static func pinned(
        _ link: WikiLink, in text: String, source: String, movedTo newSource: String, index: LinkIndex, afterMove: LinkIndex, moves: [String: String]
    ) -> String? {
        let parts = index.resolveParts(link.target, from: source)
        guard case let .note(meant) = parts.resolution, moves[meant] == nil,
              afterMove.resolve(link.target, from: newSource) != .note(meant) else { return nil }
        let target = WikiLinks.pathTarget(for: meant) + parts.heading
        guard afterMove.resolve(target, from: newSource) == .note(meant) else { return nil }
        if let label = WikiLinks.written(link, in: text).label {
            return WikiLinks.make(target: target, label: String(label), separator: link.separator)
        }
        let inTable = TableLinks.isTableRow(at: NSRange(link.range, in: text).location, in: text as NSString)
        return WikiLinks.make(target: target, label: link.target, separator: inTable ? .escapedBar : .bar)
    }

    /// The new text of one wiki link, or nil when it stays as it is.
    private static func rewritten(
        _ link: WikiLink, in text: String, source: String, index: LinkIndex, moves: [String: String], folders: [String: String]
    ) -> String? {
        let parts = index.resolveParts(link.target, from: source)
        let name = jsTrim(String(parts.name))
        guard !name.isEmpty else { return nil }
        var key = name.lowercased()
        let hadMd = key.hasSuffix(".md")
        if hadMd { key = String(key.dropLast(3)) }

        let newName: String
        switch parts.resolution {
        case let .note(target):
            guard let destination = moves[target] else { return nil }
            let old = VaultFile(path: target), new = VaultFile(path: destination)
            if key.contains("/") {
                // Path form. An alias with a slash in it moves with the file, like any alias.
                guard key == stem(old).lowercased() else { return nil }
                newName = stem(new) + (hadMd ? String(name.suffix(3)) : "")
            } else if key == old.title.lowercased() {
                guard old.title != new.title else { return nil }
                newName = new.title + (hadMd ? String(name.suffix(3)) : "")
            } else {
                return nil
            }
        case .folder:
            guard let destination = folders[key] else { return nil }
            newName = destination
        case .ambiguous, .missing:
            return nil
        }

        // Keep the spaces around the name and everything after it, exactly as written.
        let written = WikiLinks.written(link, in: text)
        let leading = written.target.prefix { $0.isWhitespace }
        let trailing = written.target.reversed().prefix { $0.isWhitespace }
        let target: String
        if parts.heading.isEmpty {
            target = leading + newName + String(trailing.reversed())
        } else {
            // The name ends at the `#`; spaces before it are part of the name as written.
            let nameTrailing = parts.name.reversed().prefix { $0.isWhitespace }
            let afterHeading = String(written.target.dropFirst(leading.count + parts.name.count))
            target = leading + newName + String(nameTrailing.reversed()) + afterHeading
        }
        return WikiLinks.make(target: target, label: written.label.map(String.init), separator: link.separator)
    }

    /// The path a path-form link uses: the file's path without its format suffix.
    static func stem(_ file: VaultFile) -> String {
        WikiLinks.pathTarget(for: file.path)
    }

    /// Folders that moved as a whole, keyed by old path (lowercased), to their new path. A folder moved as a
    /// whole when every file under it moved under one new folder with the same relative paths, and nothing
    /// else is in that new folder, before or after: moving the only file out of a folder into one that has
    /// other files is not moving the folder.
    static func movedFolders(_ moves: [String: String], entries: [(file: VaultFile, text: String?)]) -> [String: String] {
        var candidates: [String: String] = [:]
        var refused: Set<String> = []
        for (old, new) in moves {
            var folder = (old as NSString).deletingLastPathComponent
            while !folder.isEmpty, folder != "." {
                let relative = String(old.dropFirst(folder.count + 1))
                if new.hasSuffix("/" + relative) {
                    let target = String(new.dropLast(relative.count + 1))
                    if let seen = candidates[folder], seen != target { refused.insert(folder) } else { candidates[folder] = target }
                } else {
                    refused.insert(folder)
                }
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
        let paths = entries.map(\.file.path).filter { !HiddenPaths.contains($0) }
        var result: [String: String] = [:]
        for (folder, target) in candidates where !refused.contains(folder) && folder != target {
            let inside = paths.filter { $0.hasPrefix(folder + "/") }
            guard !inside.isEmpty, inside.allSatisfy({ moves[$0] != nil }) else { continue }
            guard !paths.contains(where: { $0.hasPrefix(target + "/") && moves[$0] == nil }) else { continue }
            guard !moves.contains(where: { $0.value.hasPrefix(target + "/") && !$0.key.hasPrefix(folder + "/") }) else { continue }
            result[folder.lowercased()] = target
        }
        return result
    }
}

/// The notebook's files, for finding the one a relative Markdown link reaches. Hidden files are left out.
struct KnownFiles {
    private var exact: Set<String> = []
    private var folded: [String: String] = [:]

    init(_ entries: [(file: VaultFile, text: String?)]) {
        for entry in entries where entry.file.kind != .hidden {
            exact.insert(entry.file.path)
            if folded[entry.file.path.lowercased()] == nil { folded[entry.file.path.lowercased()] = entry.file.path }
        }
    }

    /// The real path of a file, matching case first and then ignoring it, as the Mac's disk does.
    func path(_ path: String) -> String? {
        exact.contains(path) ? path : folded[path.lowercased()]
    }
}

/// Markdown links and pictures, `[text](relative/path.md)` and `![alt](path.png)`, as they change in a move.
enum MarkdownLinks {
    /// Text, then the destination in `<...>` (group 1) or bare (group 2, one level of parentheses allowed).
    private static let regex = try! NSRegularExpression(
        pattern: #"!?\[(?:[^\[\]\n\\]|\\.|\[[^\[\]\n]*\])*\]\((?:<([^<>\n]*)>|([^\s()<>]*(?:\([^\s()<>]*\)[^\s()<>]*)*))(?:\s+(?:"[^"\n]*"|'[^'\n]*'|\([^()\n]*\)))?\s*\)"#
    )
    private static let scheme = try! NSRegularExpression(pattern: #"^[A-Za-z][A-Za-z0-9+.-]*:"#)
    private static let escape = try! NSRegularExpression(pattern: #"%[0-9A-Fa-f]{2}"#)
    /// What `encodeURIComponent` leaves alone.
    private static let componentAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    static func edits(
        in text: String, skipping wiki: [Range<String.Index>], from before: String, to after: String, moves: [String: String], files: KnownFiles
    ) -> [(range: Range<String.Index>, replacement: String)] {
        guard text.contains("](") else { return [] }
        let excluded = WikiLinks.codeRanges(in: text) + wiki
        let oldFolder = (before as NSString).deletingLastPathComponent, newFolder = (after as NSString).deletingLastPathComponent
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let whole = Range(match.range, in: text), !excluded.contains(where: { $0.overlaps(whole) }) else { return nil }
            let angled = match.range(at: 1).location != NSNotFound
            guard let range = Range(match.range(at: angled ? 1 : 2), in: text) else { return nil }
            let destination = String(text[range])
            guard !destination.isEmpty, !destination.hasPrefix("#"),
                  scheme.firstMatch(in: destination, range: NSRange(destination.startIndex..., in: destination)) == nil else { return nil }

            // The path, then a `?query` or `#fragment`, which stay as they are.
            let cut = destination.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? destination.endIndex
            let written = String(destination[..<cut]), rest = String(destination[cut...])
            let encoded = escape.firstMatch(in: written, range: NSRange(written.startIndex..., in: written)) != nil
            let decoded = encoded ? (written.removingPercentEncoding ?? written) : written
            guard !decoded.isEmpty, let reached = resolve(decoded, in: oldFolder), let file = files.path(reached) else { return nil }
            let goal = moves[file] ?? file
            // Still the same file from where the source is now: leave it as it was written.
            if let now = resolve(decoded, in: newFolder), files.path(now) == file, goal == file { return nil }
            if goal == file && before == after { return nil }

            var path = decoded.hasPrefix("/") ? "/" + goal : relative(from: newFolder, to: goal)
            if decoded.hasPrefix("./"), !path.hasPrefix(".") { path = "./" + path }
            let replacement: String
            if angled {
                replacement = path + rest
            } else if encoded {
                replacement = path.split(separator: "/", omittingEmptySubsequences: false)
                    .map { $0.addingPercentEncoding(withAllowedCharacters: componentAllowed) ?? String($0) }
                    .joined(separator: "/") + rest
            } else if path.contains(" ") {
                // A bare destination can't hold a space, so the new one goes in angle brackets.
                return (range.lowerBound..<range.upperBound, "<" + path + rest + ">")
            } else {
                replacement = path + rest
            }
            return replacement == destination ? nil : (range, replacement)
        }
    }

    /// The notebook path a relative link reaches from a folder, as the reader page reads it. Nil when it climbs
    /// out of the notebook or names a folder.
    static func resolve(_ link: String, in folder: String) -> String? {
        var parts = link.hasPrefix("/") || folder.isEmpty || folder == "." ? [] : folder.split(separator: "/").map(String.init)
        for part in link.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else {
                parts.append(String(part))
            }
        }
        guard !parts.isEmpty, !link.hasSuffix("/") else { return nil }
        return parts.joined(separator: "/")
    }

    /// A path written relative to a folder: `..` up to where they meet, then down.
    static func relative(from folder: String, to path: String) -> String {
        let from = folder.split(separator: "/").map(String.init)
        let to = path.split(separator: "/").map(String.init)
        var common = 0
        while common < from.count, common < to.count - 1, from[common] == to[common] { common += 1 }
        return (Array(repeating: "..", count: from.count - common) + to[common...]).joined(separator: "/")
    }
}
