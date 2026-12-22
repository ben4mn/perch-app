import XCTest
@testable import PerchKit
@testable import PerchUI

/// The pane rule, Back and Forward, and Recent, through `AppModel` the way the Mac window uses them.
@MainActor
final class PaneNavigationModelTests: XCTestCase {
    private var root: URL!
    private var suite = ""
    private var defaults: UserDefaults!
    private let bread = "Personal/Cooking/Bread.md"
    private let cakes = "Personal/Cooking/Cakes.md"
    private let plan = "Work/Plan.kanban.md"
    private let task = "tper0001"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-panes-" + UUID().uuidString)
        suite = "perch-panes-" + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let vault = Vault(root: root)
        try vault.write("---\nid: tper0001\ntitle: Water plants\nstatus: open\ndue: 2026-11-16\n---\n", to: "Personal/Tasks/Water plants tper0001.md")
        try vault.write("---\nid: tper0002\ntitle: Buy flour\nstatus: open\n---\n", to: "Personal/Tasks/Buy flour tper0002.md")
        try vault.write("# Bread\n", to: bread)
        try vault.write("# Cakes\n", to: cakes)
        try vault.write("## To Do\n\n## Done\n", to: plan)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    private func openModel(saves: Bool = false) async -> AppModel {
        let model = AppModel(supportDirectory: root.appendingPathComponent(".support"), navigationDefaults: defaults, savesNavigation: saves, configuration: .ownersAreas)
        model.open(root: root, engine: nil)
        await model.reload(force: true)
        return model
    }

    // MARK: The pane rule

    func testCreatingANoteWhileATaskIsOpenClosesTheTaskPanel() async {
        // The roadmap bug: the new note showed with the old task still open beside it.
        let model = await openModel()
        model.route = .today
        model.selectedTaskID = task
        let path = model.createNote(in: "Personal")
        XCTAssertEqual(model.route, path.map { .file($0) })
        XCTAssertNil(model.selectedTaskID)
        model.close()
    }

    func testCreatingABoardOrWhiteboardClosesItToo() async {
        let model = await openModel()
        for kind in [VaultFileKind.board, .whiteboard] {
            model.route = .file(bread)
            model.selectedTaskID = task
            _ = model.createNote(in: "Work", kind: kind)
            XCTAssertNil(model.selectedTaskID, "\(kind)")
        }
        model.close()
    }

    func testOpeningANoteFromTheWindowClosesTheTaskPanel() async {
        let model = await openModel()
        model.route = .today
        model.selectedTaskID = task
        model.route = .file(bread)
        XCTAssertNil(model.selectedTaskID)
        model.selectedTaskID = task
        model.route = .folder("Personal")
        XCTAssertNil(model.selectedTaskID)
        model.close()
    }

    func testSwitchingTaskViewsKeepsTheTaskPanel() async {
        let model = await openModel()
        model.route = .today
        model.selectedTaskID = task
        model.show(view: .upcoming)
        XCTAssertEqual(model.selectedTaskID, task)
        model.route = .area("Personal")
        XCTAssertEqual(model.route, .list)
        XCTAssertEqual(model.selectedTaskID, task)
        model.close()
    }

    func testATaskLinkKeepsTheNoteAndOpensTheTaskBesideIt() async {
        let model = await openModel()
        model.route = .file(bread)
        XCTAssertTrue(model.open(.task(id: task)))
        XCTAssertEqual(model.route, .file(bread))
        XCTAssertEqual(model.selectedTaskID, task)
        // The notch and another app go the same way.
        model.openTask("tper0002", from: .outside)
        XCTAssertEqual(model.route, .file(bread))
        XCTAssertEqual(model.selectedTaskID, "tper0002")
        model.close()
    }

    func testALinkInsideTheOpenTaskKeepsTheTask() async {
        let model = await openModel()
        model.route = .today
        model.selectedTaskID = task
        model.show(.file(bread), from: .taskPanel)
        XCTAssertEqual(model.route, .file(bread))
        XCTAssertEqual(model.selectedTaskID, task)
        model.close()
    }

    func testRenamingTheOpenNoteKeepsTheTaskPanel() async {
        let model = await openModel()
        model.route = .file(bread)
        model.selectedTaskID = task
        XCTAssertTrue(model.rename(bread, to: "Loaf"))
        XCTAssertEqual(model.route, .file("Personal/Cooking/Loaf.md"))
        XCTAssertEqual(model.selectedTaskID, task)
        model.close()
    }

    func testDeletingTheOpenNoteKeepsTheTaskPanel() async {
        let model = await openModel()
        model.route = .file(bread)
        model.selectedTaskID = task
        model.deleteFile(bread)
        XCTAssertEqual(model.route, .folder("Personal/Cooking"))
        XCTAssertEqual(model.selectedTaskID, task)
        model.close()
    }

    func testInSplitViewTheOtherPaneTakingTheFocusKeepsTheTaskPanel() async {
        // A task list in one pane, a note in the other, and a task open beside both. Clicking into the
        // note's pane brings it forward; that is not opening a note.
        let model = await openModel()
        let store = WorkspaceStore(model: model, defaults: nil)
        store.activate()
        model.route = .today
        store.open(.file(bread), in: .otherPane)
        store.focus(pane: 0)
        model.selectedTaskID = task
        store.focus(pane: 1)
        XCTAssertEqual(model.route, .file(bread))
        XCTAssertEqual(model.selectedTaskID, task)
        store.selectAdjacent(1)
        XCTAssertEqual(model.selectedTaskID, task)
        // Opening a note from the window still closes it, in whichever pane has the focus.
        model.route = .file(cakes)
        XCTAssertNil(model.selectedTaskID)
        store.deactivate()
        model.close()
    }

    // MARK: Back and forward

    func testBackAndForwardRetraceThePlaces() async {
        let model = await openModel()
        XCTAssertFalse(model.canGoBack)
        model.route = .file(bread)
        model.route = .folder("Personal")
        model.route = .file(cakes)
        model.goBack()
        XCTAssertEqual(model.route, .folder("Personal"))
        model.goBack()
        XCTAssertEqual(model.route, .file(bread))
        model.goBack()
        XCTAssertEqual(model.route, .today)
        XCTAssertFalse(model.canGoBack)
        model.goForward()
        model.goForward()
        model.goForward()
        XCTAssertEqual(model.route, .file(cakes))
        XCTAssertFalse(model.canGoForward)
        // Going back and forth recorded nothing new.
        XCTAssertEqual(model.panes.history.back, [.tasks(.today), .file(bread), .folder("Personal")])
        model.close()
    }

    func testBackIntoANoteClosesTheTaskPanel() async {
        let model = await openModel()
        model.route = .file(bread)
        model.route = .today
        model.selectedTaskID = task
        model.goBack()
        XCTAssertEqual(model.route, .file(bread))
        XCTAssertNil(model.selectedTaskID)
        model.close()
    }

    func testARenameIsFollowedInTheHistory() async {
        let model = await openModel()
        model.route = .file(bread)
        model.route = .today
        XCTAssertTrue(model.rename(bread, to: "Loaf"))
        model.goBack()
        XCTAssertEqual(model.route, .file("Personal/Cooking/Loaf.md"))
        model.close()
    }

    func testRenamingTheOpenNoteAddsNoStep() async {
        let model = await openModel()
        model.route = .file(bread)
        XCTAssertTrue(model.rename(bread, to: "Loaf"))
        model.goBack()
        XCTAssertEqual(model.route, .today)
        model.close()
    }

    func testADeletedNoteLeavesTheHistory() async {
        let model = await openModel()
        model.route = .file(bread)
        model.route = .file(cakes)
        model.deleteFile(bread)
        await model.reload(force: true)
        XCTAssertEqual(model.panes.history.back, [.tasks(.today)])
        model.goBack()
        XCTAssertEqual(model.route, .today)
        model.close()
    }

    // MARK: Recent

    func testViewedNotesBoardsAndWhiteboardsAreRecent() async {
        let model = await openModel()
        model.route = .file(bread)
        model.route = .file(plan)
        model.route = .file("Personal/Tasks/Water plants tper0001.md")
        model.route = .file(cakes)
        XCTAssertEqual(model.panes.recent.viewed, [cakes, plan, bread])
        model.close()
    }

    func testRecentFollowsRenamesAndDropsDeletions() async {
        let model = await openModel()
        model.route = .file(bread)
        model.route = .file(cakes)
        model.route = .today
        XCTAssertTrue(model.rename(bread, to: "Loaf"))
        model.deleteFile(cakes)
        await model.reload(force: true)
        XCTAssertEqual(model.panes.recent.viewed, ["Personal/Cooking/Loaf.md"])
        model.close()
    }

    func testEditedListsTheNewestEditsFirst() async throws {
        let model = await openModel()
        // A file saved just now is the newest edit.
        try await Task.sleep(nanoseconds: 50_000_000)
        model.save("# Cakes, again\n", to: cakes)
        await model.reload(force: true)
        let edited = model.panes.edited.map(\.path)
        XCTAssertEqual(edited.first, cakes)
        XCTAssertEqual(Set(edited), [bread, cakes, plan])
        model.close()
    }

    func testRecentIsRightWhicheverComesFirstThePanesOrTheNotebook() async {
        RecentItems(viewed: [cakes, "Personal/Gone.md"]).save(to: defaults)
        // Made before the notebook has loaded: the files arrive later.
        let early = AppModel(supportDirectory: root.appendingPathComponent(".support"), navigationDefaults: defaults, savesNavigation: false, configuration: .ownersAreas)
        XCTAssertEqual(early.panes.recent.viewed, [cakes, "Personal/Gone.md"])
        early.open(root: root, engine: nil)
        await early.reload(force: true)
        XCTAssertEqual(early.panes.recent.viewed, [cakes])
        XCTAssertEqual(Set(early.panes.edited.map(\.path)), [bread, cakes, plan])
        early.close()
        // Made after: it starts from the files already there.
        let late = await openModel()
        XCTAssertEqual(late.panes.recent.viewed, [cakes])
        XCTAssertEqual(Set(late.panes.edited.map(\.path)), [bread, cakes, plan])
        late.close()
    }

    func testRecentIsSavedOnlyWhenTheModelSaves() async {
        let reading = await openModel(saves: false)
        reading.route = .file(bread)
        XCTAssertNil(defaults.stringArray(forKey: RecentItems.key))
        reading.close()

        let saving = await openModel(saves: true)
        saving.route = .file(cakes)
        XCTAssertEqual(defaults.stringArray(forKey: RecentItems.key), [cakes])
        saving.close()

        // The next launch reads it back.
        let next = await openModel(saves: false)
        XCTAssertEqual(next.panes.recent.viewed, [cakes])
        next.close()
    }

    func testATestRunReadsAndSavesNoRecent() async {
        let model = AppModel(supportDirectory: root.appendingPathComponent(".support"), configuration: .ownersAreas)
        model.open(root: root, engine: nil)
        await model.reload(force: true)
        model.route = .file(bread)
        XCTAssertEqual(model.panes.recent.viewed, [bread])
        XCTAssertNil(defaults.stringArray(forKey: RecentItems.key))
        model.close()
    }
}
