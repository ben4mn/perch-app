import XCTest
@testable import PerchKit
@testable import PerchUI

/// How long search takes on a real notebook. Opt-in, because it needs a copy of one:
///
///     rsync -a --exclude .git <notebook>/ /tmp/perch-search/
///     PERCH_SEARCH_BENCH=/tmp/perch-search swift test --filter SearchSpeedTests
///
/// It types a word one letter at a time, as a person does, and prints what each letter cost.
@MainActor
final class SearchSpeedTests: XCTestCase {
    private func benchRoot() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["PERCH_SEARCH_BENCH"], !path.isEmpty else {
            throw XCTSkip("Set PERCH_SEARCH_BENCH to a copy of a notebook to time search on it.")
        }
        return URL(fileURLWithPath: path)
    }

    private func openModel(_ root: URL) async -> AppModel {
        let model = AppModel(supportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("perch-support-\(UUID().uuidString)"))
        model.open(root: root, engine: nil)
        await model.reload(force: true)
        addTeardownBlock { await model.close() }
        return model
    }

    /// What search costs on the notebook. The old search ran on the main thread at every letter and took
    /// 60 to 560 ms a letter on a 1,264-file notebook. Now the index is built once,
    /// off the main thread, and each letter's search runs off it too.
    func testTypingAWordOnARealNotebook() async throws {
        let root = try benchRoot()
        let model = await openModel(root)
        let searchable = model.files.filter { SearchIndex.isSearchable($0.kind) }.count
        print(String(format: "search bench: %d searchable files", searchable))

        var index = SearchIndex()
        var start = Date()
        index.update(files: model.files, texts: model.texts, tasks: model.tasks)
        print(String(format: "search bench: index built in %.0f ms", Date().timeIntervalSince(start) * 1000))
        start = Date()
        index.update(files: model.files, texts: model.texts, tasks: model.tasks)
        print(String(format: "search bench: index checked again, nothing changed, in %.1f ms", Date().timeIntervalSince(start) * 1000))

        for word in ["meeting", "perch", "zqxjv", "roadmap"] {
            var line: [String] = []
            var slowest = 0.0
            for count in 1...word.count {
                let query = String(word.prefix(count))
                start = Date()
                let results = index.search(query)
                let ms = Date().timeIntervalSince(start) * 1000
                slowest = max(slowest, ms)
                line.append(String(format: "%@ %.1f ms (%d)", query, ms, results?.total ?? -1))
            }
            print("search bench, index: " + line.joined(separator: ", "))
            // Generous, for a debug build on a busy machine: it was 560 ms.
            XCTAssertLessThan(slowest, 150, word)
        }
    }
}
