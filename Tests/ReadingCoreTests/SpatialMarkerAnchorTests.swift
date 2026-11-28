import Foundation
import XCTest
@testable import ReadingCore

final class SpatialMarkerAnchorTests: XCTestCase {
    private func point(_ id: String, _ x: Double, _ y: Double) -> SpatialMarkerScreenPoint {
        .init(seed: .init(id: id, objectID: id, title: "记录" + id,
            coordinate: .init(latitude: 30, longitude: 110 + x / 10_000), assetID: "water"), x: x, y: y)
    }
    func testSelectingAMarkerDoesNotUndoAnInvisibleCollisionOffset() throws {
        let input = [point("a", 100, 100), point("b", 160, 100)]
        let before = SpatialMarkerPacking.layout(input, width: 800, height: 600, selectedObjectIDs: ["a"])
        let after = SpatialMarkerPacking.layout(input, width: 800, height: 600, selectedObjectIDs: ["b"])
        let unselected = try XCTUnwrap(before.nodes.first { $0.id == "b" })
        let selected = try XCTUnwrap(after.nodes.first { $0.id == "b" })
        XCTAssertEqual(unselected.coordinate, selected.coordinate)
        XCTAssertEqual(unselected.offsetY, 0, "不能为了避开另一条标签，把实际图标从路线端点挪走")
        XCTAssertEqual(selected.offsetY, unselected.offsetY, "点击后不应跳回另一处屏幕位置")
        XCTAssertEqual(selected.offsetX, unselected.offsetX)
    }
    func testSelectedLabelNearRightEdgeDoesNotPullItsMarkerAwayFromItsCoordinate() throws {
        let input = [point("edge", 780, 200)]
        let before = SpatialMarkerPacking.layout(input, width: 800, height: 600)
        let after = SpatialMarkerPacking.layout(input, width: 800, height: 600, selectedObjectIDs: ["edge"])
        let first = try XCTUnwrap(before.nodes.first), last = try XCTUnwrap(after.nodes.first)
        XCTAssertEqual(first.offsetX, 0); XCTAssertEqual(last.offsetX, 0)
        XCTAssertEqual(first.offsetY, last.offsetY); XCTAssertEqual(first.coordinate, last.coordinate)
        XCTAssertTrue(last.titleOnLeading)
        XCTAssertEqual(780 - last.glyphCenterX + last.annotationWidth, 799)
    }
    func testAnnotationGlyphCenterStaysFixedWhenLabelSizeAndSideChange() throws {
        for x in [10.0, 400, 780] {
            let input = [point("a", x, 200)]
            for selected in [Set<String>(), Set(["a"])] {
                let node = try XCTUnwrap(SpatialMarkerPacking.layout(input, width:800,height:600,selectedObjectIDs:selected).nodes.first)
                let anchorX = node.glyphCenterX / node.annotationWidth - node.offsetX / node.annotationWidth
                let frameX = x - anchorX * node.annotationWidth
                XCTAssertEqual(frameX + node.glyphCenterX, x)
                XCTAssertEqual(node.offsetY,0)
            }
        }
        // Deliberate group/fan displacement still needs its visible tether;
        // these are not ordinary individual geographical markers.
        let groups = SpatialMarkerPacking.layout([point("a",100,150),point("b",102,150),point("c",164,150),point("d",166,150)],width:800,height:600)
        XCTAssertTrue(groups.nodes.allSatisfy(\.isGroup))
        XCTAssertGreaterThanOrEqual(abs(groups.nodes[1].offsetY - groups.nodes[0].offsetY),44)
    }
}
