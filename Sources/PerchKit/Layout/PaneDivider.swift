import CoreGraphics

/// The line between two panes that a person drags to share the room: a note's editor and its preview, and the
/// Mac's task panel and what is beside it.
///
/// The line is drawn thin and grabbed by a wider grip. The panes stop at the grip's edges, so no text view or
/// web page lies under it, and their own cursors (the I-beam, WebKit's arrow) can't fight the grip's. While
/// the line is dragged only the line moves; the panes take their new widths once, when it is let go, because
/// laying a long note out again took 50 ms at every step of a drag.
public enum PaneDivider {
    /// The grab area, across the line.
    public static let gripWidth: CGFloat = 12
    /// The line as drawn.
    public static let lineWidth: CGFloat = 1
}

/// Where a note's editor, its preview and the line between them go, side by side in a pane `width` wide.
public struct NoteSplitLayout: Equatable, Sendable {
    /// The editor's share of the width is kept within this.
    public static let fractionRange: ClosedRange<Double> = 0.28...0.72

    public var editorX: CGFloat
    public var editorWidth: CGFloat
    public var readerX: CGFloat
    public var readerWidth: CGFloat
    /// The grip's leading edge. It is `PaneDivider.gripWidth` wide.
    public var gripX: CGFloat
    /// The middle of the line, and of the grip.
    public var lineX: CGFloat

    /// - Parameter fraction: the editor's share of the width.
    public init(width: CGFloat, fraction: Double, previewOnLeft: Bool) {
        let share = Self.clamp(fraction)
        let line = (width * CGFloat(previewOnLeft ? 1 - share : share)).rounded()
        let half = PaneDivider.gripWidth / 2
        let leftWidth = max(line - half, 0)
        let rightX = line + half
        let rightWidth = max(width - rightX, 0)
        if previewOnLeft {
            (readerX, readerWidth, editorX, editorWidth) = (0, leftWidth, rightX, rightWidth)
        } else {
            (editorX, editorWidth, readerX, readerWidth) = (0, leftWidth, rightX, rightWidth)
        }
        gripX = line - half
        lineX = line
    }

    public static func clamp(_ fraction: Double) -> Double {
        min(max(fraction, fractionRange.lowerBound), fractionRange.upperBound)
    }

    /// The editor's share once the line is dragged `distance` points sideways (right is positive) from where
    /// `fraction` put it.
    public static func dragged(_ fraction: Double, by distance: CGFloat, width: CGFloat, previewOnLeft: Bool) -> Double {
        let start = clamp(fraction)
        guard width > 0 else { return start }
        let change = Double(distance / width)
        return clamp(previewOnLeft ? start - change : start + change)
    }
}
