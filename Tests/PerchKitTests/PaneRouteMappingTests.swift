import XCTest
@testable import PerchKit
@testable import PerchUI

/// Every task view, the Done view included, is a place Back and Forward can return to.
final class PaneRouteMappingTests: XCTestCase {
    func testEveryTaskViewRoundTripsThroughAPlace() {
        let routes: [Route] = [.today, .upcoming, .list, .calendar, .board, .ready, .done, .week, .search, .insights, .activity, .settings]
        for route in routes {
            let place = PanePlace(route)
            XCTAssertNotNil(place, "\(route) has no place")
            XCTAssertEqual(place.flatMap(Route.init), route, "\(route) does not come back from its place")
        }
        XCTAssertEqual(PanePlace(.done), .tasks(.done))
    }
}
