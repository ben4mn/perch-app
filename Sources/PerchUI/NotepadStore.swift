import Foundation
import PerchKit
import SwiftUI

/// Today's notepad in the Mac's notch: one Markdown file a day, saved automatically.
@MainActor
public final class NotepadStore: ObservableObject {
    @Published public var text = "" {
        didSet { if text != oldValue, !isShowingOnly { scheduleSave() } }
    }
    /// The setting Settings, Notch writes: the folder the daily pages go in.
    public static let folderKey = "notepadFolder"
    public static let defaultFolder = "Personal/Daily"
    public var folder: String { defaults.string(forKey: Self.folderKey) ?? Self.defaultFolder }
    /// True while a snapshot puts today's file in the card, so showing it never writes it back.
    private var isShowingOnly = false

    private let model: AppModel
    private let defaults: UserDefaults
    private let currentDay: () -> String
    private let saveDelay: UInt64
    private var day = ""
    private var saveTask: Task<Void, Never>?

    /// - Parameters:
    ///   - defaults: Where the folder setting is read. Tests pass their own.
    ///   - today: Today's date as `YYYY-MM-DD`. The model's by default; tests turn the day over.
    ///   - saveDelay: How long typing has to pause before the page is saved, in nanoseconds.
    public init(model: AppModel, defaults: UserDefaults = .standard, today: (() -> String)? = nil, saveDelay: UInt64 = 500_000_000) {
        self.model = model
        self.defaults = defaults
        currentDay = today ?? { [unowned model] in model.today }
        self.saveDelay = saveDelay
    }

    public var path: String { "\(folder)/\(currentDay()).md" }

    /// Reloads when the day changes or another device updated the file. Showing the page is never a
    /// reason to save it: on a new day that would write an empty page.
    public func refresh() {
        let disk = (try? model.vault?.read(path)) ?? ""
        if day != currentDay() || saveTask == nil {
            day = currentDay()
            if text != disk { show(disk) }
        }
    }

    /// Puts text in the card without saving it.
    private func show(_ newText: String) {
        isShowingOnly = true
        text = newText
        isShowingOnly = false
    }

    #if DEBUG
    /// For the snapshot runner: today's notepad as it is on disk, shown and never saved.
    public func debugShowToday() {
        show((try? model.vault?.read(path)) ?? "")
    }
    #endif

    /// Saves what was typed to the page of the day it was typed on, even if midnight passes before the
    /// pause. A page that doesn't exist yet is only made for real words.
    private func scheduleSave() {
        saveTask?.cancel()
        let typed = text, page = path, delay = saveDelay
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self else { return }
            self.saveTask = nil
            guard let vault = self.model.vault, DailyPage.shouldWrite(typed, pageExists: vault.exists(page)) else { return }
            self.model.save(typed, to: page)
            await self.model.reload()
        }
    }

    /// Command-Return: the caret's line becomes a task, and the line keeps a link to it.
    public func makeTask(fromLineAt location: Int) {
        let source = text as NSString
        guard source.length > 0 else { return }
        let range = source.lineRange(for: NSRange(location: min(location, source.length - 1), length: 0))
        var line = source.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("- ") { line.removeFirst(2) }
        if line.hasPrefix("[ ] ") { line.removeFirst(4) }
        guard !line.isEmpty, let task = model.quickAdd(line) else { return }
        let hadNewline = source.substring(with: range).hasSuffix("\n")
        let replacement = "- [[\(String(task.path.dropLast(3)))|\(task.title)]]" + (hadNewline ? "\n" : "")
        text = source.replacingCharacters(in: range, with: replacement)
    }
}
