import Foundation

/// What the iPhone's share extension leaves for the app: one text file per share in the App Group's Inbox
/// folder. The first line with words is the task, the rest its details.
///
/// The app adds each share as a task and removes its file only once the task is made. A share that fails for a
/// reason that may pass (no notebook open, the save failed) stays in the inbox and is tried again. A share that
/// can never become a task (no words, not UTF-8 text, or only dates and tags) is moved at once to the
/// could-not-add list, where Settings shows it to copy or discard. Nothing shared is lost, and a share that
/// can't succeed is mentioned once, not on every launch.
public struct ShareInbox {
    /// Why a share didn't become a task.
    public enum Problem: Equatable, Sendable {
        /// Making the task failed: no notebook was open, or saving it failed. Tried again.
        case notCreated
        /// The share has no words to make a title from.
        case emptyTitle
        /// The file isn't UTF-8 text.
        case notText
        /// The app found nothing to call the task once dates, areas and tags were read ("tomorrow #Personal").
        case cannotBeTask

        /// Whether trying again could ever work.
        public var isPermanent: Bool { self != .notCreated }

        public var title: String {
            switch self {
            case .notCreated: return "Not added yet"
            case .emptyTitle: return "No words"
            case .notText: return "Not text"
            case .cannotBeTask: return "No title once dates and tags are read"
            }
        }
    }

    /// What the app says about one share.
    public enum Outcome: Equatable, Sendable {
        case created
        /// It may work next time (no notebook open, the save failed).
        case notCreated
        /// It never will, whatever is tried.
        case cannotBeTask
    }

    public struct Report: Equatable, Sendable {
        /// Shares that became tasks; their files are gone.
        public var added = 0
        /// Shares kept in the inbox to try again, by file name.
        public var kept: [String: Problem] = [:]
        /// Shares moved to the could-not-add list this time, by file name.
        public var setAside: [String: Problem] = [:]

        public init() {}

        /// What to tell the person, or nil when every share became a task.
        public var banner: String? {
            var parts: [String] = []
            switch kept.count {
            case 0: break
            case 1: parts.append("1 shared item couldn't be added as a task yet. It is kept, and Perch tries again each time it opens.")
            case let count: parts.append("\(count) shared items couldn't be added as tasks yet. They are kept, and Perch tries again each time it opens.")
            }
            switch setAside.count {
            case 0: break
            case 1: parts.append("1 shared item can't become a task. It is listed in Settings, Shares, to copy or discard.")
            case let count: parts.append("\(count) shared items can't become tasks. They are listed in Settings, Shares, to copy or discard.")
            }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
    }

    /// A share on the could-not-add list.
    public struct SetAside: Equatable, Sendable, Identifiable {
        public var name: String
        /// Its text, or nil when it isn't UTF-8.
        public var text: String?
        public var problem: Problem
        public var id: String { name }
    }

    /// The could-not-add list: a folder inside the inbox, which the drain never reads.
    public static let setAsideFolder = "CouldNotAdd"

    public let directory: URL
    private let fileManager: FileManager

    public init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        self.fileManager = fileManager
    }

    private var setAsideDirectory: URL { directory.appendingPathComponent(Self.setAsideFolder, isDirectory: true) }

    /// Offers each share to `create`, oldest first, with its title and its details (nil when there are none).
    /// Only `.created` removes the file.
    public func drain(create: (_ title: String, _ details: String?) -> Outcome) -> Report {
        var report = Report()
        for url in files(in: directory) {
            let name = url.lastPathComponent
            guard let text = Self.text(of: url) else {
                setAside(url, problem: .notText, in: &report)
                continue
            }
            guard let parts = Self.split(text) else {
                setAside(url, problem: .emptyTitle, in: &report)
                continue
            }
            switch create(parts.title, parts.details) {
            case .created:
                // The task is made. If the file can't be removed, the share comes back as a second task
                // next time, which is better than losing it.
                try? fileManager.removeItem(at: url)
                report.added += 1
            case .notCreated:
                report.kept[name] = .notCreated
            case .cannotBeTask:
                setAside(url, problem: .cannotBeTask, in: &report)
            }
        }
        return report
    }

    /// The could-not-add list, oldest first.
    public func setAside() -> [SetAside] {
        files(in: setAsideDirectory).map { url in
            let text = Self.text(of: url)
            let problem: Problem = text == nil ? .notText : (Self.split(text!) == nil ? .emptyTitle : .cannotBeTask)
            return SetAside(name: url.lastPathComponent, text: text, problem: problem)
        }
    }

    /// Deletes one share from the could-not-add list, by its name there.
    public func discard(_ name: String) {
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { return }
        try? fileManager.removeItem(at: setAsideDirectory.appendingPathComponent(name))
    }

    public func discardAllSetAside() {
        for url in files(in: setAsideDirectory) { try? fileManager.removeItem(at: url) }
    }

    // MARK: Pieces

    private func setAside(_ url: URL, problem: Problem, in report: inout Report) {
        let name = url.lastPathComponent
        do {
            try fileManager.createDirectory(at: setAsideDirectory, withIntermediateDirectories: true)
            var target = setAsideDirectory.appendingPathComponent(name)
            if fileManager.fileExists(atPath: target.path) { target = setAsideDirectory.appendingPathComponent(UUID().uuidString + "-" + name) }
            try fileManager.moveItem(at: url, to: target)
            report.setAside[name] = problem
        } catch {
            // Couldn't move it: it stays in the inbox, and is mentioned as kept rather than lost.
            report.kept[name] = problem
        }
    }

    /// Regular, visible files in a folder, oldest first.
    private func files(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey]
        guard let urls = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        return urls.compactMap { url -> (url: URL, created: Date)? in
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { return nil }
            return (url, values?.creationDate ?? .distantPast)
        }
        .sorted { ($0.created, $0.url.lastPathComponent) < ($1.created, $1.url.lastPathComponent) }
        .map(\.url)
    }

    private static func text(of url: URL) -> String? {
        (try? Data(contentsOf: url)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The first line with words, and everything after it. Nil when the share has no words at all.
    static func split(_ text: String) -> (title: String, details: String?)? {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        guard let first = lines.first else { return nil }
        let title = first.trimmingCharacters(in: .whitespaces)
        let rest = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (title, rest.isEmpty ? nil : rest)
    }
}
