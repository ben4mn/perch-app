import Foundation

/// The Done view: finished tasks, newest first, gathered under the time they were finished.
///
/// A finished task is one that is done or cancelled (dropped, in the app's words). Its `completed` date
/// says when; a file that doesn't say (an old import, a hand edit) is still listed, last, under "Date not
/// recorded".
public enum TaskDone {
    public struct Group: Identifiable, Equatable, Sendable {
        public enum Kind: Hashable, Sendable {
            case today, yesterday
            /// The days of this calendar week before yesterday.
            case earlierThisWeek
            /// The calendar week before this one, except yesterday.
            case lastWeek
            /// A calendar month, as `yyyy-MM`: anything older than last week.
            case month(String)
            /// Finished, but the file doesn't say when.
            case undated

            /// The heading. A month is named by the view, which knows how to write one.
            public var title: String {
                switch self {
                case .today: return "Today"
                case .yesterday: return "Yesterday"
                case .earlierThisWeek: return "Earlier this week"
                case .lastWeek: return "Last week"
                case let .month(month): return month
                case .undated: return "Date not recorded"
                }
            }
        }

        public var kind: Kind
        public var tasks: [PerchTask]

        public init(kind: Kind, tasks: [PerchTask]) {
            self.kind = kind
            self.tasks = tasks
        }

        public var id: String {
            switch kind {
            case .today: return "today"
            case .yesterday: return "yesterday"
            case .earlierThisWeek: return "earlierThisWeek"
            case .lastWeek: return "lastWeek"
            case let .month(month): return "month:" + month
            case .undated: return "undated"
            }
        }
    }

    /// Done or cancelled. Cancelled tasks are listed too, and marked "Dropped": they closed without being done.
    public static func isFinished(_ task: PerchTask) -> Bool { task.status != .open }

    /// The day a task was finished, or nil when its file doesn't say or the date can't be read.
    public static func day(_ task: PerchTask) -> String? { TaskCalendar.dayKey(task.completed) }

    /// Newest first, by day; a date that can't be read sorts last, with the tasks that have none. Within a
    /// day `completed` is compared whole, so a time written after the date orders the day's tasks and a
    /// task without one follows those with one. Ties go by title.
    public static func sorted(_ tasks: [PerchTask]) -> [PerchTask] {
        tasks.sorted { a, b in
            let (dayA, dayB) = (day(a) ?? "", day(b) ?? "")
            if dayA != dayB { return dayA > dayB }
            let (x, y) = (a.completed ?? "", b.completed ?? "")
            if x != y { return x > y }
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }

    /// The finished tasks among `tasks`, newest first, under their headings, with empty headings left out.
    /// A date after today (another device's clock, a time zone ahead) counts as today.
    public static func groups(_ tasks: [PerchTask], today: String, calendar: Calendar = .current) -> [Group] {
        let yesterday = DayMath.adding(days: -1, to: today, calendar: calendar) ?? today
        let thisWeek = TaskCalendar.week(containing: today, calendar: calendar)
        let weekStart = thisWeek.first ?? today
        let lastWeekStart = DayMath.adding(days: -7, to: weekStart, calendar: calendar) ?? weekStart

        func kind(of task: PerchTask) -> Group.Kind {
            guard let day = day(task) else { return .undated }
            if day >= today { return .today }
            if day == yesterday { return .yesterday }
            if day >= weekStart { return .earlierThisWeek }
            if day >= lastWeekStart { return .lastWeek }
            return .month(String(day.prefix(7)))
        }

        var groups: [Group] = []
        for task in sorted(tasks.filter(isFinished)) {
            let kind = kind(of: task)
            // The tasks arrive newest day first and undated last, so every heading's tasks arrive
            // together and a heading only ever starts once.
            if groups.last?.kind == kind {
                groups[groups.count - 1].tasks.append(task)
            } else {
                groups.append(Group(kind: kind, tasks: [task]))
            }
        }
        return groups
    }
}
