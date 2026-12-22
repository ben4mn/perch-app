import XCTest
@testable import PerchKit
@testable import PerchUI

/// "Personal shows 7, but some personal tasks are missing": each cause, checked through the model
/// against real files, and the rule that fixes it: the number beside a scope is the list it opens.
@MainActor
final class TaskCountTests: XCTestCase {
    private var root: URL!
    private var vault: Vault { Vault(root: root) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-counts-" + UUID().uuidString)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ id: String, _ title: String, folder: String, due: String? = nil, extra: String = "") throws {
        let dueLine = due.map { "due: \($0)\n" } ?? ""
        try vault.write("---\nid: \(id)\ntitle: \(title)\nstatus: open\n\(dueLine)\(extra)created: 2026-01-01\n---\n", to: "\(folder)/Tasks/\(title) \(id).md")
    }

    /// No saved navigation: nothing a test does is kept.
    private func openModel() async -> AppModel {
        let model = AppModel(supportDirectory: root.appendingPathComponent(".support"), configuration: .ownersAreas)
        model.open(root: root, engine: nil)
        await model.reload(force: true)
        return model
    }

    private var today: String { DayMath.string(from: Date()) }
    private var yesterday: String { DayMath.adding(days: -1, to: today)! }
    private var nextWeek: String { DayMath.adding(days: 7, to: today)! }

    private func writeMix() throws {
        try write("tp000001", "Due today", folder: "Personal", due: today)
        try write("tp000002", "Late", folder: "Personal", due: yesterday)
        try write("tp000003", "Next week", folder: "Personal", due: nextWeek)
        try write("tp000004", "Someday", folder: "Personal")
        try write("tp000005", "Subtask", folder: "Personal", due: today, extra: "parent: tp000002\n")
        try write("tp000006", "Agent's", folder: "Personal", due: today, extra: "owner: claude\n")
        try write("tp000007", "Paint the fence", folder: "Personal/Projects", due: today)
        try write("ta000001", "Book flights", folder: "✈️ Acme", due: today)
        try vault.write("---\nid: td000001\ntitle: Finished\nstatus: done\ncompleted: \(today)\n---\n", to: "Personal/Tasks/Finished td000001.md")
    }

    func testEveryNumberBesideAScopeIsTheLengthOfItsList() async throws {
        try writeMix()
        let model = await openModel()
        for chips in [TaskViewLists.ListFilter(), .init(noDate: true), .init(noLabels: true)] {
            model.listChips = chips
            for view in TaskViewKind.allCases {
                let counts = model.scopeCounts(view: view)
                XCTAssertEqual(counts.all.listed, model.listedTasks(view, area: nil).count, "\(view) All")
                for area in model.visibleAreas {
                    XCTAssertEqual(counts.byArea[area]?.listed ?? 0, model.listedTasks(view, area: area).count, "\(view) \(area)")
                }
            }
        }
        model.listChips = .init()
        XCTAssertEqual(model.scopeCounts(view: .today).byArea["Personal"]?.listed, 5, "due today, late, the subtask, the agent's and the nested one")
        XCTAssertEqual(model.scopeCounts(view: .upcoming).byArea["Personal"]?.listed, 2, "next week, and Someday under No date")
        XCTAssertEqual(model.scopeCounts(view: .done).byArea["Personal"]?.listed, 1)
        model.close()
    }

    func testTheOldNumberCountedTasksTodayDoesNotShow() async throws {
        try writeMix()
        let model = await openModel()
        let old = TaskScope.counts(model.tasks, today: model.today).byArea["Personal"]?.open
        XCTAssertEqual(old, 7, "every open task in the area, whatever its date, parent or owner")
        XCTAssertEqual(model.listedTasks(.today, area: "Personal").count, 5)
        model.close()
    }

    func testQuickAddInTodayIsDueToday() async throws {
        try writeMix()
        let model = await openModel()
        // The cause: typed in Today with no date, a task was undated, so it left Today and raised the number.
        let undated = try XCTUnwrap(model.quickAdd("Buy stamps", defaultArea: "Personal"))
        XCTAssertNil(undated.due)
        XCTAssertFalse(model.listedTasks(.today, area: "Personal").contains { $0.id == undated.id })

        let due = TaskViewLists.quickAddDue(in: .today, today: model.today)
        XCTAssertEqual(due, model.today)
        let added = try XCTUnwrap(model.quickAdd("Post the parcel", defaultArea: "Personal", defaultDue: due))
        XCTAssertEqual(added.due, model.today)
        XCTAssertTrue(model.listedTasks(.today, area: "Personal").contains { $0.id == added.id })

        // A date typed in the text still wins, and the other views add undated tasks as before.
        let typed = try XCTUnwrap(model.quickAdd("Call the vet tomorrow", defaultArea: "Personal", defaultDue: due))
        XCTAssertEqual(typed.due, DayMath.adding(days: 1, to: model.today))
        for view in TaskViewKind.allCases where view != .today {
            XCTAssertNil(TaskViewLists.quickAddDue(in: view, today: model.today), "\(view)")
        }
        model.close()
    }

    /// After the user test: a subtask with no date travels with its dated parent, so it is listed where its
    /// parent is planned, and never as "no date", whichever area it is filed in.
    func testAnUndatedSubtaskIsListedWhereItsParentIsPlanned() async throws {
        try writeMix()
        try write("tp000008", "Pack the bag", folder: "Personal", extra: "parent: tp000001\n")
        try write("ta000002", "Find the charger", folder: "✈️ Acme", extra: "parent: tp000001\n")
        let model = await openModel()
        XCTAssertTrue(model.listedTasks(.today, area: "Personal").contains { $0.id == "tp000008" })
        XCTAssertTrue(model.listedTasks(.today, area: "✈️ Acme").contains { $0.id == "ta000002" }, "its parent is in another area")
        XCTAssertFalse(model.listedTasks(.upcoming, area: nil).contains { $0.parent == "tp000001" })
        model.listChips = .init(noDate: true)
        XCTAssertEqual(model.listedTasks(.list, area: "Personal").map(\.title), ["Someday"])
        let counts = model.scopeCounts(view: .list).byArea["Personal"]
        XCTAssertEqual(counts?.listed, 1)
        XCTAssertEqual(counts?.overdue ?? 0, 0, "nothing the chip lists is overdue, so no dot")
        model.close()
    }

    func testANestedTasksFolderCountsUnderItsTopLevelArea() async throws {
        try writeMix()
        let model = await openModel()
        XCTAssertFalse(model.areas.contains("Personal/Projects"), "it is not an area of its own")
        XCTAssertEqual(model.areas, ["✈️ Acme", "Personal"])
        model.setScope("Personal")
        XCTAssertTrue(model.scopedTasks.contains { $0.title == "Paint the fence" })
        // A subtask goes beside its parent, in the nested folder. Nothing else moves.
        let parent = try XCTUnwrap(model.tasks.first { $0.title == "Paint the fence" })
        let child = try XCTUnwrap(model.quickAdd("Buy primer", parent: parent))
        XCTAssertTrue(child.path.hasPrefix("Personal/Projects/Tasks/"), child.path)
        XCTAssertTrue(vault.exists(parent.path))
        model.close()
    }

    func testTaskFilesThatCannotBeReadAreListedNotDropped() async throws {
        try writeMix()
        try vault.write("---\ntitle: No id here\nstatus: open\n---\n", to: "Personal/Tasks/No id.md")
        try vault.write("Just some words.\n", to: "✈️ Acme/Tasks/README.md")
        try vault.write("---\nid: tx000001\ntitle: Odd\nstatus: maybe\n---\n", to: "Personal/Tasks/Odd tx000001.md")
        // Bytes that aren't UTF-8 can't be read as text at all.
        let bad = root.appendingPathComponent("Personal/Tasks/Broken.md")
        try Data([0x2D, 0x2D, 0x2D, 0x0A, 0xFF, 0xFE, 0x00, 0xC3]).write(to: bad)
        // A trashed task file is hidden, and never a problem.
        try vault.write("garbage", to: ".trash/2026-12-16 120000 me/Personal/Tasks/Old.md")

        let model = await openModel()
        let problems = model.unreadableTaskFiles
        XCTAssertEqual(problems.map(\.path), [
            "Personal/Tasks/Broken.md", "Personal/Tasks/No id.md", "Personal/Tasks/Odd tx000001.md", "✈️ Acme/Tasks/README.md",
        ].sorted())
        XCTAssertEqual(problems.first { $0.path.hasSuffix("No id.md") }?.reason, .noID)
        XCTAssertEqual(problems.first { $0.path.hasSuffix("README.md") }?.reason, .noFrontmatter)
        XCTAssertEqual(problems.first { $0.path.hasSuffix("Odd tx000001.md") }?.reason, .unknownStatus("maybe"))
        XCTAssertEqual(problems.first { $0.path.hasSuffix("Broken.md") }?.reason, .unreadable)
        XCTAssertEqual(TaskFileProblem.summary(problems), "4 task files couldn't be read")
        XCTAssertEqual(model.tasks.count, 9, "the readable tasks are all there")

        // Fixed on disk, the problem goes at the next scan.
        try vault.write("---\nid: tx000002\ntitle: No id here\nstatus: open\n---\n", to: "Personal/Tasks/No id.md")
        await model.reload(force: true)
        XCTAssertFalse(model.unreadableTaskFiles.contains { $0.path.hasSuffix("No id.md") })
        model.close()
    }
}
