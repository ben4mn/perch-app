import Foundation
import PerchKit

/// Sends the notch's "Save to Perch" clips to the Relay, which files them as cards in the notebook.
///
/// A clip goes into the outbox first (Application Support, beside Perch's other files), then up to the
/// Relay; it leaves the outbox only when the Relay has it. One that can't go now (offline, no token yet, the
/// Relay down) waits there and is tried again on the next save, at launch and every ten minutes.
/// The in-memory shelf is unchanged: saving copies a clip out, and the shelf keeps its own limits.
@MainActor
final class ClipSender: ObservableObject {
    /// The area clips from this Mac go to, in preferences.
    static let areaKey = "clipArea"
    static let retryInterval: TimeInterval = 10 * 60

    enum Outcome: Equatable {
        case sent
        /// Kept in the outbox to be sent later, and why. `entry` names it there.
        case waiting(String, entry: String)
        /// Nothing to send: an empty clip, or a file too big or gone. Or the Relay refused it for good (400 or
        /// 413), and it is kept as failed with the Relay's reason.
        case refused(String)
    }

    let outbox: ClipOutbox
    /// Clips that are sent automatically.
    @Published private(set) var waiting = 0
    /// Clips the Relay refused for good (400 or 413). Kept until Retry or Discard in Settings.
    @Published private(set) var failed = 0
    /// The most recent of those, for Settings.
    @Published private(set) var newestFailure: ClipOutbox.Failure?
    /// The Relay refused the token (401 or 403) and no clip has gone through since.
    @Published private(set) var tokenRejected = false
    @Published private(set) var problem: String?
    /// One send at a time. A save made during a send goes right after it, in the same run, not on the next
    /// ten-minute round (`ClipSendQueue`).
    private let queue: ClipSendQueue
    private var retry: Timer?

    init(outbox: ClipOutbox, uploader: @escaping () async -> ClipUploader?) {
        self.outbox = outbox
        // The address and token are read when a clip is sent (the token from the Keychain, off the main thread).
        queue = ClipSendQueue(outbox: outbox, uploader: uploader)
        refreshCounts()
        scheduleRetry()
    }

    private func refreshCounts() {
        waiting = outbox.waitingCount
        failed = outbox.failedCount
        newestFailure = outbox.newestFailure
        tokenRejected = outbox.tokenRejected != nil
    }

    /// Why a clip in the outbox didn't go, for its card: nil while it waits or once it is sent.
    func failure(ofEntry name: String) -> ClipOutbox.Failure? {
        outbox.entry(named: name).flatMap(outbox.failure(of:))
    }

    func isSent(entry name: String) -> Bool { outbox.entry(named: name) == nil }

    /// Settings' "Retry Failed": failed clips go back with the waiting ones, and are sent now.
    func retryFailed() async {
        outbox.retryFailed()
        refreshCounts()
        await sendWaiting()
    }

    /// Settings' "Discard Failed", after the user said yes: deletes them and their files.
    func discardFailed() {
        outbox.discardFailed()
        refreshCounts()
    }

    /// A new token was saved: what the old one was refused for no longer holds.
    func tokenChanged() {
        outbox.clearTokenRejected()
        refreshCounts()
    }

    static var area: ClipEnvelope.Area {
        UserDefaults.standard.string(forKey: areaKey).flatMap(ClipEnvelope.Area.init(rawValue:)) ?? .personal
    }

    /// Keeps the clip, then sends everything waiting.
    func save(_ envelope: ClipEnvelope, media: [ClipMediaFile]) async -> Outcome {
        let envelope = envelope.limited()
        guard envelope.hasContent || !media.isEmpty else { return .refused("There is nothing in this clip to save.") }
        let outbox = outbox
        let kept = await Task.detached(priority: .userInitiated) { () -> Result<ClipOutbox.Entry, Error> in
            Result { try outbox.add(envelope, media: media) }
        }.value
        let entry: ClipOutbox.Entry
        switch kept {
        case let .success(added): entry = added
        case let .failure(error as ClipOutbox.AddError): return .refused(error.errorDescription ?? "There is nothing in this clip to save.")
        case let .failure(error): return .refused("Perch couldn't keep the clip on this Mac: \(error.localizedDescription)")
        }
        // A save made during a send waits for it and goes in the same run.
        await sendWaiting()
        guard let still = outbox.entry(named: entry.name) else { return .sent }
        if let failure = outbox.failure(of: still) { return .refused(Self.describe(failure)) }
        return .waiting(problem ?? "It waits on this Mac and is sent later.", entry: entry.name)
    }

    /// Sends every clip waiting. Reads the token only when there is something to send. Called during a send,
    /// it returns when that send, which takes in the new clips too, is done.
    func sendWaiting() async {
        refreshCounts()
        defer {
            refreshCounts()
            scheduleRetry()
        }
        switch await queue.send() {
        case .nothingWaiting:
            problem = nil
        case .noUploader:
            problem = "Add the Relay address and the clip token in Settings, Agents, to send clips."
        case let .sent(report):
            problem = report.failure.map(Self.describe)
        }
    }

    private func scheduleRetry() {
        retry?.invalidate()
        retry = nil
        guard waiting > 0 else { return }
        let timer = Timer(timeInterval: Self.retryInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.sendWaiting() }
            }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        retry = timer
    }

    static func describe(_ failure: ClipOutbox.Failure) -> String {
        "The Relay refused it (HTTP \(failure.status)): \(failure.reason)"
    }

    static func describe(_ failure: ClipUploader.Failure) -> String {
        switch failure {
        case .refused: return "The Relay refused the clip token: it is wrong, or lacks the clip scope. Paste it again in Settings, Agents."
        case let .rejected(status, reason): return "The Relay refused a clip (HTTP \(status)): \(reason)"
        case let .status(code): return "The Relay answered with an error (HTTP \(code)). Clips wait and are tried again."
        case .network: return "Can't reach the Relay. Clips wait on this Mac and are sent once it answers."
        case .unreadable: return "A waiting clip couldn't be read."
        }
    }
}
