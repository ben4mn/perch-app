import Foundation
import PerchKit

/// The Relay's thumbnails of clip cards' preview pictures, for pictures whose links expire (Threads,
/// Instagram). The reader shows the thumbnail first and the picture's own address if there is none.
///
/// Kept in memory only, at most `limit` of them, and fetched through the system's URL cache: nothing is
/// written to the notebook or to a store of Perch's own. Each app sets `uploader` when it has a Relay
/// address and a clip token; test runs never do, so they never read the Keychain or reach a Relay.
@MainActor
public final class ClipThumbnails {
    public static let shared = ClipThumbnails()

    /// Gives the Relay's address and the clip token, or nil when there aren't both.
    public static var uploader: (@Sendable () async -> ClipUploader?)?

    static let limit = 40
    private var loaded: [String: String] = [:]
    private var order: [String] = []
    private var failed: Set<String> = []
    private var loading: [String: [() -> Void]] = [:]

    /// What the reader page is given for this card. When the thumbnail is still on its way, the page keeps
    /// the picture's box empty and `changed` is called once it has come or failed.
    func arguments(for preview: ClipPreview, changed: @escaping @MainActor () -> Void) -> [String: Any] {
        guard let sha = preview.thumb, !failed.contains(sha), let source = Self.uploader else { return preview.pageArguments() }
        if let data = loaded[sha] { return preview.pageArguments(thumbData: data) }
        if loading[sha] != nil {
            loading[sha]?.append(changed)
        } else {
            loading[sha] = [changed]
            Task { [weak self] in
                let data = await source()?.thumbnail(sha256: sha)
                self?.finish(sha, data)
            }
        }
        return preview.pageArguments(thumbPending: true)
    }

    private func finish(_ sha: String, _ data: Data?) {
        if let data {
            loaded[sha] = "data:image/jpeg;base64," + data.base64EncodedString()
            order.append(sha)
            while order.count > Self.limit { loaded[order.removeFirst()] = nil }
        } else {
            failed.insert(sha)
        }
        for callback in loading.removeValue(forKey: sha) ?? [] { callback() }
    }
}
