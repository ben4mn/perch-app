import PerchKit
import SwiftUI

/// What a quick-add chip says for one token: "Tomorrow", "Fri, Dec 25", "15:00", "every monday · Mon, Dec 21",
/// "Personal", "@claude", "P2", "#home". The notch draws its own chips with the same words.
public enum QuickAddChipText {
    /// A date as a chip says it: "Today" and "Tomorrow" in words, any other day with its weekday ("Fri, Dec 25"),
    /// so "next fri" shows which Friday it means.
    static func day(_ date: String, today: String) -> String {
        if date == today || date == DayMath.adding(days: 1, to: today) { return friendlyDate(date, today: today) }
        return DayLabel.weekdayDate(date, today: today)
    }

    public static func label(for token: QuickAddToken, in analysis: QuickAdd.Analysis, today: String) -> (text: String, symbol: String?) {
        let parsed = analysis.parsed
        switch token.kind {
        case .date:
            return (parsed.due.map { day($0, today: today) } ?? "", "calendar")
        case .time:
            let time = parsed.time ?? ""
            // A time on its own means today: say so, since that is the date the task gets.
            let datedElsewhere = analysis.tokens.contains { $0.kind == .date || $0.kind == .repeating }
            if !datedElsewhere, let due = parsed.due { return (day(due, today: today) + " " + time, "clock") }
            return (time, "clock")
        case .repeating:
            // A repeat sets the first date too ("every month on the 1st" is due on the next 1st), and it has
            // no chip of its own, so the repeat's chip says it.
            let rule = parsed.recurrence ?? ""
            let first = analysis.tokens.contains { $0.kind == .date } ? nil : parsed.due.map { day($0, today: today) }
            return (first.map { rule + " · " + $0 } ?? rule, "repeat")
        case .area:
            return (parsed.area.map(QuickAdd.simplifiedArea) ?? "", "square.stack")
        case .owner:
            return ("@" + (parsed.owner ?? ""), "person")
        case .priority:
            return ("P\(parsed.priority ?? 4)", "flag.fill")
        case let .label(name):
            return ("#" + name, nil)
        }
    }
}

/// What quick add found in the text, as chips. Each chip's x takes its words out of the text, so what
/// is left is what you meant.
struct QuickAddChips: View {
    let analysis: QuickAdd.Analysis
    @Binding var text: String
    let today: String
    /// Called after a token is taken out, to keep the keyboard in the field.
    var removed: () -> Void = {}
    @Environment(\.perchTheme) private var theme

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(analysis.tokens) { token in
                let label = QuickAddChipText.label(for: token, in: analysis, today: today)
                RemovableChip(text: label.text, symbol: label.symbol, tint: tint(for: token)) {
                    text = QuickAdd.removing(token, from: text)
                    removed()
                }
            }
        }
    }

    private func tint(for token: QuickAddToken) -> Color {
        switch token.kind {
        case .date, .time, .repeating: return theme.info
        case .area: return analysis.parsed.area.map { Palette.area($0, theme: theme) } ?? theme.textSecondary
        case .priority: return Palette.priority(analysis.parsed.priority ?? 4, theme: theme)
        case .owner: return theme.textSecondary
        case let .label(name): return Palette.label(name, theme: theme)
        }
    }
}

/// A tinted chip with an x that takes it away.
struct RemovableChip: View {
    var text: String
    var symbol: String?
    var tint: Color
    var remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small).fontWeight(.semibold) }
            Text(text).lineLimit(1)
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.perchFixed(size: 8.5, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(tint.opacity(hovering ? 0.25 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Take \(text) out of the text")
            .accessibilityLabel("Remove \(text)")
        }
        .font(.perchChip)
        .foregroundStyle(tint)
        .padding(.leading, 8).padding(.trailing, 3).padding(.vertical, 2)
        .background(Capsule().fill(tint.opacity(0.14)))
        .fixedSize()
        .motion(Motion.quick, value: hovering)
    }
}

#if DEBUG
/// For the snapshot runner: quick add as it looks with `text` typed, its chips under it. Nothing is added.
public struct QuickAddGallery: View {
    @ObservedObject var model: AppModel
    @State private var text: String
    @Environment(\.perchTheme) private var theme

    public init(model: AppModel, text: String) {
        self.model = model
        _text = State(initialValue: text)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "plus").font(.perchBody.weight(.semibold)).foregroundStyle(theme.accent).frame(width: Metrics.checkSize)
                Text(text).font(.perchRow).foregroundStyle(theme.text)
                Spacer(minLength: 0)
            }
            QuickAddChips(analysis: QuickAdd.analyze(text, areas: model.areas), text: $text, today: model.today)
                .padding(.leading, Metrics.checkSize + 10)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, Metrics.rowPadding + 1)
        .background(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).strokeBorder(theme.accent.opacity(0.7), lineWidth: 1))
    }
}
#endif
