import Foundation
import PerchKit

/// What the task views list, and the numbers beside each scope, from one rule (`TaskViewLists`).
extension AppModel {
    /// The day each task is planned for, from every task, so a subtask finds its parent in another area.
    public var plannedDays: TaskViewLists.PlannedDays { TaskViewLists.PlannedDays(tasks) }

    /// The tasks `view` lists for `area` (nil is every area), before anything typed into its filter.
    public func listedTasks(_ view: TaskViewKind, area: String?, days: TaskViewLists.PlannedDays? = nil) -> [PerchTask] {
        let today = self.today
        let chips = listChips
        let days = days ?? plannedDays
        return TaskScope.filter(tasks, area: area).filter {
            TaskViewLists.contains($0, view: view, today: today, listFilter: chips, days: days)
        }
    }

    /// The tasks `view` lists in the scope showing.
    public func listedTasks(_ view: TaskViewKind, days: TaskViewLists.PlannedDays? = nil) -> [PerchTask] {
        listedTasks(view, area: taskScope, days: days)
    }

    /// The numbers beside All and beside each area for `view`: the length of the list that view shows for
    /// each, and how many of those are overdue (the dot).
    public func scopeCounts(view: TaskViewKind) -> (all: TaskViewLists.Count, byArea: [String: TaskViewLists.Count]) {
        TaskViewLists.counts(tasks, view: view, today: today, listFilter: listChips)
    }

    /// The count for the scope showing: All's, or the area's.
    public func scopeCount(view: TaskViewKind) -> TaskViewLists.Count {
        let counts = scopeCounts(view: view)
        return taskScope.map { counts.byArea[$0] ?? .init() } ?? counts.all
    }
}
