import CoreGraphics
import XCTest
@testable import DevTabsCore

final class FreePlaceTests: XCTestCase {
    let display = CGRect(x: 2560, y: 0, width: 2560, height: 1440)

    func testPlaceFollowsItsMonitor() {
        let place = FreePlace(workspace: "A#1", frame: CGRect(x: 3067, y: 5, width: 2045, height: 1432), on: display)
        XCTAssertEqual(place.rect(on: display), CGRect(x: 3067, y: 5, width: 2045, height: 1432))
        XCTAssertEqual(place.rect(on: CGRect(x: 0, y: 100, width: 2560, height: 1440)), CGRect(x: 507, y: 105, width: 2045, height: 1432))
    }

    func testPartlyHiddenWindowsStayAndLostOnesComeBack() {
        let partly = FreePlace(workspace: "A#1", frame: CGRect(x: 4900, y: 300, width: 800, height: 600), on: display)
        XCTAssertEqual(partly.rect(on: display).minX, 4900)
        let small = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(partly.rect(on: small), CGRect(x: 1120, y: 300, width: 800, height: 600))
    }

    func testBackToFrontOrder() {
        func place(_ workspace: String, _ order: Int) -> FreePlace {
            FreePlace(workspace: workspace, frame: .zero, on: .zero, order: order)
        }
        let places: [WindowID: FreePlace] = [1: place("A#1", 1), 2: place("A#1", 2), 3: place("A#1", 0), 4: place("B#2", 0)]
        XCTAssertEqual(backToFront(places, in: "A#1"), [2, 1, 3])
    }
}
