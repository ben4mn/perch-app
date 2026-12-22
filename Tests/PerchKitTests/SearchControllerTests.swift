import XCTest
@testable import PerchKit
@testable import PerchUI

/// What the search screen asks: searching starts once typing pauses, runs off the main thread, and a newer
/// query replaces an older one. The notebook is a real folder opened by the app's model.
@MainActor
final class SearchControllerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-search-\(UUID().uuidString)")
        let files: [String: String] = [
            "Personal/Meeting notes.md": "Weekly sync with the team",
            "Personal/Garden.md": "Plant the meeting roses",
            "Work/Plan.md": "The roadmap for 2027",
            ".trash/2026-12-16 164830 me/Personal/Old meeting.md": "meeting meeting",
            ".perch/features.json": "{\"meeting\": true}",
        ]
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func openModel() async -> AppModel {
        let model = AppModel(supportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("perch-support-\(UUID().uuidString)"))
        model.open(root: root, engine: nil)
        await model.reload(force: true)
        addTeardownBlock { await model.close() }
        return model
    }

    /// Waits for the next search to finish: one more than `before` searches run, and none waiting.
    private func settle(_ controller: SearchController, after before: Int? = nil, seconds: Double = 2) async {
        let target = (before ?? controller.searchesRun) + 1
        let deadline = Date().addingTimeInterval(seconds)
        while controller.searchesRun < target || controller.isSearching, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testTypingAWordSearchesOnceTypingPauses() async {
        let model = await openModel()
        let controller = SearchController(pause: .milliseconds(80))
        for prefix in ["m", "me", "mee", "meet"] {
            controller.request(prefix, in: model)
            try? await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(controller.searchesRun, 0, "nothing runs while the letters keep coming")
        await settle(controller, after: 0)
        XCTAssertEqual(controller.results.query, "meet")
        XCTAssertEqual(controller.searchesRun, 1, "one search, for the whole word")
        XCTAssertEqual(controller.results.hits.map(\.path), ["Personal/Meeting notes.md", "Personal/Garden.md"])
    }

    func testAskingNeverWaitsForTheAnswer() async {
        let model = await openModel()
        let controller = SearchController(pause: .milliseconds(50))
        controller.request("roadmap", in: model)
        XCTAssertTrue(controller.isSearching)
        XCTAssertEqual(controller.results, .empty, "the answer comes later, off the main thread")
        await settle(controller)
        XCTAssertFalse(controller.isSearching)
        XCTAssertEqual(controller.results.hits.map(\.path), ["Work/Plan.md"])
    }

    func testClearingTheFieldClearsTheResultsAtOnce() async {
        let model = await openModel()
        let controller = SearchController(pause: .milliseconds(20))
        controller.request("roadmap", in: model)
        await settle(controller)
        XCTAssertEqual(controller.results.total, 1)
        controller.request("  ", in: model)
        XCTAssertEqual(controller.results, .empty)
        XCTAssertFalse(controller.isSearching)
    }

    func testAnOlderQueryNeverReplacesANewerOne() async {
        let model = await openModel()
        let controller = SearchController(pause: .zero)
        controller.request("garden", in: model)
        controller.request("roadmap", in: model)
        await settle(controller, after: 0)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(controller.results.query, "roadmap")
        XCTAssertEqual(controller.searchesRun, 1, "the older one was cancelled")
    }

    func testANewNoteIsFoundOnceTheNotebookHasIt() async throws {
        let model = await openModel()
        let controller = SearchController(pause: .zero)
        controller.request("aardvark", in: model)
        await settle(controller)
        XCTAssertEqual(controller.results.total, 0)
        try "An aardvark".write(to: root.appendingPathComponent("Personal/Zoo.md"), atomically: true, encoding: .utf8)
        await model.reload(force: true)
        // The same query again, as the screen asks when the notebook changes: the results change in place,
        // without "Searching…" in between.
        let before = controller.searchesRun
        controller.request("aardvark", in: model)
        XCTAssertFalse(controller.isSearching)
        await settle(controller, after: before)
        XCTAssertEqual(controller.results.hits.map(\.path), ["Personal/Zoo.md"])
    }

    func testTheModelsOwnSearchLeavesOutHiddenFiles() async {
        let model = await openModel()
        XCTAssertEqual(Set(model.search("meeting").map(\.path)), ["Personal/Meeting notes.md", "Personal/Garden.md"])
        XCTAssertEqual(model.search("meeting").first?.path, "Personal/Meeting notes.md", "the title match first")
    }
}
