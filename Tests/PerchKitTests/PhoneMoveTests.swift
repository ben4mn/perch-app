import XCTest
@testable import PerchKit

/// The iPhone learns moves (docs/roadmap-0.3.0.md, section 5). A path the other side removed and this
/// side edited, plus a new path whose blob is that path's last-synced blob, is a move: the edit goes to
/// the new path, and the old path doesn't come back as a second copy.
final class PhoneMoveTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-phone-move-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private var vault: Vault { Vault(root: root.appendingPathComponent("vault")) }

    private func engine() -> GitHubAPISync {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeGitHub.self]
        return GitHubAPISync(
            configuration: .init(owner: "o", repository: "r"),
            token: "x",
            root: root.appendingPathComponent("vault"),
            stateURL: root.appendingPathComponent("state.json"),
            session: URLSession(configuration: configuration)
        )
    }

    private let plan = "# Plan\n\nFirst draft.\n"

    func testAMoveElsewhereTakesThePhonesEditAlong() async throws {
        FakeGitHub.reset(files: ["Notes/Plan.md": plan, "Notes/Other.md": "other"])
        _ = try await engine().sync()

        // A Mac moves the note while the phone edits it.
        FakeGitHub.commit(files: ["Notes/Plan.md": nil, "Archive/Plan.md": plan])
        try vault.write(plan + "Edited on the phone.\n", to: "Notes/Plan.md")
        let result = try await engine().sync()

        XCTAssertEqual(result.conflicts, [])
        XCTAssertFalse(vault.exists("Notes/Plan.md"), "The old path doesn't come back here")
        XCTAssertEqual(try vault.read("Archive/Plan.md"), plan + "Edited on the phone.\n")
        XCTAssertNil(FakeGitHub.headFiles["Notes/Plan.md"], "Nor on GitHub")
        XCTAssertEqual(FakeGitHub.headFiles["Archive/Plan.md"], plan + "Edited on the phone.\n")

        let head = FakeGitHub.head
        let settled = try await engine().sync()
        XCTAssertEqual(settled, SyncResult(), "Settled")
        XCTAssertEqual(FakeGitHub.head, head)
    }

    func testARenameElsewhereTakesThePhonesEditAlong() async throws {
        FakeGitHub.reset(files: ["Notes/Plan.md": plan])
        _ = try await engine().sync()
        FakeGitHub.commit(files: ["Notes/Plan.md": nil, "Notes/Big Plan.md": plan])
        try vault.write(plan + "More.\n", to: "Notes/Plan.md")
        _ = try await engine().sync()
        XCTAssertEqual(Set(FakeGitHub.headFiles.keys), ["Notes/Big Plan.md"])
        XCTAssertEqual(try vault.read("Notes/Big Plan.md"), plan + "More.\n")
    }

    func testAFolderMovedElsewhereKeepsTheOneEditedNote() async throws {
        FakeGitHub.reset(files: ["Projects/Alpha/One.md": "one\n", "Projects/Alpha/Two.md": "two\n", "Projects/Alpha/.gitkeep": ""])
        _ = try await engine().sync()
        FakeGitHub.commit(files: [
            "Projects/Alpha/One.md": nil, "Projects/Alpha/Two.md": nil, "Projects/Alpha/.gitkeep": nil,
            "Archive/Alpha/One.md": "one\n", "Archive/Alpha/Two.md": "two\n", "Archive/Alpha/.gitkeep": "",
        ])
        try vault.write("one, edited\n", to: "Projects/Alpha/One.md")
        _ = try await engine().sync()
        XCTAssertEqual(Set(FakeGitHub.headFiles.keys), ["Archive/Alpha/One.md", "Archive/Alpha/Two.md", "Archive/Alpha/.gitkeep"])
        XCTAssertEqual(FakeGitHub.headFiles["Archive/Alpha/One.md"], "one, edited\n")
        XCTAssertFalse(vault.exists("Projects/Alpha/One.md"))
        XCTAssertEqual(try vault.read("Archive/Alpha/Two.md"), "two\n")
    }

    func testATrashedNoteThePhoneEditedComesBackAtItsOwnPath() async throws {
        FakeGitHub.reset(files: ["Notes/Plan.md": plan])
        _ = try await engine().sync()
        let trashed = ".trash/2026-12-16 164830 me/Notes/Plan.md"
        FakeGitHub.commit(files: ["Notes/Plan.md": nil, trashed: plan])
        try vault.write(plan + "Still needed.\n", to: "Notes/Plan.md")
        _ = try await engine().sync()
        XCTAssertEqual(FakeGitHub.headFiles["Notes/Plan.md"], plan + "Still needed.\n", "Deleted elsewhere but edited here keeps the edit")
        XCTAssertEqual(FakeGitHub.headFiles[trashed], plan, "The trashed copy stays in the trash")
        XCTAssertEqual(try vault.read("Notes/Plan.md"), plan + "Still needed.\n")
    }

    func testAMoveOnThePhoneTakesAnEditElsewhereAlong() async throws {
        FakeGitHub.reset(files: ["Notes/Plan.md": plan])
        _ = try await engine().sync()
        // The phone moves the note while a Mac edits it.
        try vault.move("Notes/Plan.md", to: "Archive/Plan.md")
        FakeGitHub.commit(files: ["Notes/Plan.md": plan + "Edited on the Mac.\n"])
        _ = try await engine().sync()
        XCTAssertEqual(Set(FakeGitHub.headFiles.keys), ["Archive/Plan.md"])
        XCTAssertEqual(FakeGitHub.headFiles["Archive/Plan.md"], plan + "Edited on the Mac.\n")
        XCTAssertFalse(vault.exists("Notes/Plan.md"))
        XCTAssertEqual(try vault.read("Archive/Plan.md"), plan + "Edited on the Mac.\n")
        let head = FakeGitHub.head
        let settled = try await engine().sync()
        XCTAssertEqual(settled, SyncResult())
        XCTAssertEqual(FakeGitHub.head, head)
    }

    func testANoteTrashedOnThePhoneButEditedElsewhereKeepsTheEdit() async throws {
        FakeGitHub.reset(files: ["Notes/Plan.md": plan])
        _ = try await engine().sync()
        let trashed = ".trash/2026-12-16 164830 me/Notes/Plan.md"
        try vault.move("Notes/Plan.md", to: trashed)
        FakeGitHub.commit(files: ["Notes/Plan.md": plan + "Edited on the Mac.\n"])
        _ = try await engine().sync()
        XCTAssertEqual(FakeGitHub.headFiles["Notes/Plan.md"], plan + "Edited on the Mac.\n")
        XCTAssertEqual(FakeGitHub.headFiles[trashed], plan)
        XCTAssertEqual(try vault.read("Notes/Plan.md"), plan + "Edited on the Mac.\n")
    }

    func testAnEmptyNoteIsNeverTakenForAMove() async throws {
        // Every empty file has the same blob, so a new empty folder elsewhere is not where this note went.
        FakeGitHub.reset(files: ["Notes/Empty.md": ""])
        _ = try await engine().sync()
        FakeGitHub.commit(files: ["Notes/Empty.md": nil, "Ideas/.gitkeep": ""])
        try vault.write("Typed into the empty note.\n", to: "Notes/Empty.md")
        _ = try await engine().sync()
        XCTAssertEqual(FakeGitHub.headFiles["Notes/Empty.md"], "Typed into the empty note.\n")
        XCTAssertEqual(FakeGitHub.headFiles["Ideas/.gitkeep"], "")
    }

    func testAnInterruptedMoveIsFinishedByTheNextSync() async throws {
        FakeGitHub.reset(files: ["Notes/Plan.md": plan, "Notes/Other.md": "one"])
        _ = try await engine().sync()
        FakeGitHub.commit(files: ["Notes/Plan.md": nil, "Archive/Plan.md": plan, "Notes/Other.md": "two"])
        try vault.write(plan + "Edit.\n", to: "Notes/Plan.md")
        // The download of the other note fails partway, after the move was made here.
        FakeGitHub.brokenBlobs = [GitHubAPISync.blobID(Data("two".utf8))]
        do {
            _ = try await engine().sync()
            XCTFail("The sync should have failed")
        } catch {}
        FakeGitHub.brokenBlobs = []
        let result = try await engine().sync()
        XCTAssertEqual(result.conflicts, [])
        XCTAssertEqual(Set(FakeGitHub.headFiles.keys), ["Archive/Plan.md", "Notes/Other.md"])
        XCTAssertEqual(FakeGitHub.headFiles["Archive/Plan.md"], plan + "Edit.\n")
        XCTAssertFalse(vault.exists("Notes/Plan.md"))
    }

    func testMoveDetectionRules() {
        let b = "blob-b", c = "blob-c"
        let empty = GitHubAPISync.blobID(Data())
        // Moved there, edited here.
        var found = GitHubAPISync.moves(base: ["A.md": b], remote: ["B/A.md": b], local: ["A.md": c])
        XCTAssertEqual(found.remote, ["A.md": "B/A.md"])
        XCTAssertEqual(found.local, [:])
        // Two copies with the blob: the one with the same name wins.
        found = GitHubAPISync.moves(base: ["A.md": b], remote: ["B/A.md": b, "C/Other.md": b], local: ["A.md": c])
        XCTAssertEqual(found.remote, ["A.md": "B/A.md"])
        // Two copies, neither with the name: not a move.
        found = GitHubAPISync.moves(base: ["A.md": b], remote: ["B/X.md": b, "C/Y.md": b], local: ["A.md": c])
        XCTAssertEqual(found.remote, [:])
        // A board doesn't become a note.
        found = GitHubAPISync.moves(base: ["A.kanban.md": b], remote: ["A.md": b], local: ["A.kanban.md": c])
        XCTAssertEqual(found.remote, [:])
        // Empty files are never matched.
        found = GitHubAPISync.moves(base: ["A.md": empty], remote: ["B/A.md": empty], local: ["A.md": c])
        XCTAssertEqual(found.remote, [:])
        // Into the trash: not a move here; the edit is kept where it is.
        found = GitHubAPISync.moves(base: ["A.md": b], remote: [".trash/2026-12-16 164830 me/A.md": b], local: ["A.md": c])
        XCTAssertEqual(found.remote, [:])
        // Moved here, edited there.
        found = GitHubAPISync.moves(base: ["A.md": b], remote: ["A.md": c], local: ["B/A.md": b])
        XCTAssertEqual(found.local, ["A.md": "B/A.md"])
    }
}
