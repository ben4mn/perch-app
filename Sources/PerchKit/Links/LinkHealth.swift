import Foundation

/// What is wrong with the notebook's links: links that reach nothing, links that could mean more than one
/// note, and notes that nothing links to and that link to nothing. It reads only and never changes a file.
public struct LinkHealth: Sendable {
    public struct Broken: Hashable, Sendable {
        /// The note holding the link.
        public var source: String
        /// The target as written, trimmed.
        public var target: String
        public init(source: String, target: String) {
            self.source = source
            self.target = target
        }
    }

    public struct Ambiguous: Hashable, Sendable {
        public var source: String
        public var target: String
        /// Every note the link could mean, sorted.
        public var candidates: [String]
        public init(source: String, target: String, candidates: [String]) {
            self.source = source
            self.target = target
            self.candidates = candidates
        }
    }

    /// By note, then in the order they are written. A link written twice in one note is listed once.
    public var broken: [Broken] = []
    public var ambiguous: [Ambiguous] = []
    /// Notes with no wiki links in or out, sorted.
    public var orphans: [String] = []

    public var problemCount: Int { broken.count + ambiguous.count + orphans.count }
    public var isClean: Bool { problemCount == 0 }

    /// - Parameter entries: every file in the notebook, with its text where it has one.
    /// - Parameter index: the notebook's link index, when the caller already has it.
    public init(entries: [(file: VaultFile, text: String?)], index: LinkIndex? = nil) {
        let index = index ?? LinkIndex(entries: entries)
        var linksOut: Set<String> = []
        for (file, text) in entries.sorted(by: { $0.file.path < $1.file.path }) {
            guard let text, file.kind == .note || file.kind == .task || file.kind == .board else { continue }
            var seen: Set<String> = []
            for link in WikiLinks.parse(text) {
                let resolution = index.resolve(link.target, from: file.path)
                if resolution != .note(file.path) { linksOut.insert(file.path) }
                guard seen.insert(link.target).inserted else { continue }
                switch resolution {
                case .missing: broken.append(Broken(source: file.path, target: link.target))
                case let .ambiguous(paths): ambiguous.append(Ambiguous(source: file.path, target: link.target, candidates: paths))
                case .note, .folder: break
                }
            }
        }
        orphans = entries.map(\.file)
            .filter { Self.canBeOrphan($0) && !linksOut.contains($0.path) && index.backlinks(to: $0.path).isEmpty }
            .map(\.path)
            .sorted()
    }

    /// Only ordinary notes can be orphans: not tasks, boards or whiteboards, not clip cards under `Clips/`,
    /// not daily pages in a `Daily` folder, and never hidden files.
    public static func canBeOrphan(_ file: VaultFile) -> Bool {
        file.kind == .note && !ClipCard.isCard(file.path) && !file.path.split(separator: "/").dropLast().contains("Daily")
    }
}
