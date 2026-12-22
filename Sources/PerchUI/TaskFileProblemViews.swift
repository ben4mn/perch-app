import PerchKit
import SwiftUI

/// A line above every task view while some files in a Tasks folder can't be read as tasks:
/// "2 task files couldn't be read". It opens to list each file, what is wrong with it, and a way to open it.
/// Perch never changes those files itself.
struct TaskFileProblemsNotice: View {
    @ObservedObject var model: AppModel
    @State private var expanded = false
    @Environment(\.perchTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let problems = model.unreadableTaskFiles
        if let summary = TaskFileProblem.summary(problems) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withMotion(Motion.smooth, reduceMotion: reduceMotion) { expanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warning)
                        Text(summary).font(.perchCaption.weight(.semibold)).foregroundStyle(theme.text)
                        Spacer(minLength: 6)
                        Text(expanded ? "Hide" : "Show").font(.perchCaption.weight(.medium)).foregroundStyle(theme.accent)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(expanded ? "Hides the list of files" : "Lists the files and what is wrong with each")
                if expanded {
                    ForEach(problems) { problem in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(problem.path).font(.perchCaption).foregroundStyle(theme.text).textSelection(.enabled)
                                Text(problem.explanation).font(.perchCaption).foregroundStyle(theme.textSecondary)
                            }
                            Spacer(minLength: 6)
                            if problem.reason != .unreadable {
                                Button("Open") { model.route = .file(problem.path) }
                                    .buttonStyle(.plain)
                                    .font(.perchCaption.weight(.medium))
                                    .foregroundStyle(theme.accent)
                                    .help("Open the file to fix it")
                            }
                        }
                    }
                    Text("These files are in a Tasks folder, so Perch looks for a task in each. Nothing is changed in them.")
                        .font(.perchCaption).foregroundStyle(theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous).fill(theme.warning.opacity(0.1)))
            .padding(.horizontal, Metrics.screenPadding - 8)
            .padding(.top, 6)
            .transition(.opacity)
        }
    }
}
