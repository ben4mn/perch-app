import XCTest
@testable import PerchKit

#if os(macOS)
/// The Mac syncs with git. A note moved on one Mac and edited on the other must end up as one file, at
/// the new path, with the edit: git's rename detection has to find the move, even for small notes.
final class GitMoveMergeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-git-move-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try shell("git init -q --bare -b main remote.git")
        try shell("git clone -q remote.git a 2>/dev/null")
        try shell("git clone -q remote.git b 2>/dev/null")
        for clone in ["a", "b"] {
            try shell("git -C \(clone) config user.name Test && git -C \(clone) config user.email t@example.com && git -C \(clone) checkout -q -b main 2>/dev/null || true")
        }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func shell(_ command: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.currentDirectoryURL = root
        try process.run()
        process.waitUntilExit()
    }

    private func vault(_ name: String) -> Vault { Vault(root: root.appendingPathComponent(name)) }
    private func sync(_ name: String) async throws -> SyncResult { try await GitCLISync(root: root.appendingPathComponent(name)).sync() }

    private func notes(_ name: String) throws -> [String] {
        try vault(name).scan().map(\.path).filter { $0.hasSuffix(".md") }
    }

    /// Both Macs start with the same notebook.
    private func start(_ files: [String: String]) async throws {
        for (path, text) in files { try vault("a").write(text, to: path) }
        _ = try await sync("a")
        _ = try await sync("b")
    }

    func testMovedOnOneMacEditedOnTheOther() async throws {
        try await start(["Notes/Plan.md": "# Plan\n\nFirst draft.\n"])
        try vault("a").move("Notes/Plan.md", to: "Archive/Plan.md")
        try vault("b").write("# Plan\n\nFirst draft.\nAdded on b.\n", to: "Notes/Plan.md")
        _ = try await sync("a")
        let result = try await sync("b")
        XCTAssertEqual(result.conflicts, [])
        XCTAssertEqual(try notes("b"), ["Archive/Plan.md"])
        XCTAssertEqual(try vault("b").read("Archive/Plan.md"), "# Plan\n\nFirst draft.\nAdded on b.\n")
        _ = try await sync("a")
        XCTAssertEqual(try notes("a"), ["Archive/Plan.md"])
        XCTAssertEqual(try vault("a").read("Archive/Plan.md"), "# Plan\n\nFirst draft.\nAdded on b.\n")
    }

    func testEditedFirstThenMovedOnTheOtherMac() async throws {
        try await start(["Notes/Plan.md": "# Plan\n"])
        try vault("b").write("# Plan\nAdded on b.\n", to: "Notes/Plan.md")
        _ = try await sync("b")
        try vault("a").move("Notes/Plan.md", to: "Archive/Big Plan.md")
        let result = try await sync("a")
        XCTAssertEqual(result.conflicts, [])
        XCTAssertEqual(try notes("a"), ["Archive/Big Plan.md"])
        XCTAssertEqual(try vault("a").read("Archive/Big Plan.md"), "# Plan\nAdded on b.\n")
    }

    func testATinyNoteMovedAndEdited() async throws {
        // One short line: the smallest note git has to follow.
        try await start(["Notes/Tiny.md": "hi\n"])
        try vault("a").move("Notes/Tiny.md", to: "Archive/Tiny.md")
        try vault("b").write("hi there, a much longer line now\n", to: "Notes/Tiny.md")
        _ = try await sync("a")
        _ = try await sync("b")
        XCTAssertEqual(try notes("b"), ["Archive/Tiny.md"])
        XCTAssertEqual(try vault("b").read("Archive/Tiny.md"), "hi there, a much longer line now\n")
    }

    // Moving a note rewrites path links inside it, so the moved copy is not quite the same file. For a
    // short note that leaves under half of it the same, and git alone no longer sees the move.
    private let linked = "# Plan\n\nSee [[Notes/Other]].\n\nOK\n"
    private let relinked = "# Plan\n\nSee [[Archive/Other]].\n\nOK\n"

    private func moveWithRewrite(on clone: String) throws {
        try vault(clone).move("Notes/Plan.md", to: "Archive/Plan.md")
        try vault(clone).move("Notes/Other.md", to: "Archive/Other.md")
        try vault(clone).write(relinked, to: "Archive/Plan.md")
    }

    func testAMoveThatAlsoRewroteTheNotesOwnLink() async throws {
        try await start(["Notes/Plan.md": linked, "Notes/Other.md": "other\n"])
        try moveWithRewrite(on: "a")
        try vault("b").write(linked.replacingOccurrences(of: "OK", with: "OK, done"), to: "Notes/Plan.md")
        _ = try await sync("a")
        let result = try await sync("b")
        XCTAssertEqual(result.conflicts, [])
        XCTAssertEqual(try notes("b"), ["Archive/Other.md", "Archive/Plan.md"])
        XCTAssertEqual(try vault("b").read("Archive/Plan.md"), relinked.replacingOccurrences(of: "OK", with: "OK, done"))
        _ = try await sync("a")
        XCTAssertEqual(try notes("a"), ["Archive/Other.md", "Archive/Plan.md"])
        XCTAssertEqual(try vault("a").read("Archive/Plan.md"), relinked.replacingOccurrences(of: "OK", with: "OK, done"))
    }

    func testAMoveHereThatRewroteTheLinkTakesTheOtherMacsEdit() async throws {
        try await start(["Notes/Plan.md": linked, "Notes/Other.md": "other\n"])
        try vault("b").write(linked.replacingOccurrences(of: "OK", with: "OK, done"), to: "Notes/Plan.md")
        _ = try await sync("b")
        try moveWithRewrite(on: "a")
        let result = try await sync("a")
        XCTAssertEqual(result.conflicts, [])
        XCTAssertEqual(try notes("a"), ["Archive/Other.md", "Archive/Plan.md"])
        XCTAssertEqual(try vault("a").read("Archive/Plan.md"), relinked.replacingOccurrences(of: "OK", with: "OK, done"))
    }

    func testAMovedNoteEditedOnTheSameLinesKeepsBothVersionsAtTheNewPath() async throws {
        try await start(["Notes/Plan.md": linked, "Notes/Other.md": "other\n"])
        try moveWithRewrite(on: "a")
        try vault("b").write(linked.replacingOccurrences(of: "See [[Notes/Other]].", with: "See [[Notes/Other]] first."), to: "Notes/Plan.md")
        _ = try await sync("a")
        let result = try await sync("b")
        XCTAssertEqual(result.conflicts, ["Archive/Plan.md"])
        XCTAssertEqual(try notes("b"), ["Archive/Other.md", "Archive/Plan.md"], "Still one note")
        let merged = try vault("b").read("Archive/Plan.md")
        XCTAssertTrue(merged.contains(":::conflict{variant=a}\nSee [[Archive/Other]].\n:::"))
        XCTAssertTrue(merged.contains(":::conflict{variant=d}\nSee [[Notes/Other]] first.\n:::"))
    }

    func testADeleteThatWasReallyANewNoteIsNotTakenForAMove() async throws {
        // Deleted for good on one Mac (no trash), and a different note added in another folder.
        try await start(["Notes/Plan.md": "# Plan\n\nFirst draft.\n"])
        try vault("a").delete("Notes/Plan.md")
        try vault("a").write("# Shopping\n\nMilk.\n", to: "Home/Shopping.md")
        try vault("b").write("# Plan\n\nFirst draft.\nAdded on b.\n", to: "Notes/Plan.md")
        _ = try await sync("a")
        _ = try await sync("b")
        XCTAssertEqual(try vault("b").read("Home/Shopping.md"), "# Shopping\n\nMilk.\n", "The new note is left alone")
        XCTAssertEqual(try vault("b").read("Notes/Plan.md"), "# Plan\n\nFirst draft.\nAdded on b.\n", "Deleted there but edited here keeps the edit")
    }

    func testTrashedOnOneMacEditedOnTheOtherKeepsTheEditInPlace() async throws {
        try await start(["Notes/Plan.md": "# Plan\n\nFirst draft.\n"])
        let trashed = ".trash/2026-12-16 164830 me/Notes/Plan.md"
        try vault("a").move("Notes/Plan.md", to: trashed)
        try vault("b").write("# Plan\n\nFirst draft.\nAdded on b.\n", to: "Notes/Plan.md")
        _ = try await sync("a")
        _ = try await sync("b")
        XCTAssertEqual(try vault("b").read("Notes/Plan.md"), "# Plan\n\nFirst draft.\nAdded on b.\n", "Deleted there but edited here keeps the edit")
        XCTAssertEqual(try vault("b").read(trashed), "# Plan\n\nFirst draft.\n", "The trashed copy is as it was deleted")
        _ = try await sync("a")
        XCTAssertEqual(try vault("a").read("Notes/Plan.md"), "# Plan\n\nFirst draft.\nAdded on b.\n")
    }

    func testTrashedHereEditedOnTheOtherMacKeepsTheEditInPlace() async throws {
        try await start(["Notes/Plan.md": "# Plan\n\nFirst draft.\n"])
        try vault("b").write("# Plan\n\nFirst draft.\nAdded on b.\n", to: "Notes/Plan.md")
        _ = try await sync("b")
        let trashed = ".trash/2026-12-16 164830 me/Notes/Plan.md"
        try vault("a").move("Notes/Plan.md", to: trashed)
        _ = try await sync("a")
        XCTAssertEqual(try vault("a").read("Notes/Plan.md"), "# Plan\n\nFirst draft.\nAdded on b.\n")
        XCTAssertEqual(try vault("a").read(trashed), "# Plan\n\nFirst draft.\n")
    }

    func testWhichLowScoreRenamesAreTrusted() {
        XCTAssertTrue(GitCLISync.isLikelyMove("Notes/Plan.md", to: "Archive/Plan.md"))
        XCTAssertTrue(GitCLISync.isLikelyMove("Notes/Plan.md", to: "Notes/Big Plan.md"))
        XCTAssertFalse(GitCLISync.isLikelyMove("Notes/Plan.md", to: "Home/Shopping.md"))
        XCTAssertFalse(GitCLISync.isLikelyMove("Notes/Plan.md", to: "Notes/Plan.kanban.md"))
        XCTAssertFalse(GitCLISync.isLikelyMove("Notes/Plan.md", to: ".trash/2026-12-16 164830 me/Notes/Plan.md"))
    }
}
#endif
