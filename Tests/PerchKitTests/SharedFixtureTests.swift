import XCTest
@testable import PerchKit

/// The rules the apps and the Relay share (docs/roadmap-0.3.0.md).
final class SharedFixtureTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    func testTheLinkRulesHaveOneTextInBothPlaces() throws {
        let app = try Data(contentsOf: repoRoot.appendingPathComponent("Tests/PerchKitTests/Fixtures/link-rules.json"))
        let relay = try Data(contentsOf: repoRoot.appendingPathComponent("Relay/test/fixtures/link-rules.json"))
        XCTAssertEqual(app, relay, "Copy Tests/PerchKitTests/Fixtures/link-rules.json over Relay/test/fixtures/link-rules.json, or the other way.")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: app) as? [String: Any])
        for key in ["notebook", "parse", "resolve", "backlinks", "move"] { XCTAssertNotNil(object[key], key) }
    }

    func testHiddenPathsAreTheTrashAndPerchsOwnFolder() {
        XCTAssertTrue(HiddenPaths.contains(".trash/2026-12-16 164830 me/Personal/Note.md"))
        XCTAssertTrue(HiddenPaths.contains(".perch/features.json"))
        XCTAssertTrue(HiddenPaths.contains("/.trash/x.md"))
        XCTAssertFalse(HiddenPaths.contains("Personal/.trash/x.md"))
        XCTAssertFalse(HiddenPaths.contains(".attachments/abc.png"))
        XCTAssertFalse(HiddenPaths.contains(".trashcan/x.md"))
        XCTAssertFalse(HiddenPaths.contains("Personal/Note.md"))
        XCTAssertEqual(VaultFile.classify(".trash/2026-12-16 164830 me/Personal/Tasks/x.md"), .hidden)
        XCTAssertEqual(VaultFile.classify(".perch/features.json"), .hidden)
        XCTAssertEqual(VaultFile.classify("Personal/Note.md"), .note)
    }

    func testHiddenFilesNeverJoinTheLinkIndex() {
        let entries: [(file: VaultFile, text: String?)] = [
            (VaultFile(path: "Projects/Alpha.md"), "x"),
            (VaultFile(path: ".trash/2026-12-01 120000 me/Projects/Alpha.md"), "[[Beta]]"),
            (VaultFile(path: "Projects/Beta.md"), "y"),
        ]
        let index = LinkIndex(entries: entries)
        XCTAssertEqual(index.resolve("Alpha"), .note("Projects/Alpha.md"))
        XCTAssertEqual(index.backlinks(to: "Projects/Beta.md"), [])
    }

    func testTheFeatureSwitchIsOffUnlessTheFileSaysOn() {
        XCTAssertEqual(NotebookFeatures(data: nil), .off)
        XCTAssertEqual(NotebookFeatures(data: Data("not json".utf8)), .off)
        XCTAssertEqual(NotebookFeatures(data: Data("[true]".utf8)), .off)
        XCTAssertEqual(NotebookFeatures(data: Data(#"{"trash": true}"#.utf8)), NotebookFeatures(trash: true, move: false))
        XCTAssertEqual(NotebookFeatures(data: Data(#"{"trash": "yes", "move": true}"#.utf8)), NotebookFeatures(trash: false, move: true))
        XCTAssertEqual(NotebookFeatures(data: Data(NotebookFeatures.allOn.fileText.utf8)), .allOn)
    }

    func testTheFeatureSwitchIsReadFromTheNotebook() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("features-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = Vault(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        XCTAssertEqual(NotebookFeatures(vault: vault), .off)
        try vault.write(NotebookFeatures.allOn.fileText, to: NotebookFeatures.path)
        XCTAssertEqual(NotebookFeatures(vault: vault), .allOn)
        XCTAssertTrue(try vault.scan().contains { $0.path == NotebookFeatures.path && $0.kind == .hidden },
                      "scan() must still return hidden files, because the iPhone uploads what scan() finds.")
    }
}
