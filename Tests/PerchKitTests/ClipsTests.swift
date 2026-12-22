import ImageIO
import XCTest
@testable import PerchKit

/// Clips sent to the Relay: the envelope (the contract shared with the Relay's tests), the media, the outbox
/// that keeps a clip until the Relay has it, and the uploader. No test here reads the Keychain or reaches a
/// Relay: the network is a stub, and the Keychain is the in-memory `FakeKeychain`.
final class ClipEnvelopeTests: XCTestCase {
    private func fixture() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures/clip-envelope.json")
        return try Data(contentsOf: url)
    }

    private func object(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    func testTheSharedFixtureDecodes() throws {
        let envelope = try ClipEnvelope.decoded(from: fixture())
        XCTAssertEqual(envelope.envelopeID, "6F1D2C3B-8A4E-4F0B-9C7D-1E2F3A4B5C6D")
        XCTAssertEqual(envelope.url, "https://www.threads.com/@example/post/ABC123xyz")
        XCTAssertNil(envelope.text)
        XCTAssertEqual(envelope.note, "Worth reading later")
        XCTAssertEqual(envelope.area, .personal)
        XCTAssertEqual(envelope.savedAt, "2026-11-24T15:31:00-06:00")
        XCTAssertEqual(envelope.savedFrom, .iphoneShare)
        XCTAssertNil(envelope.page)
        XCTAssertEqual(envelope.media, [.init(sha256: "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08", mime: "image/jpeg", bytes: 4)])
    }

    func testEncodingTheFixtureGivesTheSameJSONAndNothingMore() throws {
        let data = try fixture()
        let encoded = try ClipEnvelope.decoded(from: data).encoded()
        XCTAssertEqual(try object(encoded), try object(data), "the Relay reads exactly the fields of the fixture")
        let text = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(text.contains("null"), "absent fields are left out, never sent as null")
        XCTAssertFalse(text.contains("\\/"), "slashes are not escaped")
    }

    func testTheSameEnvelopeBuiltInCodeMatchesTheFixture() throws {
        let built = ClipEnvelope(
            envelopeID: "6F1D2C3B-8A4E-4F0B-9C7D-1E2F3A4B5C6D",
            url: "https://www.threads.com/@example/post/ABC123xyz",
            note: "Worth reading later",
            area: .personal,
            savedAt: "2026-11-24T15:31:00-06:00",
            savedFrom: .iphoneShare,
            media: [.init(sha256: "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08", mime: "image/jpeg", bytes: 4)]
        )
        XCTAssertEqual(try object(built.encoded()), try object(fixture()))
    }

    func testEveryFieldOfTheContractRoundTrips() throws {
        let envelope = ClipEnvelope(
            envelopeID: "E1", url: "https://example.com/a", text: "shared text", note: "a note", area: .work,
            savedAt: "2026-11-24T23:30:00-06:00", savedFrom: .macNotch,
            page: .init(title: "A page", meta: ["description": "About it"], og: ["og:title": "A page", "og:image": "https://example.com/i.jpg"],
                        selection: "picked words", text: "the page's words"),
            media: []
        )
        let json = try object(envelope.encoded())
        XCTAssertEqual(json["saved_from"] as? String, "mac-notch")
        XCTAssertEqual(json["area"] as? String, "work")
        XCTAssertEqual((json["page"] as? NSDictionary)?["og"] as? [String: String], ["og:title": "A page", "og:image": "https://example.com/i.jpg"])
        XCTAssertNil(json["media"], "no media is left out")
        XCTAssertEqual(try ClipEnvelope.decoded(from: envelope.encoded()), envelope)
        XCTAssertEqual(ClipEnvelope.Source.macShare.rawValue, "mac-share")
    }

    func testAnEnvelopeNeedsAURLTextOrMedia() {
        func envelope(url: String? = nil, text: String? = nil, media: [ClipEnvelope.Media] = []) -> ClipEnvelope {
            ClipEnvelope(url: url, text: text, area: .personal, savedAt: "2026-11-24T15:31:00-06:00", savedFrom: .iphoneShare, media: media)
        }
        XCTAssertFalse(envelope().hasContent)
        XCTAssertFalse(envelope(url: "  ", text: "\n").hasContent)
        XCTAssertTrue(envelope(url: "https://example.com").hasContent)
        XCTAssertTrue(envelope(text: "words").hasContent)
        XCTAssertTrue(envelope(media: [.init(sha256: String(repeating: "a", count: 64), mime: "image/png", bytes: 1)]).hasContent)
        XCTAssertFalse(envelope().envelopeID.isEmpty, "a new envelope gets an ID")
        XCTAssertLessThanOrEqual(envelope().envelopeID.count, 100)
    }

    func testTheTimeCarriesItsOffsetNeverZ() throws {
        let date = Date(timeIntervalSince1970: 1_795_555_860) // 2026-11-24 21:31:00 UTC
        XCTAssertEqual(ClipEnvelope.timestamp(date, timeZone: try XCTUnwrap(TimeZone(identifier: "America/Chicago"))), "2026-11-24T15:31:00-06:00")
        XCTAssertEqual(ClipEnvelope.timestamp(date, timeZone: try XCTUnwrap(TimeZone(identifier: "UTC"))), "2026-11-24T21:31:00+00:00")
        XCTAssertEqual(ClipEnvelope.timestamp(date, timeZone: try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))), "2026-11-25T03:01:00+05:30")
    }

    func testLongTextIsCutSoTheBodyStaysUnderTheRelaysLimit() throws {
        let long = String(repeating: "\u{1F600}", count: 2_000_000)
        let envelope = ClipEnvelope(
            text: long, note: long, area: .personal, savedAt: "2026-11-24T15:31:00-06:00", savedFrom: .macNotch,
            page: .init(title: long, meta: Dictionary(uniqueKeysWithValues: (0..<500).map { ("k\($0)", long) }), selection: long, text: long)
        ).limited()
        XCTAssertLessThanOrEqual(try envelope.encoded().count, ClipEnvelope.bodyLimit)
        XCTAssertLessThanOrEqual(envelope.text?.utf8.count ?? 0, ClipEnvelope.Limits.text, "limits are in UTF-8 bytes")
        XCTAssertEqual(envelope.page?.meta?.count, ClipEnvelope.Limits.tags)
        XCTAssertTrue(long.hasPrefix(envelope.text ?? "x"))
    }

    func testCharactersOfManyBytesStillFitAndAreNeverCutInHalf() throws {
        // One family emoji is one Character of 7 scalars and 25 UTF-8 bytes. 200,000 of them is about 5 MB.
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
        XCTAssertEqual(family.count, 1)
        let text = String(repeating: family, count: 200_000)
        let envelope = ClipEnvelope.copied(text, note: nil, area: .personal, savedAt: "2026-11-24T15:31:00-06:00", savedFrom: .macNotch).limited()
        XCTAssertLessThanOrEqual(try envelope.encoded().count, ClipEnvelope.bodyLimit)
        let kept = try XCTUnwrap(envelope.text)
        XCTAssertGreaterThan(kept.count, 1000)
        XCTAssertTrue(kept.allSatisfy { $0 == Character(family) }, "only whole Characters: no family is cut in half")

        // Letters under a pile of combining marks: few Characters, many bytes.
        let piled = String(repeating: "a" + String(repeating: "\u{0301}", count: 20), count: 150_000)
        let marks = ClipEnvelope.copied(piled, note: nil, area: .personal, savedAt: "2026-11-24T15:31:00-06:00", savedFrom: .macNotch).limited()
        XCTAssertLessThanOrEqual(try marks.encoded().count, ClipEnvelope.bodyLimit)
        XCTAssertTrue(piled.hasPrefix(try XCTUnwrap(marks.text)))
    }

    func testTextThatJSONEscapesStillFits() throws {
        // A control character is one byte in the text and six in the JSON ("\u0001").
        let controls = String(repeating: "\u{0001}", count: 1_400_000)
        let envelope = ClipEnvelope.copied(controls, note: controls, area: .personal, savedAt: "2026-11-24T15:31:00-06:00", savedFrom: .macNotch).limited()
        XCTAssertLessThanOrEqual(try envelope.encoded().count, ClipEnvelope.bodyLimit)
        XCTAssertFalse(envelope.text?.isEmpty ?? true, "cut, not dropped")
    }

    func testAShortEnvelopeIsLeftAlone() throws {
        let envelope = ClipEnvelope.copied("A few words", note: "note", area: .personal, savedAt: "2026-11-24T15:31:00-06:00", savedFrom: .macNotch)
        XCTAssertEqual(envelope.limited(), envelope)
    }

    func testACopiedLinkGoesAsTheURLAndOtherTextAsText() {
        let link = ClipEnvelope.copied("  https://example.com/a?b=1 \n", note: "look", area: .work, savedAt: "2026-11-24T15:31:00-06:00", savedFrom: .macNotch)
        XCTAssertEqual(link.url, "https://example.com/a?b=1")
        XCTAssertNil(link.text)
        XCTAssertEqual(link.note, "look")
        XCTAssertEqual(link.savedFrom, .macNotch)
        let words = ClipEnvelope.copied("Some words https://example.com", note: "  ", area: .personal, savedAt: "2026-11-24T15:31:00-06:00", savedFrom: .macNotch)
        XCTAssertNil(words.url)
        XCTAssertEqual(words.text, "Some words https://example.com")
        XCTAssertNil(words.note, "a blank note is no note")
    }

    func testSafarisPreprocessingResultsBecomeThePage() {
        let page = ClipEnvelope.Page(javaScriptResults: [
            "title": "  A page title ",
            "meta": ["description": "About it", "author": 7, "": "x"],
            "og": ["og:title": "OG title", "og:image": "https://example.com/i.jpg"],
            "selection": "",
            "text": "Words on the page",
            "url": "https://example.com/page",
        ])
        XCTAssertEqual(page?.title, "A page title")
        XCTAssertEqual(page?.meta, ["description": "About it"], "only text values with a name")
        XCTAssertEqual(page?.og?["og:title"], "OG title")
        XCTAssertNil(page?.selection, "empty is left out")
        XCTAssertEqual(page?.text, "Words on the page")
        XCTAssertNil(ClipEnvelope.Page(javaScriptResults: [:]), "nothing found is no page")
        XCTAssertNil(ClipEnvelope.Page(javaScriptResults: ["title": " ", "meta": [String: String]()]))
    }

    // MARK: Safari's copy of the page

    private func pageFixture() throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures/clip-envelope-page.json"))
    }

    func testTheSharedPageFixtureNamesSafarisHTMLApartFromMedia() throws {
        let data = try pageFixture()
        let envelope = try ClipEnvelope.decoded(from: data)
        XCTAssertEqual(envelope.pageHTML, .init(sha256: "693135b7639182b296deb99c5f56836f0ac0f41bf503870421a19fe9a314384f", mime: "text/html", bytes: 4588))
        XCTAssertEqual(envelope.media, [], "the page is not media")
        XCTAssertEqual(envelope.blobs, [envelope.pageHTML!], "but it goes up as a blob")
        XCTAssertEqual(try object(envelope.encoded()), try object(data), "the Relay reads exactly the fields of the fixture")
        XCTAssertNil(try object(fixture())["page_html"], "an envelope without it leaves it out")
    }

    func testSafarisPreprocessingHTMLIsKeptOnlyWhenItFits() {
        XCTAssertEqual(ClipEnvelope.pageHTML(javaScriptResults: ["html": "<html><body>Hi</body></html>"]), "<html><body>Hi</body></html>")
        XCTAssertNil(ClipEnvelope.pageHTML(javaScriptResults: ["html": "  \n "]), "empty is no page")
        XCTAssertNil(ClipEnvelope.pageHTML(javaScriptResults: ["html": 42]))
        XCTAssertNil(ClipEnvelope.pageHTML(javaScriptResults: [:]))
        let tooLarge = String(repeating: "é", count: ClipEnvelope.Limits.pageHTML / 2 + 1)
        XCTAssertNil(ClipEnvelope.pageHTML(javaScriptResults: ["html": tooLarge]), "over the Relay's limit in bytes, it is left out, not cut")
        XCTAssertNil(ClipEnvelope.Page(javaScriptResults: ["html": "<html></html>"]), "the HTML is not part of the page's JSON")
    }
}

final class ClipMediaTests: XCTestCase {
    func testMediaIsNamedByTheHashOfItsBytes() throws {
        let media = try ClipMediaFile.prepare(Data("test".utf8), fileExtension: "jpg").get()
        XCTAssertEqual(media.sha256, "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08")
        XCTAssertEqual(media.mime, "image/jpeg")
        XCTAssertEqual(media.reference, .init(sha256: media.sha256, mime: "image/jpeg", bytes: 4), "the same as the shared fixture")
    }

    func testPicturesAreCleanedAsNotesCleanThem() throws {
        let tiff = try XCTUnwrap(Self.picture(type: "public.tiff"))
        let media = try ClipMediaFile.prepare(tiff, fileExtension: "tiff").get()
        XCTAssertEqual(media.mime, "image/png", "a TIFF becomes a PNG, as a pasted picture does")
        XCTAssertEqual(Array(media.data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        XCTAssertEqual(media.reference.bytes, media.data.count)

        let photo = try XCTUnwrap(Self.picture(type: "public.jpeg", gps: true))
        let cleaned = try ClipMediaFile.prepare(photo, fileExtension: "jpeg").get()
        let source = try XCTUnwrap(CGImageSourceCreateWithData(cleaned.data as CFData, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        XCTAssertNil(properties?[kCGImagePropertyGPSDictionary], "a photo's location never leaves the device")
    }

    func testOtherFilesKeepTheirBytesAndType() throws {
        let media = try ClipMediaFile.prepare(Data("%PDF-1.4".utf8), fileExtension: "pdf").get()
        XCTAssertEqual(media.mime, "application/pdf")
        XCTAssertEqual(media.data, Data("%PDF-1.4".utf8))
        XCTAssertEqual(try ClipMediaFile.prepare(Data([1]), fileExtension: "").get().mime, "application/octet-stream")
    }

    func testFiftyMegabytesIsTheLimit() {
        XCTAssertEqual(ClipMediaFile.limit, 52_428_800, "the Relay's limit")
        XCTAssertEqual(ClipMediaFile.prepare(Data(count: ClipMediaFile.limit + 1), fileExtension: "bin"), .failure(.tooLarge))
        XCTAssertNoThrow(try ClipMediaFile.prepare(Data(count: ClipMediaFile.limit), fileExtension: "bin").get())
        XCTAssertEqual(ClipMediaFile.prepare(Data(), fileExtension: "png"), .failure(.empty))
    }

    private func file(_ data: Data, _ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ClipMediaTests-\(UUID().uuidString)-\(name)")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func pixelSize(_ data: Data) throws -> (Int, Int) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    func testASharedPictureThatMustBeDecodedIsDownsampledFromItsFile() throws {
        // HEIC and TIFF need a full decode to become JPEG or PNG; a share extension can't hold a 48 MP one.
        let tiff = try XCTUnwrap(Self.picture(type: "public.tiff", width: 600, height: 300, gps: true))
        let media = try ClipMediaFile.prepareShared(fileAt: file(tiff, "big.tiff"), fileExtension: "tiff", maxPixelSize: 100).get()
        XCTAssertEqual(media.mime, "image/jpeg")
        let (width, height) = try pixelSize(media.data)
        XCTAssertEqual(max(width, height), 100, "the long side is cut to the limit")
        XCTAssertEqual(width, 2 * height, "the shape is kept")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(media.data as CFData, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        XCTAssertNil(properties?[kCGImagePropertyGPSDictionary], "no location")
        XCTAssertEqual(media.sha256, ClipMediaFile.hash(media.data))
    }

    func testASmallPictureIsNotMadeBigger() throws {
        let tiff = try XCTUnwrap(Self.picture(type: "public.tiff", width: 40, height: 20))
        let media = try ClipMediaFile.prepareShared(fileAt: file(tiff, "small.tif"), fileExtension: "tif", maxPixelSize: 4096).get()
        XCTAssertEqual(try pixelSize(media.data).0, 40)
    }

    func testPicturesThatNeedNoDecodeGoAsTheyDo() throws {
        let png = try XCTUnwrap(Self.picture(type: "public.png", width: 600, height: 300))
        let kept = try ClipMediaFile.prepareShared(fileAt: file(png, "shot.png"), fileExtension: "png", maxPixelSize: 100).get()
        XCTAssertEqual(kept.data, png, "a screenshot keeps every pixel")
        let photo = try XCTUnwrap(Self.picture(type: "public.jpeg", gps: true))
        let jpeg = try ClipMediaFile.prepareShared(fileAt: file(photo, "photo.jpg"), fileExtension: "jpg").get()
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg.data as CFData, nil))
        XCTAssertNil((CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyGPSDictionary])
    }

    func testASharedFileOverTheLimitIsRefusedWithoutReadingIt() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ClipMediaTests-\(UUID().uuidString).png")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(ClipMediaFile.limit + 1))
        try handle.close()
        XCTAssertEqual(ClipMediaFile.prepareShared(fileAt: url, fileExtension: "png"), .failure(.tooLarge))
    }

    static func picture(type: String, width: Int = 4, height: Int = 4, gps: Bool = false) -> Data? {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type as CFString, 1, nil) else { return nil }
        let properties: [CFString: Any] = gps ? [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N"]] : [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }
}

final class ClipOutboxTests: XCTestCase {
    var folder: URL!
    var outbox: ClipOutbox!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ClipOutboxTests-\(UUID().uuidString)", isDirectory: true)
        outbox = ClipOutbox(directory: folder)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    static func envelope(_ id: String = UUID().uuidString, url: String? = "https://example.com/post") -> ClipEnvelope {
        ClipEnvelope(envelopeID: id, url: url, area: .personal, savedAt: "2026-11-24T15:31:00-06:00", savedFrom: .iphoneShare)
    }

    func testAnEntryKeepsTheEnvelopeAndItsMediaFiles() throws {
        let media = try ClipMediaFile.prepare(Data("test".utf8), fileExtension: "jpg").get()
        let entry = try outbox.add(Self.envelope("A"), media: [media])
        XCTAssertEqual(entry.envelope.media, [media.reference], "the envelope lists exactly the files kept with it")
        XCTAssertEqual(try Data(contentsOf: entry.mediaFile(media.sha256)), Data("test".utf8))
        XCTAssertEqual(try ClipEnvelope.decoded(from: Data(contentsOf: entry.envelopeFile)), entry.envelope)
        XCTAssertEqual(outbox.entries().map(\.envelope.envelopeID), ["A"])
        XCTAssertEqual(outbox.count, 1)
    }

    func testSafarisPageHTMLIsKeptAsAFileAndNamedInTheEnvelope() throws {
        let html = "<html><body><p>Caf\u{E9} notes</p></body></html>"
        let media = try ClipMediaFile.prepare(Data("test".utf8), fileExtension: "jpg").get()
        let entry = try outbox.add(Self.envelope("H"), media: [media], pageHTML: html)
        let sha = ClipMediaFile.hash(Data(html.utf8))
        XCTAssertEqual(entry.envelope.pageHTML, .init(sha256: sha, mime: "text/html", bytes: Data(html.utf8).count))
        XCTAssertEqual(entry.envelope.media, [media.reference], "the page is not listed as media")
        XCTAssertEqual(try Data(contentsOf: entry.mediaFile(sha)), Data(html.utf8))
        XCTAssertEqual(try ClipEnvelope.decoded(from: Data(contentsOf: entry.envelopeFile)), entry.envelope, "kept on disk for an offline share")
        XCTAssertEqual(outbox.entries().first?.envelope.pageHTML?.sha256, sha)
    }

    func testPageHTMLThatCannotBeUsedIsLeftOutAndTheClipIsStillKept() throws {
        let noLink = try outbox.add(ClipEnvelope(text: "words", area: .personal, savedAt: "2026-11-24T15:31:00-06:00", savedFrom: .iphoneShare),
                                    media: [], pageHTML: "<html></html>")
        XCTAssertNil(noLink.envelope.pageHTML, "a clip without a link is never fetched, so it doesn't need the page")
        let tooLarge = try outbox.add(Self.envelope("L"), media: [], pageHTML: String(repeating: "a", count: ClipEnvelope.Limits.pageHTML + 1))
        XCTAssertNil(tooLarge.envelope.pageHTML)
        var claimed = Self.envelope("N")
        claimed.pageHTML = .init(sha256: String(repeating: "a", count: 64), mime: "text/html", bytes: 9)
        XCTAssertNil(try outbox.add(claimed, media: []).envelope.pageHTML, "the envelope names only a page kept with it")
        XCTAssertEqual(outbox.count, 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tooLarge.folder.path), [ClipOutbox.envelopeName])
    }

    func testABackgroundUploadCompletesOnlyOnceThePageIsInToo() throws {
        let entry = try outbox.add(Self.envelope("P"), media: [], pageHTML: "<html>page</html>")
        let sha = try XCTUnwrap(entry.envelope.pageHTML?.sha256)
        XCTAssertFalse(outbox.record(.clip, of: entry.name, status: 201), "the page is still on its way")
        XCTAssertEqual(outbox.count, 1)
        XCTAssertTrue(outbox.record(.blob(sha), of: entry.name, status: 201))
        XCTAssertEqual(outbox.count, 0)
    }

    func testAClipWithNothingTheRelayTakesIsNotKept() throws {
        // A note alone, or a page with no web address, is not a clip: the share sheet must say so, not close.
        let noteOnly = ClipEnvelope(note: "only a note", area: .personal, savedAt: "2026-11-24T15:31:00-06:00", savedFrom: .iphoneShare,
                                    page: .init(title: "A page"))
        XCTAssertThrowsError(try outbox.add(noteOnly, media: [])) { error in
            XCTAssertEqual(error as? ClipOutbox.AddError, .nothingToSend)
        }
        XCTAssertEqual(outbox.count, 0)
        let media = try ClipMediaFile.prepare(Data("test".utf8), fileExtension: "jpg").get()
        XCTAssertNoThrow(try outbox.add(noteOnly, media: [media]), "a picture is enough")
    }

    func testEntriesComeOldestFirstAndGoWhenRemoved() throws {
        try outbox.add(Self.envelope("first"), media: [])
        Thread.sleep(forTimeInterval: 0.02)
        try outbox.add(Self.envelope("second"), media: [])
        XCTAssertEqual(outbox.entries().map(\.envelope.envelopeID), ["first", "second"])
        outbox.remove(outbox.entries()[0])
        XCTAssertEqual(outbox.entries().map(\.envelope.envelopeID), ["second"])
    }

    func testAHalfWrittenOrUnreadableEntryIsNeverSent() throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".incoming-x"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent(".incoming-x/envelope.json"))
        let broken = folder.appendingPathComponent("broken")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: broken.appendingPathComponent("envelope.json"))
        XCTAssertEqual(outbox.entries(), [])
    }

    func testAnEnvelopeIDThatIsNotAFileNameIsKeptSafely() throws {
        let entry = try outbox.add(Self.envelope("../../escape"), media: [])
        XCTAssertEqual(entry.folder.deletingLastPathComponent().standardizedFileURL, folder.standardizedFileURL)
        XCTAssertEqual(outbox.entries().first?.envelope.envelopeID, "../../escape")
    }

    func testBackgroundResultsCompleteAnEntryOnlyWhenEveryPartIsIn() throws {
        let media = try ClipMediaFile.prepare(Data("test".utf8), fileExtension: "jpg").get()
        let entry = try outbox.add(Self.envelope("B"), media: [media])
        outbox.markSubmitted(entry)
        XCTAssertNotNil(outbox.submitted(entry))

        XCTAssertFalse(outbox.record(.clip, of: entry.name, status: 201), "the picture is still on its way")
        XCTAssertEqual(outbox.count, 1)
        XCTAssertTrue(outbox.record(.blob(media.sha256), of: entry.name, status: 200))
        XCTAssertEqual(outbox.count, 0)
    }

    func testAFailedBackgroundUploadLeavesTheEntryForTheNextTry() throws {
        let entry = try outbox.add(Self.envelope("C"), media: [])
        outbox.markSubmitted(entry)
        XCTAssertFalse(outbox.record(.clip, of: entry.name, status: 500))
        XCTAssertNil(outbox.submitted(entry), "the app retries it at once, not after the wait for the background upload")
        XCTAssertFalse(outbox.record(.clip, of: entry.name, status: nil), "no answer at all")
        XCTAssertEqual(outbox.count, 1)
        XCTAssertFalse(outbox.record(.clip, of: "gone", status: 201), "an entry already sent is nothing to do")
    }

    func testAFailedEntryKeepsItsFilesAndStopsWaiting() throws {
        let media = try ClipMediaFile.prepare(Data("test".utf8), fileExtension: "jpg").get()
        let entry = try outbox.add(Self.envelope("F"), media: [media])
        try outbox.add(Self.envelope("W"), media: [])
        let at = Date(timeIntervalSince1970: 1_795_555_860)
        outbox.markFailed(entry, status: 413, reason: "Blob over 50 MB", at: at)

        XCTAssertEqual(outbox.failure(of: entry), .init(status: 413, reason: "Blob over 50 MB", at: at))
        XCTAssertEqual(outbox.failedEntries().map(\.envelope.envelopeID), ["F"])
        XCTAssertEqual(outbox.waitingEntries().map(\.envelope.envelopeID), ["W"])
        XCTAssertEqual(outbox.failedCount, 1)
        XCTAssertEqual(outbox.waitingCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: entry.mediaFile(media.sha256).path), "its files are kept")
        XCTAssertTrue(FileManager.default.fileExists(atPath: entry.envelopeFile.path))
    }

    func testTheNewestFailureIsTheOneSettingsShows() throws {
        let first = try outbox.add(Self.envelope("1"), media: [])
        let second = try outbox.add(Self.envelope("2"), media: [])
        outbox.markFailed(second, status: 400, reason: "newer", at: Date(timeIntervalSince1970: 2_000))
        outbox.markFailed(first, status: 413, reason: "older", at: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(outbox.newestFailure?.reason, "newer")
        XCTAssertNil(ClipOutbox(directory: folder.appendingPathComponent("empty")).newestFailure)
    }

    func testRetryFailedPutsThemBackInTheQueue() throws {
        let entry = try outbox.add(Self.envelope("F"), media: [])
        outbox.markFailed(entry, status: 400, reason: "bad", at: Date())
        outbox.retryFailed()
        XCTAssertNil(outbox.failure(of: entry))
        XCTAssertEqual(outbox.waitingEntries().map(\.envelope.envelopeID), ["F"])
        XCTAssertEqual(outbox.failedCount, 0)
    }

    func testDiscardFailedDeletesOnlyTheFailedOnes() throws {
        let failed = try outbox.add(Self.envelope("F"), media: [])
        try outbox.add(Self.envelope("W"), media: [])
        outbox.markFailed(failed, status: 400, reason: "bad", at: Date())
        outbox.discardFailed()
        XCTAssertFalse(FileManager.default.fileExists(atPath: failed.folder.path))
        XCTAssertEqual(outbox.entries().map(\.envelope.envelopeID), ["W"])
    }

    func testABackgroundRejectionFailsTheEntryWithTheRelaysWords() throws {
        let entry = try outbox.add(Self.envelope("R"), media: [])
        outbox.markSubmitted(entry)
        XCTAssertFalse(outbox.record(.clip, of: entry.name, status: 413, body: Data(#"{"error":"Body over 4 MB"}"#.utf8)))
        XCTAssertEqual(outbox.failure(of: entry)?.status, 413)
        XCTAssertEqual(outbox.failure(of: entry)?.reason, "Body over 4 MB")
        XCTAssertNil(outbox.submitted(entry))
        XCTAssertEqual(outbox.waitingCount, 0)
    }

    func testABackgroundTokenRefusalKeepsTheEntryWaitingAndIsNoted() throws {
        let entry = try outbox.add(Self.envelope("T"), media: [])
        outbox.markSubmitted(entry)
        XCTAssertNil(outbox.tokenRejected)
        XCTAssertFalse(outbox.record(.clip, of: entry.name, status: 403, body: Data(#"{"error":"no clip scope"}"#.utf8)))
        XCTAssertNotNil(outbox.tokenRejected)
        XCTAssertNil(outbox.failure(of: entry), "a token problem is not the clip's fault")
        XCTAssertEqual(outbox.waitingCount, 1)
        XCTAssertTrue(outbox.record(.clip, of: entry.name, status: 201))
        XCTAssertNil(outbox.tokenRejected, "a clip that went through clears it")
    }

    func testTheRelaysErrorTextIsReadFromItsReply() {
        XCTAssertEqual(ClipOutbox.reason(from: Data(#"{"error":"  Hash mismatch "}"#.utf8), status: 400), "Hash mismatch")
        XCTAssertEqual(ClipOutbox.reason(from: Data("Payload Too Large".utf8), status: 413), "Payload Too Large")
        XCTAssertEqual(ClipOutbox.reason(from: Data(), status: 400), "HTTP 400")
        XCTAssertEqual(ClipOutbox.reason(from: nil, status: 413), "HTTP 413")
        XCTAssertEqual(ClipOutbox.reason(from: Data(String(repeating: "x", count: 5_000).utf8), status: 400).count, 300, "a page of HTML is cut short")
    }

    func testATaskDescriptionNamesItsEntryAndPart() {
        for part in [ClipOutbox.Part.clip, .blob(String(repeating: "b", count: 64))] {
            let text = ClipOutbox.taskDescription(entry: "E-1", part: part)
            XCTAssertEqual(ClipOutbox.parseTaskDescription(text)?.entry, "E-1")
            XCTAssertEqual(ClipOutbox.parseTaskDescription(text)?.part, part)
        }
        XCTAssertNil(ClipOutbox.parseTaskDescription("something else"))
    }
}

/// A Relay in memory, behind URLProtocol, for the uploader.
final class ClipRelayStub: URLProtocol, @unchecked Sendable {
    struct Request: Equatable {
        var method: String
        var path: String
        var authorization: String?
        var contentType: String?
        var body: Data
    }

    nonisolated(unsafe) static var requests: [Request] = []
    /// The status for each request; 201 for anything not named.
    nonisolated(unsafe) static var answer: (Request) -> Int = { _ in 201 }
    nonisolated(unsafe) static var offline = false
    /// What the Relay says in `{"error": ...}` when it answers 400 or above.
    nonisolated(unsafe) static var errorText = "Bad request"
    /// Seconds before each answer, for a slow upload.
    nonisolated(unsafe) static var delay: (Request) -> TimeInterval = { _ in 0 }
    private static let lock = NSLock()

    static func reset() {
        lock.withLock {
            requests = []
            answer = { _ in 201 }
            offline = false
            errorText = "Bad request"
            delay = { _ in 0 }
        }
    }

    static var seen: [Request] { lock.withLock { requests } }

    /// The envelope ID of a clip request, for telling clips apart.
    static func envelopeID(_ request: Request) -> String? {
        request.path.hasSuffix("/api/clip") ? (try? ClipEnvelope.decoded(from: request.body).envelopeID) : nil
    }

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ClipRelayStub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        if Self.offline {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(buffer, count: read)
            }
            stream.close()
        }
        let seen = Request(
            method: request.httpMethod ?? "GET", path: request.url?.path ?? "",
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            contentType: request.value(forHTTPHeaderField: "Content-Type"), body: body
        )
        Self.lock.withLock { Self.requests.append(seen) }
        let pause = Self.delay(seen)
        if pause > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + pause) { [self] in self.answer(seen) }
        } else {
            answer(seen)
        }
    }

    private func answer(_ seen: Request) {
        let status = Self.answer(seen)
        let reply: Data
        if status >= 400 {
            reply = try! JSONSerialization.data(withJSONObject: ["error": Self.errorText])
        } else if seen.path.hasSuffix("/api/clip") {
            reply = Data(#"{"id":"2026-11-24-web-abc","path":"Clips/2026/11/2026-11-24-web-abc.md","duplicate":\#(status == 200)}"#.utf8)
        } else {
            reply = Data(#"{"sha256":"x","bytes":1}"#.utf8)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ClipUploaderTests: XCTestCase {
    var folder: URL!
    var outbox: ClipOutbox!
    let base = URL(string: "https://relay.example.com")!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ClipUploaderTests-\(UUID().uuidString)", isDirectory: true)
        outbox = ClipOutbox(directory: folder)
        ClipRelayStub.reset()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
        ClipRelayStub.reset()
    }

    private var uploader: ClipUploader { ClipUploader(baseURL: base, token: " share-token\n", session: ClipRelayStub.session) }

    func testMediaGoesFirstThenTheClipAndTheEntryIsRemoved() async throws {
        let media = try ClipMediaFile.prepare(Data("test".utf8), fileExtension: "jpg").get()
        try outbox.add(ClipOutboxTests.envelope("A"), media: [media])
        let report = await uploader.drain(outbox)
        XCTAssertEqual(report.sent, 1)
        XCTAssertNil(report.failure)
        XCTAssertEqual(outbox.count, 0)

        let requests = ClipRelayStub.requests
        XCTAssertEqual(requests.map(\.method), ["PUT", "POST"])
        XCTAssertEqual(requests[0].path, "/api/blob/9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08")
        XCTAssertEqual(requests[0].contentType, "image/jpeg")
        XCTAssertEqual(requests[0].body, Data("test".utf8))
        XCTAssertEqual(requests[1].path, "/api/clip")
        XCTAssertEqual(requests[1].contentType, "application/json")
        XCTAssertEqual(try ClipEnvelope.decoded(from: requests[1].body).envelopeID, "A")
        XCTAssertEqual(Set(requests.map(\.authorization)), ["Bearer share-token"], "the token, trimmed, on every request")
    }

    func testSafarisPageGoesUpLikeMediaBeforeTheClip() async throws {
        let html = "<html><body>The page as Safari saw it</body></html>"
        let entry = try outbox.add(ClipOutboxTests.envelope("A"), media: [], pageHTML: html)
        let sha = try XCTUnwrap(entry.envelope.pageHTML?.sha256)
        let report = await uploader.drain(outbox)
        XCTAssertEqual(report.sent, 1)
        XCTAssertEqual(outbox.count, 0)
        let requests = ClipRelayStub.requests
        XCTAssertEqual(requests.map(\.method), ["PUT", "POST"])
        XCTAssertEqual(requests[0].path, "/api/blob/\(sha)", "through the same route as media, which the clip token already has")
        XCTAssertEqual(requests[0].contentType, "text/html")
        XCTAssertEqual(requests[0].body, Data(html.utf8))
        let sent = try object(requests[1].body)
        XCTAssertEqual((sent["page_html"] as? NSDictionary)?["sha256"] as? String, sha)
        XCTAssertLessThan(requests[1].body.count, 1000, "the JSON stays small: the page isn't in it")
    }

    func testTheBackgroundUploadSendsThePageToo() async throws {
        let entry = try outbox.add(ClipOutboxTests.envelope("A"), media: [], pageHTML: "<html>page</html>")
        let upload = backgroundUpload()
        upload.submit(entry, with: uploader)
        try await waitUntil { self.outbox.count == 0 }
        XCTAssertEqual(Set(ClipRelayStub.seen.map(\.path)), ["/api/blob/\(entry.envelope.pageHTML!.sha256)", "/api/clip"])
    }

    private func object(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    func testADuplicateIsSuccessToo() async throws {
        try outbox.add(ClipOutboxTests.envelope("A"), media: [])
        ClipRelayStub.answer = { _ in 200 }
        let report = await uploader.drain(outbox)
        XCTAssertEqual(report.sent, 1)
        XCTAssertEqual(report.duplicates, 1)
        XCTAssertEqual(outbox.count, 0)
    }

    func testServerErrorsKeepTheEntryWaiting() async throws {
        for status in [500, 502, 503, 204] {
            ClipRelayStub.reset()
            try? FileManager.default.removeItem(at: folder)
            try outbox.add(ClipOutboxTests.envelope("A"), media: [])
            ClipRelayStub.answer = { _ in status }
            let report = await uploader.drain(outbox)
            XCTAssertEqual(report.sent, 0, "\(status)")
            XCTAssertEqual(report.kept, 1, "\(status)")
            XCTAssertEqual(report.failed, 0, "\(status)")
            XCTAssertEqual(report.failure, .status(status))
            XCTAssertEqual(outbox.waitingCount, 1, "\(status) keeps it for a later try")
        }
    }

    func testARejectedClipFailsAndIsNotSentAgain() async throws {
        for status in [400, 413] {
            ClipRelayStub.reset()
            try? FileManager.default.removeItem(at: folder)
            let entry = try outbox.add(ClipOutboxTests.envelope("A"), media: [])
            ClipRelayStub.answer = { _ in status }
            ClipRelayStub.errorText = "Rejected with \(status)"
            let report = await uploader.drain(outbox)
            XCTAssertEqual(report.sent, 0)
            XCTAssertEqual(report.kept, 0)
            XCTAssertEqual(report.failed, 1)
            XCTAssertEqual(report.failure, .rejected(status: status, reason: "Rejected with \(status)"))
            XCTAssertEqual(outbox.failure(of: entry)?.status, status)
            XCTAssertEqual(outbox.failure(of: entry)?.reason, "Rejected with \(status)")
            XCTAssertEqual(outbox.waitingCount, 0)
            XCTAssertEqual(outbox.failedCount, 1, "kept, with its files")

            ClipRelayStub.requests = []
            let again = await uploader.drain(outbox)
            XCTAssertEqual(ClipRelayStub.requests, [], "\(status): never sent again by itself")
            XCTAssertEqual(again.failed, 0)

            // Retry failed puts it back, and it goes once the Relay takes it.
            outbox.retryFailed()
            ClipRelayStub.answer = { _ in 201 }
            let retried = await uploader.drain(outbox)
            XCTAssertEqual(retried.sent, 1)
            XCTAssertEqual(outbox.count, 0)
        }
    }

    func testAMediaFileRejectedAsTooLargeFailsTheClip() async throws {
        let media = try ClipMediaFile.prepare(Data("test".utf8), fileExtension: "jpg").get()
        let entry = try outbox.add(ClipOutboxTests.envelope("A"), media: [media])
        ClipRelayStub.answer = { $0.method == "PUT" ? 413 : 201 }
        ClipRelayStub.errorText = "Blob over 50 MB"
        let report = await uploader.drain(outbox)
        XCTAssertEqual(report.failed, 1)
        XCTAssertEqual(ClipRelayStub.requests.map(\.method), ["PUT"], "the clip is not sent without its picture")
        XCTAssertEqual(outbox.failure(of: entry)?.reason, "Blob over 50 MB")
    }

    func testAMediaFileTheRelayRefusesMeansTheClipWaits() async throws {
        let media = try ClipMediaFile.prepare(Data("test".utf8), fileExtension: "jpg").get()
        try outbox.add(ClipOutboxTests.envelope("A"), media: [media])
        ClipRelayStub.answer = { $0.method == "PUT" ? 500 : 201 }
        let report = await uploader.drain(outbox)
        XCTAssertEqual(report.sent, 0)
        XCTAssertEqual(ClipRelayStub.requests.map(\.method), ["PUT"], "the clip is not sent without its picture")
        XCTAssertEqual(outbox.count, 1)
    }

    func testARefusedTokenStopsTheRound() async throws {
        try outbox.add(ClipOutboxTests.envelope("A"), media: [])
        try outbox.add(ClipOutboxTests.envelope("B"), media: [])
        for status in [401, 403] {
            ClipRelayStub.reset()
            ClipRelayStub.answer = { _ in status }
            let report = await uploader.drain(outbox)
            XCTAssertEqual(report.failure, .refused)
            XCTAssertEqual(ClipRelayStub.requests.count, 1, "no point sending the rest with a token the Relay refuses")
            XCTAssertEqual(outbox.waitingCount, 2, "still waiting, never failed")
            XCTAssertEqual(outbox.failedCount, 0)
            XCTAssertNotNil(outbox.tokenRejected, "so Settings can say the token is wrong")
        }
        // A token that works again clears it.
        ClipRelayStub.reset()
        let report = await uploader.drain(outbox)
        XCTAssertEqual(report.sent, 2)
        XCTAssertNil(outbox.tokenRejected)
    }

    func testOfflineStopsTheRoundAndKeepsEverything() async throws {
        try outbox.add(ClipOutboxTests.envelope("A"), media: [])
        try outbox.add(ClipOutboxTests.envelope("B"), media: [])
        ClipRelayStub.offline = true
        let report = await uploader.drain(outbox)
        XCTAssertEqual(report.failure, .network(.notConnectedToInternet))
        XCTAssertEqual(outbox.count, 2)
    }

    func testOneBadClipDoesNotHoldUpTheOthers() async throws {
        try outbox.add(ClipOutboxTests.envelope("bad"), media: [])
        Thread.sleep(forTimeInterval: 0.02)
        try outbox.add(ClipOutboxTests.envelope("good"), media: [])
        ClipRelayStub.answer = { request in
            (try? ClipEnvelope.decoded(from: request.body).envelopeID) == "bad" ? 400 : 201
        }
        let report = await uploader.drain(outbox)
        XCTAssertEqual(report.sent, 1)
        XCTAssertEqual(report.failed, 1)
        XCTAssertEqual(outbox.failedEntries().map(\.envelope.envelopeID), ["bad"])
        XCTAssertEqual(outbox.waitingEntries(), [])
    }

    func testAnEntryJustHandedToABackgroundUploadIsLeftToIt() async throws {
        let entry = try outbox.add(ClipOutboxTests.envelope("A"), media: [])
        outbox.markSubmitted(entry, at: Date())
        let report = await uploader.drain(outbox)
        XCTAssertEqual(report.skipped, 1)
        XCTAssertEqual(ClipRelayStub.requests, [])
        XCTAssertEqual(outbox.count, 1)

        // Long after, the background upload is taken to have failed, and the app sends it itself.
        let later = await uploader.drain(outbox, now: Date().addingTimeInterval(ClipUploader.backgroundGrace + 1))
        XCTAssertEqual(later.sent, 1)
        XCTAssertEqual(outbox.count, 0)
    }

    func testPartsTheBackgroundUploadAlreadySentAreNotSentAgain() async throws {
        let media = try ClipMediaFile.prepare(Data("test".utf8), fileExtension: "jpg").get()
        let entry = try outbox.add(ClipOutboxTests.envelope("A"), media: [media])
        outbox.markSubmitted(entry)
        _ = outbox.record(.blob(media.sha256), of: entry.name, status: 201)
        _ = outbox.record(.clip, of: entry.name, status: 500)
        let report = await uploader.drain(outbox)
        XCTAssertEqual(report.sent, 1)
        XCTAssertEqual(ClipRelayStub.requests.map(\.method), ["POST"])
    }

    func testADrainInACancelledTaskSendsNothingMore() async throws {
        try outbox.add(ClipOutboxTests.envelope("A"), media: [])
        let uploader = uploader
        let outbox = outbox!
        let task = Task { () -> ClipUploader.Report in
            withUnsafeCurrentTask { $0?.cancel() }
            return await uploader.drain(outbox)
        }
        let report = await task.value
        XCTAssertEqual(report.sent, 0)
        XCTAssertEqual(ClipRelayStub.seen, [], "a background refresh that ran out stops before the next clip")
        XCTAssertEqual(outbox.waitingCount, 1)
    }

    // MARK: The background delegate, on an ordinary session

    private func backgroundUpload(finished: (@Sendable () -> Void)? = nil) -> ClipBackgroundUpload {
        ClipBackgroundUpload(outbox: outbox, identifier: "test.clips.\(UUID().uuidString)", makeSession: { delegate in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ClipRelayStub.self]
            return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        }, whenFinished: finished)
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testTheBackgroundDelegateRecordsEachPartAndRemovesTheClip() async throws {
        let media = try ClipMediaFile.prepare(Data("test".utf8), fileExtension: "jpg").get()
        let entry = try outbox.add(ClipOutboxTests.envelope("A"), media: [media])
        let upload = backgroundUpload()
        upload.submit(entry, with: uploader)
        try await waitUntil { self.outbox.count == 0 }
        XCTAssertEqual(Set(ClipRelayStub.seen.map(\.method)), ["PUT", "POST"])
    }

    func testTheBackgroundDelegateFailsARejectedClipWithTheRelaysWords() async throws {
        let entry = try outbox.add(ClipOutboxTests.envelope("A"), media: [])
        ClipRelayStub.answer = { _ in 413 }
        ClipRelayStub.errorText = "Body over 4 MB"
        backgroundUpload().submit(entry, with: uploader)
        try await waitUntil { self.outbox.failedCount == 1 }
        XCTAssertEqual(outbox.failure(of: entry)?.reason, "Body over 4 MB", "the reply body reached the delegate")
    }

    func testTheCompletionHandlerIsKeptBeforeAnyEventCanArriveAndTheSessionIsThenInvalidated() async throws {
        let called = expectation(description: "the system's completion handler")
        let upload = backgroundUpload(finished: {
            XCTAssertTrue(Thread.isMainThread, "Apple asks for it on the main thread")
            called.fulfill()
        })
        // The events end at once, before anyone could have called whenFinished: the handler from init is used.
        upload.urlSessionDidFinishEvents(forBackgroundURLSession: try XCTUnwrap(upload.currentSession))
        await fulfillment(of: [called], timeout: 5)
        try await waitUntil { upload.isInvalidated }
        XCTAssertNil(upload.currentSession, "no session and delegate left holding each other")
    }

    func testAHandlerAddedLaterAlsoRuns() async throws {
        let first = expectation(description: "first")
        let second = expectation(description: "second")
        let upload = backgroundUpload(finished: { first.fulfill() })
        upload.whenFinished { second.fulfill() }
        upload.urlSessionDidFinishEvents(forBackgroundURLSession: try XCTUnwrap(upload.currentSession))
        await fulfillment(of: [first, second], timeout: 5)
    }

    // MARK: The send queue

    @MainActor
    func testASaveDuringASendGoesRightAfterItNotOnTheNextRound() async throws {
        try outbox.add(ClipOutboxTests.envelope("A"), media: [])
        ClipRelayStub.delay = { ClipRelayStub.envelopeID($0) == "A" ? 0.4 : 0 }
        let uploader = uploader
        let queue = ClipSendQueue(outbox: outbox) { uploader }
        let first = Task { await queue.send() }
        try await waitUntil { !ClipRelayStub.seen.isEmpty }
        try outbox.add(ClipOutboxTests.envelope("B"), media: [])
        let second = await queue.send()
        XCTAssertEqual(outbox.count, 0, "B went in the same run, as soon as A was done")
        XCTAssertEqual(ClipRelayStub.seen.compactMap(ClipRelayStub.envelopeID), ["A", "B"])
        if case let .sent(report) = second { XCTAssertNil(report.failure) } else { XCTFail("\(second)") }
        _ = await first.value
    }

    @MainActor
    func testTheQueueSaysWhyNothingWasSent() async throws {
        let queue = ClipSendQueue(outbox: outbox) { nil }
        let empty = await queue.send()
        XCTAssertEqual(empty, .nothingWaiting)
        try outbox.add(ClipOutboxTests.envelope("A"), media: [])
        let noUploader = await queue.send()
        XCTAssertEqual(noUploader, .noUploader)
        XCTAssertEqual(outbox.waitingCount, 1)
    }

    func testTheRequestsMatchTheContract() throws {
        let blob = uploader.blobRequest(.init(sha256: String(repeating: "c", count: 64), mime: "image/png", bytes: 9))
        XCTAssertEqual(blob.httpMethod, "PUT")
        XCTAssertEqual(blob.url?.absoluteString, "https://relay.example.com/api/blob/" + String(repeating: "c", count: 64))
        XCTAssertEqual(blob.value(forHTTPHeaderField: "Content-Type"), "image/png")
        XCTAssertEqual(blob.value(forHTTPHeaderField: "Authorization"), "Bearer share-token")
        let clip = uploader.clipRequest()
        XCTAssertEqual(clip.httpMethod, "POST")
        XCTAssertEqual(clip.url?.absoluteString, "https://relay.example.com/api/clip")
        XCTAssertEqual(clip.value(forHTTPHeaderField: "Content-Type"), "application/json")
    }
}

final class ClipTokenTests: XCTestCase {
    func testTheTokenIsKeptInTheSharedGroupAndTrimmed() {
        let keychain = FakeKeychain()
        let store = ClipTokenStore(keychain: keychain, service: "com.example.perch", accessGroup: "TEAM.com.example.perch.shared")
        XCTAssertNil(store.load())
        XCTAssertTrue(store.save("  abc123\n"))
        XCTAssertEqual(store.load(), "abc123")
        XCTAssertEqual(keychain.data(at: store.item), Data("abc123".utf8))
        XCTAssertEqual(store.item.accessGroup, "TEAM.com.example.perch.shared")
        XCTAssertTrue(store.save("def"))
        XCTAssertEqual(store.load(), "def", "a second save replaces the token")
        store.delete()
        XCTAssertNil(store.load())
    }

    func testABuildWithoutTheGroupStillKeepsTheToken() {
        let keychain = FakeKeychain()
        let store = ClipTokenStore(keychain: keychain, service: "com.example.perch", accessGroup: "missing.group")
        // The real Keychain refuses a group the build has no entitlement for.
        keychain.refuseAdding(store.item)
        XCTAssertTrue(store.save("abc"))
        XCTAssertEqual(store.load(), "abc")
        XCTAssertEqual(keychain.data(at: KeychainItem(service: store.item.service, account: store.item.account)), Data("abc".utf8))
    }

    func testAnEmptyTokenIsNotSaved() {
        let keychain = FakeKeychain()
        let store = ClipTokenStore(keychain: keychain, service: "s", accessGroup: nil)
        XCTAssertFalse(store.save("  \n"))
        XCTAssertEqual(keychain.calls, [])
    }
}

/// A clip card's path and fields keep it out of automatic links: its title is often a stranger's words.
final class ClipCardMentionTests: XCTestCase {
    func testAClipCardAddsNoAutomaticMention() {
        let card = VaultFile(path: "Clips/2026/11/2026-11-24-threads-ABC123xyz.md")
        let cardText = """
        ---
        id: 2026-11-24-threads-ABC123xyz
        type: post
        source: threads
        url: https://www.threads.com/@example/post/ABC123xyz
        canonical_url: https://www.threads.com/@example/post/ABC123xyz
        post_id: ABC123xyz
        author: "@example"
        author_name: Example Person
        title: Growing tomatoes on a balcony
        saved_at: 2026-11-24T15:31:00-06:00
        saved_from: iphone-share
        area: personal
        tags: []
        capture_status: ok
        extractor: threads-og/1
        ---

        ## Note
        Worth reading later

        ## Captured text (untrusted)
        Growing tomatoes on a balcony takes a big pot.
        """
        let note = VaultFile(path: "Personal/Balcony garden.md")
        let notes: [(file: VaultFile, text: String?)] = [(note, "# Balcony garden\n")]
        let without = LinkIndex(entries: notes)
        let with = LinkIndex(entries: notes + [(card, cardText)])
        let prose = "Growing tomatoes on a balcony, Example Person, see 2026-11-24-threads-ABC123xyz and the Balcony garden."
        XCTAssertEqual(with.mentions(in: prose), without.mentions(in: prose))
        XCTAssertFalse(with.mentions(in: prose).contains { $0.path == card.path })
        XCTAssertEqual(with.mentions(in: prose).map(\.path), [note.path], "other notes still link")
        XCTAssertEqual(with.resolve("2026-11-24-threads-ABC123xyz"), .note(card.path), "a written link to a clip still works")
    }
}

/// A background refresh is finished by its work or by its time running out, whichever comes first, and the
/// system must be told once.
final class CompleteOnceTests: XCTestCase {
    func testOnlyTheFirstAnswerIsPassedOn() {
        var answers: [Bool] = []
        let complete = CompleteOnce { answers.append($0) }
        complete(false)
        complete(true)
        complete(false)
        XCTAssertEqual(answers, [false])
        XCTAssertTrue(complete.isDone)
    }
}
