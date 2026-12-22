import XCTest
@testable import PerchKit
@testable import PerchUI

/// The notch's daily notepad. It left 0-byte daily pages behind: when the day turned over, the text
/// was set to the new day's (empty) page, and that change was saved like typing.
@MainActor
final class NotepadStoreTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite = ""
    private var day = "2026-12-10"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-notepad-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Personal"), withIntermediateDirectories: true)
        suite = "perch-notepad-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    private func openStore() async -> NotepadStore {
        let model = AppModel(supportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("perch-support-\(UUID().uuidString)"))
        model.open(root: root, engine: nil)
        await model.reload(force: true)
        addTeardownBlock { await model.close() }
        return NotepadStore(model: model, defaults: defaults, today: { [unowned self] in self.day }, saveDelay: 10_000_000)
    }

    private func page(_ day: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent("Personal/Daily/\(day).md"), encoding: .utf8)
    }

    /// Lets a waiting save run.
    private func settle() async throws { try await Task.sleep(nanoseconds: 120_000_000) }

    func testTheDayTurningOverMakesNoEmptyPage() async throws {
        let store = await openStore()
        store.refresh()
        store.text = "Called the plumber"
        try await settle()
        XCTAssertEqual(page("2026-12-10"), "Called the plumber")

        // Midnight passes, and the notch opens on the new day.
        day = "2026-12-11"
        store.refresh()
        XCTAssertEqual(store.text, "")
        try await settle()
        XCTAssertNil(page("2026-12-11"), "Turning the day over must not write a page")
        XCTAssertEqual(page("2026-12-10"), "Called the plumber")
    }

    func testOnlySpacesNeverMakeANewPage() async throws {
        let store = await openStore()
        store.refresh()
        store.text = "  \n\t"
        try await settle()
        XCTAssertNil(page("2026-12-10"))

        store.text = "Real words"
        try await settle()
        XCTAssertEqual(page("2026-12-10"), "Real words")
    }

    func testAPageTheUserEmptiesIsSavedEmpty() async throws {
        let store = await openStore()
        store.refresh()
        store.text = "To delete"
        try await settle()
        store.text = ""
        try await settle()
        XCTAssertEqual(page("2026-12-10"), "", "An existing page may be emptied by hand")
    }

    func testTypingJustBeforeMidnightStaysOnItsOwnDay() async throws {
        let store = await openStore()
        store.refresh()
        store.text = "Last thought of the day"
        // The day turns over before the pause in typing has passed.
        day = "2026-12-11"
        try await settle()
        XCTAssertEqual(page("2026-12-10"), "Last thought of the day")
        XCTAssertNil(page("2026-12-11"))
    }

    func testAnotherDevicesEditShowsWhenNothingIsWaiting() async throws {
        let store = await openStore()
        store.refresh()
        let folder = root.appendingPathComponent("Personal/Daily")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "From the phone".write(to: folder.appendingPathComponent("2026-12-10.md"), atomically: true, encoding: .utf8)
        store.refresh()
        XCTAssertEqual(store.text, "From the phone")
        try await settle()
        XCTAssertEqual(page("2026-12-10"), "From the phone", "Showing it is not a reason to write it")
    }
}
