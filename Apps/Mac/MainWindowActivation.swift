import AppKit
import PerchKit
import PerchUI

/// Shows the main window for the Dock, a `perch://` link, the notch and the menus, and brings Perch in front
/// only when `ActivationPolicy` says so. Every step is written to the activation log (`ActivationLog`).
@MainActor
enum MainWindowActivation {
    /// Set as this copy quits to restart onto an update: from then on nothing shows the window.
    static var restartingForUpdate = false

    static var context: ActivationContext {
        let launched = NSRunningApplication.current.launchDate ?? Date()
        return ActivationContext(
            isActive: NSApp.isActive,
            launchedByUpdater: ActivationContext.launchedByUpdater(arguments: ProcessInfo.processInfo.arguments),
            secondsSinceLaunch: Date().timeIntervalSince(launched),
            restartingForUpdate: restartingForUpdate
        )
    }

    /// - Parameters:
    ///   - window: the main window, if Perch still holds one.
    ///   - openNew: opens a new main window, when none is left.
    static func show(for reason: ActivationReason, source: String, window: NSWindow?, openNew: () -> Void) {
        let why = reason.rawValue
        switch ActivationPolicy.mainWindow(for: reason, context: context) {
        case .nothing:
            ActivationLog.record("ignored", reason: why, source: source)
            return
        case .showOnly:
            break
        case .showAndActivate:
            ActivationLog.record("activate", reason: why, source: source)
            NSApp.activate(ignoringOtherApps: true)
        }
        switch MainWindowReopen.action(window: window.map { .init(isVisible: $0.isVisible, isMiniaturized: $0.isMiniaturized) }) {
        case .bringForward:
            ActivationLog.record("makeKeyAndOrderFront", reason: why, source: source)
            window?.makeKeyAndOrderFront(nil)
        case .restore:
            ActivationLog.record("deminiaturize, makeKeyAndOrderFront", reason: why, source: source)
            window?.deminiaturize(nil)
            window?.makeKeyAndOrderFront(nil)
        case .openNew:
            ActivationLog.record("openWindow", reason: why, source: source)
            openNew()
        }
    }
}
