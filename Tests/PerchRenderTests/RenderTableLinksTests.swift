import XCTest

/// `[[Title|text]]` inside a Markdown table. markdown-it splits a row into cells at every bare `|` before wiki
/// links are read, so the bar inside the link used to end the cell and break the row. The page now reads a
/// table row's links as links (`[[Title\|text]]`, the form GitHub needs, always worked). Only the drawing
/// changes: the note's text is never touched.
@MainActor
final class RenderTableLinksTests: XCTestCase {
    private var page: RenderPage!

    override func setUp() async throws {
        page = RenderPage()
    }

    override func tearDown() async throws {
        page.close()
    }

    private func links() async throws -> [[String]] {
        let json = try await page.string("JSON.stringify([...document.querySelectorAll('#root a.wikilink')].map((a) => [a.dataset.wiki, a.textContent, a.closest('td, th') ? a.closest('td, th').tagName : '']))")
        return try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String]] ?? []
    }

    private func cellsPerRow() async throws -> [Int] {
        try await page.js("return [...document.querySelectorAll('#root tr')].map((tr) => tr.children.length);") as? [Int] ?? []
    }

    func testALinkWithALabelStaysInItsCell() async throws {
        try await page.render("| Link | Note |\n|---|---|\n| [[Alpha|first]] | x |\n| [[Beta\\|second]] | y |\n| [[Gamma]] | z |\n", ["resolved": ["Alpha": true, "Beta": true, "Gamma": true]])
        let cells = try await cellsPerRow()
        XCTAssertEqual(cells, [2, 2, 2, 2])
        let found = try await links()
        XCTAssertEqual(found, [["Alpha", "first", "TD"], ["Beta", "second", "TD"], ["Gamma", "Gamma", "TD"]])
        let notes = try await page.string("[...document.querySelectorAll('#root td')].map((td) => td.textContent).join(',')")
        XCTAssertEqual(notes, "first,x,second,y,Gamma,z")
    }

    func testAHeaderRowAndARowWithoutOuterBars() async throws {
        try await page.render("[[Alpha|A]] | Two\n--- | ---\n[[Beta|B]] | [[Gamma|C|D]]\n")
        let cells = try await cellsPerRow()
        XCTAssertEqual(cells, [2, 2])
        let found = try await links()
        XCTAssertEqual(found, [["Alpha", "A", "TH"], ["Beta", "B", "TD"], ["Gamma", "C|D", "TD"]])
    }

    func testATableInAQuote() async throws {
        try await page.render("> | Link | Note |\n> |---|---|\n> | [[Alpha|first]] | x |\n")
        let cells = try await cellsPerRow()
        XCTAssertEqual(cells, [2, 2])
        let found = try await links()
        XCTAssertEqual(found, [["Alpha", "first", "TD"]])
    }

    func testCodeAndLinesOutsideTablesAreUntouched() async throws {
        let note = """
        Outside a table [[Alpha|first]] and `[[Beta|b]]`.

        ```
        | not | a | table |
        | --- | --- |
        | [[Alpha|first]] | x |
        ```

            | indented | code |
            | --- | --- |
            | [[Alpha|first]] | x |

        | Code | Cell |
        |---|---|
        | `[[Beta\\|b]]` | [[Alpha|first]] |
        """
        try await page.render(note)
        let found = try await links()
        XCTAssertEqual(found, [["Alpha", "first", ""], ["Alpha", "first", "TD"]])
        let code = try await page.js("return [...document.querySelectorAll('#root pre code')].map((c) => c.textContent);") as? [String] ?? []
        XCTAssertEqual(code, ["| not | a | table |\n| --- | --- |\n| [[Alpha|first]] | x |\n", "| indented | code |\n| --- | --- |\n| [[Alpha|first]] | x |\n"])
        let inline = try await page.js("return [...document.querySelectorAll('#root :not(pre) > code')].map((c) => c.textContent);") as? [String] ?? []
        XCTAssertEqual(inline, ["[[Beta|b]]", "[[Beta|b]]"])
        let cells = try await cellsPerRow()
        XCTAssertEqual(cells, [2, 2])
    }

    func testABareBarDrawsExactlyAsAnEscapedOne() async throws {
        let bare = "Before\n\n| Link | Note |\n|---|---|\n| [[Alpha|first]] | x |\n\nAfter [[Beta|b]]\n"
        let escaped = "Before\n\n| Link | Note |\n|---|---|\n| [[Alpha\\|first]] | x |\n\nAfter [[Beta|b]]\n"
        try await page.render(escaped)
        let expected = try await page.string("document.getElementById('root').innerHTML")
        try await page.startOver()
        try await page.render(bare)
        let drawn = try await page.string("document.getElementById('root').innerHTML")
        XCTAssertEqual(drawn, expected, "source lines and all")
        XCTAssertTrue(drawn.contains("data-line"))
    }
}
