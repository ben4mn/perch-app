import PerchKit
import XCTest

/// A clip card's link-preview header: drawn from what Swift sends (`ClipPreview`), never from a note's own
/// frontmatter, with a picture box that keeps its height, and gone without trace when its picture fails.
@MainActor
final class RenderClipCardTests: XCTestCase {
    private var page: RenderPage!

    /// 60 by 40 pixels, green: what a Relay thumbnail looks like to the page.
    static let jpeg = "/9j/2wBDAA0JCgsKCA0LCgsODg0PEyAVExISEyccHhcgLikxMC4pLSwzOko+MzZGNywtQFdBRkxOUlNSMj5aYVpQYEpRUk//2wBDAQ4ODhMREyYVFSZPNS01T09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0//wAARCAAoADwDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAT/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFgEBAQEAAAAAAAAAAAAAAAAAAAME/8QAFBEBAAAAAAAAAAAAAAAAAAAAAP/aAAwDAQACEQMRAD8AgASYwAAAAAAAAAAAAAAAAAAAAAH/2Q=="

    /// A card as the Relay writes it. `.invalid` never resolves, so its pictures fail at once and nothing leaves the machine.
    static let card = """
    ---
    id: 2026-11-24-threads-SaMpLe123Ab
    type: post
    source: threads
    canonical_url: https://www.threads.com/@sample_author/post/SaMpLe123Ab
    author: "@sample_author"
    author_name: Sample Author
    author_avatar: https://avatar.invalid/a.jpg
    title: "Sample Author (@sample_author) on Threads"
    site_name: Threads
    preview_image: https://picture.invalid/p.jpg
    preview_thumb: 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08
    saved_at: 2026-11-24T18:32:01-06:00
    capture_status: ok
    ---

    ## Note
    For later

    ## Captured text (untrusted)
    Fixing the fence after work today

    """

    static let path = "Clips/2026/11/2026-11-24-threads-SaMpLe123Ab.md"

    override func setUp() async throws {
        page = RenderPage(width: 760, vaultRoot: Checkout.fixtures)
        try await page.ready()
    }

    override func tearDown() async throws {
        page.close()
        page = nil
    }

    /// Waits until a condition in the page holds, for up to 15 seconds.
    private func waitFor(_ what: String, _ condition: String) async throws {
        let start = Date()
        while try await page.string("(\(condition))") != "true" {
            if Date().timeIntervalSince(start) > 15 { XCTFail("Timed out waiting for \(what)"); return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func preview() throws -> ClipPreview {
        try XCTUnwrap(ClipPreview.read(path: Self.path, text: Self.card))
    }

    func testTheHeaderComesFirstWithTitleBylineAndLink() async throws {
        try await page.render(Self.card, ["basePath": Self.path, "clip": try preview().pageArguments(thumbData: "data:image/jpeg;base64," + Self.jpeg)])
        let order = try await page.string("[...document.getElementById('root').children].slice(0, 3).map((el) => el.className || el.tagName).join(',')")
        XCTAssertEqual(order, "clip-card,properties,H2", "header, then the properties, then the note")
        let title = try await page.string("document.querySelector('.clip-title').textContent")
        XCTAssertEqual(title, "Sample Author (@sample_author) on Threads")
        let byline = try await page.string("document.querySelector('.clip-byline').textContent")
        XCTAssertEqual(byline, "Sample Author@sample_author\u{00B7}Threads")
        let link = try await page.string("document.querySelector('.clip-link').getAttribute('href') + ' ' + document.querySelector('.clip-link').textContent")
        XCTAssertEqual(link, "https://www.threads.com/@sample_author/post/SaMpLe123Ab threads.com/@sample_author/post/SaMpLe123Ab")

        // The thumbnail shows, in a box of fixed height, filled edge to edge.
        try await waitFor("the thumbnail", "document.querySelector('.clip-media')?.dataset.state === 'done'")
        let state = try await page.string("document.querySelector('.clip-media').dataset.state")
        XCTAssertEqual(state, "done")
        let shown = try await page.string("(() => { const img = document.querySelector('.clip-image'); const box = document.querySelector('.clip-media').getBoundingClientRect(); return [img.naturalWidth, Math.round(box.height), img.referrerPolicy].join(','); })()")
        XCTAssertEqual(shown, "60,260,no-referrer")

        // A click opens the post outside the app, and only that.
        page.clearMessages()
        _ = try await page.js("document.querySelector('.clip-image').click(); return true;")
        let opened = page.messages(ofType: "openExternal").compactMap { $0["url"] as? String }
        XCTAssertEqual(opened, ["https://www.threads.com/@sample_author/post/SaMpLe123Ab"])
        let value1 = try await page.count("body > .perch-lightbox")
        XCTAssertEqual(value1, 0)
    }

    func testAPictureThatFailsLeavesTheCardWithoutIt() async throws {
        // No thumbnail: the picture's own address is tried, fails, and its box goes. The avatar goes too.
        try await page.render(Self.card, ["basePath": Self.path, "clip": try preview().pageArguments()])
        try await waitFor("the picture to fail", "document.querySelector('.clip-media') === null && document.querySelector('.clip-avatar') === null")
        let value2 = try await page.count(".clip-card.no-image")
        XCTAssertEqual(value2, 1)
        let value3 = try await page.string("document.querySelector('.clip-title').textContent")
        XCTAssertEqual(value3, "Sample Author (@sample_author) on Threads")

        // A thumbnail that is broken falls back to the picture's address, then to nothing.
        try await page.render(Self.card, ["basePath": Self.path, "clip": try preview().pageArguments(thumbData: "data:image/jpeg;base64,AAAA")])
        try await waitFor("the fallbacks to fail", "document.querySelector('.clip-media') === null")
    }

    func testAThumbnailOnItsWayHoldsTheBoxAndLoadsNothing() async throws {
        try await page.render(Self.card, ["basePath": Self.path, "clip": try preview().pageArguments(thumbPending: true)])
        let waiting = try await page.string("(() => { const img = document.querySelector('.clip-image'); return [String(img.getAttribute('src')), document.querySelector('.clip-media').dataset.state, Math.round(document.querySelector('.clip-media').getBoundingClientRect().height)].join(','); })()")
        XCTAssertEqual(waiting, "null,loading,260", "the box is there at its height; the picture's address is not loaded yet")
        let before = try await page.int("Math.round(document.querySelector('h2').getBoundingClientRect().top)")
        // The thumbnail arrives: the same box, so the note below doesn't move.
        try await page.render(Self.card, ["basePath": Self.path, "clip": try preview().pageArguments(thumbData: "data:image/jpeg;base64," + Self.jpeg)])
        let after = try await page.int("Math.round(document.querySelector('h2').getBoundingClientRect().top)")
        XCTAssertEqual(before, after)
    }

    func testOnlyWhatSwiftSendsMakesAHeader() async throws {
        // The same card with no `clip` (an ordinary note, as far as Swift is concerned): no header, no picture.
        try await page.render(Self.card, ["basePath": "Personal/Reading.md"])
        let value4 = try await page.count(".clip-card")
        XCTAssertEqual(value4, 0)
        let value5 = try await page.count("#root img")
        XCTAssertEqual(value5, 0)
        let outside = page.requestedURLs.filter { !$0.hasPrefix("perch-app://") && !$0.hasPrefix("perch-vault://") }
        XCTAssertEqual(outside, [])

        // Values that aren't web addresses, or markup in the words, do nothing.
        try await page.render(Self.card, ["basePath": Self.path, "clip": [
            "source": "threads\"><script>", "title": "<img src=x onerror=\"window.__xss=1\">", "link": "javascript:window.__xss=2",
            "image": "http://plain.invalid/p.jpg", "avatar": "data:image/svg+xml,<svg/>", "thumb": "data:text/html,<script>window.__xss=3</script>",
        ] as [String: Any]])
        try await Task.sleep(nanoseconds: 200_000_000)
        let value6 = try await page.string("typeof window.__xss")
        XCTAssertEqual(value6, "undefined")
        let value7 = try await page.count(".clip-card img, .clip-card [href]")
        XCTAssertEqual(value7, 0, "no picture and no link")
        let value8 = try await page.string("document.querySelector('.clip-title').textContent")
        XCTAssertEqual(value8, "<img src=x onerror=\"window.__xss=1\">")
        let value9 = try await page.string("document.querySelector('.clip-card').dataset.source")
        XCTAssertEqual(value9, "threadsscript")

        // Task details (compact) never show one.
        try await page.render(Self.card, ["basePath": Self.path, "compact": true, "clip": try preview().pageArguments()])
        let value10 = try await page.count(".clip-card")
        XCTAssertEqual(value10, 0)
    }
}
