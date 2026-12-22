import XCTest
@testable import PerchKit

/// Search's index: each file's text kept folded (no case, no accents), folded again only when it changes,
/// so a query is a quick look through bytes rather than a slow comparison of every file's text.
final class SearchIndexTests: XCTestCase {
    private func file(_ path: String, edited: TimeInterval? = nil) -> VaultFile {
        VaultFile(path: path, modified: edited.map { Date(timeIntervalSince1970: $0) })
    }

    private func index(_ notes: [(String, String)], tasks: [PerchTask] = [], edited: [String: TimeInterval] = [:]) -> SearchIndex {
        var index = SearchIndex()
        index.update(files: notes.map { file($0.0, edited: edited[$0.0]) }, texts: Dictionary(uniqueKeysWithValues: notes), tasks: tasks)
        return index
    }

    private func paths(_ results: SearchIndex.Results?) -> [String] { results?.hits.map(\.path) ?? [] }

    // MARK: What matches

    func testCaseAndAccentsDontMatter() {
        let index = index([("Trips/Zürich.md", "Lunch at the Café Odeon"), ("Trips/Oslo.md", "Nothing here")])
        XCTAssertEqual(paths(index.search("zurich")), ["Trips/Zürich.md"])
        XCTAssertEqual(paths(index.search("ZÜRICH")), ["Trips/Zürich.md"])
        XCTAssertEqual(paths(index.search("cafe odeon")), ["Trips/Zürich.md"])
        XCTAssertEqual(paths(index.search("CAFÉ")), ["Trips/Zürich.md"])
        // Text written with a separate accent mark is found the same way.
        let decomposed = self.index([("a.md", "Cafe\u{301} society")])
        XCTAssertEqual(paths(decomposed.search("café")), ["a.md"])
        XCTAssertEqual(paths(decomposed.search("cafe")), ["a.md"])
    }

    func testAnEmptyQueryFindsNothing() {
        let index = index([("a.md", "anything")])
        XCTAssertEqual(index.search("")?.hits, [])
        XCTAssertEqual(index.search("   \n")?.hits, [])
        XCTAssertEqual(index.search("")?.total, 0)
    }

    func testTheQueryIsTrimmed() {
        let index = index([("a.md", "garden shed")])
        XCTAssertEqual(paths(index.search("  shed ")), ["a.md"])
        XCTAssertEqual(index.search("  shed ")?.query, "shed")
    }

    func testHiddenFilesAndAttachmentsNeverAppear() {
        let index = index([
            ("Personal/Plan.md", "the plan"),
            (".trash/2026-12-16 164830 me/Personal/Old plan.md", "the plan"),
            (".perch/features.json", "{\"plan\": true}"),
            ("Personal/.attachments/plan.png", "plan"),
        ])
        XCTAssertEqual(paths(index.search("plan")), ["Personal/Plan.md"])
        XCTAssertEqual(index.search("plan")?.total, 1)
    }

    func testATaskIsFoundByItsTitleAndCarriesItsID() {
        var task = PerchTask(id: "t-1", path: "Personal/Tasks/t-1.md", title: "Call the vet")
        task.labels = []
        let index = index([("Personal/Tasks/t-1.md", "---\nid: t-1\ntitle: Call the vet\n---\n")], tasks: [task])
        let hit = index.search("vet")?.hits.first
        XCTAssertEqual(hit?.title, "Call the vet")
        XCTAssertEqual(hit?.taskID, "t-1")
        XCTAssertEqual(hit?.kind, .task)
    }

    // MARK: Order and how many

    func testTitlesComeFirstThenTheBestTitleMatch() {
        let index = index([
            ("a/Notes about roadmap.md", "x"),
            ("b/Body only.md", "the roadmap is here"),
            ("c/Roadmap.md", "x"),
            ("d/Roadmap 2027.md", "x"),
        ])
        // Exact title, then a title that starts with it, then one that has it, then the text.
        XCTAssertEqual(paths(index.search("roadmap")), ["c/Roadmap.md", "d/Roadmap 2027.md", "a/Notes about roadmap.md", "b/Body only.md"])
    }

    func testWithinEachKindOfMatchTheNewestComesFirst() {
        let index = index([("a.md", "meeting"), ("b.md", "meeting"), ("c.md", "meeting")], edited: ["a.md": 100, "b.md": 300, "c.md": 200])
        XCTAssertEqual(paths(index.search("meeting")), ["b.md", "c.md", "a.md"])
    }

    func testOnlySoManyAreShownButAllAreCounted() {
        let notes = (0..<150).map { ("n/\($0).md", "weekly meeting \($0)") }
        let results = index(notes).search("meeting", limit: 100)
        XCTAssertEqual(results?.hits.count, 100)
        XCTAssertEqual(results?.total, 150)
    }

    // MARK: Snippets

    func testATextMatchShowsTheWordsAroundIt() {
        // 40 characters before the match and 80 after, as before, with line breaks as spaces.
        let text = "# Title\n\nFirst line.\nSome words before the Zürich offsite and some after it.\nLast line."
        let hit = index([("a.md", text)]).search("zurich")?.hits.first
        XCTAssertEqual(hit?.snippet, "itle  First line. Some words before the Zürich offsite and some after it. Last line.")
        XCTAssertFalse(hit?.snippet.contains("\n") ?? true)
    }

    func testTheSnippetFindsTheMatchOnTheRightLineOfAFileWithManyLines() {
        let text = (0..<2000).map { "line \($0) of the log" }.joined(separator: "\n") + "\nthe Œuvre is here\n" + "tail"
        let hit = index([("a.md", text)]).search("œuvre")?.hits.first
        XCTAssertTrue(hit?.snippet.hasSuffix("the Œuvre is here tail") ?? false, hit?.snippet ?? "none")
    }

    func testASnippetIsCutAroundTheMatchInALongNote() {
        let filler = String(repeating: "lorem ipsum ", count: 400)
        let text = filler + "\n" + filler + "the needle" + filler
        let hit = index([("a.md", text)]).search("needle")?.hits.first
        let snippet = hit?.snippet ?? ""
        XCTAssertTrue(snippet.contains("the needle"), snippet)
        XCTAssertEqual(snippet.count, 40 + "needle".count + 80)
    }

    func testATitleMatchShowsItsFolder() {
        let hit = index([("Work/Projects/Roadmap.md", "x")]).search("roadmap")?.hits.first
        XCTAssertEqual(hit?.snippet, "Work/Projects")
    }

    // MARK: Keeping it up to date

    func testOnlyChangedFilesAreFoldedAgain() {
        var index = SearchIndex()
        let files = (0..<20).map { file("n/\($0).md") }
        var texts = Dictionary(uniqueKeysWithValues: files.map { ($0.path, "text of \($0.path)") })
        index.update(files: files, texts: texts, tasks: [])
        XCTAssertEqual(index.foldsDone, 20)
        index.update(files: files, texts: texts, tasks: [])
        XCTAssertEqual(index.foldsDone, 20, "nothing changed, nothing folded")
        texts["n/3.md"] = "a new word: aardvark"
        index.update(files: files, texts: texts, tasks: [])
        XCTAssertEqual(index.foldsDone, 21)
        XCTAssertEqual(paths(index.search("aardvark")), ["n/3.md"])
        // A file that went is gone from the results, and costs nothing to fold.
        index.update(files: files.filter { $0.path != "n/3.md" }, texts: texts, tasks: [])
        XCTAssertEqual(paths(index.search("aardvark")), [])
        XCTAssertEqual(index.foldsDone, 21)
    }

    func testANewTaskTitleIsFoldedAgain() {
        var index = SearchIndex()
        let path = "Personal/Tasks/t.md"
        let text = "---\nid: t\n---\n"
        index.update(files: [file(path)], texts: [path: text], tasks: [PerchTask(id: "t", path: path, title: "Old name")])
        index.update(files: [file(path)], texts: [path: text], tasks: [PerchTask(id: "t", path: path, title: "Fresh name")])
        XCTAssertEqual(paths(index.search("fresh")), [path])
        XCTAssertEqual(paths(index.search("old name")), [])
    }

    func testACancelledSearchSaysNothing() {
        let index = index((0..<200).map { ("n/\($0).md", "words") })
        XCTAssertNil(index.search("words", isCancelled: { true }))
    }

    // MARK: The same answers as before

    /// The old search compared every file's text with `range(of:options:)`. The index must find the same files.
    func testTheIndexFindsWhatComparingEveryFileFound() {
        let vocabulary = ["plan", "Plan", "PLAN", "naïve", "naive", "Zürich", "zurich", "straße", "STRASSE", "émigré", "Emigre",
                          "C++", "re-do", "2026", "İstanbul", "istanbul", "日本語", "über", "UBER", "café", "cafe\u{301}", "Œuvre", "oeuvre"]
        var state: UInt64 = 11
        func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
        let notes: [(String, String)] = (0..<80).map { number in
            let words = (0..<(3 + next(12))).map { _ in vocabulary[next(vocabulary.count)] }
            return ("n/\(number).md", words.joined(separator: next(2) == 0 ? " " : "\n"))
        }
        let index = index(notes)
        for query in vocabulary + ["an", "e", "ri", "an u", "2026 p"] {
            let expected = Set(notes.filter { note in
                VaultFile(path: note.0).title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    || note.1.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }.map(\.0))
            let found = Set(paths(index.search(query, limit: 1000)))
            XCTAssertEqual(found, expected, "query \(query.debugDescription)")
        }
    }
}
