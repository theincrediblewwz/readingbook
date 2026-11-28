import Foundation
import XCTest
@testable import ReadingCore

final class FloatingWindowOrderTests: XCTestCase {
    func testAnyExposedWindowCanRiseWithoutChangingItsFrame() {
        var order = FloatingWindowOrder(); order.reconcile(["axis", "companion", "progress"])
        let frames = ["axis": CGRect(x: 10, y: 50, width: 600, height: 300),
                      "companion": CGRect(x: 450, y: 70, width: 400, height: 600),
                      "progress": CGRect(x: 100, y: 300, width: 300, height: 200)]
        XCTAssertEqual(order.frontmost(at: .init(x: 150, y: 330), frames: frames), "progress")
        XCTAssertEqual(order.frontmost(at: .init(x: 200, y: 100), frames: frames), "axis")
        XCTAssertTrue(order.activate("axis"))
        XCTAssertEqual(order.frontmost(at: .init(x: 150, y: 330), frames: frames), "axis")
        XCTAssertEqual(order.frontmost(at: .init(x: 550, y: 200), frames: frames), "axis")
        XCTAssertEqual(frames["axis"], CGRect(x: 10, y: 50, width: 600, height: 300))
    }
    func testRepeatingClickOrEmptyMapDoesNotChurnOrder() {
        var order = FloatingWindowOrder(); order.reconcile(["a", "b"])
        XCTAssertFalse(order.activate("b")); XCTAssertFalse(order.activate("missing"))
        XCTAssertEqual(order.ids, ["a", "b"])
        XCTAssertNil(order.frontmost(at: .init(x: CGFloat.nan, y: 5), frames: ["a": .init(x: 0, y: 0, width: 500, height: 500)]))
        XCTAssertNil(order.frontmost(at: .init(x: 900, y: 5), frames: ["a": .init(x: 0, y: 0, width: 500, height: 500)]))
    }
    func testReconcileKeepsUserOrderAndReopenedWindowRises() {
        var order = FloatingWindowOrder(); order.reconcile(["a", "b", "c"]); order.activate("a")
        order.reconcile(["a", "b", "c"]); XCTAssertEqual(order.ids, ["b", "c", "a"])
        order.reconcile(["a", "b"]); XCTAssertEqual(order.ids, ["b", "a"])
        order.reconcile(["a", "b", "c"]); XCTAssertEqual(order.ids, ["b", "a", "c"])
        order.reconcile([]); XCTAssertTrue(order.ids.isEmpty)
    }
    func testRoundedCornersAndHiddenSurfaceAreNotHitTargets() {
        var order = FloatingWindowOrder(); order.reconcile(["a", "b"])
        let frames = ["a": CGRect(x: 0, y: 0, width: 200, height: 200), "b": CGRect(x: 50, y: 50, width: 200, height: 200)]
        XCTAssertEqual(order.frontmost(at: .init(x: 50, y: 50), frames: frames), "a")
        XCTAssertEqual(order.frontmost(at: .init(x: 80, y: 55), frames: frames), "b")
        XCTAssertEqual(order.frontmost(at: .init(x: 100, y: 100), frames: ["a": frames["a"]!]), "a")
    }
    func testRegistryIsBoundedAndDuplicateIDsDoNotDuplicateWindows() {
        var order = FloatingWindowOrder(); order.reconcile(["", "a", "a", String(repeating: "x", count: 513)] + (0..<400).map(String.init))
        XCTAssertEqual(order.ids.count, 256); XCTAssertEqual(Set(order.ids).count, 256)
        XCTAssertEqual(order.ids.first, "a")
    }
}
