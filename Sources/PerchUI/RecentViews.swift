import PerchKit
import SwiftUI

// Recent (the Mac's sidebar, the top of the iPhone's Notes) and the Mac's Back and Forward buttons.
// What they list comes from `PaneNavigator`; see PaneNavigation.swift.

/// "14:05" today, "Yesterday", then "Mon" within the week and "Dec 12" before that: when a file was last
/// edited, short enough for a sidebar row.
func recentShortDate(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
    guard let date else { return "" }
    if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
    if let week = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)), date >= week, date <= now {
        return date.formatted(.dateTime.weekday(.abbreviated))
    }
    return date.formatted(.dateTime.month(.abbreviated).day())
}

/// The file showing in the main pane, which Recent leaves out: it is already in front of you.
@MainActor
private func showingFile(_ model: AppModel) -> String? {
    if case let .file(path)? = model.route { return path }
    return nil
}

#if os(macOS)
/// Back and Forward at the leading edge of the Mac window's toolbar. With tabs on, each tab has its own
/// and these are not shown.
public struct HistoryButtons: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var panes: PaneNavigator

    public init(model: AppModel) {
        self.model = model
        _panes = ObservedObject(wrappedValue: model.panes)
    }

    public var body: some View {
        ControlGroup {
            Button { model.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                .disabled(!panes.history.canGoBack)
                .help("Back")
            Button { model.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                .disabled(!panes.history.canGoForward)
                .help("Forward")
        }
        .controlGroupStyle(.navigation)
        .labelStyle(.iconOnly)
    }
}

/// Go, Back and Go, Forward (Cmd-[ and Cmd-]). Always on: the menu bar builds these once and doesn't
/// follow the history, so a dimmed item would stay dimmed (the pane check caught it). With nowhere to go
/// they do nothing; the toolbar's buttons dim.
public struct HistoryMenuItems: View {
    let model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        Button("Back") { model.goBack() }.keyboardShortcut("[")
        Button("Forward") { model.goForward() }.keyboardShortcut("]")
    }
}
#endif

/// Recent, at the top of the sidebar's Notes: what was viewed on this Mac, and what was edited most
/// recently on any device. Two short lists; the header folds them away.
struct RecentSidebarSection: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var panes: PaneNavigator
    @State private var expanded = true
    @Environment(\.perchTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Tabs: the workspace, where there is one, for "Open in New Tab" in each row's menu.
    @Environment(\.perchWorkspace) private var workspace
    static let rows = 5

    init(model: AppModel) {
        self.model = model
        _panes = ObservedObject(wrappedValue: model.panes)
    }

    var body: some View {
        let showing = showingFile(model)
        let viewed = model.files.isEmpty ? [] : panes.recent.viewedFiles(excluding: showing, limit: Self.rows)
        let edited = Array(panes.edited.lazy.filter { $0.path != showing }.prefix(Self.rows))
        if !viewed.isEmpty || !edited.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                header
                if expanded {
                    if !viewed.isEmpty {
                        subLabel("Viewed")
                        ForEach(viewed) { file in row(file, detail: "", list: "viewed") }
                    }
                    if !edited.isEmpty {
                        subLabel("Edited")
                        ForEach(edited) { file in row(file, detail: recentShortDate(file.lastEdited), list: "edited") }
                    }
                }
                Rectangle().fill(theme.hairline).frame(height: 1).padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 6)
            }
            .transition(.opacity)
        }
    }

    private var header: some View {
        Button {
            withMotion(Motion.smooth, reduceMotion: reduceMotion) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                SectionLabel("Recent")
                Image(systemName: "chevron.right")
                    .font(.perchFixed(size: 8, weight: .bold))
                    .foregroundStyle(theme.textMuted)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Spacer(minLength: 0)
            }
            .padding(.leading, 12)
            .padding(.top, 2)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expanded ? "Hide recent notes" : "Show recent notes")
        .accessibilityLabel("Recent")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }

    private func subLabel(_ text: String) -> some View {
        Text(text)
            .font(.perchCaption.weight(.medium))
            .foregroundStyle(theme.textMuted)
            .padding(.leading, 14)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ file: VaultFile, detail: String, list: String) -> some View {
        RecentSidebarRow(title: file.title, symbol: fileIcon(file.kind), detail: detail, folder: file.folder) {
            model.route = .file(file.path)
        }
        .id("recent-\(list):\(file.path)")
        .contextMenu {
            Button("Open") { model.route = .file(file.path) }
            WorkspaceOpenButtons(store: workspace, item: .file(file.path))
            Button("Show in Folder") { model.route = .folder(file.folder) }
        }
    }
}

/// A sidebar row for a recent file: its icon and name, and when it was edited.
private struct RecentSidebarRow: View {
    let title: String
    let symbol: String
    let detail: String
    let folder: String
    let select: () -> Void
    @State private var hovering = false
    @Environment(\.perchTheme) private var theme

    var body: some View {
        Button(action: select) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.perchFixed(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 18)
                Text(title).font(.perchBody).foregroundStyle(theme.text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if !detail.isEmpty {
                    Text(detail).font(.perchCaption).monospacedDigit().foregroundStyle(theme.textMuted).lineLimit(1)
                }
            }
            .frame(minHeight: Metrics.row(26))
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? theme.wash : Color.clear))
        .onHover { hovering = $0 }
        .motion(Motion.quick, value: hovering)
        .help(folder.isEmpty ? title : "\(title), in \(folder)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(detail.isEmpty ? title : "\(title), edited \(detail)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, select)
    }
}

#if os(iOS)
/// Recent, at the top of the iPhone's Notes: what was viewed on this phone, and what was edited most
/// recently on any device. Three of each, so the folders stay in reach.
struct RecentNotesSection: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var panes: PaneNavigator
    let open: (String) -> Void
    @Environment(\.perchTheme) private var theme
    @Environment(\.perchSelectedPath) private var selectedPath
    static let rows = 3

    init(model: AppModel, open: @escaping (String) -> Void) {
        self.model = model
        _panes = ObservedObject(wrappedValue: model.panes)
        self.open = open
    }

    var body: some View {
        let viewed = model.files.isEmpty ? [] : panes.recent.viewedFiles(excluding: selectedPath, limit: Self.rows)
        let edited = Array(panes.edited.lazy.filter { $0.path != selectedPath }.prefix(Self.rows))
        if !viewed.isEmpty || !edited.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.tightGap) {
                if !viewed.isEmpty { group("Viewed", viewed, dated: false) }
                if !edited.isEmpty { group("Edited", edited, dated: true) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recent")
        }
    }

    private func group(_ title: String, _ files: [VaultFile], dated: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel(title).padding(.bottom, 2)
            ForEach(files) { file in
                RecentNoteRow(file: file, detail: caption(file, dated: dated)) { open(file.path) }
            }
        }
    }

    private func caption(_ file: VaultFile, dated: Bool) -> String {
        let folder = file.folder.isEmpty ? "Notes" : (file.folder as NSString).lastPathComponent
        let date = dated ? recentShortDate(file.lastEdited) : ""
        return date.isEmpty ? folder : "\(folder) · \(date)"
    }
}

/// One recent file on the iPhone: a finger-sized row like the folder's own.
private struct RecentNoteRow: View {
    let file: VaultFile
    let detail: String
    let action: () -> Void
    @Environment(\.perchTheme) private var theme

    var body: some View {
        let tint = FileLook.tint(file.kind, theme: theme)
        Button(action: action) {
            HStack(spacing: Metrics.gap) {
                Image(systemName: fileIcon(file.kind))
                    .font(.perchFixed(size: 14, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: Metrics.scaled(30), height: Metrics.scaled(30))
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.15)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.title).font(.perchRow).foregroundStyle(theme.text).lineLimit(1)
                    Text(detail).font(.perchCaption).foregroundStyle(theme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: Metrics.tightGap)
            }
            .padding(.horizontal, Metrics.cardPadding - 2)
            .padding(.vertical, Metrics.dense(7))
            .frame(maxWidth: .infinity, minHeight: Metrics.minTap, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PerchPressStyle())
        .accessibilityLabel("\(file.title), \(detail)")
    }
}
#endif
