import XCTest
@testable import PerchKit
@testable import PerchUI

/// Empty folders: a folder is kept with a `.gitkeep` file, which must survive a scan, the iPhone's
/// sync and the folder lists, without ever showing as a file.
final class FolderMarkerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-marker-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private var vault: Vault { Vault(root: root.appendingPathComponent("vault")) }

    func testScanReturnsTheFolderMarkerButNotDSStore() throws {
        try vault.write("", to: "Projects/.gitkeep")
        try vault.write("x", to: "Projects/.DS_Store")
        try vault.write("# One", to: "Projects/One.md")
        let files = try vault.scan()
        XCTAssertEqual(files.map(\.path), ["Projects/.gitkeep", "Projects/One.md"])
        XCTAssertEqual(files.first?.kind, .other)
    }

    func testThePhoneKeepsAFolderMarkerItDownloads() async throws {
        FakeGitHub.reset(files: ["Empty/.gitkeep": "", "Note.md": "n"])
        let engine = phoneEngine()
        _ = try await engine.sync()
        XCTAssertTrue(vault.exists("Empty/.gitkeep"), "The empty folder comes down to the phone")

        // The next sync must not take the marker for something deleted here.
        _ = try await engine.sync()
        XCTAssertTrue(vault.exists("Empty/.gitkeep"))
        XCTAssertNotNil(FakeGitHub.headFiles["Empty/.gitkeep"], "The phone must not delete the folder from GitHub")
    }

    func testAFolderMadeOnThePhoneGoesUpAndStays() async throws {
        FakeGitHub.reset(files: ["Note.md": "n"])
        let engine = phoneEngine()
        _ = try await engine.sync()
        try vault.write("", to: "New Folder/.gitkeep")
        _ = try await engine.sync()
        XCTAssertEqual(FakeGitHub.headFiles["New Folder/.gitkeep"], "")
        let head = FakeGitHub.head
        let result = try await engine.sync()
        XCTAssertEqual(result, SyncResult(), "A settled marker stays settled")
        XCTAssertEqual(FakeGitHub.head, head)
        XCTAssertTrue(vault.exists("New Folder/.gitkeep"))
    }

    func testListingShowsAFolderHoldingOnlyAMarker() {
        let files = [
            VaultFile(path: "Projects/.gitkeep"),
            VaultFile(path: "Projects/Deep/.gitkeep"),
            VaultFile(path: "Notes/One.md"),
            VaultFile(path: "Notes/.gitkeep"),
            VaultFile(path: ".trash/2026-12-16 101010 me/Old/.gitkeep"),
            VaultFile(path: "Notes/.attachments/.gitkeep"),
        ]
        let top = FolderListing(files: files, path: "")
        XCTAssertEqual(top.folders.map(\.name), ["Notes", "Projects"], "Hidden folders never show")
        XCTAssertEqual(top.folders.map(\.itemCount), [1, 0], "A marker isn't an item")
        XCTAssertTrue(top.files.isEmpty)
        XCTAssertEqual(top.itemCount, 1)

        let projects = FolderListing(files: files, path: "Projects")
        XCTAssertEqual(projects.folders.map(\.name), ["Deep"])
        XCTAssertTrue(projects.files.isEmpty, "The marker is not listed as a file")
        XCTAssertFalse(projects.isEmpty)
        XCTAssertTrue(FolderListing(files: files, path: "Projects/Deep").isEmpty)

        let notes = FolderListing(files: files, path: "Notes")
        XCTAssertEqual(notes.files.map(\.path), ["Notes/One.md"])
        XCTAssertTrue(notes.folders.isEmpty, "An attachments folder never shows")
    }

    func testDateFilterLeavesOutAFolderWithNothingInIt() {
        let files = [VaultFile(path: "Projects/.gitkeep")]
        let filter = FolderListing.DateFilter(field: .edited, range: .week)
        XCTAssertTrue(FolderListing(files: files, path: "", filter: filter).folders.isEmpty)
    }

    func testSidebarTreeShowsAFolderHoldingOnlyAMarker() {
        let tree = FolderNode.tree(from: [
            VaultFile(path: "Projects/.gitkeep"),
            VaultFile(path: "Projects/Deep/.gitkeep"),
            VaultFile(path: ".perch/features.json"),
            VaultFile(path: ".trash/2026-12-16 101010 me/Old/.gitkeep"),
        ])
        XCTAssertEqual(tree.folders.map(\.name), ["Projects"])
        XCTAssertEqual(tree.folders.first?.folders.map(\.name), ["Deep"])
        XCTAssertEqual(tree.folders.first?.files, [])
    }

    private func phoneEngine() -> GitHubAPISync {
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
}
