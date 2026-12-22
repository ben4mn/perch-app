import AppKit
import PerchUI

/// Back and Forward for the main window from the mouse's side buttons (AppKit's buttons 3 and 4), the way
/// Finder and Safari take them. With tabs on, they move the focused tab instead.
@MainActor
enum HistoryMouse {
    private static var monitor: Any?

    /// Watches for the side buttons once per launch. Other windows (the notch, Settings) are left alone.
    static func install(shell: MacShell) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak shell] event in
            MainActor.assumeIsolated {
                guard let shell, let window = shell.mainWindow, event.window === window else { return event }
                switch event.buttonNumber {
                case 3:
                    shell.goBack()
                    return nil
                case 4:
                    shell.goForward()
                    return nil
                default:
                    return event
                }
            }
        }
    }
}

extension MacShell {
    /// Back in the main window: the focused tab's own history with tabs on, the window's without.
    func goBack() {
        if WorkspaceStore.isEnabled { workspace.goBack() } else { model.goBack() }
    }

    func goForward() {
        if WorkspaceStore.isEnabled { workspace.goForward() } else { model.goForward() }
    }
}
