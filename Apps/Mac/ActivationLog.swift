import AppKit
import os
import PerchKit

/// One line in the system log each time Perch brings itself or one of its windows forward, with the reason,
/// the line of code that asked, whether Perch was already the app in front, and which app was. Perch was seen
/// pop in front of another app and it couldn't be caught on screen; these lines name the cause next time.
///
///     log show --last 1d --info --predicate 'subsystem == "<the app's bundle ID>" && category == "activation"'
enum ActivationLog {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Perch", category: "activation")

    /// - Parameters:
    ///   - action: what was done: `activate`, `makeKeyAndOrderFront`, `orderFrontRegardless` and the like.
    ///   - reason: why, in a few words.
    ///   - source: the code that asked, as `file:line`.
    @MainActor
    static func record(_ action: String, reason: String, source: String) {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
        let active = NSApp.isActive
        logger.notice("\(action, privacy: .public) reason=\(reason, privacy: .public) from=\(source, privacy: .public) perchActive=\(active, privacy: .public) front=\(front, privacy: .public)")
    }

    @MainActor
    static func record(_ action: String, reason: String, file: String = #fileID, line: Int = #line) {
        record(action, reason: reason, source: "\(file):\(line)")
    }
}
