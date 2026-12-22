import PerchKit
import PerchUI
import SwiftUI

/// Link Health on the Mac: its own window, so it can stay open while each problem is fixed in the main window.
struct LinkHealthWindow: Scene {
    static let id = "link-health"
    let shell: MacShell

    var body: some Scene {
        Window("Link Health", id: Self.id) {
            LinkHealthView(model: shell.model) { path in
                shell.model.route = .file(path)
                shell.services.openMainWindow()
            }
            .perchThemed(ThemeStore.shared)
            .frame(minWidth: 480, idealWidth: 620, minHeight: 420, idealHeight: 640)
        }
        .defaultSize(width: 620, height: 640)
    }
}

/// Go, Link Health.
struct LinkHealthMenuItem: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Link Health") { openWindow(id: LinkHealthWindow.id) }
    }
}
