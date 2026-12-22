#if DEBUG
import AppKit
import PerchKit
import PerchUI

/// The search check, run by NavStress with `-perchNavStressSearch`. In the real window, on a copy of a
/// notebook, it types words into the search field at about 12 letters a second and measures what a person
/// feels: how long each letter held the app (over 16 ms drops a frame; a long hold queues the next letters),
/// and how long after the last letter the results for the whole word were on screen. Then it changes the
/// model once with results showing, as the Relay and the three-second reload do, and times that too.
///
///     open -n -g -W -a Perch.app --args -perchNavStress <notebook copy> /tmp/search.json -perchNavStressSearch
@MainActor
enum SearchCheck {
    struct Word: Codable {
        var word: String
        var letters = 0
        /// How long each letter held the main thread, in milliseconds.
        var medianHoldMs = 0.0
        var slowestHoldMs = 0.0
        var lettersOver16ms = 0
        /// From the last letter until the results for the whole word were on screen, in milliseconds.
        var lastLetterToResultsMs: Double?
        var results: Int?
        /// A change to the model with the results showing (the Relay's presence, a reload): the hold it caused.
        var modelChangeHoldMs = 0.0
    }

    struct Report: Codable {
        var files: Int
        /// "field" when the letters went to the real search field, "model" when the field wasn't found.
        var typedInto: String
        var words: [Word]
        var log: [String] = []
    }

    static func run(shell: MacShell, window: NSWindow, words: [String]) async -> Report {
        let model = shell.model
        model.selectedTaskID = nil
        model.route = .search
        await pause(1.0)
        let field = searchField(in: window)
        var report = Report(files: model.files.count, typedInto: field == nil ? "model" : "field", words: [])
        for word in words {
            // Start from an empty field each time.
            model.searchQuery = ""
            if let field { field.stringValue = "" }
            await pause(0.8)
            if let field { window.makeFirstResponder(field) }
            await pause(0.2)
            var result = Word(word: word)
            var holds: [Double] = []
            var lastLetter = Date()
            for count in 1...word.count {
                let letter = String(Array(word)[count - 1])
                let started = Date()
                lastLetter = started
                if let field, let editor = field.currentEditor() as? NSTextView {
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, characters: letter,
                                                        charactersIgnoringModifiers: letter, isARepeat: false, keyCode: 0) {
                            window.sendEvent(event)
                        }
                    }
                    if editor.string != String(word.prefix(count)) { report.log.append("\(word): the field read \(editor.string.debugDescription) after \(count) letters") }
                } else {
                    model.searchQuery = String(word.prefix(count))
                }
                await mainIsFree()
                let held = Date().timeIntervalSince(started) * 1000
                holds.append(held)
                // About 12 letters a second, counted from when the letter was sent.
                let wait = 0.083 - Date().timeIntervalSince(started)
                if wait > 0 { await pause(wait) }
            }
            // The results for the whole word.
            let target = jsTrim(word)
            for _ in 0..<1000 {
                if let shown = SearchProbe.shown.last(where: { $0.query == target && $0.at >= lastLetter }) {
                    result.lastLetterToResultsMs = shown.at.timeIntervalSince(lastLetter) * 1000
                    result.results = shown.count
                    break
                }
                await pause(0.005)
            }
            await pause(0.5)
            // One change to the model while the results show.
            let changed = Date()
            model.objectWillChange.send()
            await mainIsFree()
            result.modelChangeHoldMs = Date().timeIntervalSince(changed) * 1000

            holds.sort()
            result.letters = holds.count
            result.medianHoldMs = holds.isEmpty ? 0 : holds[holds.count / 2]
            result.slowestHoldMs = holds.last ?? 0
            result.lettersOver16ms = holds.filter { $0 > 16 }.count
            report.words.append(result)
        }
        model.searchQuery = ""
        return report
    }

    /// The search field `.searchable` puts in the sidebar, if it can be found.
    private static func searchField(in window: NSWindow) -> NSSearchField? {
        func find(_ view: NSView) -> NSSearchField? {
            if let field = view as? NSSearchField { return field }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        return (window.contentView?.superview).flatMap(find)
    }

    /// Returns once the main thread has done everything the last change asked for: SwiftUI's update and
    /// drawing happen before the run loop waits, and two hops through the main queue land after them.
    private static func mainIsFree() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
#endif
