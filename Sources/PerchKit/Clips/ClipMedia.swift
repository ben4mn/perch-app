import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One picture or file going with a clip, ready to upload: cleaned as a pasted picture is cleaned, under the
/// Relay's size limit, and named by the hash of its bytes.
public struct ClipMediaFile: Equatable, Sendable {
    public var data: Data
    public var mime: String
    /// Lowercase hex SHA-256 of `data`.
    public var sha256: String
    /// Without the dot, after cleaning: a HEIC photo arrives as "heic" and goes as "jpg".
    public var fileExtension: String

    /// What the envelope lists for this file.
    public var reference: ClipEnvelope.Media { .init(sha256: sha256, mime: mime, bytes: data.count) }

    /// The Relay's limit for one blob, the same as a note attachment's.
    public static let limit = PasteMarkdown.attachmentLimit

    public enum Refusal: Error, Equatable, Sendable {
        case empty
        /// Over `limit` once cleaned.
        case tooLarge
    }

    /// Pictures go through `PastedImage.forNotes`: a format every app shows, and no GPS location. Other files
    /// go as they are.
    public static func prepare(_ data: Data, fileExtension: String) -> Result<ClipMediaFile, Refusal> {
        guard !data.isEmpty else { return .failure(.empty) }
        var kind = fileExtension.lowercased()
        var bytes = data
        if PasteMarkdown.imageExtensions.contains(kind) {
            let cleaned = PastedImage(data: data, fileExtension: kind).forNotes()
            bytes = cleaned.data
            kind = cleaned.fileExtension
        }
        guard bytes.count <= limit else { return .failure(.tooLarge) }
        let mime = kind.isEmpty ? nil : UTType(filenameExtension: kind)?.preferredMIMEType
        return .success(ClipMediaFile(data: bytes, mime: mime ?? "application/octet-stream", sha256: hash(bytes), fileExtension: kind))
    }

    // MARK: Shared pictures, within a share extension's memory

    /// The long side of a picture the share sheet has to decode, in pixels: plenty for a clip, and a 48 MP photo
    /// never has to be held whole.
    public static let sharedMaxPixelSize = 4096

    /// Picture kinds kept as they are, or with only their location taken out, with no full decode.
    static let undecodedKinds: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "svg", "avif"]

    /// A picture or file the share sheet was given, read from its file. Pictures a note would have to decode
    /// whole (HEIC, TIFF, BMP, camera raw) are made into a JPEG of at most `maxPixelSize` on the long side by
    /// ImageIO's thumbnailer, straight from the file, with no location. JPEG and PNG go as `prepare` sends
    /// them. Anything else over `limit` is refused before it is read.
    public static func prepareShared(fileAt url: URL, fileExtension: String, maxPixelSize: Int = sharedMaxPixelSize) -> Result<ClipMediaFile, Refusal> {
        let kind = fileExtension.lowercased()
        let isPicture = UTType(filenameExtension: kind)?.conforms(to: .image) == true
        if isPicture, !undecodedKinds.contains(kind), let jpeg = autoreleasepool(invoking: { downsampled(url, maxPixelSize: maxPixelSize) }) {
            return .success(ClipMediaFile(data: jpeg, mime: "image/jpeg", sha256: hash(jpeg), fileExtension: "jpg"))
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= limit else { return .failure(.tooLarge) }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .failure(.empty) }
        return autoreleasepool { prepare(data, fileExtension: kind) }
    }

    /// A JPEG of the picture at most `maxPixelSize` on its long side, turned upright, with no metadata. Nil when
    /// ImageIO can't read it.
    static func downsampled(_ url: URL, maxPixelSize: Int) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        var longest = maxPixelSize
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > 0 {
            longest = min(maxPixelSize, max(width, height))
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(longest, 1),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    /// Lowercase hex SHA-256, as the Relay names blobs.
    public static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
