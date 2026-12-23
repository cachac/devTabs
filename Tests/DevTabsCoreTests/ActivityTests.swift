import CoreGraphics
import XCTest
@testable import DevTabsCore

final class ActivityTests: XCTestCase {
    let area = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    let config = Config(gap: 0, barHeight: 28, accordionPadding: 30)

    func testSummaryShowsSplitsStacksAndHiddenWindows() {
        let tree = LayoutTree()
        XCTAssertEqual(tree.summary, "")
        tree.insert(1, focused: nil, area: area, config: config)
        tree.insert(2, focused: 1, area: area, config: config)
        XCTAssertEqual(tree.summary, "h0.5(1, 2)")
        tree.toggleStack(2, area: area, config: config)
        tree.insert(3, focused: 2, area: area, config: config)
        tree.setHidden(1, true)
        XCTAssertEqual(tree.summary, "h0.5(~1, tabs[2 *3])")
        tree.toggleAccordion(3, area: area, config: config)
        tree.enabled = false
        XCTAssertTrue(tree.summary.hasPrefix("apagado h0.5(~1, acordeón:"))
    }

    func testOnlyChangedWorkspacesAreListed() {
        let changes = layoutChanges(from: ["A/1": "1", "A/2": "2", "B/1": "3"], to: ["A/1": "1", "A/2": "h0.5(2, 4)", "C/1": "5"])
        XCTAssertEqual(Set(changes.keys), ["A/2", "B/1", "C/1"])
        XCTAssertEqual(changes["A/2"], ActivityEvent.Change(before: "2", after: "h0.5(2, 4)"))
        XCTAssertEqual(changes["B/1"]?.after, "")
        XCTAssertEqual(changes["C/1"]?.before, "")
    }

    func testEachEventIsOneLine() throws {
        var event = ActivityEvent(time: Date(timeIntervalSince1970: 1.5), action: "mover", source: .shortcut, detail: ["dirección": "left"])
        event.window = ActivityEvent.Window(id: 7, app: "app", title: "dos\nlíneas")
        let text = String(decoding: try event.line(), as: UTF8.self)
        XCTAssertEqual(text.filter { $0 == "\n" }.count, 1)
        XCTAssertTrue(text.hasSuffix("}\n"))
        XCTAssertTrue(text.contains("\"time\":\"1970-01-01T00:00:01.500Z\""))
        XCTAssertTrue(text.contains("\"source\":\"atajo\""))
    }

    func testOnlyOldActivityFilesExpire() {
        let names = ["actividad-2026-12-07.jsonl", "actividad-2026-12-08.jsonl", "actividad-2026-12-22.jsonl", "otro.jsonl", "actividad-a.jsonl"]
        XCTAssertEqual(expiredActivityFiles(names, before: "2026-12-08"), ["actividad-2026-12-07.jsonl"])
    }
}
