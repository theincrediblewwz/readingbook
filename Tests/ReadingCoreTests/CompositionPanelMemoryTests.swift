import Foundation
import XCTest
@testable import ReadingCore

final class CompositionPanelMemoryTests: XCTestCase {
    func testMovedPeersSurviveSerializationWithoutChangingOtherWorkspaceState() throws {
        var memory = BookWorkspaceMemory(bookID: "b", sourceHash: "h")
        memory.route = "workbench"; memory.pdf = .init(page: 104, scale: 2.77)
        memory.panels["reader.companion"] = .init(origin: .init(x: 630, y: 100), collapsed: true)
        let positions = ["axis": CGPoint(x: 0.1, y: 0.3), "people": CGPoint(x: 0.6, y: 0.2)]
        CompositionPanelMemory.save(positions, viewID: "view", nodeIDs: Set(positions.keys), in: &memory)
        let copy = try JSONDecoder().decode(BookWorkspaceMemory.self, from: JSONEncoder().encode(memory)).sanitized(bookID: "b", sourceHash: "h")
        XCTAssertEqual(CompositionPanelMemory.positions(in: copy, viewID: "view", nodeIDs: Set(positions.keys)), positions)
        XCTAssertEqual(copy.pdf, memory.pdf); XCTAssertEqual(copy.panels["reader.companion"], memory.panels["reader.companion"])
        XCTAssertEqual(copy.route, "workbench")
    }
    func testViewNodeAndBookScopesStayIndependent() throws {
        var first = BookWorkspaceMemory(bookID: "a", sourceHash: "h")
        CompositionPanelMemory.save(["axis": .init(x: 0.2, y: 0.3)], viewID: "one", nodeIDs: ["axis"], in: &first)
        CompositionPanelMemory.save(["axis": .init(x: 0.6, y: 0.5)], viewID: "two", nodeIDs: ["axis"], in: &first)
        XCTAssertEqual(CompositionPanelMemory.positions(in: first, viewID: "one", nodeIDs: ["axis"])["axis"], .init(x: 0.2, y: 0.3))
        XCTAssertEqual(CompositionPanelMemory.positions(in: first, viewID: "two", nodeIDs: ["axis"])["axis"], .init(x: 0.6, y: 0.5))
        XCTAssertTrue(CompositionPanelMemory.positions(in: first.sanitized(bookID: "b", sourceHash: "h"), viewID: "one", nodeIDs: ["axis"]).isEmpty)
        XCTAssertNotEqual(try CompositionPanelMemory.key(viewID: "a.b", nodeID: "c"), try CompositionPanelMemory.key(viewID: "a", nodeID: "b.c"))
        XCTAssertLessThan(try CompositionPanelMemory.key(viewID: String(repeating: "长", count: 256), nodeID: String(repeating: "长", count: 256)).count, 256)
    }
    func testResetAndRemovedCardsOnlyClearTheirOwnPositions() {
        var memory = BookWorkspaceMemory(bookID: "b", sourceHash: "h")
        CompositionPanelMemory.save(["a": .init(x: 0.1, y: 0.2), "b": .init(x: 0.3, y: 0.4)], viewID: "one", nodeIDs: ["a", "b"], in: &memory)
        CompositionPanelMemory.save(["b": .init(x: 0.5, y: 0.6)], viewID: "other", nodeIDs: ["b"], in: &memory)
        CompositionPanelMemory.save([:], viewID: "one", nodeIDs: ["a"], in: &memory)
        XCTAssertTrue(CompositionPanelMemory.positions(in: memory, viewID: "one", nodeIDs: ["a", "b"]).isEmpty)
        XCTAssertEqual(CompositionPanelMemory.positions(in: memory, viewID: "other", nodeIDs: ["b"])["b"], .init(x: 0.5, y: 0.6))
        memory.resetLayout(); XCTAssertTrue(memory.panels.isEmpty)
    }
    func testInvalidSavedPositionsCannotMoveCardsOffscreen() throws {
        var memory = BookWorkspaceMemory(bookID: "b", sourceHash: "h")
        memory.panels[try CompositionPanelMemory.key(viewID: "v", nodeID: "bad")] = .init(origin: .init(x: -10, y: 2))
        XCTAssertTrue(CompositionPanelMemory.positions(in: memory, viewID: "v", nodeIDs: ["bad"]).isEmpty)
        CompositionPanelMemory.save(["bad": .init(x: CGFloat.infinity, y: 0)], viewID: "v", nodeIDs: ["bad"], in: &memory)
        XCTAssertTrue(memory.panels.isEmpty)
    }
}
