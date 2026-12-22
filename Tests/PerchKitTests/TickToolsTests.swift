import XCTest
@testable import PerchKit
@testable import PerchUI

/// The model under the tick tools: a tick is logged once, Drop closes a task without doing it, and dropped
/// tasks never count as finished work.
final class TaskOutcomeTests: XCTestCase {
    private var root: URL!
    private var store: TaskStore { TaskStore(vault: Vault(root: root)) }
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// A Thursday.
    private var today: Date { DayMath.date(from: "2026-12-17", calendar: calendar)! }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-outcomes-" + UUID().uuidString)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: Completing

    func testCompletingLogsCompletedOnceByTheAuthor() throws {
        let task = try store.create(title: "Send the deck", area: "Personal", today: today)
        let done = try store.complete(task, by: "alex", today: today, calendar: calendar)
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(done.completed, "2026-12-17")
        XCTAssertEqual(done.activity, [.init(date: "2026-12-17", author: "alex", text: "Completed.")])
        let saved = try XCTUnwrap(store.loadAll().first { $0.id == task.id })
        XCTAssertEqual(saved.activity, done.activity)
        XCTAssertTrue(try Vault(root: root).read(task.path).contains("## Activity\n\n- 2026-12-17 @alex: Completed.\n"))
    }

    func testRepeatingCompletionIsUnchanged() throws {
        let task = try store.create(title: "Water", area: "Personal", configure: {
            $0.due = "2026-12-14"
            $0.recurrence = "every monday"
        }, today: today)
        let next = try store.complete(task, by: "alex", today: today, calendar: calendar)
        XCTAssertEqual(next.status, .open)
        XCTAssertNil(next.completed)
        XCTAssertEqual(next.due, "2026-12-21")
        XCTAssertEqual(next.activity.map(\.text), ["Completed; next due 2026-12-21."])
        let manual = try store.complete(next, by: "alex", manualNextDue: "2027-01-04", today: today, calendar: calendar)
        XCTAssertEqual(manual.status, .open)
        XCTAssertEqual(manual.activity.map(\.text), ["Completed; next due 2026-12-21.", "Completed; next due 2027-01-04."])
    }

    // MARK: Dropping

    func testDropClosesAsCancelledAndLogs() throws {
        var task = try store.create(title: "Old ask", area: "Personal", configure: { $0.due = "2026-12-10" }, today: today)
        task.proposedDoneBy = "claude"
        task.proposedDoneReason = "Moot: the meeting passed"
        task.proposedDoneAt = "2026-12-16T10:00:00-06:00"
        try store.save(task)
        let dropped = try store.drop(task, by: "alex", today: today, calendar: calendar)
        XCTAssertEqual(dropped.status, .cancelled)
        XCTAssertEqual(dropped.completed, "2026-12-17")
        XCTAssertEqual(dropped.due, "2026-12-10")
        XCTAssertNil(dropped.proposedDoneBy)
        XCTAssertNil(dropped.proposedDoneReason)
        XCTAssertNil(dropped.proposedDoneAt)
        XCTAssertEqual(dropped.activity, [.init(date: "2026-12-17", author: "alex", text: "Dropped.")])
        let text = try Vault(root: root).read(task.path)
        XCTAssertTrue(text.contains("status: cancelled\n"))
        XCTAssertTrue(text.contains("completed: 2026-12-17\n"))
        XCTAssertTrue(text.contains("- 2026-12-17 @alex: Dropped.\n"))
        XCTAssertFalse(text.contains("proposed_done"))
        XCTAssertTrue(TaskDone.isFinished(dropped))
        XCTAssertFalse(dropped.isOpen)
    }

    func testDroppingARepeatingTaskEndsTheSeries() throws {
        let task = try store.create(title: "Water", area: "Personal", configure: {
            $0.due = "2026-12-14"
            $0.recurrence = "every monday"
        }, today: today)
        let dropped = try store.drop(task, by: "alex", today: today, calendar: calendar)
        XCTAssertEqual(dropped.status, .cancelled)
        XCTAssertEqual(dropped.due, "2026-12-14", "No next one is scheduled")
        XCTAssertEqual(dropped.activity.map(\.text), ["Dropped."])
        XCTAssertTrue(store.loadAll().filter(\.isOpen).isEmpty)
    }

    // MARK: What the log says

    func testActivityOutcomes() {
        func outcome(_ text: String) -> PerchTask.Activity.Outcome? {
            PerchTask.Activity(date: "2026-12-17", author: "claude", text: text).outcome
        }
        XCTAssertEqual(outcome("Completed."), .completed)
        XCTAssertEqual(outcome("Completed: sent the deck to Tomas"), .completed)
        XCTAssertEqual(outcome("Completed; next due 2026-12-21."), .completed)
        XCTAssertEqual(outcome("Dropped."), .dropped)
        XCTAssertEqual(outcome("Dropped: the meeting moved to January"), .dropped)
        XCTAssertNil(outcome("Proposed done: it's in the notes"))
        XCTAssertNil(outcome("Not done yet: declined claude's proposal."))
        XCTAssertNil(outcome("Completedness is not a word"))
        XCTAssertNil(outcome("Dropped the ball, will retry"))
        XCTAssertNil(outcome(""))
    }

    /// Agents will write `Completed: <evidence>` and `Dropped: <reason>`. Both read back whole, and show
    /// with their links as names.
    func testAgentOutcomeLinesReadBackAndRender() throws {
        let text = """
        ---
        id: tagent01
        title: Book the room
        status: cancelled
        completed: 2026-12-17
        ---
        ## Activity

        - 2026-12-16 @claude: Completed: booked it, see [[Room booking]] and **the email**
        - 2026-12-17 @fig: Dropped: the offsite moved to January
          so there is nothing to book
        """
        let task = try TaskCodec.decode(path: "Personal/Tasks/Book the room tagent01.md", text: text)
        XCTAssertEqual(task.activity.map(\.author), ["claude", "fig"])
        XCTAssertEqual(task.activity.map(\.outcome), [.completed, .dropped])
        XCTAssertEqual(task.activity[1].text, "Dropped: the offsite moved to January\nso there is nothing to book")
        XCTAssertEqual(String(ProposalCard.rendered(task.activity[0].text).characters), "Completed: booked it, see Room booking and the email")
        XCTAssertEqual(String(ProposalCard.rendered(task.activity[1].text).characters), "Dropped: the offsite moved to January\nso there is nothing to book")
    }

    // MARK: Counts

    private func task(_ title: String, status: TaskStatus = .open, parent: String? = nil, completed: String? = nil) -> PerchTask {
        var task = PerchTask(id: "t-" + title, path: "Personal/Tasks/\(title).md", title: title)
        task.status = status
        task.parent = parent
        task.completed = completed
        return task
    }

    /// A dropped subtask is no longer part of the work: it leaves both numbers and is named beside them.
    func testDroppedSubtasksLeaveTheProgressCount() {
        let family = [
            task("parent"),
            task("open", parent: "t-parent"),
            task("done", status: .done, parent: "t-parent"),
            task("also done", status: .done, parent: "t-parent"),
            task("dropped", status: .cancelled, parent: "t-parent"),
        ]
        let count = TaskCalendar.subtaskCounts(family)["t-parent"]
        XCTAssertEqual(count, .init(done: 2, total: 3, dropped: 1))
        XCTAssertEqual(count?.summary, "2/3 · 1 dropped")
        XCTAssertEqual(TaskCalendar.SubtaskCount(done: 1, total: 2).summary, "1/2")
        XCTAssertEqual(TaskCalendar.SubtaskCount(done: 0, total: 0, dropped: 2).summary, "2 dropped")
        XCTAssertFalse(TaskCalendar.SubtaskCount(done: 2, total: 3, dropped: 1).isComplete)
        XCTAssertTrue(TaskCalendar.SubtaskCount(done: 3, total: 3, dropped: 1).isComplete)
        XCTAssertFalse(TaskCalendar.SubtaskCount(done: 0, total: 0, dropped: 2).isComplete)
    }

    func testDroppedTasksAreNotCountedAsDone() {
        let tasks = [
            task("Done", status: .done, completed: "2026-12-17"),
            task("Dropped", status: .cancelled, completed: "2026-12-17"),
            task("Dropped earlier", status: .cancelled, completed: "2026-12-16"),
        ]
        let insights = Insights.compute(tasks: tasks, focus: [], today: today, calendar: calendar)
        XCTAssertEqual(insights.completedThisWeek, 1)
        XCTAssertEqual(insights.lastSevenDays.last?.completed, 1)
        XCTAssertEqual(insights.lastSevenDays.dropLast().last?.completed, 0)
        XCTAssertEqual(insights.streakDays, 1)
        XCTAssertEqual(NotchDay.done(tasks, day: "2026-12-17").map(\.title), ["Done"])
        // The Done view still lists them all, the dropped ones marked as such.
        XCTAssertEqual(TaskDone.groups(tasks, today: "2026-12-17", calendar: calendar).flatMap(\.tasks).count, 3)
    }
}

/// The same, through the app's model, as the views use it.
@MainActor
final class TickToolsAppTests: XCTestCase {
    private var root: URL!
    private var vault: Vault { Vault(root: root) }

    private let onePath = "Personal/Tasks/One tone0001.md"
    private let keepPath = "Personal/Tasks/Keep tkeep001.md"
    private let firstPath = "Personal/Tasks/First tpro0001.md"
    private let secondPath = "Work/Tasks/Second tpro0002.md"
    private let weeklyPath = "Personal/Tasks/Water tpro0003.md"
    private let oddPath = "Personal/Tasks/Odd tpro0004.md"

    private func proposal(_ reason: String) -> String {
        "proposed_done_by: claude\nproposed_done_reason: \(reason)\nproposed_done_at: 2026-12-16T10:00:00-06:00\nproposed_done_while: Inbox triage\n"
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-ticktools-" + UUID().uuidString)
        try vault.write("---\nid: tone0001\ntitle: One\nstatus: open\ndue: 2026-11-09\ncreated: 2026-11-01\n---\nNotes.\n", to: onePath)
        try vault.write("---\nid: tkeep001\ntitle: Keep\nstatus: open\ncreated: 2026-11-01\n---\n", to: keepPath)
        try vault.write("---\nid: tpro0001\ntitle: First\nstatus: open\ncreated: 2026-11-01\n\(proposal("Sent it"))---\n", to: firstPath)
        try vault.write("---\nid: tpro0002\ntitle: Second\nstatus: open\ncreated: 2026-11-01\n\(proposal("Moot: it was cancelled"))---\n", to: secondPath)
        try vault.write("---\nid: tpro0003\ntitle: Water\nstatus: open\ndue: 2099-01-05\nrepeat: every week\ncreated: 2026-11-01\n\(proposal("Watered"))---\n", to: weeklyPath)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func openModel() async -> AppModel {
        let model = AppModel(supportDirectory: root.appendingPathComponent(".support"))
        model.open(root: root, engine: nil)
        await model.reload(force: true)
        return model
    }

    /// How many lines of the file's log start with `prefix`, by the person using Perch.
    private func logged(_ prefix: String, in path: String, by author: String) throws -> Int {
        try vault.read(path).components(separatedBy: "\n").filter { $0.hasPrefix("- ") && $0.contains(" @\(author): \(prefix)") }.count
    }

    private func line(_ key: String, in path: String) throws -> String? {
        try vault.read(path).components(separatedBy: "\n").first { $0.hasPrefix(key + ":") }
    }

    // MARK: Completing

    func testCompletingInTheAppLogsOnce() async throws {
        let model = await openModel()
        let stale = try XCTUnwrap(model.task(id: "tone0001"))
        model.complete(stale)
        XCTAssertEqual(try logged("Completed.", in: onePath, by: model.author), 1)
        XCTAssertEqual(try line("status", in: onePath), "status: done")
        // A second completion with the copy from before (a row, the notch's Live Activity) changes nothing.
        model.complete(stale)
        XCTAssertEqual(try logged("Completed", in: onePath, by: model.author), 1)
        model.close()
    }

    func testATickLogsOnce() async throws {
        let model = await openModel()
        let task = try XCTUnwrap(model.task(id: "tone0001"))
        model.beginCompleting(task, after: 30)
        model.complete(task)
        model.flushCompletions()
        model.flushCompletions()
        XCTAssertEqual(try logged("Completed", in: onePath, by: model.author), 1)
        model.close()
    }

    func testAcceptingAProposalLogsOnceAndClearsIt() async throws {
        let model = await openModel()
        model.acceptProposal(try XCTUnwrap(model.task(id: "tpro0001")))
        XCTAssertEqual(try logged("Completed.", in: firstPath, by: model.author), 1)
        XCTAssertFalse(try vault.read(firstPath).contains("proposed_done"))
        XCTAssertEqual(try line("status", in: firstPath), "status: done")
        XCTAssertFalse(model.task(id: "tpro0001")?.isReadyToTick ?? true)
        model.close()
    }

    /// "Moot:" means the task no longer needs doing, so agreeing drops it rather than marking it done.
    func testAcceptingAMootProposalDropsIt() async throws {
        let model = await openModel()
        model.acceptProposal(try XCTUnwrap(model.task(id: "tpro0002")))
        XCTAssertEqual(try line("status", in: secondPath), "status: cancelled")
        XCTAssertEqual(try line("completed", in: secondPath), "completed: \(model.today)")
        XCTAssertEqual(try logged("Dropped.", in: secondPath, by: model.author), 1)
        XCTAssertEqual(try logged("Completed", in: secondPath, by: model.author), 0)
        XCTAssertFalse(try vault.read(secondPath).contains("proposed_done"))
        XCTAssertFalse(model.task(id: "tpro0002")?.isReadyToTick ?? true)
        model.close()
    }

    func testRepeatingCompletionInTheAppIsUnchanged() async throws {
        let model = await openModel()
        model.acceptProposal(try XCTUnwrap(model.task(id: "tpro0003")))
        XCTAssertEqual(model.task(id: "tpro0003")?.due, "2099-01-12")
        XCTAssertEqual(model.task(id: "tpro0003")?.status, .open)
        XCTAssertEqual(try logged("Completed; next due 2099-01-12.", in: weeklyPath, by: model.author), 1)
        XCTAssertEqual(try logged("Completed.", in: weeklyPath, by: model.author), 0)
        XCTAssertFalse(try vault.read(weeklyPath).contains("proposed_done"))
        model.close()
    }

    // MARK: Dropping

    func testDropInTheApp() async throws {
        let model = await openModel()
        let task = try XCTUnwrap(model.task(id: "tone0001"))
        model.drop(task)
        XCTAssertEqual(try line("status", in: onePath), "status: cancelled")
        XCTAssertEqual(try line("completed", in: onePath), "completed: \(model.today)")
        XCTAssertEqual(try logged("Dropped.", in: onePath, by: model.author), 1)
        XCTAssertEqual(model.task(id: "tone0001")?.status, .cancelled)
        XCTAssertFalse(model.todayTasks.contains { $0.id == "tone0001" })
        // Dropping again, from a copy that still looks open, changes nothing.
        model.drop(task)
        XCTAssertEqual(try logged("Dropped", in: onePath, by: model.author), 1)
        // Nor does completing that copy.
        model.complete(task)
        XCTAssertEqual(try line("status", in: onePath), "status: cancelled")
        XCTAssertEqual(try logged("Completed", in: onePath, by: model.author), 0)
        model.close()
    }

    func testDropSettlesAWaitingTick() async throws {
        let model = await openModel()
        let task = try XCTUnwrap(model.task(id: "tone0001"))
        model.beginCompleting(task, after: 30)
        model.drop(task)
        XCTAssertTrue(model.completing.isEmpty)
        model.flushCompletions()
        XCTAssertEqual(try line("status", in: onePath), "status: cancelled")
        XCTAssertEqual(try logged("Completed", in: onePath, by: model.author), 0)
        model.close()
    }

    func testDroppingARepeatingTaskInTheAppEndsTheSeries() async throws {
        let model = await openModel()
        model.drop(try XCTUnwrap(model.task(id: "tpro0003")))
        XCTAssertEqual(model.task(id: "tpro0003")?.status, .cancelled)
        XCTAssertEqual(model.task(id: "tpro0003")?.due, "2099-01-05")
        XCTAssertEqual(try logged("Dropped.", in: weeklyPath, by: model.author), 1)
        XCTAssertFalse(try vault.read(weeklyPath).contains("proposed_done"))
        model.close()
    }

    // MARK: Tick all

    func testTickAllAcceptsEveryProposalShownAndClearsThem() async throws {
        let model = await openModel()
        let keepBefore = try vault.read(keepPath)
        let shown = model.readyToTick
        XCTAssertEqual(Set(shown.map(\.id)), ["tpro0001", "tpro0002", "tpro0003"])
        XCTAssertEqual(model.acceptProposals(shown), 3)
        XCTAssertTrue(model.readyToTick.isEmpty)
        for path in [firstPath, secondPath, weeklyPath] {
            XCTAssertFalse(try vault.read(path).contains("proposed_done"), path)
        }
        for path in [firstPath, weeklyPath] {
            XCTAssertEqual(try logged("Completed", in: path, by: model.author), 1, path)
            XCTAssertEqual(try logged("Dropped", in: path, by: model.author), 0, path)
        }
        XCTAssertEqual(try line("status", in: firstPath), "status: done")
        // The "Moot:" one is dropped, as accepting it alone would.
        XCTAssertEqual(try line("status", in: secondPath), "status: cancelled")
        XCTAssertEqual(try logged("Dropped.", in: secondPath, by: model.author), 1)
        XCTAssertEqual(try logged("Completed", in: secondPath, by: model.author), 0)
        // The repeating one moves to its next date, as accepting it alone would.
        XCTAssertEqual(model.task(id: "tpro0003")?.status, .open)
        XCTAssertEqual(model.task(id: "tpro0003")?.due, "2099-01-12")
        // Tasks without a proposal are left alone.
        XCTAssertEqual(try vault.read(keepPath), keepBefore)
        XCTAssertEqual(model.task(id: "tone0001")?.status, .open)
        model.close()
    }

    /// A list held by the view can be out of date: a task declined or completed since isn't accepted again.
    func testTickAllSkipsTasksNoLongerWaiting() async throws {
        let model = await openModel()
        let shown = model.readyToTick
        model.rejectProposal(try XCTUnwrap(model.task(id: "tpro0001")))
        model.acceptProposal(try XCTUnwrap(model.task(id: "tpro0002")))
        XCTAssertEqual(model.acceptProposals(shown), 1)
        XCTAssertEqual(try line("status", in: firstPath), "status: open")
        XCTAssertEqual(try logged("Completed", in: firstPath, by: model.author), 0)
        XCTAssertEqual(try logged("Dropped", in: secondPath, by: model.author), 1)
        XCTAssertEqual(try logged("Completed", in: weeklyPath, by: model.author), 1)
        model.close()
    }

    /// A repeat Perch can't calculate needs a date from the person, so Tick all leaves it waiting and asks.
    func testTickAllLeavesATaskThatNeedsADateAndAsksForIt() async throws {
        try vault.write("---\nid: tpro0004\ntitle: Odd\nstatus: open\ndue: 2099-01-05\nrepeat: when the moon is full\ncreated: 2026-11-01\n\(proposal("Done"))---\n", to: oddPath)
        let model = await openModel()
        XCTAssertEqual(model.acceptProposals(model.readyToTick), 3)
        XCTAssertEqual(model.readyToTick.map(\.id), ["tpro0004"])
        XCTAssertEqual(model.needsNextDate?.id, "tpro0004")
        XCTAssertEqual(try logged("Completed", in: oddPath, by: model.author), 0)
        model.close()
    }

    /// Dropping needs no next date, so a "Moot:" proposal on a repeat Perch can't calculate is dropped
    /// by Tick all without asking, and its series ends.
    func testTickAllDropsAMootRepeatWithoutAskingForADate() async throws {
        try vault.write("---\nid: tpro0004\ntitle: Odd\nstatus: open\ndue: 2099-01-05\nrepeat: when the moon is full\ncreated: 2026-11-01\n\(proposal("Moot: the club closed"))---\n", to: oddPath)
        let model = await openModel()
        XCTAssertEqual(model.acceptProposals(model.readyToTick), 4)
        XCTAssertTrue(model.readyToTick.isEmpty)
        XCTAssertNil(model.needsNextDate)
        XCTAssertEqual(try line("status", in: oddPath), "status: cancelled")
        XCTAssertEqual(try line("due", in: oddPath), "due: 2099-01-05")
        XCTAssertEqual(try logged("Dropped.", in: oddPath, by: model.author), 1)
        model.close()
    }
}
