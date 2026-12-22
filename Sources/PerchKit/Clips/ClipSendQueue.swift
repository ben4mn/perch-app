import Foundation

/// One send of the outbox at a time, with nothing left behind.
///
/// `drain` lists the waiting clips when it starts, so a clip saved while a send is under way is not in that
/// list. A call to `send` made then doesn't start a second send or wait for the next timer: it asks the send
/// under way to go round once more, and returns when that round is done, so the new clip goes right after the
/// one before it.
@MainActor
public final class ClipSendQueue {
    public enum Result: Equatable, Sendable {
        /// Nothing was waiting.
        case nothingWaiting
        /// Clips are waiting, but there is no Relay address or token to send them with.
        case noUploader
        /// The last round's report.
        case sent(ClipUploader.Report)
    }

    public let outbox: ClipOutbox
    private let uploader: () async -> ClipUploader?
    private var sending = false
    private var again = false
    private var waiters: [CheckedContinuation<Result, Never>] = []

    public init(outbox: ClipOutbox, uploader: @escaping () async -> ClipUploader?) {
        self.outbox = outbox
        self.uploader = uploader
    }

    public var isSending: Bool { sending }

    /// Sends every waiting clip, going round again while clips arrive during the send.
    public func send() async -> Result {
        if sending {
            again = true
            return await withCheckedContinuation { waiters.append($0) }
        }
        sending = true
        var result = Result.nothingWaiting
        repeat {
            again = false
            guard outbox.waitingCount > 0 else {
                result = .nothingWaiting
                continue
            }
            guard let uploader = await uploader() else {
                result = .noUploader
                continue
            }
            let report = await uploader.drain(outbox)
            result = .sent(report)
            // Offline or a refused token: going round again now would only fail the same way.
            switch report.failure {
            case .network?, .refused?: again = false
            default: break
            }
        } while again
        sending = false
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume(returning: result) }
        return result
    }
}
