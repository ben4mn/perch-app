import PerchKit
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The grab area of a divider (see `PaneDivider`). It reports how far it has been dragged sideways since the
/// press, while dragging and once let go. It draws nothing: the line is drawn by whoever places it.
struct DividerGrip: View {
    var onChange: (CGFloat) -> Void
    var onEnd: (CGFloat) -> Void

    var body: some View {
        #if os(macOS)
        ResizeGrip(onChange: onChange, onEnd: onEnd)
        #else
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { onChange($0.translation.width) }
                    .onEnded { onEnd($0.translation.width) }
            )
        #endif
    }
}

/// The line itself, thin, in the border colour, or the accent while it is being dragged.
struct DividerLine: View {
    var active: Bool
    @Environment(\.perchTheme) private var theme

    var body: some View {
        Rectangle()
            .fill(active ? theme.accent : theme.border)
            .frame(width: PaneDivider.lineWidth)
            .allowsHitTesting(false)
    }
}

#if os(macOS)
/// The Mac's grip, an AppKit view, so its cursor is a cursor rectangle of its own and the drag is its own
/// mouse events. The SwiftUI handle it replaces pushed the cursor on hover and popped it on leaving, which
/// went out of step whenever the handle moved or went away under the pointer, while the text view's and the
/// web page's cursors underneath kept taking over.
private struct ResizeGrip: NSViewRepresentable {
    var onChange: (CGFloat) -> Void
    var onEnd: (CGFloat) -> Void

    func makeNSView(context: Context) -> ResizeGripView { ResizeGripView(frame: .zero) }

    func updateNSView(_ view: ResizeGripView, context: Context) {
        view.onChange = onChange
        view.onEnd = onEnd
    }
}

/// See `ResizeGrip`. While dragging, the window's other cursor rectangles are off, so crossing the editor
/// never shows its I-beam, and they come back however the drag ends.
final class ResizeGripView: NSView {
    var onChange: (CGFloat) -> Void = { _ in }
    var onEnd: (CGFloat) -> Void = { _ in }
    private var pressedAt: CGFloat?
    private var latest: CGFloat = 0
    /// The window whose cursor rectangles this drag turned off.
    private weak var pausedWindow: NSWindow?

    static var cursor: NSCursor {
        if #available(macOS 15.0, *) { return .columnResize }
        return .resizeLeftRight
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: Self.cursor)
    }

    // The grip moves when a drag ends and the panes take their new widths: its cursor goes with it.
    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        window?.invalidateCursorRects(for: self)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        pressedAt = event.locationInWindow.x
        latest = 0
        if let window, window.areCursorRectsEnabled {
            window.disableCursorRects()
            pausedWindow = window
        }
        Self.cursor.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressedAt else { return }
        Self.cursor.set()
        latest = event.locationInWindow.x - pressedAt
        onChange(latest)
    }

    override func mouseUp(with event: NSEvent) {
        guard let pressedAt else { return }
        latest = event.locationInWindow.x - pressedAt
        finish()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if pressedAt != nil { finish() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func finish() {
        pressedAt = nil
        if let window = pausedWindow {
            window.enableCursorRects()
            window.resetCursorRects()
            pausedWindow = nil
        }
        onEnd(latest)
    }
}
#endif
