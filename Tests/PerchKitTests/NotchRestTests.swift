import PerchKit
@testable import PerchUI
import XCTest

/// Mission Control shrinks every transient window, the notch's too, around the window's own center. The
/// notch's window is the open panel's size, so a closed notch drawn in it slid down off the hardware notch
/// and shrank, then sprang back: a partial three-finger swipe was enough. The hardware notch is already
/// black, so once the closed notch has come to rest Perch draws nothing, and there is nothing to move.
final class NotchRestTests: XCTestCase {
    func testTheShapeGoesOnlyOnceTheClosedNotchHasSettled() {
        XCTAssertFalse(NotchRest.drawsShape(closedAndStill: true, hasHardwareNotch: true, settled: true), "at rest the hardware notch shows itself")
        XCTAssertTrue(NotchRest.drawsShape(closedAndStill: true, hasHardwareNotch: true, settled: false), "still springing back into the notch")
        XCTAssertTrue(NotchRest.drawsShape(closedAndStill: false, hasHardwareNotch: true, settled: true), "open, swollen, timing or asking")
    }

    func testAScreenWithoutANotchKeepsDrawing() {
        // There the closed shape is nothing at rest and a sliver under the pointer; nothing stands in for it.
        XCTAssertTrue(NotchRest.drawsShape(closedAndStill: true, hasHardwareNotch: false, settled: true))
    }

    /// Hiding the shape before a movement back into the notch has finished would cut it off part-way.
    func testTheDelayOutlastsEveryMovementBackIntoTheNotch() {
        for level in [NotchMotionLevel.full, .subtle] {
            for move in Motion.notchMovesIntoRest {
                let settles = Motion.notchCurve(move, level: level).settlingTime(tolerance: 0.002)
                XCTAssertGreaterThan(Motion.notchRestDelay, settles, "\(move) at \(level) settles after \(settles) s")
            }
        }
        XCTAssertLessThan(Motion.notchRestDelay, 1.5, "a closed notch shouldn't wait long to step aside")
    }

    func testEveryWayBackToRestIsCounted() {
        XCTAssertEqual(Set(Motion.notchMovesIntoRest.map { "\($0)" }), ["close", "peek", "live", "promptAway"])
    }
}
