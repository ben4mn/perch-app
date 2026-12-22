import Foundation

/// The checks on a title typed when a note is made or renamed.
public enum NoteNaming {
    /// The title to save: trimmed, with any `.md` typed at the end taken off, however many and in any case,
    /// so "Imaginarium.md" never becomes `Imaginarium.md.md`. A board or whiteboard also loses its own suffix
    /// (`suffix`, such as `.kanban.md`) if it was typed.
    public static func cleanTitle(_ typed: String, suffix: String = ".md") -> String {
        var title = jsTrim(typed)
        var changed = true
        while changed {
            changed = false
            for ending in [suffix, ".md"] where !ending.isEmpty && title.count >= ending.count
                && title.lowercased().hasSuffix(ending.lowercased()) {
                title = jsTrim(String(title.dropLast(ending.count)))
                changed = true
                break
            }
        }
        return title
    }

    /// The other files a link to `title` would also match: their title or one of their aliases, case ignored.
    /// `path` is the note being named, which never clashes with itself. Hidden files never clash.
    public static func othersNamed(_ title: String, besides path: String?, in index: LinkIndex) -> [String] {
        let name = jsTrim(title)
        guard !name.isEmpty, !name.contains("/") else { return [] }
        return index.paths(named: name).filter { $0 != path }
    }

    /// The warning to show, without stopping anything, when another file already has the name. Nil when none does.
    public static func duplicateWarning(for title: String, besides path: String?, in index: LinkIndex) -> String? {
        let others = othersNamed(title, besides: path, in: index)
        guard let first = others.first else { return nil }
        let name = jsTrim(title)
        let byTitle = others.map { VaultFile(path: $0).title.caseInsensitiveCompare(name) == .orderedSame }
        // A rename pins the links that meant the other notes (LinkRewrite); a new link to the title is ambiguous.
        let after = " New links to this title will ask which one you mean."
        if others.count == 1 {
            // The other note's own spelling of its title, as the file has it.
            return (byTitle[0] ? "Another note is called \(VaultFile(path: first).title) (\(first))." : "Another note has \(name) as an alias (\(first)).")
                + " Links that meant it still go to it." + after
        }
        let shown = others.prefix(3).joined(separator: ", ")
        let list = others.count > 3 ? "\(shown) and \(others.count - 3) more" : shown
        let called = byTitle.allSatisfy { $0 } ? "are called \(name)" : "are called \(name) or have it as an alias"
        return "\(others.count) other notes \(called) (\(list)). Links that meant them still go to them." + after
    }

    /// Whether a file's name ends in `.md.md`, in any case: a title that was saved with its suffix typed in.
    public static func hasDoubledSuffix(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".md.md")
    }

    /// Every file in the notebook named `….md.md`, for `perch verify`. Hidden files are left out.
    public static func doubledSuffixes(in files: [VaultFile]) -> [String] {
        files.filter { $0.kind != .hidden && hasDoubledSuffix($0.path) }.map(\.path)
    }
}

/// Wiki links inside Markdown tables, where a bare `|` would end the cell.
public enum TableLinks {
    private static let delimiterRow = try! NSRegularExpression(pattern: #"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#)

    /// Whether the line holding `location` is a row of a Markdown table: a run of lines with a `|` in each,
    /// with a rule row (`|---|---|`) as its second line or later; the table starts just above the rule.
    public static func isTableRow(at location: Int, in text: NSString) -> Bool {
        guard location >= 0, location <= text.length else { return false }
        func line(at position: Int) -> NSRange { text.lineRange(for: NSRange(location: position, length: 0)) }
        func content(_ range: NSRange) -> String {
            (text.substring(with: range) as String).trimmingCharacters(in: .newlines)
        }
        func isPart(_ range: NSRange) -> Bool {
            let words = content(range)
            return words.contains("|") && !words.trimmingCharacters(in: .whitespaces).isEmpty
        }
        let here = line(at: location)
        // The empty last line, after the final newline, holds nothing.
        guard here.length > 0 || location < text.length, isPart(here) else { return false }
        var lines = [here]
        var position = here.location
        while position > 0 {
            let above = line(at: position - 1)
            guard isPart(above) else { break }
            lines.insert(above, at: 0)
            position = above.location
        }
        let mine = lines.count - 1
        position = NSMaxRange(here)
        while position < text.length {
            let below = line(at: position)
            guard isPart(below), below.length > 0 else { break }
            lines.append(below)
            position = NSMaxRange(below)
        }
        guard let rule = lines.indices.first(where: { index in
            index >= 1 && delimiterRow.firstMatch(in: content(lines[index]), range: NSRange(location: 0, length: (content(lines[index]) as NSString).length)) != nil
        }) else { return false }
        return mine >= rule - 1
    }

    /// The text with every bare `|` inside a `[[link]]` written `\|`, so the link stays inside its table cell.
    /// Links in inline code are left alone.
    public static func fitting(_ text: String) -> String {
        guard text.contains("[["), text.contains("|") else { return text }
        let code = WikiLinks.codeRanges(in: text)
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index...].hasPrefix("[["), !code.contains(where: { $0.contains(index) }),
               let close = text[text.index(index, offsetBy: 2)...].range(of: "]]"),
               !text[text.index(index, offsetBy: 2)..<close.lowerBound].contains(where: { $0 == "[" || $0 == "]" || $0 == "\n" }) {
                var previous: Character = " "
                for character in text[index..<close.upperBound] {
                    if character == "|", previous != "\\" { result.append("\\") }
                    result.append(character)
                    previous = character
                }
                index = close.upperBound
            } else {
                result.append(text[index])
                index = text.index(after: index)
            }
        }
        return result
    }
}
