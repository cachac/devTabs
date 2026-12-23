import XCTest
@testable import DevTabsCore

final class FloatingNoticeTests: XCTestCase {
    func testNoticeCountsWindowsAndNamesEachAppOnce() {
        XCTAssertNil(floatingNotice(apps: []))
        XCTAssertEqual(floatingNotice(apps: ["ego lite"]), "1 ventana flotando: ego lite\n⌃⌘G acomoda la que tiene el foco")
        XCTAssertEqual(floatingNotice(apps: ["Simulator", "Calculator", "Simulator"]),
                       "3 ventanas flotando: Simulator, Calculator\n⌃⌘G acomoda la que tiene el foco")
    }
}
