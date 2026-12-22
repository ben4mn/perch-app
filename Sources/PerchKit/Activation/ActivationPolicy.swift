import Foundation

/// Why Perch was asked to show its main window.
public enum ActivationReason: String, Sendable, CaseIterable {
    /// A reopen: a click on the Dock icon, Finder, Spotlight, or `open` while Perch runs. macOS has already
    /// brought Perch forward for the ones a person made; `open -g` (the updater's relaunch) doesn't.
    case dockReopen = "dock-reopen"
    /// A `perch://` link from another app, such as a key on a button panel.
    case link
    /// Something the person did in Perch: a button in the notch, a menu command.
    case userAction = "user-action"
}

/// What Perch knows about itself when it is asked to show its main window.
public struct ActivationContext: Equatable, Sendable {
    /// Perch is already the app in front.
    public var isActive: Bool
    /// This copy was opened by the updater after an automatic update (`ActivationPolicy.updaterRelaunchArgument`).
    public var launchedByUpdater: Bool
    public var secondsSinceLaunch: TimeInterval
    /// This copy is quitting so the updated one can open.
    public var restartingForUpdate: Bool

    public init(isActive: Bool, launchedByUpdater: Bool, secondsSinceLaunch: TimeInterval, restartingForUpdate: Bool) {
        self.isActive = isActive
        self.launchedByUpdater = launchedByUpdater
        self.secondsSinceLaunch = secondsSinceLaunch
        self.restartingForUpdate = restartingForUpdate
    }

    public static func launchedByUpdater(arguments: [String]) -> Bool {
        arguments.contains(ActivationPolicy.updaterRelaunchArgument)
    }
}

/// Whether Perch may come in front of the app being used, and when the notch orders its window front.
///
/// Perch was seen popping in front while another app was in use. Three ways it could, from the code: the main
/// window brought Perch forward whatever asked for it, a reopen included; after an automatic update the new
/// copy was opened with `open -g` a second after the old one was told to quit, so when the old one was still
/// there the open arrived as a reopen, and the reopen brought Perch forward; and the notch ordered its window
/// front at every app switch and space change. Now only something done in Perch (or a link to it) brings it
/// forward, a reopen leaves that to macOS, which does it for a click on the Dock, the relaunch waits for the
/// old copy to quit, and the notch orders its window front only when it isn't showing.
public enum ActivationPolicy {
    /// Passed to the copy the updater opens, so it knows a reopen in its first moments is the updater's.
    public static let updaterRelaunchArgument = "-perchRelaunchedByUpdater"
    /// How long after the updater opens Perch a reopen that arrives with Perch behind is taken as the updater's.
    public static let updaterQuietPeriod: TimeInterval = 20

    public enum MainWindow: Equatable, Sendable {
        /// Leave everything as it is.
        case nothing
        /// Bring the window forward among Perch's own, without making Perch the app in front. When macOS has
        /// made Perch the app in front (a click on the Dock), the window comes in front with it.
        case showOnly
        /// Make Perch the app in front, and show the window.
        case showAndActivate
    }

    public static func mainWindow(for reason: ActivationReason, context: ActivationContext) -> MainWindow {
        if context.restartingForUpdate { return .nothing }
        switch reason {
        case .userAction, .link:
            return .showAndActivate
        case .dockReopen:
            if context.launchedByUpdater, context.secondsSinceLaunch < updaterQuietPeriod, !context.isActive { return .nothing }
            return .showOnly
        }
    }

    public enum NotchOrdering: Equatable, Sendable {
        case orderFront, orderOut, leave
    }

    /// What to do with a notch's window after an app switch, a space change or a full-screen check.
    public static func notchPanel(putAway: Bool, isShowing: Bool) -> NotchOrdering {
        if putAway { return isShowing ? .orderOut : .leave }
        return isShowing ? .leave : .orderFront
    }
}

/// How Perch opens its new copy after an update: a shell script, run as Perch quits, that waits until this
/// copy has gone and then opens the new one. It used to wait one second and hope; a copy still quitting got
/// the open as a reopen, which brought it forward, and no new copy opened at all. In the background (the
/// automatic update) the new copy is opened with `-g` and `updaterRelaunchArgument`.
///
/// The script reads `PERCH_APP` (the app's path) and `PERCH_PID` (this copy's process) from its environment.
public enum UpdateRelaunch {
    /// - Parameter opener: the `open` to use; tests pass a stand-in.
    public static func script(inBackground: Bool, opener: String = "/usr/bin/open") -> String {
        // Up to 30 seconds for this copy to finish quitting.
        let wait = "i=0; while kill -0 \"$PERCH_PID\" 2>/dev/null && [ \"$i\" -lt 150 ]; do sleep 0.2; i=$((i+1)); done; "
        return wait + (inBackground
            ? "\(opener) -g \"$PERCH_APP\" --args \(ActivationPolicy.updaterRelaunchArgument)"
            : "\(opener) \"$PERCH_APP\"")
    }
}
