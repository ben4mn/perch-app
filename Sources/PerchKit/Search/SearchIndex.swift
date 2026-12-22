import Foundation

/// Search over the notebook's titles and text.
///
/// Search used to compare every file's text with the query, ignoring case and accents, on the main thread at
/// each keystroke: half a second a letter on a notebook of 1,300 files. The index keeps each file's text
/// folded once (no case, no accents) as UTF-8 bytes, and folds a file again only when its text or title
/// changes. A query is then a byte search through the folded text, a few milliseconds for the whole
/// notebook, and the slower exact comparison runs only to cut the snippet of a result that is shown.
///
/// It is a value: copy it to search on another thread while the app keeps the original.
public struct SearchIndex: Sendable {
    /// One result.
    public struct Hit: Identifiable, Hashable, Sendable {
        public var path: String
        public var title: String
        /// Words around the match, or the file's folder when the title matched.
        public var snippet: String
        public var kind: VaultFileKind
        /// The task's ID, for a task file.
        public var taskID: String?
        public var id: String { path }

        public init(path: String, title: String, snippet: String, kind: VaultFileKind, taskID: String? = nil) {
            self.path = path
            self.title = title
            self.snippet = snippet
            self.kind = kind
            self.taskID = taskID
        }
    }

    /// The answer to one query: the best `hits`, and how many matched in all.
    public struct Results: Equatable, Sendable {
        /// The query as searched for, trimmed.
        public var query: String
        public var hits: [Hit]
        public var total: Int

        public init(query: String, hits: [Hit], total: Int) {
            self.query = query
            self.hits = hits
            self.total = total
        }

        public static let empty = Results(query: "", hits: [], total: 0)
    }

    /// How many results are shown. The rest are counted.
    public static let shownLimit = 100

    private struct Entry: Sendable {
        var path: String
        var kind: VaultFileKind
        var title: String
        var taskID: String?
        var edited: Date?
        /// The text as the model holds it, to tell when it changes and to cut snippets from.
        var text: String
        var foldedTitle: [UInt8]
        var foldedText: [UInt8]
    }

    private var entries: [Entry] = []

    /// How many files have been folded, in all. Tests use it to check that unchanged files are left alone.
    public private(set) var foldsDone = 0

    public init() {}

    /// Kinds of file search looks at. Attachments, unknown files and hidden ones (`.trash/`, `.perch/`) never show.
    public static func isSearchable(_ kind: VaultFileKind) -> Bool {
        kind != .attachment && kind != .other && kind != .hidden
    }

    /// Text with case and accents taken out, as bytes. A query is folded the same way.
    public static func fold(_ text: String) -> [UInt8] {
        Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8)
    }

    // MARK: Keeping it up to date

    /// Brings the index in line with the notebook. A file whose text and title are what they were is kept as it
    /// is, so after the first time this costs a quick comparison per file.
    public mutating func update(files: [VaultFile], texts: [String: String], tasks: [PerchTask]) {
        var tasksByPath: [String: PerchTask] = [:]
        tasksByPath.reserveCapacity(tasks.count)
        for task in tasks { tasksByPath[task.path] = task }
        var old: [String: Int] = [:]
        old.reserveCapacity(entries.count)
        for (offset, entry) in entries.enumerated() { old[entry.path] = offset }

        var updated: [Entry] = []
        updated.reserveCapacity(files.count)
        for file in files where Self.isSearchable(file.kind) {
            let task = file.kind == .task ? tasksByPath[file.path] : nil
            let title = task?.title ?? file.title
            let text = texts[file.path] ?? ""
            if let offset = old[file.path], entries[offset].title == title, TextIdentity.same(entries[offset].text, text) {
                var entry = entries[offset]
                entry.kind = file.kind
                entry.taskID = task?.id
                entry.edited = file.lastEdited
                updated.append(entry)
            } else {
                foldsDone += 1
                updated.append(Entry(path: file.path, kind: file.kind, title: title, taskID: task?.id, edited: file.lastEdited,
                                     text: text, foldedTitle: Self.fold(title), foldedText: Self.fold(text)))
            }
        }
        entries = updated
    }

    // MARK: Searching

    /// The best matches for `query`, at most `limit` of them: titles first (the title itself, then titles that
    /// start with it, then titles that have it), then text, the newest first within each. Nil if `isCancelled`
    /// said stop, which it is asked every few files.
    public func search(_ query: String, limit: Int = SearchIndex.shownLimit, isCancelled: () -> Bool = { false }) -> Results? {
        let needle = jsTrim(query)
        guard !needle.isEmpty else { return Results(query: needle, hits: [], total: 0) }
        let folded = Self.fold(needle)
        guard !folded.isEmpty else { return Results(query: needle, hits: [], total: 0) }

        // Rank 0: the title is the query. 1: it starts with it. 2: it has it. 3: only the text has it.
        var matches: [(rank: Int, entry: Int, offset: Int)] = []
        for (number, entry) in entries.enumerated() {
            if number % 64 == 0, isCancelled() { return nil }
            if let at = Self.find(folded, in: entry.foldedTitle) {
                let rank = entry.foldedTitle == folded ? 0 : (at == 0 ? 1 : 2)
                matches.append((rank, number, -1))
            } else if let at = Self.find(folded, in: entry.foldedText) {
                matches.append((3, number, at))
            }
        }
        if isCancelled() { return nil }
        let best = matches.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            let x = entries[a.entry].edited ?? .distantPast, y = entries[b.entry].edited ?? .distantPast
            if x != y { return x > y }
            return entries[a.entry].path < entries[b.entry].path
        }.prefix(max(limit, 0))

        let hits = best.map { match -> Hit in
            let entry = entries[match.entry]
            let snippet = match.offset < 0
                ? (entry.path as NSString).deletingLastPathComponent
                : Self.snippet(in: entry.text, needle: needle, foldedOffset: match.offset, foldedText: entry.foldedText)
            return Hit(path: entry.path, title: entry.title, snippet: snippet, kind: entry.kind, taskID: entry.taskID)
        }
        return Results(query: needle, hits: hits, total: matches.count)
    }

    /// Where `needle` first appears in `haystack`, as a byte offset.
    static func find(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        return haystack.withUnsafeBufferPointer { hay in
            needle.withUnsafeBufferPointer { pin in
                guard let found = memmem(hay.baseAddress, hay.count, pin.baseAddress, pin.count) else { return nil }
                return UnsafeRawPointer(hay.baseAddress!).distance(to: UnsafeRawPointer(found))
            }
        }
    }

    /// 40 characters before the match and 80 after, with line breaks as spaces. Folding keeps every line
    /// break, so the match's line is found by counting them in the folded text; only that line is compared
    /// exactly, which keeps a match near the end of a long transcript quick.
    static func snippet(in text: String, needle: String, foldedOffset: Int, foldedText: [UInt8]) -> String {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let range = lineRange(in: text, line: lineNumber(at: foldedOffset, in: foldedText)).flatMap {
            text.range(of: needle, options: options, range: $0)
        } ?? text.range(of: needle, options: options)
        guard let range else { return "" }
        let start = text.index(range.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex
        return text[start..<end].replacingOccurrences(of: "\n", with: " ")
    }

    /// How many line breaks come before `offset`.
    private static func lineNumber(at offset: Int, in bytes: [UInt8]) -> Int {
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return 0 }
            let end = base + min(offset, buffer.count)
            var cursor = base
            var lines = 0
            while cursor < end, let found = nextLineBreak(from: cursor, to: end) {
                lines += 1
                cursor = found + 1
            }
            return lines
        }
    }

    /// The `line`th line of `text`, with its line break. Nil if the text isn't held as UTF-8 (text bridged from
    /// Objective-C), which the caller then searches whole.
    private static func lineRange(in text: String, line: Int) -> Range<String.Index>? {
        let bounds = text.utf8.withContiguousStorageIfAvailable { buffer -> Range<Int>? in
            guard let base = buffer.baseAddress else { return nil }
            let end = base + buffer.count
            var cursor = base
            for _ in 0..<line {
                guard let found = nextLineBreak(from: cursor, to: end) else { return nil }
                cursor = found + 1
            }
            let lineEnd = nextLineBreak(from: cursor, to: end).map { $0 + 1 } ?? end
            return base.distance(to: cursor)..<base.distance(to: lineEnd)
        }
        guard let found = bounds, let range = found else { return nil }
        let utf8 = text.utf8
        return utf8.index(utf8.startIndex, offsetBy: range.lowerBound)..<utf8.index(utf8.startIndex, offsetBy: range.upperBound)
    }

    private static func nextLineBreak(from start: UnsafePointer<UInt8>, to end: UnsafePointer<UInt8>) -> UnsafePointer<UInt8>? {
        guard start < end, let found = memchr(start, 0x0A, start.distance(to: end)) else { return nil }
        return UnsafePointer(found.assumingMemoryBound(to: UInt8.self))
    }
}
