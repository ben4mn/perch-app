import Foundation

public struct WikiLink: Equatable, Sendable {
    /// What stands between the target and the label: `|`, or `\|` inside a Markdown table.
    public enum Separator: String, Equatable, Sendable {
        case bar = "|"
        case escapedBar = "\\|"
    }

    public var target: String
    public var label: String?
    public var range: Range<String.Index>
    /// The separator as written. Kept when a link is rewritten.
    public var separator: Separator = .bar
}

public struct LinkMention: Equatable, Sendable {
    public var path: String
    public var title: String
    public var range: Range<String.Index>
}

public enum LinkResolution: Equatable, Sendable {
    case note(String)
    case folder(String)
    case ambiguous([String])
    case missing
}

public enum WikiLinks {
    /// `[[target]]`, `[[target|label]]`, and `[[target\|label]]`, the form a Markdown table needs. The target is
    /// matched lazily so that a `\` right before the bar belongs to the separator, not the target.
    private static let regex = try! NSRegularExpression(pattern: #"\[\[([^\[\]\n|]+?)(?:(\\?\|)([^\[\]\n]+))?\]\]"#)

    /// Finds `[[links]]`, skipping fenced code and inline code. Target and label are trimmed; a link whose
    /// target is only spaces is not a link (the page doesn't draw one either).
    public static func parse(_ text: String) -> [WikiLink] {
        let excluded = codeRanges(in: text)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let whole = Range(match.range, in: text), let target = Range(match.range(at: 1), in: text) else { return nil }
            if excluded.contains(where: { $0.overlaps(whole) }) { return nil }
            let cleanTarget = jsTrim(String(text[target]))
            guard !cleanTarget.isEmpty else { return nil }
            let label = Range(match.range(at: 3), in: text).map { jsTrim(String(text[$0])) }
            let separator: WikiLink.Separator = Range(match.range(at: 2), in: text).map { text[$0].hasPrefix("\\") } == true ? .escapedBar : .bar
            return WikiLink(target: cleanTarget, label: label, range: whole, separator: separator)
        }
    }

    /// A link's target and label exactly as written, spaces included.
    static func written(_ link: WikiLink, in text: String) -> (target: Substring, label: Substring?) {
        let inner = text[link.range].dropFirst(2).dropLast(2)
        guard let bar = inner.firstIndex(of: "|") else { return (inner, nil) }
        let targetEnd = link.separator == .escapedBar && bar > inner.startIndex ? inner.index(before: bar) : bar
        return (inner[..<targetEnd], inner[inner.index(after: bar)...])
    }

    /// The target that names a file by its path: the path from the root without its format suffix.
    public static func pathTarget(for path: String) -> String {
        let file = VaultFile(path: path)
        return file.folder.isEmpty ? file.title : file.folder + "/" + file.title
    }

    /// The text of a link. A label goes after the separator; `\|` keeps a link inside a table cell.
    public static func make(target: String, label: String? = nil, separator: WikiLink.Separator = .bar) -> String {
        "[[" + target + (label.map { separator.rawValue + $0 } ?? "") + "]]"
    }

    /// Where a click on a link to a note that doesn't exist yet may make that note: beside the note
    /// holding the link, or in a folder under it. Nil when the target isn't a plain name: one that climbs
    /// out with `..`, starts at the root, or names a hidden file. Whatever a page says was clicked, a new
    /// note can only ever land inside the notebook, and never on top of the path of another file.
    public static func pathForNewNote(target: String, besideNoteIn folder: String) -> String? {
        var name = target
        if let hash = name.firstIndex(of: "#") { name = String(name[..<hash]) }
        // "Plan.md" and "Plan.md.md" both make Plan.md, never a doubled suffix.
        name = NoteNaming.cleanTitle(name.trimmingCharacters(in: .whitespacesAndNewlines))
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !name.isEmpty, name.count <= 240, !name.contains("\\"), !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }),
              parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0 == $0.trimmingCharacters(in: .whitespaces) }) else { return nil }
        let cleanFolder = folder == "." ? "" : folder
        return (cleanFolder.isEmpty ? "" : cleanFolder + "/") + parts.joined(separator: "/") + ".md"
    }

    /// Renames a link target everywhere in a text, keeping labels, the separator (`|` or `\|`) and everything else.
    public static func rewrite(_ text: String, from old: String, to new: String) -> String {
        replacing(in: text, parse(text).compactMap { link in
            guard link.target.caseInsensitiveCompare(old) == .orderedSame else { return nil }
            return (link.range, make(target: new, label: written(link, in: text).label.map(String.init), separator: link.separator))
        })
    }

    /// The text with each range replaced. The ranges must not overlap; their order doesn't matter.
    static func replacing(in text: String, _ edits: [(range: Range<String.Index>, replacement: String)]) -> String {
        guard !edits.isEmpty else { return text }
        var result = ""
        var cursor = text.startIndex
        for edit in edits.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) where edit.range.lowerBound >= cursor {
            result += text[cursor..<edit.range.lowerBound]
            result += edit.replacement
            cursor = edit.range.upperBound
        }
        result += text[cursor...]
        return result
    }

    static func codeRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var fenceStart: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let lineEnd = text[index...].firstIndex(of: "\n") ?? text.endIndex
            let line = text[index..<lineEnd]
            let trimmed = line.drop { $0 == " " }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                if let start = fenceStart {
                    ranges.append(start..<lineEnd)
                    fenceStart = nil
                } else {
                    fenceStart = index
                }
            } else if fenceStart == nil {
                var inline: String.Index?
                for position in line.indices where line[position] == "`" {
                    if let start = inline {
                        ranges.append(start..<line.index(after: position))
                        inline = nil
                    } else {
                        inline = position
                    }
                }
            }
            index = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex
        }
        if let start = fenceStart { ranges.append(start..<text.endIndex) }
        return ranges
    }
}

/// Knows every title, alias, and link in a vault, and answers link questions.
public struct LinkIndex: Sendable {
    private var byKey: [String: Set<String>] = [:]
    private var titles: [String: String] = [:]
    private var folders: Set<String> = []
    private var outgoing: [String: [String]] = [:]
    private var incoming: [String: Set<String>] = [:]
    private var mentionKeys: [(key: String, path: String, title: String)] = []

    /// Titles too common to link automatically.
    public static let genericTitles: Set<String> = [
        "readme", "notes", "note", "index", "todo", "tasks", "untitled", "draft", "ideas", "meeting", "meetings", "misc", "home", "agents", "claude",
        "link", "links",
    ]

    public init(entries: [(file: VaultFile, text: String?)]) {
        self.init(entries: entries, namesOnly: false)
    }

    /// - Parameter namesOnly: true for an index that only resolves links: no backlinks, outgoing links or
    ///   mentions, which are most of the work. `LinkRewrite` uses one to see what links mean after a move.
    init(entries: [(file: VaultFile, text: String?)], namesOnly: Bool) {
        var keyCounts: [String: Int] = [:]
        for (file, text) in entries where file.kind != .attachment && file.kind != .other && file.kind != .hidden {
            titles[file.path] = file.title
            add(key: file.title, path: file.path)
            add(key: stripExtension(file.path), path: file.path)
            keyCounts[file.title.lowercased(), default: 0] += 1
            var folder = file.folder
            while !folder.isEmpty, folder != "." {
                folders.insert(folder.lowercased())
                folder = (folder as NSString).deletingLastPathComponent
            }
            if let text {
                for alias in MarkdownDocument(text: text).fields.list("aliases") {
                    add(key: alias, path: file.path)
                }
            }
        }
        if namesOnly { return }
        for (file, text) in entries {
            guard let text, file.kind == .note || file.kind == .task || file.kind == .board else { continue }
            // A link to the note itself (`[[#Top]]`, or its own title) is never its own backlink.
            let targets = WikiLinks.parse(text).compactMap { link -> String? in
                if case let .note(path) = resolve(link.target, from: file.path), path != file.path { return path }
                return nil
            }
            outgoing[file.path] = targets
            for target in targets { incoming[target, default: []].insert(file.path) }
        }

        // Only unambiguous, specific names can link automatically. Task files only link by alias. Clip cards
        // never do: a card is named for its date, source and ID, and its title is a stranger's words.
        var mentions: [(String, String, String)] = []
        for (key, paths) in byKey where paths.count == 1 {
            guard let path = paths.first, !key.contains("/"), key.count >= 4, !Self.genericTitles.contains(key), !ClipCard.isCard(path),
                  VaultFile.classify(path) != .task || key != titles[path]?.lowercased() else { continue }
            mentions.append((key, path, titles[path] ?? key))
        }
        // Longest first, so "Pat Quill" beats "Pat".
        mentionKeys = mentions.sorted { $0.0.count > $1.0.count }.map { (key: $0.0, path: $0.1, title: $0.2) }
    }

    private mutating func add(key: String, path: String) {
        byKey[key.lowercased(), default: []].insert(path)
    }

    private func stripExtension(_ path: String) -> String {
        for suffix in [".kanban.md", ".excalidraw.svg", ".excalidraw", ".md"] where path.lowercased().hasSuffix(suffix) {
            return String(path.dropLast(suffix.count))
        }
        return path
    }

    /// What a link's target points at. See docs/roadmap-0.3.0.md, section 6. The whole target is tried first,
    /// so a title with a `#` in it ("C# notes") still matches; then the part before a `#heading`.
    /// `[[#Heading]]` is a link to the note that holds it.
    public func resolve(_ target: String, from source: String? = nil) -> LinkResolution {
        resolveParts(target, from: source).resolution
    }

    /// `resolve`, and which part of the target it used: the name, and the `#heading` after it (empty if none).
    func resolveParts(_ target: String, from source: String?) -> (resolution: LinkResolution, name: Substring, heading: Substring) {
        let whole = lookup(target, from: source)
        if case .missing = whole, let hash = target.firstIndex(of: "#") {
            let name = target[..<hash], heading = target[hash...]
            if jsTrim(String(name)).isEmpty {
                if let source { return (.note(source), name, heading) }
            } else {
                let found = lookup(jsTrim(String(name)), from: source)
                if found != .missing { return (found, name, heading) }
            }
        }
        return (whole, target[...], "")
    }

    /// The link to write from `source` to the file at `path`: its title when that reaches it from there, else its
    /// path with the title as the label. Inside a table row, pass it through `TableLinks.fitting`.
    public func linkText(to path: String, from source: String?) -> String {
        let title = VaultFile(path: path).title
        if resolve(title, from: source) == .note(path) { return WikiLinks.make(target: title) }
        return WikiLinks.make(target: WikiLinks.pathTarget(for: path), label: title)
    }

    /// Every file a link to this name could mean (title, path or alias, case ignored), hidden files never.
    public func paths(named name: String) -> [String] {
        (byKey[name.lowercased()] ?? []).sorted()
    }

    private func lookup(_ target: String, from source: String?) -> LinkResolution {
        var key = target.lowercased()
        if key.hasSuffix(".md") { key = String(key.dropLast(3)) }
        if let paths = byKey[key] {
            if paths.count == 1 { return .note(paths.first!) }
            // Prefer the candidate closest to the note holding the link.
            if let source {
                let folder = (source as NSString).deletingLastPathComponent
                let nearby = paths.filter { ($0 as NSString).deletingLastPathComponent == folder }
                if nearby.count == 1 { return .note(nearby.first!) }
            }
            return .ambiguous(paths.sorted())
        }
        if folders.contains(key) { return .folder(target) }
        return .missing
    }

    public func backlinks(to path: String) -> [String] {
        (incoming[path] ?? []).sorted()
    }

    public func outgoingLinks(from path: String) -> [String] {
        outgoing[path] ?? []
    }

    /// Titles for `[[` autocomplete, most specific matches first.
    public func completions(for query: String, limit: Int = 12) -> [(title: String, path: String)] {
        let lower = query.lowercased()
        let matches = titles.filter { lower.isEmpty || $0.value.lowercased().contains(lower) }
        return matches
            .map { (title: $0.value, path: $0.key) }
            .sorted {
                let a = $0.title.lowercased().hasPrefix(lower), b = $1.title.lowercased().hasPrefix(lower)
                if a != b { return a }
                return $0.title.count < $1.title.count
            }
            .prefix(limit)
            .map { $0 }
    }

    /// Finds known names in text. This reads only and never changes the file.
    ///
    /// Longer names win over shorter ones that overlap them, a name only counts as a whole word, and
    /// nothing is found inside code, existing links or frontmatter. Built to stay quick on a long note in
    /// a notebook of thousands of titles: only names whose every word occurs in the note are searched for.
    /// - Parameter isCancelled: asked between names; answering true ends the search with nothing found.
    public func mentions(in text: String, excluding source: String? = nil, isCancelled: () -> Bool = { false }) -> [LinkMention] {
        guard !mentionKeys.isEmpty, !text.isEmpty else { return [] }
        var excluded = WikiLinks.codeRanges(in: text) + WikiLinks.parse(text).map(\.range)
        let frontmatter = MarkdownDocument(text: text).rawFrontmatter
        if !frontmatter.isEmpty, let body = text.range(of: frontmatter) { excluded.append(body) }

        // Everything below counts in UTF-16 units of a copy held as UTF-16, where searching is quick.
        let units = NSMutableString(string: text)
        let length = units.length
        var taken = Intervals(excluded.map { NSRange($0, in: text) })
        let words = Self.words(in: text.lowercased())
        var found: [(range: NSRange, entry: Int)] = []

        for (number, entry) in mentionKeys.enumerated() where entry.path != source {
            // A name can only be in the note if each of its words is. Names with letters outside ASCII are
            // always searched for: lowercasing and case-blind comparison don't always agree on those.
            if entry.key.utf8.allSatisfy({ $0 < 0x80 }), !Self.words(in: entry.key).isSubset(of: words) { continue }
            if isCancelled() { return [] }
            var start = 0
            while start < length {
                let range = units.range(of: entry.key, options: .caseInsensitive, range: NSRange(location: start, length: length - start))
                guard range.location != NSNotFound, range.length > 0 else { break }
                start = range.location + range.length
                guard let whole = Range(range, in: text) else { continue }
                let beforeOK = whole.lowerBound == text.startIndex || !text[text.index(before: whole.lowerBound)].isWordLike
                let afterOK = whole.upperBound == text.endIndex || !text[whole.upperBound].isWordLike
                guard beforeOK, afterOK, taken.insertIfFree(range) else { continue }
                found.append((range, number))
            }
        }
        return found.sorted { $0.range.location < $1.range.location }.compactMap { item in
            guard let range = Range(item.range, in: text) else { return nil }
            return LinkMention(path: mentionKeys[item.entry].path, title: mentionKeys[item.entry].title, range: range)
        }
    }

    /// The runs of letters and digits in lowercased text.
    private static func words(in lowercased: String) -> Set<Substring> {
        Set(lowercased.split(whereSeparator: { !($0.isLetter || $0.isNumber) }))
    }

    /// The search as it was first written: every name looked for in the whole note. Kept as the
    /// definition of what `mentions(in:)` must answer; the tests compare the two.
    func mentionsBySearchingForEveryName(in text: String, excluding source: String? = nil) -> [LinkMention] {
        var excluded = WikiLinks.codeRanges(in: text) + WikiLinks.parse(text).map(\.range)
        if let body = MarkdownDocument(text: text).rawFrontmatter.isEmpty ? nil : text.range(of: MarkdownDocument(text: text).rawFrontmatter) {
            excluded.append(body)
        }
        var found: [LinkMention] = []
        for entry in mentionKeys where entry.path != source {
            var searchStart = text.startIndex
            while let range = text.range(of: entry.key, options: .caseInsensitive, range: searchStart..<text.endIndex) {
                searchStart = range.upperBound
                let beforeOK = range.lowerBound == text.startIndex || !text[text.index(before: range.lowerBound)].isWordLike
                let afterOK = range.upperBound == text.endIndex || !text[range.upperBound].isWordLike
                guard beforeOK, afterOK else { continue }
                if excluded.contains(where: { $0.overlaps(range) }) { continue }
                if found.contains(where: { $0.range.overlaps(range) }) { continue }
                found.append(LinkMention(path: entry.path, title: entry.title, range: range))
            }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}

/// Stretches of text that are spoken for, kept in order so asking about one more is quick.
private struct Intervals {
    /// Sorted by start, none overlapping or touching another.
    private var spans: [(low: Int, high: Int)] = []

    init(_ ranges: [NSRange]) {
        for range in ranges.filter({ $0.location != NSNotFound && $0.length > 0 }).sorted(by: { $0.location < $1.location }) {
            let high = range.location + range.length
            if let last = spans.last, range.location <= last.high { spans[spans.count - 1].high = max(last.high, high) }
            else { spans.append((range.location, high)) }
        }
    }

    /// Adds the range and answers true, unless it overlaps one already here.
    mutating func insertIfFree(_ range: NSRange) -> Bool {
        let low = range.location, high = range.location + range.length
        // The first span that ends after this range starts.
        var from = 0, to = spans.count
        while from < to {
            let middle = (from + to) / 2
            if spans[middle].high <= low { from = middle + 1 } else { to = middle }
        }
        if from < spans.count, spans[from].low < high { return false }
        spans.insert((low, high), at: from)
        return true
    }
}

private extension Character {
    var isWordLike: Bool { isLetter || isNumber || self == "_" || self == "-" }
}
