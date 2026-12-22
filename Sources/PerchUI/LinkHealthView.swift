import PerchKit
import SwiftUI

/// Link Health: links that reach no note, links that could mean more than one note, and notes with no links
/// in or out. Counts at the top; each row opens the note that holds the link (an orphan opens itself).
/// It reads only. The Mac shows it in its own window (Go, Link Health); the iPhone under Settings.
public struct LinkHealthView: View {
    @ObservedObject var model: AppModel
    let open: (String) -> Void
    @State private var health: LinkHealth?
    @Environment(\.perchTheme) private var theme

    /// - Parameter open: opens a note by its path.
    public init(model: AppModel, open: @escaping (String) -> Void) {
        self.model = model
        self.open = open
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionGap) {
                #if os(macOS)
                Text("Link Health").font(.perchTitle).foregroundStyle(theme.text).accessibilityAddTraits(.isHeader)
                #endif
                if let health {
                    counts(health)
                    if health.isClean {
                        EmptyState(
                            symbol: "checkmark.circle", title: "Every link is fine",
                            message: "Each link reaches one note, and every note links to another or has a link to it.", celebrates: true
                        )
                        .frame(minHeight: 240)
                    } else {
                        sections(health)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                }
            }
            .padding(.horizontal, Metrics.screenPadding)
            .padding(.vertical, Metrics.screenPadding)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .perchScreenBackground()
        .navigationTitle("Link Health")
        // Counted again whenever a file is added, removed or changed.
        .task(id: model.files) { await refresh() }
    }

    private func refresh() async {
        let entries = model.files.map { ($0, model.texts[$0.path]) }
        let index = model.links
        let report = await Task.detached(priority: .userInitiated) { LinkHealth(entries: entries, index: index) }.value
        withAnimation(Motion.smooth) { health = report }
    }

    // MARK: Pieces

    private func counts(_ health: LinkHealth) -> some View {
        // Top-aligned, and each label keeps room for two lines, so the tiles are one height in every row.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: Metrics.gap, alignment: .top)], alignment: .leading, spacing: Metrics.gap) {
            stat(health.broken.count, "Broken links", "exclamationmark.triangle", health.broken.isEmpty ? theme.textMuted : theme.danger)
            stat(health.ambiguous.count, "Links to two or more notes", "arrow.triangle.branch", health.ambiguous.isEmpty ? theme.textMuted : theme.warning)
            stat(health.orphans.count, "Notes with no links", "circle.dashed", health.orphans.isEmpty ? theme.textMuted : theme.info)
        }
    }

    @ViewBuilder
    private func sections(_ health: LinkHealth) -> some View {
        if !health.broken.isEmpty {
            card("Broken links", "These links reach no note. Fix the name, or make the note.") {
                ForEach(Array(health.broken.enumerated()), id: \.offset) { item in
                    row(symbol: "exclamationmark.triangle", tint: theme.danger, link: item.element.target, detail: "In \(item.element.source)") {
                        open(item.element.source)
                    }
                }
            }
        }
        if !health.ambiguous.isEmpty {
            card("Links to two or more notes", "More than one note has this name. Rename one, or link to it by its path.") {
                ForEach(Array(health.ambiguous.enumerated()), id: \.offset) { item in
                    row(
                        symbol: "arrow.triangle.branch", tint: theme.warning, link: item.element.target,
                        detail: "In \(item.element.source). Could be \(item.element.candidates.joined(separator: ", "))."
                    ) { open(item.element.source) }
                }
            }
        }
        if !health.orphans.isEmpty {
            card("Notes with no links", "Nothing links to these notes, and they link to nothing. Tasks, clips and daily pages are left out.") {
                ForEach(health.orphans, id: \.self) { path in
                    let file = VaultFile(path: path)
                    row(symbol: "doc.text", tint: theme.textMuted, title: file.title, detail: file.folder.isEmpty ? "Top of the notebook" : file.folder) {
                        open(path)
                    }
                }
            }
        }
    }

    private func stat(_ value: Int, _ label: String, _ symbol: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol).font(.perchBody.weight(.semibold)).foregroundStyle(tint).frame(height: 18)
            Text("\(value)").font(.system(.title, design: .rounded).weight(.bold)).monospacedDigit().foregroundStyle(theme.text)
                .contentTransition(.numericText())
            Text(label).font(.perchCaption).foregroundStyle(theme.textSecondary).lineLimit(2, reservesSpace: true)
        }
        .padding(Metrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func card<Content: View>(_ title: String, _ explanation: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Metrics.tightGap) {
            SectionLabel(title)
            Text(explanation).font(.perchCaption).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, Metrics.tightGap)
            content()
        }
        .padding(Metrics.cardPadding + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    /// One problem: a link as written (or a note's title), and where it is. A click opens that note.
    private func row(symbol: String, tint: Color, link: String? = nil, title: String? = nil, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol).font(.perchCaption.weight(.semibold)).foregroundStyle(tint).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    if let link {
                        Text("[[\(link)]]").font(.system(.body, design: .monospaced)).foregroundStyle(theme.text).lineLimit(2)
                    } else if let title {
                        Text(title).font(.perchRow).foregroundStyle(theme.text).lineLimit(2)
                    }
                    Text(detail).font(.perchCaption).foregroundStyle(theme.textSecondary).lineLimit(3).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right").font(.perchCaption).foregroundStyle(theme.textMuted)
            }
            .padding(.vertical, Metrics.rowPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(PerchPressStyle())
        .accessibilityHint("Opens the note")
    }
}
