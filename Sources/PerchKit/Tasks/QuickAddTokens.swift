import Foundation

/// One thing quick add found in what was typed: a date, a time, a repeat, an area, a label, an owner or a
/// priority, and the words that said it. The views show each as a chip; its x takes those words out.
public struct QuickAddToken: Equatable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case date, time, repeating, area, owner, priority
        case label(String)
    }

    public var kind: Kind
    /// Where its words are in the text, in order. A phrase split by a tag ("next #Work fri") has two.
    public var ranges: [Range<String.Index>]

    public var id: String {
        switch kind {
        case .date: return "date"
        case .time: return "time"
        case .repeating: return "repeat"
        case .area: return "area"
        case .owner: return "owner"
        case .priority: return "priority"
        case let .label(name): return "label:" + name
        }
    }

    /// The words as typed, for the chip's spoken name.
    public func text(in source: String) -> String {
        ranges.map { String(source[$0]) }.joined(separator: " ")
    }
}

public extension QuickAdd {
    struct Analysis: Equatable, Sendable {
        public var parsed: QuickAdd
        /// In the order they were typed.
        public var tokens: [QuickAddToken]
    }

    /// Parses a quick-add line as `parse` does, and says where in the text each thing it found was.
    static func analyze(_ text: String, areas: [String] = [], today: Date = Date(), calendar: Calendar = .current) -> Analysis {
        var result = QuickAdd(title: "")
        var kept: [(word: String, range: Range<String.Index>)] = []
        var singles: [QuickAddToken.Kind: [Range<String.Index>]] = [:]
        var labels: [(name: String, ranges: [Range<String.Index>])] = []

        for (word, range) in words(in: text) {
            let lower = word.lowercased()
            if lower.range(of: #"^!p?[1-4]$"#, options: .regularExpression) != nil, let last = lower.last, let value = Int(String(last)) {
                result.priority = value
                singles[.priority, default: []].append(range)
            } else if word.hasPrefix("#"), word.count > 1 {
                let name = String(word.dropFirst())
                if let area = areas.first(where: { simplifiedArea($0).caseInsensitiveCompare(name) == .orderedSame }) {
                    result.area = area
                    singles[.area, default: []].append(range)
                } else {
                    result.labels.append(name)
                    if let index = labels.firstIndex(where: { $0.name == name }) {
                        labels[index].ranges.append(range)
                    } else {
                        labels.append((name, [range]))
                    }
                }
            } else if word.hasPrefix("@"), word.count > 1 {
                result.owner = String(word.dropFirst())
                singles[.owner, default: []].append(range)
            } else {
                kept.append((word, range))
            }
        }

        // The dates are looked for in the words that are left, joined by single spaces as `parse` does.
        // Each kept word's place in that joined text leads a found phrase back to the words typed.
        var joined = ""
        var places: [NSRange] = []
        for (index, item) in kept.enumerated() {
            if index > 0 { joined += " " }
            let start = (joined as NSString).length
            joined += item.word
            places.append(NSRange(location: start, length: (joined as NSString).length - start))
        }
        let found = NaturalDates.scan(joined, today: today, calendar: calendar)
        result.title = found.remainder
        result.due = found.when.date
        result.time = found.when.time
        result.recurrence = found.when.recurrence
        for match in found.matches {
            let kind: QuickAddToken.Kind = switch match.kind {
            case .date: .date
            case .time: .time
            case .repeating: .repeating
            }
            for (index, place) in places.enumerated() where NSIntersectionRange(place, match.range).length > 0 {
                singles[kind, default: []].append(kept[index].range)
            }
        }

        var tokens = singles.map { QuickAddToken(kind: $0.key, ranges: $0.value.sorted { $0.lowerBound < $1.lowerBound }) }
        tokens += labels.map { QuickAddToken(kind: .label($0.name), ranges: $0.ranges) }
        tokens.sort { ($0.ranges.first?.lowerBound ?? text.endIndex) < ($1.ranges.first?.lowerBound ?? text.endIndex) }
        return Analysis(parsed: result, tokens: tokens)
    }

    /// The text without the token's words. The spaces they leave close up; a space at the end, for the
    /// next word, stays.
    static func removing(_ token: QuickAddToken, from text: String) -> String {
        var result = text
        for range in token.ranges.sorted(by: { $0.lowerBound > $1.lowerBound }) where range.upperBound <= result.endIndex {
            result.removeSubrange(range)
        }
        let trailing = text.hasSuffix(" ")
        var closed = result.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        if trailing, !closed.isEmpty { closed += " " }
        return closed
    }

    /// The words of a quick-add line, split on spaces as `parse` splits them, with where each one is.
    private static func words(in text: String) -> [(String, Range<String.Index>)] {
        var words: [(String, Range<String.Index>)] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] != " " else {
                index = text.index(after: index)
                continue
            }
            let start = index
            while index < text.endIndex, text[index] != " " { index = text.index(after: index) }
            words.append((String(text[start..<index]), start..<index))
        }
        return words
    }
}

/// What a date typed into the date popover means: "next fri 3pm", "in 2 weeks", "dec 20", "tomorrow".
public enum TypedDate: Equatable, Sendable {
    /// Nothing typed yet.
    case empty
    /// "no date" or "none": Return takes the date away.
    case clear
    /// Nothing Perch knows as a date.
    case unknown
    /// A date (and perhaps a time or a repeat). `ignored` is whatever words were left over.
    case when(ParsedWhen, ignored: String)

    public static func read(_ text: String, today: Date = Date(), calendar: Calendar = .current) -> TypedDate {
        let typed = jsTrim(text)
        guard !typed.isEmpty else { return .empty }
        if ["no date", "none", "no due date", "remove"].contains(typed.lowercased()) { return .clear }
        let found = NaturalDates.extract(from: typed, today: today, calendar: calendar)
        guard found.when.date != nil else { return .unknown }
        return .when(found.when, ignored: found.remainder)
    }
}
