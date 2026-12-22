import XCTest
@testable import PerchKit

/// Fixes after the 0.3.0 user test, on the task views' counts:
/// 1. The List's header said "30 overdue" while its Overdue group said 26, and subtasks nested in an area but not in All.
/// 2. Upcoming said "5 with no date" while the List's No date chip listed 9: four were subtasks of a dated parent.
/// 3. The overdue dot showed beside counts in every view, Done included, and beside a count of 0.
final class TaskPlannedDayTests: XCTestCase {
    private let today = "2026-12-16"

    private func task(_ id: String, area: String = "Work", due: String? = nil, status: TaskStatus = .open,
                      parent: String? = nil, priority: Int = 4) -> PerchTask {
        var task = PerchTask(id: id, path: "\(area)/Tasks/\(id).md", title: id)
        task.due = due
        task.status = status
        task.parent = parent
        task.priority = priority
        return task
    }

    /// The shape found in the user test: a parent dated today with five dated subtasks and four undated
    /// ones, an overdue parent with an overdue subtask and one dated tomorrow, and five undated top-level tasks.
    private var notebook: [PerchTask] {
        var tasks = [task("launch", due: today)]
        tasks += (1...5).map { task("step\($0)", due: today, parent: "launch") }
        tasks += (1...4).map { task("later\($0)", parent: "launch") }
        tasks += [
            task("accept", due: "2026-12-01"),
            task("feedback", due: "2026-12-03", parent: "accept"),
            task("rollout", due: "2026-12-17", parent: "accept"),
            task("late", due: "2026-12-10"),
        ]
        tasks += (1...5).map { task("someday\($0)") }
        tasks += [task("home", area: "Home", due: "2026-12-12"), task("homeSomeday", area: "Home")]
        return tasks
    }

    private var days: TaskViewLists.PlannedDays { .init(notebook) }

    // MARK: Planned days

    func testAnUndatedSubtaskTravelsWithItsDatedParent() {
        let days = self.days
        let later = notebook.first { $0.id == "later1" }!
        XCTAssertEqual(days.day(of: later), today)
        XCTAssertTrue(days.travelsWithParent(later))
        let step = notebook.first { $0.id == "step1" }!
        XCTAssertEqual(days.day(of: step), today, "its own date")
        XCTAssertFalse(days.travelsWithParent(step))
    }

    func testAnUndatedSubtaskOfAnUndatedOrFinishedParentHasNoDate() {
        let tasks = [
            task("idea"), task("ideaStep", parent: "idea"),
            task("shipped", due: "2026-12-01", status: .done), task("leftover", parent: "shipped"),
            task("orphan", parent: "gone"),
        ]
        let days = TaskViewLists.PlannedDays(tasks)
        for id in ["idea", "ideaStep", "leftover", "orphan"] {
            XCTAssertNil(days.day(of: tasks.first { $0.id == id }!), id)
        }
        XCTAssertEqual(TaskViewLists.noDate(tasks, days: days).map(\.id), ["idea", "ideaStep", "leftover", "orphan"])
    }

    func testAGrandchildTravelsThroughAnUndatedParent() {
        let tasks = [task("top", due: "2026-12-20"), task("middle", parent: "top"), task("bottom", parent: "middle")]
        let days = TaskViewLists.PlannedDays(tasks)
        XCTAssertEqual(days.day(of: tasks[2]), "2026-12-20")
    }

    func testAParentLoopEndsWithNoDate() {
        let tasks = [task("a", parent: "b"), task("b", parent: "a")]
        let days = TaskViewLists.PlannedDays(tasks)
        XCTAssertNil(days.day(of: tasks[0]))
        XCTAssertNil(days.day(of: tasks[1]))
    }

    // MARK: 2. One rule for "no date"

    func testUpcomingAndTheListsNoDateChipListTheSameTasks() {
        let days = self.days
        let upcoming = TaskViewLists.noDate(notebook, days: days).map(\.id).sorted()
        let chip = notebook.filter { TaskViewLists.contains($0, view: .list, today: today, listFilter: .init(noDate: true), days: days) }.map(\.id).sorted()
        XCTAssertEqual(upcoming, ["homeSomeday", "someday1", "someday2", "someday3", "someday4", "someday5"])
        XCTAssertEqual(chip, upcoming, "before, the chip also listed the four undated subtasks of the parent dated today")
        let inUpcoming = notebook.filter { TaskViewLists.contains($0, view: .upcoming, today: today, days: days) }.map(\.id)
        XCTAssertFalse(inUpcoming.contains("later1"))
    }

    func testTodayListsTheSubtasksThatTravelWithAParentDueToday() {
        let listed = notebook.filter { TaskViewLists.contains($0, view: .today, today: today, days: days) }.map(\.id)
        XCTAssertTrue(listed.contains("later1"), "it sits under its parent in Today")
        XCTAssertFalse(listed.contains("someday1"))
    }

    // MARK: 3. The dot follows what the view lists

    func testTheDotOnlyShowsForAnOverdueTaskTheViewLists() {
        for view in [TaskViewKind.done, .upcoming] {
            let counts = TaskViewLists.counts(notebook, view: view, today: today)
            XCTAssertEqual(counts.all.overdue, 0, "\(view)")
            XCTAssertEqual(counts.byArea["Work"]?.overdue ?? 0, 0, "\(view)")
        }
        let chip = TaskViewLists.counts(notebook, view: .list, today: today, listFilter: .init(noDate: true))
        XCTAssertEqual(chip.all.overdue, 0, "the No date chip lists nothing overdue")
        XCTAssertEqual(chip.byArea["Home"]?.listed, 1)
        XCTAssertEqual(chip.byArea["Home"]?.overdue ?? 0, 0)

        let todayCounts = TaskViewLists.counts(notebook, view: .today, today: today)
        XCTAssertEqual(todayCounts.byArea["Work"]?.overdue, 3, "accept, feedback and late")
        XCTAssertEqual(todayCounts.byArea["Home"]?.overdue, 1)
    }

    func testNoDotBesideACountOfZero() {
        let tasks = [task("late", due: "2026-12-01"), task("someday", area: "Home")]
        for view in TaskViewKind.allCases {
            for filter in [TaskViewLists.ListFilter(), .init(noDate: true), .init(noLabels: true)] {
                let counts = TaskViewLists.counts(tasks, view: view, today: today, listFilter: filter)
                for count in [counts.all] + Array(counts.byArea.values) {
                    XCTAssertLessThanOrEqual(count.overdue, count.listed, "\(view) \(filter)")
                    if count.listed == 0 { XCTAssertEqual(count.overdue, 0, "\(view) \(filter)") }
                }
            }
        }
    }

    // MARK: 1. Nesting, and the header and the group from one rule

    func testASubtaskNestsUnderItsParentOnlyInTheSameGroup() {
        let list = TaskViewLists.listSections(notebook.filter(\.isOpen), grouping: .due, sort: .due, today: today, days: days)
        let overdue = list.sections.first { $0.group.kind == .overdue }!
        let accept = overdue.nodes.first { $0.id == "accept" }!
        XCTAssertEqual(accept.children.map(\.id), ["feedback"], "rollout is due tomorrow, so it waits in Tomorrow on its own")
        let tomorrow = list.sections.first { $0.group.kind == .tomorrow }!
        XCTAssertEqual(tomorrow.nodes.map(\.id), ["rollout"])
        let todayGroup = list.sections.first { $0.group.kind == .today }!
        XCTAssertEqual(todayGroup.nodes.map(\.id), ["launch"])
        XCTAssertEqual(todayGroup.nodes[0].children.count, 9, "the dated and the undated subtasks")
        XCTAssertNil(list.sections.first { $0.group.kind == .noDate }?.group.tasks.first { $0.parent == "launch" })
    }

    func testTheHeadersOverdueIsTheOverdueGroupsCount() {
        for area in [nil, "Work"] as [String?] {
            let open = TaskScope.filter(notebook, area: area).filter(\.isOpen)
            let list = TaskViewLists.listSections(open, grouping: .due, sort: .due, today: today, days: days)
            let group = list.sections.first { $0.group.kind == .overdue }!
            XCTAssertEqual(list.overdue, group.count, area ?? "All")
            XCTAssertEqual(group.count, group.nodes.reduce(0) { $0 + $1.count }, "every task in the group is drawn once")
            XCTAssertEqual(list.open, list.sections.reduce(0) { $0 + $1.count })
        }
    }

    func testAllAndAnAreaNestTheSameWay() {
        let days = self.days
        func shape(_ area: String?) -> [String: [String]] {
            let open = TaskScope.filter(notebook, area: area).filter(\.isOpen)
            var shape: [String: [String]] = [:]
            for section in TaskViewLists.listSections(open, grouping: .due, sort: .due, today: today, days: days).sections {
                for node in section.nodes where node.task.area == "Work" { shape[node.id] = node.children.map(\.id) }
            }
            return shape
        }
        XCTAssertEqual(shape(nil), shape("Work"))
        XCTAssertEqual(shape(nil)["launch"]?.count, 9)
    }

    func testNestingKeepsEveryTaskOnceInTheGroupsOrder() {
        let tasks = [task("b", parent: "a"), task("a"), task("c", parent: "x"), task("d", parent: "b"), task("e", parent: "f"), task("f", parent: "e")]
        let nodes = TaskViewLists.nest(tasks)
        XCTAssertEqual(nodes.map(\.id), ["a", "c", "e"], "a parent that isn't in the list leaves its subtask on its own; a loop is broken")
        XCTAssertEqual(nodes[0].children.map(\.id), ["b"])
        XCTAssertEqual(nodes[0].children[0].children.map(\.id), ["d"])
        XCTAssertEqual(nodes.reduce(0) { $0 + $1.count }, tasks.count)
    }
}
