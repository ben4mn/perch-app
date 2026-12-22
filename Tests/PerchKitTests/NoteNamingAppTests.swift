import XCTest
@testable import PerchKit
@testable import PerchUI

/// The title checks as the apps run them: through AppModel, on a notebook on disk.
@MainActor
final class NoteNamingAppTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-naming-\(UUID().uuidString)")
        for folder in ["Personal", "Archive"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try "# Rules\n".write(to: root.appendingPathComponent("Personal/Rules.md"), atomically: true, encoding: .utf8)
        try "Old vision\n".write(to: root.appendingPathComponent("Archive/VISION.md"), atomically: true, encoding: .utf8)
        try "Draft\n".write(to: root.appendingPathComponent("Archive/New Note.md"), atomically: true, encoding: .utf8)
        try "See [[Rules]] and [[Gone]].\n".write(to: root.appendingPathComponent("Personal/Inbox.md"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func openModel() async -> AppModel {
        let model = AppModel(supportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("perch-support-\(UUID().uuidString)"))
        model.open(root: root, engine: nil)
        await model.reload(force: true)
        addTeardownBlock { await model.close() }
        return model
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    func testARenameTypedWithMdIsSavedWithoutIt() async {
        let model = await openModel()
        XCTAssertTrue(model.rename("Personal/Rules.md", to: "Shed Rules.md.MD"))
        XCTAssertTrue(exists("Personal/Shed Rules.md"))
        XCTAssertFalse(exists("Personal/Shed Rules.md.md"))
        XCTAssertFalse(exists("Personal/Shed Rules.md.MD.md"))
    }

    func testRenamingToTheSameTitleWithMdChangesNothing() async {
        let model = await openModel()
        XCTAssertFalse(model.rename("Personal/Rules.md", to: "Rules.md"))
        XCTAssertTrue(exists("Personal/Rules.md"))
        XCTAssertNil(model.banner)
    }

    func testARenameToATakenTitleWarnsButStillRenames() async {
        let model = await openModel()
        XCTAssertTrue(model.rename("Personal/Rules.md", to: "Vision"))
        XCTAssertTrue(exists("Personal/Vision.md"))
        XCTAssertEqual(model.banner, "Another note is called VISION (Archive/VISION.md). Links that meant it still go to it. New links to this title will ask which one you mean.")
    }

    func testARenameToAFreeTitleSaysNothing() async {
        let model = await openModel()
        XCTAssertTrue(model.rename("Personal/Rules.md", to: "House Rules"))
        XCTAssertNil(model.banner)
    }

    func testANewNoteSkipsANameTakenAnywhere() async {
        let model = await openModel()
        XCTAssertEqual(model.createNote(in: "Personal"), "Personal/New Note 2.md")
        await model.reload(force: true)
        XCTAssertEqual(model.createNote(in: "Archive"), "Archive/New Note 3.md")
    }

    func testLinkHealthReadsTheLoadedNotebook() async {
        let model = await openModel()
        let health = model.linkHealth()
        XCTAssertEqual(health.broken, [.init(source: "Personal/Inbox.md", target: "Gone")])
        XCTAssertEqual(health.orphans, ["Archive/New Note.md", "Archive/VISION.md"])
    }
}
