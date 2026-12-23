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

    func testBestSlotPrefersTitleThenWorkspaceThenSaveOrder() {
        func chrome(_ title: String) -> WindowIdentity { WindowIdentity(bundleID: "com.google.Chrome", title: title) }
        let slots: [WindowID: Slot] = [
            100: Slot(identity: chrome("Docs"), key: "A#1"),
            101: Slot(identity: chrome("Mail"), key: "A#1"),
            102: Slot(identity: chrome("Mail"), key: "B#2"),
            103: Slot(identity: WindowIdentity(bundleID: "dev.warp.Warp-Stable", title: "~"), key: nil),
            104: Slot(identity: chrome("Flota"), key: nil),
        ]
        XCTAssertEqual(bestSlot(for: chrome("Mail"), in: "A#1", slots: slots), 101)
        XCTAssertEqual(bestSlot(for: chrome("Mail"), in: "B#2", slots: slots), 102)
        XCTAssertEqual(bestSlot(for: chrome("Otra"), in: "A#1", slots: slots), 100)
        XCTAssertEqual(bestSlot(for: chrome("Flota"), in: "A#1", slots: slots), 104)
        XCTAssertEqual(bestSlot(for: chrome("Otra"), in: "C#3", slots: slots), 104)
        XCTAssertNil(bestSlot(for: WindowIdentity(bundleID: "com.apple.finder", title: "Docs"), in: "A#1", slots: slots))
    }

    func testAnotherWorkspaceOnlyCountsWithTheSameTitle() {
        func warp(_ title: String) -> WindowIdentity { WindowIdentity(bundleID: "dev.warp.Warp-Stable", title: title) }
        let slots: [WindowID: Slot] = [
            100: Slot(identity: warp("gallito"), key: "A#1"),
            101: Slot(identity: warp("flujo"), key: "A#3"),
            102: Slot(identity: warp(""), key: "A#3"),
        ]
        XCTAssertNil(bestSlot(for: warp("flujo"), in: "A#2", slots: slots))
        XCTAssertEqual(bestSlot(for: warp("flujo"), in: "A#2", slots: slots, anywhere: true), 101)
        XCTAssertEqual(bestSlot(for: warp("flujo"), in: "A#1", slots: slots, anywhere: true), 101)
        XCTAssertNil(bestSlot(for: warp("otra"), in: "A#2", slots: slots, anywhere: true))
        XCTAssertNil(bestSlot(for: warp(""), in: "A#2", slots: slots, anywhere: true))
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
