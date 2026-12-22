import Foundation
import PerchKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Reads the system clipboard into `PasteboardContents`, which `PasteMarkdown` turns into a note's Markdown.
/// The rules live in PerchKit, where they are tested; this only gathers what each app put on the clipboard.
@MainActor
enum PasteboardReader {
    /// Pictures in the order they're taken from a clipboard item: kinds that are already files first.
    static let imageTypes: [(type: String, fileExtension: String)] = [
        (UTType.png.identifier, "png"), (UTType.jpeg.identifier, "jpg"), (UTType.gif.identifier, "gif"),
        ("org.webmproject.webp", "webp"), (UTType.heic.identifier, "heic"), ("public.heif", "heic"), (UTType.tiff.identifier, "tiff"),
    ]
    static let webArchiveTypes = ["com.apple.webarchive", "Apple Web Archive pasteboard type"]
    /// Kinds that are only plain text, or a note about where it came from.
    private static let plainTypes: Set<String> = [
        "public.utf8-plain-text", "NSStringPboardType", "public.utf16-external-plain-text", "public.utf16-plain-text", "public.plain-text",
        "public.text", "public.url", "public.url-name", "NSURLPboardType", "public.file-url", "NSFilenamesPboardType",
    ]

    static func isRich(_ type: String) -> Bool {
        !plainTypes.contains(type) && !type.hasPrefix("dyn.") && !type.hasPrefix("org.nspasteboard.") && !type.hasPrefix("org.chromium.")
    }

    /// The page inside a Safari web archive.
    static func html(fromWebArchive data: Data) -> String? {
        guard let archive = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let main = archive["WebMainResource"] as? [String: Any], let bytes = main["WebResourceData"] as? Data else { return nil }
        let encoding = (main["WebResourceTextEncodingName"] as? String).map { CFStringConvertIANACharSetNameToEncoding($0 as CFString) }
        if let encoding, encoding != kCFStringEncodingInvalidId,
           let text = String(data: bytes, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))) {
            return text
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Windows-style HTML (Office's "HTML Format") starts with a header of offsets: only the page is wanted.
    static func cleanHTML(_ html: String) -> String {
        guard html.hasPrefix("Version:"), let start = html.firstIndex(of: "<") else { return html }
        return String(html[start...])
    }

    /// Rich text as HTML, the inline formats written as tags, and whether it's all in a fixed-width font.
    static func richText(_ attributed: NSAttributedString) -> (html: String?, monospaced: Bool) {
        var fonts = 0
        var fixed = 0
        attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            #if os(macOS)
            guard let font = value as? NSFont else { return }
            fonts += 1
            if font.isFixedPitch || font.fontDescriptor.symbolicTraits.contains(.monoSpace) { fixed += 1 }
            #else
            guard let font = value as? UIFont else { return }
            fonts += 1
            if font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) { fixed += 1 }
            #endif
        }
        var options: [NSAttributedString.DocumentAttributeKey: Any] = [.documentType: NSAttributedString.DocumentType.html]
        #if os(macOS)
        // The page's head and style sheet say nothing the Markdown keeps. (The iPhone writes them anyway; the
        // converter skips them.)
        options[.excludedElements] = ["doctype", "html", "head", "meta", "title", "xml", "style"]
        #endif
        let data = try? attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: options)
        return (data.map { String(decoding: $0, as: UTF8.self) }, fonts > 0 && fixed == fonts)
    }

    #if os(macOS)
    static func contents(of board: NSPasteboard) -> PasteboardContents {
        let types = (board.types ?? []).map(\.rawValue)
        var contents = PasteboardContents()
        contents.plainText = board.string(forType: .string)
        if let html = board.string(forType: .html) ?? board.data(forType: .html).map({ String(decoding: $0, as: UTF8.self) }) {
            contents.html = cleanHTML(html)
        } else if let archive = webArchiveTypes.lazy.compactMap({ board.data(forType: NSPasteboard.PasteboardType($0)) }).first {
            contents.html = html(fromWebArchive: archive)
        }
        if contents.html == nil, let rtf = board.data(forType: .rtf), let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            let rich = richText(attributed)
            contents.richTextHTML = rich.html
            contents.richTextIsMonospaced = rich.monospaced
        }
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            contents.fileURLs = urls
        }
        for item in board.pasteboardItems ?? [] {
            let itemTypes = Set(item.types.map(\.rawValue))
            if let found = imageTypes.first(where: { itemTypes.contains($0.type) }),
               let data = item.data(forType: NSPasteboard.PasteboardType(found.type)) {
                contents.images.append(PastedImage(data: data, fileExtension: found.fileExtension))
            }
        }
        contents.hasRichFlavors = types.contains(where: isRich)
        return contents
    }

    static func canPaste(_ board: NSPasteboard) -> Bool {
        let wanted = [NSPasteboard.PasteboardType.string, .html, .rtf, .fileURL, .URL] + imageTypes.map { NSPasteboard.PasteboardType($0.type) }
            + webArchiveTypes.map { NSPasteboard.PasteboardType($0) }
        return board.availableType(from: wanted) != nil
    }
    #else
    static func contents(of board: UIPasteboard) -> PasteboardContents {
        var contents = PasteboardContents()
        contents.plainText = board.hasStrings ? board.string : nil
        func text(_ type: String) -> String? {
            if let data = board.data(forPasteboardType: type) { return String(decoding: data, as: UTF8.self) }
            return board.value(forPasteboardType: type) as? String
        }
        if let html = text(UTType.html.identifier) {
            contents.html = cleanHTML(html)
        } else if let archive = webArchiveTypes.lazy.compactMap({ board.data(forPasteboardType: $0) }).first {
            contents.html = html(fromWebArchive: archive)
        }
        if contents.html == nil, let rtf = board.data(forPasteboardType: UTType.rtf.identifier),
           let attributed = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            let rich = richText(attributed)
            contents.richTextHTML = rich.html
            contents.richTextIsMonospaced = rich.monospaced
        }
        for item in board.items {
            if let url = item[UTType.fileURL.identifier] as? URL, url.isFileURL { contents.fileURLs.append(url) }
            guard let found = imageTypes.first(where: { item[$0.type] != nil }), let value = item[found.type] else { continue }
            if let data = value as? Data {
                contents.images.append(PastedImage(data: data, fileExtension: found.fileExtension))
            } else if let image = value as? UIImage, let data = image.pngData() {
                contents.images.append(PastedImage(data: data, fileExtension: "png"))
            }
        }
        if contents.images.isEmpty, board.hasImages, let image = board.image, let data = image.pngData() {
            contents.images.append(PastedImage(data: data, fileExtension: "png"))
        }
        contents.hasRichFlavors = board.types.contains(where: isRich)
        return contents
    }

    static func canPaste(_ board: UIPasteboard) -> Bool {
        board.hasStrings || board.hasImages || board.hasURLs
            || board.contains(pasteboardTypes: [UTType.html.identifier, UTType.rtf.identifier] + webArchiveTypes + imageTypes.map(\.type))
    }
    #endif
}
