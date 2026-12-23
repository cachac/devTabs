import Foundation
import XCTest
@testable import DevTabsCore

final class ClosedFloatTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let phone = WindowIdentity(bundleID: "sim", title: "iPhone")

    private func closed(_ identity: WindowIdentity) -> ClosedFloat {
        ClosedFloat(identity: identity, process: 10, place: FreePlace(workspace: "A#1", frame: .zero, on: .zero), closedAt: now)
    }

    func testReturnsOnlyWhenItsAppReopens() {
        XCTAssertTrue(closed(phone).matches(phone, process: 11, at: now.addingTimeInterval(1)))
        XCTAssertFalse(closed(phone).matches(phone, process: 10, at: now.addingTimeInterval(1)))
        XCTAssertFalse(closed(phone).matches(WindowIdentity(bundleID: "sim", title: "iPad"), process: 11, at: now))
        XCTAssertFalse(closed(phone).matches(WindowIdentity(bundleID: "otra", title: "iPhone"), process: 11, at: now))
        let untitled = WindowIdentity(bundleID: "sim", title: "")
        XCTAssertFalse(closed(untitled).matches(untitled, process: 11, at: now))
    }

    func testExpires() {
        XCTAssertTrue(closed(phone).matches(phone, process: 11, at: now.addingTimeInterval(299)))
        XCTAssertFalse(closed(phone).matches(phone, process: 11, at: now.addingTimeInterval(301)))
    }

    func testComesBackBetweenTheSameWindows() {
        func place(_ workspace: String, _ order: Int) -> FreePlace {
            FreePlace(workspace: workspace, frame: .zero, on: .zero, order: order)
        }
        var places = openOrder(1, in: "A#1", places: [1: place("A#1", 0), 2: place("A#1", 1), 3: place("B#2", 1)])
        places[9] = place("A#1", 1)
        XCTAssertEqual(backToFront(places, in: "A#1"), [2, 9, 1])
        XCTAssertEqual(places[3]?.order, 1)
    }
}
