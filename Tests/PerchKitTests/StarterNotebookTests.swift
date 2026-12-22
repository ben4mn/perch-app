import XCTest
@testable import PerchKit

/// The template `scripts/new-notebook.sh` copies. The script and the Relay's side are in scripts/test_starter.py.
final class StarterNotebookTests: XCTestCase {
    private static let notebook = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Starter/notebook")

    func testPassesTheVerifierWithEveryLinkResolved() throws {
        let report = try VaultVerifier.verify(Vault(root: Self.notebook))
        XCTAssertTrue(report.passed, report.failures.map { "\($0.path): \($0.problem)" }.joined(separator: "\n"))
        XCTAssertGreaterThan(report.wikiLinks, 0)
        XCTAssertTrue(report.unresolvedLinks.isEmpty, "\(report.unresolvedLinks)")
        XCTAssertEqual(report.existingTaskFolders, [], "a file in a Tasks folder that isn't a task")
    }

    /// Its task is the public build's owner's, in the exact form the app writes, so the first save changes nothing.
    func testItsTaskIsTheOwnersAndInPerchsOwnForm() throws {
        let vault = Vault(root: Self.notebook)
        let tasks = TaskStore(vault: vault).loadAll()
        XCTAssertEqual(tasks.map(\.area), ["Personal"])
        let task = try XCTUnwrap(tasks.first)
        XCTAssertEqual(task.owner, PerchConfiguration.neutral.ownerID)
        XCTAssertEqual(TaskCodec.encode(task), try vault.read(task.path))
    }
}
