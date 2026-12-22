import Foundation

/// A daily page, such as the notch notepad's `Personal/Daily/2026-12-16.md`.
public enum DailyPage {
    /// Whether saving this text should write the page. A page that doesn't exist yet is never made
    /// empty or only spaces; a page that exists is saved as it is, even emptied.
    public static func shouldWrite(_ text: String, pageExists: Bool) -> Bool {
        pageExists || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
