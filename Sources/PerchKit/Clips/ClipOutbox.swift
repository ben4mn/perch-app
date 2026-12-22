import Foundation

/// Clips waiting for the Relay, kept on disk until it has them.
///
/// Each clip is a folder: `envelope.json` and one file per media item, and Safari's copy of the page when
/// there is one, each named by its hash. A folder is written
/// whole under a hidden name and then renamed, so a clip half written (an extension stopped mid-way) is never
/// sent. A clip leaves the outbox only once the Relay answers 200 or 201 for it and for every media file.
///
/// A share extension hands its clip to a background upload and exits; the system finishes the upload and
/// tells the app how it went. Small marker files in the folder record that hand-over and what has arrived, so
/// the app neither sends the clip again while the background upload may still be running nor loses it when
/// the background upload fails.
public struct ClipOutbox: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public struct Entry: Equatable, Sendable {
        public let folder: URL
        public let envelope: ClipEnvelope

        public var name: String { folder.lastPathComponent }
        public var envelopeFile: URL { folder.appendingPathComponent(ClipOutbox.envelopeName) }
        public func mediaFile(_ sha256: String) -> URL { folder.appendingPathComponent(sha256) }
    }

    /// The parts of a clip that are uploaded one by one.
    public enum Part: Equatable, Hashable, Sendable {
        case clip
        case blob(String)

        var marker: String {
            switch self {
            case .clip: return ".sent-clip"
            case let .blob(sha256): return ".sent-" + sha256
            }
        }
    }

    /// Why the Relay refused a clip for good (400 or 413), kept in its folder.
    public struct Failure: Codable, Equatable, Sendable {
        public var status: Int
        /// The Relay's own words (`{"error": ...}`), or "HTTP <status>".
        public var reason: String
        public var at: Date

        public init(status: Int, reason: String, at: Date) {
            self.status = status
            self.reason = reason
            self.at = at
        }
    }

    static let envelopeName = "envelope.json"
    static let submittedMarker = ".submitted"
    static let failedMarker = ".failed"
    static let incomingPrefix = ".incoming-"
    /// Beside the clips: when the Relay last refused the token (401 or 403).
    static let tokenRejectedMarker = ".token-rejected"

    // MARK: Adding and reading

    public enum AddError: Error, Equatable, LocalizedError {
        /// No web address, no text and no picture or file: the Relay takes none of the rest alone.
        case nothingToSend

        public var errorDescription: String? {
            switch self {
            case .nothingToSend: return "There is no link, text or picture here that can be saved as a clip."
            }
        }
    }

    /// Keeps a clip and its media. The envelope's media list is set from `media`, so it names exactly the files
    /// kept. `pageHTML` is Safari's copy of the page: kept as one more file, named by its hash, and set as the
    /// envelope's `pageHTML`, for a clip with a link and when it is within `Limits.pageHTML`; otherwise left
    /// out. Throws `AddError.nothingToSend` for a clip the Relay would refuse, or the file system's error, so
    /// the caller can say so instead of dropping the clip.
    @discardableResult
    public func add(_ envelope: ClipEnvelope, media: [ClipMediaFile], pageHTML: String? = nil) throws -> Entry {
        let manager = FileManager.default
        var unique: [ClipMediaFile] = []
        for file in media where !unique.contains(where: { $0.sha256 == file.sha256 }) { unique.append(file) }
        var envelope = envelope
        envelope.media = unique.map(\.reference)
        // The Relay fetches only a clip with a link, so only that one needs the page.
        var page: (data: Data, sha256: String)?
        if envelope.url != nil, let pageHTML, !pageHTML.isEmpty, pageHTML.utf8.count <= ClipEnvelope.Limits.pageHTML {
            let data = Data(pageHTML.utf8)
            page = (data, ClipMediaFile.hash(data))
        }
        envelope.pageHTML = page.map { ClipEnvelope.Media(sha256: $0.sha256, mime: ClipEnvelope.pageHTMLMime, bytes: $0.data.count) }
        guard envelope.hasContent else { throw AddError.nothingToSend }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)

        let incoming = directory.appendingPathComponent(Self.incomingPrefix + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: incoming, withIntermediateDirectories: true)
        do {
            for file in unique { try file.data.write(to: incoming.appendingPathComponent(file.sha256), options: .atomic) }
            if let page { try page.data.write(to: incoming.appendingPathComponent(page.sha256), options: .atomic) }
            try envelope.encoded().write(to: incoming.appendingPathComponent(Self.envelopeName), options: .atomic)
            let folder = directory.appendingPathComponent(Self.folderName(for: envelope.envelopeID), isDirectory: true)
            try manager.moveItem(at: incoming, to: folder)
            return Entry(folder: folder, envelope: envelope)
        } catch {
            try? manager.removeItem(at: incoming)
            throw error
        }
    }

    /// A folder name from the envelope's ID when it is a safe one (the apps use UUIDs), else a new UUID.
    static func folderName(for id: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let safe = !id.isEmpty && id.count <= 100 && !id.hasPrefix("-") && id.unicodeScalars.allSatisfy { allowed.contains($0) }
        return safe ? id : UUID().uuidString
    }

    /// Every clip waiting, oldest first. Half-written clips and ones whose envelope can't be read are passed over.
    public func entries() -> [Entry] {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: directory.path) else { return [] }
        var found: [(entry: Entry, created: Date)] = []
        for name in names {
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            if name.hasPrefix(Self.incomingPrefix) {
                // Left by an extension that stopped while writing. A day on, it is never going to finish.
                if let created = Self.created(folder), Date().timeIntervalSince(created) > 24 * 3600 { try? manager.removeItem(at: folder) }
                continue
            }
            guard !name.hasPrefix(".") else { continue }
            let file = folder.appendingPathComponent(Self.envelopeName)
            guard let data = try? Data(contentsOf: file), let envelope = try? ClipEnvelope.decoded(from: data) else { continue }
            found.append((Entry(folder: folder, envelope: envelope), Self.created(file) ?? .distantPast))
        }
        return found.sorted { ($0.created, $0.entry.name) < ($1.created, $1.entry.name) }.map(\.entry)
    }

    public func entry(named name: String) -> Entry? {
        guard !name.hasPrefix("."), !name.contains("/") else { return nil }
        let folder = directory.appendingPathComponent(name, isDirectory: true)
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.envelopeName)),
              let envelope = try? ClipEnvelope.decoded(from: data) else { return nil }
        return Entry(folder: folder, envelope: envelope)
    }

    /// Every clip kept, waiting or failed.
    public var count: Int { entries().count }

    // MARK: Waiting and failed

    /// Clips that are sent automatically: every clip but the failed ones.
    public func waitingEntries() -> [Entry] { entries().filter { failure(of: $0) == nil } }

    /// Clips the Relay refused for good. They keep their files and are sent again only after `retryFailed`.
    public func failedEntries() -> [Entry] { entries().filter { failure(of: $0) != nil } }

    public var waitingCount: Int { waitingEntries().count }
    public var failedCount: Int { failedEntries().count }

    public func failure(of entry: Entry) -> Failure? {
        guard let data = try? Data(contentsOf: entry.folder.appendingPathComponent(Self.failedMarker)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Failure.self, from: data)
    }

    /// The Relay refused this clip for good. It stops being sent automatically; its files stay.
    public func markFailed(_ entry: Entry, status: Int, reason: String, at date: Date = Date()) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(Failure(status: status, reason: reason, at: date)) else { return }
        try? data.write(to: entry.folder.appendingPathComponent(Self.failedMarker), options: .atomic)
        try? FileManager.default.removeItem(at: entry.folder.appendingPathComponent(Self.submittedMarker))
    }

    /// The failure Settings shows: the most recent one.
    public var newestFailure: Failure? {
        failedEntries().compactMap(failure(of:)).max { $0.at < $1.at }
    }

    /// Puts every failed clip back with the waiting ones.
    public func retryFailed() {
        for entry in failedEntries() { try? FileManager.default.removeItem(at: entry.folder.appendingPathComponent(Self.failedMarker)) }
    }

    /// Deletes every failed clip and its files. Waiting clips are left alone.
    public func discardFailed() {
        for entry in failedEntries() { remove(entry) }
    }

    // MARK: The token

    /// When the Relay last refused the token (401 or 403): wrong, revoked, or without the `clip` scope. Nil once a
    /// clip has gone through since.
    public var tokenRejected: Date? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(Self.tokenRejectedMarker)) else { return nil }
        return ISO8601DateFormatter().date(from: String(decoding: data, as: UTF8.self))
    }

    public func noteTokenRejected(at date: Date = Date()) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(ISO8601DateFormatter().string(from: date).utf8).write(to: directory.appendingPathComponent(Self.tokenRejectedMarker), options: .atomic)
    }

    public func clearTokenRejected() {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.tokenRejectedMarker))
    }

    /// The Relay's words from an error reply: the `error` field of its JSON, else the text itself, cut to 300
    /// characters, else "HTTP <status>".
    public static func reason(from body: Data?, status: Int) -> String {
        guard let body, !body.isEmpty else { return "HTTP \(status)" }
        var text: String
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let error = object["error"] as? String {
            text = error
        } else {
            text = String(decoding: body, as: UTF8.self)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "HTTP \(status)" }
        return text.count > 300 ? String(text.prefix(300)) : text
    }

    /// Whether an answer means the Relay will never take this clip as it is.
    public static func isPermanent(_ status: Int) -> Bool { status == 400 || status == 413 }

    public func remove(_ entry: Entry) {
        try? FileManager.default.removeItem(at: entry.folder)
    }

    private static func created(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    }

    // MARK: Background uploads

    /// The clip was handed to a background upload at `date`.
    public func markSubmitted(_ entry: Entry, at date: Date = Date()) {
        let stamp = ISO8601DateFormatter().string(from: date)
        try? Data(stamp.utf8).write(to: entry.folder.appendingPathComponent(Self.submittedMarker), options: .atomic)
    }

    /// When the clip was handed to a background upload, or nil if it wasn't, or that upload has failed.
    public func submitted(_ entry: Entry) -> Date? {
        guard let data = try? Data(contentsOf: entry.folder.appendingPathComponent(Self.submittedMarker)) else { return nil }
        return ISO8601DateFormatter().date(from: String(decoding: data, as: UTF8.self))
    }

    /// Whether this part already reached the Relay.
    public func isSent(_ part: Part, of entry: Entry) -> Bool {
        FileManager.default.fileExists(atPath: entry.folder.appendingPathComponent(part.marker).path)
    }

    /// Notes that a part reached the Relay. Returns true when that was the last part and the clip is removed.
    @discardableResult
    public func markSent(_ part: Part, of entry: Entry) -> Bool {
        try? Data().write(to: entry.folder.appendingPathComponent(part.marker))
        // The Relay took something with this token, so it is not refused any more.
        clearTokenRejected()
        guard isSent(.clip, of: entry), entry.envelope.blobs.allSatisfy({ isSent(.blob($0.sha256), of: entry) }) else { return false }
        remove(entry)
        return true
    }

    /// What a background upload of one part ended with: its HTTP status (nil when there was no answer) and
    /// the Relay's reply. 200 or 201 notes the part as sent and removes the clip once every part is. 400 or
    /// 413 fails the clip with the Relay's words. 401 or 403 notes the token as refused and keeps the clip
    /// waiting. Anything but success clears the hand-over, so the app takes the clip back. Returns true when
    /// the clip was removed.
    @discardableResult
    public func record(_ part: Part, of name: String, status: Int?, body: Data? = nil) -> Bool {
        guard let entry = entry(named: name) else { return false }
        if let status, status == 200 || status == 201 { return markSent(part, of: entry) }
        try? FileManager.default.removeItem(at: entry.folder.appendingPathComponent(Self.submittedMarker))
        if let status, Self.isPermanent(status) {
            markFailed(entry, status: status, reason: Self.reason(from: body, status: status))
        } else if status == 401 || status == 403 {
            noteTokenRejected()
        }
        return false
    }

    /// The label a background upload task carries, so whichever process hears how it ended knows which clip
    /// and part it was.
    public static func taskDescription(entry: String, part: Part) -> String {
        switch part {
        case .clip: return "perch-clip\n\(entry)\nclip"
        case let .blob(sha256): return "perch-clip\n\(entry)\nblob\n\(sha256)"
        }
    }

    public static func parseTaskDescription(_ text: String) -> (entry: String, part: Part)? {
        let parts = text.components(separatedBy: "\n")
        guard parts.count >= 3, parts[0] == "perch-clip" else { return nil }
        switch (parts[2], parts.count) {
        case ("clip", 3): return (parts[1], .clip)
        case ("blob", 4): return (parts[1], .blob(parts[3]))
        default: return nil
        }
    }
}
