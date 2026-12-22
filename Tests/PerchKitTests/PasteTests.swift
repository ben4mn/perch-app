import Foundation
import ImageIO
import PerchKit
import XCTest

/// Pasting into a note: what each kind of copy turns into. The HTML here is the shape each app puts on the
/// clipboard (cut down to what matters), so a change that breaks one app's paste shows up by name.
final class HTMLToMarkdownTests: XCTestCase {
    func testWebPageStructure() {
        let html = """
        <meta charset='utf-8'><h2 style="font-size: 24px;">Plan</h2>
        <p>Use <strong>bold</strong>, <em>italic</em> and <a href="https://x.test/page">a link</a>.</p>
        <ul>
          <li>One</li>
          <li>Two
            <ul><li>Two point one</li></ul>
          </li>
        </ul>
        <ol start="3"><li>Third</li><li>Fourth</li></ol>
        <blockquote><p>Quoted line</p></blockquote>
        <pre><code class="language-swift">let a = 1 &lt; 2
        print(a)
        </code></pre>
        <hr>
        <p>The end</p>
        <script>bad()</script>
        """
        XCTAssertEqual(HTMLToMarkdown.convert(html), """
        ## Plan

        Use **bold**, *italic* and [a link](https://x.test/page).

        - One
        - Two
          - Two point one

        3. Third
        4. Fourth

        > Quoted line

        ```swift
        let a = 1 < 2
        print(a)
        ```

        ---

        The end
        """)
    }

    /// Chrome, Edge, Slack, Teams, Google Docs and VS Code start every copy with an unclosed `<meta charset>`.
    /// The old converter took that as the start of a block to remove and removed the rest, so the paste was empty.
    func testACopyThatStartsWithAMetaTagKeepsEverything() {
        XCTAssertEqual(HTMLToMarkdown.convert("<meta charset='utf-8'><p>Hello from a web page, <b>bold</b>.</p>"),
                       "Hello from a web page, **bold**.")
        XCTAssertEqual(HTMLToMarkdown.convert("<html><head><meta charset=\"utf-8\"><title>Page</title></head><body><p>Body</p></body></html>"), "Body")
    }

    func testSourceIndentationNeverBecomesACodeBlock() {
        let html = "<div>\n    <p>\n        Hello\n        world\n    </p>\n</div>"
        XCTAssertEqual(HTMLToMarkdown.convert(html), "Hello world")
    }

    /// Google Docs wraps the whole copy in `<b style="font-weight:normal">` and marks bold and italic on spans.
    func testGoogleDocs() {
        let span = "font-size:11pt;font-family:Arial,sans-serif;color:#000000;background-color:transparent;font-variant:normal;text-decoration:none;vertical-align:baseline;white-space:pre;white-space:pre-wrap;"
        let html = """
        <meta charset="utf-8"><b style="font-weight:normal;" id="docs-internal-guid-1a2b3c"><h1 dir="ltr" style="line-height:1.38;margin-top:20pt;"><span style="font-size:20pt;font-weight:400;font-style:normal;">Weekly update</span></h1><p dir="ltr" style="line-height:1.38;margin-top:0pt;margin-bottom:0pt;"><span style="\(span)font-weight:400;font-style:normal;">Plain then </span><span style="\(span)font-weight:700;font-style:normal;">bold</span><span style="\(span)font-weight:400;font-style:normal;"> and </span><span style="\(span)font-weight:400;font-style:italic;">italic</span><span style="\(span)font-weight:400;font-style:normal;">.</span></p><ul style="margin-top:0;margin-bottom:0;padding-inline-start:48px;"><li dir="ltr" style="list-style-type:disc;font-size:11pt;" aria-level="1"><p dir="ltr" style="line-height:1.38;" role="presentation"><span style="\(span)font-weight:400;">First</span></p></li><li dir="ltr" style="list-style-type:circle;font-size:11pt;" aria-level="2"><p dir="ltr" style="line-height:1.38;" role="presentation"><span style="\(span)font-weight:400;">Nested</span></p></li><li dir="ltr" style="list-style-type:disc;font-size:11pt;" aria-level="1"><p dir="ltr" role="presentation"><a href="https://www.google.com/url?q=https://x.test&amp;sa=D" style="text-decoration:none;"><span style="\(span)color:#1155cc;font-weight:400;text-decoration:underline;-webkit-text-decoration-skip:none;">Second</span></a></p></li></ul><br /></b>
        """
        XCTAssertEqual(HTMLToMarkdown.convert(html), """
        # Weekly update

        Plain then **bold** and *italic*.

        - First
          - Nested
        - [Second](https://www.google.com/url?q=https://x.test&sa=D)
        """)
    }

    /// Word and Outlook write lists as paragraphs with `mso-list`, the bullet in a block only older browsers see.
    func testWordAndOutlookLists() {
        let html = """
        <html xmlns:o="urn:schemas-microsoft-com:office:office"><head><style><!-- p.MsoNormal {margin:0in;} --></style><!--[if gte mso 9]><xml><o:OfficeDocumentSettings></o:OfficeDocumentSettings></xml><![endif]--></head><body lang=EN-US>
        <!--StartFragment--><p class=MsoNormal><b><span style='font-size:12.0pt'>Agenda<o:p></o:p></span></b></p>
        <p class=MsoListParagraphCxSpFirst style='margin-left:.5in;text-indent:-.25in;mso-list:l0 level1 lfo1'><![if !supportLists]><span style='font-family:Symbol'><span style='mso-list:Ignore'>·<span style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; </span></span></span><![endif]>Budget<o:p></o:p></p>
        <p class=MsoListParagraphCxSpMiddle style='margin-left:1.0in;text-indent:-.25in;mso-list:l0 level2 lfo1'><![if !supportLists]><span style='font-family:"Courier New"'><span style='mso-list:Ignore'>o<span style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp; </span></span></span><![endif]>Travel<o:p></o:p></p>
        <p class=MsoListParagraphCxSpLast style='margin-left:.5in;text-indent:-.25in;mso-list:l0 level1 lfo1'><![if !supportLists]><span style='font-family:Symbol'><span style='mso-list:Ignore'>·<span style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp; </span></span></span><![endif]>Hiring<o:p></o:p></p>
        <p class=MsoNormal><o:p>&nbsp;</o:p></p>
        <p class=MsoListParagraph style='text-indent:-.25in;mso-list:l1 level1 lfo2'><span style='mso-list:Ignore'>1.<span style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp; </span></span>Open the file<o:p></o:p></p>
        <p class=MsoListParagraph style='text-indent:-.25in;mso-list:l1 level1 lfo2'><span style='mso-list:Ignore'>2.<span style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp; </span></span>Save it<o:p></o:p></p>
        <p class=MsoNormal>Thanks,<o:p></o:p></p><!--EndFragment--></body></html>
        """
        XCTAssertEqual(HTMLToMarkdown.convert(html), """
        **Agenda**

        - Budget
          - Travel
        - Hiring

        1. Open the file
        2. Save it

        Thanks,
        """)
    }

    /// Excel's copy: a table with styles, conditional comments, empty cells and right-aligned numbers.
    func testExcelTable() {
        let html = """
        <html xmlns:x="urn:schemas-microsoft-com:office:excel"><head><meta name=ProgId content=Excel.Sheet><style><!--table {mso-displayed-decimal-separator:"\\.";} .xl65 {font-weight:700;} --></style></head><body link="#0563C1">
        <table border=0 cellpadding=0 cellspacing=0 width=262 style='border-collapse:collapse;width:196pt'>
        <!--StartFragment-->
         <col width=87 style='width:65pt'>
         <col width=87 span=2 style='width:65pt'>
         <tr height=20 style='height:15.0pt'>
          <td height=20 class=xl65 width=87 style='height:15.0pt;width:65pt'>Region</td>
          <td class=xl65 width=87 style='width:65pt'>Q3</td>
          <td class=xl65 width=87 style='width:65pt'>Notes</td>
         </tr>
         <tr height=20 style='height:15.0pt'>
          <td height=20 style='height:15.0pt'>North</td>
          <td align=right>1,200</td>
          <td>Up | 4%</td>
         </tr>
         <tr height=20 style='height:15.0pt'>
          <td height=20 style='height:15.0pt'>South</td>
          <td align=right>950</td>
          <td></td>
         </tr>
        <!--EndFragment-->
        </table></body></html>
        """
        XCTAssertEqual(HTMLToMarkdown.convert(html), """
        | Region |    Q3 | Notes    |
        | ------ | ----: | -------- |
        | North  | 1,200 | Up \\| 4% |
        | South  |   950 |          |
        """)
    }

    func testGoogleSheetsTable() {
        let html = """
        <google-sheets-html-origin><style type="text/css"><!--td {border: 1px solid #cccccc;}--></style><table xmlns="http://www.w3.org/1999/xhtml" cellspacing="0" cellpadding="0" dir="ltr" border="1" style="table-layout:fixed;font-size:10pt;" data-sheets-root="1"><colgroup><col width="100"/><col width="100"/></colgroup><tbody><tr style="height:21px;"><td style="overflow:hidden;padding:2px 3px;font-weight:bold;" data-sheets-value="{&quot;1&quot;:2,&quot;2&quot;:&quot;Name&quot;}">Name</td><td style="overflow:hidden;padding:2px 3px;font-weight:bold;">Score</td></tr><tr style="height:21px;"><td style="overflow:hidden;">Ada</td><td style="overflow:hidden;text-align:right;">91</td></tr></tbody></table>
        """
        XCTAssertEqual(HTMLToMarkdown.convert(html), """
        | Name | Score |
        | ---- | ----: |
        | Ada  |    91 |
        """)
    }

    func testConfluenceTableWithParagraphsInCells() {
        let html = """
        <table class="confluenceTable"><colgroup><col /><col /></colgroup><tbody><tr><th class="confluenceTh"><p>Owner</p></th><th class="confluenceTh"><p>Next step</p></th></tr><tr><td class="confluenceTd"><p>Sam</p></td><td class="confluenceTd"><p>Draft the brief</p><p>Book the room</p></td></tr></tbody></table>
        """
        XCTAssertEqual(HTMLToMarkdown.convert(html), """
        | Owner | Next step                        |
        | ----- | -------------------------------- |
        | Sam   | Draft the brief<br>Book the room |
        """)
    }

    func testASingleCellIsJustItsText() {
        let html = "<table><tr><td>Just <b>this</b></td></tr></table>"
        XCTAssertEqual(HTMLToMarkdown.convert(html), "Just **this**")
    }

    /// Apple Notes and Gmail write one `<div>` per line, with `<div><br></div>` for an empty line.
    func testOneDivPerLine() {
        let html = "<div>Line one</div><div>Line two</div><div><br></div><div>After a gap</div><ul><li>Item</li></ul>"
        XCTAssertEqual(HTMLToMarkdown.convert(html), "Line one\nLine two\n\nAfter a gap\n\n- Item")
    }

    func testSlackMessage() {
        let html = """
        <meta charset='utf-8'><b data-stringify-type="bold">Heads up</b><span>: run </span><code data-stringify-type="code">make test</code><span> first.</span><br><ul data-stringify-type="unordered-list" class="p-rich_text_list"><li data-stringify-indent="0" data-stringify-border="0">Then deploy</li></ul>
        """
        XCTAssertEqual(HTMLToMarkdown.convert(html), "**Heads up**: run `make test` first.\n\n- Then deploy")
    }

    func testTaskListCheckboxes() {
        let html = """
        <ul class="contains-task-list"><li class="task-list-item"><input type="checkbox" class="task-list-item-checkbox" disabled checked> Done</li><li class="task-list-item"><input type="checkbox" class="task-list-item-checkbox" disabled> To do</li></ul>
        """
        XCTAssertEqual(HTMLToMarkdown.convert(html), "- [x] Done\n- [ ] To do")
    }

    func testLinks() {
        XCTAssertEqual(HTMLToMarkdown.convert(#"<a href="https://x.test">https://x.test</a>"#), "https://x.test")
        XCTAssertEqual(HTMLToMarkdown.convert(#"<a href="javascript:alert(1)">Click</a>"#), "Click")
        XCTAssertEqual(HTMLToMarkdown.convert(##"<a href="#section">Jump</a>"##), "Jump")
        XCTAssertEqual(HTMLToMarkdown.convert(#"<a href="https://x.test/a b">Spaced</a>"#), "[Spaced](<https://x.test/a b>)")
        XCTAssertEqual(HTMLToMarkdown.convert(#"<a href='https://x.test'><img src="https://x.test/i.png" alt="Logo"></a>"#), "[![Logo](https://x.test/i.png)](https://x.test)")
        XCTAssertEqual(HTMLToMarkdown.convert(#"Go <a href="https://x.test"> here </a>now"#), "Go [here](https://x.test) now")
    }

    func testPictureCarriedInTheHTMLIsStored() {
        var stored: [(Data, String)] = []
        let html = #"<p>Chart:</p><img src="data:image/png;base64,iVBORw0KGgo=" alt="Q3 chart"><img src="https://x.test/pixel.gif" width="1" height="1">"#
        let markdown = HTMLToMarkdown.convert(html) { data, fileExtension in
            stored.append((data, fileExtension))
            return ".attachments/abc.png"
        }
        XCTAssertEqual(markdown, "Chart:\n\n![Q3 chart](.attachments/abc.png)")
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.1, "png")
        XCTAssertEqual(stored.first?.0, Data(base64Encoded: "iVBORw0KGgo="))
        // With nowhere to store it, a picture carried in the HTML is left out rather than pasted as text.
        XCTAssertEqual(HTMLToMarkdown.convert(html), "Chart:")
    }

    func testTextThatWouldTurnIntoMarkdownIsEscaped() {
        XCTAssertEqual(HTMLToMarkdown.convert("<p># not a heading</p>"), "\\# not a heading")
        XCTAssertEqual(HTMLToMarkdown.convert("<p>5 * 3 = 15, and 2 * 2</p>"), "5 \\* 3 = 15, and 2 \\* 2")
        XCTAssertEqual(HTMLToMarkdown.convert("<p>Use the &lt;div&gt; tag</p>"), "Use the \\<div> tag")
        XCTAssertEqual(HTMLToMarkdown.convert("<p>snake_case stays, _this_ doesn't</p>"), "snake_case stays, \\_this\\_ doesn't")
        XCTAssertEqual(HTMLToMarkdown.convert("<p>A [[wiki]] look-alike</p>"), "A \\[\\[wiki]] look-alike")
        XCTAssertEqual(HTMLToMarkdown.convert("<p>Fish &amp; Chip&#8217;s &mdash; caf&eacute;</p>"), "Fish & Chip\u{2019}s \u{2014} caf\u{E9}")
    }

    func testInlineFormatsPerchKeeps() {
        let html = "<p><u>Under</u> <s>gone</s> <mark>marked</mark> H<sub>2</sub>O x<sup>2</sup> <span style=\"font-weight:bold\">heavy</span> <span style=\"text-decoration: line-through\">struck</span></p>"
        XCTAssertEqual(HTMLToMarkdown.convert(html), "<u>Under</u> ~~gone~~ ==marked== H~2~O x^2^ **heavy** ~~struck~~")
    }

    func testCodeBlocks() {
        // Inline code in a code block is not wrapped twice, and a fence is longer than any run of backticks inside.
        XCTAssertEqual(HTMLToMarkdown.convert("<pre><code>a ``` b</code></pre>"), "````\na ``` b\n````")
        XCTAssertEqual(HTMLToMarkdown.convert("<pre class=\"lang-python\">x = 1<br>y = 2</pre>"), "```python\nx = 1\ny = 2\n```")
        XCTAssertEqual(HTMLToMarkdown.convert("<p>Run <code>a`b</code></p>"), "Run ``a`b``")
    }

    /// Copied from Perch's own reader: its code blocks carry a language label and a Copy button, and wiki
    /// links are drawn as links to nowhere with the target kept aside.
    func testPerchsOwnReader() {
        let html = """
        <h2 data-line="0">Notes</h2><p data-line="2">See <a class="wikilink" href="#" data-wiki="Weeknight dal">Weeknight dal</a> and <a class="wikilink" href="#" data-wiki="Home/Recipes/Sourdough">the loaf</a>.</p><div class="code-block" data-lang="swift" data-line="4"><div class="code-head"><span class="code-lang">swift</span><button type="button" class="code-copy">Copy</button></div><pre><code class="hljs">let a = 1</code></pre></div><div class="table-wrap"><table><thead><tr><th>A</th><th style="text-align:right">B</th></tr></thead><tbody><tr><td>x</td><td style="text-align:right">2</td></tr></tbody></table></div>
        """
        XCTAssertEqual(HTMLToMarkdown.convert(html), """
        ## Notes

        See [[Weeknight dal]] and [[Home/Recipes/Sourdough|the loaf]].

        ```swift
        let a = 1
        ```

        | A   |   B |
        | --- | --: |
        | x   |   2 |
        """)
    }

    func testHeadingsDropTheirOwnBold() {
        XCTAssertEqual(HTMLToMarkdown.convert("<h3><strong>Title</strong></h3>"), "### Title")
    }

    func testRichTextExportedByTheSystem() {
        // What macOS writes when rich text (RTF) is turned into HTML.
        let html = """
        <body>
        <p style="margin: 0.0px 0.0px 0.0px 0.0px"><font face="Helvetica Neue" size="3" style="font: 12.0px 'Helvetica Neue'">Plain <b>Bold</b> and </font><font face="Helvetica" size="3" style="font: 12.0px Helvetica"><i>italic</i><a href="https://example.com"><font face="Helvetica Neue" size="3" style="font: 12.0px 'Helvetica Neue'"> link</font></a></font></p>
        <p style="margin: 0.0px 0.0px 0.0px 0.0px"><font face="Helvetica Neue" size="3" style="font: 12.0px 'Helvetica Neue'">Second line <u>under</u></font></p>
        </body>
        """
        XCTAssertEqual(HTMLToMarkdown.convert(html), "Plain **Bold** and *italic* [link](https://example.com)\n\nSecond line <u>under</u>")
    }

    func testOnlyImagesAndCodeEditorCopies() {
        XCTAssertTrue(HTMLToMarkdown.isOnlyImages(#"<meta charset='utf-8'><img src="https://x.test/cat.jpg" alt=""/>"#))
        XCTAssertFalse(HTMLToMarkdown.isOnlyImages(#"<p>A cat</p><img src="https://x.test/cat.jpg">"#))
        XCTAssertFalse(HTMLToMarkdown.isOnlyImages("<p>No pictures</p>"))

        let vscode = """
        <meta charset='utf-8'><div style="color: #cccccc;background-color: #1f1f1f;font-family: Menlo, Monaco, 'Courier New', monospace;font-weight: normal;font-size: 12px;line-height: 18px;white-space: pre;"><div><span style="color: #569cd6;font-weight: bold;"># </span><span style="color: #569cd6;font-weight: bold;">Heading</span></div><br><div><span style="color: #cccccc;">Some </span><span style="color: #cccccc;font-weight: bold;">**bold**</span></div></div>
        """
        XCTAssertTrue(HTMLToMarkdown.looksLikeCode(vscode))
        XCTAssertFalse(HTMLToMarkdown.looksLikeCode("<p>Hello <b>there</b></p>"))
        XCTAssertFalse(HTMLToMarkdown.looksLikeCode("<pre>code on a web page</pre>"))
    }

    func testMalformedHTMLNeverCrashesOrLosesText() {
        let inputs = ["<b>open", "</p>stray close", "<p>a<p>b", "<td>cell</td>", "<li>loose", "<<<>>>", "<a href=", "<!-- never closed",
                      "<table><tr><td>a<td>b<tr><td>c", "<ul><li>a<li>b</ul>", "text & more", "<img>", "<pre>", ""]
        for input in inputs { _ = HTMLToMarkdown.convert(input) }
        XCTAssertEqual(HTMLToMarkdown.convert("<p>a<p>b"), "a\n\nb")
        XCTAssertEqual(HTMLToMarkdown.convert("<ul><li>a<li>b</ul>"), "- a\n- b")
        XCTAssertEqual(HTMLToMarkdown.convert("<table><tr><td>a<td>b<tr><td>c<td>d</table>"), "| a   | b   |\n| --- | --- |\n| c   | d   |")
        XCTAssertEqual(HTMLToMarkdown.convert("text & more"), "text & more")
    }

    /// Random tag soup, seeded so a failure can be run again: the converter never crashes, and every word
    /// in the text survives.
    func testRandomHTMLKeepsEveryWord() {
        var seed: UInt64 = 46
        func next() -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(truncatingIfNeeded: seed >> 33)
        }
        let tags = ["p", "div", "b", "i", "span", "ul", "ol", "li", "table", "tr", "td", "th", "h2", "blockquote", "pre", "code", "a href=\"https://x.test\"",
                    "br", "strong", "em", "u", "s", "mark", "sub", "sup", "font", "section", "thead", "tbody", "img src=\"https://x.test/i.png\""]
        for round in 0..<400 {
            var html = ""
            var words: [String] = []
            for _ in 0..<(next() % 30 + 1) {
                switch next() % 4 {
                case 0:
                    let word = "w\(round)x\(words.count)"
                    words.append(word)
                    html += " \(word) "
                case 1: html += "<\(tags[next() % tags.count])>"
                case 2: html += "</\(tags[next() % tags.count].split(separator: " ")[0])>"
                default: html += ["&amp;", "&nbsp;", "<!-- x -->", "<", ">", "\n", "*", "_"][next() % 8]
                }
            }
            let markdown = HTMLToMarkdown.convert(html)
            for word in words { XCTAssertTrue(markdown.contains(word), "round \(round) lost \(word) from \(html)") }
        }
    }

    func testALargeTableIsQuick() {
        let rows = (0..<2000).map { "<tr><td>Row \($0)</td><td align=right>\($0 * 3)</td><td>Some longer words in this cell</td></tr>" }.joined()
        let html = "<table><tr><th>Name</th><th>Value</th><th>Words</th></tr>\(rows)</table>"
        let started = Date()
        let markdown = HTMLToMarkdown.convert(html)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(markdown.components(separatedBy: "\n").count, 2002)
    }
}

final class PasteTests: XCTestCase {
    private var stored: [(data: Data, fileExtension: String)] = []

    private func paste(_ contents: PasteboardContents, selected: String = "", files: [URL: Data] = [:]) -> PasteResult? {
        PasteMarkdown.result(for: contents, selectedText: selected, store: { data, fileExtension in
            self.stored.append((data, fileExtension))
            return ".attachments/\(self.stored.count).\(fileExtension)"
        }, readFile: { files[$0] })
    }

    func testMarkdownTextPastesAsItIs() {
        let markdown = "# Notes\n\n- one\n- **two**\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n"
        // A code editor (VS Code) puts coloured HTML beside the text: the text is what was written.
        let vscode = #"<meta charset='utf-8'><div style="font-family: Menlo, monospace;white-space: pre;"><div><span># Notes</span></div></div>"#
        XCTAssertEqual(paste(.init(plainText: markdown, html: vscode, hasRichFlavors: true))?.text, markdown)
        // A chat app's copy button puts the Markdown and the page it draws: the Markdown wins.
        let rendered = "<h1>Notes</h1><ul><li>one</li><li><strong>two</strong></li></ul><table><tr><th>a</th><th>b</th></tr><tr><td>1</td><td>2</td></tr></table>"
        XCTAssertEqual(paste(.init(plainText: markdown, html: rendered, hasRichFlavors: true))?.text, markdown)
        XCTAssertEqual(paste(.init(plainText: markdown))?.text, markdown)
    }

    func testWebPageSelectionBecomesMarkdown() {
        let result = paste(.init(plainText: "Plan\nUse bold here", html: "<h2>Plan</h2><p>Use <b>bold</b> here</p>", hasRichFlavors: true))
        XCTAssertEqual(result?.text, "## Plan\n\nUse **bold** here")
    }

    func testLineEndingsAndNonBreakingSpaces() {
        XCTAssertEqual(paste(.init(plainText: "a\r\nb\rc\u{00A0}d"))?.text, "a\nb\nc d")
    }

    func testAPictureIsAttached() {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        XCTAssertEqual(paste(.init(images: [.init(data: png, fileExtension: "png")]))?.text, "![](.attachments/1.png)")
        XCTAssertEqual(stored.first?.data, png)
    }

    func testABrowsersCopyImageIsAPicture() {
        let png = Data([1, 2, 3])
        // Chrome: the picture and an <img> in HTML. Safari: the picture and its address as text.
        XCTAssertEqual(paste(.init(html: #"<img src="https://x.test/cat.png">"#, images: [.init(data: png, fileExtension: "png")], hasRichFlavors: true))?.text,
                       "![](.attachments/1.png)")
        XCTAssertEqual(paste(.init(plainText: "https://x.test/cat.png", images: [.init(data: png, fileExtension: "png")], hasRichFlavors: true))?.text,
                       "![](.attachments/2.png)")
    }

    func testASpreadsheetsPictureOfItsCellsLosesToTheTable() {
        // Excel puts a picture of the cells beside the table. The table is what was meant.
        let result = paste(.init(plainText: "a\tb\n1\t2\n", html: "<table><tr><td>a</td><td>b</td></tr><tr><td>1</td><td>2</td></tr></table>",
                                 images: [.init(data: Data([9]), fileExtension: "png")], hasRichFlavors: true))
        XCTAssertEqual(result?.text, "| a   | b   |\n| --- | --- |\n| 1   | 2   |")
        XCTAssertTrue(stored.isEmpty)
    }

    func testTabSeparatedTextFromASpreadsheetBecomesATable() {
        // Numbers and other spreadsheets that give rich text but no HTML.
        let text = "Name\tScore\r\nAda\t91\r\nGrace\t88\r\n"
        XCTAssertEqual(paste(.init(plainText: text, richTextHTML: "<p>Name Score</p>", hasRichFlavors: true))?.text,
                       "| Name  | Score |\n| ----- | ----- |\n| Ada   | 91    |\n| Grace | 88    |")
        // Plain text with tabs from a text editor stays as it is.
        XCTAssertEqual(paste(.init(plainText: "Name\tScore\nAda\t91"))?.text, "Name\tScore\nAda\t91")
    }

    func testFilesFromFinder() {
        let image = URL(fileURLWithPath: "/Volumes/Shared/Desktop/Screen Shot.png")
        let pdf = URL(fileURLWithPath: "/Volumes/Shared/Documents/Brief v2.pdf")
        let result = paste(.init(plainText: "Screen Shot.png", fileURLs: [image, pdf], hasRichFlavors: true),
                           files: [image: Data([1]), pdf: Data([2])])
        XCTAssertEqual(result?.text, "![Screen Shot](.attachments/1.png)\n[Brief v2.pdf](.attachments/2.pdf)")
        // A file that can't be read leaves the name, as plain text.
        XCTAssertEqual(paste(.init(plainText: "Gone.png", fileURLs: [URL(fileURLWithPath: "/nowhere/Gone.png")], hasRichFlavors: true))?.text, "Gone.png")
    }

    func testOversizedFilesAreNotAttached() {
        let big = Data(count: PasteMarkdown.attachmentLimit + 1)
        let result = paste(.init(images: [.init(data: big, fileExtension: "png")]))
        XCTAssertNil(result?.text.nilIfEmpty)
        XCTAssertNotNil(result?.notice)
        XCTAssertTrue(stored.isEmpty)
    }

    func testAnAddressPastedOverSelectedWordsMakesALink() {
        XCTAssertEqual(paste(.init(plainText: "https://x.test/a"), selected: "the plan")?.text, "[the plan](https://x.test/a)")
        XCTAssertEqual(paste(.init(plainText: "https://x.test/a"))?.text, "https://x.test/a")
        XCTAssertEqual(paste(.init(plainText: "not a link"), selected: "the plan")?.text, "not a link")
        XCTAssertEqual(paste(.init(plainText: "https://x.test/a"), selected: "two\nlines")?.text, "https://x.test/a")
    }

    func testTerminalTextStaysPlain() {
        // Terminal gives rich text in a fixed-width font: nothing to convert.
        let result = paste(.init(plainText: "$ ls *.md\nnotes.md", richTextHTML: "<p><b>$ ls *.md</b><br>notes.md</p>", richTextIsMonospaced: true, hasRichFlavors: true))
        XCTAssertEqual(result?.text, "$ ls *.md\nnotes.md")
    }

    func testRichTextWithoutHTMLKeepsItsFormatting() {
        // TextEdit or Pages: rich text only, turned into HTML by the system.
        let result = paste(.init(plainText: "Plain Bold", richTextHTML: "<p>Plain <b>Bold</b></p>", hasRichFlavors: true))
        XCTAssertEqual(result?.text, "Plain **Bold**")
        // Rich text that adds nothing to the words pastes as the words.
        XCTAssertEqual(paste(.init(plainText: "a_b * c", richTextHTML: "<p>a_b * c</p>", hasRichFlavors: true))?.text, "a_b * c")
    }

    func testPicturesAreKeptInFormatsEveryAppShows() throws {
        // A TIFF (what macOS copies from Preview and many apps) becomes a PNG, a HEIC photo a JPEG.
        let tiff = try XCTUnwrap(Self.picture(type: "public.tiff"))
        let png = PastedImage(data: tiff, fileExtension: "tiff").forNotes()
        XCTAssertEqual(png.fileExtension, "png")
        XCTAssertEqual(Array(png.data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        let jpeg = PastedImage(data: try XCTUnwrap(Self.picture(type: "public.jpeg", gps: true)), fileExtension: "jpeg").forNotes()
        XCTAssertEqual(jpeg.fileExtension, "jpg")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg.data as CFData, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        XCTAssertNil(properties?[kCGImagePropertyGPSDictionary], "the photo's location is left out")
        // Bytes that aren't a picture are left alone.
        XCTAssertEqual(PastedImage(data: Data([1, 2]), fileExtension: "TIFF").forNotes().data, Data([1, 2]))
    }

    private static func picture(type: String, gps: Bool = false) -> Data? {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        guard let image = context.makeImage() else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type as CFString, 1, nil) else { return nil }
        let properties: [CFString: Any] = gps ? [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N"]] : [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        if gps {
            let check = CGImageSourceCreateWithData(out, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
            guard check?[kCGImagePropertyGPSDictionary] != nil else { return nil }
        }
        return out as Data
    }

    func testNothingToPaste() {
        XCTAssertNil(paste(.init()))
    }

    func testLooksLikeMarkdown() {
        for text in ["# Title", "Some **bold** words", "A [link](https://x.test)", "```\ncode\n```", "| a | b |\n|---|---|", "- [ ] task",
                     "- one\n- two", "1. one\n2. two"] {
            XCTAssertTrue(PasteMarkdown.looksLikeMarkdown(text), text)
        }
        for text in ["Just words", "#hashtag", "Price: 5 * 3", "- one dash", "Q3 results\nwere fine"] {
            XCTAssertFalse(PasteMarkdown.looksLikeMarkdown(text), text)
        }
    }

    func testBlockPastesGetTheirOwnLines() {
        // A table or list pasted mid-line starts and ends on lines of its own, so it still draws as one.
        let table = "| a | b |\n| --- | --- |\n| 1 | 2 |"
        XCTAssertEqual(PasteMarkdown.fitting(table, before: "Intro: ", after: " more"), "\n\n" + table + "\n\n")
        XCTAssertEqual(PasteMarkdown.fitting(table, before: "", after: "", lineAbove: "Some text"), "\n" + table)
        XCTAssertEqual(PasteMarkdown.fitting(table, before: "", after: "", lineAbove: ""), table)
        XCTAssertEqual(PasteMarkdown.fitting("just words", before: "Intro: ", after: " more"), "just words")
        XCTAssertEqual(PasteMarkdown.fitting("- one\n- two", before: "x", after: ""), "\n\n- one\n- two")
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
