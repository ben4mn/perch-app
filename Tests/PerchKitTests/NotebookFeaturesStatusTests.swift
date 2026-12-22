import XCTest
@testable import PerchKit
@testable import PerchUI

/// Settings, Trash and moving: one line of status, never something that looks like a switch.
final class NotebookFeaturesStatusTests: XCTestCase {
    func testTheStatusSaysWhatTheSwitchIsForEveryDevice() {
        XCTAssertEqual(NotebookFeaturesSettings.status(.off).text, "Trash and moving are off on every device.")
        XCTAssertEqual(NotebookFeaturesSettings.status(.allOn).text, "Trash and moving are on for every device.")
        XCTAssertEqual(NotebookFeaturesSettings.status(NotebookFeatures(trash: true, move: false)).text, "The trash is on and moving is off, for every device.")
        XCTAssertEqual(NotebookFeaturesSettings.status(NotebookFeatures(trash: false, move: true)).text, "Moving is on and the trash is off, for every device.")
    }

    func testEachStateHasItsOwnIcon() {
        let symbols = [NotebookFeatures.off, .allOn, NotebookFeatures(trash: true, move: false)].map { NotebookFeaturesSettings.status($0).symbol }
        XCTAssertEqual(Set(symbols).count, 3)
        XCTAssertFalse(NotebookFeaturesSettings.status(.off).isOn)
        XCTAssertTrue(NotebookFeaturesSettings.status(.allOn).isOn)
    }
}
