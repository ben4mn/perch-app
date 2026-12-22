import Foundation

/// A link into Perch. `perch://today` shows today's tasks in every area; `perch://task/<id>` opens one task.
/// The iPhone's widgets use them, and on the Mac other apps can, such as a Stream Deck app showing a task.
public enum PerchLink: Equatable, Sendable {
    case today
    case task(id: String)

    public static let scheme = "perch"

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host?.lowercased() else { return nil }
        // The path as written, so an escaped slash can't pass for part of an ID.
        let rest = parts.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        switch host {
        case "today" where rest.isEmpty:
            self = .today
        case "task" where Self.isTaskID(rest):
            self = .task(id: rest)
        default:
            return nil
        }
    }

    public var url: URL {
        switch self {
        case .today: return URL(string: "perch://today")!
        case let .task(id): return URL(string: "perch://task/\(id)")!
        }
    }

    /// Perch's own IDs (`t` and seven letters or digits) and the longer ones tasks imported from Todoist kept.
    static func isTaskID(_ text: String) -> Bool {
        (1...64).contains(text.count) && text.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" || $0 == "_" }
    }
}
