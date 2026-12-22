#if DEBUG
import Foundation

/// When the search screen showed results, and for which words, for the Mac's search check (`SearchCheck`).
/// Debug builds only.
public enum SearchProbe {
    public struct Shown: Sendable {
        public var query: String
        public var count: Int
        public var at: Date
    }

    @MainActor public static var shown: [Shown] = []

    @MainActor static func record(_ query: String, count: Int) {
        if let last = shown.last, last.query == query, last.count == count { return }
        shown.append(.init(query: query, count: count, at: Date()))
    }
}
#endif
