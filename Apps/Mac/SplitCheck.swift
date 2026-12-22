#if DEBUG
import AppKit
import PerchKit
import PerchUI
import SwiftUI

/// The divider check, run by NavStress with `-perchNavStressSplit`. In the real window, on a copy of a
/// notebook, it opens the longest note in the editor with its preview beside it and drags the line between
/// them with the mouse, then does the same with the task panel's edge. For each it reports how long each step
/// of the drag held the app (a frame is 16 ms) and how far the pane moved once the mouse was let go.
///
/// The window's settings go to a store of its own for the run (`defaultAppStorage`, the suite
/// `perch-split-check`, emptied before and after), so the widths it drags to are never saved in Perch's own.
///
///     open -n -g -W -a Perch.app --args -perchNavStress <notebook copy> /tmp/split.json -perchNavStressSplit
@MainActor
enum SplitCheck {
    struct Drag: Codable {
        var name: String
        var steps = 0
        var medianHoldMs = 0.0
        var slowestHoldMs = 0.0
        var stepsOver16ms = 0
        /// What the drag was for, before and after: the editor's width, or the task panel's.
        var widthBefore = 0.0
        var widthAfter = 0.0
        var problems: [String] = []
    }

    struct Report: Codable {
        var note: String
        var noteBytes: Int
        var drags: [Drag]
    }

    static func run(shell: MacShell, window: NSWindow, notes: [String], root: URL,
                    keys: (String, UInt16, NSEvent.ModifierFlags) -> Void) async -> Report {
        // One store, emptied before and after, so runs leave at most an empty file behind.
        let suiteName = "perch-split-check"
        let store = UserDefaults(suiteName: suiteName) ?? .standard
        store.removePersistentDomain(forName: suiteName)
        defer { store.removePersistentDomain(forName: suiteName) }
        let controller = NSHostingController(rootView: MacRootView(shell: shell).perchThemed(ThemeStore.shared)
            .frame(minWidth: 860, minHeight: 540).defaultAppStorage(store))
        controller.sceneBridgingOptions = [.toolbars, .title]
        window.contentViewController = controller
        window.setFrame(NSRect(x: -30_000, y: -30_000, width: 1367, height: 760), display: true)
        // Notes open in the reader, and editing puts the preview on the right, for this run only.
        var volatile = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        volatile[ReadingSettings.Key.openIn] = "read"
        volatile[ReadingSettings.Key.editWithPreview] = true
        volatile[ReadingSettings.Key.previewSide] = "right"
        UserDefaults.standard.setVolatileDomain(volatile, forName: UserDefaults.argumentDomain)

        let model = shell.model
        // The longest note, where laying the editor out again costs the most; `-perchNavStressNote` picks another.
        let arguments = ProcessInfo.processInfo.arguments
        let named = arguments.firstIndex(of: "-perchNavStressNote").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let candidates = model.files.filter { $0.kind == .note && (named.map($0.path.contains) ?? true) }
        let note = candidates.max { (model.texts[$0.path]?.utf8.count ?? 0) < (model.texts[$1.path]?.utf8.count ?? 0) }?.path ?? notes.first ?? ""
        var report = Report(note: note, noteBytes: size(of: note, in: root), drags: [])
        await pause(1.0)

        // The editor and its preview.
        model.selectedTaskID = nil
        model.route = .file(note)
        await pause(2.5)
        keys("e", 14, .command)
        var editor: NSTextView?
        for _ in 0..<200 {
            editor = window.contentView.flatMap(EditorDebug.editor)
            if editor != nil { break }
            await pause(0.02)
        }
        await pause(2.0)
        var split = Drag(name: "note: editor and preview")
        if let scroll = editor?.enclosingScrollView {
            let frame = scroll.convert(scroll.bounds, to: nil)
            split.widthBefore = frame.width
            // The line sits at the editor's right edge: a point just right of it is on the grip, then and now.
            await drag(from: NSPoint(x: frame.maxX + 2, y: frame.midY), by: -160, in: window, into: &split)
            await pause(1.0)
            if let after = window.contentView.flatMap(EditorDebug.editor)?.enclosingScrollView {
                split.widthAfter = after.convert(after.bounds, to: nil).width
            }
            if abs(split.widthAfter - split.widthBefore) < 100 { split.problems.append("the editor didn't get narrower") }
        } else {
            split.problems.append("no editor after Cmd+E")
        }
        report.drags.append(split)

        // What each step of a drag cost when both panes followed the pointer: their widths changing by 4 points
        // a frame, here by narrowing the window, which lays out the editor and the preview again in the same way.
        var relayout = Drag(name: "panes resized 4 pt a frame")
        let frame = window.frame
        relayout.widthBefore = frame.width
        var holds: [Double] = []
        for step in 1...40 {
            let started = Date()
            window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: frame.width - CGFloat(step * 4), height: frame.height), display: true)
            await mainIsFree()
            holds.append(Date().timeIntervalSince(started) * 1000)
            let wait = 0.016 - Date().timeIntervalSince(started)
            if wait > 0 { await pause(wait) }
        }
        relayout.widthAfter = window.frame.width
        holds.sort()
        relayout.steps = holds.count
        relayout.medianHoldMs = holds[holds.count / 2]
        relayout.slowestHoldMs = holds.last ?? 0
        relayout.stepsOver16ms = holds.filter { $0 > 16 }.count
        report.drags.append(relayout)
        window.setFrame(frame, display: true)
        await pause(1.0)
        keys("e", 14, .command)
        await pause(1.0)

        // The task panel's edge: the panel sits at the window's trailing edge, `width` wide, with the hairline
        // just left of it.
        var panel = Drag(name: "task panel edge")
        if let task = model.tasks.first(where: \.isOpen), let content = window.contentView {
            model.route = .list
            await pause(0.8)
            model.selectedTaskID = task.id
            await pause(1.5)
            let width = store.object(forKey: "taskPanelWidth") as? Double ?? Double(TaskPanelLayout.defaultWidth)
            panel.widthBefore = width
            let edge = content.bounds.width - CGFloat(width) - 0.5
            await drag(from: NSPoint(x: edge, y: content.bounds.midY), by: -80, in: window, into: &panel)
            await pause(1.0)
            panel.widthAfter = store.object(forKey: "taskPanelWidth") as? Double ?? width
            if abs(panel.widthAfter - panel.widthBefore) < 50 { panel.problems.append("the panel didn't get wider") }
            model.selectedTaskID = nil
        } else {
            panel.problems.append("no open task")
        }
        report.drags.append(panel)
        return report
    }

    /// Presses at `start`, moves `distance` points sideways in steps of 4 points a frame apart, and lets go.
    private static func drag(from start: NSPoint, by distance: CGFloat, in window: NSWindow, into result: inout Drag) async {
        let steps = Int(abs(distance) / 4)
        var holds: [Double] = []
        send(.leftMouseDown, at: start, in: window)
        await mainIsFree()
        for step in 1...steps {
            let point = NSPoint(x: start.x + distance * CGFloat(step) / CGFloat(steps), y: start.y)
            let started = Date()
            send(.leftMouseDragged, at: point, in: window)
            await mainIsFree()
            holds.append(Date().timeIntervalSince(started) * 1000)
            let wait = 0.016 - Date().timeIntervalSince(started)
            if wait > 0 { await pause(wait) }
        }
        send(.leftMouseUp, at: NSPoint(x: start.x + distance, y: start.y), in: window)
        await mainIsFree()
        holds.sort()
        result.steps = holds.count
        result.medianHoldMs = holds.isEmpty ? 0 : holds[holds.count / 2]
        result.slowestHoldMs = holds.last ?? 0
        result.stepsOver16ms = holds.filter { $0 > 16 }.count
    }

    private static var eventNumber = 7_000

    private static func send(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) {
        if type == .leftMouseDown { eventNumber += 1 }
        if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1,
                                          pressure: type == .leftMouseUp ? 0 : 1) {
            NSApp.sendEvent(event)
        }
    }

    private static func mainIsFree() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }

    private static func size(of path: String, in root: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(path).path)[.size] as? Int) ?? 0
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
#endif
