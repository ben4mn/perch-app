import XCTest
@testable import PerchKit

/// The one rule for the Mac window's two panes: the main pane shows one thing, and the task panel is a
/// side panel beside it. Each test is a row of the table in docs/navigation-rules.md.
final class PaneRulesTests: XCTestCase {
    private let note = PanePlace.file("Personal/Bread.md")
    private let other = PanePlace.file("Personal/Cakes.md")
    private let board = PanePlace.file("Work/Plan.kanban.md")
    private let whiteboard = PanePlace.file("Work/Sketch.excalidraw")
    private let today = PanePlace.tasks(.today)
    private let upcoming = PanePlace.tasks(.upcoming)
    private let folder = PanePlace.folder("Personal")

    private func state(_ main: PanePlace?, _ task: String? = nil) -> PaneRules.State {
        PaneRules.State(main: main, task: task)
    }

    // MARK: Opening a note

    func testOpeningANoteFromTheWindowClosesTheTaskPanel() {
        for main in [note, today, folder, PanePlace.search] {
            let next = PaneRules.apply(.open(other, from: .window), to: state(main, "t1"))
            XCTAssertEqual(next, state(other), "from \(main)")
        }
    }

    func testOpeningABoardOrWhiteboardClosesItToo() {
        XCTAssertEqual(PaneRules.apply(.open(board, from: .window), to: state(today, "t1")), state(board))
        XCTAssertEqual(PaneRules.apply(.open(whiteboard, from: .window), to: state(note, "t1")), state(whiteboard))
    }

    func testALinkInsideTheOpenTaskKeepsTheTaskBesideTheNote() {
        XCTAssertEqual(PaneRules.apply(.open(note, from: .taskPanel), to: state(today, "t1")), state(note, "t1"))
        XCTAssertEqual(PaneRules.apply(.open(other, from: .taskPanel), to: state(note, "t1")), state(other, "t1"))
    }

    func testOnTheIPhoneALinkInsideTheTaskClosesItsSheet() {
        // The task's sheet covers the content, so the note it opens must be seen.
        XCTAssertEqual(PaneRules.apply(.open(note, from: .taskPanel), to: state(nil, "t1"), placement: .over), state(note))
    }

    func testOpeningAFolderClosesTheTaskPanel() {
        XCTAssertEqual(PaneRules.apply(.open(folder, from: .window), to: state(today, "t1")), state(folder))
    }

    func testOpeningSearchOrAPageClosesTheTaskPanel() {
        XCTAssertEqual(PaneRules.apply(.open(.search, from: .window), to: state(today, "t1")), state(.search))
        XCTAssertEqual(PaneRules.apply(.open(.page("settings"), from: .window), to: state(note, "t1")), state(.page("settings")))
    }

    func testSwitchingTaskViewsKeepsTheTaskPanel() {
        XCTAssertEqual(PaneRules.apply(.open(upcoming, from: .window), to: state(today, "t1")), state(upcoming, "t1"))
        XCTAssertEqual(PaneRules.apply(.open(.week, from: .window), to: state(today, "t1")), state(.week, "t1"))
        // A task opened beside a note stays when Tasks comes back.
        XCTAssertEqual(PaneRules.apply(.open(today, from: .window), to: state(note, "t1")), state(today, "t1"))
    }

    // MARK: Creating

    func testCreatingANoteBoardOrWhiteboardClosesTheTaskPanel() {
        for made in [note, board, whiteboard] {
            XCTAssertEqual(PaneRules.apply(.create(made, from: .window), to: state(today, "t1")), state(made), "\(made)")
            XCTAssertEqual(PaneRules.apply(.create(made, from: .window), to: state(other, "t1")), state(made), "\(made)")
        }
    }

    func testCreatingFromALinkInsideTheTaskKeepsIt() {
        XCTAssertEqual(PaneRules.apply(.create(note, from: .taskPanel), to: state(today, "t1")), state(note, "t1"))
    }

    // MARK: Opening a task

    func testATaskFromAListOpensBesideTheList() {
        XCTAssertEqual(PaneRules.apply(.openTask("t2", from: .list), to: state(today)), state(today, "t2"))
        XCTAssertEqual(PaneRules.apply(.openTask("t2", from: .list), to: state(today, "t1")), state(today, "t2"))
    }

    func testATaskFromOutsideKeepsTheNoteAndOpensBesideIt() {
        // The notch, a perch://task link, another app.
        XCTAssertEqual(PaneRules.apply(.openTask("t2", from: .outside), to: state(note)), state(note, "t2"))
        XCTAssertEqual(PaneRules.apply(.openTask("t2", from: .outside), to: state(note, "t1")), state(note, "t2"))
        XCTAssertEqual(PaneRules.apply(.openTask("t2", from: .outside), to: state(folder)), state(folder, "t2"))
        XCTAssertEqual(PaneRules.apply(.openTask("t2", from: .outside), to: state(nil)), state(nil, "t2"))
    }

    func testOpeningATaskOverTheIPhoneContentKeepsTheContent() {
        XCTAssertEqual(PaneRules.apply(.openTask("t2", from: .outside), to: state(note), placement: .over), state(note, "t2"))
    }

    func testClosingTheTaskLeavesTheMainPane() {
        XCTAssertEqual(PaneRules.apply(.closeTask, to: state(note, "t1")), state(note))
    }

    // MARK: Going back, and following a file

    func testGoingBackFollowsTheWindowsRule() {
        XCTAssertEqual(PaneRules.apply(.open(note, from: .history), to: state(today, "t1")), state(note))
        XCTAssertEqual(PaneRules.apply(.open(today, from: .history), to: state(upcoming, "t1")), state(today, "t1"))
    }

    func testFollowingARenameOrADeleteKeepsTheTaskPanel() {
        // The pane goes on showing the same note under its new name, or its folder once it is gone.
        XCTAssertEqual(PaneRules.apply(.open(other, from: .follow), to: state(note, "t1")), state(other, "t1"))
        XCTAssertEqual(PaneRules.apply(.open(folder, from: .follow), to: state(note, "t1")), state(folder, "t1"))
    }

    func testWhatEachOriginDoesToTheHistory() {
        XCTAssertEqual(PaneRules.history(for: .window), .visit)
        XCTAssertEqual(PaneRules.history(for: .taskPanel), .visit)
        XCTAssertEqual(PaneRules.history(for: .history), .none)
        XCTAssertEqual(PaneRules.history(for: .follow), .replace)
    }

    // MARK: Places

    func testPlacesFollowARenamedFileOrFolder() {
        XCTAssertEqual(note.renamed(from: "Personal/Bread.md", to: "Personal/Loaf.md"), .file("Personal/Loaf.md"))
        XCTAssertEqual(note.renamed(from: "Personal", to: "Home"), .file("Home/Bread.md"))
        XCTAssertEqual(folder.renamed(from: "Personal", to: "Home"), .folder("Home"))
        XCTAssertEqual(PanePlace.folder("Personal/Daily").renamed(from: "Personal", to: "Home"), .folder("Home/Daily"))
        // A folder whose name only starts the same is another folder.
        XCTAssertEqual(PanePlace.file("Personally/Bread.md").renamed(from: "Personal", to: "Home"), .file("Personally/Bread.md"))
        // The top level never moves, and task views have no path.
        XCTAssertEqual(PanePlace.folder("").renamed(from: "", to: "Home"), .folder(""))
        XCTAssertEqual(today.renamed(from: "Personal", to: "Home"), today)
    }

    func testTaskListsAreTaskLists() {
        XCTAssertTrue(today.isTaskList)
        XCTAssertTrue(PanePlace.week.isTaskList)
        XCTAssertFalse(note.isTaskList)
        XCTAssertFalse(folder.isTaskList)
        XCTAssertFalse(PanePlace.search.isTaskList)
    }
}
