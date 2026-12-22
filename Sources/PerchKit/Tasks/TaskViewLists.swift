import Foundation

/// Which tasks each task view lists. The views draw these lists, and the number beside each scope
/// (All, then each area) is counted from the same rule, so the two can't disagree.
///
/// Before 0.3.0 the number beside an area was every open task in it: subtasks, undated and future tasks
/// and every owner's, while Today showed only what was due. "Personal shows 7, but some personal tasks
/// are missing" was that difference.
public enum TaskViewLists {
    /// The day each task is planned for: its own date, or, for a subtask with no date, the day of its open
    /// parent (or of the nearest open ancestor with one). Such a subtask travels with its parent: it is
    /// listed and counted where its parent is, and never as "no date". A subtask with no date whose parent
    /// has none either, is finished or isn't there, has no day, and is "no date" like a top-level task.
    ///
    /// After the 0.3.0 user test: Upcoming said "5 with no date" while the List's No date chip listed 9,
    /// because four of them were subtasks of a parent dated today.
    public struct PlannedDays: Sendable {
        /// The days that come from a parent, by task ID. A task's own date is read from the task.
        private var inherited: [String: String] = [:]

        /// Own dates only: nothing travels. For callers that have no other tasks to look at.
        public static let ownDates = PlannedDays()

        private init() {}

        public init(_ tasks: [PerchTask]) {
            var byID: [String: PerchTask] = [:]
            for task in tasks where byID[task.id] == nil { byID[task.id] = task }
            for task in tasks where task.parent != nil && TaskCalendar.dayKey(task.due) == nil {
                var seen: Set<String> = [task.id]
                var current = task
                while let parentID = current.parent, !seen.contains(parentID), let parent = byID[parentID], parent.isOpen {
                    if let day = TaskCalendar.dayKey(parent.due) {
                        inherited[task.id] = day
                        break
                    }
                    seen.insert(parentID)
                    current = parent
                }
            }
        }

        /// The day the task is planned for, or nil when it has none.
        public func day(of task: PerchTask) -> String? {
            TaskCalendar.dayKey(task.due) ?? inherited[task.id]
        }

        /// It has no date of its own and takes its parent's.
        public func travelsWithParent(_ task: PerchTask) -> Bool {
            TaskCalendar.dayKey(task.due) == nil && inherited[task.id] != nil
        }

        /// Open, planned for a day before today. A subtask that travels with an overdue parent is overdue with it.
        public func isOverdue(_ task: PerchTask, today: String) -> Bool {
            guard task.isOpen, let day = day(of: task) else { return false }
            return day < today
        }
    }

    /// The List view's two chips. Kept on each device, never in the notebook.
    public struct ListFilter: Equatable, Sendable {
        /// Only tasks with no date, or a date that can't be read.
        public var noDate: Bool
        /// Only tasks with no labels the rows show (see `visibleLabels`).
        public var noLabels: Bool

        public init(noDate: Bool = false, noLabels: Bool = false) {
            self.noDate = noDate
            self.noLabels = noLabels
        }

        public var isOn: Bool { noDate || noLabels }

        /// Whether the chips keep `task`. No date keeps the tasks Upcoming's No date group lists: a subtask
        /// that travels with a dated parent has a day, so it isn't one.
        public func matches(_ task: PerchTask, days: PlannedDays = .ownDates) -> Bool {
            if noDate, days.day(of: task) != nil { return false }
            if noLabels, !TaskViewLists.visibleLabels(task).isEmpty { return false }
            return true
        }

        public enum Key {
            public static let noDate = "listChipNoDate"
            public static let noLabels = "listChipNoLabels"
            public static let all = [noDate, noLabels]
        }

        public static func load(from defaults: UserDefaults) -> ListFilter {
            ListFilter(noDate: defaults.bool(forKey: Key.noDate), noLabels: defaults.bool(forKey: Key.noLabels))
        }

        public func save(to defaults: UserDefaults) {
            defaults.set(noDate, forKey: Key.noDate)
            defaults.set(noLabels, forKey: Key.noLabels)
        }
    }

    /// The labels a task's rows show. A `section/...` label records the Todoist section a task was
    /// imported from; rows leave it out, so "No labels" does too.
    public static func visibleLabels(_ task: PerchTask) -> [String] {
        task.labels.filter { !$0.hasPrefix("section/") }
    }

    /// Open, planned for today or earlier. A time after the date (`2026-12-16T09:00`) is still that day.
    public static func isInToday(_ task: PerchTask, today: String, days: PlannedDays) -> Bool {
        guard task.isOpen, let day = days.day(of: task) else { return false }
        return day <= today
    }

    /// Open, planned for a day after today.
    public static func isAhead(_ task: PerchTask, today: String, days: PlannedDays) -> Bool {
        guard task.isOpen, let day = days.day(of: task) else { return false }
        return day > today
    }

    /// Open, with no day: no date of its own (or one that can't be read), and no dated parent to travel with.
    public static func isNoDate(_ task: PerchTask, days: PlannedDays) -> Bool {
        task.isOpen && days.day(of: task) == nil
    }

    /// Upcoming's No date group, and the List's No date chip: open tasks with no day (see `PlannedDays`).
    public static func noDate(_ tasks: [PerchTask], days: PlannedDays) -> [PerchTask] {
        tasks.filter { isNoDate($0, days: days) }.sorted(by: TaskCalendar.inPriorityOrder)
    }

    /// The date a task typed into a view's quick add gets when its text names none. Today in Today, so the
    /// task stays where it was typed (before, it was undated, left Today and still raised the count).
    /// The other views add an undated task, as before.
    public static func quickAddDue(in view: TaskViewKind, today: String) -> String? {
        view == .today ? today : nil
    }

    /// Whether `view` lists `task`, before anything typed into the view's filter. `days` is built from every
    /// task, so a subtask can find its parent in another area.
    public static func contains(
        _ task: PerchTask, view: TaskViewKind, today: String, listFilter: ListFilter = .init(), days: PlannedDays
    ) -> Bool {
        switch view {
        case .today:
            return isInToday(task, today: today, days: days)
        case .upcoming:
            return isAhead(task, today: today, days: days) || isNoDate(task, days: days)
        case .list:
            return task.isOpen && listFilter.matches(task, days: days)
        case .calendar, .board:
            // The days hold every dated task; the No date tray or column holds the top-level undated ones.
            return task.isOpen && (task.due != nil || task.parent == nil)
        case .ready:
            return task.isReadyToTick
        case .done:
            return TaskDone.isFinished(task)
        }
    }

    public struct Count: Equatable, Sendable {
        /// How many tasks the view lists for the scope.
        public var listed = 0
        /// How many of those are overdue: the dot beside its name. It follows the list, so Done, Upcoming,
        /// the No date chip and a count of 0 never have one (before the user test fix it counted every
        /// overdue task in the scope, whatever the view).
        public var overdue = 0

        public init(listed: Int = 0, overdue: Int = 0) {
            self.listed = listed
            self.overdue = overdue
        }
    }

    /// The number beside All and beside each area, for `view`, in one pass over every task.
    public static func counts(
        _ tasks: [PerchTask], view: TaskViewKind, today: String, listFilter: ListFilter = .init()
    ) -> (all: Count, byArea: [String: Count]) {
        let days = PlannedDays(tasks)
        var all = Count()
        var byArea: [String: Count] = [:]
        for task in tasks where contains(task, view: view, today: today, listFilter: listFilter, days: days) {
            let late = days.isOverdue(task, today: today)
            var count = byArea[task.area] ?? Count()
            all.listed += 1
            count.listed += 1
            if late {
                all.overdue += 1
                count.overdue += 1
            }
            byArea[task.area] = count
        }
        return (all, byArea)
    }

    // MARK: Trees

    /// A task as a list draws it, with the subtasks drawn under it.
    public struct Node: Identifiable, Equatable, Sendable {
        public var task: PerchTask
        public var children: [Node]
        public var id: String { task.id }
        /// This task and every subtask under it.
        public var count: Int { 1 + children.reduce(0) { $0 + $1.count } }
    }

    /// One group's tasks as trees, in the group's order. A subtask sits under its parent when its parent is
    /// in the same list; otherwise it stands on its own, so nothing vanishes. Every task appears once, so a
    /// group's count is the number of rows it draws. A loop of parents is broken at its first task.
    public static func nest(_ tasks: [PerchTask]) -> [Node] {
        let ids = Set(tasks.map(\.id))
        // By position, so two files that share an ID are still two rows.
        var children: [String: [Int]] = [:]
        var roots: [Int] = []
        for (index, task) in tasks.enumerated() {
            if let parent = task.parent, parent != task.id, ids.contains(parent) {
                children[parent, default: []].append(index)
            } else {
                roots.append(index)
            }
        }
        var placed = Set<Int>()
        func node(_ index: Int) -> Node {
            placed.insert(index)
            var below: [Node] = []
            for child in children[tasks[index].id] ?? [] where !placed.contains(child) { below.append(node(child)) }
            return Node(task: tasks[index], children: below)
        }
        var nodes: [Node] = []
        for index in roots where !placed.contains(index) { nodes.append(node(index)) }
        for index in tasks.indices where !placed.contains(index) { nodes.append(node(index)) }
        return nodes
    }

    /// The List view: its groups as trees, and the numbers in its header, worked out together so the header's
    /// "30 overdue" is the Overdue group's count. After the 0.3.0 user test: an area showed "30 overdue" over
    /// an Overdue group of 26, because the group counted only the tasks at the top of each tree; and All
    /// drew subtasks flat while an area nested them.
    public struct ListSections: Equatable, Sendable {
        public struct Section: Identifiable, Equatable, Sendable {
            public var group: TaskCalendar.Group
            public var nodes: [Node]
            public var id: String { group.id }
            /// Every task drawn in the group, nested ones included.
            public var count: Int { group.tasks.count }
        }

        public var sections: [Section]
        /// Open tasks listed.
        public var open: Int
        /// Open tasks listed whose day has passed: with the List grouped by date, the Overdue group's count.
        public var overdue: Int
    }

    /// The List's sections for `tasks` (what the view lists, after its filters). A subtask is grouped by its
    /// own day and nests under its parent only where they share a group: a subtask due tomorrow under an
    /// overdue parent waits in Tomorrow. One that travels with its parent shares its parent's group.
    public static func listSections(
        _ tasks: [PerchTask], grouping: TaskCalendar.Grouping, sort: TaskCalendar.Sort, today: String, days: PlannedDays,
        includeCompleted: Bool = false, areaOrder: [String] = [], calendar: Calendar = .current
    ) -> ListSections {
        let groups = TaskCalendar.groups(
            tasks, by: grouping, sort: sort, today: today, includeCompleted: includeCompleted, areaOrder: areaOrder,
            days: days, calendar: calendar
        )
        return ListSections(
            sections: groups.map { ListSections.Section(group: $0, nodes: nest($0.tasks)) },
            open: tasks.reduce(0) { $0 + ($1.isOpen ? 1 : 0) },
            overdue: tasks.reduce(0) { $0 + (days.isOverdue($1, today: today) ? 1 : 0) }
        )
    }

    /// "Personal, 5 in Today, 2 overdue", for VoiceOver.
    public static func spoken(name: String, count: Count, view: TaskViewKind) -> String {
        var parts = [name, count.listed == 0 ? "nothing in \(view.title)" : "\(count.listed) in \(view.title)"]
        if count.overdue > 0 { parts.append("\(count.overdue) overdue") }
        return parts.joined(separator: ", ")
    }
}

/// What a task view's filter field matches: `#label` matches labels, anything else the title and details.
public enum TaskTextFilter {
    public static func matches(_ task: PerchTask, query: String) -> Bool {
        let query = jsTrim(query)
        guard !query.isEmpty else { return true }
        if query.hasPrefix("#") {
            let label = query.dropFirst()
            guard !label.isEmpty else { return true }
            return task.labels.contains { $0.localizedCaseInsensitiveContains(label) }
        }
        return task.title.localizedCaseInsensitiveContains(query) || task.details.localizedCaseInsensitiveContains(query)
    }
}
