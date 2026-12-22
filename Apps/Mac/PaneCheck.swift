#if DEBUG
import AppKit
import PerchKit
import PerchUI

/// The pane check, run by NavStress with `-perchNavStressPanes`. In the real main window, on a copy of a
/// notebook, it sets up each case of docs/navigation-rules.md, does what a person does (Cmd+N, Cmd+[ and
/// Cmd+], the mouse's side buttons, a perch://task link, a link inside a task), and reads what the main pane
/// and the task panel show afterwards: the model, and whether the panel's X is drawn inside the window.
@MainActor
enum PaneCheck {
    struct Result: Codable {
        var name: String
        var expected = ""
        var got = ""
        var passed = false
    }

    struct Report: Codable {
        var results: [Result]
        var passed: Int
        var failed: Int
        var log: [String] = []
    }

    static func run(shell: MacShell, window: NSWindow, keys: @escaping (String, UInt16, NSEvent.ModifierFlags) -> Void) async -> Report {
        let model = shell.model
        var results: [Result] = []
        var log: [String] = []
        let notes = model.files.filter { $0.kind == .note && !$0.path.hasPrefix("Clips/") }.map(\.path).sorted()
        let tasks = model.tasks.filter(\.isOpen).map(\.id)
        guard notes.count >= 3, tasks.count >= 2 else {
            return Report(results: [], passed: 0, failed: 1, log: ["the notebook needs three notes and two open tasks: \(notes.count), \(tasks.count)"])
        }
        let (a, b, c) = (notes[0], notes[1], notes[2])
        let (t1, t2) = (tasks[0], tasks[1])

        /// Starts a case from a known place, with no panel.
        func reset(_ route: Route) async {
            model.selectedTaskID = nil
            await pause(0.3)
            model.route = route
            await pause(0.6)
        }

        func check(_ name: String, route: Route?, task: String?) async {
            // Long enough for the panel to slide in or out in a parked window.
            await pause(1.0)
            let shown = model.selectedTaskID.map { panelVisible(in: window, task: $0) } ?? false
            let expected = "\(describe(route)), panel \(task ?? "closed")"
            let got = "\(describe(model.route)), panel \(model.selectedTaskID.map { shown ? $0 : "\($0) (not on screen)" } ?? "closed")"
            let passed = model.route == route && model.selectedTaskID == task && (task == nil || shown)
            results.append(Result(name: name, expected: expected, got: got, passed: passed))
        }

        // 1. A note beside a task opened from a link, then Cmd+N: the new note, and no panel.
        await reset(.file(a))
        _ = model.open(.task(id: t1))
        await pause(1.0)
        keys("n", 45, .command)
        var made: Route?
        for _ in 0..<20 {
            await pause(0.15)
            if case let .file(path)? = model.route, path != a { made = .file(path); break }
        }
        await check("Cmd+N with a task open beside a note closes the panel", route: made ?? .file("(no new note)"), task: nil)

        // 2. A task list with a panel, then Cmd+N.
        await reset(.today)
        model.selectedTaskID = t1
        await pause(0.8)
        keys("n", 45, .command)
        made = nil
        for _ in 0..<20 {
            await pause(0.15)
            if case let .file(path)? = model.route { made = .file(path); break }
        }
        await check("Cmd+N with a task open beside Today closes the panel", route: made ?? .file("(no new note)"), task: nil)

        // 3. A task list with a panel, then a note from the sidebar (what a row's click does).
        await reset(.today)
        model.selectedTaskID = t1
        await pause(0.8)
        model.route = .file(b)
        await check("A note from the sidebar closes the panel", route: .file(b), task: nil)

        // 4. A folder from the sidebar.
        await reset(.today)
        model.selectedTaskID = t1
        await pause(0.8)
        model.route = .folder((b as NSString).deletingLastPathComponent)
        await check("A folder from the sidebar closes the panel", route: .folder((b as NSString).deletingLastPathComponent), task: nil)

        // 5. Another task view keeps the panel.
        await reset(.today)
        model.selectedTaskID = t1
        await pause(0.8)
        model.show(view: .upcoming)
        await check("Another task view keeps the panel", route: .upcoming, task: t1)

        // 6. A perch://task link while a note shows: the note stays and the task opens beside it.
        await reset(.file(a))
        _ = model.open(.task(id: t2))
        await check("A task link keeps the note and opens the task beside it", route: .file(a), task: t2)

        // 7. The notch's way, from a note with another task open: the new task replaces it, the note stays.
        model.openTask(t1, from: .outside)
        await check("A task from the notch replaces the open task, beside the same note", route: .file(a), task: t1)

        // 8. A link inside the open task: the note opens and the task stays.
        model.show(.file(c), from: .taskPanel)
        await check("A link inside the open task keeps the task beside the note", route: .file(c), task: t1)

        // 9. A link in the note itself closes the panel.
        model.route = .file(b)
        await check("A link in the note showing closes the panel", route: .file(b), task: nil)

        // 10. Back and Forward with Cmd+[ and Cmd+].
        await reset(.today)
        model.route = .file(a)
        await pause(0.4)
        model.route = .file(b)
        await pause(0.4)
        for top in NSApp.mainMenu?.items ?? [] where top.title == "Go" {
            top.submenu?.update()
            let items = top.submenu?.items.prefix(3).map { "\($0.title) [\($0.keyEquivalent)] enabled \($0.isEnabled)" } ?? []
            log.append("Go menu: \(items), can go back \(model.canGoBack)")
        }
        keys("[", 33, .command)
        log.append("Cmd+[ taken by \(NavStress.lastKeyTaker)")
        await check("Cmd+[ goes back", route: .file(a), task: nil)
        keys("[", 33, .command)
        await check("Cmd+[ again goes back to Today", route: .today, task: nil)
        keys("]", 30, .command)
        await check("Cmd+] goes forward", route: .file(a), task: nil)

        // 11. Back into a note closes the panel; back into a task view keeps it.
        model.route = .today
        await pause(0.4)
        model.selectedTaskID = t2
        await pause(0.8)
        keys("[", 33, .command)
        await check("Back into a note closes the panel", route: .file(a), task: nil)
        model.route = .upcoming
        await pause(0.4)
        model.route = .today
        await pause(0.4)
        model.selectedTaskID = t2
        await pause(0.8)
        keys("[", 33, .command)
        await check("Back into a task view keeps the panel", route: .upcoming, task: t2)

        // 12. The mouse's side buttons.
        await reset(.file(a))
        model.route = .file(b)
        await pause(0.4)
        let backSent = mouseButton(3, in: window)
        await pause(0.4)
        let afterBack = model.route
        let forwardSent = mouseButton(4, in: window)
        log.append("mouse: back event reached the window \(backSent), forward \(forwardSent), after back \(describe(afterBack))")
        await check("The mouse's forward button comes back to the note", route: .file(b), task: nil)
        results[results.count - 1].name += afterBack == .file(a) ? "" : " (the back button did not go back)"
        if afterBack != .file(a) { results[results.count - 1].passed = false }

        // 13. Renaming the open note keeps the panel; the route follows the file.
        await reset(.file(c))
        model.selectedTaskID = t1
        await pause(0.8)
        let renamed = ((c as NSString).deletingLastPathComponent as NSString).appendingPathComponent("Pane check renamed.md")
        _ = model.rename(c, to: "Pane check renamed")
        await check("Renaming the open note keeps the panel", route: .file(renamed), task: t1)

        // 14. Recent heard of the notes viewed, newest first, and the renamed one under its new name.
        let viewed = model.panes.recent.viewed.prefix(3)
        let recentOK = viewed.first == renamed && viewed.contains(a) && viewed.contains(b)
        results.append(Result(name: "Recent lists the notes viewed, newest first", expected: "\(renamed) first, then \(a) and \(b)", got: viewed.joined(separator: ", "), passed: recentOK))

        // Leave the window as a person would find it, for a picture: a note, Recent showing, Back lit.
        model.selectedTaskID = nil
        model.route = .file(a)
        await pause(0.6)

        let passed = results.filter(\.passed).count
        return Report(results: results, passed: passed, failed: results.count - passed, log: log)
    }

    private static func describe(_ route: Route?) -> String {
        guard let route else { return "nothing" }
        switch route {
        case let .file(path): return "note \(path)"
        case let .folder(path): return "folder \(path.isEmpty ? "(top)" : path)"
        default: return String(describing: route)
        }
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Whether the panel is on screen: its X is drawn, inside the window.
    private static func panelVisible(in window: NSWindow, task: String) -> Bool {
        guard let frame = DebugProbes.taskPanelClose[task], frame.width > 0, let content = window.contentView else { return false }
        return content.bounds.insetBy(dx: -1, dy: -1).contains(NSPoint(x: frame.midX, y: frame.midY))
    }

    /// Presses one of the mouse's side buttons (AppKit's 3 is back, 4 is forward) over the window, through
    /// the app's own event path so HistoryMouse sees it. Says whether the event was made for the window.
    private static func mouseButton(_ number: Int, in window: NSWindow) -> Bool {
        let point = NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
        // An AppKit event knows its window; its Quartz copy takes the button number.
        guard let made = NSEvent.mouseEvent(with: .otherMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
              let cg = made.cgEvent else { return false }
        cg.setIntegerValueField(.mouseEventButtonNumber, value: Int64(number))
        guard let event = NSEvent(cgEvent: cg), event.buttonNumber == number else { return false }
        NSApp.sendEvent(event)
        return event.window === window
    }
}
#endif
