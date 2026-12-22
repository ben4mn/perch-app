import Foundation

/// What the reader shows at the top of a clip card: the page's picture, its title, the site, the author and
/// the link. Read from the card's frontmatter, which the Relay writes (`Relay/src/clips/card.ts`).
///
/// Only a clip card gives one: a note under `Clips/` whose frontmatter has `id`, `source`, `saved_at` and
/// `capture_status`. Any other note with a `preview_image` gets nothing, so an ordinary note can't make the
/// reader load a picture from the web this way. Pictures are https only (the reader page allows no other), and
/// nothing is stored: the reader loads them when the card is open, through the system's own bounded cache.
public struct ClipPreview: Equatable, Sendable {
    /// The post or page: `canonical_url`, else `url`. http or https only.
    public var link: URL?
    public var title: String?
    /// The site's own name (`site_name`), else the link's host without `www.`.
    public var site: String?
    /// `threads`, `x`, `web`, …
    public var source: String
    /// "@handle".
    public var author: String?
    public var authorName: String?
    /// The author's picture (`author_avatar`), https only.
    public var avatar: URL?
    /// The page's picture (`preview_image`), https only.
    public var image: URL?
    public var imageAlt: String?
    /// The SHA-256 of the Relay's small copy of `image` (`preview_thumb`), for pictures whose links expire.
    public var thumb: String?
    /// When the source says it was posted: ISO 8601 or YYYY-MM-DD, as the card has it.
    public var postedAt: String?

    public init(link: URL? = nil, title: String? = nil, site: String? = nil, source: String, author: String? = nil, authorName: String? = nil,
                avatar: URL? = nil, image: URL? = nil, imageAlt: String? = nil, thumb: String? = nil, postedAt: String? = nil) {
        self.link = link
        self.title = title
        self.site = site
        self.source = source
        self.author = author
        self.authorName = authorName
        self.avatar = avatar
        self.image = image
        self.imageAlt = imageAlt
        self.thumb = thumb
        self.postedAt = postedAt
    }

    /// The longest text a field of the header takes; longer is cut.
    static let maxText = 300

    /// The card's preview, or nil for anything that isn't a clip card.
    public static func read(path: String, text: String) -> ClipPreview? {
        guard ClipCard.isCard(path), path.lowercased().hasSuffix(".md") else { return nil }
        let raw = MarkdownDocument(text: text).rawFrontmatter
        guard !raw.isEmpty else { return nil }
        let fields = FrontmatterFields(raw: raw)
        func value(_ key: String) -> String? {
            guard let found = fields[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !found.isEmpty else { return nil }
            return String(found.prefix(maxText))
        }
        guard value("id") != nil, let source = value("source"), value("saved_at") != nil, value("capture_status") != nil else { return nil }
        let link = webAddress(fields["canonical_url"], schemes: ["http", "https"]) ?? webAddress(fields["url"], schemes: ["http", "https"])
        let host = link?.host?.lowercased().replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression)
        let thumb = value("preview_thumb").flatMap { $0.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil ? $0 : nil }
        let image = webAddress(fields["preview_image"], schemes: ["https"])
        return ClipPreview(
            link: link, title: value("title"), site: value("site_name") ?? host, source: source,
            author: value("author"), authorName: value("author_name"), avatar: webAddress(fields["author_avatar"], schemes: ["https"]),
            image: image, imageAlt: image == nil ? nil : value("preview_alt"), thumb: thumb, postedAt: value("posted_at")
        )
    }

    /// An absolute address with one of `schemes` and a host, at most 2,048 characters, or nil.
    static func webAddress(_ text: String?, schemes: Set<String>) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= 2048,
              let url = URL(string: text), let scheme = url.scheme?.lowercased(), schemes.contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    /// The day it was posted, as the header shows it ("24 Nov 2026"), or nil.
    public var postedDay: String? {
        guard let postedAt, postedAt.count >= 10 else { return nil }
        let day = String(postedAt.prefix(10))
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: day) else { return nil }
        let out = DateFormatter()
        out.timeZone = TimeZone(identifier: "UTC")
        out.dateStyle = .medium
        out.timeStyle = .none
        return out.string(from: date)
    }

    /// What the reader page is given (`clip` in `Perch.render`). `thumb` is the thumbnail as a `data:` address
    /// once the app has it; `thumbPending` says one is on its way, so the page waits before loading `image`.
    public func pageArguments(thumbData: String? = nil, thumbPending: Bool = false) -> [String: Any] {
        var out: [String: Any] = ["source": source]
        if let link { out["link"] = link.absoluteString }
        if let title { out["title"] = title }
        if let site { out["site"] = site }
        if let author { out["author"] = author }
        if let authorName { out["authorName"] = authorName }
        if let avatar { out["avatar"] = avatar.absoluteString }
        if let image { out["image"] = image.absoluteString }
        if let imageAlt { out["imageAlt"] = imageAlt }
        if let postedDay { out["posted"] = postedDay }
        if let thumbData { out["thumb"] = thumbData }
        if thumbPending { out["thumbPending"] = true }
        return out
    }
}
