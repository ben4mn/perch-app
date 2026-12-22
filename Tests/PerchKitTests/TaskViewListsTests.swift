import XCTest
@testable import PerchKit

/// What each task view lists, and the counts beside each scope that must agree with it.
final class TaskViewListsTests: XCTestCase {
    private let today = "2026-12-16"

    private func task(_ id: String, area: String = "Personal", due: String? = nil, status: TaskStatus = .open,
                      parent: String? = nil, owner: String? = nil, labels: [String] = [], proposed: Bool = false) -> PerchTask {
        var task = PerchTask(id: id, path: "\(area)/Tasks/\(id).md", title: id)
        task.due = due
        task.status = status
        task.parent = parent
        task.owner = owner
        task.labels = labels
        if proposed { task.proposedDoneBy = "claude" }
        return task
    }

    /// The tasks from the report: "Personal shows 7, but some personal tasks are missing" from Today.
    private var personal: [PerchTask] {
        [
            task("late", due: "2026-12-10"),
            task("today", due: today),
            task("timed", due: today + "T09:00"),
            task("future", due: "2026-12-20"),
            task("undated"),
            task("subtask", due: today, parent: "late"),
            task("undatedSubtask", parent: "late"),
            task("agent", due: "2026-12-01", owner: "claude"),
            task("finished", due: today, status: .done),
        ]
    }

    /// Built from every task, as the model builds it: an undated subtask travels with its dated parent.
    private func days(_ tasks: [PerchTask]) -> TaskViewLists.PlannedDays { .init(tasks) }

    // MARK: The cause, confirmed

    func testTheOldCountIsEveryOpenTaskWhileTodayShowsOnlyDueTodayOrEarlier() {
        let old = TaskScope.counts(personal, today: today).byArea["Personal"]?.open
        let todayList = personal.filter { TaskViewLists.contains($0, view: .today, today: today, days: days(personal)) }
        XCTAssertEqual(old, 8, "subtasks, undated and future tasks, and other owners' tasks all raise the old number")
        XCTAssertEqual(todayList.map(\.id), ["late", "today", "timed", "subtask", "undatedSubtask", "agent"])
        XCTAssertNotEqual(old, todayList.count)
    }

    // MARK: Each view's list

    func testTodayListsOpenTasksDueTodayOrEarlierWhateverTheirOwnerOrParent() {
        let listed = personal.filter { TaskViewLists.contains($0, view: .today, today: today, days: days(personal)) }.map(\.id)
        XCTAssertEqual(listed, ["late", "today", "timed", "subtask", "undatedSubtask", "agent"],
                       "a time after the date still counts as that day; an undated subtask travels with its late parent")
        XCTAssertFalse(TaskViewLists.contains(task("garbled", due: "soon"), view: .today, today: today, days: .ownDates), "a date that can't be read is no date")
    }

    func testUpcomingListsFutureTasksThenOpenTopLevelTasksWithNoDate() {
        let listed = personal.filter { TaskViewLists.contains($0, view: .upcoming, today: today, days: days(personal)) }.map(\.id)
        XCTAssertEqual(listed, ["future", "undated"])
        XCTAssertEqual(TaskViewLists.noDate(personal, days: days(personal)).map(\.id), ["undated"], "an undated subtask stays with its dated parent")
        XCTAssertEqual(TaskViewLists.noDate([task("garbled", due: "soon")], days: .ownDates).map(\.id), ["garbled"], "a date that can't be read waits there too")
    }

    func testListListsEveryOpenTaskAndItsChipsNarrowIt() {
        let tasks = personal + [task("labelled", labels: ["home"]), task("sectioned", labels: ["section/Errands"])]
        func listed(_ filter: TaskViewLists.ListFilter) -> [String] {
            tasks.filter { TaskViewLists.contains($0, view: .list, today: today, listFilter: filter, days: days(tasks)) }.map(\.id)
        }
        XCTAssertEqual(listed(.init()).count, 10)
        XCTAssertEqual(listed(.init(noDate: true)), ["undated", "labelled", "sectioned"], "the undated subtask travels with its dated parent")
        XCTAssertEqual(listed(.init(noLabels: true)).count, 9, "a Todoist section isn't a label the rows show, so it doesn't count")
        XCTAssertEqual(listed(.init(noDate: true, noLabels: true)), ["undated", "sectioned"])
    }

    func testCalendarAndBoardListDatedTasksAndTopLevelOnesWithNoDate() {
        for view in [TaskViewKind.calendar, .board] {
            let listed = personal.filter { TaskViewLists.contains($0, view: view, today: today, days: days(personal)) }.map(\.id)
            XCTAssertEqual(listed, ["late", "today", "timed", "future", "undated", "subtask", "agent"], "\(view)")
        }
    }

    func testReadyAndDoneListTheirOwn() {
        let tasks = personal + [task("proposed", proposed: true), task("dropped", status: .cancelled)]
        XCTAssertEqual(tasks.filter { TaskViewLists.contains($0, view: .ready, today: today, days: days(tasks)) }.map(\.id), ["proposed"])
        XCTAssertEqual(tasks.filter { TaskViewLists.contains($0, view: .done, today: today, days: days(tasks)) }.map(\.id), ["finished", "dropped"])
    }

    // MARK: Counts

    func testEveryCountIsTheLengthOfTheListItOpens() {
        let tasks = personal + [
            task("w1", area: "✈️ Work", due: "2026-12-15"),
            task("w2", area: "✈️ Work", due: "2026-12-30"),
            task("w3", area: "✈️ Work", status: .done),
            task("nested", area: "Personal/Projects", due: today),
        ]
        let filters = [TaskViewLists.ListFilter(), .init(noDate: true), .init(noLabels: true)]
        for view in TaskViewKind.allCases {
            for filter in filters {
                let counts = TaskViewLists.counts(tasks, view: view, today: today, listFilter: filter)
                for area in [nil, "Personal", "✈️ Work"] as [String?] {
                    let list = TaskScope.filter(tasks, area: area).filter { TaskViewLists.contains($0, view: view, today: today, listFilter: filter, days: days(tasks)) }
                    let count = area.map { counts.byArea[$0]?.listed ?? 0 } ?? counts.all.listed
                    XCTAssertEqual(count, list.count, "\(view) \(area ?? "All") \(filter)")
                }
                XCTAssertNil(counts.byArea["Personal/Projects"], "a nested Tasks folder counts under its top-level area")
            }
        }
        XCTAssertEqual(TaskViewLists.counts(tasks, view: .today, today: today).byArea["Personal"]?.listed, 7)
    }

    func testTheDotFollowsWhatTheViewLists() {
        let upcoming = TaskViewLists.counts(personal, view: .upcoming, today: today)
        XCTAssertEqual(upcoming.byArea["Personal"]?.overdue, 0, "Upcoming lists nothing overdue, so no dot (before the user test, 2)")
        XCTAssertEqual(upcoming.all.overdue, 0)
        let todayCounts = TaskViewLists.counts(personal, view: .today, today: today)
        XCTAssertEqual(todayCounts.byArea["Personal"]?.overdue, 3, "late, agent, and the undated subtask that travels with late")
    }

    func testSpokenNamesTheView() {
        XCTAssertEqual(TaskViewLists.spoken(name: "Personal", count: .init(listed: 5, overdue: 2), view: .today), "Personal, 5 in Today, 2 overdue")
        XCTAssertEqual(TaskViewLists.spoken(name: "Personal", count: .init(listed: 1), view: .done), "Personal, 1 in Done")
        XCTAssertEqual(TaskViewLists.spoken(name: "Home", count: .init(), view: .list), "Home, nothing in List")
    }

    func testChipsAreSavedOnTheDevice() throws {
        let suite = "perch-chips-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(TaskViewLists.ListFilter.load(from: defaults), .init())
        TaskViewLists.ListFilter(noDate: true, noLabels: false).save(to: defaults)
        XCTAssertEqual(TaskViewLists.ListFilter.load(from: defaults), .init(noDate: true))
        XCTAssertTrue(TaskViewLists.ListFilter(noLabels: true).isOn)
        XCTAssertFalse(TaskViewLists.ListFilter().isOn)
    }

    // MARK: Nested Tasks folders

    func testANestedTasksFolderBelongsToItsTopLevelArea() {
        let nested = PerchTask(id: "t1", path: "Personal/Projects/Tasks/Paint the fence t1.md", title: "Paint the fence")
        XCTAssertEqual(nested.area, "Personal")
        XCTAssertEqual(nested.folderArea, "Personal/Projects", "where its own Tasks folder is, for new subtasks")
        let plain = PerchTask(id: "t2", path: "✈️ Work/Tasks/x t2.md", title: "x")
        XCTAssertEqual(plain.area, "✈️ Work")
        XCTAssertEqual(plain.folderArea, "✈️ Work")
        let root = PerchTask(id: "t3", path: "Tasks/x t3.md", title: "x")
        XCTAssertEqual(root.area, "Tasks", "a Tasks folder at the top is its own area, as before")

        XCTAssertEqual(TaskScope.filter([nested], area: "Personal").count, 1)
        XCTAssertEqual(TaskScope.counts([nested], today: today).byArea.keys.sorted(), ["Personal"])
        XCTAssertEqual(AreaList.discovered(topLevelFolders: ["Personal"], taskAreas: [nested.area], standard: ["Personal"]), ["Personal"],
                       "no area called Personal/Projects appears")
    }
}
