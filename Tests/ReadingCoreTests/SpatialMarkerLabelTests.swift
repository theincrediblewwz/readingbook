import Foundation
import XCTest
@testable import ReadingCore

final class SpatialMarkerLabelTests: XCTestCase {
    private func point(_ id: String, _ x: Double, _ y: Double) -> SpatialMarkerScreenPoint {
        .init(seed: .init(id: id, objectID: id, title: "记录" + id,
            coordinate: .init(latitude: 30 + y / 10_000, longitude: 110 + x / 10_000), assetID: "water"), x: x, y: y)
    }
    func testSelectedLabelAvoidsANeighborWithoutMovingEitherGlyph() throws {
        let points = [point("a", 400, 300), point("b", 455, 300)]
        let result = SpatialMarkerPacking.layout(points, width: 900, height: 600, selectedObjectIDs: ["a"])
        let chosen = try XCTUnwrap(result.nodes.first { $0.id == "a" })
        XCTAssertTrue(chosen.showsTitle)
        XCTAssertTrue(chosen.titleOnLeading, "右侧有真实图标时，文字应向空闲左侧展开")
        XCTAssertTrue(result.nodes.allSatisfy { $0.offsetX == 0 && $0.offsetY == 0 })
    }
    func testOrdinaryTitleCannotCoverAGlyphThatWasVisitedLater() throws {
        let points = [point("a", 100, 300), point("b", 160, 300)]
        let result = SpatialMarkerPacking.layout(points, width: 900, height: 600, showTitles: true)
        let first = try XCTUnwrap(result.nodes.first { $0.id == "a" })
        XCTAssertFalse(first.showsTitle && !first.titleOnLeading, "不能只避让已遍历图标，而遮住稍后遍历的邻居")
        XCTAssertEqual(result.nodes.count, 2)
        XCTAssertTrue(result.nodes.allSatisfy { $0.offsetX == 0 && $0.offsetY == 0 })
    }
    func testSelectedLabelCanUseVerticalSpaceAndKeepsItsAnchor() throws {
        for (y, expected) in [(300.0, SpatialMarkerTitlePlacement.above), (20.0, .below)] {
            let points = [point("a", 400, y), point("b", 455, y), point("c", 345, y)]
            let result = SpatialMarkerPacking.layout(points, width: 900, height: 600, selectedObjectIDs: ["a"])
            let node = try XCTUnwrap(result.nodes.first { $0.id == "a" })
            XCTAssertTrue(node.showsTitle)
            XCTAssertEqual(node.titlePlacement, expected)
            XCTAssertEqual(node.annotationHeight, 76)
            let anchorY = (node.glyphCenterY - node.offsetY) / node.annotationHeight
            XCTAssertEqual(y - anchorY * node.annotationHeight + node.glyphCenterY, y)
            XCTAssertEqual(node.offsetX, 0); XCTAssertEqual(node.offsetY, 0)
        }
    }
    func testNoRoomSuppressesOnlyInlineTextAndRetainsRecordAndSelection() throws {
        let points = [point("a", 400, 300), point("b", 455, 300), point("c", 345, 300), point("d", 400, 260), point("e", 400, 340)]
        let result = SpatialMarkerPacking.layout(points, width: 900, height: 600, selectedObjectIDs: ["a"])
        let node = try XCTUnwrap(result.nodes.first { $0.id == "a" })
        XCTAssertFalse(node.showsTitle)
        XCTAssertTrue(node.isSelected)
        XCTAssertEqual(node.title, "记录a")
        XCTAssertEqual(Set(result.nodes.flatMap(\.members).map(\.id)), Set(points.map { $0.seed.id }))
        XCTAssertTrue(result.nodes.allSatisfy { $0.offsetX == 0 && $0.offsetY == 0 })
    }

    func testCoincidentMembersCanUseSpaceOutsideTheirOwnFanFrames() throws {
        let points = [point("a", 400, 300), point("b", 400, 300), point("c", 400, 300)]
        let expanded = SpatialMarkerPacking.layout(points, width: 900, height: 600, showTitles: true, revealCoincident: true)
        XCTAssertEqual(expanded.nodes.count, points.count)
        XCTAssertTrue(expanded.nodes.allSatisfy { $0.isExpandedMember && $0.coordinate == points[0].seed.coordinate })
        let frames = expanded.nodes.map { CGRect(x: 378 + $0.offsetX, y: 278 + $0.offsetY, width: 44, height: 44) }
        var labels: [CGRect] = []
        for node in expanded.nodes {
            let local = try XCTUnwrap(node.titleFrame)
            let rect = local.offsetBy(dx: 400 + node.offsetX - node.glyphCenterX, dy: 300 + node.offsetY - node.glyphCenterY)
            XCTAssertFalse(frames.contains { $0.intersects(rect) })
            XCTAssertFalse(labels.contains { $0.intersects(rect) })
            labels.append(rect)
        }
    }

    func testChosenTextNeverCoversAnyFixedGlyphOrAnotherLabel() throws {
        let points = (0..<30).map { i in point(String(format: "%02d", i), 80 + Double(i % 10) * 60, 120 + Double(i / 10) * 70) }
        let result = SpatialMarkerPacking.layout(points, width: 900, height: 600, selectedObjectIDs: ["15"], showTitles: true)
        let positions = Dictionary(points.map { ($0.seed.id, CGPoint(x: $0.x, y: $0.y)) }, uniquingKeysWith: { a, _ in a })
        let glyphs = result.nodes.map { node -> CGRect in
            let point = positions[node.members[0].id]!
            return CGRect(x: point.x - 16, y: point.y - 22, width: 32, height: 44)
        }
        var labels = [CGRect]()
        for node in result.nodes {
            guard let label = node.titleFrame else { continue }
            let point = positions[node.members[0].id]!
            let frame = label.offsetBy(dx: point.x - node.glyphCenterX, dy: point.y - node.glyphCenterY)
            XCTAssertFalse(glyphs.contains { $0.intersects(frame) })
            XCTAssertFalse(labels.contains { $0.intersects(frame) })
            labels.append(frame)
        }
        XCTAssertFalse(labels.isEmpty)
        XCTAssertEqual(result.nodes, SpatialMarkerPacking.layout(Array(points.reversed()), width: 900, height: 600, selectedObjectIDs: ["15"], showTitles: true).nodes)
    }
}
