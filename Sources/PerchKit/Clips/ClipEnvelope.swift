import Foundation

/// What the apps send the Relay for one clip: `POST /api/clip`, after each media file has gone up with
/// `PUT /api/blob/<sha256>`. The Relay writes the card in the notebook; the apps never touch Git for a clip.
///
/// The fields and their JSON names are the contract with the Relay. `Tests/PerchKitTests/Fixtures/clip-envelope.json`
/// is the same file as the Relay's own fixture, and the tests hold this type to it.
public struct ClipEnvelope: Codable, Equatable, Sendable {
    public enum Area: String, Codable, CaseIterable, Sendable, Identifiable {
        case personal, work

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .personal: return "Personal"
            case .work: return "Work"
            }
        }
    }

    /// Which of Perch's ways in made the clip.
    public enum Source: String, Codable, Sendable {
        case iphoneShare = "iphone-share"
        case macShare = "mac-share"
        case macNotch = "mac-notch"
    }

    /// What Safari's preprocessing read from the page (see the share extension's JavaScript file).
    public struct Page: Codable, Equatable, Sendable {
        public var title: String?
        public var meta: [String: String]?
        public var og: [String: String]?
        public var selection: String?
        public var text: String?

        public init(title: String? = nil, meta: [String: String]? = nil, og: [String: String]? = nil, selection: String? = nil, text: String? = nil) {
            self.title = title
            self.meta = meta
            self.og = og
            self.selection = selection
            self.text = text
        }

        /// Reads the dictionary the preprocessing script hands back. Only text values with a name are kept, and
        /// empty ones are left out. Nil when the page gave nothing.
        public init?(javaScriptResults results: [String: Any]) {
            func text(_ key: String) -> String? {
                (results[key] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            }
            func tags(_ key: String) -> [String: String]? {
                guard let raw = results[key] as? [String: Any] else { return nil }
                var kept: [String: String] = [:]
                for (name, value) in raw {
                    let name = name.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty, let value = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { continue }
                    kept[name] = value
                }
                return kept.isEmpty ? nil : kept
            }
            self.init(title: text("title"), meta: tags("meta"), og: tags("og"), selection: text("selection"), text: text("text"))
            if isEmpty { return nil }
        }

        var isEmpty: Bool { title == nil && meta == nil && og == nil && selection == nil && text == nil }
    }

    /// A media file the clip refers to, sent before the clip itself.
    public struct Media: Codable, Hashable, Sendable {
        /// The lowercase hex SHA-256 of the bytes, which names the blob on the Relay.
        public var sha256: String
        public var mime: String
        public var bytes: Int

        public init(sha256: String, mime: String, bytes: Int) {
            self.sha256 = sha256
            self.mime = mime
            self.bytes = bytes
        }
    }

    /// Any string up to 100 characters; the apps use a UUID. The Relay makes one card per ID.
    public var envelopeID: String
    public var url: String?
    /// Text that came with the share, or the copied text itself.
    public var text: String?
    /// What the person typed about it.
    public var note: String?
    public var area: Area
    /// ISO 8601 with the device's offset, as `timestamp(_:timeZone:)` writes it.
    public var savedAt: String
    public var savedFrom: Source
    public var page: Page?
    public var media: [Media]
    /// The page's HTML as Safari saw it, kept in the outbox as a file and uploaded like media
    /// (`PUT /api/blob/<sha256>`), so the JSON stays small. It is not media: the Relay reads it with Defuddle
    /// when the site refuses the Relay, then deletes it. Set by `ClipOutbox.add`, which keeps the file.
    public var pageHTML: Media?

    public init(
        envelopeID: String = UUID().uuidString, url: String? = nil, text: String? = nil, note: String? = nil,
        area: Area, savedAt: String, savedFrom: Source, page: Page? = nil, media: [Media] = [], pageHTML: Media? = nil
    ) {
        self.envelopeID = envelopeID
        self.url = url
        self.text = text
        self.note = note
        self.area = area
        self.savedAt = savedAt
        self.savedFrom = savedFrom
        self.page = page
        self.media = media
        self.pageHTML = pageHTML
    }

    enum CodingKeys: String, CodingKey {
        case envelopeID = "envelope_id"
        case url, text, note, area
        case savedAt = "saved_at"
        case savedFrom = "saved_from"
        case page, media
        case pageHTML = "page_html"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        envelopeID = try container.decode(String.self, forKey: .envelopeID)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        area = try container.decode(Area.self, forKey: .area)
        savedAt = try container.decode(String.self, forKey: .savedAt)
        savedFrom = try container.decode(Source.self, forKey: .savedFrom)
        page = try container.decodeIfPresent(Page.self, forKey: .page)
        media = try container.decodeIfPresent([Media].self, forKey: .media) ?? []
        pageHTML = try container.decodeIfPresent(Media.self, forKey: .pageHTML)
    }

    /// Absent fields are left out rather than sent as null, and an empty media list is left out too.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(envelopeID, forKey: .envelopeID)
        try container.encodeIfPresent(url, forKey: .url)
        try container.encodeIfPresent(text, forKey: .text)
        try container.encodeIfPresent(note, forKey: .note)
        try container.encode(area, forKey: .area)
        try container.encode(savedAt, forKey: .savedAt)
        try container.encode(savedFrom, forKey: .savedFrom)
        try container.encodeIfPresent(page, forKey: .page)
        if !media.isEmpty { try container.encode(media, forKey: .media) }
        try container.encodeIfPresent(pageHTML, forKey: .pageHTML)
    }

    /// Every file that goes up before the clip: the media, then Safari's copy of the page.
    public var blobs: [Media] {
        guard let pageHTML, !media.contains(where: { $0.sha256 == pageHTML.sha256 }) else { return media }
        return media + [pageHTML]
    }

    /// The media type Safari's copy of the page is sent with.
    public static let pageHTMLMime = "text/html"

    /// The page's HTML from Safari's preprocessing (`html`), or nil when there is none or it is over
    /// `Limits.pageHTML` in UTF-8. A page too large is left out whole, never cut: half a page reads worse.
    public static func pageHTML(javaScriptResults results: [String: Any]) -> String? {
        guard let html = results["html"] as? String, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              html.utf8.count <= Limits.pageHTML else { return nil }
        return html
    }

    /// A clip of copied text: a lone web address goes as the URL, anything else as text. A blank note is no note.
    public static func copied(_ copied: String, note: String?, area: Area, savedAt: String, savedFrom: Source) -> ClipEnvelope {
        let note = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = ClipLink(text: copied)
        return ClipEnvelope(
            url: link?.url.absoluteString, text: link == nil ? copied : nil, note: note?.isEmpty == false ? note : nil,
            area: area, savedAt: savedAt, savedFrom: savedFrom
        )
    }

    /// The Relay takes a clip with at least one of these.
    public var hasContent: Bool {
        func present(_ value: String?) -> Bool { !(value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return present(url) || present(text) || !media.isEmpty
    }

    // MARK: JSON

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func decoded(from data: Data) throws -> ClipEnvelope {
        try JSONDecoder().decode(ClipEnvelope.self, from: data)
    }

    // MARK: Time

    /// `2026-11-24T15:31:00-06:00`: the moment with the device's own offset, which the Relay files the card by.
    /// UTC is written `+00:00`, never `Z`.
    public static func timestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx"
        return formatter.string(from: date)
    }

    // MARK: Size

    /// The most a clip's body may be, by the contract. Media go separately, so only text counts here.
    public static let bodyLimit = 4 * 1024 * 1024

    /// The most each text field is sent, in UTF-8 bytes. A field over its limit is cut on a Character boundary,
    /// so no letter, emoji or accent is ever split.
    public enum Limits {
        public static let text = 1_000_000
        public static let pageText = 1_000_000
        public static let selection = 60_000
        public static let note = 30_000
        public static let title = 3_000
        public static let tagValue = 6_000
        public static let tags = 40
        public static let url = 16_000
        /// Safari's copy of the page, in bytes: the Relay's limit. It goes as a file, not in the JSON.
        public static let pageHTML = 5 * 1024 * 1024
    }

    /// The envelope with each text cut to its limit, so the Relay never refuses it for size: the encoded JSON is
    /// at most `bodyLimit`. The limits alone keep an ordinary clip under it; text that grows when it is written
    /// as JSON (control characters become six bytes each) is cut further until the whole fits.
    public func limited() -> ClipEnvelope {
        var share = 1.0
        var copy = cut(share)
        while ((try? copy.encoded().count) ?? .max) > Self.bodyLimit, share > 1e-6 {
            share /= 2
            copy = cut(share)
        }
        return copy
    }

    /// Every field cut to its limit, and the long ones (text, page text, selection, note, tag values) to
    /// `share` of theirs.
    private func cut(_ share: Double) -> ClipEnvelope {
        func scaled(_ limit: Int) -> Int { max(Int(Double(limit) * share), 0) }
        func cut(_ tags: [String: String]?) -> [String: String]? {
            guard let tags else { return nil }
            let kept = tags.keys.sorted().prefix(Limits.tags).map { (Self.prefix($0, bytes: 200), Self.prefix(tags[$0] ?? "", bytes: scaled(Limits.tagValue))) }
            return Dictionary(kept, uniquingKeysWith: { first, _ in first })
        }
        var copy = self
        copy.url = url.map { Self.prefix($0, bytes: Limits.url) }
        copy.text = text.map { Self.prefix($0, bytes: scaled(Limits.text)) }
        copy.note = note.map { Self.prefix($0, bytes: scaled(Limits.note)) }
        if var page = copy.page {
            page.title = page.title.map { Self.prefix($0, bytes: Limits.title) }
            page.meta = cut(page.meta)
            page.og = cut(page.og)
            page.selection = page.selection.map { Self.prefix($0, bytes: scaled(Limits.selection)) }
            page.text = page.text.map { Self.prefix($0, bytes: scaled(Limits.pageText)) }
            copy.page = page
        }
        return copy
    }

    /// The longest start of `text` that is at most `bytes` long in UTF-8 and made of whole Characters.
    static func prefix(_ text: String, bytes limit: Int) -> String {
        let utf8 = text.utf8
        guard utf8.count > limit else { return text }
        guard limit > 0 else { return "" }
        // Back to the start of a scalar, then drop the last Character, which may be only part of one.
        var end = utf8.index(utf8.startIndex, offsetBy: limit)
        while end > utf8.startIndex, (utf8[end] & 0b1100_0000) == 0b1000_0000 { end = utf8.index(before: end) }
        var kept = String(Substring(utf8[..<end]))
        if !kept.isEmpty { kept.removeLast() }
        return kept
    }
}

/// Where the Relay files clip cards in the notebook.
public enum ClipCard {
    /// The top-level folder of cards: `Clips/YYYY/MM/<YYYY-MM-DD>-<source>-<shortid>.md`.
    public static let folder = "Clips"

    /// Whether a notebook path is a clip card. Cards are named for their date, source and ID, and never link
    /// themselves into other notes by name.
    public static func isCard(_ path: String) -> Bool {
        path.hasPrefix(folder + "/")
    }
}
