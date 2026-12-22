import XCTest
@testable import PerchKit

/// Recent: the notes, boards and whiteboards viewed on this device, and those edited anywhere.
final class RecentItemsTests: XCTestCase {
    func testTheNewestViewComesFirst() {
        var recent = RecentItems()
        recent.view("Personal/A.md")
        recent.view("Work/Plan.kanban.md")
        recent.view("Work/Sketch.excalidraw")
        recent.view("Personal/A.md")
        XCTAssertEqual(recent.viewed, ["Personal/A.md", "Work/Sketch.excalidraw", "Work/Plan.kanban.md"])
    }

    func testOnlyNotesBoardsAndWhiteboards() {
        var recent = RecentItems()
        recent.view("Personal/Tasks/Water plants tper0001.md")
        recent.view(".trash/2026-12-16 164830 me/Personal/A.md")
        recent.view(".perch/features.json")
        recent.view("Personal/.attachments/abc.png")
        recent.view("Personal/data.csv")
        recent.view("")
        XCTAssertEqual(recent.viewed, [])
    }

    func testThirtyAtMost() {
        var recent = RecentItems()
        for index in 0..<45 { recent.view("Notes/\(index).md") }
        XCTAssertEqual(recent.viewed.count, RecentItems.limit)
        XCTAssertEqual(RecentItems.limit, 30)
        XCTAssertEqual(recent.viewed.first, "Notes/44.md")
        XCTAssertEqual(recent.viewed.last, "Notes/15.md")
    }

    func testRenamesAndMovesAreFollowed() {
        var recent = RecentItems(viewed: ["Personal/A.md", "Personal/Daily/B.md", "Personally/C.md"])
        recent.renamed(from: "Personal/A.md", to: "Personal/Z.md")
        XCTAssertEqual(recent.viewed, ["Personal/Z.md", "Personal/Daily/B.md", "Personally/C.md"])
        recent.renamed(from: "Personal", to: "Home")
        XCTAssertEqual(recent.viewed, ["Home/Z.md", "Home/Daily/B.md", "Personally/C.md"])
    }

    func testAMoveIntoTheTrashDropsTheEntry() {
        var recent = RecentItems(viewed: ["Personal/A.md", "Personal/B.md"])
        recent.renamed(from: "Personal/A.md", to: ".trash/2026-12-16 164830 me/Personal/A.md")
        XCTAssertEqual(recent.viewed, ["Personal/B.md"])
    }

    func testARenameOntoAnotherEntryLeavesOne() {
        var recent = RecentItems(viewed: ["Personal/B.md", "Personal/A.md"])
        recent.renamed(from: "Personal/A.md", to: "Personal/B.md")
        XCTAssertEqual(recent.viewed, ["Personal/B.md"])
    }

    func testDeletedFilesAreDropped() {
        var recent = RecentItems(viewed: ["Personal/A.md", "Personal/B.md", "Work/C.md"])
        recent.prune(keeping: [VaultFile(path: "Personal/B.md"), VaultFile(path: "Work/D.md")])
        XCTAssertEqual(recent.viewed, ["Personal/B.md"])
    }

    func testNothingIsDroppedBeforeTheNotebookHasLoaded() {
        var recent = RecentItems(viewed: ["Personal/A.md"])
        recent.prune(keeping: [])
        XCTAssertEqual(recent.viewed, ["Personal/A.md"])
    }

    func testTheViewedListLeavesOutWhatIsShowing() {
        let recent = RecentItems(viewed: ["Personal/A.md", "Personal/B.md", "Work/C.md"])
        XCTAssertEqual(recent.viewedFiles(excluding: "Personal/A.md", limit: 5).map(\.path), ["Personal/B.md", "Work/C.md"])
        XCTAssertEqual(recent.viewedFiles(excluding: nil, limit: 2).map(\.path), ["Personal/A.md", "Personal/B.md"])
        XCTAssertEqual(recent.viewedFiles(excluding: nil, limit: 2).map(\.title), ["A", "B"])
    }

    func testEditedIsNewestFirstFromEveryDevice() {
        let day: TimeInterval = 86_400
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let files = [
            VaultFile(path: "Personal/Old.md", modified: now, edited: now.addingTimeInterval(-9 * day)),
            // Edited on another device: Git's date, newer than this copy on disk.
            VaultFile(path: "Work/Plan.kanban.md", modified: now.addingTimeInterval(-20 * day), edited: now.addingTimeInterval(-1 * day)),
            VaultFile(path: "Work/Sketch.excalidraw", modified: now.addingTimeInterval(-2 * day)),
            VaultFile(path: "Personal/New.md", modified: now),
            VaultFile(path: "Personal/Tasks/Water tper0001.md", modified: now),
            VaultFile(path: ".trash/2026-12-16 164830 me/Personal/Gone.md", modified: now),
            VaultFile(path: ".perch/features.json", modified: now),
            VaultFile(path: "Personal/.attachments/a.png", modified: now),
            VaultFile(path: "Personal/Undated.md"),
        ]
        XCTAssertEqual(RecentItems.edited(files, limit: 10).map(\.path),
                       ["Personal/New.md", "Work/Plan.kanban.md", "Work/Sketch.excalidraw", "Personal/Old.md"])
        XCTAssertEqual(RecentItems.edited(files, limit: 2).map(\.path), ["Personal/New.md", "Work/Plan.kanban.md"])
    }

    func testItIsKeptInUserDefaults() throws {
        let suite = "perch-recent-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(RecentItems.load(from: defaults), RecentItems())
        RecentItems(viewed: ["Personal/A.md", "Work/Plan.kanban.md"]).save(to: defaults)
        XCTAssertEqual(RecentItems.load(from: defaults).viewed, ["Personal/A.md", "Work/Plan.kanban.md"])
        // Something odd saved by hand is put right on the way in.
        defaults.set(["Personal/Tasks/x tper0001.md", "Personal/A.md", "Personal/A.md", ".trash/x/A.md"], forKey: RecentItems.key)
        XCTAssertEqual(RecentItems.load(from: defaults).viewed, ["Personal/A.md"])
    }
}
