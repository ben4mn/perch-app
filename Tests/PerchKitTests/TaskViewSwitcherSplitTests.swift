import XCTest
@testable import PerchKit

/// At a phone's width the view switcher cut "Done" in half and hid Ready to tick off the edge. Now it names
/// the first four views and puts the rest behind More, so every view can be reached.
final class TaskViewSwitcherSplitTests: XCTestCase {
    func testEveryOfferedViewIsShownOrBehindMore() {
        for wide in [false, true] {
            for ready in [false, true] {
                let offered = TaskViewKind.offered(wide: wide, ready: ready)
                let split = TaskViewKind.phoneSplit(offered)
                XCTAssertEqual(split.shown + split.more, offered, "each view once, in order")
                XCTAssertEqual(split.shown, [.today, .upcoming, .list, .calendar])
            }
        }
        let split = TaskViewKind.phoneSplit(TaskViewKind.offered(wide: false, ready: true))
        XCTAssertEqual(split.more, [.done, .ready])
    }
}
