import XCTest
@testable import PerchKit

/// The trash, as docs/roadmap-0.3.0.md section 4 describes it: the path is the record.
final class TrashTests: XCTestCase {
    private var root: URL!
    private var vault: Vault { Vault(root: root) }
    private var trash: Trash { Trash(vault: vault) }
    private let zone = TimeZone(identifier: "America/Chicago")!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-trash-\(UUID().uuidString)")
        try vault.write("# Plan", to: "Personal/Daily/2026-12-12.md")
        try vault.write("## L", to: "Work/Board.kanban.md")
        try vault.write("one", to: "Projects/Alpha/One.md")
        try vault.write("two", to: "Projects/Alpha/Deep/Two.md")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// 2026-12-16 16:48:30 in Chicago.
    private func date(day: Int = 16, month: Int = 12, hour: Int = 16, minute: Int = 48, second: Int = 30) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func entries() throws -> [Trash.Entry] { Trash.entries(in: try vault.scan(), timeZone: zone) }

    func testStampAndWho() {
        XCTAssertEqual(Trash.stamp(date(), timeZone: zone), "2026-12-16 164830")
        XCTAssertEqual(Trash.who("me"), "me")
        XCTAssertEqual(Trash.who("Claude Den"), "claude-den")
        XCTAssertEqual(Trash.who("!!"), "me")
        let parsed = Trash.parse("2026-12-16 164830 claude-den", timeZone: zone)
        XCTAssertEqual(parsed?.date, date())
        XCTAssertEqual(parsed?.who, "claude-den")
        XCTAssertNil(Trash.parse("2026-12-16 claude", timeZone: zone))
        XCTAssertNil(Trash.parse("2026-12-16 164830 Me", timeZone: zone), "Who is lower case")
    }

    func testAFileGoesToTheTrashUnderItsStamp() throws {
        let moved = try trash.moveToTrash("Personal/Daily/2026-12-12.md", who: "me", now: date(), timeZone: zone)
        let expected = ".trash/2026-12-16 164830 me/Personal/Daily/2026-12-12.md"
        XCTAssertEqual(moved, ["Personal/Daily/2026-12-12.md": expected])
        XCTAssertFalse(vault.exists("Personal/Daily/2026-12-12.md"))
        XCTAssertEqual(try vault.read(expected), "# Plan")
        XCTAssertEqual(VaultFile.classify(expected), .hidden)

        let entry = try XCTUnwrap(try entries().first)
        XCTAssertEqual(entry.folder, ".trash/2026-12-16 164830 me")
        XCTAssertEqual(entry.item, "Personal/Daily/2026-12-12.md")
        XCTAssertEqual(entry.title, "2026-12-12")
        XCTAssertEqual(entry.originalFolder, "Personal/Daily")
        XCTAssertEqual(entry.who, "me")
        XCTAssertEqual(entry.date, date())
        XCTAssertFalse(entry.isFolder)
    }

    func testAFolderGoesAsAWholeUnderOneStamp() throws {
        let moved = try trash.moveToTrash("Projects/Alpha", who: "me", now: date(), timeZone: zone)
        XCTAssertEqual(Set(moved.keys), ["Projects/Alpha/One.md", "Projects/Alpha/Deep/Two.md", "Projects/Alpha/.gitkeep"])
        XCTAssertFalse(vault.exists("Projects/Alpha"))
        XCTAssertEqual(try vault.read(".trash/2026-12-16 164830 me/Projects/Alpha/Deep/Two.md"), "two")
        let entry = try XCTUnwrap(try entries().first)
        XCTAssertTrue(entry.isFolder)
        XCTAssertEqual(entry.item, "Projects/Alpha")
        XCTAssertEqual(entry.title, "Alpha")
        XCTAssertEqual(entry.originalFolder, "Projects")
        XCTAssertEqual(entry.fileCount, 2, "The folder's marker is not counted")
    }

    func testRestoreBringsItBackAndRemovesTheEmptyStamp() throws {
        try trash.moveToTrash("Projects/Alpha", who: "me", now: date(), timeZone: zone)
        let entry = try XCTUnwrap(try entries().first)
        try trash.restore(entry)
        XCTAssertEqual(try vault.read("Projects/Alpha/One.md"), "one")
        XCTAssertEqual(try vault.read("Projects/Alpha/Deep/Two.md"), "two")
        XCTAssertFalse(vault.exists(".trash/2026-12-16 164830 me"))
        XCTAssertTrue(try entries().isEmpty)
    }

    func testRestoreIntoATakenPathAddsRestored() throws {
        try trash.moveToTrash("Work/Board.kanban.md", who: "me", now: date(), timeZone: zone)
        try vault.write("## New", to: "Work/Board.kanban.md")
        try trash.restore(try XCTUnwrap(try entries().first))
        XCTAssertEqual(try vault.read("Work/Board (restored).kanban.md"), "## L")
        XCTAssertEqual(try vault.read("Work/Board.kanban.md"), "## New")

        try trash.moveToTrash("Work/Board (restored).kanban.md", who: "me", now: date(second: 31), timeZone: zone)
        try vault.write("## Again", to: "Work/Board (restored).kanban.md")
        // The restore goes back to the trashed copy's own original name, which is taken again.
        try trash.restore(try XCTUnwrap(try entries().first))
        XCTAssertEqual(try vault.read("Work/Board (restored) (restored).kanban.md"), "## L")

        XCTAssertEqual(Trash.restoredPath(for: "A/Note.md", taken: { ["A/Note.md", "A/Note (restored).md"].contains($0) }), "A/Note (restored 2).md")
    }

    func testEntriesAreNewestFirst() throws {
        try trash.moveToTrash("Work/Board.kanban.md", who: "me", now: date(day: 10), timeZone: zone)
        try trash.moveToTrash("Personal/Daily/2026-12-12.md", who: "claude-den", now: date(day: 14), timeZone: zone)
        XCTAssertEqual(try entries().map(\.title), ["2026-12-12", "Board"])
        XCTAssertEqual(try entries().map(\.who), ["claude-den", "me"])
    }

    func testTwoDeletesInTheSameSecondDoNotCollide() throws {
        try trash.moveToTrash("Work/Board.kanban.md", who: "me", now: date(), timeZone: zone)
        try vault.write("## Second", to: "Work/Board.kanban.md")
        try trash.moveToTrash("Work/Board.kanban.md", who: "me", now: date(), timeZone: zone)
        XCTAssertEqual(try vault.read(".trash/2026-12-16 164830 me/Work/Board.kanban.md"), "## L")
        XCTAssertEqual(try vault.read(".trash/2026-12-16 164831 me/Work/Board.kanban.md"), "## Second")
        // Two different notes deleted in one second are two entries, not one folder.
        try trash.moveToTrash("Projects/Alpha/One.md", who: "me", now: date(), timeZone: zone)
        try trash.moveToTrash("Projects/Alpha/Deep/Two.md", who: "me", now: date(), timeZone: zone)
        XCTAssertEqual(try entries().map(\.title).sorted(), ["Board", "Board", "One", "Two"])
    }

    func testPurgeDeletesStampsMoreThanThirtyDaysOld() throws {
        try trash.moveToTrash("Work/Board.kanban.md", who: "me", now: date(day: 15, month: 11), timeZone: zone)
        try trash.moveToTrash("Personal/Daily/2026-12-12.md", who: "fig", now: date(day: 16, month: 11, hour: 0, minute: 0, second: 1), timeZone: zone)
        try vault.write("keep", to: ".trash/not a stamp/x.md")
        let purged = try trash.purge(now: date(), timeZone: zone)
        XCTAssertEqual(purged, [".trash/2026-11-15 164830 me"])
        XCTAssertFalse(vault.exists(".trash/2026-11-15 164830 me"))
        XCTAssertTrue(vault.exists(".trash/2026-11-16 000001 fig"), "Exactly 30 days old is kept")
        XCTAssertTrue(vault.exists(".trash/not a stamp/x.md"), "Nothing Perch doesn't recognise is deleted")
    }

    func testDeleteForeverAndEmpty() throws {
        try trash.moveToTrash("Work/Board.kanban.md", who: "me", now: date(day: 10), timeZone: zone)
        try trash.moveToTrash("Projects/Alpha", who: "me", now: date(day: 11), timeZone: zone)
        let board = try XCTUnwrap(try entries().first { $0.title == "Board" })
        try trash.deleteForever(board)
        XCTAssertEqual(try entries().map(\.title), ["Alpha"])
        try trash.empty()
        XCTAssertFalse(vault.exists(".trash"))
        XCTAssertTrue(vault.exists("Personal/Daily/2026-12-12.md"), "Only the trash is emptied")
    }

    func testRefusesWhatIsNotThereOrIsHidden() {
        XCTAssertThrowsError(try trash.moveToTrash("Nope.md", who: "me", now: date(), timeZone: zone))
        XCTAssertThrowsError(try trash.moveToTrash(".perch/features.json", who: "me", now: date(), timeZone: zone))
    }
}
