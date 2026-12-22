import XCTest
@testable import PerchKit

/// The iPhone's share inbox: what the share extension leaves as text files for the app to turn into tasks.
/// A file goes only once its task is made, so nothing shared is lost.
final class ShareInboxTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ShareInboxTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func share(_ text: String, name: String = UUID().uuidString) throws -> URL {
        let url = folder.appendingPathComponent(name + ".txt")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private var remaining: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    func testEachShareBecomesATaskAndItsFileGoes() throws {
        try share("Buy milk tomorrow", name: "a")
        try share("Read this\nhttps://example.com/post\nsecond line", name: "b")
        var made: [(String, String?)] = []
        let report = ShareInbox(directory: folder).drain { title, details in
            made.append((title, details))
            return .created
        }
        XCTAssertEqual(report.added, 2)
        XCTAssertTrue(report.kept.isEmpty)
        XCTAssertNil(report.banner)
        XCTAssertEqual(made.map(\.0).sorted(), ["Buy milk tomorrow", "Read this"])
        XCTAssertEqual(made.first { $0.0 == "Read this" }?.1, "https://example.com/post\nsecond line")
        XCTAssertNil(made.first { $0.0 == "Buy milk tomorrow" }?.1, "one line has no details")
        XCTAssertEqual(remaining, [])
    }

    func testAShareIsKeptWhenTheTaskCannotBeMade() throws {
        try share("Call the plumber", name: "a")
        let report = ShareInbox(directory: folder).drain { _, _ in .notCreated }
        XCTAssertEqual(report.added, 0)
        XCTAssertEqual(report.kept, ["a.txt": .notCreated])
        XCTAssertEqual(remaining, ["a.txt"], "the old code deleted it anyway, and the share was lost")
        XCTAssertNotNil(report.banner)

        // Next time it works, and only then does the file go.
        let later = ShareInbox(directory: folder).drain { _, _ in .created }
        XCTAssertEqual(later.added, 1)
        XCTAssertEqual(remaining, [])
    }

    func testAShareWithNoTitleIsSetAsideOnceAndNeverOffered() throws {
        try share("   \n\n  \t", name: "blank")
        var asked = 0
        let inbox = ShareInbox(directory: folder)
        let report = inbox.drain { _, _ in
            asked += 1
            return .created
        }
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(report.setAside, ["blank.txt": .emptyTitle])
        XCTAssertEqual(report.kept, [:])
        XCTAssertEqual(remaining, [ShareInbox.setAsideFolder], "out of the inbox, kept in the could-not-add list")
        XCTAssertEqual(inbox.setAside().map(\.name), ["blank.txt"])
        XCTAssertEqual(inbox.setAside().first?.problem, .emptyTitle)
        XCTAssertNotNil(report.banner)

        // It never comes back: no retry, and no banner on the next launch.
        let next = inbox.drain { _, _ in .created }
        XCTAssertEqual(next, ShareInbox.Report())
        XCTAssertNil(next.banner)
    }

    func testBlankLinesBeforeTheFirstWordsAreSkipped() throws {
        try share("\n\nhttps://example.com/a\nmore", name: "a")
        var titles: [String] = []
        _ = ShareInbox(directory: folder).drain { title, _ in
            titles.append(title)
            return .created
        }
        XCTAssertEqual(titles, ["https://example.com/a"])
    }

    func testTextThatIsNotUTF8IsKept() throws {
        let url = folder.appendingPathComponent("latin.txt")
        // 0xFF never appears in UTF-8.
        try Data([0x43, 0x61, 0x66, 0xFF, 0x65]).write(to: url)
        var asked = 0
        let report = ShareInbox(directory: folder).drain { _, _ in
            asked += 1
            return .created
        }
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(report.setAside, ["latin.txt": .notText])
        XCTAssertEqual(remaining, [ShareInbox.setAsideFolder])
        let listed = ShareInbox(directory: folder).setAside()
        XCTAssertEqual(listed.map(\.problem), [.notText])
        XCTAssertNil(listed.first?.text, "no text to show")
        XCTAssertNotNil(report.banner)
    }

    func testAShareTheAppSaysCanNeverBeATaskIsSetAsideWithItsText() throws {
        // A first line of only dates and tags ("tomorrow #Personal") leaves no title once they are read.
        try share("tomorrow #Personal\nmore", name: "tokens")
        let inbox = ShareInbox(directory: folder)
        let report = inbox.drain { _, _ in .cannotBeTask }
        XCTAssertEqual(report.setAside, ["tokens.txt": .cannotBeTask])
        XCTAssertEqual(inbox.setAside().first?.text, "tomorrow #Personal\nmore")
        XCTAssertEqual(inbox.setAside().first?.problem, .cannotBeTask)
    }

    func testDiscardingRemovesASetAsideShareForGood() throws {
        try share("  ", name: "a")
        try share("\n", name: "b")
        let inbox = ShareInbox(directory: folder)
        _ = inbox.drain { _, _ in .created }
        XCTAssertEqual(inbox.setAside().map(\.name).sorted(), ["a.txt", "b.txt"])
        inbox.discard("a.txt")
        XCTAssertEqual(inbox.setAside().map(\.name), ["b.txt"])
        inbox.discard("../b.txt")
        XCTAssertEqual(inbox.setAside().map(\.name), ["b.txt"], "only a name in the list, never a path")
        inbox.discardAllSetAside()
        XCTAssertEqual(inbox.setAside(), [])
    }

    func testOneFailureDoesNotStopTheOthers() throws {
        try share("First", name: "a")
        try share("Second", name: "b")
        try share("Third", name: "c")
        let report = ShareInbox(directory: folder).drain { title, _ in title == "Second" ? .notCreated : .created }
        XCTAssertEqual(report.added, 2)
        XCTAssertEqual(report.kept, ["b.txt": .notCreated])
        XCTAssertEqual(remaining, ["b.txt"])
    }

    func testWindowsLineEndsAreSplitToo() throws {
        try share("Title\r\nDetails here\r\n", name: "a")
        var made: [(String, String?)] = []
        _ = ShareInbox(directory: folder).drain { title, details in
            made.append((title, details))
            return .created
        }
        XCTAssertEqual(made.first?.0, "Title")
        XCTAssertEqual(made.first?.1, "Details here")
    }

    func testAMissingFolderIsNothingToDo() {
        let report = ShareInbox(directory: folder.appendingPathComponent("absent")).drain { _, _ in .created }
        XCTAssertEqual(report.added, 0)
        XCTAssertTrue(report.kept.isEmpty)
        XCTAssertNil(report.banner)
    }

    func testHiddenFilesAndFoldersAreLeftAlone() throws {
        try Data("x".utf8).write(to: folder.appendingPathComponent(".DS_Store"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        var asked = 0
        let report = ShareInbox(directory: folder).drain { _, _ in
            asked += 1
            return .created
        }
        XCTAssertEqual(asked, 0)
        XCTAssertTrue(report.kept.isEmpty)
    }

    func testTheBannerSaysHowManyAreKeptAndSetAside() {
        var report = ShareInbox.Report()
        report.kept = ["a.txt": .notCreated]
        XCTAssertEqual(report.banner, "1 shared item couldn't be added as a task yet. It is kept, and Perch tries again each time it opens.")
        report.kept = ["a.txt": .notCreated, "b.txt": .notCreated, "c.txt": .notCreated]
        XCTAssertEqual(report.banner, "3 shared items couldn't be added as tasks yet. They are kept, and Perch tries again each time it opens.")
        report.kept = [:]
        report.setAside = ["d.txt": .emptyTitle]
        XCTAssertEqual(report.banner, "1 shared item can't become a task. It is listed in Settings, Shares, to copy or discard.")
        report.setAside = ["d.txt": .emptyTitle, "e.txt": .notText]
        XCTAssertEqual(report.banner, "2 shared items can't become tasks. They are listed in Settings, Shares, to copy or discard.")
    }
}
