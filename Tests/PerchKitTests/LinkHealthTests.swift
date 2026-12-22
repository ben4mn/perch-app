import XCTest
@testable import PerchKit

/// Link Health: broken links, links that could mean more than one note, and notes nothing links to or from.
final class LinkHealthTests: XCTestCase {
    private func report(_ files: [String: String?]) -> LinkHealth {
        LinkHealth(entries: files.keys.sorted().map { (VaultFile(path: $0), files[$0] ?? nil) })
    }

    func testTheFixtureNotebook() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/link-rules.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let notebook = try XCTUnwrap(object["notebook"] as? [String: String])
        let health = report(notebook)
        XCTAssertEqual(health.broken, [.init(source: "Archive/Index.md", target: "Missing Note")])
        XCTAssertEqual(health.ambiguous, [.init(source: "Inbox.md", target: "Vision", candidates: ["Archive/VISION.md", "Notes/Vision.md"])])
        // Notes/Vision.md has no links in or out: the only [[Vision]] that could mean it is ambiguous.
        XCTAssertEqual(health.orphans, ["Notes/Vision.md"])
    }

    func testEachBrokenLinkIsListedOncePerNote() {
        let health = report([
            "A.md": "[[Gone]] and [[Gone]] and [[gone]] and [[Gone#Part]] and [[#Top]] and [[B]]",
            "B.md": "[[Gone]] `[[Also Gone]]`",
        ])
        XCTAssertEqual(health.broken, [
            .init(source: "A.md", target: "Gone"), .init(source: "A.md", target: "gone"),
            .init(source: "A.md", target: "Gone#Part"), .init(source: "B.md", target: "Gone"),
        ])
        XCTAssertEqual(health.orphans, [])
    }

    func testFoldersAndTasksAreNotBroken() {
        let health = report([
            "Projects/Plan.md": "[[Inbox]]",
            "Inbox.md": "[[Projects]]",
            "Work/Tasks/call-ana.md": "---\nid: x\n---\nCall about [[Missing Thing]]",
        ])
        XCTAssertEqual(health.broken, [.init(source: "Work/Tasks/call-ana.md", target: "Missing Thing")])
    }

    func testOrphansLeaveOutTasksClipsDailyPagesAndHiddenFiles() {
        let health = report([
            "Lonely.md": "Nothing here.",
            "Self.md": "Only [[#Top]] and [[Self]].",
            "Work/Tasks/call-ana.md": "---\nid: x\n---\nCall",
            "Clips/2026/11/2026-11-24-web-abc.md": "A clip",
            "Personal/Daily/2026-12-12.md": "A day",
            "Daily/2026-12-13.md": "Another day",
            ".trash/2026-12-01 120000 me/Old.md": "Old",
            ".perch/notes.md": "x",
            "Board.kanban.md": "## To Do\n",
            "Linked.md": "[[Lonely Not]]",
            "Target.md": "",
            "Source.md": "[[Target]]",
        ])
        XCTAssertEqual(health.orphans, ["Lonely.md", "Self.md"])
    }

    func testHiddenFilesAreNeverSources() {
        let health = report([".trash/2026-12-01 120000 me/Old.md": "[[Gone]]", "A.md": "[[B]]", "B.md": ""])
        XCTAssertEqual(health.broken, [])
        XCTAssertEqual(health.ambiguous, [])
    }

    func testTheCountsAndEmptiness() {
        let health = report(["A.md": "[[B]]", "B.md": "[[A]]"])
        XCTAssertTrue(health.isClean)
        XCTAssertEqual(health.problemCount, 0)
        let messy = report(["A.md": "[[Gone]]", "B.md": ""])
        XCTAssertFalse(messy.isClean)
        XCTAssertEqual(messy.problemCount, 2)
    }
}
