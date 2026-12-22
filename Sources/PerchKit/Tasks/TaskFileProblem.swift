import Foundation

/// A file in a Tasks folder that Perch couldn't read as a task. Every task view says how many there are
/// and which ones, so a task is never dropped without a word. Nothing is changed in the file.
public struct TaskFileProblem: Equatable, Sendable, Identifiable {
    public enum Reason: Equatable, Sendable {
        /// The file couldn't be opened as text.
        case unreadable
        /// It doesn't start with the lines between `---` that hold a task's properties.
        case noFrontmatter
        case noID
        case noStatus
        /// A status other than open, done or cancelled.
        case unknownStatus(String)
    }

    public var path: String
    public var reason: Reason
    public var id: String { path }

    public init(path: String, reason: Reason) {
        self.path = path
        self.reason = reason
    }

    /// What is wrong, in one sentence.
    public var explanation: String {
        switch reason {
        case .unreadable: return "Perch couldn't open it as text."
        case .noFrontmatter: return "It has no properties at the top, between two --- lines."
        case .noID: return "It has no id."
        case .noStatus: return "It has no status."
        case let .unknownStatus(status): return "Its status is \"\(status)\". A task is open, done or cancelled."
        }
    }

    /// Why a task file's text isn't a task, or nil when it is one.
    public static func diagnose(path: String, text: String?) -> TaskFileProblem? {
        guard let text else { return TaskFileProblem(path: path, reason: .unreadable) }
        guard (try? TaskCodec.decode(path: path, text: text)) == nil else { return nil }
        let document = MarkdownDocument(text: text)
        guard !document.rawFrontmatter.isEmpty else { return TaskFileProblem(path: path, reason: .noFrontmatter) }
        let fields = document.fields
        guard let id = fields["id"], !id.isEmpty else { return TaskFileProblem(path: path, reason: .noID) }
        guard let status = fields["status"], !status.isEmpty else { return TaskFileProblem(path: path, reason: .noStatus) }
        return TaskFileProblem(path: path, reason: .unknownStatus(status))
    }

    /// "1 task file couldn't be read" or "2 task files couldn't be read". Nil when there are none.
    public static func summary(_ problems: [TaskFileProblem]) -> String? {
        switch problems.count {
        case 0: return nil
        case 1: return "1 task file couldn't be read"
        default: return "\(problems.count) task files couldn't be read"
        }
    }
}
