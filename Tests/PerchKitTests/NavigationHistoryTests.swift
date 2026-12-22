import XCTest
@testable import PerchKit

/// Back and forward in the Mac window: where the main pane has been.
final class NavigationHistoryTests: XCTestCase {
    private let a = PanePlace.file("Personal/A.md")
    private let b = PanePlace.file("Personal/B.md")
    private let c = PanePlace.file("Work/C.md")
    private let today = PanePlace.tasks(.today)

    func testVisitsGoOnTheBackList() {
        var history = NavigationHistory<PanePlace>()
        XCTAssertFalse(history.canGoBack)
        history.visit(today)
        history.visit(a)
        history.visit(b)
        XCTAssertEqual(history.current, b)
        XCTAssertEqual(history.back, [today, a])
        XCTAssertTrue(history.canGoBack)
        XCTAssertFalse(history.canGoForward)
    }

    func testBackAndForward() {
        var history = NavigationHistory<PanePlace>()
        [today, a, b].forEach { history.visit($0) }
        XCTAssertEqual(history.goBack(), a)
        XCTAssertEqual(history.goBack(), today)
        XCTAssertNil(history.goBack())
        XCTAssertEqual(history.current, today)
        XCTAssertEqual(history.goForward(), a)
        XCTAssertEqual(history.goForward(), b)
        XCTAssertNil(history.goForward())
        XCTAssertEqual(history.current, b)
    }

    func testANewVisitAfterGoingBackDropsTheForwardList() {
        var history = NavigationHistory<PanePlace>()
        [today, a, b].forEach { history.visit($0) }
        history.goBack()
        history.visit(c)
        XCTAssertEqual(history.back, [today, a])
        XCTAssertEqual(history.current, c)
        XCTAssertFalse(history.canGoForward)
    }

    func testNoConsecutiveDuplicates() {
        var history = NavigationHistory<PanePlace>()
        history.visit(a)
        history.visit(a)
        history.visit(a)
        XCTAssertEqual(history.back, [])
        history.visit(b)
        history.visit(b)
        XCTAssertEqual(history.back, [a])
    }

    func testTheListIsCapped() {
        var history = NavigationHistory<PanePlace>(limit: 100)
        for index in 0..<250 { history.visit(.file("N/\(index).md")) }
        XCTAssertEqual(history.back.count, 100)
        XCTAssertEqual(history.back.first, .file("N/149.md"))
        XCTAssertEqual(history.current, .file("N/249.md"))
        for _ in 0..<150 { history.goBack() }
        XCTAssertEqual(history.forward.count, 100)
    }

    func testReplacingTheCurrentPlaceAddsNothing() {
        // A rename, a move or a delete: the pane follows the file, and Back still goes where it went before.
        var history = NavigationHistory<PanePlace>()
        [today, a].forEach { history.visit($0) }
        history.replace(b)
        XCTAssertEqual(history.back, [today])
        XCTAssertEqual(history.current, b)
        // Replacing with the place just behind it would make two in a row: they become one.
        history.replace(today)
        XCTAssertEqual(history.back, [])
        XCTAssertEqual(history.current, today)
    }

    func testSeedingGivesAStartOnlyOnce() {
        var history = NavigationHistory<PanePlace>()
        history.seed(today)
        history.seed(a)
        XCTAssertEqual(history.current, today)
        history.seed(nil)
        XCTAssertEqual(history.current, today)
    }

    func testARenameIsFollowedEverywhere() {
        var history = NavigationHistory<PanePlace>()
        [a, today, c, b].forEach { history.visit($0) }
        history.goBack()
        history.renamed(from: "Personal/A.md", to: "Personal/Z.md")
        history.renamed(from: "Personal", to: "Home")
        XCTAssertEqual(history.back, [.file("Home/Z.md"), today])
        XCTAssertEqual(history.current, c)
        XCTAssertEqual(history.forward, [.file("Home/B.md")])
    }

    func testARenameThatMakesTwoInARowLeavesOne() {
        var history = NavigationHistory<PanePlace>()
        [a, b].forEach { history.visit($0) }
        history.renamed(from: "Personal/A.md", to: "Personal/B.md")
        XCTAssertEqual(history.back, [])
        XCTAssertEqual(history.current, b)
    }

    func testFilesThatAreGoneAreDropped() {
        var history = NavigationHistory<PanePlace>()
        [a, .folder("Old"), today, b, c].forEach { history.visit($0) }
        history.goBack()
        // B is the current place; A and the folder Old are gone, and so is C ahead.
        let files = [VaultFile(path: "Personal/B.md"), VaultFile(path: "Work/Other.md")]
        history.prune(keeping: files)
        XCTAssertEqual(history.back, [today])
        XCTAssertEqual(history.current, b)
        XCTAssertEqual(history.forward, [])
    }

    func testDroppingMakesNoTwoInARow() {
        var history = NavigationHistory<PanePlace>()
        [today, a, today, b].forEach { history.visit($0) }
        history.prune(keeping: [VaultFile(path: "Personal/B.md")])
        XCTAssertEqual(history.back, [today])
        XCTAssertEqual(history.current, b)
    }

    func testTheCurrentPlaceGoingLeavesBackWorking() {
        var history = NavigationHistory<PanePlace>()
        [today, a].forEach { history.visit($0) }
        history.prune(keeping: [VaultFile(path: "Work/C.md")])
        XCTAssertNil(history.current)
        XCTAssertEqual(history.goBack(), today)
        XCTAssertEqual(history.current, today)
        XCTAssertFalse(history.canGoForward)
    }

    func testFoldersStayWhileAnythingIsInThem() {
        var history = NavigationHistory<PanePlace>()
        [.folder(""), .folder("Personal"), .folder("Personal/Daily"), today].forEach { history.visit($0) }
        history.prune(keeping: [VaultFile(path: "Personal/Daily/2026-12-16.md")])
        XCTAssertEqual(history.back, [.folder(""), .folder("Personal"), .folder("Personal/Daily")])
    }
}
