import Foundation
import XCTest
@testable import DevTabsCore

final class LayoutHistoryTests: XCTestCase {
    /// Segundos desde las 01:09:00 del 24/12/2026.
    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_798_096_140 + seconds) }
    private func layout(_ history: LayoutHistory, notice: TimeInterval) -> String? {
        history.layout(before: history.closingStart(notice: at(notice))).map { String(decoding: $0.data, as: UTF8.self) }
    }

    /// Los tiempos reales de ese reinicio: diez minutos antes se cerraron otras apps, y el aviso llegó 14 s después de ego lite.
    func testRealRestartKeepsWhatWasThereBeforeAppsStartedClosing() {
        var history = LayoutHistory()
        history.save(Data("con simulador".utf8), at: at(-700))
        history.windowClosed(of: "sim", at: at(-567.2))
        history.save(Data("completa".utf8), at: at(-567.1))
        history.appClosed("sim", at: at(-567))
        history.appClosed("ide", at: at(-562))
        history.windowClosed(of: "ego", at: at(17.52))
        history.save(Data("sin ego".utf8), at: at(17.53))
        history.appClosed("ego", at: at(17.9))
        history.appClosed("compass", at: at(18.7))
        history.windowClosed(of: "brave", at: at(22.05))
        history.save(Data("sin un brave".utf8), at: at(22.06))
        history.windowClosed(of: "brave", at: at(28.2))
        history.appClosed("brave", at: at(28.3))
        history.windowClosed(of: "warp", at: at(29.5))
        history.save(Data("casi vacía".utf8), at: at(29.6))
        for (app, second) in [("warp", 30.4), ("quicktime", 30.4), ("finder", 31.2)] { history.appClosed(app, at: at(second)) }
        XCTAssertEqual(history.closingStart(notice: at(31.23)), at(17.52))
        XCTAssertEqual(layout(history, notice: 31.23), "completa")
    }

    func testWindowsTheUserClosedAreNotPartOfTheShutdown() {
        var history = LayoutHistory()
        history.save(Data("vieja".utf8), at: at(0))
        history.windowClosed(of: "sim", at: at(80))
        history.save(Data("actual".utf8), at: at(80.1))
        history.appClosed("finder", at: at(100))
        XCTAssertEqual(layout(history, notice: 100.1), "actual")
        XCTAssertEqual(LayoutHistory().closingStart(notice: at(5)), at(5))
    }

    func testKeepsTheLayoutThatWasValidLongAgo() {
        var history = LayoutHistory()
        history.save(Data("a".utf8), at: at(0))
        history.save(Data("b".utf8), at: at(1000))
        history.save(Data("c".utf8), at: at(2000))
        XCTAssertNil(history.layout(before: at(999)))
        XCTAssertEqual(history.layout(before: at(1999)).map { String(decoding: $0.data, as: UTF8.self) }, "b")
    }
}
