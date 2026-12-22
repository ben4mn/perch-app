import Foundation

/// Sends the outbox's clips to the Relay: `PUT /api/blob/<sha256>` for each media file and Safari's copy of the
/// page, then `POST /api/clip`.
/// A clip leaves the outbox only when the Relay answers 200 or 201; anything else keeps it for the next try.
///
/// The token is the Relay's `perch-share` agent, which may only add clips. It is sent as a bearer token and
/// never written anywhere else.
public struct ClipUploader: Sendable {
    public var baseURL: URL
    public var token: String
    public var session: URLSession

    /// How long a clip handed to a background upload is left to it before the app sends it itself.
    public static let backgroundGrace: TimeInterval = 10 * 60

    public init(baseURL: URL, token: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    public enum Failure: Error, Equatable, Sendable {
        /// 401 or 403: the token is missing, wrong, or lacks the `clip` scope. The clip keeps waiting.
        case refused
        /// 400 or 413: the Relay will never take this clip as it is. The clip is marked failed.
        case rejected(status: Int, reason: String)
        /// Any other answer but 200 or 201 (5xx, say). The clip keeps waiting.
        case status(Int)
        /// No answer: offline, or the Relay can't be reached.
        case network(URLError.Code)
        /// A file in the outbox couldn't be read.
        case unreadable
    }

    /// What the Relay says about a clip it took.
    public struct Reply: Decodable, Equatable, Sendable {
        public var id: String
        public var path: String
        public var duplicate: Bool
    }

    public struct Report: Equatable, Sendable {
        /// Clips the Relay took; they have left the outbox.
        public var sent = 0
        /// Of those, ones the Relay already had (a second share of the same post).
        public var duplicates = 0
        /// Clips tried and kept waiting, to be tried again.
        public var kept = 0
        /// Clips the Relay refused for good this round; they are marked failed and not sent again by themselves.
        public var failed = 0
        /// Clips left to a background upload that may still be running.
        public var skipped = 0
        /// The last thing that went wrong, if anything did.
        public var failure: Failure?

        public init() {}
    }

    // MARK: Thumbnails

    /// The Relay's small copy of a clip's preview picture (`GET /api/thumb/<sha256>`), for pictures whose links
    /// expire. Nil when it isn't there or can't be had. The answer goes through the session's URL cache (the
    /// system's, bounded), so an open card asks the Relay once; nothing is written anywhere else.
    public func thumbnail(sha256: String) async -> Data? {
        guard sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { return nil }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/thumb/\(sha256)"), cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse,
              http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("image/jpeg") == true,
              data.count <= 2_000_000, data.starts(with: [0xFF, 0xD8]) else { return nil }
        return data
    }

    // MARK: Requests

    public func blobRequest(_ media: ClipEnvelope.Media) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/blob/\(media.sha256)"))
        request.httpMethod = "PUT"
        request.setValue(media.mime, forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 120
        return request
    }

    public func clipRequest() -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/clip"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        return request
    }

    // MARK: Sending

    /// Sends one clip, media first, and removes it from the outbox once the Relay has all of it.
    public func send(_ entry: ClipOutbox.Entry, in outbox: ClipOutbox) async -> Result<Reply?, Failure> {
        for media in entry.envelope.blobs where !outbox.isSent(.blob(media.sha256), of: entry) {
            let file = entry.mediaFile(media.sha256)
            guard FileManager.default.fileExists(atPath: file.path) else { return .failure(.unreadable) }
            switch await upload(blobRequest(media), file: file) {
            case .success:
                // The last part a background upload left undone: the clip is complete and gone.
                if outbox.markSent(.blob(media.sha256), of: entry) { return .success(nil) }
            case let .failure(failure):
                return .failure(failure)
            }
        }
        if outbox.isSent(.clip, of: entry) {
            outbox.remove(entry)
            return .success(nil)
        }
        switch await upload(clipRequest(), file: entry.envelopeFile) {
        case let .success(data):
            outbox.clearTokenRejected()
            outbox.remove(entry)
            return .success(try? JSONDecoder().decode(Reply.self, from: data))
        case let .failure(failure):
            return .failure(failure)
        }
    }

    /// Sends every clip waiting, oldest first. Failed clips are passed over. A refused token or no network ends
    /// the round, since the rest would fail the same way; a refused token is noted for Settings. A clip the
    /// Relay rejects (400 or 413) is marked failed; any other failure keeps it waiting. Either way the round goes
    /// on to the next clip.
    public func drain(_ outbox: ClipOutbox, now: Date = Date()) async -> Report {
        var report = Report()
        for entry in outbox.waitingEntries() {
            // A background refresh whose time ran out cancels its task: stop before the next clip.
            if Task.isCancelled { break }
            if let handed = outbox.submitted(entry), now.timeIntervalSince(handed) < Self.backgroundGrace {
                report.skipped += 1
                continue
            }
            switch await send(entry, in: outbox) {
            case let .success(reply):
                report.sent += 1
                if reply?.duplicate == true { report.duplicates += 1 }
            case let .failure(failure):
                report.failure = failure
                switch failure {
                case let .rejected(status, reason):
                    outbox.markFailed(entry, status: status, reason: reason)
                    report.failed += 1
                case .refused:
                    outbox.noteTokenRejected()
                    report.kept += 1
                    return report
                case .network:
                    report.kept += 1
                    return report
                case .status, .unreadable:
                    report.kept += 1
                }
            }
        }
        return report
    }

    private func upload(_ request: URLRequest, file: URL) async -> Result<Data, Failure> {
        do {
            let (data, response) = try await session.upload(for: request, fromFile: file)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200, 201: return .success(data)
            case 401, 403: return .failure(.refused)
            case _ where ClipOutbox.isPermanent(status): return .failure(.rejected(status: status, reason: ClipOutbox.reason(from: data, status: status)))
            default: return .failure(.status(status))
            }
        } catch let error as URLError {
            return .failure(.network(error.code))
        } catch {
            return .failure(.unreadable)
        }
    }
}

/// The share extension's uploads, run by the system after the extension has gone.
///
/// The extension writes its clip to the outbox, then hands every part to a background session (one per
/// extension launch, as Apple asks), lets go of it (`finishSubmitting`), and finishes. When the parts are done
/// the system wakes whichever process owns the session: the extension if it is still running, otherwise the
/// app, which makes one of these with the same identifier and the system's completion handler. The delegate
/// notes each part in the outbox (`ClipOutbox.record`), so the clip leaves once all of it is in, and a failure
/// leaves the clip for the app to send or marks it failed.
///
/// The completion handler is held before the session exists, so events that arrive at once can't miss it. It
/// runs on the main thread, and the session is then invalidated, which lets the session and this delegate go.
public final class ClipBackgroundUpload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Every background session Perch makes for clips starts with this, after the app's bundle identifier.
    public static let identifierMark = ".clips."

    public let outbox: ClipOutbox
    public let identifier: String
    private let lock = NSLock()
    private var finished: [@Sendable () -> Void] = []
    private var session: URLSession?
    private var invalidated = false
    /// Each task's reply so far, for the Relay's words when it refuses a clip. Capped, as it is only ever an error.
    private var replies: [Int: Data] = [:]

    /// A new background session for an extension launch: `<prefix>.clips.<uuid>`.
    public static func newIdentifier(prefix: String) -> String { prefix + identifierMark + UUID().uuidString }

    public static func isClipSession(_ identifier: String) -> Bool { identifier.contains(identifierMark) }

    /// A background session, for the share extension and for the app when the system wakes it with that
    /// session's events. `whenFinished` is the system's completion handler, if there is one.
    public convenience init(outbox: ClipOutbox, identifier: String, sharedContainer: String?, whenFinished: (@Sendable () -> Void)? = nil) {
        self.init(outbox: outbox, identifier: identifier, makeSession: { delegate in
            let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
            configuration.sharedContainerIdentifier = sharedContainer
            configuration.sessionSendsLaunchEvents = true
            configuration.isDiscretionary = false
            return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        }, whenFinished: whenFinished)
    }

    /// `makeSession` builds the session with this as its delegate; tests pass an ordinary one.
    public init(outbox: ClipOutbox, identifier: String, makeSession: (ClipBackgroundUpload) -> URLSession, whenFinished: (@Sendable () -> Void)?) {
        self.outbox = outbox
        self.identifier = identifier
        super.init()
        if let whenFinished { finished.append(whenFinished) }
        let made = makeSession(self)
        lock.withLock { session = made }
    }

    /// The session while it is valid.
    public var currentSession: URLSession? { lock.withLock { session } }
    public var isInvalidated: Bool { lock.withLock { invalidated } }

    /// Hands every part of a clip not yet sent to the system, media first, and notes the hand-over.
    public func submit(_ entry: ClipOutbox.Entry, with uploader: ClipUploader) {
        guard let session = currentSession else { return }
        outbox.markSubmitted(entry)
        for media in entry.envelope.blobs where !outbox.isSent(.blob(media.sha256), of: entry) {
            let task = session.uploadTask(with: uploader.blobRequest(media), fromFile: entry.mediaFile(media.sha256))
            task.taskDescription = ClipOutbox.taskDescription(entry: entry.name, part: .blob(media.sha256))
            task.resume()
        }
        let task = session.uploadTask(with: uploader.clipRequest(), fromFile: entry.envelopeFile)
        task.taskDescription = ClipOutbox.taskDescription(entry: entry.name, part: .clip)
        task.resume()
    }

    /// The extension is done adding parts: the session finishes them, then lets go.
    public func finishSubmitting() {
        currentSession?.finishTasksAndInvalidate()
    }

    /// Another handler to run once the system has delivered every event for this session.
    public func whenFinished(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { finished.append(handler) }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            var reply = replies[dataTask.taskIdentifier] ?? Data()
            if reply.count < 16_384 { reply.append(data.prefix(16_384 - reply.count)) }
            replies[dataTask.taskIdentifier] = reply
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let reply = lock.withLock { replies.removeValue(forKey: task.taskIdentifier) }
        guard let label = task.taskDescription, let parsed = ClipOutbox.parseTaskDescription(label) else { return }
        let status = error == nil ? (task.response as? HTTPURLResponse)?.statusCode : nil
        outbox.record(parsed.part, of: parsed.entry, status: status, body: reply)
    }

    /// Every event is in: the completion handlers run on the main thread, as Apple asks, and the session goes.
    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handlers = lock.withLock { () -> [@Sendable () -> Void] in
            defer { finished = [] }
            return finished
        }
        DispatchQueue.main.async {
            for handler in handlers { handler() }
            session.finishTasksAndInvalidate()
        }
    }

    public func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        lock.withLock {
            invalidated = true
            self.session = nil
        }
    }
}
