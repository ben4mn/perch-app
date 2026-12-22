import XCTest
@testable import PerchKit
@testable import PerchUI

/// Links into Perch: `perch://today` and `perch://task/<id>`. The iPhone's widgets use them, and on the Mac
/// other apps do (a Stream Deck app opening the task it shows, say).
final class PerchLinkTests: XCTestCase {
    func testReadsTaskAndTodayLinks() {
        XCTAssertEqual(PerchLink(url: URL(string: "perch://task/td6EXAMPLE0000000")!), .task(id: "td6EXAMPLE0000000"))
        XCTAssertEqual(PerchLink(url: URL(string: "perch://task/tq7k2mxp")!), .task(id: "tq7k2mxp"))
        XCTAssertEqual(PerchLink(url: URL(string: "perch://today")!), .today)
        // The scheme and the host are not case-sensitive; the task ID is.
        XCTAssertEqual(PerchLink(url: URL(string: "PERCH://Task/tAbC123")!), .task(id: "tAbC123"))
        // Anything after the ID is ignored.
        XCTAssertEqual(PerchLink(url: URL(string: "perch://task/tq7k2mxp?from=deck")!), .task(id: "tq7k2mxp"))
        XCTAssertEqual(PerchLink(url: URL(string: "perch://task/tq7k2mxp/")!), .task(id: "tq7k2mxp"))
    }

    func testRefusesLinksThatAreNotOneTask() {
        for text in ["perch://task", "perch://task/", "perch://task/a%2Fb", "perch://task/..", "perch://task/a.b",
                     "perch://note/tq7k2mxp", "https://perch.example/task/tq7k2mxp", "perch:task/tq7k2mxp"] {
            XCTAssertNil(PerchLink(url: URL(string: text)!), text)
        }
        XCTAssertNil(PerchLink(url: URL(string: "perch://task/" + String(repeating: "a", count: 65))!), "an ID longer than any task's")
    }

    func testTheMacAppClaimsTheScheme() throws {
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Apps/Mac/Resources/Info.plist")
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        let types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
        XCTAssertTrue(types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains(PerchLink.scheme) == true },
                      "the Mac app must declare perch:// or macOS never hands it the links")
    }

    func testMakesTheLinksItReads() {
        XCTAssertEqual(PerchLink.task(id: "tq7k2mxp").url.absoluteString, "perch://task/tq7k2mxp")
        XCTAssertEqual(PerchLink.today.url.absoluteString, "perch://today")
        for link in [PerchLink.task(id: "td6EXAMPLE0000000"), .today] { XCTAssertEqual(PerchLink(url: link.url), link) }
    }
}

/// What a link does once Perch has it.
@MainActor
final class PerchLinkOpenTests: XCTestCase {
    private var root: URL!
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-link-" + UUID().uuidString)
        suite = "perch-link-" + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try Vault(root: root).write("---\nid: tper0001\ntitle: Water plants\nstatus: open\ndue: 2026-11-16\n---\n",
                                    to: "Personal/Tasks/Water plants tper0001.md")
        try Vault(root: root).write("# Bread\n", to: "Personal/Cooking/Bread.md")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    private func openModel() async -> AppModel {
        let model = AppModel(supportDirectory: root.appendingPathComponent(".support"), navigationDefaults: defaults, savesNavigation: false, configuration: .ownersAreas)
        model.open(root: root, engine: nil)
        await model.reload(force: true)
        return model
    }

    func testATaskLinkOpensThatTask() async {
        let model = await openModel()
        XCTAssertTrue(model.open(.task(id: "tper0001")))
        XCTAssertEqual(model.selectedTaskID, "tper0001")
        model.close()
    }

    func testAnUnknownTaskLeavesEverythingAsItWas() async {
        let model = await openModel()
        model.route = .folder("Personal/Cooking")
        XCTAssertFalse(model.open(.task(id: "tnothere")))
        XCTAssertNil(model.selectedTaskID)
        XCTAssertEqual(model.route, .folder("Personal/Cooking"))
        model.close()
    }

    func testATaskLinkBeforeTheNotebookHasLoadedIsKeptForIt() {
        // A link can start Perch, and arrive before the notebook is read. The task panel finds it once it is.
        let model = AppModel(supportDirectory: root.appendingPathComponent(".support"), navigationDefaults: defaults, savesNavigation: false, configuration: .ownersAreas)
        XCTAssertTrue(model.open(.task(id: "tper0001")))
        XCTAssertEqual(model.selectedTaskID, "tper0001")
    }

    func testTheTodayLinkShowsTodayInEveryArea() async {
        let model = await openModel()
        model.setScope("Personal")
        model.route = .folder("Personal/Cooking")
        XCTAssertTrue(model.open(.today))
        XCTAssertEqual(model.section, .tasks)
        XCTAssertEqual(model.taskView, .today)
        XCTAssertNil(model.taskScope)
        model.close()
    }
}
