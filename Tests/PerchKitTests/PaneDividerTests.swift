import XCTest
@testable import PerchKit
@testable import PerchUI
#if canImport(AppKit)
import AppKit
#endif

/// The line between a note's editor and its preview, and the task panel's edge. Reported as "jumpy and hard to
/// grab". The grip was 11 points (the task panel's 9, half of it under the panel), the text view's and the web
/// page's own cursors reached under it, and each step of a drag laid both panes out again: 50 ms a step for a
/// long note, measured by SplitCheck.
final class PaneDividerTests: XCTestCase {
    // MARK: The note's editor and preview

    func testTheGripIsWideAndTheLineThin() {
        XCTAssertGreaterThanOrEqual(PaneDivider.gripWidth, 12)
        XCTAssertEqual(PaneDivider.lineWidth, 1)
    }

    func testThePanesStopAtTheGripSoTheirCursorsCantReachIt() {
        for previewOnLeft in [false, true] {
            for width in [700.0, 913, 1180, 1601] as [CGFloat] {
                for fraction in [0.1, 0.28, 0.5, 0.613, 0.72, 0.9] {
                    let layout = NoteSplitLayout(width: width, fraction: fraction, previewOnLeft: previewOnLeft)
                    let gripEnd = layout.gripX + PaneDivider.gripWidth
                    let (left, right) = previewOnLeft
                        ? ((layout.readerX, layout.readerWidth), (layout.editorX, layout.editorWidth))
                        : ((layout.editorX, layout.editorWidth), (layout.readerX, layout.readerWidth))
                    XCTAssertEqual(left.0, 0)
                    XCTAssertEqual(left.0 + left.1, layout.gripX, "the left pane ends where the grip starts")
                    XCTAssertEqual(right.0, gripEnd, "the right pane starts where the grip ends")
                    XCTAssertEqual(right.0 + right.1, width, "and reaches the edge")
                    XCTAssertEqual(layout.lineX, layout.gripX + PaneDivider.gripWidth / 2, "the line is in the middle of its grip")
                }
            }
        }
    }

    func testTheEditorsShareStaysWithinItsLimits() {
        XCTAssertEqual(NoteSplitLayout.clamp(0.1), NoteSplitLayout.fractionRange.lowerBound)
        XCTAssertEqual(NoteSplitLayout.clamp(0.95), NoteSplitLayout.fractionRange.upperBound)
        XCTAssertEqual(NoteSplitLayout.clamp(0.5), 0.5)
        let narrow = NoteSplitLayout(width: 1000, fraction: 0.01, previewOnLeft: false)
        XCTAssertEqual(narrow.lineX, 280)
    }

    func testTheLineSitsWhereTheEditorsShareSays() {
        XCTAssertEqual(NoteSplitLayout(width: 1000, fraction: 0.5, previewOnLeft: false).lineX, 500)
        XCTAssertEqual(NoteSplitLayout(width: 1000, fraction: 0.6, previewOnLeft: false).lineX, 600)
        // The preview on the left: the editor's share is measured from the right.
        XCTAssertEqual(NoteSplitLayout(width: 1000, fraction: 0.6, previewOnLeft: true).lineX, 400)
    }

    func testDraggingTheLineChangesTheEditorsShare() {
        XCTAssertEqual(NoteSplitLayout.dragged(0.5, by: 100, width: 1000, previewOnLeft: false), 0.6, accuracy: 1e-9)
        XCTAssertEqual(NoteSplitLayout.dragged(0.5, by: -100, width: 1000, previewOnLeft: false), 0.4, accuracy: 1e-9)
        // With the preview on the left, dragging right gives the editor less.
        XCTAssertEqual(NoteSplitLayout.dragged(0.5, by: 100, width: 1000, previewOnLeft: true), 0.4, accuracy: 1e-9)
        XCTAssertEqual(NoteSplitLayout.dragged(0.5, by: 900, width: 1000, previewOnLeft: false), NoteSplitLayout.fractionRange.upperBound)
        XCTAssertEqual(NoteSplitLayout.dragged(0.5, by: 50, width: 0, previewOnLeft: false), 0.5)
    }

    // MARK: The task panel's edge

    func testTheTaskPanelsGripIsWholeAndAboveThePanel() {
        // The grip reaches across a gutter left of the hairline, the hairline, and into the panel's own margin.
        XCTAssertGreaterThanOrEqual(TaskPanelLayout.gripWidth, 12)
        XCTAssertEqual(TaskPanelLayout.gutter + 1 + TaskPanelLayout.gripIntoPanel, TaskPanelLayout.gripWidth)
        XCTAssertGreaterThan(TaskPanelLayout.gutter, 0, "the list or note stops before the grip")
        XCTAssertLessThan(TaskPanelLayout.gripIntoPanel, 12, "the panel's fields start further in")
    }

    func testTheTaskPanelsEdgeFollowsTheDragAndClamps() {
        XCTAssertEqual(TaskPanelLayout.edge(width: 420, available: 1100), 1100 - 420 - 1)
        XCTAssertEqual(TaskPanelLayout.dragged(from: 420, by: -80, available: 1400), 500)
    }

    // MARK: The Mac's grip

    #if os(macOS)
    private func mouse(_ type: NSEvent.EventType, x: CGFloat, window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 10), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                           context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
    }

    @MainActor
    func testTheMacGripReportsTheDragAndPutsTheCursorsBack() {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        let grip = ResizeGripView(frame: NSRect(x: 100, y: 0, width: PaneDivider.gripWidth, height: 100))
        window.contentView?.addSubview(grip)
        var moves: [CGFloat] = []
        var ended: CGFloat?
        grip.onChange = { moves.append($0) }
        grip.onEnd = { ended = $0 }

        XCTAssertTrue(grip.acceptsFirstMouse(for: nil), "a click on the grip in a window behind still drags")
        XCTAssertFalse(grip.mouseDownCanMoveWindow)
        grip.mouseDown(with: mouse(.leftMouseDown, x: 106, window: window))
        XCTAssertFalse(window.areCursorRectsEnabled, "while dragging, the text view's I-beam can't take over the cursor")
        grip.mouseDragged(with: mouse(.leftMouseDragged, x: 96, window: window))
        grip.mouseDragged(with: mouse(.leftMouseDragged, x: 60, window: window))
        grip.mouseUp(with: mouse(.leftMouseUp, x: 58, window: window))
        XCTAssertEqual(moves, [-10, -46])
        XCTAssertEqual(ended, -48)
        XCTAssertTrue(window.areCursorRectsEnabled, "and afterwards every view has its own cursor again")
    }

    @MainActor
    func testAGripTakenAwayMidDragPutsTheCursorsBack() {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        let grip = ResizeGripView(frame: NSRect(x: 100, y: 0, width: PaneDivider.gripWidth, height: 100))
        window.contentView?.addSubview(grip)
        var ended: CGFloat?
        grip.onEnd = { ended = $0 }
        grip.mouseDown(with: mouse(.leftMouseDown, x: 106, window: window))
        grip.mouseDragged(with: mouse(.leftMouseDragged, x: 120, window: window))
        grip.removeFromSuperview()
        XCTAssertTrue(window.areCursorRectsEnabled)
        XCTAssertEqual(ended, 14, "the drag ends where it got to")
    }
    #endif
}
