import PerchKit
import SwiftUI

// New folders, Move to…, the trash, and the Settings switch that turns the last two on, for both apps.
// The logic is in AppModel+Vault.swift and in PerchKit (VaultMove, Trash, FolderMarker).

// MARK: - Prompts

/// The New Folder prompt and the Move to… picker. `RootOverlays` adds them to every window.
struct VaultOverlays: ViewModifier {
    @ObservedObject var model: AppModel
    @State private var folderName = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: model.pendingNewFolder) { _, folder in
                if folder != nil { folderName = "" }
            }
            .alert(
                model.pendingNewFolder.map { $0.isEmpty ? "New folder" : "New folder in \(($0 as NSString).lastPathComponent)" } ?? "New folder",
                isPresented: Binding(get: { model.pendingNewFolder != nil }, set: { if !$0 { model.pendingNewFolder = nil } })
            ) {
                TextField("Name", text: $folderName)
                Button("Create") {
                    if let parent = model.pendingNewFolder { model.createFolder(named: folderName, in: parent) }
                    model.pendingNewFolder = nil
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) { model.pendingNewFolder = nil }
            } message: {
                Text("An empty folder is kept, and syncs to every device.")
            }
            .sheet(item: Binding(
                get: { model.pendingMove.map(PendingMove.init) },
                set: { model.pendingMove = $0?.path }
            )) { pending in
                MoveToSheet(model: model, path: pending.path)
            }
    }

    private struct PendingMove: Identifiable {
        var path: String
        var id: String { path }
    }
}

/// Picks the folder for Move to…: every folder in the notebook, with a filter.
struct MoveToSheet: View {
    @ObservedObject var model: AppModel
    let path: String
    @State private var filter = ""
    @State private var chosen: String?
    @Environment(\.perchTheme) private var theme

    private var name: String {
        model.vault?.isFolder(path) == true ? (path as NSString).lastPathComponent : VaultFile(path: path).title
    }

    private var current: String { (path as NSString).deletingLastPathComponent }

    private var folders: [String] {
        let needle = jsTrim(filter)
        let all = model.moveDestinations
        guard !needle.isEmpty else { return all }
        return all.filter { !$0.isEmpty && $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Move \u{201C}\(name)\u{201D}").font(.perchStyle(.headline))
                Text("Choose a folder. Links to it update automatically.")
                    .font(.perchStyle(.callout)).foregroundStyle(theme.textSecondary)
            }
            TextField("Filter folders", text: $filter)
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(folders, id: \.self) { folder in row(folder) }
                }
            }
            .frame(minHeight: 220)
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
            HStack {
                Button("Cancel") { model.pendingMove = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Move") {
                    guard let chosen else { return }
                    model.pendingMove = nil
                    model.move(path, toFolder: chosen)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(chosen == nil)
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 440, height: 480)
        #else
        .presentationDetents([.large])
        #endif
        .perchPresented()
    }

    private func row(_ folder: String) -> some View {
        let allowed = model.canMove(path, toFolder: folder)
        let selected = chosen == folder
        let depth = folder.isEmpty ? 0 : folder.split(separator: "/").count - 1
        return Button {
            chosen = folder
        } label: {
            HStack(spacing: 8) {
                Image(systemName: folder.isEmpty ? "tray.full" : (selected ? "folder.fill" : "folder"))
                    .foregroundStyle(selected ? theme.accent : theme.textSecondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(folder.isEmpty ? "Top level" : (folder as NSString).lastPathComponent)
                        .font(.perchRow).foregroundStyle(theme.text).lineLimit(1)
                    if depth > 0, !jsTrim(filter).isEmpty {
                        Text((folder as NSString).deletingLastPathComponent).font(.perchCaption).foregroundStyle(theme.textMuted).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if folder == current {
                    Text("Here now").font(.perchCaption).foregroundStyle(theme.textMuted)
                }
            }
            .padding(.leading, CGFloat(jsTrim(filter).isEmpty ? depth : 0) * 14)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? theme.accentSoft : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!allowed)
        .opacity(allowed ? 1 : 0.4)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Menus

/// "Move to…" for a note, board, whiteboard or folder, and "Move to Trash…" for a folder, when the
/// notebook has them turned on. A task moves between areas with its own menu instead.
@ViewBuilder @MainActor
func vaultItemButtons(model: AppModel, path: String, isFolder: Bool) -> some View {
    if model.features.move, isFolder || VaultFile.classify(path) != .task {
        Button { model.pendingMove = path } label: { Label("Move to…", systemImage: "folder") }
    }
    if isFolder, model.features.trash {
        Button(role: .destructive) { model.pendingFileDelete = path } label: { Label("Move to Trash…", systemImage: "trash") }
    }
}

/// The delete confirmation's words: moving to the trash while it is on, gone for good while it is off.
enum DeleteWording {
    static func title(_ name: String, trash: Bool) -> String {
        trash ? "Move \u{201C}\(name)\u{201D} to the Trash?" : "Delete \(name)?"
    }

    static func button(trash: Bool) -> String { trash ? "Move to Trash" : "Delete" }

    static func message(trash: Bool) -> String {
        trash ? "You can restore it from the Trash for 30 days." : "Its file is removed. It stays recoverable in Git history once synced."
    }

    /// The menu item that asks.
    static func menu(trash: Bool) -> String { trash ? "Move to Trash…" : "Delete…" }
}

// MARK: - Dragging to a folder (Mac)

extension View {
    /// Lets a note or folder be dragged onto a folder, while moving is turned on. The Mac only.
    @ViewBuilder
    func vaultDraggable(_ path: String, model: AppModel) -> some View {
        #if os(macOS)
        if model.features.move, VaultFile.classify(path) != .task {
            draggable(VaultMove.dragToken(path))
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Takes notes and folders dropped on a folder (empty is the top level) and moves them into it.
    func vaultDropTarget(_ folder: String, model: AppModel) -> some View {
        modifier(VaultDropTarget(model: model, folder: folder))
    }
}

private struct VaultDropTarget: ViewModifier {
    @ObservedObject var model: AppModel
    let folder: String
    @State private var targeted = false
    @Environment(\.perchTheme) private var theme

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .dropDestination(for: String.self) { tokens, _ in
                let paths = tokens.compactMap(VaultMove.path(fromDragToken:))
                guard model.features.move, !paths.isEmpty else { return false }
                var moved = false
                for path in paths where model.canMove(path, toFolder: folder) {
                    moved = model.move(path, toFolder: folder) || moved
                }
                return moved
            } isTargeted: { targeted = $0 }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(theme.accent, lineWidth: 2)
                    .opacity(targeted && model.features.move ? 1 : 0)
                    .allowsHitTesting(false)
            }
        #else
        content
        #endif
    }
}

// MARK: - The trash

/// What is in the trash, newest first, with Restore, Delete Forever and Empty Trash, each after a yes.
/// The Mac shows it from the bottom of the sidebar; the iPhone from Settings.
public struct TrashView: View {
    @ObservedObject var model: AppModel
    @State private var restoring: Trash.Entry?
    @State private var deleting: Trash.Entry?
    @State private var emptying = false
    @Environment(\.perchTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    /// The Mac shows a Done button, because the view is a sheet there.
    var showsDone = false

    public init(model: AppModel, showsDone: Bool = false) {
        self.model = model
        self.showsDone = showsDone
    }

    public var body: some View {
        let entries = model.trashEntries
        VStack(alignment: .leading, spacing: 0) {
            header(entries)
                .padding(.horizontal, Metrics.screenPadding)
                .padding(.top, showsDone ? 20 : 8)
                .padding(.bottom, 12)
            if entries.isEmpty {
                EmptyState(
                    symbol: "trash",
                    title: "The trash is empty",
                    message: model.features.trash
                        ? "Deleted notes and folders stay here for 30 days, then they are deleted for good."
                        : "The trash is off. Turn on trash and moving in Settings, once every device runs Perch 0.3.0."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(entries) { row($0) }
                    }
                    .padding(.horizontal, Metrics.screenPadding)
                    .padding(.bottom, Metrics.screenPadding)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 440)
        #else
        .navigationTitle("Trash")
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .perchScreenBackground()
        .confirmationDialog(
            restoring.map { "Restore \u{201C}\($0.title)\u{201D}?" } ?? "Restore?",
            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
            titleVisibility: .visible, presenting: restoring
        ) { entry in
            Button("Restore") { model.restore(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("It goes back to \(entry.originalFolder.isEmpty ? "the top level" : entry.originalFolder). If that name is taken, \"(restored)\" is added to it.")
        }
        .confirmationDialog(
            deleting.map { "Delete \u{201C}\($0.title)\u{201D} forever?" } ?? "Delete forever?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { entry in
            Button("Delete Forever", role: .destructive) { model.deleteForever(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It can't be restored from the Trash after this.")
        }
        .confirmationDialog("Empty the trash?", isPresented: $emptying, titleVisibility: .visible) {
            Button("Empty Trash", role: .destructive) { model.emptyTrash() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(entries.count == 1 ? "The one item in the trash is deleted for good." : "All \(entries.count) items in the trash are deleted for good.")
        }
    }

    private func header(_ entries: [Trash.Entry]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if showsDone { Text("Trash").font(.perchTitle).foregroundStyle(theme.text) }
                Text(entries.isEmpty ? "Nothing here" : FolderListing.counted(entries.count, "item") + " · deleted for good after 30 days")
                    .font(.perchCaption).foregroundStyle(theme.textSecondary)
            }
            Spacer()
            Button(role: .destructive) { emptying = true } label: { Text("Empty Trash") }
                .disabled(entries.isEmpty)
            if showsDone {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func row(_ entry: Trash.Entry) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: entry.isFolder ? "folder" : entry.kind.map(fileIcon) ?? "doc.on.doc")
                .font(.perchBody)
                .foregroundStyle(theme.textSecondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.perchRow).foregroundStyle(theme.text).lineLimit(1)
                Text(detail(entry)).font(.perchCaption).foregroundStyle(theme.textMuted).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("Restore") { restoring = entry }
            Button(role: .destructive) { deleting = entry } label: {
                Image(systemName: "trash.slash")
            }
            .help("Delete forever")
            .accessibilityLabel("Delete \(entry.title) forever")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, Metrics.dense(9))
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
        .contextMenu {
            Button("Restore") { restoring = entry }
            Button("Delete Forever…", role: .destructive) { deleting = entry }
        }
    }

    /// "From Personal/Daily · Today, 4:48 PM · me", with the size of a folder.
    private func detail(_ entry: Trash.Entry) -> String {
        var parts = ["From " + (entry.originalFolder.isEmpty ? "the top level" : entry.originalFolder)]
        if let date = entry.date { parts.append(friendlyModified(date, today: model.today)) }
        if let who = entry.who { parts.append(who) }
        if entry.isFolder { parts.append(FolderListing.counted(entry.fileCount, "file")) }
        return parts.joined(separator: " · ")
    }
}

/// The Trash row at the bottom of the Mac's sidebar. It shows while the trash is on, or holds something.
struct TrashSidebarEntry: View {
    @ObservedObject var model: AppModel
    @State private var showing = false

    var body: some View {
        let count = model.trashEntries.count
        if model.features.trash || count > 0 {
            SidebarRow(title: "Trash", symbol: count > 0 ? "trash.fill" : "trash", count: count, inset: 6, select: { showing = true })
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .accessibilityHint("Shows deleted notes and folders")
                .sheet(isPresented: $showing) {
                    TrashView(model: model, showsDone: true).perchPresented()
                }
        }
    }
}

// MARK: - Settings

/// Settings, Trash and moving: whether they are on, and the one button that turns both on for every device.
/// The state is one line of status with an icon, not a pair of rows that look like switches: only the button
/// changes it, and it changes it in the notebook, for every device at once.
public struct NotebookFeaturesSettings: View {
    @ObservedObject var model: AppModel
    @State private var confirming = false
    @Environment(\.perchTheme) private var theme

    public init(model: AppModel) { self.model = model }

    /// The status line for the notebook's switch, and its icon.
    static func status(_ features: NotebookFeatures) -> (text: String, symbol: String, isOn: Bool) {
        switch (features.trash, features.move) {
        case (true, true): ("Trash and moving are on for every device.", "checkmark.circle.fill", true)
        case (false, false): ("Trash and moving are off on every device.", "pause.circle", false)
        case (true, false): ("The trash is on and moving is off, for every device.", "circle.lefthalf.filled", false)
        case (false, true): ("Moving is on and the trash is off, for every device.", "circle.lefthalf.filled", false)
        }
    }

    public var body: some View {
        let features = model.features
        let status = Self.status(features)
        Label {
            Text(status.text).foregroundStyle(theme.text)
        } icon: {
            Image(systemName: status.symbol).foregroundStyle(status.isOn ? theme.success : theme.textSecondary)
        }
        .accessibilityElement(children: .combine)
        Text(features == .allOn
            ? "Deleted notes and folders go to the Trash for 30 days. Move to… and dragging put notes and folders in other folders, and links to them update."
            : "While this is off, deleting a note removes it for good, and notes can be renamed but not moved to another folder. Older versions of Perch don't know the Trash, so these wait until every device has 0.3.0.")
            .font(.perchStyle(.caption)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if features != .allOn {
            Button("Turn on trash and moving for every device") { confirming = true }
                .disabled(model.vault == nil)
                .confirmationDialog("Turn on trash and moving?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Turn On") { model.turnOnNotebookFeatures() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Do this only once every Mac and the iPhone run Perch 0.3.0. An older Perch shows the Trash as an ordinary folder, and a note deleted on one device can come back on another. The choice is saved in the notebook, so it reaches every device.")
                }
        }
    }
}

extension SidebarEntry {
    /// The file's path when this row is a file.
    var filePath: String? {
        if case .file = kind, case let .file(path) = route { return path }
        return nil
    }
}
