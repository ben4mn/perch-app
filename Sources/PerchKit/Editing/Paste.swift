import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture on the clipboard, as its file's bytes.
public struct PastedImage: Equatable, Sendable {
    public var data: Data
    /// Without the dot: "png", "jpg".
    public var fileExtension: String

    public init(data: Data, fileExtension: String) {
        self.data = data
        self.fileExtension = fileExtension
    }

    /// The picture as a note should keep it: a format every Markdown app and GitHub shows (TIFF and BMP become
    /// PNG, HEIC becomes JPEG), and no GPS location in a photo, as notes are pushed to GitHub. Unchanged when it
    /// can't be read.
    public func forNotes() -> PastedImage {
        let kind = fileExtension.lowercased()
        let target: (type: UTType, fileExtension: String)
        switch kind {
        case "tif", "tiff", "bmp": target = (.png, "png")
        case "heic", "heif": target = (.jpeg, "jpg")
        case "jpg", "jpeg": target = (.jpeg, "jpg")
        default: return PastedImage(data: data, fileExtension: kind)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            return PastedImage(data: data, fileExtension: kind == "jpeg" ? "jpg" : kind)
        }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, target.type.identifier as CFString, 1, nil) else { return self }
        if target.type == .jpeg, kind == "jpg" || kind == "jpeg" {
            // Already a JPEG: only the location goes, the picture itself is not encoded again.
            let options: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true]
            var error: Unmanaged<CFError>?
            guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) else {
                return PastedImage(data: data, fileExtension: "jpg")
            }
            return PastedImage(data: out as Data, fileExtension: "jpg")
        }
        var properties: [CFString: Any] = [kCGImagePropertyGPSDictionary: kCFNull as Any]
        if target.type == .jpeg { properties[kCGImageDestinationLossyCompressionQuality] = 0.86 }
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return self }
        return PastedImage(data: out as Data, fileExtension: target.fileExtension)
    }
}

/// What the clipboard holds, read by each app from its own pasteboard. Everything is optional: a copy carries
/// whichever kinds its app chose to give.
public struct PasteboardContents: Equatable, Sendable {
    public var plainText: String?
    public var html: String?
    /// Rich text (RTF) turned into HTML by the system, for a copy that has rich text but no HTML.
    public var richTextHTML: String?
    /// The rich text is set in a fixed-width font: Terminal, Xcode and other code tools.
    public var richTextIsMonospaced: Bool
    public var images: [PastedImage]
    /// Files copied in Finder or the Files app.
    public var fileURLs: [URL]
    /// The copy carries kinds beyond plain text (rich text, HTML or an app's own): it came from an app with
    /// structure, such as a spreadsheet, and not from a plain text editor.
    public var hasRichFlavors: Bool

    public init(
        plainText: String? = nil, html: String? = nil, richTextHTML: String? = nil, richTextIsMonospaced: Bool = false,
        images: [PastedImage] = [], fileURLs: [URL] = [], hasRichFlavors: Bool = false
    ) {
        self.plainText = plainText
        self.html = html
        self.richTextHTML = richTextHTML
        self.richTextIsMonospaced = richTextIsMonospaced
        self.images = images
        self.fileURLs = fileURLs
        self.hasRichFlavors = hasRichFlavors
    }
}

/// What a paste puts in the note, and anything to tell the person about it.
public struct PasteResult: Equatable, Sendable {
    public var text: String
    public var notice: String?

    public init(text: String, notice: String? = nil) {
        self.text = text
        self.notice = notice
    }
}

/// Turns whatever was copied into the Markdown a note keeps.
///
/// In order: files copied in Finder are attached (pictures shown, other files linked); a picture is attached
/// when the copy has no words of its own (a screenshot, a browser's Copy Image); otherwise the words win, so a
/// spreadsheet's picture of its cells loses to the cells. Of the words: Markdown is kept exactly as written
/// (from a code editor or a chat app's copy button), HTML becomes Markdown, a spreadsheet's tab-separated rows
/// become a table, rich text keeps its formatting, and anything else pastes as plain text.
public enum PasteMarkdown {
    /// The largest picture or file a paste attaches. GitHub refuses files over 100 MB and warns from 50 MB.
    public static let attachmentLimit = 50 * 1024 * 1024
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "svg", "avif"]
    static let tooBigNotice = "A picture or file over 50 MB was not added. GitHub does not take files that big."

    /// `store` saves an attachment's bytes beside the note and returns the path to link to (nil if it couldn't).
    /// `readFile` reads a copied file. Nil when there is nothing to paste.
    public static func result(
        for contents: PasteboardContents, selectedText: String = "",
        store: @escaping (Data, String) -> String?, readFile: (URL) -> Data? = { try? Data(contentsOf: $0) }
    ) -> PasteResult? {
        var notice: String?
        let plain = contents.plainText.map(normalize)

        if !contents.fileURLs.isEmpty {
            var links: [String] = []
            for url in contents.fileURLs {
                guard let data = readFile(url) else { continue }
                guard data.count <= attachmentLimit else {
                    notice = tooBigNotice
                    continue
                }
                let kind = url.pathExtension.lowercased()
                if imageExtensions.contains(kind) {
                    let image = PastedImage(data: data, fileExtension: kind).forNotes()
                    if let path = store(image.data, image.fileExtension) {
                        links.append("![\(label(url.deletingPathExtension().lastPathComponent))](\(target(path)))")
                    }
                } else if let path = store(data, kind.isEmpty ? "bin" : kind) {
                    links.append("[\(label(url.lastPathComponent))](\(target(path)))")
                }
            }
            if !links.isEmpty { return PasteResult(text: links.joined(separator: "\n"), notice: notice) }
        }

        if !contents.images.isEmpty, !hasWords(contents, plain: plain) {
            var links: [String] = []
            for image in contents.images {
                guard image.data.count <= attachmentLimit else {
                    notice = tooBigNotice
                    continue
                }
                let kept = image.forNotes()
                if let path = store(kept.data, kept.fileExtension) { links.append("![](\(target(path)))") }
            }
            if !links.isEmpty { return PasteResult(text: links.joined(separator: "\n"), notice: notice) }
            if notice != nil { return PasteResult(text: "", notice: notice) }
        }

        let storeSmall: (Data, String) -> String? = { data, fileExtension in
            guard data.count <= attachmentLimit else { return nil }
            let kept = PastedImage(data: data, fileExtension: fileExtension).forNotes()
            return store(kept.data, kept.fileExtension)
        }
        guard var text = words(contents, plain: plain, store: storeSmall), !text.isEmpty else {
            return notice.map { PasteResult(text: "", notice: $0) }
        }
        // An address pasted over words links them.
        let selected = selectedText.trimmingCharacters(in: .whitespaces)
        if !selected.isEmpty, !selectedText.contains("\n"), isLoneAddress(text) {
            text = "[\(selected)](\(text.trimmingCharacters(in: .whitespacesAndNewlines)))"
        }
        return PasteResult(text: text, notice: notice)
    }

    /// Whether the copy has words worth more than its picture: not just a picture's address or file name.
    private static func hasWords(_ contents: PasteboardContents, plain: String?) -> Bool {
        if let plain {
            let trimmed = plain.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !isLoneAddress(trimmed) { return true }
        }
        if let html = contents.html, !HTMLToMarkdown.isOnlyImages(html), !HTMLToMarkdown.convert(html).isEmpty { return true }
        if let rich = contents.richTextHTML, !HTMLToMarkdown.convert(rich).isEmpty { return true }
        return false
    }

    private static func words(_ contents: PasteboardContents, plain: String?, store: @escaping (Data, String) -> String?) -> String? {
        let plain = plain ?? ""
        if let html = contents.html, !html.isEmpty {
            if !plain.isEmpty, HTMLToMarkdown.looksLikeCode(html) || looksLikeMarkdown(plain, strongOnly: true) { return plain }
            let converted = HTMLToMarkdown.convert(html, storeImage: store)
            return converted.isEmpty ? (plain.isEmpty ? nil : plain) : converted
        }
        if contents.hasRichFlavors, !contents.richTextIsMonospaced, let table = tableFromTabs(plain) { return table }
        if let rich = contents.richTextHTML, !contents.richTextIsMonospaced, !looksLikeMarkdown(plain) {
            let converted = HTMLToMarkdown.convert(rich, storeImage: store)
            if !converted.isEmpty, collapsed(unescaped(converted)) != collapsed(plain) { return converted }
        }
        return plain.isEmpty ? nil : plain
    }

    // MARK: Pieces

    /// Text as a note keeps it: Unix line endings, and ordinary spaces for non-breaking ones.
    public static func normalize(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\u{00A0}" }) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    /// True when text is written in Markdown. Strong signs are headings, code fences, tables, task boxes, bold
    /// and links. Lists are a weaker sign (two lines of them), not counted when `strongOnly`, as a web page's
    /// plain text can carry list numbers too.
    public static func looksLikeMarkdown(_ text: String, strongOnly: Bool = false) -> Bool {
        guard !text.isEmpty else { return false }
        let strong = [
            #"(?m)^#{1,6}[ \t]+\S"#,
            #"(?m)^[ \t]*(```|~~~)"#,
            #"(?m)^[ \t]*\|?[ \t]*:?-{3,}:?[ \t]*\|"#,
            #"(?m)^[ \t]*[-*+][ \t]+\[[ xX]\][ \t]"#,
            #"\*\*[^*\n]+\*\*"#,
            #"\[[^\]\n]+\]\([^)\s]+\)"#,
            #"\[\[[^\]\n]+\]\]"#,
        ]
        if strong.contains(where: { text.range(of: $0, options: .regularExpression) != nil }) { return true }
        guard !strongOnly else { return false }
        let lines = text.split(separator: "\n")
        let bullets = lines.filter { $0.range(of: #"^[ \t]*[-*+][ \t]+\S"#, options: .regularExpression) != nil }.count
        let numbered = lines.filter { $0.range(of: #"^[ \t]*\d{1,3}[.)][ \t]+\S"#, options: .regularExpression) != nil }.count
        return bullets >= 2 || numbered >= 2
    }

    /// Rows of tab-separated cells, as spreadsheets copy them, as a Markdown table. Nil unless every row has the
    /// same number of cells (two or more) and some row has two cells filled.
    public static func tableFromTabs(_ text: String) -> String? {
        guard text.contains("\t") else { return nil }
        var lines = normalize(text).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        guard lines.count >= 2 else { return nil }
        let rows = lines.map { $0.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } }
        let columns = rows[0].count
        guard columns >= 2, rows.allSatisfy({ $0.count == columns }),
              rows.contains(where: { $0.filter { !$0.isEmpty }.count >= 2 }),
              !rows.allSatisfy({ $0.first?.isEmpty == true }) else { return nil }
        func line(_ cells: [String]) -> String {
            "| " + cells.map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |"
        }
        var table = ([line(rows[0]), line(Array(repeating: "---", count: columns))] + rows.dropFirst().map(line)).joined(separator: "\n")
        if let edit = MarkdownFormatting.tidyTable(in: table, selection: NSRange(location: 0, length: 0)) {
            table = (table as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        }
        return table
    }

    /// The pasted Markdown, with the line breaks it needs where it goes: a table, list, heading, quote or code
    /// block pasted mid-line starts and ends on lines of its own, and a table or code block gets an empty line
    /// above it after a line of text. Anything else is left as it is.
    public static func fitting(_ text: String, before: String, after: String, lineAbove: String = "") -> String {
        let first = text.prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
        let isTable = first.hasPrefix("|")
        let isFence = first.hasPrefix("```") || first.hasPrefix("~~~")
        let isBlock = isTable || isFence
            || first.range(of: #"^(#{1,6} |> |[-*+] |\d{1,3}[.)] |---$|\*\*\*$)"#, options: .regularExpression) != nil
        guard isBlock else { return text }
        var result = text
        if !before.trimmingCharacters(in: .whitespaces).isEmpty {
            result = "\n\n" + result
        } else if isTable || isFence, !lineAbove.trimmingCharacters(in: .whitespaces).isEmpty {
            result = "\n" + result
        }
        if !after.trimmingCharacters(in: .whitespaces).isEmpty { result += "\n\n" }
        return result
    }

    static func isLoneAddress(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 8, !trimmed.contains(where: \.isWhitespace) else { return false }
        return trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") || trimmed.hasPrefix("mailto:")
    }

    private static func label(_ name: String) -> String {
        name.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
    }

    private static func target(_ path: String) -> String {
        path.contains(where: { $0 == " " || $0 == "(" || $0 == ")" }) ? "<\(path)>" : path
    }

    private static func unescaped(_ text: String) -> String {
        text.replacingOccurrences(of: #"\\([!-/:-@\[-`{-~])"#, with: "$1", options: .regularExpression)
    }

    private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
