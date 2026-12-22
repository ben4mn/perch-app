import XCTest
@testable import PerchKit

/// Moving a file or folder inside the notebook: what is refused, and what moves along.
final class VaultMoveTests: XCTestCase {
    private var root: URL!
    private var vault: Vault { Vault(root: root) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-move-\(UUID().uuidString)")
        for path in ["Notes/Plan.md", "Notes/Other.md", "Projects/Alpha/One.md", "Projects/Alpha/.attachments/pic.png", "Projects/Alpha/.gitkeep", "Archive/.gitkeep"] {
            try vault.write(path, to: path)
        }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func problem(_ path: String, _ destination: String) -> VaultMove.Problem? {
        do {
            try vault.checkMove(path, to: destination)
            return nil
        } catch let problem as VaultMove.Problem {
            return problem
        } catch {
            XCTFail("Unexpected error \(error)")
            return nil
        }
    }

    func testRefusesHiddenSpecialAndParentPaths() {
        XCTAssertEqual(problem("Notes/Plan.md", ".trash/Plan.md"), .notAllowed)
        XCTAssertEqual(problem("Notes/Plan.md", ".perch/Plan.md"), .notAllowed)
        XCTAssertEqual(problem("Notes/Plan.md", ".git/Plan.md"), .notAllowed)
        XCTAssertEqual(problem("Notes/Plan.md", "Notes/.attachments/Plan.md"), .notAllowed)
        XCTAssertEqual(problem("Notes/Plan.md", "../Plan.md"), .notAllowed)
        XCTAssertEqual(problem("Notes/Plan.md", "Notes/../../Plan.md"), .notAllowed)
        XCTAssertEqual(problem("Notes/Plan.md", "/tmp/Plan.md"), .notAllowed)
        XCTAssertEqual(problem("Notes/Plan.md", "Notes//Plan.md"), .notAllowed)
        XCTAssertEqual(problem("Notes/Plan.md", ""), .notAllowed)
        XCTAssertEqual(problem(".perch/features.json", "Notes/features.json"), .notAllowed, "Hidden files move only with the trash code")
    }

    func testRefusesAnExistingDestinationAndAFolderIntoItself() {
        XCTAssertEqual(problem("Notes/Plan.md", "Notes/Other.md"), .exists("Notes/Other.md"))
        XCTAssertEqual(problem("Notes/Plan.md", "Notes/other.md"), .exists("Notes/other.md"), "The Mac's disk ignores case")
        XCTAssertEqual(problem("Projects", "Projects/Alpha/Projects"), .intoItself)
        XCTAssertEqual(problem("Notes/Plan.md", "Notes/Plan.md"), .unchanged)
        XCTAssertEqual(problem("Notes/Gone.md", "Archive/Gone.md"), .missing)
        XCTAssertNil(problem("Notes/Plan.md", "Archive/Plan.md"))
        XCTAssertNil(problem("Projects/Alpha", "Archive/Alpha"))
    }

    func testCaseOnlyRenameIsAllowedAndWorks() throws {
        XCTAssertNil(problem("Notes/Plan.md", "Notes/plan.md"))
        try vault.moveItem("Notes/Plan.md", to: "Notes/plan.md")
        let names = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Notes").path)
        XCTAssertTrue(names.contains("plan.md"))
        XCTAssertFalse(names.contains("Plan.md"))
        XCTAssertEqual(try vault.read("Notes/plan.md"), "Notes/Plan.md")
    }

    func testMovingAFolderTakesEveryFileInsideAlong() throws {
        let moves = try vault.moves(for: "Projects/Alpha", to: "Archive/Alpha")
        XCTAssertEqual(moves, [
            "Projects/Alpha/One.md": "Archive/Alpha/One.md",
            "Projects/Alpha/.attachments/pic.png": "Archive/Alpha/.attachments/pic.png",
            "Projects/Alpha/.gitkeep": "Archive/Alpha/.gitkeep",
        ])
        try vault.moveItem("Projects/Alpha", to: "Archive/Alpha")
        XCTAssertEqual(try vault.read("Archive/Alpha/One.md"), "Projects/Alpha/One.md")
        XCTAssertFalse(vault.exists("Projects/Alpha"))
        XCTAssertEqual(try vault.moves(for: "Notes/Plan.md", to: "Archive/Plan.md"), ["Notes/Plan.md": "Archive/Plan.md"])
    }

    func testMovedPathFollowsAFileOrAFolder() {
        XCTAssertEqual(VaultMove.moved("Notes/Plan.md", from: "Notes/Plan.md", to: "A/Plan.md"), "A/Plan.md")
        XCTAssertEqual(VaultMove.moved("Notes/Sub/x.md", from: "Notes", to: "Old/Notes"), "Old/Notes/Sub/x.md")
        XCTAssertNil(VaultMove.moved("NotesStuff/x.md", from: "Notes", to: "Old/Notes"))
        XCTAssertEqual(VaultMove.destination(of: "Notes/Plan.md", inFolder: "Archive"), "Archive/Plan.md")
        XCTAssertEqual(VaultMove.destination(of: "Notes/Plan.md", inFolder: ""), "Plan.md")
        XCTAssertEqual(VaultMove.destination(of: "Projects/Alpha", inFolder: "Archive"), "Archive/Alpha")
    }

    func testADragCarriesOnlyAMarkedPath() {
        XCTAssertEqual(VaultMove.path(fromDragToken: VaultMove.dragToken("Notes/Plan.md")), "Notes/Plan.md")
        XCTAssertNil(VaultMove.path(fromDragToken: "Notes/Plan.md"), "Plain text is not a move")
        XCTAssertNil(VaultMove.path(fromDragToken: "B7A1C5E2-task-id"), "Nor is a dragged task")
    }

    func testFolderNamesAreCheckedLikePaths() {
        XCTAssertEqual(VaultMove.folderName("  Ideas  "), "Ideas")
        XCTAssertNil(VaultMove.folderName(""))
        XCTAssertNil(VaultMove.folderName("a/b"))
        XCTAssertNil(VaultMove.folderName(".trash"))
        XCTAssertNil(VaultMove.folderName(".."))
        XCTAssertNil(VaultMove.folderName(".hidden"))
    }
}
