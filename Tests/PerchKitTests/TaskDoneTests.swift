import XCTest
@testable import PerchKit

/// The Done view: what it lists, in what order, and under which headings.
final class TaskDoneTests: XCTestCase {
    /// Monday is the first day of the week, as in Ireland and the UK.
    private func calendar(firstWeekday: Int = 2) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func task(_ title: String, completed: String?, status: TaskStatus = .done, area: String = "Personal",
                      labels: [String] = [], details: String = "") -> PerchTask {
        var task = PerchTask(id: "t-" + title, path: "\(area)/Tasks/\(title).md", title: title)
        task.status = status
        task.completed = completed
        task.labels = labels
        task.details = details
        return task
    }

    func testDoneIsATaskViewOfferedEverywhere() {
        XCTAssertEqual(TaskViewKind.done.title, "Done")
        XCTAssertEqual(TaskViewKind.done.symbol, "checkmark.circle")
        XCTAssertEqual(TaskViewKind(rawValue: "done"), .done)
        XCTAssertTrue(TaskViewKind.offered(wide: false, ready: false).contains(.done), "the iPhone shows it too")
        XCTAssertTrue(TaskViewKind.offered(wide: true, ready: true).contains(.done))
        XCTAssertEqual(TaskViewKind.done.effective(wide: false), .done)
    }

    func testOnlyFinishedTasksAreListedNewestFirst() {
        let tasks = [
            task("Open", completed: nil, status: .open),
            task("Old", completed: "2026-12-01"),
            task("New", completed: "2026-12-16"),
            task("Dropped", completed: "2026-12-10", status: .cancelled),
            task("Middle", completed: "2026-12-14"),
        ]
        XCTAssertEqual(TaskDone.sorted(tasks.filter(TaskDone.isFinished)).map(\.title), ["New", "Middle", "Dropped", "Old"])
        XCTAssertFalse(TaskDone.isFinished(tasks[0]))
        XCTAssertTrue(TaskDone.isFinished(tasks[3]), "cancelled tasks show too, marked as cancelled")
    }

    func testGroupsRunTodayYesterdayThisWeekLastWeekThenMonths() {
        // Wednesday 16 December 2026. The week began on Monday 14.
        let tasks = [
            task("Today", completed: "2026-12-16"),
            task("Yesterday", completed: "2026-12-15"),
            task("Monday", completed: "2026-12-14"),
            task("Last Sunday", completed: "2026-12-13"),
            task("Last Monday", completed: "2026-12-07"),
            task("Early December", completed: "2026-12-02"),
            task("November", completed: "2026-11-20"),
            task("Last year", completed: "2025-12-31"),
            task("Unknown", completed: nil),
            task("Garbled", completed: "soon"),
        ]
        let groups = TaskDone.groups(tasks, today: "2026-12-16", calendar: calendar())
        XCTAssertEqual(groups.map(\.kind), [.today, .yesterday, .earlierThisWeek, .lastWeek, .month("2026-12"), .month("2026-11"), .month("2025-12"), .undated])
        XCTAssertEqual(groups.map { $0.tasks.map(\.title) }, [
            ["Today"], ["Yesterday"], ["Monday"], ["Last Sunday", "Last Monday"], ["Early December"], ["November"], ["Last year"],
            ["Garbled", "Unknown"],
        ])
    }

    func testOnTheWeeksFirstDayYesterdayIsLastWeekAndNothingIsEarlierThisWeek() {
        // Monday 14 December: yesterday was Sunday, the last day of the week before.
        let tasks = [
            task("Sunday", completed: "2026-12-13"),
            task("Saturday", completed: "2026-12-12"),
        ]
        let groups = TaskDone.groups(tasks, today: "2026-12-14", calendar: calendar())
        XCTAssertEqual(groups.map(\.kind), [.yesterday, .lastWeek])
        XCTAssertEqual(groups.last?.tasks.map(\.title), ["Saturday"])
    }

    func testTheWeekFollowsTheCalendarsFirstWeekday() {
        // With Sunday first, Sunday 13 December is this week, so it is "earlier this week" on Wednesday.
        let groups = TaskDone.groups([task("Sunday", completed: "2026-12-13")], today: "2026-12-16", calendar: calendar(firstWeekday: 1))
        XCTAssertEqual(groups.map(\.kind), [.earlierThisWeek])
    }

    func testADateAfterTodayCountsAsToday() {
        // Another device's clock, or a time zone ahead, can write tomorrow's date.
        let groups = TaskDone.groups([task("Ahead", completed: "2026-12-17")], today: "2026-12-16", calendar: calendar())
        XCTAssertEqual(groups.map(\.kind), [.today])
    }

    func testATimeAfterTheDateStillGroupsByDayAndSortsByTime() {
        let tasks = [
            task("Morning", completed: "2026-12-16T09:00"),
            task("Evening", completed: "2026-12-16T18:30"),
            task("Plain", completed: "2026-12-16"),
        ]
        let groups = TaskDone.groups(tasks, today: "2026-12-16", calendar: calendar())
        XCTAssertEqual(groups.map(\.kind), [.today])
        XCTAssertEqual(groups.first?.tasks.map(\.title), ["Evening", "Morning", "Plain"])
    }

    func testFilterMatchesTitleDetailsAndLabels() {
        let tasks = [
            task("Call the vet", completed: "2026-12-16", labels: ["pets"]),
            task("Book flights", completed: "2026-12-16", details: "Dublin in March"),
        ]
        XCTAssertEqual(tasks.filter { TaskTextFilter.matches($0, query: "vet") }.map(\.title), ["Call the vet"])
        XCTAssertEqual(tasks.filter { TaskTextFilter.matches($0, query: "dublin") }.map(\.title), ["Book flights"])
        XCTAssertEqual(tasks.filter { TaskTextFilter.matches($0, query: "#pet") }.map(\.title), ["Call the vet"])
        XCTAssertEqual(tasks.filter { TaskTextFilter.matches($0, query: "  ") }.count, 2, "an empty filter matches everything")
    }

    func testGroupTitles() {
        XCTAssertEqual(TaskDone.Group.Kind.today.title, "Today")
        XCTAssertEqual(TaskDone.Group.Kind.yesterday.title, "Yesterday")
        XCTAssertEqual(TaskDone.Group.Kind.earlierThisWeek.title, "Earlier this week")
        XCTAssertEqual(TaskDone.Group.Kind.lastWeek.title, "Last week")
        XCTAssertEqual(TaskDone.Group.Kind.undated.title, "Date not recorded")
        XCTAssertEqual(TaskDone.Group(kind: .month("2026-11"), tasks: []).id, "month:2026-11")
    }
}
