import XCTest
@testable import PerchKit
@testable import PerchUI

/// New folders, Move to…, rename, the trash and the feature switch, through the model the apps use.
@MainActor
final class NotebookMoveTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-notebook-move-\(UUID().uuidString)")
        try write("# Rules\n", "Personal/Rules.md")
        try write("See [[Rules]] and [[Personal/Rules]].\n", "Personal/Links.md")
        try write("one\n", "Projects/Alpha/One.md")
        try write("Start at [[Projects/Alpha/One]].\n", "Personal/Index.md")
        try write("", "Archive/.gitkeep")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func write(_ text: String, _ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }

    private func turnOn() throws { try write(NotebookFeatures.allOn.fileText, NotebookFeatures.path) }

    private func openModel() async -> AppModel {
        let model = AppModel(
            supportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("perch-support-\(UUID().uuidString)"),
            configuration: PerchConfiguration(ownerID: "me")
        )
        model.open(root: root, engine: nil)
        await model.reload(force: true)
        addTeardownBlock { await model.close() }
        return model
    }

    // MARK: The switch

    func testTheModelPublishesTheSwitchAfterEachScan() async throws {
        let model = await openModel()
        XCTAssertEqual(model.features, .off)
        try turnOn()
        await model.reload(force: true)
        XCTAssertEqual(model.features, .allOn)
    }

    func testTurningOnWritesTheFileForEveryDevice() async throws {
        let model = await openModel()
        model.turnOnNotebookFeatures()
        XCTAssertEqual(read(NotebookFeatures.path), NotebookFeatures.allOn.fileText)
        XCTAssertEqual(model.features, .allOn)
        await model.reload(force: true)
        XCTAssertEqual(model.features, .allOn)
    }

    // MARK: New folders

    func testNewFolderIsKeptWithAMarkerAndShows() async throws {
        let model = await openModel()
        XCTAssertEqual(model.createFolder(named: " Ideas ", in: "Personal"), "Personal/Ideas")
        XCTAssertEqual(read("Personal/Ideas/.gitkeep"), "")
        await model.reload(force: true)
        XCTAssertTrue(FolderListing(files: model.files, path: "Personal").folders.contains { $0.path == "Personal/Ideas" })
        XCTAssertEqual(model.route, .folder("Personal/Ideas"), "The new folder opens")

        XCTAssertNil(model.createFolder(named: "Ideas", in: "Personal"), "It exists")
        XCTAssertNil(model.createFolder(named: "a/b", in: ""))
        XCTAssertNil(model.createFolder(named: ".trash", in: ""))
        XCTAssertEqual(model.createFolder(named: "Top", in: ""), "Top")
        XCTAssertTrue(exists("Top/.gitkeep"))
    }

    // MARK: Moving

    func testMoveIsRefusedWhileTheSwitchIsOff() async throws {
        let model = await openModel()
        XCTAssertFalse(model.move("Personal/Rules.md", toFolder: "Archive"))
        XCTAssertTrue(exists("Personal/Rules.md"))
        XCTAssertNotNil(model.banner)
    }

    func testMovingANoteRewritesLinksAndFollowsTheOpenNote() async throws {
        try turnOn()
        let model = await openModel()
        model.route = .file("Personal/Rules.md")
        XCTAssertTrue(model.move("Personal/Rules.md", toFolder: "Archive"))
        XCTAssertEqual(read("Archive/Rules.md"), "# Rules\n")
        XCTAssertFalse(exists("Personal/Rules.md"))
        XCTAssertEqual(read("Personal/Links.md"), "See [[Rules]] and [[Archive/Rules]].\n", "The path link follows; the title link still resolves")
        XCTAssertEqual(model.route, .file("Archive/Rules.md"))
        XCTAssertEqual(model.nav.notesFile, "Archive/Rules.md")
        XCTAssertEqual(model.lastRename?.from, "Personal/Rules.md")
        XCTAssertEqual(model.lastRename?.to, "Archive/Rules.md")
    }

    func testMovingAFolderTakesItsFilesAndTheirLinksAlong() async throws {
        try turnOn()
        let model = await openModel()
        model.route = .file("Projects/Alpha/One.md")
        var renames: [FileRename] = []
        let watching = model.$lastRename.compactMap { $0 }.sink { renames.append($0) }
        defer { watching.cancel() }
        XCTAssertTrue(model.move("Projects/Alpha", toFolder: "Archive"))
        // Every moved file is announced, then the folder, so history, Recent and tabs can follow each.
        XCTAssertEqual(renames.map(\.from), ["Projects/Alpha/One.md", "Projects/Alpha"])
        XCTAssertEqual(renames.map(\.to), ["Archive/Alpha/One.md", "Archive/Alpha"])
        XCTAssertEqual(Set(renames.map(\.serial)).count, 2, "Each one counts as a change")
        XCTAssertEqual(read("Archive/Alpha/One.md"), "one\n")
        XCTAssertFalse(exists("Projects/Alpha"))
        XCTAssertEqual(read("Personal/Index.md"), "Start at [[Archive/Alpha/One]].\n")
        XCTAssertEqual(model.route, .file("Archive/Alpha/One.md"))
        XCTAssertEqual(model.lastRename?.from, "Projects/Alpha")
        XCTAssertEqual(model.lastRename?.to, "Archive/Alpha")
    }

    func testMoveRefusesTakenHiddenAndSelfDestinations() async throws {
        try turnOn()
        try write("other\n", "Archive/Rules.md")
        let model = await openModel()
        XCTAssertFalse(model.move("Personal/Rules.md", toFolder: "Archive"))
        XCTAssertEqual(read("Personal/Rules.md"), "# Rules\n")
        XCTAssertFalse(model.move("Personal/Rules.md", toFolder: ".trash"))
        XCTAssertFalse(model.move("Projects", toFolder: "Projects/Alpha"))
        XCTAssertFalse(model.move("Personal/Rules.md", toFolder: "Personal"), "Already there")
        XCTAssertTrue(exists("Projects/Alpha/One.md"))
    }

    // MARK: Renaming, on the same path as moving

    func testRenameRewritesTitleAndPathLinks() async throws {
        let model = await openModel()
        XCTAssertTrue(model.rename("Personal/Rules.md", to: "Shed Rules"))
        XCTAssertEqual(read("Personal/Links.md"), "See [[Shed Rules]] and [[Personal/Shed Rules]].\n")
    }

    func testCaseOnlyRenameWorks() async throws {
        let model = await openModel()
        XCTAssertTrue(model.rename("Personal/Rules.md", to: "rules"))
        let names = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Personal").path)
        XCTAssertTrue(names.contains("rules.md"))
        XCTAssertFalse(names.contains("Rules.md"))
    }

    // MARK: The trash

    func testDeleteIsPermanentWhileTheTrashIsOff() async throws {
        let model = await openModel()
        model.deleteFile("Personal/Rules.md")
        XCTAssertFalse(exists("Personal/Rules.md"))
        XCTAssertFalse(exists(".trash"))
    }

    func testDeleteMovesToTheTrashAndRestoreBringsItBack() async throws {
        try turnOn()
        let model = await openModel()
        model.route = .file("Personal/Rules.md")
        model.deleteFile("Personal/Rules.md")
        XCTAssertFalse(exists("Personal/Rules.md"))
        XCTAssertEqual(model.route, .folder("Personal"), "The note gives way to its folder")
        await model.reload(force: true)
        let entry = try XCTUnwrap(model.trashEntries.first)
        XCTAssertEqual(entry.title, "Rules")
        XCTAssertEqual(entry.who, "me")
        XCTAssertEqual(entry.originalFolder, "Personal")
        XCTAssertTrue(entry.folder.hasPrefix(".trash/"))
        XCTAssertFalse(model.files.contains { $0.path == "Personal/Rules.md" })
        XCTAssertEqual(read("Personal/Links.md"), "See [[Rules]] and [[Personal/Rules]].\n", "Links to a trashed note are left alone")

        model.restore(entry)
        XCTAssertEqual(read("Personal/Rules.md"), "# Rules\n")
        await model.reload(force: true)
        XCTAssertTrue(model.trashEntries.isEmpty)
    }

    func testDeletingAFolderMovesItWholeAndClosesWhatWasOpenInside() async throws {
        try turnOn()
        let model = await openModel()
        model.route = .file("Projects/Alpha/One.md")
        model.deleteFile("Projects/Alpha")
        XCTAssertFalse(exists("Projects/Alpha"))
        XCTAssertNotEqual(model.route, .file("Projects/Alpha/One.md"))
        await model.reload(force: true)
        XCTAssertEqual(model.trashEntries.first?.title, "Alpha")
        XCTAssertEqual(model.trashEntries.first?.isFolder, true)
    }

    func testDeleteForeverAndEmptyTrash() async throws {
        try turnOn()
        let model = await openModel()
        model.deleteFile("Personal/Rules.md")
        model.deleteFile("Personal/Index.md")
        await model.reload(force: true)
        XCTAssertEqual(model.trashEntries.count, 2)
        model.deleteForever(try XCTUnwrap(model.trashEntries.first))
        await model.reload(force: true)
        XCTAssertEqual(model.trashEntries.count, 1)
        model.emptyTrash()
        await model.reload(force: true)
        XCTAssertTrue(model.trashEntries.isEmpty)
        XCTAssertFalse(exists(".trash"))
    }

    func testOpeningPurgesOldTrashOnlyWhileTheTrashIsOn() async throws {
        try write("old\n", ".trash/2020-01-01 120000 me/Old.md")
        var model = await openModel()
        XCTAssertTrue(exists(".trash/2020-01-01 120000 me/Old.md"), "The trash is off: nothing is purged")
        model.close()

        try turnOn()
        model = await openModel()
        XCTAssertFalse(exists(".trash/2020-01-01 120000 me"))
    }

    func testHiddenFilesStayOutOfTheTree() async throws {
        try turnOn()
        let model = await openModel()
        model.deleteFile("Personal/Rules.md")
        await model.reload(force: true)
        XCTAssertFalse(FolderListing(files: model.files, path: "").folders.contains { $0.name.hasPrefix(".") })
        XCTAssertTrue(model.search("Rules").allSatisfy { !$0.path.hasPrefix(".trash") })
    }
}
