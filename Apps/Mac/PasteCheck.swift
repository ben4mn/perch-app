#if DEBUG
import AppKit
import PerchKit
import PerchUI

/// The paste check, run by NavStress with `-perchNavStressPaste`. In the real main window, on a copy of a
/// notebook, it makes a new note with Cmd+N, puts one kind of copy on the clipboard and presses Cmd+V, the
/// way a person pastes into a new note, then reads what the note holds. One new note per kind: Markdown from
/// a code editor, a web page, Google Docs, Outlook, Excel, a spreadsheet's tab-separated rows, rich text,
/// Terminal, plain text, a screenshot, a browser's Copy Image and a picture file from Finder. Last it checks
/// Select All, Copy, Cut and Paste between two notes.
///
/// The clipboard is a private one (`EditorDebug.pasteboard`), so the run never reads or replaces what the
/// person copied. `-perchNavStressPasteShots <folder>` also saves pictures of the window, title bar included.
@MainActor
enum PasteCheck {
    struct Result: Codable {
        var name: String
        var path = ""
        var focus = ""
        var editorFocused = false
        var pasteEnabled = false
        var text = ""
        var problems: [String] = []
        var passed: Bool { problems.isEmpty }

        enum CodingKeys: String, CodingKey { case name, path, focus, editorFocused, pasteEnabled, text, problems }
    }

    struct Report: Codable {
        var results: [Result]
        var passed: Int
        var failed: Int
        var log: [String]
    }

    private struct Case {
        var name: String
        var items: [[String: Any]]
        var expect: [String] = []
        var reject: [String] = []
        /// The note must be exactly this.
        var exactly: String?
        /// A file must have been saved in `.attachments`.
        var attaches = false
    }

    /// Each step, as it happens, for a run that stops part-way: `<result>.progress`.
    static var progress: URL?

    static func step(_ line: String) {
        guard let progress else { return }
        let entry = "\(Date().timeIntervalSince1970) \(line)\n"
        if let handle = try? FileHandle(forWritingTo: progress) {
            handle.seekToEndOfFile()
            handle.write(Data(entry.utf8))
            try? handle.close()
        } else {
            try? entry.write(to: progress, atomically: true, encoding: .utf8)
        }
    }

    static func run(shell: MacShell, window: NSWindow, shots: URL?,
                    keys: @escaping (String, UInt16, NSEvent.ModifierFlags) -> Void) async -> Report {
        let model = shell.model
        // Notes open in the editor for this run only, so a note opened again can be copied from.
        var volatile = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        volatile[ReadingSettings.Key.openIn] = "edit"
        UserDefaults.standard.setVolatileDomain(volatile, forName: UserDefaults.argumentDomain)
        let board = NSPasteboard(name: NSPasteboard.Name((Bundle.main.bundleIdentifier ?? "perch") + ".paste-check"))
        EditorDebug.pasteboard = board
        defer { board.releaseGlobally() }
        if let shots { try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }
        var log: [String] = []
        var results: [Result] = []
        let cases = makeCases()
        let arguments = ProcessInfo.processInfo.arguments
        // A run in the background has no key window, so the menu bar finds no one to paste into. The window is
        // made key if it can be; if not, each shortcut goes straight to the window's first responder, as the
        // Edit menu would send it.
        window.makeKey()
        let menuReaches = NSApp.keyWindow === window
        log.append("key window: \(menuReaches ? "the test window, shortcuts go through the menu bar" : "none, shortcuts go to the first responder")")
        let edit = NSApp.mainMenu?.items.first { $0.submenu?.items.contains { $0.action == #selector(NSText.paste(_:)) } == true }
        log.append("Edit menu: " + (edit?.submenu?.items.filter { !$0.isSeparatorItem }.map { "\($0.title) \($0.keyEquivalentModifierMask.contains(.command) ? "⌘" : "")\($0.keyEquivalent)" }.joined(separator: ", ") ?? "not found"))
        let actions: [String: Selector] = ["v": #selector(NSText.paste(_:)), "c": #selector(NSText.copy(_:)), "x": #selector(NSText.cut(_:)),
                                           "a": #selector(NSText.selectAll(_:)), "z": Selector(("undo:"))]
        let keys: (String, UInt16, NSEvent.ModifierFlags) -> Void = { character, code, flags in
            if !menuReaches, flags == .command, let action = actions[character], let responder = window.firstResponder {
                if !responder.tryToPerform(action, with: nil) { window.undoManager?.undo() }
                return
            }
            keys(character, code, flags)
        }

        // `-perchNavStressUndoProbe`: type into one note, open another, and undo there. The undo must stay in
        // the open note: the first note's editor is gone, and its edits must not be undone through it.
        if arguments.contains("-perchNavStressUndoProbe"), let first = await newNote(model: model, keys: keys) {
            await pause(1.2)
            write([["public.utf8-plain-text": "typed in the first note"]], to: board)
            keys("v", 9, .command)
            await pause(0.8)
            step("pasted into \(first)")
            model.route = .today
            await pause(0.6)
            let other = results.isEmpty ? "Home/Recipes/Sourdough.md" : results[0].path
            model.route = .file(other)
            await pause(1.5)
            if let editor = window.contentView.flatMap(EditorDebug.editor(in:)) { window.makeFirstResponder(editor) }
            step("undo in \(other), first responder \(describe(window.firstResponder))")
            keys("z", 6, .command)
            await pause(0.6)
            step("survived undo; first note now \(model.text(of: first).debugDescription)")
            keys("z", 6, .command)
            await pause(0.6)
            step("survived second undo; first note now \(model.text(of: first).debugDescription)")
        }

        for (index, check) in cases.enumerated() {
            var result = Result(name: check.name)
            step("case \(check.name)")
            model.selectedTaskID = nil
            model.route = .today
            await pause(0.4)
            // Editors already in the window (the last note's, still fading out) are not this note's.
            let earlier = Set(editorsIn(window).map(ObjectIdentifier.init))
            let unplaced = EditorDebug.focusBeforeWindow
            guard let path = await newNote(model: model, keys: keys) else {
                result.problems.append("Cmd+N made no note")
                results.append(result)
                continue
            }
            result.path = path
            // Where the keyboard is, every 0.1 s for 1.2 s after the new note appears.
            var timeline: [String] = []
            var editors = Set<ObjectIdentifier>()
            for tick in 0..<12 {
                await pause(0.1)
                let here = window.contentView.flatMap(EditorDebug.editor(in:))
                for editor in editorsIn(window) where !earlier.contains(ObjectIdentifier(editor)) { editors.insert(ObjectIdentifier(editor)) }
                let id = here.map { String(UInt(bitPattern: ObjectIdentifier($0).hashValue) % 10_000) } ?? "none"
                let owner = (here != nil && window.firstResponder === here ? "note" : describe(window.firstResponder)) + " [editor \(id)]"
                if timeline.last?.hasSuffix(owner) != true { timeline.append("\(Double(tick + 1) / 10)s \(owner)") }
            }
            step("focus: " + timeline.joined(separator: ", ") + (EditorDebug.focusBeforeWindow > unplaced ? " (asked for the keyboard before it was in the window)" : ""))
            // A new note is built once. Built twice, its first editor could take the keyboard and then be thrown away.
            if editors.count > 1 { result.problems.append("the new note's editor was built \(editors.count) times") }
            let editor = window.contentView.flatMap(EditorDebug.editor(in:))
            result.focus = describe(window.firstResponder)
            result.editorFocused = editor != nil && window.firstResponder === editor
            if index == 0, let shots { picture(window, to: shots.appendingPathComponent("01-new-note.png")) }

            write(check.items, to: board)
            result.pasteEnabled = editor.map(EditorDebug.pasteIsEnabled) ?? false
            if !result.pasteEnabled { result.problems.append("Edit, Paste was off") }
            if !result.editorFocused {
                // Never press Cmd+V in some other field: it would paste the person's own clipboard there.
                result.problems.append("a new note left the keyboard in \(result.focus), not the note")
                if let editor { window.makeFirstResponder(editor) }
                await pause(0.3)
            }
            step("paste, focus \(result.focus)")
            if window.firstResponder === editor { keys("v", 9, .command) }
            step("pasted")
            await pause(1.0)
            result.text = editor?.string ?? ""
            for wanted in check.expect where !result.text.contains(wanted) { result.problems.append("missing \(wanted.debugDescription)") }
            for unwanted in check.reject where result.text.contains(unwanted) { result.problems.append("should not have \(unwanted.debugDescription)") }
            if let exactly = check.exactly, result.text != exactly { result.problems.append("expected exactly \(exactly.debugDescription)") }
            if check.attaches {
                let link = result.text.range(of: #"\.attachments/[0-9a-f]+\.[a-z]+"#, options: .regularExpression).map { String(result.text[$0]) }
                let folder = (path as NSString).deletingLastPathComponent
                if let link, let root = model.vault?.root {
                    let file = root.appendingPathComponent(folder).appendingPathComponent(link)
                    if !FileManager.default.fileExists(atPath: file.path) { result.problems.append("the attachment \(link) was not saved") }
                } else {
                    result.problems.append("no attachment link")
                }
            }
            if let shots, ["Excel", "Google Docs", "Screenshot"].contains(check.name) {
                picture(window, to: shots.appendingPathComponent("paste-\(check.name.replacingOccurrences(of: " ", with: "-")).png"))
            }
            results.append(result)
        }

        // Copy, Cut and Paste between notes, through the menu bar's shortcuts.
        var round = Result(name: "Copy, Cut and Paste between notes")
        if let source = results.first(where: { $0.name == "Web page" }), !source.path.isEmpty {
            model.route = .file(source.path)
            await pause(1.5)
            if let editor = window.contentView.flatMap(EditorDebug.editor(in:)) {
                window.makeFirstResponder(editor)
                let original = editor.string
                step("a")
                keys("a", 0, .command)
                step("c")
                keys("c", 8, .command)
                if board.string(forType: .string) != original { round.problems.append("Copy didn't copy the note") }
                step("x")
                keys("x", 7, .command)
                await pause(0.4)
                if !editor.string.isEmpty { round.problems.append("Cut left \(editor.string.count) characters") }
                step("z")
                keys("z", 6, .command)
                await pause(0.4)
                if editor.string != original { round.problems.append("Undo after Cut didn't bring the text back") }
                if let target = await newNote(model: model, keys: keys) {
                    await pause(1.2)
                    keys("v", 9, .command)
                    await pause(0.8)
                    let pasted = window.contentView.flatMap(EditorDebug.editor(in:))?.string ?? ""
                    round.path = target
                    round.text = pasted
                    if pasted != original { round.problems.append("the pasted note differs from the copied one") }
                }
            } else {
                round.problems.append("no editor in the copied note")
            }
        } else {
            round.problems.append("no note to copy from")
        }
        results.append(round)

        // The notch's panel takes typing while another app is in front, so the menu bar never sees its keys.
        // Select All there must still work, sent the way macOS sends a real key press. Last, as it puts Perch
        // in the background.
        results.append(await notchKeys())

        // The title while editing: where it is, and a picture with it in focus.
        if let shots, let last = results.last(where: { !$0.path.isEmpty }) {
            model.route = .file(last.path)
            await pause(1.5)
            step("title")
            picture(window, to: shots.appendingPathComponent("02-note-editing.png"))
            if let field = titleField(in: window) {
                log.append("title field: \(field.stringValue.debugDescription) at \(NSStringFromRect(field.convert(field.bounds, to: nil)))")
                window.makeFirstResponder(field)
                await pause(0.6)
                picture(window, to: shots.appendingPathComponent("03-title-focused.png"))
            } else {
                log.append("no title field found")
            }
        }

        // `-perchNavStressPasteHold <seconds> <file>`: park on a note being edited, then with its title in focus,
        // writing the window's number and the state to the file, so `screencapture -l` can take real pictures.
        if let index = arguments.firstIndex(of: "-perchNavStressPasteHold"), arguments.indices.contains(index + 2),
           let seconds = Double(arguments[index + 1]), let last = results.last(where: { !$0.path.isEmpty }) {
            let file = URL(fileURLWithPath: arguments[index + 2])
            model.route = .file(last.path)
            await pause(1.5)
            if let editor = window.contentView.flatMap(EditorDebug.editor(in:)) { window.makeFirstResponder(editor) }
            await pause(0.5)
            try? "\(window.windowNumber) editing".write(to: file, atomically: true, encoding: .utf8)
            await pause(seconds)
            if let field = titleField(in: window) { window.makeFirstResponder(field) }
            await pause(0.5)
            try? "\(window.windowNumber) title".write(to: file, atomically: true, encoding: .utf8)
            await pause(seconds)
            try? "done".write(to: file, atomically: true, encoding: .utf8)
        }

        EditorDebug.pasteboard = .general
        let failed = results.filter { !$0.passed }.count
        return Report(results: results, passed: results.count - failed, failed: failed, log: log)
    }

    // MARK: Steps

    /// Cmd+A in a text view on the notch's own kind of panel, delivered through `NSApp.sendEvent`.
    private static func notchKeys() async -> Result {
        var result = Result(name: "Select All in the notch while Perch is in the background")
        let panel = NotchPanel(contentRect: NSRect(x: -30_000, y: -30_000, width: 300, height: 120), styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        text.string = "a note typed in the notch"
        panel.contentView = text
        panel.orderFront(nil)
        panel.makeKey()
        panel.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        // As when another app is in front: Perch is not the active app, and the panel still has the keyboard.
        NSApp.deactivate()
        await pause(0.5)
        panel.makeKey()
        await pause(0.3)
        result.focus = "key window is the panel: \(NSApp.keyWindow === panel), app active: \(NSApp.isActive)"
        let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: panel.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a",
                                    isARepeat: false, keyCode: 0)
        if let down { NSApp.sendEvent(down) }
        await pause(0.3)
        result.text = "selected \(text.selectedRange().length) of \((text.string as NSString).length)"
        if text.selectedRange().length != (text.string as NSString).length { result.problems.append("Cmd+A did nothing in the panel") }
        panel.orderOut(nil)
        return result
    }

    private static func newNote(model: AppModel, keys: (String, UInt16, NSEvent.ModifierFlags) -> Void) async -> String? {
        let before = currentNote(model)
        keys("n", 45, .command)
        for _ in 0..<20 {
            await pause(0.15)
            if let now = currentNote(model), now != before { return now }
        }
        return nil
    }

    private static func editorsIn(_ window: NSWindow) -> [NSTextView] {
        func all(_ view: NSView) -> [NSTextView] {
            (view is NSTextView && String(describing: type(of: view)) == "PerchTextView" ? [view as! NSTextView] : []) + view.subviews.flatMap(all)
        }
        return window.contentView.map(all) ?? []
    }

    private static func currentNote(_ model: AppModel) -> String? {
        if case let .file(path) = model.route { return path }
        return nil
    }

    private static func describe(_ responder: NSResponder?) -> String {
        guard let responder else { return "nothing" }
        if let text = responder as? NSTextView, text.isFieldEditor, let owner = text.delegate {
            let field = owner as? NSTextField
            return "the field editor of \(type(of: owner)) \(field?.placeholderString ?? "")".trimmingCharacters(in: .whitespaces)
        }
        return String(describing: type(of: responder))
    }

    /// The note's title field in the title bar.
    static func titleField(in window: NSWindow) -> NSTextField? {
        func fields(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
        }
        let root = window.contentView?.superview ?? window.contentView
        return root.map(fields)?.first { $0.isEditable && $0.placeholderString == "Title" }
    }

    /// A picture of the whole window, title bar and toolbar included. Note pages drawn by WebKit are left blank.
    static func picture(_ window: NSWindow, to url: URL) {
        guard let frame = window.contentView?.superview else { return }
        let bounds = frame.bounds
        guard let rep = frame.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        frame.cacheDisplay(in: bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func write(_ items: [[String: Any]], to board: NSPasteboard) {
        board.clearContents()
        let made: [NSPasteboardItem] = items.map { values in
            let item = NSPasteboardItem()
            for (type, value) in values {
                if let text = value as? String {
                    item.setString(text, forType: NSPasteboard.PasteboardType(type))
                } else if let data = value as? Data {
                    item.setData(data, forType: NSPasteboard.PasteboardType(type))
                }
            }
            return item
        }
        board.writeObjects(made)
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: The copies

    private static func png() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 24, pixelsHigh: 16, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 24, height: 16).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    private static func rtf(_ parts: [(String, NSFont)]) -> Data {
        let text = NSMutableAttributedString()
        for (words, font) in parts { text.append(NSAttributedString(string: words, attributes: [.font: font])) }
        return text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:])!
    }

    private static func makeCases() -> [Case] {
        let html = "public.html", plain = "public.utf8-plain-text", rtfType = "public.rtf", pngType = "public.png"
        let markdown = "# Heading\n\nSome **bold** words and a [link](https://x.test).\n\n- one\n- two\n"
        let vscode = #"<meta charset='utf-8'><div style="font-family: Menlo, Monaco, 'Courier New', monospace;white-space: pre;"><div><span style="color: #569cd6;"># Heading</span></div></div>"#
        let docsSpan = "font-size:11pt;font-family:Arial,sans-serif;color:#000000;background-color:transparent;white-space:pre-wrap;"
        let docs = """
        <meta charset="utf-8"><b style="font-weight:normal;" id="docs-internal-guid-1"><h1 dir="ltr"><span style="font-size:20pt;font-weight:400;">Weekly update</span></h1><p dir="ltr"><span style="\(docsSpan)font-weight:400;">Plain then </span><span style="\(docsSpan)font-weight:700;">bold</span><span style="\(docsSpan)font-weight:400;"> and </span><span style="\(docsSpan)font-weight:400;font-style:italic;">italic</span><span style="\(docsSpan)font-weight:400;">.</span></p></b>
        """
        let outlook = """
        <html><body><p class=MsoNormal><b>Agenda<o:p></o:p></b></p><p class=MsoListParagraph style='text-indent:-.25in;mso-list:l0 level1 lfo1'><![if !supportLists]><span style='font-family:Symbol'>·<span>&nbsp;&nbsp; </span></span><![endif]>Budget<o:p></o:p></p><p class=MsoListParagraph style='margin-left:1.0in;mso-list:l0 level2 lfo1'><![if !supportLists]><span>o<span>&nbsp; </span></span><![endif]>Travel<o:p></o:p></p></body></html>
        """
        let excel = """
        <html xmlns:x="urn:schemas-microsoft-com:office:excel"><head><style><!-- .xl65 {font-weight:700;} --></style></head><body><table border=0><!--StartFragment--><tr><td class=xl65>Region</td><td class=xl65>Q3</td></tr><tr><td>North</td><td align=right>1,200</td></tr><tr><td>South</td><td align=right>950</td></tr><!--EndFragment--></table></body></html>
        """
        let picture = FileManager.default.temporaryDirectory.appendingPathComponent("perch-paste-check-picture.png")
        try? png().write(to: picture)
        let bold = NSFont.boldSystemFont(ofSize: 13), regular = NSFont.systemFont(ofSize: 13)
        let menlo = NSFont(name: "Menlo", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)

        return [
            Case(name: "Markdown from a code editor", items: [[plain: markdown, html: vscode, "vscode-editor-data": "{\"mode\":\"markdown\"}"]],
                 exactly: markdown),
            Case(name: "Web page", items: [[plain: "Plan\nUse bold and a link.", html: "<h2>Plan</h2><p>Use <strong>bold</strong> and <a href=\"https://x.test/page\">a link</a>.</p><ul><li>One</li><li>Two</li></ul>"]],
                 expect: ["## Plan", "Use **bold** and [a link](https://x.test/page).", "- One\n- Two"]),
            Case(name: "Google Docs", items: [[plain: "Weekly update\nPlain then bold and italic.", html: docs]],
                 expect: ["# Weekly update", "Plain then **bold** and *italic*."], reject: ["**Weekly", "****"]),
            Case(name: "Outlook", items: [[plain: "Agenda\n·   Budget\no   Travel", html: outlook]],
                 expect: ["**Agenda**", "- Budget\n  - Travel"], reject: ["·", "o "]),
            Case(name: "Excel", items: [[plain: "Region\tQ3\nNorth\t1,200\nSouth\t950\n", html: excel, pngType: png(), "com.microsoft.Excel.Sheet.8": Data([0])]],
                 expect: ["| Region |", "| North  | 1,200 |", "----:"], reject: ["![]("]),
            Case(name: "Spreadsheet rows", items: [[plain: "Name\tScore\nAda\t91\nGrace\t88", rtfType: rtf([("Name Score", regular)]), "com.apple.iWork.TSPNativeData": Data([0])]],
                 expect: ["| Name  | Score |", "| Grace | 88    |"]),
            Case(name: "Rich text", items: [[plain: "Plain Bold", rtfType: rtf([("Plain ", regular), ("Bold", bold)])]], exactly: "Plain **Bold**"),
            Case(name: "Terminal", items: [[plain: "$ ls *.md\nnotes.md", rtfType: rtf([("$ ls *.md\nnotes.md", menlo)])]], exactly: "$ ls *.md\nnotes.md"),
            Case(name: "Plain text", items: [[plain: "Just words, with a tab\there."]], exactly: "Just words, with a tab\there."),
            Case(name: "Screenshot", items: [[pngType: png()]], expect: ["![](.attachments/"], attaches: true),
            Case(name: "Browser Copy Image", items: [[html: #"<meta charset='utf-8'><img src="https://x.test/cat.png"/>"#, pngType: png()]],
                 expect: ["![](.attachments/"], reject: ["x.test"], attaches: true),
            Case(name: "Picture file from Finder", items: [["public.file-url": picture.absoluteString, plain: picture.lastPathComponent, "public.tiff": Data([0])]],
                 expect: ["![perch-paste-check-picture](.attachments/"], attaches: true),
        ]
    }
}
#endif

#if DEBUG
/// `-perchNavStressTour <folder>`: walks the real window, parked off screen, through each main view, for real
/// pictures of it (title bar and glass included). At each stop it writes `<window number> <name>` to
/// `<folder>/ready.txt` and waits (up to 30 seconds) for `<folder>/ack-<name>`, so a script can take the
/// picture with `screencapture -l` first. The notebook is a copy, and nothing is saved.
@MainActor
enum WindowTour {
    static func run(shell: MacShell, window: NSWindow, folder: URL,
                    keys: @escaping (String, UInt16, NSEvent.ModifierFlags) -> Void) async {
        let model = shell.model
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func openIn(_ mode: String) {
            var volatile = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            volatile[ReadingSettings.Key.openIn] = mode
            UserDefaults.standard.setVolatileDomain(volatile, forName: UserDefaults.argumentDomain)
        }
        func stop(_ name: String) async {
            await pause(1.6)
            try? "\(window.windowNumber) \(name)".write(to: folder.appendingPathComponent("ready.txt"), atomically: true, encoding: .utf8)
            let ack = folder.appendingPathComponent("ack-\(name)")
            for _ in 0..<150 where !FileManager.default.fileExists(atPath: ack.path) { await pause(0.2) }
        }
        let note = ProcessInfo.processInfo.environment["PERCH_TOUR_NOTE"] ?? "Home/Recipes/Sourdough.md"
        let board = ProcessInfo.processInfo.environment["PERCH_TOUR_BOARD"] ?? "Studio/Studio board.kanban.md"

        model.route = .today
        await stop("today")
        model.route = .list
        model.selectedTaskID = model.tasks.first(where: \.isOpen)?.id
        await stop("task-panel")
        model.selectedTaskID = nil
        model.route = .folder("")
        await stop("notes")
        openIn("read")
        model.route = .file(note)
        await stop("note-reader")
        // Edit, as Cmd+E does.
        keys("e", 14, .command)
        await stop("note-editing")
        if let field = PasteCheck.titleField(in: window) {
            window.makeFirstResponder(field)
            await stop("title-focused")
            window.makeFirstResponder(nil)
        }
        model.route = .file(board)
        await stop("board-file")
        keys("n", 45, .command)
        await stop("new-note")
        model.route = .settings
        await stop("settings")
        try? "done".write(to: folder.appendingPathComponent("ready.txt"), atomically: true, encoding: .utf8)
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
#endif
