import PerchKit
import SwiftUI

/// How wide the Mac's task panel is.
public enum TaskPanelLayout {
    public static let minWidth: CGFloat = 340
    public static let maxWidth: CGFloat = 620
    public static let defaultWidth: CGFloat = 420
    /// What the list or note keeps beside the panel.
    public static let contentRoom: CGFloat = 380
    /// The panel's width when the window can't give both their room.
    public static let narrowestWidth: CGFloat = 300

    /// The saved width, kept between the limits, and narrower when the list or note needs the room.
    public static func width(saved: CGFloat, available: CGFloat) -> CGFloat {
        let wanted = min(max(saved, minWidth), maxWidth)
        return max(narrowestWidth, min(wanted, available - contentRoom))
    }

    /// The width while the panel's left edge is dragged: left (a negative distance) widens it.
    public static func dragged(from start: CGFloat, by distance: CGFloat, available: CGFloat) -> CGFloat {
        width(saved: start - distance, available: available)
    }

    /// The edge's grip (see `PaneDivider`): a gutter left of the hairline, which the list or note beside the
    /// panel stops short of, the hairline, and a little of the panel's own margin. It sits above the panel; the
    /// old 9-point grip was half under the panel's background.
    public static let gutter: CGFloat = 4
    public static let gripIntoPanel: CGFloat = 7
    public static var gripWidth: CGFloat { gutter + 1 + gripIntoPanel }

    /// Where the hairline is, from the leading edge of the column, for a panel `width` wide.
    public static func edge(width: CGFloat, available: CGFloat) -> CGFloat {
        available - width - 1
    }
}

#if os(macOS)
/// The Mac's task panel: Perch's own column at the trailing edge of the list or note, shown exactly while a
/// task is selected. It replaces SwiftUI's inspector, which reported itself closed late when a panel opened
/// soon after another closed, and so closed the new panel by itself (a quarter of quick reopens in the
/// navigation stress test). Its left edge drags to resize it, and the width is remembered.
public struct TaskPanelColumn<Content: View>: View {
    @ObservedObject var model: AppModel
    let content: Content
    @AppStorage("taskPanelWidth") private var savedWidth = Double(TaskPanelLayout.defaultWidth)
    /// The width the edge has been dragged to, while it is.
    @State private var dragWidth: CGFloat?
    @Environment(\.perchTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: AppModel, @ViewBuilder content: () -> Content) {
        self.model = model
        self.content = content()
    }

    public var body: some View {
        GeometryReader { proxy in
            let available = proxy.size.width
            let width = TaskPanelLayout.width(saved: CGFloat(savedWidth), available: available)
            HStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if let task = model.task(id: model.selectedTaskID) {
                    HStack(spacing: 0) {
                        // The list or note stops short of the grip, so its own cursors don't reach under it.
                        theme.background.frame(width: TaskPanelLayout.gutter).ignoresSafeArea()
                        Rectangle()
                            .fill(theme.hairline)
                            .frame(width: 1)
                            .frame(maxHeight: .infinity)
                            .ignoresSafeArea()
                        ZStack {
                            TaskDetailHost(model: model, task: task)
                                .id(task.id)
                                .transition(.perchSwap(reduceMotion: reduceMotion))
                        }
                        .frame(width: width)
                        .frame(maxHeight: .infinity)
                        .background(theme.background.ignoresSafeArea())
                    }
                    // Above the panel, not under its background.
                    .overlay(alignment: .leading) { grip(width: width, available: available) }
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                }
            }
            // While the edge is dragged only a line follows the pointer; the panel takes its width once let go.
            .overlay(alignment: .topLeading) {
                if let dragWidth {
                    DividerLine(active: true)
                        .frame(maxHeight: .infinity)
                        .ignoresSafeArea()
                        .padding(.leading, TaskPanelLayout.edge(width: dragWidth, available: available))
                }
            }
            .motion(Motion.smooth, value: model.selectedTaskID)
        }
    }

    /// The grab area over the panel's edge.
    private func grip(width: CGFloat, available: CGFloat) -> some View {
        DividerGrip(
            onChange: { distance in dragWidth = TaskPanelLayout.dragged(from: width, by: distance, available: available) },
            onEnd: { distance in
                savedWidth = Double(TaskPanelLayout.dragged(from: width, by: distance, available: available))
                dragWidth = nil
            }
        )
        .frame(width: TaskPanelLayout.gripWidth)
        .frame(maxHeight: .infinity)
        .ignoresSafeArea()
        .accessibilityElement()
        .accessibilityLabel("Resize task panel")
        .accessibilityValue("\(Int(width)) points wide")
        .accessibilityAdjustableAction { direction in
            let step: CGFloat = direction == .increment ? 40 : -40
            savedWidth = Double(TaskPanelLayout.width(saved: width + step, available: available))
        }
    }
}

#endif
