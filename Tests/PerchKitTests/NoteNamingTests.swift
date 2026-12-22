import XCTest
@testable import PerchKit

/// Titles typed on create and rename: no doubled `.md`, and a warning when another note has the name.
final class NoteNamingTests: XCTestCase {
    func testATypedMdIsTakenOffHoweverItIsWritten() {
        XCTAssertEqual(NoteNaming.cleanTitle("Imaginarium.md"), "Imaginarium")
        XCTAssertEqual(NoteNaming.cleanTitle("Imaginarium.md.md"), "Imaginarium")
        XCTAssertEqual(NoteNaming.cleanTitle("  Imaginarium.MD.Md "), "Imaginarium")
        XCTAssertEqual(NoteNaming.cleanTitle("Imaginarium .md"), "Imaginarium")
        XCTAssertEqual(NoteNaming.cleanTitle("Notes.md.txt"), "Notes.md.txt")
        XCTAssertEqual(NoteNaming.cleanTitle("Readme md"), "Readme md")
        XCTAssertEqual(NoteNaming.cleanTitle(".md"), "")
        XCTAssertEqual(NoteNaming.cleanTitle("Plan"), "Plan")
    }

    func testABoardOrWhiteboardLosesItsOwnSuffixToo() {
        XCTAssertEqual(NoteNaming.cleanTitle("Plan.kanban.md", suffix: ".kanban.md"), "Plan")
        XCTAssertEqual(NoteNaming.cleanTitle("Plan.md", suffix: ".kanban.md"), "Plan")
        XCTAssertEqual(NoteNaming.cleanTitle("Sketch.excalidraw", suffix: ".excalidraw"), "Sketch")
        XCTAssertEqual(NoteNaming.cleanTitle("Sketch.excalidraw.md", suffix: ".excalidraw"), "Sketch")
    }

    func testANewNoteFromALinkNeverGetsTwoMds() {
        XCTAssertEqual(WikiLinks.pathForNewNote(target: "Imaginarium.md.md", besideNoteIn: "Ideas"), "Ideas/Imaginarium.md")
        XCTAssertEqual(WikiLinks.pathForNewNote(target: "Sub/Plan.MD", besideNoteIn: ""), "Sub/Plan.md")
        XCTAssertNil(WikiLinks.pathForNewNote(target: ".md.md", besideNoteIn: ""))
    }

    func testDoubledSuffixesAreFound() {
        let files = ["Ideas/Imaginarium.md.md", "Ideas/Imaginarium.md", "Plan.kanban.md.md", "Shout.MD.md", "Fine.md", ".trash/x/Old.md.md"].map { VaultFile(path: $0) }
        XCTAssertEqual(NoteNaming.doubledSuffixes(in: files), ["Ideas/Imaginarium.md.md", "Plan.kanban.md.md", "Shout.MD.md"])
    }

    private var index: LinkIndex {
        LinkIndex(entries: [
            (VaultFile(path: "Notes/Vision.md"), ""),
            (VaultFile(path: "Archive/VISION.md"), ""),
            (VaultFile(path: "Projects/Alpha.md"), "---\naliases:\n  - Project A\n---\n"),
            (VaultFile(path: "Inbox.md"), ""),
            (VaultFile(path: ".trash/2026-12-01 120000 me/Old Thing.md"), ""),
        ])
    }

    func testOtherNotesWithTheNameAreFoundCaseIgnored() {
        XCTAssertEqual(NoteNaming.othersNamed("vision", besides: "Notes/Vision.md", in: index), ["Archive/VISION.md"])
        XCTAssertEqual(NoteNaming.othersNamed("VISION", besides: nil, in: index), ["Archive/VISION.md", "Notes/Vision.md"])
        XCTAssertEqual(NoteNaming.othersNamed("project a", besides: "Inbox.md", in: index), ["Projects/Alpha.md"])
        XCTAssertEqual(NoteNaming.othersNamed("Old Thing", besides: nil, in: index), [], "the trash is never a clash")
        XCTAssertEqual(NoteNaming.othersNamed("Alpha", besides: "Projects/Alpha.md", in: index), [])
    }

    func testTheWarningNamesTheOtherNote() {
        XCTAssertEqual(
            NoteNaming.duplicateWarning(for: "VISION", besides: "Notes/Vision.md", in: index),
            "Another note is called VISION (Archive/VISION.md). Links that meant it still go to it. New links to this title will ask which one you mean."
        )
        XCTAssertEqual(
            NoteNaming.duplicateWarning(for: "Project A", besides: "Inbox.md", in: index),
            "Another note has Project A as an alias (Projects/Alpha.md). Links that meant it still go to it. New links to this title will ask which one you mean."
        )
        XCTAssertEqual(
            NoteNaming.duplicateWarning(for: "Vision", besides: "Inbox.md", in: index),
            "2 other notes are called Vision (Archive/VISION.md, Notes/Vision.md). Links that meant them still go to them. New links to this title will ask which one you mean."
        )
        XCTAssertNil(NoteNaming.duplicateWarning(for: "Fresh", besides: nil, in: index))
        XCTAssertNil(NoteNaming.duplicateWarning(for: "Inbox", besides: "Inbox.md", in: index))
    }

    func testALongListIsCut() {
        let many = LinkIndex(entries: (1...5).map { (VaultFile(path: "F\($0)/Same.md"), "") })
        XCTAssertEqual(
            NoteNaming.duplicateWarning(for: "Same", besides: "F1/Same.md", in: many),
            "4 other notes are called Same (F2/Same.md, F3/Same.md, F4/Same.md and 1 more). Links that meant them still go to them. New links to this title will ask which one you mean."
        )
    }

    // MARK: Links in table rows

    func testATableRowIsFound() {
        let text = "Intro | not a table\n\n| Name | Note |\n|---|---|\n| [[A]] | x |\nB | y\n\nAfter\n" as NSString
        func row(_ needle: String) -> Bool { TableLinks.isTableRow(at: text.range(of: needle).location, in: text) }
        XCTAssertFalse(row("Intro"))
        XCTAssertTrue(row("| Name"))
        XCTAssertTrue(row("|---"))
        XCTAssertTrue(row("[[A]]"))
        XCTAssertTrue(row("B | y"))
        XCTAssertFalse(row("After"))
        XCTAssertFalse(TableLinks.isTableRow(at: text.length, in: text))
    }

    func testALineWithBarsButNoRuleIsNotATable() {
        let text = "a | b\nc | d\n" as NSString
        XCTAssertFalse(TableLinks.isTableRow(at: 0, in: text))
    }

    func testALinkInATableRowEscapesItsBar() {
        XCTAssertEqual(TableLinks.fitting("[[Archive/VISION|VISION]]"), "[[Archive/VISION\\|VISION]]")
        XCTAssertEqual(TableLinks.fitting("[[A\\|b]]"), "[[A\\|b]]")
        XCTAssertEqual(TableLinks.fitting("[[A]]"), "[[A]]")
        XCTAssertEqual(TableLinks.fitting("x | [[A|b|c]] | `[[C|d]]`"), "x | [[A\\|b\\|c]] | `[[C|d]]`")
    }
}
