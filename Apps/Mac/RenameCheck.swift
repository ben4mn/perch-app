#if DEBUG
import AppKit
import PerchKit
import PerchUI

/// The rename check, run by NavStress with `-perchNavStressRename`. In the real main window, on a copy of a
/// notebook, it makes a new note, types in it, renames it the ways a person does (Return in the title, a
/// click back into the text, and Rename… from a menu while the text has the keyboard), keeps typing, and
/// then reads the files on disk. Everything typed must be in the renamed file, and the old name must be gone.
@MainActor
enum RenameCheck {
    struct Result: Codable {
        var name: String
        var from = ""
        var to = ""
        var onDisk = ""
        var oldFileExists = false
        var log: [String] = []
        var problems: [String] = []
    }

    struct Report: Codable {
        var results: [Result]
        var passed: Int
        var failed: Int
    }

    enum Way: String, CaseIterable {
        case titleReturn = "Return in the title"
        case titleClickAway = "Click back into the text"
        case menu = "Rename… while typing"
    }

    static func run(shell: MacShell, window: NSWindow, keys: @escaping (String, UInt16, NSEvent.ModifierFlags) -> Void) async -> Report {
        let model = shell.model
        window.makeKey()
        var results: [Result] = []
        results.append(Result(name: "key window", log: ["\(NSApp.keyWindow === window)"]))
        for (index, way) in Way.allCases.enumerated() {
            var result = Result(name: way.rawValue)
            model.route = .today
            await pause(0.5)
            let before: String? = nil
            keys("n", 45, .command)
            var path: String?
            for _ in 0..<20 {
                await pause(0.15)
                if case let .file(now)? = model.route, now != before { path = now; break }
            }
            guard let path, let root = model.vault?.root else {
                result.problems.append("Cmd+N made no note")
                results.append(result)
                continue
            }
            await pause(1.2)
            result.from = path
            type("before ", in: window)
            await pause(1.0)
            let newTitle = "Renamed \(index + 1)"
            result.to = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(newTitle + ".md")
            switch way {
            case .titleReturn, .titleClickAway:
                guard let field = PasteCheck.titleField(in: window) else {
                    result.problems.append("no title field")
                    results.append(result)
                    continue
                }
                window.makeFirstResponder(field)
                await pause(0.3)
                (window.firstResponder as? NSTextView)?.string = newTitle
                (window.firstResponder as? NSTextView)?.didChangeText()
                await pause(0.3)
                if way == .titleReturn {
                    keys("\r", 36, [])
                } else if let editor = window.contentView.flatMap(EditorDebug.editor(in:)) {
                    // What a click in the text does: the text takes the keyboard from the title.
                    window.makeFirstResponder(editor)
                    result.log.append("after the click: \(describe(window.firstResponder)), route \(String(describing: model.route)), title \(PasteCheck.titleField(in: window)?.stringValue ?? "-")")
                }
            case .menu:
                // What Rename… does once its dialog is answered. The text had the keyboard before the dialog.
                model.rename(path, to: newTitle)
            }
            // Typing goes on, a letter every 0.1 s for 2 s, wherever the keyboard now is.
            for (tick, letter) in "after rename".enumerated() {
                await pause(0.1)
                let responder = describe(window.firstResponder)
                if result.log.last?.hasSuffix(responder) != true { result.log.append("\(Double(tick + 1) / 10)s \(responder)") }
                type(String(letter), in: window)
            }
            await pause(1.5)
            result.onDisk = (try? String(contentsOf: root.appendingPathComponent(result.to), encoding: .utf8)) ?? "(no file)"
            result.oldFileExists = FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
            if !result.onDisk.contains("before") { result.problems.append("the text typed before the rename is not in the renamed file") }
            if !result.onDisk.contains("after rename") { result.problems.append("the text typed after the rename is not in the renamed file") }
            if result.oldFileExists { result.problems.append("the old file is back") }
            results.append(result)
        }
        results += await elsewhere(model: model, window: window, keys: keys)
        let failed = results.filter { !$0.problems.isEmpty }.count
        return Report(results: results, passed: results.count - failed, failed: failed)
    }

    /// A new name typed in the title, then the keyboard taken somewhere else: the sidebar, another note, or
    /// a name already taken. The title must never show a name the file doesn't have.
    private static func elsewhere(model: AppModel, window: NSWindow, keys: @escaping (String, UInt16, NSEvent.ModifierFlags) -> Void) async -> [Result] {
        guard let root = model.vault?.root else { return [] }
        var results: [Result] = []
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }
        for (name, newTitle) in [("Title, then the sidebar (or nothing)", "Renamed 4"), ("Title, then another note", "Renamed 5"), ("Title taken, then the text", "Renamed 1")] {
            var result = Result(name: name)
            model.route = .today
            await pause(0.5)
            keys("n", 45, .command)
            var path: String?
            for _ in 0..<20 {
                await pause(0.15)
                if case let .file(now)? = model.route { path = now; break }
            }
            guard let path, let field = await titleField(window) else {
                result.problems.append("no new note or title field")
                results.append(result)
                continue
            }
            result.from = path
            result.to = newTitle + ".md"
            window.makeFirstResponder(field)
            await pause(0.3)
            (window.firstResponder as? NSTextView)?.string = newTitle
            (window.firstResponder as? NSTextView)?.didChangeText()
            await pause(0.3)
            switch name {
            case "Title, then the sidebar (or nothing)":
                let sidebar = window.contentView.flatMap { tables(in: $0).first }
                result.log.append("sidebar list found: \(sidebar != nil)")
                // Without a list to click, something that takes the keyboard and isn't a field: the window.
                window.makeFirstResponder(sidebar)
            case "Title, then another note":
                model.route = .file("Personal/Rules.md")
                await pause(1.0)
                // Back to the new note, under whichever name it now has.
                model.route = .file(exists(result.to) ? result.to : path)
            default:
                if let editor = window.contentView.flatMap(EditorDebug.editor(in:)) { window.makeFirstResponder(editor) }
            }
            await pause(1.5)
            let current: String? = { if case let .file(now)? = model.route { return now }; return nil }()
            let shown = PasteCheck.titleField(in: window)?.stringValue ?? window.title
            result.oldFileExists = exists(path)
            result.onDisk = "route \(current ?? "-"), title shows \(shown.debugDescription), new file exists \(exists(result.to)), banner \(model.banner ?? "-")"
            if let current, shown != VaultFile(path: current).title { result.problems.append("the title shows \(shown.debugDescription) but the file is \(current)") }
            if name == "Title taken, then the text" {
                if !result.oldFileExists { result.problems.append("a taken name renamed the note") }
            } else {
                if result.oldFileExists { result.problems.append("not renamed: the old file is still there") }
                if !exists(result.to) { result.problems.append("no file with the new name") }
            }
            model.banner = nil
            results.append(result)
        }
        return results
    }

    private static func titleField(_ window: NSWindow) async -> NSTextField? {
        for _ in 0..<10 {
            if let field = PasteCheck.titleField(in: window) { return field }
            await pause(0.2)
        }
        return nil
    }

    private static func tables(in view: NSView) -> [NSTableView] {
        ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables)
    }

    /// A keystroke's text, to whatever has the keyboard, as a key press would deliver it.
    private static func type(_ text: String, in window: NSWindow) {
        guard let responder = window.firstResponder as? NSTextView else { return }
        responder.insertText(text, replacementRange: responder.selectedRange())
    }

    private static func describe(_ responder: NSResponder?) -> String {
        guard let responder else { return "nothing" }
        if let text = responder as? NSTextView {
            if text.isFieldEditor { return "a field editor" }
            return "editor \(UInt(bitPattern: ObjectIdentifier(text).hashValue) % 10_000) in window: \(text.window != nil)"
        }
        return String(describing: Swift.type(of: responder))
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
#endif
