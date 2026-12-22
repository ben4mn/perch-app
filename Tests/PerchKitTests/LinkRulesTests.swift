import XCTest
@testable import PerchKit

/// Every case in Fixtures/link-rules.json, the link rules the apps share with the Relay
/// (docs/roadmap-0.3.0.md, sections 5 and 6). The Relay runs the same file in its own tests.
final class LinkRulesTests: XCTestCase {
    private struct Fixture {
        var entries: [(file: VaultFile, text: String?)]
        var parse: [[String: Any]]
        var resolve: [[String: Any]]
        var backlinks: [[String: Any]]
        var move: [[String: Any]]
    }

    private func fixture() throws -> Fixture {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/link-rules.json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let notebook = try XCTUnwrap(object["notebook"] as? [String: String])
        return Fixture(
            entries: notebook.keys.sorted().map { (VaultFile(path: $0), notebook[$0]) },
            parse: try XCTUnwrap(object["parse"] as? [[String: Any]]),
            resolve: try XCTUnwrap(object["resolve"] as? [[String: Any]]),
            backlinks: try XCTUnwrap(object["backlinks"] as? [[String: Any]]),
            move: try XCTUnwrap(object["move"] as? [[String: Any]])
        )
    }

    func testEveryParseCase() throws {
        let cases = try fixture().parse
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let text = try XCTUnwrap(item["text"] as? String)
            let expected = try XCTUnwrap(item["links"] as? [[String: Any]]).map { link in
                "\(link["target"] as? String ?? "?") | \((link["label"] as? String) ?? "nil")"
            }
            let found = WikiLinks.parse(text).map { "\($0.target) | \($0.label ?? "nil")" }
            XCTAssertEqual(found, expected, text.debugDescription)
        }
    }

    func testEveryResolveCase() throws {
        let fixture = try fixture()
        let index = LinkIndex(entries: fixture.entries)
        XCTAssertFalse(fixture.resolve.isEmpty)
        for item in fixture.resolve {
            let from = try XCTUnwrap(item["from"] as? String), target = try XCTUnwrap(item["target"] as? String)
            let expected: LinkResolution
            if let word = item["expect"] as? String {
                XCTAssertEqual(word, "missing")
                expected = .missing
            } else {
                let expect = try XCTUnwrap(item["expect"] as? [String: Any])
                if let note = expect["note"] as? String { expected = .note(note) }
                else if let folder = expect["folder"] as? String { expected = .folder(folder) }
                else { expected = .ambiguous(try XCTUnwrap(expect["ambiguous"] as? [String])) }
            }
            XCTAssertEqual(index.resolve(target, from: from), expected, "\(target) from \(from)")
        }
    }

    func testEveryBacklinksCase() throws {
        let fixture = try fixture()
        let index = LinkIndex(entries: fixture.entries)
        XCTAssertFalse(fixture.backlinks.isEmpty)
        for item in fixture.backlinks {
            let path = try XCTUnwrap(item["path"] as? String)
            XCTAssertEqual(index.backlinks(to: path), try XCTUnwrap(item["expect"] as? [String]), path)
        }
    }

    func testEveryMoveCase() throws {
        let fixture = try fixture()
        XCTAssertFalse(fixture.move.isEmpty)
        for item in fixture.move {
            let name = item["name"] as? String ?? "?"
            let moves = try XCTUnwrap(item["moves"] as? [String: String])
            let expected = try XCTUnwrap(item["expect"] as? [String: String])
            let changes = LinkRewrite.changes(for: moves, in: fixture.entries)
            XCTAssertEqual(changes.keys.sorted(), expected.keys.sorted(), name)
            for (path, text) in expected {
                XCTAssertEqual(changes[path], text, "\(name): \(path)")
            }
        }
    }

    // MARK: Beyond the fixture

    func testParseRecordsWhichSeparatorWasUsed() {
        let links = WikiLinks.parse("[[A]] [[B|b]] [[C\\|c]]")
        XCTAssertEqual(links.map(\.separator), [.bar, .bar, .escapedBar])
        XCTAssertEqual(links.map(\.target), ["A", "B", "C"])
    }

    func testAnEmptyTargetIsNotALink() {
        XCTAssertEqual(WikiLinks.parse("[[   ]] and [[ |label]]").count, 0)
    }

    func testRewriteKeepsAnEscapedSeparator() {
        XCTAssertEqual(
            WikiLinks.rewrite("| [[Old\\|shown]] | [[Old|plain]] |", from: "Old", to: "New"),
            "| [[New\\|shown]] | [[New|plain]] |"
        )
    }

    func testATitleWithAHashStillResolves() {
        let index = LinkIndex(entries: [(VaultFile(path: "Code/C# notes.md"), ""), (VaultFile(path: "Code/C.md"), "")])
        XCTAssertEqual(index.resolve("C# notes"), .note("Code/C# notes.md"))
        XCTAssertEqual(index.resolve("C#Intro"), .note("Code/C.md"))
        XCTAssertEqual(index.resolve("Code/C# notes.md"), .note("Code/C# notes.md"))
    }

    func testALinkToTheNoteItselfIsNotABacklink() {
        let index = LinkIndex(entries: [(VaultFile(path: "A.md"), "[[#Top]] and [[A]]"), (VaultFile(path: "B.md"), "[[A#Top]]")])
        XCTAssertEqual(index.resolve("#Top", from: "A.md"), .note("A.md"))
        XCTAssertEqual(index.resolve("#Top"), .missing)
        XCTAssertEqual(index.backlinks(to: "A.md"), ["B.md"])
        XCTAssertEqual(index.outgoingLinks(from: "A.md"), [])
    }

    // MARK: Moves beyond the fixture

    private func entries(_ files: [String: String?]) -> [(file: VaultFile, text: String?)] {
        files.keys.sorted().map { (VaultFile(path: $0), files[$0] ?? nil) }
    }

    func testWikiLinksKeepTheirSpacesHeadingsAndLabels() {
        let notebook = entries(["A/Old.md": "", "B.md": "[[ Old ]] [[Old #Part| Shown ]] [[a/old.md#x\\|y]] [[A/Old]]"])
        XCTAssertEqual(LinkRewrite.changes(for: ["A/Old.md": "A/New.md"], in: notebook),
                       ["B.md": "[[ New ]] [[New #Part| Shown ]] [[A/New.md#x\\|y]] [[A/New]]"])
    }

    func testACaseOnlyRenameIsATitleChange() {
        let notebook = entries(["alpha.md": "", "B.md": "[[alpha]] and [[ALPHA]]"])
        XCTAssertEqual(LinkRewrite.changes(for: ["alpha.md": "Alpha.md"], in: notebook), ["B.md": "[[Alpha]] and [[Alpha]]"])
    }

    func testALinkToItselfInAMovedNoteStays() {
        let notebook = entries(["A.md": "Back to [[#Top]].", "B.md": "x"])
        XCTAssertEqual(LinkRewrite.changes(for: ["A.md": "Sub/A2.md"], in: notebook), [:])
    }

    func testMarkdownLinksKeepTheirForm() {
        let notebook = entries([
            "Docs/My Plan.md": "",
            "Docs/Other.md": "",
            "Notes/Index.md": """
            [a](../Docs/My%20Plan.md#goals) [b](<../Docs/My Plan.md>) [c](./../Docs/Other.md?x=1 "Title")
            ![pic](../Docs/Other.md) [web](https://example.com/Docs/Other.md) [mail](mailto:a@b.c) [top](#top)
            [root](/Docs/Other.md) `[code](../Docs/Other.md)`
            """,
        ])
        let changes = LinkRewrite.changes(for: ["Docs/My Plan.md": "Docs/Big Plan.md", "Docs/Other.md": "Archive/Other Doc.md"], in: notebook)
        XCTAssertEqual(changes, ["Notes/Index.md": """
            [a](../Docs/Big%20Plan.md#goals) [b](<../Docs/Big Plan.md>) [c](<../Archive/Other Doc.md?x=1> "Title")
            ![pic](<../Archive/Other Doc.md>) [web](https://example.com/Docs/Other.md) [mail](mailto:a@b.c) [top](#top)
            [root](</Archive/Other Doc.md>) `[code](../Docs/Other.md)`
            """])
    }

    func testAMovedNotesRelativeLinksStillReachFilesThatStayed() {
        let notebook = entries([
            "Notes/Trip.md": "![map](.attachments/map.png) [list](Packing.md) [[Packing]] [gone](Nowhere.md)",
            "Notes/.attachments/map.png": nil,
            "Notes/Packing.md": "",
        ])
        XCTAssertEqual(LinkRewrite.changes(for: ["Notes/Trip.md": "Archive/2026/Trip.md"], in: notebook),
                       ["Archive/2026/Trip.md": "![map](../../Notes/.attachments/map.png) [list](../../Notes/Packing.md) [[Packing]] [gone](Nowhere.md)"])
    }

    func testADotSlashStaysWhenTheNewPathDoesNotClimb() {
        let notebook = entries(["Notes/A.md": "[b](./B.md) [c](./C.md)", "Notes/B.md": "", "Notes/C.md": ""])
        XCTAssertEqual(LinkRewrite.changes(for: ["Notes/B.md": "Notes/Sub/B.md", "Notes/C.md": "Other/C.md"], in: notebook),
                       ["Notes/A.md": "[b](./Sub/B.md) [c](../Other/C.md)"])
    }

    func testAMarkdownLinkThatStillReachesItsFileIsLeftAsWritten() {
        let notebook = entries(["Notes/A.md": "[b](./B.md) [c](../Notes/C.md)", "Notes/B.md": "", "Notes/C.md": ""])
        XCTAssertEqual(LinkRewrite.changes(for: ["Notes/A.md": "Notes/A2.md"], in: notebook), [:])
    }

    func testAFolderOnlyMovesAsAWholeIntoAnEmptyPlace() {
        let notebook = entries(["Shared/Gamma.md": "", "Archive/Old.md": "", "Inbox.md": "[[Shared]] [[Archive]]"])
        XCTAssertEqual(LinkRewrite.changes(for: ["Shared/Gamma.md": "Archive/Gamma.md"], in: notebook), [:])
        let renamed = LinkRewrite.changes(for: ["Shared/Gamma.md": "Common/Gamma.md"], in: notebook)
        XCTAssertEqual(renamed, ["Inbox.md": "[[Common]] [[Archive]]"])
    }

    func testAFolderWithAFileLeftBehindDidNotMoveAsAWhole() {
        let notebook = entries(["P/A.md": "", "P/.attachments/x.png": nil, "Inbox.md": "[[P]]"])
        XCTAssertEqual(LinkRewrite.changes(for: ["P/A.md": "Q/A.md"], in: notebook), [:])
        XCTAssertEqual(LinkRewrite.changes(for: ["P/A.md": "Q/A.md", "P/.attachments/x.png": "Q/.attachments/x.png"], in: notebook),
                       ["Inbox.md": "[[Q]]"])
    }

    // MARK: Links a move would point somewhere else (the Relay has the same cases)

    func testAPinnedLinkKeepsItsLabelAndOtherwiseShowsItsTarget() {
        let notebook = entries([
            "Projects/Alpha.md": "", "Shared/Other.md": "",
            "Shared/Gamma.md": "[[ Alpha ]] [[ Alpha | shown ]] [[alpha.md#Goals|the goals]] [[Alpha #Part]]\n\n| a | b |\n|---|---|\n| [[Alpha]] | [[Alpha|x]] |\n",
        ])
        XCTAssertEqual(LinkRewrite.changes(for: ["Shared/Other.md": "Shared/Alpha.md"], in: notebook), [
            "Shared/Gamma.md": "[[Projects/Alpha|Alpha]] [[Projects/Alpha| shown ]] [[Projects/Alpha#Goals|the goals]] [[Projects/Alpha#Part|Alpha #Part]]\n\n| a | b |\n|---|---|\n| [[Projects/Alpha\\|Alpha]] | [[Projects/Alpha|x]] |\n",
        ])
    }

    func testALinkNoPathCanPinIsLeftAsItIs() {
        // From Work/ the renamed note wins, and the only path to the old one is its title: nothing better can be written.
        let notebook = entries(["Inbox.md": "", "Work/Other.md": "", "Work/Index.md": "[[Inbox]]\n", "Home/Plan.md": "[[Inbox]]\n"])
        XCTAssertEqual(LinkRewrite.changes(for: ["Work/Other.md": "Work/Inbox.md"], in: notebook), [:])
    }

    func testASecondRenameLeavesAPinnedLinkAlone() {
        let roadmap = "Personal/Projects/Perch/Perch Roadmap.md"
        let notebook = entries([
            roadmap: "# Roadmap\n", "Personal/Gadget.md": "",
            "Personal/README.md": "| Project | Notes |\n|---|---|\n| Perch | [[Perch Roadmap]] and more |\n",
        ])
        let pinned = "| Project | Notes |\n|---|---|\n| Perch | [[Personal/Projects/Perch/Perch Roadmap\\|Perch Roadmap]] and more |\n"
        XCTAssertEqual(LinkRewrite.changes(for: ["Personal/Gadget.md": "Personal/Perch Roadmap.md"], in: notebook), ["Personal/README.md": pinned])
        let renamed = entries([roadmap: "# Roadmap\n", "Personal/Perch Roadmap.md": "", "Personal/README.md": pinned])
        XCTAssertEqual(LinkRewrite.changes(for: ["Personal/Perch Roadmap.md": "Personal/Search.md"], in: renamed), [:])
        XCTAssertEqual(LinkIndex(entries: renamed).resolve("Personal/Projects/Perch/Perch Roadmap", from: "Personal/README.md"), .note(roadmap))
    }

    func testLinkAndLinksAreTooCommonToSuggestAsMentions() {
        let index = LinkIndex(entries: entries(["Personal/Link.md": "", "Reference/Links.md": "", "Reference/Link Library.md": ""]))
        let text = "Each link here, and the links below, and the Link Library."
        XCTAssertEqual(index.mentions(in: text).map { String(text[$0.range]) }, ["Link Library"])
        XCTAssertEqual(index.resolve("Link"), .note("Personal/Link.md"), "a link written by hand still works")
    }

    func testHiddenFilesAreNeverRewritten() {
        let notebook = entries(["A.md": "", ".trash/2026-12-01 120000 me/B.md": "[[A]]"])
        XCTAssertEqual(LinkRewrite.changes(for: ["A.md": "A2.md"], in: notebook), [:])
    }

    // MARK: Links that autocomplete writes

    func testAutocompleteWritesTheTitleWhenItIsEnoughAndThePathOtherwise() {
        let index = LinkIndex(entries: [
            (VaultFile(path: "Notes/Vision.md"), ""), (VaultFile(path: "Archive/VISION.md"), ""), (VaultFile(path: "Archive/Index.md"), ""),
            (VaultFile(path: "Projects/Plan.kanban.md"), ""), (VaultFile(path: "Inbox.md"), ""),
        ])
        XCTAssertEqual(index.linkText(to: "Projects/Plan.kanban.md", from: "Inbox.md"), "[[Plan]]")
        XCTAssertEqual(index.linkText(to: "Archive/VISION.md", from: "Archive/Index.md"), "[[VISION]]", "the same folder wins")
        XCTAssertEqual(index.linkText(to: "Notes/Vision.md", from: "Archive/Index.md"), "[[Notes/Vision|Vision]]")
        XCTAssertEqual(index.linkText(to: "Notes/Vision.md", from: "Inbox.md"), "[[Notes/Vision|Vision]]")
    }
}
