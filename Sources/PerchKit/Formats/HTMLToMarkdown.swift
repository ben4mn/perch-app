import Foundation

/// Converts pasted HTML into Markdown.
///
/// The HTML is parsed into a small tree first, the way a browser would read it (unclosed paragraphs, list items
/// and cells close themselves), and then written out as Markdown Perch draws: headings, paragraphs, lists (nested,
/// numbered and with task boxes), quotes, code blocks, tables, links, pictures, and the inline formats Perch
/// keeps (see `InlineFormat`). It reads what the common sources put on the clipboard: web pages, Google Docs and
/// Sheets, Word and Outlook (lists written as paragraphs), Excel, Apple Notes, Gmail, Slack and Confluence.
/// Anything it doesn't know is read as plain text, so no words are lost.
public enum HTMLToMarkdown {
    /// `storeImage` is given each picture carried inside the HTML itself (a `data:` address) and returns the
    /// path to link to, or nil to leave the picture out. Without it such pictures are left out, never pasted as text.
    public static func convert(_ html: String, storeImage: ((Data, String) -> String?)? = nil) -> String {
        let root = HTMLTree.parse(html)
        var writer = MarkdownWriter(storeImage: storeImage)
        return writer.document(root)
    }

    /// True when the HTML holds pictures and no words: what a browser's Copy Image puts beside the picture.
    public static func isOnlyImages(_ html: String) -> Bool {
        let root = HTMLTree.parse(html)
        var images = 0
        var words = false
        root.walk { node in
            if node.isText {
                if node.text.contains(where: { !$0.isWhitespace }) { words = true }
            } else if node.name == "img" {
                images += 1
            }
        }
        return images > 0 && !words
    }

    /// True for a code editor's copy (VS Code and others): coloured text in a fixed-width font, kept as it was
    /// typed, with no structure of its own. The plain text beside it is the real thing.
    public static func looksLikeCode(_ html: String) -> Bool {
        let root = HTMLTree.parse(html)
        var preformatted = false
        var fixedWidth = false
        var structure = false
        root.walk { node in
            guard !node.isText, node.name != "#root" else { return }
            if !["div", "span", "br", "font", "meta", "html", "body", "head", "style", "b", "i"].contains(node.name) { structure = true }
            let style = CSS(node.attributes["style"])
            if let space = style["white-space"], space.hasPrefix("pre") { preformatted = true }
            if let family = style["font-family"]?.lowercased(),
               ["monospace", "menlo", "monaco", "consolas", "courier", "sf mono", "jetbrains", "fira code", "source code"].contains(where: family.contains) {
                fixedWidth = true
            }
        }
        return preformatted && fixedWidth && !structure
    }
}

// MARK: - The tree

/// One element or run of text from parsed HTML.
final class HTMLNode {
    /// Lowercased tag name; empty for text.
    let name: String
    var attributes: [String: String]
    /// The words of a text node, entities decoded.
    var text: String
    var children: [HTMLNode] = []
    /// For a Word or Outlook list paragraph: the bullet or number Word drew (hidden from newer browsers).
    var listMarker: String?

    init(name: String, attributes: [String: String] = [:], text: String = "") {
        self.name = name
        self.attributes = attributes
        self.text = text
    }

    var isText: Bool { name.isEmpty }

    func walk(_ visit: (HTMLNode) -> Void) {
        visit(self)
        for child in children { child.walk(visit) }
    }

    /// The node's words, with nothing else: for code blocks and checks.
    var plainText: String {
        if isText { return text }
        if name == "br" { return "\n" }
        return children.map(\.plainText).joined()
    }
}

/// A tolerant HTML reader: never fails, closes what HTML lets go unclosed, and drops what can't be shown.
enum HTMLTree {
    static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]
    /// Elements whose content is not markup.
    static let rawText: Set<String> = ["script", "style", "title", "textarea", "xmp", "noscript", "template", "iframe", "noembed", "noframes"]
    /// Starting any of these ends an open paragraph, as in a browser.
    static let closesParagraph: Set<String> = [
        "address", "article", "aside", "blockquote", "center", "details", "dialog", "dir", "div", "dl", "dd", "dt", "fieldset",
        "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "hr", "li", "main",
        "menu", "nav", "ol", "p", "pre", "section", "summary", "table", "ul",
    ]

    static func parse(_ html: String) -> HTMLNode {
        let root = HTMLNode(name: "#root")
        var stack = [root]
        let bytes = Array(html.utf8)
        let count = bytes.count
        var index = 0
        var textStart = 0
        /// Inside Word's `<![if !supportLists]>`: the bullet it drew, kept aside.
        var marker: String?

        func string(_ from: Int, _ to: Int) -> String { String(decoding: bytes[from..<max(from, to)], as: UTF8.self) }

        func addText(_ raw: String) {
            guard !raw.isEmpty else { return }
            let text = HTMLEntities.decode(raw)
            if marker != nil {
                marker! += text
                return
            }
            let parent = stack[stack.count - 1]
            if let last = parent.children.last, last.isText {
                last.text += text
            } else {
                parent.children.append(HTMLNode(name: "", text: text))
            }
        }

        func flushText(upTo end: Int) {
            if end > textStart { addText(string(textStart, end)) }
        }

        /// The next place `needle` (lowercase) starts, ignoring case.
        func find(_ needle: [UInt8], from: Int) -> Int? {
            guard !needle.isEmpty, from >= 0 else { return nil }
            var i = from
            while i + needle.count <= count {
                var j = 0
                while j < needle.count, lower(bytes[i + j]) == needle[j] { j += 1 }
                if j == needle.count { return i }
                i += 1
            }
            return nil
        }

        func startsWith(_ prefix: String, at i: Int) -> Bool {
            let p = Array(prefix.utf8)
            guard i + p.count <= count else { return false }
            for j in 0..<p.count where lower(bytes[i + j]) != p[j] { return false }
            return true
        }

        /// Pops to and including the nearest open `names`, unless a `boundary` comes first.
        func close(_ names: Set<String>, within boundary: Set<String>) {
            var i = stack.count - 1
            while i > 0 {
                let name = stack[i].name
                if names.contains(name) {
                    stack.removeSubrange(i...)
                    return
                }
                if boundary.contains(name) { return }
                i -= 1
            }
        }

        func open(_ name: String, attributes: [String: String], selfClosing: Bool) {
            guard marker == nil else { return }
            let scope: Set<String> = ["td", "th", "table", "caption", "button", "#root"]
            if closesParagraph.contains(name) { close(["p"], within: scope) }
            switch name {
            case "li": close(["li"], within: ["ul", "ol", "table", "#root"])
            case "dt", "dd": close(["dt", "dd"], within: ["dl", "table", "#root"])
            case "tr": close(["tr"], within: ["table", "#root"])
            case "td", "th": close(["td", "th"], within: ["tr", "table", "#root"])
            case "thead", "tbody", "tfoot": close(["thead", "tbody", "tfoot"], within: ["table", "#root"])
            case "h1", "h2", "h3", "h4", "h5", "h6":
                if ["h1", "h2", "h3", "h4", "h5", "h6"].contains(stack[stack.count - 1].name) { stack.removeLast() }
            default: break
            }
            let node = HTMLNode(name: name, attributes: attributes)
            stack[stack.count - 1].children.append(node)
            if !selfClosing, !voidElements.contains(name) { stack.append(node) }
        }

        func end(_ name: String) {
            guard marker == nil else { return }
            if name == "br" {
                open("br", attributes: [:], selfClosing: true)
                return
            }
            var i = stack.count - 1
            while i > 0 {
                if stack[i].name == name {
                    stack.removeSubrange(i...)
                    return
                }
                i -= 1
            }
        }

        while index < count {
            guard bytes[index] == UInt8(ascii: "<"), index + 1 < count else {
                index += 1
                continue
            }
            let next = bytes[index + 1]
            if startsWith("<!--", at: index) {
                flushText(upTo: index)
                let close = find(Array("-->".utf8), from: index + 4) ?? count
                index = min(close + 3, count)
                textStart = index
            } else if startsWith("<![cdata[", at: index) {
                flushText(upTo: index)
                let close = find(Array("]]>".utf8), from: index + 9) ?? count
                addText(string(index + 9, close))
                index = min(close + 3, count)
                textStart = index
            } else if startsWith("<![", at: index) {
                // Word's downlevel blocks: `<![if !supportLists]>` holds a list bullet, drawn by Word itself.
                flushText(upTo: index)
                let close = find([UInt8(ascii: ">")], from: index) ?? count - 1
                let content = string(index + 3, close).lowercased()
                if content.hasPrefix("if"), content.contains("supportlists") {
                    marker = ""
                } else if content.hasPrefix("endif"), let found = marker {
                    marker = nil
                    // The bullet belongs to the paragraph it sits in.
                    stack.last(where: { $0.name == "p" || $0.name == "li" || $0.name == "div" })?.listMarker = found
                }
                index = close + 1
                textStart = index
            } else if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") {
                flushText(upTo: index)
                let close = find([UInt8(ascii: ">")], from: index) ?? count - 1
                index = close + 1
                textStart = index
            } else if next == UInt8(ascii: "/"), index + 2 < count, isLetter(bytes[index + 2]) {
                flushText(upTo: index)
                var i = index + 2
                while i < count, isNameByte(bytes[i]) { i += 1 }
                let name = string(index + 2, i).lowercased()
                let close = find([UInt8(ascii: ">")], from: i) ?? count - 1
                end(name)
                index = close + 1
                textStart = index
            } else if isLetter(next) {
                flushText(upTo: index)
                var i = index + 1
                while i < count, isNameByte(bytes[i]) { i += 1 }
                let name = string(index + 1, i).lowercased()
                var attributes: [String: String] = [:]
                var selfClosing = false
                // Attributes, honouring quotes, up to the closing `>`.
                while i < count {
                    while i < count, isSpace(bytes[i]) { i += 1 }
                    guard i < count else { break }
                    if bytes[i] == UInt8(ascii: ">") {
                        i += 1
                        break
                    }
                    if bytes[i] == UInt8(ascii: "/") {
                        selfClosing = true
                        i += 1
                        continue
                    }
                    let nameStart = i
                    while i < count, !isSpace(bytes[i]), bytes[i] != UInt8(ascii: "="), bytes[i] != UInt8(ascii: ">"),
                          !(bytes[i] == UInt8(ascii: "/") && i + 1 < count && bytes[i + 1] == UInt8(ascii: ">")) { i += 1 }
                    let attribute = string(nameStart, i).lowercased()
                    if i == nameStart {
                        i += 1
                        continue
                    }
                    selfClosing = false
                    while i < count, isSpace(bytes[i]) { i += 1 }
                    var value = ""
                    if i < count, bytes[i] == UInt8(ascii: "=") {
                        i += 1
                        while i < count, isSpace(bytes[i]) { i += 1 }
                        if i < count, bytes[i] == UInt8(ascii: "\"") || bytes[i] == UInt8(ascii: "'") {
                            let quote = bytes[i]
                            let valueStart = i + 1
                            var j = valueStart
                            while j < count, bytes[j] != quote { j += 1 }
                            value = string(valueStart, j)
                            i = min(j + 1, count)
                        } else {
                            let valueStart = i
                            while i < count, !isSpace(bytes[i]), bytes[i] != UInt8(ascii: ">") { i += 1 }
                            value = string(valueStart, i)
                        }
                    }
                    if attributes[attribute] == nil { attributes[attribute] = HTMLEntities.decode(value) }
                }
                index = i
                textStart = index
                if rawText.contains(name), !selfClosing {
                    // Skip to the matching end tag. A textarea's words are kept; the rest is never shown.
                    let close = find(Array("</\(name)".utf8), from: index) ?? count
                    if name == "textarea" { addText(string(index, close)) }
                    let after = find([UInt8(ascii: ">")], from: close) ?? count - 1
                    index = min(after + 1, count)
                    textStart = index
                } else {
                    open(name, attributes: attributes, selfClosing: selfClosing)
                }
            } else {
                index += 1
            }
        }
        flushText(upTo: count)
        return root
    }

    private static func lower(_ byte: UInt8) -> UInt8 { byte >= 65 && byte <= 90 ? byte + 32 : byte }
    private static func isLetter(_ byte: UInt8) -> Bool { (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) }
    private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 || byte == 12 }
    private static func isNameByte(_ byte: UInt8) -> Bool {
        isLetter(byte) || (byte >= 48 && byte <= 57) || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
    }
}

/// An element's `style` attribute, as lowercased properties.
struct CSS {
    private var properties: [String: String] = [:]

    init(_ style: String?) {
        guard let style else { return }
        for declaration in style.split(separator: ";") {
            guard let colon = declaration.firstIndex(of: ":") else { continue }
            let key = declaration[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var value = declaration[declaration.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            value = value.replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespaces)
            properties[key] = value
        }
    }

    subscript(_ key: String) -> String? { properties[key] }
}

enum HTMLEntities {
    static let named: [String: String] = [
        "nbsp": "\u{00A0}", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "ndash": "\u{2013}", "mdash": "\u{2014}",
        "lsquo": "\u{2018}", "rsquo": "\u{2019}", "sbquo": "\u{201A}", "ldquo": "\u{201C}", "rdquo": "\u{201D}", "bdquo": "\u{201E}",
        "hellip": "\u{2026}", "bull": "\u{2022}", "middot": "\u{00B7}", "copy": "\u{00A9}", "reg": "\u{00AE}", "trade": "\u{2122}",
        "euro": "\u{20AC}", "pound": "\u{00A3}", "yen": "\u{00A5}", "cent": "\u{00A2}", "deg": "\u{00B0}", "times": "\u{00D7}",
        "divide": "\u{00F7}", "plusmn": "\u{00B1}", "frac12": "\u{00BD}", "frac14": "\u{00BC}", "frac34": "\u{00BE}",
        "laquo": "\u{00AB}", "raquo": "\u{00BB}", "lsaquo": "\u{2039}", "rsaquo": "\u{203A}", "larr": "\u{2190}", "rarr": "\u{2192}",
        "uarr": "\u{2191}", "darr": "\u{2193}", "harr": "\u{2194}", "rArr": "\u{21D2}", "lArr": "\u{21D0}", "sect": "\u{00A7}",
        "para": "\u{00B6}", "iexcl": "\u{00A1}", "iquest": "\u{00BF}", "shy": "", "zwnj": "\u{200C}", "zwj": "\u{200D}",
        "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "hearts": "\u{2665}", "check": "\u{2713}", "minus": "\u{2212}",
        "le": "\u{2264}", "ge": "\u{2265}", "ne": "\u{2260}", "asymp": "\u{2248}", "infin": "\u{221E}", "micro": "\u{00B5}",
        "prime": "\u{2032}", "Prime": "\u{2033}", "dagger": "\u{2020}", "Dagger": "\u{2021}", "permil": "\u{2030}",
        "agrave": "\u{00E0}", "aacute": "\u{00E1}", "acirc": "\u{00E2}", "atilde": "\u{00E3}", "auml": "\u{00E4}", "aring": "\u{00E5}",
        "aelig": "\u{00E6}", "ccedil": "\u{00E7}", "egrave": "\u{00E8}", "eacute": "\u{00E9}", "ecirc": "\u{00EA}", "euml": "\u{00EB}",
        "igrave": "\u{00EC}", "iacute": "\u{00ED}", "icirc": "\u{00EE}", "iuml": "\u{00EF}", "ntilde": "\u{00F1}", "ograve": "\u{00F2}",
        "oacute": "\u{00F3}", "ocirc": "\u{00F4}", "otilde": "\u{00F5}", "ouml": "\u{00F6}", "oslash": "\u{00F8}", "ugrave": "\u{00F9}",
        "uacute": "\u{00FA}", "ucirc": "\u{00FB}", "uuml": "\u{00FC}", "yacute": "\u{00FD}", "yuml": "\u{00FF}", "szlig": "\u{00DF}",
        "Agrave": "\u{00C0}", "Aacute": "\u{00C1}", "Acirc": "\u{00C2}", "Auml": "\u{00C4}", "Aring": "\u{00C5}", "Ccedil": "\u{00C7}",
        "Egrave": "\u{00C8}", "Eacute": "\u{00C9}", "Ntilde": "\u{00D1}", "Oacute": "\u{00D3}", "Ouml": "\u{00D6}", "Uuml": "\u{00DC}",
    ]

    static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        out.reserveCapacity(text.utf8.count)
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            guard character == "&", let semicolon = text[index...].prefix(34).firstIndex(of: ";") else {
                out.append(character)
                index = text.index(after: index)
                continue
            }
            let body = text[text.index(after: index)..<semicolon]
            var decoded: String?
            if body.hasPrefix("#x") || body.hasPrefix("#X"), let value = UInt32(body.dropFirst(2), radix: 16) {
                decoded = Unicode.Scalar(value).map { String(Character($0)) }
            } else if body.hasPrefix("#"), let value = UInt32(body.dropFirst()) {
                decoded = Unicode.Scalar(value).map { String(Character($0)) }
            } else {
                decoded = named[String(body)] ?? named[body.lowercased()]
            }
            if let decoded {
                out += decoded
                index = text.index(after: semicolon)
            } else {
                out.append(character)
                index = text.index(after: index)
            }
        }
        return out
    }
}

// MARK: - Writing Markdown

/// Inline formats a run of text carries.
struct RunStyle: OptionSet, Hashable {
    let rawValue: Int
    static let bold = RunStyle(rawValue: 1)
    static let italic = RunStyle(rawValue: 2)
    static let strike = RunStyle(rawValue: 4)
    static let underline = RunStyle(rawValue: 8)
    static let code = RunStyle(rawValue: 16)
    static let mark = RunStyle(rawValue: 32)
    static let superscript = RunStyle(rawValue: 64)
    static let `subscript` = RunStyle(rawValue: 128)
}

/// The paragraph being gathered: runs of text, each with its formats and link.
struct InlineBuffer {
    struct Run {
        var text: String
        var style: RunStyle
        var href: String?
        /// Already Markdown (a picture, a task box, a line break): written as it is.
        var isMarkup = false
    }

    var runs: [Run] = []
    var hasBreak = false

    var isEmpty: Bool { runs.allSatisfy { !$0.isMarkup && $0.text.allSatisfy(\.isWhitespace) } && !hasBreak }
    var hasContent: Bool { runs.contains { $0.isMarkup ? $0.text != "\n" : !$0.text.allSatisfy(\.isWhitespace) } }

    mutating func addText(_ raw: String, style: RunStyle, href: String?) {
        var text = ""
        text.reserveCapacity(raw.utf8.count)
        var lastWasSpace = endsInSpace
        for scalar in raw.unicodeScalars {
            switch scalar {
            case " ", "\t", "\n", "\r", "\u{0C}", "\u{00A0}":
                if !lastWasSpace { text.unicodeScalars.append(" ") }
                lastWasSpace = true
            case "\u{200B}", "\u{FEFF}":
                continue
            default:
                text.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        guard !text.isEmpty else { return }
        if let last = runs.indices.last, !runs[last].isMarkup, runs[last].style == style, runs[last].href == href {
            runs[last].text += text
        } else {
            runs.append(Run(text: text, style: style, href: href))
        }
    }

    mutating func addMarkup(_ markup: String, href: String?) {
        runs.append(Run(text: markup, style: [], href: href, isMarkup: true))
    }

    mutating func addBreak() {
        // A space before a break is never wanted.
        if let last = runs.indices.last, !runs[last].isMarkup, runs[last].text.hasSuffix(" ") { runs[last].text.removeLast() }
        runs.append(Run(text: "\n", style: [], href: nil, isMarkup: true))
        hasBreak = true
    }

    private var endsInSpace: Bool {
        guard let last = runs.last else { return true }
        return last.text.hasSuffix(" ") || last.text.hasSuffix("\n")
    }

    /// The Markdown for the runs, trimmed.
    func render() -> String {
        var out = ""
        var index = 0
        while index < runs.count {
            let href = runs[index].href
            var end = index
            while end < runs.count, runs[end].href == href { end += 1 }
            let group = Array(runs[index..<end])
            if let href {
                out += Self.link(group, href: href)
            } else {
                out += Self.styled(group)
            }
            index = end
        }
        // Lines never start with spaces (four would make a code block) or end with them.
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var line = Substring(line)
            while line.first == " " { line = line.dropFirst() }
            while line.last == " " { line = line.dropLast() }
            return String(line)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    private static func link(_ runs: [Run], href: String) -> String {
        let inner = styled(runs.map { run in
            var run = run
            run.style.remove(.underline)
            return run
        })
        let leading = inner.prefix { $0 == " " }
        let trailing = inner.reversed().prefix { $0 == " " }
        let words = inner.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return String(leading) }
        let plain = runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        let isWeb = href.hasPrefix("http://") || href.hasPrefix("https://")
        if isWeb, plain == href, !runs.contains(where: \.isMarkup) { return leading + escapeURLText(href) + String(trailing) }
        if href.hasPrefix("mailto:"), "mailto:" + plain == href { return leading + plain + String(trailing) }
        let target = href.contains(where: { $0 == " " || $0 == "(" || $0 == ")" || $0 == "<" || $0 == ">" })
            ? "<\(href.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E"))>" : href
        return leading + "[\(words)](\(target))" + String(trailing)
    }

    /// A bare address goes in as it is; only characters that would end it early need care.
    private static func escapeURLText(_ url: String) -> String { url }

    private static func styled(_ runs: [Run]) -> String {
        var out = ""
        var index = 0
        while index < runs.count {
            if runs[index].isMarkup {
                out += runs[index].text
                index += 1
                continue
            }
            let style = runs[index].style
            var text = ""
            while index < runs.count, !runs[index].isMarkup, runs[index].style == style {
                text += runs[index].text
                index += 1
            }
            out += wrap(text, in: style)
        }
        return out
    }

    private static func wrap(_ text: String, in style: RunStyle) -> String {
        if style.contains(.code) {
            let leading = text.prefix { $0 == " " }
            let trailing = String(text.reversed().prefix { $0 == " " })
            let core = text.trimmingCharacters(in: .whitespaces)
            guard !core.isEmpty else { return text }
            let longest = core.split(omittingEmptySubsequences: true) { $0 != "`" }.map(\.count).max() ?? 0
            let fence = String(repeating: "`", count: longest + 1)
            let pad = core.hasPrefix("`") || core.hasSuffix("`") ? " " : ""
            var code = fence + pad + core + pad + fence
            code = wrapMarkers(code, in: style.subtracting(.code))
            return leading + code + trailing
        }
        let escaped = MarkdownEscape.text(text)
        guard !style.isEmpty else { return escaped }
        let leading = escaped.prefix { $0 == " " }
        let trailing = String(escaped.reversed().prefix { $0 == " " })
        let core = escaped.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return escaped }
        return leading + wrapMarkers(core, in: style) + trailing
    }

    private static func wrapMarkers(_ core: String, in style: RunStyle) -> String {
        var text = core
        if style.contains(.subscript) { text = "~\(text)~" }
        if style.contains(.superscript) { text = "^\(text)^" }
        if style.contains(.mark) { text = "==\(text)==" }
        if style.contains(.underline) { text = "<u>\(text)</u>" }
        if style.contains(.strike) { text = "~~\(text)~~" }
        switch (style.contains(.bold), style.contains(.italic)) {
        case (true, true): text = "***\(text)***"
        case (true, false): text = "**\(text)**"
        case (false, true): text = "*\(text)*"
        case (false, false): break
        }
        return text
    }
}

/// Keeps ordinary words from turning into Markdown.
enum MarkdownEscape {
    static func text(_ text: String) -> String {
        guard text.contains(where: { "\\*_`[<~^=&".contains($0) }) else { return text }
        let characters = Array(text)
        let tildes = characters.filter { $0 == "~" }.count
        let carets = characters.filter { $0 == "^" }.count
        var out = ""
        out.reserveCapacity(characters.count + 8)
        for (i, character) in characters.enumerated() {
            let before = i > 0 ? characters[i - 1] : " "
            let after = i + 1 < characters.count ? characters[i + 1] : " "
            switch character {
            case "\\":
                out += after.isASCII && after.isPunctuation || after.isASCII && after.isSymbol ? "\\\\" : "\\"
            case "*", "`":
                out += "\\" + String(character)
            case "_":
                out += before.isLetter || before.isNumber ? (after.isLetter || after.isNumber ? "_" : "\\_") : "\\_"
            case "[":
                let rest = characters[(i + 1)...]
                let opensLink = after == "[" || before == "[" || rest.firstIndex(of: "]").map { $0 + 1 < characters.count && characters[$0 + 1] == "(" } == true
                out += opensLink ? "\\[" : "["
            case "<":
                out += after.isLetter || after == "/" || after == "!" || after == "?" ? "\\<" : "<"
            case "~":
                out += tildes > 1 ? "\\~" : "~"
            case "^":
                out += carets > 1 ? "\\^" : "^"
            case "=":
                out += after == "=" || before == "=" ? "\\=" : "="
            case "&":
                // `&amp;` and its kind would be read as the character they name.
                let rest = String(characters[(i + 1)...].prefix(12))
                out += rest.range(of: #"^#?[A-Za-z0-9]+;"#, options: .regularExpression) != nil ? "\\&" : "&"
            default:
                out.append(character)
            }
        }
        return out
    }

    /// Line starts that would become a heading, or turn the line above into one.
    static func lineStarts(_ paragraph: String) -> String {
        guard paragraph.contains("#") || paragraph.contains("=") || paragraph.contains("-") else { return paragraph }
        return paragraph.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            if line.range(of: #"^#{1,6}(\s|$)"#, options: .regularExpression) != nil { return "\\" + line }
            if line.range(of: #"^(=+|-{2,})\s*$"#, options: .regularExpression) != nil { return "\\" + line }
            return String(line)
        }.joined(separator: "\n")
    }
}

struct MarkdownWriter {
    let storeImage: ((Data, String) -> String?)?

    /// One piece of the document. Lines (a `<div>` each, as Apple Notes and Gmail write) follow each other on
    /// the next line; everything else is set apart by an empty line.
    struct Block {
        enum Kind { case line, paragraph }
        var text: String
        var kind: Kind
    }

    /// What the writer is inside of.
    struct Context {
        var style: RunStyle = []
        var href: String?
        var inHeading = false
        var inHeaderRow = false
        var inListItem = false
    }

    static let skipped: Set<String> = [
        "head", "style", "script", "title", "meta", "link", "noscript", "template", "iframe", "object", "embed", "svg", "canvas",
        "video", "audio", "button", "select", "option", "map", "area", "colgroup", "col", "o:p", "xml", "base", "math",
    ]
    static let inlineElements: Set<String> = [
        "a", "abbr", "b", "bdi", "bdo", "cite", "code", "data", "del", "dfn", "em", "font", "i", "img", "input", "ins", "kbd",
        "label", "mark", "q", "s", "samp", "small", "span", "strike", "strong", "sub", "sup", "time", "tt", "u", "var", "big", "nobr",
        "br", "wbr",
    ]

    mutating func document(_ root: HTMLNode) -> String {
        let blocks = render(root.children, Context(), kind: .paragraph)
        return join(blocks)
    }

    // MARK: Blocks

    private func join(_ blocks: [Block], tight: Bool = false) -> String {
        // An empty line is only kept between two lines, where it stands for a blank line someone typed.
        var kept: [Block] = []
        for (i, block) in blocks.enumerated() {
            if block.text.isEmpty {
                let before = kept.last
                let after = blocks[(i + 1)...].first { !$0.text.isEmpty }
                guard before?.kind == .line, after?.kind == .line, !(kept.last?.text.isEmpty ?? true) else { continue }
            }
            kept.append(block)
        }
        var out = ""
        for (i, block) in kept.enumerated() {
            if i > 0 {
                let previous = kept[i - 1]
                out += tight || (previous.kind == .line && block.kind == .line) ? "\n" : "\n\n"
            }
            out += block.text
        }
        return out
    }

    private mutating func render(_ nodes: [HTMLNode], _ context: Context, kind: Block.Kind) -> [Block] {
        var blocks: [Block] = []
        var buffer = InlineBuffer()

        func flush() {
            defer { buffer = InlineBuffer() }
            if buffer.hasContent {
                blocks.append(Block(text: MarkdownEscape.lineStarts(buffer.render()), kind: kind))
            } else if buffer.hasBreak, kind == .line {
                blocks.append(Block(text: "", kind: .line))
            }
        }

        var index = 0
        while index < nodes.count {
            let node = nodes[index]
            index += 1
            if node.isText {
                buffer.addText(node.text, style: context.style, href: context.href)
                continue
            }
            if Self.skipped.contains(node.name) { continue }
            if isWordListParagraph(node) {
                flush()
                var items = [node]
                let list = wordList(node)
                while index < nodes.count {
                    let next = nodes[index]
                    if next.isText, next.text.allSatisfy(\.isWhitespace) {
                        index += 1
                        continue
                    }
                    guard isWordListParagraph(next), wordList(next) == list else { break }
                    items.append(next)
                    index += 1
                }
                blocks.append(Block(text: renderWordList(items, context), kind: .paragraph))
                continue
            }
            if Self.inlineElements.contains(node.name) || !isKnownBlock(node.name) {
                if containsBlock(node) {
                    // A `<b>` or `<span>` wrapped round paragraphs (Google Docs does this): its formats carry on inside.
                    flush()
                    blocks += render(node.children, inlineContext(for: node, context), kind: kind)
                } else {
                    inline(node, context, into: &buffer)
                }
                continue
            }
            flush()
            blocks += block(node, context)
        }
        flush()
        return blocks
    }

    private func isKnownBlock(_ name: String) -> Bool {
        HTMLTree.closesParagraph.contains(name) || ["html", "body", "table", "thead", "tbody", "tfoot", "tr", "td", "th", "caption",
                                                    "article", "section", "main", "#root"].contains(name)
    }

    private func containsBlock(_ node: HTMLNode) -> Bool {
        for child in node.children where !child.isText {
            if Self.skipped.contains(child.name) { continue }
            if isKnownBlock(child.name) || containsBlock(child) { return true }
        }
        return false
    }

    private mutating func block(_ node: HTMLNode, _ context: Context) -> [Block] {
        switch node.name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            var inner = context
            inner.inHeading = true
            inner.style.remove(.bold)
            let text = inlineText(node.children, inner).replacingOccurrences(of: "\n", with: " ")
            guard !text.isEmpty else { return [] }
            let level = Int(String(node.name.dropFirst())) ?? 1
            return [Block(text: String(repeating: "#", count: level) + " " + text, kind: .paragraph)]
        case "p":
            return render(node.children, context, kind: .paragraph)
        case "div" where Self.codeWrapper(node) != nil:
            // A code block in a frame of its own, as Perch's reader and GitHub draw them: the language label and
            // Copy button above it are not part of the code.
            let wrapped = Self.codeWrapper(node)!
            return [codeBlock(wrapped.pre, language: wrapped.language)]
        case "div", "dd", "dt", "summary", "legend", "figcaption":
            var inner = context
            if node.name == "dt" { inner.style.insert(.bold) }
            return render(node.children, inner, kind: .line)
        case "blockquote":
            let text = join(render(node.children, context, kind: .paragraph))
            guard !text.isEmpty else { return [] }
            let quoted = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> " + $0 }
            return [Block(text: quoted.joined(separator: "\n"), kind: .paragraph)]
        case "pre":
            return [codeBlock(node, language: nil)]
        case "ul", "ol", "menu", "dir":
            let text = renderList(node, context)
            return text.isEmpty ? [] : [Block(text: text, kind: .paragraph)]
        case "li":
            let text = renderList(HTMLNode(name: "ul", attributes: [:]).adopting([node]), context)
            return text.isEmpty ? [] : [Block(text: text, kind: .paragraph)]
        case "table":
            return renderTable(node, context)
        case "hr":
            return [Block(text: "---", kind: .paragraph)]
        default:
            return render(node.children, context, kind: .paragraph)
        }
    }

    // MARK: Inline

    private func inlineContext(for node: HTMLNode, _ context: Context) -> Context {
        var context = context
        switch node.name {
        case "b", "strong": if !context.inHeading && !context.inHeaderRow { context.style.insert(.bold) }
        case "i", "em", "cite", "dfn", "var": context.style.insert(.italic)
        case "u", "ins": context.style.insert(.underline)
        case "s", "strike", "del": context.style.insert(.strike)
        case "code", "kbd", "samp", "tt": context.style.insert(.code)
        case "mark": context.style.insert(.mark)
        case "sup": context.style.insert(.superscript)
        case "sub": context.style.insert(.subscript)
        case "a":
            if let href = node.attributes["href"]?.trimmingCharacters(in: .whitespacesAndNewlines), !href.isEmpty,
               !href.hasPrefix("#"), !href.lowercased().hasPrefix("javascript:"), !href.lowercased().hasPrefix("data:") {
                context.href = href
            }
        default: break
        }
        let css = CSS(node.attributes["style"])
        if let weight = css["font-weight"] {
            if ["bold", "bolder", "600", "700", "800", "900"].contains(weight) {
                if !context.inHeading && !context.inHeaderRow { context.style.insert(.bold) }
            } else if ["normal", "lighter", "100", "200", "300", "400", "500"].contains(weight) {
                context.style.remove(.bold)
            }
        }
        if let fontStyle = css["font-style"] {
            if fontStyle.hasPrefix("italic") || fontStyle.hasPrefix("oblique") { context.style.insert(.italic) }
            else if fontStyle == "normal" { context.style.remove(.italic) }
        }
        let decoration = (css["text-decoration"] ?? "") + " " + (css["text-decoration-line"] ?? "")
        if decoration.contains("line-through") { context.style.insert(.strike) }
        if decoration.contains("underline") { context.style.insert(.underline) }
        if let align = css["vertical-align"] {
            if align == "super" { context.style.insert(.superscript) }
            if align == "sub" { context.style.insert(.subscript) }
        }
        return context
    }

    private mutating func inline(_ node: HTMLNode, _ context: Context, into buffer: inout InlineBuffer) {
        switch node.name {
        case "br":
            buffer.addBreak()
            return
        case "wbr":
            return
        case "img":
            if let image = image(node) { buffer.addMarkup(image, href: context.href) }
            return
        case "a" where node.attributes["data-wiki"] != nil:
            // A wiki link from Perch's reader: back to `[[target]]`, with its own words when it has them.
            let target = node.attributes["data-wiki"]!.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = node.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else { break }
            buffer.addMarkup(label.isEmpty || label == target ? "[[\(target)]]" : "[[\(target)|\(label)]]", href: nil)
            return
        case "input":
            if context.inListItem, node.attributes["type"]?.lowercased() == "checkbox", !buffer.hasContent {
                buffer.addMarkup(node.attributes["checked"] != nil ? "[x] " : "[ ] ", href: nil)
            }
            return
        default:
            break
        }
        if Self.skipped.contains(node.name) { return }
        // Word's hidden bullet when it isn't in a downlevel block.
        if CSS(node.attributes["style"])["mso-list"] == "ignore" { return }
        let inner = inlineContext(for: node, context)
        for child in node.children {
            if child.isText {
                buffer.addText(child.text, style: inner.style, href: inner.href)
            } else if isKnownBlock(child.name) {
                buffer.addBreak()
                buffer.addText(inlineText(child.children, inner), style: inner.style, href: inner.href)
                buffer.addBreak()
            } else {
                inline(child, inner, into: &buffer)
            }
        }
    }

    private mutating func inlineText(_ nodes: [HTMLNode], _ context: Context) -> String {
        join(render(nodes, context, kind: .line), tight: true)
    }

    private func image(_ node: HTMLNode) -> String? {
        guard var source = node.attributes["src"]?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty else { return nil }
        // Tracking pixels.
        if node.attributes["width"] == "1", node.attributes["height"] == "1" { return nil }
        if source.lowercased().hasPrefix("data:") {
            guard let storeImage, let (data, fileExtension) = Self.dataURL(source), let path = storeImage(data, fileExtension) else { return nil }
            source = path
        } else if source.lowercased().hasPrefix("file:") || source.lowercased().hasPrefix("cid:") {
            // A picture only on the copying computer (Word's clip files, an email's attachment): nothing to point at.
            return nil
        }
        let alt = (node.attributes["alt"] ?? "").replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let target = source.contains(" ") || source.contains("(") || source.contains(")") ? "<\(source)>" : source
        return "![\(alt)](\(target))"
    }

    static func dataURL(_ url: String) -> (Data, String)? {
        guard let comma = url.firstIndex(of: ",") else { return nil }
        let header = url[url.index(url.startIndex, offsetBy: 5)..<comma].lowercased()
        guard header.contains(";base64"), header.hasPrefix("image/") else { return nil }
        let mime = header.prefix { $0 != ";" }
        let fileExtension: String
        switch mime {
        case "image/jpeg", "image/jpg": fileExtension = "jpg"
        case "image/png": fileExtension = "png"
        case "image/gif": fileExtension = "gif"
        case "image/webp": fileExtension = "webp"
        case "image/svg+xml": fileExtension = "svg"
        case "image/heic": fileExtension = "heic"
        default: fileExtension = String(mime.dropFirst("image/".count)).filter { $0.isLetter }
        }
        let payload = url[url.index(after: comma)...].filter { !$0.isWhitespace }
        guard !fileExtension.isEmpty, let data = Data(base64Encoded: String(payload), options: .ignoreUnknownCharacters) else { return nil }
        return (data, fileExtension)
    }

    // MARK: Code

    /// A `<div>` holding one code block and, at most, a header for it: its `<pre>`, and the language from
    /// `data-lang` or a `highlight-source-…` class.
    static func codeWrapper(_ node: HTMLNode) -> (pre: HTMLNode, language: String?)? {
        let elements = node.children.filter { !$0.isText }
        guard node.children.allSatisfy({ !$0.isText || $0.text.allSatisfy(\.isWhitespace) }),
              let pre = elements.last(where: { $0.name == "pre" }), elements.count <= 2 else { return nil }
        let header = elements.first { $0 !== pre }
        if let header, !(header.attributes["class"] ?? "").contains("code-head") { return nil }
        if let language = node.attributes["data-lang"], !language.isEmpty { return (pre, language) }
        if let classes = node.attributes["class"], let range = classes.range(of: #"highlight-source-([A-Za-z0-9_+#.-]+)"#, options: .regularExpression) {
            return (pre, String(classes[range].dropFirst("highlight-source-".count)))
        }
        return header == nil ? nil : (pre, nil)
    }

    private func codeBlock(_ node: HTMLNode, language given: String?) -> Block {
        var code = node.plainText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{00A0}", with: " ")
        if code.hasPrefix("\n") { code.removeFirst() }
        while code.hasSuffix("\n") { code.removeLast() }
        var language = given ?? ""
        let classes = given != nil ? [] : [node.attributes["class"]] + node.children.filter { $0.name == "code" }.map { $0.attributes["class"] }
        for value in classes.compactMap({ $0 }) {
            if let range = value.range(of: #"(?:language|lang)-([A-Za-z0-9_+#.-]+)"#, options: .regularExpression) {
                language = String(value[range]).components(separatedBy: "-").dropFirst().joined(separator: "-")
                break
            }
        }
        let longest = code.split(omittingEmptySubsequences: true) { $0 != "`" }.map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return Block(text: fence + language + "\n" + code + "\n" + fence, kind: .paragraph)
    }

    // MARK: Lists

    private mutating func renderList(_ list: HTMLNode, _ context: Context) -> String {
        let ordered = list.name == "ol"
        var numbers: [Int] = [Int(list.attributes["start"] ?? "") ?? 1]
        /// Where each level's text starts, for nesting by `aria-level` (Google Docs writes nested lists flat).
        var columns: [Int] = []
        var lines: [String] = []

        func add(_ body: String, level requested: Int) {
            let level = min(requested, columns.count)
            if numbers.count <= level { numbers += Array(repeating: 1, count: level + 1 - numbers.count) }
            if level < numbers.count - 1 { numbers.removeSubrange((level + 1)...) }
            let marker = ordered ? "\(numbers[level])." : "-"
            numbers[level] += 1
            let indent = level == 0 ? 0 : columns[level - 1]
            if columns.count > level { columns.removeSubrange(level...) }
            columns.append(indent + marker.count + 1)
            let pad = String(repeating: " ", count: indent)
            let continuation = String(repeating: " ", count: indent + marker.count + 1)
            let bodyLines = body.split(separator: "\n", omittingEmptySubsequences: false)
            for (i, line) in bodyLines.enumerated() {
                if i == 0 {
                    lines.append(pad + marker + (line.isEmpty ? "" : " " + line))
                } else {
                    lines.append(line.isEmpty ? "" : continuation + line)
                }
            }
        }

        var itemContext = context
        itemContext.inListItem = true
        for child in list.children {
            if child.isText {
                let words = child.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !words.isEmpty { add(MarkdownEscape.text(words), level: 0) }
            } else if child.name == "li" {
                let level = max((Int(child.attributes["aria-level"] ?? "") ?? 1) - 1, 0)
                let body = join(render(child.children, itemContext, kind: .line), tight: true)
                add(body, level: level)
            } else if ["ul", "ol"].contains(child.name), !lines.isEmpty {
                // A list straight inside a list belongs to the item before it.
                let nested = renderList(child, context)
                let indent = String(repeating: " ", count: columns.first ?? 2)
                lines += nested.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "" : indent + $0 }
            } else if !Self.skipped.contains(child.name) {
                let body = join(render([child], itemContext, kind: .line), tight: true)
                if !body.isEmpty { add(body, level: 0) }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func isWordListParagraph(_ node: HTMLNode) -> Bool {
        guard ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6"].contains(node.name),
              let list = CSS(node.attributes["style"])["mso-list"] else { return false }
        return list != "ignore" && list.contains("level")
    }

    private func wordList(_ node: HTMLNode) -> String {
        CSS(node.attributes["style"])["mso-list"]?.split(separator: " ").first.map(String.init) ?? ""
    }

    private func wordLevel(_ node: HTMLNode) -> Int {
        let list = CSS(node.attributes["style"])["mso-list"] ?? ""
        guard let range = list.range(of: #"level(\d+)"#, options: .regularExpression) else { return 0 }
        return max((Int(list[range].dropFirst(5)) ?? 1) - 1, 0)
    }

    /// Word's bullet for a list paragraph: from the downlevel block, or the `mso-list:Ignore` span.
    private func wordMarker(_ node: HTMLNode) -> String {
        if let marker = node.listMarker { return marker }
        var found: String?
        node.walk { child in
            if found == nil, !child.isText, CSS(child.attributes["style"])["mso-list"] == "ignore" { found = child.plainText }
        }
        return found ?? ""
    }

    private mutating func renderWordList(_ items: [HTMLNode], _ context: Context) -> String {
        var lines: [String] = []
        var columns: [Int] = []
        var numbers: [Int] = []
        for item in items {
            let level = min(wordLevel(item), columns.count)
            let drawn = wordMarker(item).replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let ordered = drawn.range(of: #"^[0-9A-Za-z]{1,4}[.)]$"#, options: .regularExpression) != nil
            if numbers.count <= level { numbers += Array(repeating: 1, count: level + 1 - numbers.count) }
            if level < numbers.count - 1 { numbers.removeSubrange((level + 1)...) }
            var marker = "-"
            if ordered {
                let written = Int(drawn.dropLast())
                marker = "\(written ?? numbers[level])."
                numbers[level] = (written ?? numbers[level]) + 1
            }
            let indent = level == 0 ? 0 : columns[level - 1]
            if columns.count > level { columns.removeSubrange(level...) }
            columns.append(indent + marker.count + 1)
            let body = join(render(item.children, context, kind: .line), tight: true)
            let continuation = String(repeating: " ", count: indent + marker.count + 1)
            for (i, line) in body.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if i == 0 {
                    lines.append(String(repeating: " ", count: indent) + marker + (line.isEmpty ? "" : " " + line))
                } else if !line.isEmpty {
                    lines.append(continuation + line)
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Tables

    private enum Alignment { case none, left, center, right }

    private mutating func renderTable(_ table: HTMLNode, _ context: Context) -> [Block] {
        var rows: [HTMLNode] = []
        var caption: HTMLNode?
        // Anything in the table but outside its cells, which a browser shows above the table.
        var stray: [HTMLNode] = []
        func collect(_ node: HTMLNode) {
            for child in node.children {
                if child.isText {
                    if child.text.contains(where: { !$0.isWhitespace }) { stray.append(child) }
                    continue
                }
                switch child.name {
                case "tr":
                    rows.append(child)
                    stray += child.children.filter { $0.isText ? $0.text.contains(where: { !$0.isWhitespace }) : !["td", "th"].contains($0.name) }
                case "thead", "tbody", "tfoot": collect(child)
                case "caption": caption = child
                case "colgroup", "col": break
                default: stray.append(child)
                }
            }
        }
        collect(table)

        struct Cell { var text: String; var alignment: Alignment; var span: Int; var isHeader: Bool }
        var grid: [[Cell]] = []
        for (rowIndex, row) in rows.enumerated() {
            var cells: [Cell] = []
            var inner = context
            // The header row is bold already. A table of one row is only words in a box: its formats stay.
            inner.inHeaderRow = rowIndex == 0 && rows.count > 1
            inner.style.remove(.bold)
            for cell in row.children where cell.name == "td" || cell.name == "th" {
                let text = join(render(cell.children, inner, kind: .line), tight: true)
                    .replacingOccurrences(of: "|", with: "\\|")
                    .replacingOccurrences(of: "\n", with: "<br>")
                cells.append(Cell(text: text, alignment: alignment(of: cell), span: max(Int(cell.attributes["colspan"] ?? "") ?? 1, 1),
                                  isHeader: cell.name == "th"))
            }
            if cells.contains(where: { !$0.text.isEmpty }) { grid.append(cells) }
        }
        var blocks: [Block] = stray.isEmpty ? [] : render(stray, context, kind: .paragraph)
        if let caption {
            let text = inlineText(caption.children, context)
            if !text.isEmpty { blocks.append(Block(text: text, kind: .paragraph)) }
        }
        guard !grid.isEmpty else { return blocks }
        // Spanned cells take their room, so every row lines up.
        let expanded = grid.map { row in row.flatMap { cell in [cell] + Array(repeating: Cell(text: "", alignment: .none, span: 1, isHeader: cell.isHeader), count: min(cell.span - 1, 50)) } }
        let columns = expanded.map(\.count).max() ?? 0
        if expanded.count == 1, columns == 1 {
            blocks.append(Block(text: expanded[0][0].text.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(of: "\\|", with: "|"), kind: .paragraph))
            return blocks
        }
        var alignments: [Alignment] = []
        for column in 0..<columns {
            let header = column < expanded[0].count ? expanded[0][column].alignment : .none
            if header != .none {
                alignments.append(header)
                continue
            }
            var tally: [Alignment: Int] = [:]
            for row in expanded.dropFirst() where column < row.count && row[column].alignment != .none { tally[row[column].alignment, default: 0] += 1 }
            alignments.append(tally.max { $0.value < $1.value }?.key ?? .none)
        }
        func line(_ cells: [String]) -> String {
            "| " + (0..<columns).map { $0 < cells.count ? cells[$0] : "" }.joined(separator: " | ") + " |"
        }
        var lines = [line(expanded[0].map(\.text))]
        lines.append(line(alignments.map {
            switch $0 {
            case .none, .left: return $0 == .left ? ":---" : "---"
            case .center: return ":---:"
            case .right: return "---:"
            }
        }))
        for row in expanded.dropFirst() { lines.append(line(row.map(\.text))) }
        var text = lines.joined(separator: "\n")
        if let edit = MarkdownFormatting.tidyTable(in: text, selection: NSRange(location: 0, length: 0)) {
            text = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        }
        blocks.append(Block(text: text, kind: .paragraph))
        return blocks
    }

    private func alignment(of cell: HTMLNode) -> Alignment {
        let value = (cell.attributes["align"] ?? CSS(cell.attributes["style"])["text-align"] ?? "").lowercased()
        switch value {
        case "right", "end": return .right
        case "center", "middle": return .center
        case "left", "start": return .none
        default: return .none
        }
    }
}

private extension HTMLNode {
    func adopting(_ nodes: [HTMLNode]) -> HTMLNode {
        children = nodes
        return self
    }
}
