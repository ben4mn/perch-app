import Foundation

public struct ParsedWhen: Equatable, Sendable {
    public var date: String?
    public var time: String?
    public var recurrence: String?
}

/// Calendar dates are plain `yyyy-MM-dd` strings in the local calendar, as in the files.
public enum DayMath {
    public static func string(from date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    public static func date(from string: String, calendar: Calendar = .current) -> Date? {
        let parts = string.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    public static func adding(days: Int, to string: String, calendar: Calendar = .current) -> String? {
        guard let start = date(from: string, calendar: calendar),
              let result = calendar.date(byAdding: .day, value: days, to: start) else { return nil }
        return self.string(from: result, calendar: calendar)
    }
}

public enum Recurrence {
    private static let weekdays: [(names: [String], number: Int)] = [
        (["sunday", "sun"], 1), (["monday", "mon"], 2), (["tuesday", "tue", "tues"], 3),
        (["wednesday", "wed"], 4), (["thursday", "thu", "thur", "thurs"], 5), (["friday", "fri"], 6), (["saturday", "sat"], 7),
    ]

    static func weekday(named name: String) -> Int? {
        weekdays.first { $0.names.contains(name) }?.number
    }

    /// 1 to 31 from "1st", "22nd", "3rd", "15th" or "15".
    static func ordinalDay(_ word: String) -> Int? {
        guard let match = word.range(of: #"^\d{1,2}(st|nd|rd|th)?$"#, options: .regularExpression), match == word.startIndex..<word.endIndex,
              let day = Int(word.prefix { $0.isNumber }), (1...31).contains(day) else { return nil }
        return day
    }

    /// "1st", "2nd", "3rd", "11th", "22nd", "31st".
    static func ordinal(_ day: Int) -> String {
        let suffix: String
        switch (day % 10, day % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(day)\(suffix)"
    }

    /// That day of the month `date` is in, or the month's last day when the month is shorter.
    static func clamped(day: Int, inMonthOf date: Date, calendar: Calendar) -> String? {
        let parts = calendar.dateComponents([.year, .month], from: date)
        guard let year = parts.year, let month = parts.month,
              let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let length = calendar.range(of: .day, in: .month, for: first)?.count else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, min(day, length))
    }

    public static func isSupported(_ rule: String) -> Bool {
        next(rule: rule, after: "2026-01-01", calendar: Calendar(identifier: .gregorian)) != nil
    }

    /// The next due date for a rule. Returns nil for a rule Perch doesn't understand,
    /// so the app can ask instead of guessing.
    public static func next(rule: String, after due: String, calendar: Calendar = .current) -> String? {
        var words = rule.lowercased().replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
        if words.first == "every" || words.first == "every!" { words.removeFirst() } else { return nil }
        if words.first == "other" { words[0] = "2" }
        guard let start = DayMath.date(from: due, calendar: calendar) else { return nil }

        func advanced(_ component: Calendar.Component, _ count: Int) -> String? {
            calendar.date(byAdding: component, value: count, to: start).map { DayMath.string(from: $0, calendar: calendar) }
        }

        if words == ["weekday"] || words == ["workday"] || words == ["weekdays"] {
            var candidate = start
            repeat {
                candidate = calendar.date(byAdding: .day, value: 1, to: candidate)!
            } while [1, 7].contains(calendar.component(.weekday, from: candidate))
            return DayMath.string(from: candidate, calendar: calendar)
        }

        let names = words.filter { $0 != "and" }
        if !names.isEmpty, names.allSatisfy({ weekday(named: $0) != nil }) {
            let targets = Set(names.compactMap(weekday(named:)))
            var candidate = start
            for _ in 0..<7 {
                candidate = calendar.date(byAdding: .day, value: 1, to: candidate)!
                if targets.contains(calendar.component(.weekday, from: candidate)) {
                    return DayMath.string(from: candidate, calendar: calendar)
                }
            }
            return nil
        }

        // "every month on the 31st": the day stays the 31st, or the month's last day when it is shorter, so
        // February's 28th doesn't carry on into March. Plain "every month" from the 31st would.
        var monthDay: Int?
        if let on = words.firstIndex(of: "on") {
            var rest = Array(words[(on + 1)...])
            if rest.first == "the" { rest.removeFirst() }
            guard rest.count == 1, let day = ordinalDay(rest[0]) else { return nil }
            monthDay = day
            words = Array(words[..<on])
        }

        var count = 1
        var unitWords = words
        if let first = unitWords.first, let number = Int(first) {
            count = number
            unitWords.removeFirst()
        }
        guard unitWords.count == 1, count > 0 else { return nil }
        if let monthDay {
            guard ["month", "months"].contains(unitWords[0]) else { return nil }
            let parts = calendar.dateComponents([.year, .month], from: start)
            guard let first = calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: 1)),
                  let moved = calendar.date(byAdding: .month, value: count, to: first) else { return nil }
            return Recurrence.clamped(day: monthDay, inMonthOf: moved, calendar: calendar)
        }
        switch unitWords[0] {
        case "day", "days": return advanced(.day, count)
        case "week", "weeks": return advanced(.day, count * 7)
        case "month", "months": return advanced(.month, count)
        case "year", "years": return advanced(.year, count)
        default: return nil
        }
    }
}

public enum NaturalDates {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    /// Month names, whole or short, for "20 dec": a word that only starts like a month ("marathon") is not one.
    private static let monthWords = "jan|january|feb|february|mar|march|apr|april|may|jun|june|jul|july|aug|august|sep|sept|september|oct|october|nov|november|dec|december"

    /// One phrase found in the text: what it set, and where it was.
    public struct Match: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case date, time, repeating }
        public var kind: Kind
        /// Where the phrase is in the text it was found in, in UTF-16 units. It may start with the space before it.
        public var range: NSRange
    }

    /// Finds a date phrase in free text. Returns what it found and the text without it.
    public static func extract(from text: String, today: Date = Date(), calendar: Calendar = .current) -> (when: ParsedWhen, remainder: String) {
        let found = scan(text, today: today, calendar: calendar)
        return (found.when, found.remainder)
    }

    /// Finds a date phrase in free text, and says where each part of it was, so quick add can show it as a
    /// chip and take it back out. A found phrase is blanked out rather than cut, so every range is in the
    /// text as given and the phrases after it still see the words either side.
    public static func scan(_ text: String, today: Date = Date(), calendar: Calendar = .current) -> (when: ParsedWhen, matches: [Match], remainder: String) {
        var when = ParsedWhen()
        var matches: [Match] = []
        let masked = NSMutableString(string: text)
        let todayString = DayMath.string(from: today, calendar: calendar)

        func take(_ kind: Match.Kind, _ pattern: String, _ handler: ([String]) -> Bool) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return }
            let current = masked as String
            guard let match = regex.firstMatch(in: current, range: NSRange(location: 0, length: masked.length)) else { return }
            let groups: [String] = (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: current).map { String(current[$0]) } ?? ""
            }
            guard handler(groups) else { return }
            masked.replaceCharacters(in: match.range, with: String(repeating: " ", count: match.range.length))
            matches.append(Match(kind: kind, range: match.range))
        }

        // "every month on the 1st", "every 2 months on the 15th", "monthly on the 31st". Stored as
        // "every month on the 1st", and due on the next such day (today if it is one), clamped to a short
        // month's last day.
        take(.repeating, #"(?:^|\s)((every!?\s+(?:other\s+|\d+\s+)?months?|monthly)\s+on\s+(?:the\s+)?(\d{1,2}(?:st|nd|rd|th)?))(?=\s|$)"#) { groups in
            guard let day = Recurrence.ordinalDay(groups[3].lowercased()) else { return false }
            let every = groups[2].lowercased() == "monthly"
                ? "every month"
                : groups[2].lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let rule = every + " on the " + Recurrence.ordinal(day)
            guard Recurrence.isSupported(rule) else { return false }
            when.recurrence = rule
            when.date = nextMonthDay(day, today: todayString, calendar: calendar)
            return true
        }
        if when.recurrence == nil {
            take(.repeating, #"(?:^|\s)(every!?\s+(?:other\s+)?(?:\d+\s+)?[a-z]+(?:(?:\s+and\s+|,\s*)[a-z]+)*)(?=\s|$)"#) { groups in
                let rule = groups[1].lowercased()
                guard Recurrence.isSupported(rule) else { return false }
                when.recurrence = rule
                when.date = firstOccurrence(rule: rule, today: todayString, calendar: calendar)
                return true
            }
        }

        take(.time, #"(?:^|\s)(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)(?=\s|$)"#) { groups in
            guard var hour = Int(groups[1]), (1...12).contains(hour) else { return false }
            if groups[3].lowercased() == "pm", hour < 12 { hour += 12 }
            if groups[3].lowercased() == "am", hour == 12 { hour = 0 }
            when.time = String(format: "%02d:%@", hour, groups[2].isEmpty ? "00" : groups[2])
            return true
        }
        take(.time, #"(?:^|\s)at\s+(\d{1,2}):(\d{2})(?=\s|$)"#) { groups in
            guard let hour = Int(groups[1]), hour < 24 else { return false }
            when.time = String(format: "%02d:%@", hour, groups[2])
            return true
        }
        if when.time == nil {
            take(.time, #"(?:^|\s)(?:at\s+)?noon(?=\s|$)"#) { _ in
                when.time = "12:00"
                return true
            }
        }

        if when.date == nil {
            take(.date, #"(?:^|\s)(\d{4}-\d{2}-\d{2})(?=\s|$)"#) { groups in
                when.date = groups[1]
                return true
            }
        }
        if when.date == nil {
            take(.date, #"(?:^|\s)(today|tonight|tod)(?=\s|$)"#) { _ in
                when.date = todayString
                return true
            }
        }
        if when.date == nil {
            take(.date, #"(?:^|\s)(tomorrow|tmrw|tom)(?=\s|$)"#) { _ in
                when.date = DayMath.adding(days: 1, to: todayString, calendar: calendar)
                return true
            }
        }
        if when.date == nil {
            // "in 3 days", "in 2 weeks", "in a month", "in 1 year".
            take(.date, #"(?:^|\s)in\s+(\d+|a|an|one)\s+(day|days|week|weeks|month|months|year|years)(?=\s|$)"#) { groups in
                guard let count = Int(groups[1]) ?? (["a", "an", "one"].contains(groups[1].lowercased()) ? 1 : nil),
                      let start = DayMath.date(from: todayString, calendar: calendar) else { return false }
                let unit = groups[2].lowercased()
                let component: Calendar.Component = unit.hasPrefix("month") ? .month : unit.hasPrefix("year") ? .year : .day
                let value = unit.hasPrefix("week") ? count * 7 : count
                guard let moved = calendar.date(byAdding: component, value: value, to: start) else { return false }
                when.date = DayMath.string(from: moved, calendar: calendar)
                return true
            }
        }
        if when.date == nil {
            take(.date, #"(?:^|\s)next\s+week(?=\s|$)"#) { _ in
                when.date = DayMath.adding(days: 7, to: todayString, calendar: calendar)
                return true
            }
        }
        if when.date == nil {
            // The weekend is the coming Saturday, or today while it is the weekend.
            take(.date, #"(?:^|\s)(?:this\s+)?weekend(?=\s|$)"#) { _ in
                let weekday = calendar.component(.weekday, from: today)
                let offset = weekday == 7 || weekday == 1 ? 0 : 7 - weekday
                when.date = DayMath.adding(days: offset, to: todayString, calendar: calendar)
                return true
            }
        }
        if when.date == nil {
            take(.date, #"(?:^|\s)((?:next|on|this)\s+)?(sunday|sun|monday|mon|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat)(?=\s|$)"#) { groups in
                guard let target = Recurrence.weekday(named: groups[2].lowercased()) else { return false }
                let current = calendar.component(.weekday, from: today)
                var offset = (target - current + 7) % 7
                if offset == 0 { offset = 7 }
                if groups[1].lowercased().hasPrefix("next"), offset < 7, target > current { offset += 7 }
                when.date = DayMath.adding(days: offset, to: todayString, calendar: calendar)
                return true
            }
        }
        if when.date == nil {
            take(.date, #"(?:^|\s)(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?(?=\s|$)"#) { groups in
                guard let month = months.firstIndex(of: String(groups[1].lowercased().prefix(3))), let day = Int(groups[2]) else { return false }
                when.date = monthDay(month: month + 1, day: day, year: Int(groups[3]), today: todayString, calendar: calendar)
                return true
            }
        }
        if when.date == nil {
            // "20 dec", "20th December", "1 march 2027": the day first, as in Ireland and the UK.
            take(.date, #"(?:^|\s)(\d{1,2})(?:st|nd|rd|th)?\s+("# + monthWords + #")\.?(?:,?\s+(\d{4}))?(?=\s|$)"#) { groups in
                guard let month = months.firstIndex(of: String(groups[2].lowercased().prefix(3))), let day = Int(groups[1]) else { return false }
                when.date = monthDay(month: month + 1, day: day, year: Int(groups[3]), today: todayString, calendar: calendar)
                return true
            }
        }
        if when.time != nil, when.date == nil { when.date = todayString }

        // The text without the phrases found: every blanked character goes, then the spaces settle as before.
        var remainder = ""
        let source = text as NSString
        var cursor = 0
        for match in matches.sorted(by: { $0.range.location < $1.range.location }) {
            if match.range.location > cursor {
                remainder += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            cursor = max(cursor, match.range.location + match.range.length)
        }
        if cursor < source.length { remainder += source.substring(from: cursor) }
        return (when, matches, jsTrim(remainder.replacingOccurrences(of: "  ", with: " ")))
    }

    /// A month and day, in the year given, or else this year, or next year once this year's has passed.
    private static func monthDay(month: Int, day: Int, year: Int?, today: String, calendar: Calendar) -> String {
        var chosen = year ?? Int(today.prefix(4)) ?? calendar.component(.year, from: Date())
        var candidate = String(format: "%04d-%02d-%02d", chosen, month, day)
        if year == nil, candidate < today {
            chosen += 1
            candidate = String(format: "%04d-%02d-%02d", chosen, month, day)
        }
        return candidate
    }

    /// The next `day` of a month from today, today included, or the month's last day when it is shorter.
    private static func nextMonthDay(_ day: Int, today: String, calendar: Calendar) -> String? {
        guard let start = DayMath.date(from: today, calendar: calendar),
              let thisMonth = Recurrence.clamped(day: day, inMonthOf: start, calendar: calendar) else { return nil }
        if thisMonth >= today { return thisMonth }
        guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: DayMath.date(from: String(today.prefix(8)) + "01", calendar: calendar) ?? start) else { return nil }
        return Recurrence.clamped(day: day, inMonthOf: nextMonth, calendar: calendar)
    }

    private static func firstOccurrence(rule: String, today: String, calendar: Calendar) -> String? {
        let words = rule.split(separator: " ").dropFirst().map(String.init)
        if words.allSatisfy({ Recurrence.weekday(named: $0.replacingOccurrences(of: ",", with: "")) != nil || $0 == "and" }) {
            // Weekday rules start on the next matching day, or today if it matches.
            if let yesterday = DayMath.adding(days: -1, to: today, calendar: calendar) {
                return Recurrence.next(rule: rule, after: yesterday, calendar: calendar)
            }
        }
        return today
    }
}

/// The result of parsing a quick-add line like `Call the vet tomorrow 5pm #Personal !p2 @claude`.
public struct QuickAdd: Equatable, Sendable {
    public var title: String
    public var area: String?
    public var labels: [String] = []
    public var owner: String?
    public var priority: Int?
    public var due: String?
    public var time: String?
    public var recurrence: String?

    /// The words are read first (`!p2`, `#Area` or `#label`, `@owner`), then a date phrase in what is left.
    /// `analyze` does the work, and also says where each thing found was (see `QuickAddTokens.swift`).
    public static func parse(_ text: String, areas: [String] = [], today: Date = Date(), calendar: Calendar = .current) -> QuickAdd {
        analyze(text, areas: areas, today: today, calendar: calendar).parsed
    }

    /// `✈️ Work` matches `#Work`.
    public static func simplifiedArea(_ area: String) -> String {
        jsTrim(String(String.UnicodeScalarView(area.unicodeScalars.filter {
            $0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == " " || $0 == "-" || $0 == "_"
        })))
    }
}
