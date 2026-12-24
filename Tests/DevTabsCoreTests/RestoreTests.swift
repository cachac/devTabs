import CoreGraphics
import XCTest
@testable import DevTabsCore

final class RestoreTests: XCTestCase {
    let area = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    let config = Config(gap: 0, barHeight: 28, accordionPadding: 30)

    private func frames(_ tree: LayoutTree) -> [WindowID: CGRect] {
        var out: [WindowID: CGRect] = [:]
        for layout in tree.layout(in: area, config: config) {
            for item in layout.frames { out[item.window] = item.frame }
        }
        return out
    }

    /// 1 a la izquierda; a la derecha, arriba un acordeón [2, 3] con la 3 activa y abajo la 4, oculta.
    private func sampleTree() -> LayoutTree {
        let tree = LayoutTree()
        tree.insert(1, focused: nil, area: area, config: config)
        tree.insert(2, focused: 1, area: area, config: config)
        tree.insert(4, focused: 2, area: area, config: config)
        tree.toggleStack(2, area: area, config: config)
        tree.insert(3, focused: 2, area: area, config: config)
        tree.toggleAccordion(3, area: area, config: config)
        tree.setHidden(4, true)
        return tree
    }

    func testSlotsWaitHiddenAndTakeBackTheSavedShape() {
        let saved = sampleTree()
        let restored = LayoutTree(snapshot: saved.snapshot)
        restored.reserve([2: 102, 3: 103, 4: 104], keeping: [1])
        XCTAssertEqual(restored.windows, [1, 102, 103, 104])
        XCTAssertEqual(restored.hidden, [102, 103, 104])
        XCTAssertEqual(frames(restored), [1: area])

        XCTAssertTrue(restored.fill(103, with: 13))
        XCTAssertTrue(restored.fill(102, with: 12))
        XCTAssertEqual(restored.tile(containing: 13)?.mode, .accordion)
        XCTAssertEqual(restored.tile(containing: 13)?.activeWindow, 13)
        XCTAssertEqual(frames(restored)[1], frames(saved)[1])
        XCTAssertEqual(frames(restored)[12], frames(saved)[2])
        XCTAssertEqual(frames(restored)[13], frames(saved)[3])
        XCTAssertEqual(restored.hidden, [104])
    }

    func testReservingDropsWindowsWithoutSlotAndNeverFillsTwice() {
        let restored = LayoutTree(snapshot: sampleTree().snapshot)
        restored.reserve([3: 103], keeping: [1])
        XCTAssertEqual(restored.windows, [1, 103])
        XCTAssertFalse(restored.fill(103, with: 1))
        XCTAssertFalse(restored.fill(999, with: 5))
        XCTAssertTrue(restored.fill(103, with: 5))
        XCTAssertEqual(frames(restored).count, 2)
    }

    private func returned(_ app: String, _ title: String, _ key: String, floats: Bool = false) -> ReturnedWindow {
        ReturnedWindow(identity: WindowIdentity(bundleID: app, title: title), key: key, floats: floats)
    }
    private func slot(_ app: String, _ title: String, _ key: String?) -> Slot {
        Slot(identity: WindowIdentity(bundleID: app, title: title), key: key)
    }
    private func pairs(_ matches: [SlotMatch]) -> [WindowID: WindowID] {
        Dictionary(uniqueKeysWithValues: matches.map { ($0.window, $0.slot) })
    }

    func testExactSlotPrefersItsWorkspaceThenSaveOrder() {
        let slots = [100: slot("chrome", "Docs", "A#1"), 101: slot("chrome", "Mail", "A#1"), 102: slot("chrome", "Mail", "B#2"),
                     103: slot("warp", "", "A#1"), 104: slot("chrome", "Flota", nil)] as [WindowID: Slot]
        XCTAssertEqual(exactSlot(for: returned("chrome", "Mail", "A#1"), slots: slots, anywhere: true), 101)
        XCTAssertEqual(exactSlot(for: returned("chrome", "Mail", "B#2"), slots: slots, anywhere: true), 102)
        XCTAssertEqual(exactSlot(for: returned("chrome", "Mail", "C#3"), slots: slots, anywhere: true), 101)
        XCTAssertNil(exactSlot(for: returned("chrome", "Mail", "C#3"), slots: slots, anywhere: false))
        XCTAssertEqual(exactSlot(for: returned("chrome", "Flota", "A#1"), slots: slots, anywhere: false), 104)
        XCTAssertNil(exactSlot(for: returned("chrome", "Otra", "A#1"), slots: slots, anywhere: true))
        XCTAssertNil(exactSlot(for: returned("warp", "", "A#1"), slots: slots, anywhere: true))
        XCTAssertNil(exactSlot(for: returned("finder", "Docs", "A#1"), slots: slots, anywhere: true))
        XCTAssertNil(exactSlot(for: returned("chrome", "Docs", "A#1", floats: true), slots: slots, anywhere: true))
    }

    /// El reinicio del 24/12/2026: macOS abrió los 5 Warp en el mismo escritorio, varios con otro título, y los 3 Brave con uno igual.
    func testRealRestart() {
        let slots = [1: slot("warp", "loopsy", "D#2"), 2: slot("warp", "precios --inventario · JIT", "D#2"), 3: slot("warp", "flujo-loop", "D#3"),
                     4: slot("warp", "apps-espejo · crev", "D#1"), 5: slot("warp", "multiplantilla · motmot", "D#3"),
                     6: slot("brave", "crev · Loopsy - Brave - CAR", "D#1"), 7: slot("brave", "motmot · Loopsy - Brave - CAR", "C#1"),
                     8: slot("brave", "JIT · Git - Brave - CAR", "I#1"),
                     9: slot("brave", "Project Settings — Sentry - Part of group MONITORING - Brave - StorylabsCR", "C#2")] as [WindowID: Slot]
        let error = "127.0.0.1 - Network error - Brave - CAR"
        var windows: [WindowID: ReturnedWindow] = [188: returned("warp", "..Documents/Code/jit-new", "D#2"), 220: returned("warp", "..:~/Documents/Code/crev", "D#2"),
                       221: returned("warp", "../Documents/Code/motmot", "D#2"), 222: returned("warp", "flujo-loop", "D#2"),
                       223: returned("warp", "precios --inventario · JIT", "D#2"),
                       360: returned("brave", error, "C#1"), 363: returned("brave", error, "I#1"), 357: returned("brave", error, "D#1")]
        let all: [WindowID: WindowID] = [188: 1, 223: 2, 222: 3, 220: 4, 221: 5, 357: 6, 360: 7, 363: 8]
        XCTAssertEqual(pairs(matchSlots(windows, slots: slots, anywhere: true, guess: true)), all)
        // Antes de poder adivinar, sólo las que el título reconoce.
        let sure = matchSlots(windows, slots: slots, anywhere: true, guess: false)
        XCTAssertEqual(pairs(sure), all.filter { [220, 221, 222, 223].contains($0.key) })
        XCTAssertTrue(sure.allSatisfy(\.recognized))
        // La ventana de Warp que ya tomó otro título se resuelve por descarte.
        windows[221] = returned("warp", "◐ Estado de los tabs tras reinicio", "D#2")
        XCTAssertEqual(pairs(matchSlots(windows, slots: slots, anywhere: true, guess: true)), all)
    }

    func testDoesNotGuessAcrossWorkspacesWhenUnsure() {
        let slots = [1: slot("warp", "loopsy", "A#1")] as [WindowID: Slot]
        let one = [10: returned("warp", "zsh", "A#2")] as [WindowID: ReturnedWindow]
        XCTAssertEqual(pairs(matchSlots(one, slots: slots, anywhere: true, guess: true)), [10: 1])
        XCTAssertEqual(matchSlots(one, slots: slots, anywhere: true, guess: true, incomplete: ["warp"]), [])
        XCTAssertEqual(matchSlots(one, slots: slots, anywhere: false, guess: true), [])
        let two = [10: returned("warp", "zsh", "A#2"), 11: returned("warp", "vim", "A#2")] as [WindowID: ReturnedWindow]
        XCTAssertEqual(matchSlots(two, slots: slots, anywhere: true, guess: true), [])
    }

    func testFloatingWindowsOnlyTakeFloatingSlotsTheyAreRecognizedFor() {
        let slots = [1: slot("sim", "iPad (A16) – iOS 26.2", nil), 2: slot("sim", "iPhone 17 Pro – iOS 26.2", nil), 3: slot("sim", "Ajustes", "A#1")] as [WindowID: Slot]
        let windows = [10: returned("sim", "iPad (A16) – iOS 26.4", "A#1", floats: true), 11: returned("sim", "Otro", "A#1", floats: true)] as [WindowID: ReturnedWindow]
        XCTAssertEqual(pairs(matchSlots(windows, slots: slots, anywhere: true, guess: true)), [10: 1])
    }

    func testWorkspacesFollowTheDesktopPositionAfterARestart() {
        let before = ["A": [5, 9, 1127], "B": [7]]
        let after = ["A": [3, 4, 6], "B": [8]]
        XCTAssertEqual(desktopOrdinal(of: "A#1127", desktops: before), 2)
        XCTAssertEqual(desktopOrdinal(of: "a#9", desktops: before), 1)
        XCTAssertNil(desktopOrdinal(of: "B#9", desktops: before))
        XCTAssertNil(desktopOrdinal(of: "C#7", desktops: before))
        XCTAssertEqual(remappedKey("A#1127", ordinal: 2, desktops: after), "A#6")
        XCTAssertEqual(remappedKey("B#7", ordinal: 0, desktops: after), "B#8")
        XCTAssertNil(remappedKey("B#7", ordinal: 1, desktops: after))
        XCTAssertEqual(remappedKey("A#9", ordinal: 1, desktops: ["MAIN": [3, 4]]), "A#4")
    }
}
