import XCTest
@testable import PerchKit
@testable import PerchUI

/// A rename to a title another note already has, as the app does it: through AppModel, on a notebook on
/// disk. Links that meant the other note are pinned to it by path, so they still open it.
@MainActor
final class LinkPinAppTests: XCTestCase {
    private var root: URL!
    private let roadmap = "Personal/Projects/Perch/Perch Roadmap.md"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-pin-\(UUID().uuidString)")
        let files = [
            roadmap: "# Perch Roadmap\n",
            "Personal/Gadget.md": "Search.\n",
            "Personal/README.md": "| Project | Notes |\n|---|---|\n| Perch | [[Perch Roadmap]] and the Clips notes |\n",
            "Work/Plans.md": "See [[Perch Roadmap#Links]].\n",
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

    private func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Where README's link goes, as a click on it in the note asks.
    private func readmeLinkOpens(_ model: AppModel) throws -> LinkResolution {
        let link = try XCTUnwrap(WikiLinks.parse(try text("Personal/README.md")).first)
        return model.links.resolve(link.target, from: "Personal/README.md")
    }

    func testARenameToATakenTitlePinsTheLinksThatMeantTheOtherNote() async throws {
        let model = await openModel()
        XCTAssertEqual(try readmeLinkOpens(model), .note(roadmap))

        XCTAssertTrue(model.rename("Personal/Gadget.md", to: "Perch Roadmap"))
        await model.reload(force: true)

        let pinned = "| Project | Notes |\n|---|---|\n| Perch | [[Personal/Projects/Perch/Perch Roadmap\\|Perch Roadmap]] and the Clips notes |\n"
        XCTAssertEqual(try text("Personal/README.md"), pinned, "same folder, so it would have meant the renamed note")
        XCTAssertEqual(try text("Work/Plans.md"), "See [[Personal/Projects/Perch/Perch Roadmap#Links|Perch Roadmap#Links]].\n", "it would have been ambiguous")
        XCTAssertEqual(try readmeLinkOpens(model), .note(roadmap), "README's link still opens the roadmap")
        XCTAssertEqual(WikiLinks.parse(pinned).first?.label, "Perch Roadmap", "and still reads Perch Roadmap")
        XCTAssertEqual(
            model.banner,
            "Another note is called Perch Roadmap (\(roadmap)). Links that meant it still go to it. New links to this title will ask which one you mean."
        )

        // A second rename of the same note leaves the pinned links as they are.
        XCTAssertTrue(model.rename("Personal/Perch Roadmap.md", to: "Search"))
        await model.reload(force: true)
        XCTAssertEqual(try text("Personal/README.md"), pinned)
        XCTAssertEqual(try readmeLinkOpens(model), .note(roadmap))
    }
}
