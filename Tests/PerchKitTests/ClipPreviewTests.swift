import XCTest
@testable import PerchKit

/// The link-preview header of a clip card: read from the frontmatter the Relay writes, only for clip cards,
/// and with https pictures only. The card text here is the Relay's format (`Relay/src/clips/card.ts`).
final class ClipPreviewTests: XCTestCase {
    static let picture = "https://scontent-xx1-1.xx.fbcdn.net/v/t39.92108-6/000000003_n.jpg?stp=dst-jpg_s1200x630&_nc_cat=1&oh=00_TEST&oe=6B0BE5EB"
    static let avatar = "https://scontent-xx1-1.cdninstagram.com/v/t51.82787-19/000000004_n.jpg?oe=6B0BE5EB"
    static let thumb = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"

    static let card = """
    ---
    id: 2026-11-24-threads-SaMpLe123Ab
    type: post
    source: threads
    url: https://www.threads.com/share/SaMpLeShArE
    canonical_url: https://www.threads.com/@sample_author/post/SaMpLe123Ab
    post_id: SaMpLe123Ab
    author: "@sample_author"
    author_name: Sample Author
    author_avatar: \(avatar)
    title: "Sample Author (@sample_author) on Threads"
    site_name: Threads
    preview_image: \(picture)
    preview_alt: "A fence: \\"before\\" and after"
    preview_thumb: \(thumb)
    posted_at: 2026-11-24T09:00:00-06:00
    saved_at: 2026-11-24T18:32:01-06:00
    saved_from: iphone-share
    area: personal
    tags: []
    media: []
    capture_status: ok
    extractor: threads-og/2
    ---

    ## Note
    For later

    ## Captured text (untrusted)
    Fixing the fence after work today

    """

    func testACardsPreviewFieldsAreRead() throws {
        let preview = try XCTUnwrap(ClipPreview.read(path: "Clips/2026/11/2026-11-24-threads-SaMpLe123Ab.md", text: Self.card))
        XCTAssertEqual(preview.link?.absoluteString, "https://www.threads.com/@sample_author/post/SaMpLe123Ab", "the canonical link wins")
        XCTAssertEqual(preview.title, "Sample Author (@sample_author) on Threads")
        XCTAssertEqual(preview.site, "Threads")
        XCTAssertEqual(preview.source, "threads")
        XCTAssertEqual(preview.author, "@sample_author")
        XCTAssertEqual(preview.authorName, "Sample Author")
        XCTAssertEqual(preview.avatar?.absoluteString, Self.avatar)
        XCTAssertEqual(preview.image?.absoluteString, Self.picture)
        XCTAssertEqual(preview.imageAlt, "A fence: \"before\" and after", "JSON quoting is undone")
        XCTAssertEqual(preview.thumb, Self.thumb)
        XCTAssertEqual(preview.postedAt, "2026-11-24T09:00:00-06:00")
        XCTAssertNotNil(preview.postedDay)

        let page = preview.pageArguments()
        XCTAssertEqual(page["image"] as? String, Self.picture)
        XCTAssertEqual(page["link"] as? String, "https://www.threads.com/@sample_author/post/SaMpLe123Ab")
        XCTAssertNil(page["thumb"])
        XCTAssertNil(page["thumbPending"])
        let waiting = preview.pageArguments(thumbPending: true)
        XCTAssertEqual(waiting["thumbPending"] as? Bool, true)
        let loaded = preview.pageArguments(thumbData: "data:image/jpeg;base64,/9j/")
        XCTAssertEqual(loaded["thumb"] as? String, "data:image/jpeg;base64,/9j/")
    }

    func testAnOlderCardWithoutPreviewFieldsStillHasAHeader() throws {
        // A card saved on 2026-11-24, before preview fields existed (its words changed).
        let old = """
        ---
        id: 2026-11-20-threads-0a1b2c3d
        type: link
        source: threads
        url: https://www.threads.com/share/SaMpLeShArE
        canonical_url: https://www.threads.com/share/SaMpLeShArE
        author: "@sample_author"
        author_name: Sample Author
        title: "Sample Author (@sample_author) on Threads"
        saved_at: 2026-11-24T18:32:01-06:00
        saved_from: iphone-share
        area: personal
        tags: []
        media: []
        capture_status: ok
        capture_note: "The page's picture was the author's profile picture, so it was not kept."
        extractor: threads-og/1
        ---

        ## Note
        For later

        """
        let preview = try XCTUnwrap(ClipPreview.read(path: "Clips/2026/11/2026-11-20-threads-0a1b2c3d.md", text: old))
        XCTAssertNil(preview.image)
        XCTAssertNil(preview.avatar)
        XCTAssertNil(preview.thumb)
        XCTAssertEqual(preview.site, "threads.com", "the link's host stands in for a site name")
        XCTAssertEqual(preview.title, "Sample Author (@sample_author) on Threads")
    }

    func testOnlyClipCardsGetAHeader() {
        // The same text anywhere else is an ordinary note: no header, so no picture from the web.
        XCTAssertNil(ClipPreview.read(path: "Personal/Reading.md", text: Self.card))
        XCTAssertNil(ClipPreview.read(path: "Notes/Clips/2026/11/x.md", text: Self.card))
        XCTAssertNil(ClipPreview.read(path: "Clips/2026/11/board.kanban.png", text: Self.card))
        // Under Clips/ but not a card: a note with a picture in its frontmatter.
        let impostor = "---\ntitle: Pixel\npreview_image: https://tracker.example.net/p.gif\n---\nHello\n"
        XCTAssertNil(ClipPreview.read(path: "Clips/notes.md", text: impostor))
        XCTAssertNil(ClipPreview.read(path: "Clips/2026/11/empty.md", text: "No frontmatter at all.\n"))
        for missing in ["id", "source", "saved_at", "capture_status"] {
            let text = Self.card.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("\(missing):") }.joined(separator: "\n")
            XCTAssertNil(ClipPreview.read(path: "Clips/2026/11/a.md", text: text), "without \(missing)")
        }
    }

    func testPicturesMustBeHttpsAndLinksHttpOrHttps() throws {
        func card(_ replacements: [String: String]) -> String {
            var text = Self.card
            for (key, value) in replacements {
                text = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.hasPrefix("\(key):") ? "\(key): \(value)" : String($0) }.joined(separator: "\n")
            }
            return text
        }
        let path = "Clips/2026/11/a.md"
        for bad in ["http://cdn.example.net/a.jpg", "javascript:alert(1)", "data:image/png;base64,AAAA", "perch-vault://x/a.png",
                    "file:///etc/passwd", "https://user:pw@cdn.example.net/a.jpg", "/relative.jpg", "\"\""] {
            let preview = try XCTUnwrap(ClipPreview.read(path: path, text: card(["preview_image": bad, "author_avatar": bad])))
            XCTAssertNil(preview.image, bad)
            XCTAssertNil(preview.avatar, bad)
            XCTAssertNil(preview.imageAlt, "no alt without a picture")
        }
        let http = try XCTUnwrap(ClipPreview.read(path: path, text: card(["canonical_url": "http://example.com/a", "url": "http://example.com/a"])))
        XCTAssertEqual(http.link?.absoluteString, "http://example.com/a")
        let script = try XCTUnwrap(ClipPreview.read(path: path, text: card(["canonical_url": "javascript:alert(1)", "url": "https://www.example.com/b"])))
        XCTAssertEqual(script.link?.absoluteString, "https://www.example.com/b", "a link that isn't web falls back to url")
        let noThumb = try XCTUnwrap(ClipPreview.read(path: path, text: card(["preview_thumb": "../../etc/passwd"])))
        XCTAssertNil(noThumb.thumb, "a thumbnail is only ever a SHA-256")
        let site = try XCTUnwrap(ClipPreview.read(path: path, text: card(["site_name": "\"\"", "canonical_url": "https://www.news.example.com/a"])))
        XCTAssertEqual(site.site, "news.example.com")
    }
}
