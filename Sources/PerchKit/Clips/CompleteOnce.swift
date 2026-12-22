import Foundation

/// Passes on only the first answer it is given. A background refresh ends either when its work is done or
/// when the system says its time is up, from another thread; the system must hear `setTaskCompleted` once.
public final class CompleteOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let complete: (Bool) -> Void

    public init(_ complete: @escaping (Bool) -> Void) {
        self.complete = complete
    }

    public var isDone: Bool { lock.withLock { done } }

    public func callAsFunction(_ success: Bool) {
        let first = lock.withLock { () -> Bool in
            defer { done = true }
            return !done
        }
        if first { complete(success) }
    }
}
