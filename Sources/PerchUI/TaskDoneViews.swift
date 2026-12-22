import PerchKit
import SwiftUI

/// Finished tasks for the area in scope, newest first: Today, Yesterday, Earlier this week, Last week,
/// then a month at a time. Dropped tasks (status `cancelled`) show too, marked Dropped, and are never
/// counted as done. Each one can be reopened.
struct DoneTasksScreen: View {
    @ObservedObject var model: AppModel
    @State private var filter = ""
    @State private var collapsed: Set<String> = []
    /// On a compact screen the filter sits behind a button in the counts line until it is asked for.
    @State private var showsFilter = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.perchTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String { TaskScope.title(view: .done, area: model.taskScope) }
    private var isFiltering: Bool { !jsTrim(filter).isEmpty }
    /// " in Personal" inside an area, for empty states.
    private var inScope: String { model.taskScope.map { " in " + QuickAdd.simplifiedArea($0) } ?? "" }

    var body: some View {
        let today = model.today
        let finished = model.listedTasks(.done)
        let listed = finished.filter { TaskTextFilter.matches($0, query: filter) }
        let groups = TaskDone.groups(listed, today: today)
        let showArea = model.taskScope == nil

        HeaderScroll {
            header(finished: finished)
        } content: {
            LazyVStack(alignment: .leading, spacing: 0) {
                if groups.isEmpty { emptyState.frame(minHeight: 340) }
                ForEach(groups) { group in
                    GroupHeaderRow(
                        title: heading(group.kind), tint: nil, count: group.tasks.count, detail: detail(group.kind, today: today),
                        isCollapsed: collapsed.contains(group.id),
                        toggle: {
                            withMotion(Motion.smooth, reduceMotion: reduceMotion) {
                                if collapsed.contains(group.id) { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
                            }
                        }
                    )
                    .padding(.top, group.id == groups.first?.id ? 2 : Metrics.gap)
                    if !collapsed.contains(group.id) {
                        ForEach(group.tasks) { task in
                            DoneTaskRow(model: model, task: task, showArea: showArea, showsDay: showsDay(group.kind))
                        }
                    }
                }
            }
            .padding(.horizontal, Metrics.screenPadding - 8)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(iOS)
        .refreshable { await model.syncNow() }
        .scrollDismissesKeyboard(.interactively)
        #endif
        .motion(Motion.smooth, value: finished.map(\.id))
        .perchScreenBackground()
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: Header

    private func header(finished: [PerchTask]) -> some View {
        let dropped = finished.reduce(0) { $0 + ($1.status == .cancelled ? 1 : 0) }
        let doneToday = finished.reduce(0) { $0 + ($1.status == .done && TaskDone.day($1).map { $0 >= model.today } == true ? 1 : 0) }
        var stats = [HeaderStat(text: "\(finished.count - dropped) done")]
        if doneToday > 0 { stats.append(HeaderStat(text: "\(doneToday) today", symbol: "checkmark.circle.fill", tint: theme.success)) }
        if dropped > 0 { stats.append(HeaderStat(text: "\(dropped) dropped", symbol: "xmark.circle")) }
        let folds = sizeClass == .compact
        let open = !folds || showsFilter || isFiltering
        return ScreenHeader(title: title, stats: stats) {
            if folds {
                FilterToggle(isOpen: open, isFiltering: isFiltering) {
                    withMotion(Motion.smooth, reduceMotion: reduceMotion) {
                        if open { filter = "" }
                        showsFilter = !open
                    }
                }
            }
        } controls: {
            if open {
                HStack(spacing: 8) {
                    FilterField(text: $filter, prompt: "Filter, or #label")
                        #if os(macOS)
                        .frame(maxWidth: 260)
                        #endif
                    Spacer(minLength: 0)
                }
                .transition(.opacity)
            }
        }
    }

    private func heading(_ kind: TaskDone.Group.Kind) -> String {
        if case let .month(month) = kind { return DayLabel.month(month) }
        return kind.title
    }

    private func detail(_ kind: TaskDone.Group.Kind, today: String) -> String? {
        switch kind {
        case .today: return DayLabel.weekdayDate(today, today: today)
        case .yesterday: return DayMath.adding(days: -1, to: today).map { DayLabel.weekdayDate($0, today: today) }
        default: return nil
        }
    }

    /// Under Today and Yesterday the heading says the day; further back each row says its own.
    private func showsDay(_ kind: TaskDone.Group.Kind) -> Bool {
        kind != .today && kind != .yesterday && kind != .undated
    }

    @ViewBuilder
    private var emptyState: some View {
        if isFiltering {
            EmptyState(
                symbol: "line.3.horizontal.decrease.circle", title: "Nothing matches",
                message: "No finished task here matches this filter.", actionTitle: "Clear filter", action: { filter = "" }
            )
        } else {
            EmptyState(
                symbol: "checkmark.circle", title: "Nothing done yet" + inScope,
                message: "Tasks you finish show up here, newest first. Reopen one to put it back on your list.",
                actionTitle: "Back to Today", action: { model.show(view: .today) }
            )
        }
    }
}

/// One finished task: a filled check (or a cross, and "Dropped", for one closed without being done), its
/// title, when it was finished, and Reopen. A tap opens its details, as anywhere else.
struct DoneTaskRow: View {
    @ObservedObject var model: AppModel
    let task: PerchTask
    var showArea = true
    /// Adds the day it was finished, for rows under a heading that covers more than one day.
    var showsDay = true
    @Environment(\.perchWorkspace) private var workspace
    @Environment(\.perchTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isDropped: Bool { task.status == .cancelled }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            mark.padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .font(.perchRow)
                    .foregroundStyle(theme.textSecondary)
                    .strikethrough(isDropped, color: theme.textMuted)
                    .lineLimit(2)
                if theme.display.showsTaskChips, hasChips { chips.padding(.top, 3) }
            }
            Spacer(minLength: 6)
            Button(action: reopen) {
                Label("Reopen", systemImage: "arrow.uturn.backward").labelStyle(CompactLabel())
                    .font(.perchCaption.weight(.medium))
                    .foregroundStyle(theme.accent)
                    .frame(minHeight: Metrics.checkSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Put this task back on your list")
            .accessibilityLabel("Reopen \(task.title)")
        }
        .padding(.vertical, Metrics.rowPadding)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .hoverHighlight(selected: model.selectedTaskID == task.id)
        .onTapGesture { model.selectedTaskID = task.id }
        .contextMenu {
            WorkspaceOpenButtons(store: workspace, item: .file(task.path))
            Button("Reopen", action: reopen)
            Divider()
            Button("Delete", role: .destructive) { model.pendingDelete = task }
        }
        .transition(.perchRow(reduceMotion: reduceMotion))
    }

    @ViewBuilder
    private var mark: some View {
        // Tapping either reopens, as in every other view.
        if isDropped {
            DroppedMark(action: reopen)
        } else {
            // The same circle as an open task, filled.
            CheckCircle(color: Palette.priority(task.priority, theme: theme), isDone: true, action: reopen)
        }
    }

    private func reopen() {
        withMotion(Motion.smooth, reduceMotion: reduceMotion) { model.reopen(task) }
    }

    private var showsArea: Bool { showArea && task.area != model.taskScope }
    private var labels: [String] { Array(TaskViewLists.visibleLabels(task).prefix(3)) }
    private var day: String? { showsDay ? TaskDone.day(task) : nil }

    private var hasChips: Bool { isDropped || day != nil || showsArea || !labels.isEmpty }

    private var chips: some View {
        FlowLayout(spacing: 6) {
            if isDropped { Chip(text: "Dropped", symbol: "xmark", tint: theme.textSecondary, filled: false) }
            // The day it closed. A dropped one's day isn't a success, so it isn't drawn as one.
            if let day {
                Chip(text: DayLabel.weekdayDate(day, today: model.today), symbol: isDropped ? "calendar" : "checkmark",
                     tint: isDropped ? theme.textMuted : theme.success)
            }
            if showsArea {
                Chip(text: QuickAdd.simplifiedArea(task.area), symbol: nil, tint: Palette.area(task.area, theme: theme))
            }
            ForEach(labels, id: \.self) { label in
                Chip(text: "#" + label, symbol: nil, tint: Palette.label(label, theme: theme))
            }
        }
    }
}
