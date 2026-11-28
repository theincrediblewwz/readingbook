import Foundation
import XCTest
@testable import ReadingCore

final class MapPanelVisibilityTests: XCTestCase {
    private let viewport = CGRect(x: 0, y: 0, width: 100, height: 100)
    private func assertSameFrame(_ a: CGRect?, _ b: CGRect?) throws {
        let a = try XCTUnwrap(a), b = try XCTUnwrap(b)
        XCTAssertLessThan(abs(a.minX - b.minX), 0.001)
        XCTAssertLessThan(abs(a.minY - b.minY), 0.001)
        XCTAssertLessThan(abs(a.width - b.width), 0.001)
        XCTAssertLessThan(abs(a.height - b.height), 0.001)
    }
    func testExposedEndpointsDoNotProveMiddleOfRouteVisible() {
        let path = [CGPoint(x: 10, y: 50), CGPoint(x: 90, y: 50)]
        let card = CGRect(x: 40, y: 20, width: 20, height: 60)
        XCTAssertTrue(SpatialViewportVisibility.intersects(path, viewport: viewport, excluding: [card]))
        XCTAssertFalse(SpatialViewportVisibility.fullyContains(path, viewport: viewport, excluding: [card]))
        XCTAssertTrue(SpatialViewportVisibility.fullyContains(path, viewport: viewport, excluding: []))
    }
    func testFullRouteProofIncludesEveryBendAndSafetyMargin() {
        let card = CGRect(x: 40, y: 40, width: 20, height: 20)
        let around = [CGPoint(x: 10, y: 50), CGPoint(x: 30, y: 20), CGPoint(x: 80, y: 20), CGPoint(x: 90, y: 50)]
        XCTAssertTrue(SpatialViewportVisibility.fullyContains(around, viewport: viewport, excluding: [card], clearance: 4))
        XCTAssertFalse(SpatialViewportVisibility.fullyContains([.init(x: 10, y: 39), .init(x: 90, y: 39)], viewport: viewport, excluding: [card], clearance: 4))
        XCTAssertFalse(SpatialViewportVisibility.fullyContains([.init(x: 1, y: 10), .init(x: 90, y: 10)], viewport: viewport, excluding: [], clearance: 4))
        XCTAssertFalse(SpatialViewportVisibility.fullyContains([.init(x: 10, y: 50), .init(x: 110, y: 50)], viewport: viewport, excluding: []))
    }
    func testFullRouteProofRejectsMissingDegenerateOrInvalidGeometry() {
        for path in [[CGPoint](), [.init(x: 10, y: 10)], [.zero, .zero], [.zero, .init(x: CGFloat.nan, y: 4)]] {
            XCTAssertFalse(SpatialViewportVisibility.fullyContains(path, viewport: viewport, excluding: []))
        }
        let path = [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 90)]
        for clearance in [CGFloat.nan, .infinity, -1, 60] { XCTAssertFalse(SpatialViewportVisibility.fullyContains(path, viewport: viewport, excluding: [], clearance: clearance)) }
        XCTAssertFalse(SpatialViewportVisibility.fullyContains(path, viewport: .zero, excluding: []))
        XCTAssertFalse(SpatialViewportVisibility.fullyContains(path, viewport: viewport, excluding: [.infinite]))
        XCTAssertFalse(SpatialViewportVisibility.fullyContains(path, viewport: viewport, excluding: Array(repeating: .zero, count: 65)))
    }
    func testFullProofWorksWithNonzeroOriginAndCombinedOcclusions() {
        let view = CGRect(x: 100, y: 200, width: 200, height: 200)
        let path = [CGPoint(x: 110, y: 250), CGPoint(x: 290, y: 250)]
        let blocks = [CGRect(x: 100, y: 200, width: 120, height: 100), CGRect(x: 210, y: 200, width: 90, height: 100)]
        XCTAssertFalse(SpatialViewportVisibility.fullyContains(path, viewport: view, excluding: blocks))
        XCTAssertFalse(SpatialViewportVisibility.intersects(path, viewport: view, excluding: blocks))
        XCTAssertTrue(SpatialViewportVisibility.fullyContains(path, viewport: view, excluding: []))
    }
    private func map(full: [String]? = nil) -> ReadingMapViewport {
        .init(partID: "map", latitude: 30, longitude: 110, latitudeDelta: 3, longitudeDelta: 3,
              objectIDs: [], visibleRouteIDs: ["route"], projectedRouteIDs: ["route"], fullyVisibleRouteIDs: full)
    }
    func testOlderMapDoesNotPretendToHaveFullPathObservation() throws {
        let value = map(), encoded = try JSONEncoder().encode(value)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("fullyVisibleRouteIDs"))
        let older = try JSONDecoder().decode(ReadingMapViewport.self, from: encoded)
        XCTAssertNil(older.fullyVisibleRouteIDs); XCTAssertTrue(older.isValid)
        let current = map(full: []); XCTAssertNotNil(current.fullyVisibleRouteIDs)
        XCTAssertEqual(try JSONDecoder().decode(ReadingMapViewport.self, from: JSONEncoder().encode(current)), current)
    }
    func testCompletePathsMustAlsoBeVisibleAndProjected() {
        XCTAssertTrue(map(full: ["route"]).isValid)
        XCTAssertFalse(map(full: ["invented"]).isValid)
        var value = map(full: ["route"]); value.visibleRouteIDs = []; XCTAssertFalse(value.isValid)
        value = map(full: ["route"]); value.projectedRouteIDs = []; XCTAssertFalse(value.isValid)
    }
    private func session(full: [String]?) throws -> ReadingQuerySession {
        var book = BookProject(title: "共享范围", originalName: "source.txt", sourceHash: "source", units: [
            .init(id: "u1", order: 0, chapter: "一", page: 1, text: "甲地前往乙地。"),
            .init(id: "u2", order: 1, chapter: "二", page: 2, text: "未分享的丙地。")])
        PluginEngine.seed(&book)
        let first = Evidence(unitID: "u1", quote: book.units[0].text), second = Evidence(unitID: "u2", quote: book.units[1].text)
        book.entities = [.init(id: "a", typeID: "place", name: "甲地", evidence: [first]), .init(id: "b", typeID: "place", name: "乙地", evidence: [first]), .init(id: "secret", typeID: "place", name: "未分享", evidence: [second])]
        book.relations = [.init(id: "route", fromID: "a", toID: "b", label: "前往", evidence: [first]), .init(id: "secret-route", fromID: "b", toID: "secret", label: "未分享", evidence: [second])]
        var map = map(full: full); map.visibleRouteIDs = ["route", "secret-route"]; map.projectedRouteIDs = map.visibleRouteIDs
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: "view", mapViewports: [map], observationStatus: .ready)
        return .init(snapshot: try .freeze(scope: .page, in: book, context: .init(unitID: "u1", page: 1)), history: [], loader: nil, providedDocuments: [:], project: book,
            hostTools: .init(viewActions: [], performViewAction: { _, _ in Data() }, readWorkspace: { workspace }))
    }
    func testCompleteRouteReceiptReappliesSourceBoundaryAndPreservesClosingCount() async throws {
        var s = try session(full: ["route", "secret-route"])
        let raw = try await s.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 12000)
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        let item = try XCTUnwrap((row["mapViewports"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["fullyVisibleRouteIDs"] as? [String], ["route"])
        XCTAssertEqual(item["fullyVisibleRouteCount"] as? Int, 1)
        XCTAssertEqual(item["fullRouteVisibilityObserved"] as? Bool, true)
        XCTAssertFalse(raw.contains("secret")); XCTAssertTrue(s.sourceExcerpts.isEmpty)
        let closing = s.closingWorkspaceObservation(row)
        XCTAssertEqual((closing["mapViewports"] as? [[String: Any]])?.first?["fullyVisibleRouteCount"] as? Int, 1)
        XCTAssertFalse(String(describing: closing).contains("secret"))
    }
    func testUnmeasuredFullRoutesAreNotReportedAsZero() async throws {
        var s = try session(full: nil)
        let raw = try await s.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 12000)
        XCTAssertFalse(raw.contains("fullyVisibleRouteCount")); XCTAssertFalse(raw.contains("fullRouteVisibilityObserved"))
        var measured = try session(full: [])
        let current = try await measured.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 12000)
        XCTAssertTrue(current.contains("fullyVisibleRouteCount")); XCTAssertTrue(current.contains("fullRouteVisibilityObserved"))
    }
    private func definition() -> CompositionDefinition {
        .init(sources: [.init(id: "all", collection: .objects)], parts: [
            .init(id: "map", primitive: .map, sourceID: "all"), .init(id: "list", primitive: .objectList, sourceID: "all"),
            .init(id: "axis", primitive: .timeline, sourceID: "all"), .init(id: "detail", primitive: .objectDetail, sourceID: "all")],
            layout: [.init(id: "root", kind: .overlay, children: ["back", "left", "bottom", "detail"]),
                     .init(id: "back", kind: .part, partID: "map"),
                     .init(id: "left", kind: .part, partID: "list", fraction: 0.3, dock: .topLeading, preferredHeight: 220),
                     .init(id: "bottom", kind: .part, partID: "axis", fraction: 0.78, dock: .bottomCenter, preferredHeight: 300),
                     .init(id: "detail", kind: .part, partID: "detail", fraction: 0.34, presentation: .contextual, preferredHeight: 280)], rootID: "root")
    }
    func testOnlyStandaloneSameGroupRangeExcerptsBecomeMapControls() {
        var view = definition()
        view.sources.append(.init(id: "selected", collection: .events, relation: .selected))
        view.parts.append(contentsOf: [
            .init(id: "range", primitive: .sourceExcerpt, sourceID: "all"),
            .init(id: "selected", primitive: .sourceExcerpt, sourceID: "selected"),
            .init(id: "other", primitive: .sourceExcerpt, sourceID: "all", selectionGroup: "other"),
            .init(id: "tab-source", primitive: .sourceExcerpt, sourceID: "all")
        ])
        view.layout[0].children += ["range-card", "selected-card", "other-card", "tabs"]
        view.layout += [
            .init(id: "range-card", kind: .part, partID: "range", presentation: .contextual),
            .init(id: "selected-card", kind: .part, partID: "selected", presentation: .contextual),
            .init(id: "other-card", kind: .part, partID: "other"),
            .init(id: "tabs", kind: .tabs, children: ["tab-card"]),
            .init(id: "tab-card", kind: .part, partID: "tab-source")
        ]
        XCTAssertEqual(view.canvasRangeExcerptPanels.map(\.id), ["range-card"])
        view.layout[0].kind = .column
        XCTAssertTrue(view.canvasRangeExcerptPanels.isEmpty)
    }
    func testUnanchoredDetailLeavesMoreContiguousMapSpaceWithoutCoveringCards() throws {
        let d = definition(), size = CGSize(width: 1320, height: 780)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(d), frames = CompositionCanvasLayout.frames(in: d, viewport: size)
        let rects = Array(frames.values)
        for i in rects.indices { for j in rects.indices where i < j { XCTAssertTrue(rects[i].intersection(rects[j]).isEmpty || rects[i].intersection(rects[j]).isNull) } }
        let space = try XCTUnwrap(SpatialViewportVisibility.availableRect(in: .init(origin: .zero, size: size), excluding: rects, padding: 28, contentAspectRatio: 1.7))
        XCTAssertGreaterThan(min(space.width / 1.7, space.height), 350)
        XCTAssertEqual(frames["detail"]?.minX, 12)
        XCTAssertEqual(try encoder.encode(d), before)
    }
    func testClickAnchoredDetailKeepsExistingNearbyPlacementAndTimeline() throws {
        let d = definition(), size = CGSize(width: 1320, height: 780), point = CGPoint(x: 1180, y: 180)
        let frames = CompositionCanvasLayout.frames(in: d, viewport: size, anchors: ["main": point])
        let detail = try XCTUnwrap(frames["detail"]), axis = try XCTUnwrap(frames["bottom"])
        XCTAssertFalse(detail.insetBy(dx: -12, dy: -12).contains(point)); XCTAssertEqual(axis.midX, 660)
        XCTAssertTrue(detail.intersection(axis).isNull || detail.intersection(axis).isEmpty)
    }
    func testSmallWindowFallsBackInsteadOfTradingCardOverlapForMapArea() throws {
        let d = definition(), size = CGSize(width: 1000, height: 680)
        let frames = CompositionCanvasLayout.frames(in: d, viewport: size), rects = Array(frames.values)
        for i in rects.indices { for j in rects.indices where i < j { XCTAssertTrue(rects[i].intersection(rects[j]).isNull || rects[i].intersection(rects[j]).isEmpty) } }
        XCTAssertGreaterThan(try XCTUnwrap(frames["detail"]).minX, 300)
        for size in [CGSize(width: 360, height: 480), .zero] {
            for frame in CompositionCanvasLayout.frames(in: d, viewport: size).values { XCTAssertTrue(frame.minX >= 0 && frame.minY >= 0 && frame.width.isFinite && frame.height.isFinite) }
        }
    }
    func testMapCardsReserveOnlyExplicitControlFrames() throws {
        let size = CGSize(width: 1320, height: 780), d = definition()
        var top = d
        top.layout[top.layout.count - 1].presentation = nil
        top.layout[top.layout.count - 1].dock = .topTrailing
        let corner = try XCTUnwrap(CompositionCanvasLayout.frames(in: top, viewport: size)["detail"])
        XCTAssertEqual(corner.minY, 76)
        let frames = CompositionCanvasLayout.frames(in: top, viewport: size, avoiding: [corner])
        let shifted = try XCTUnwrap(frames["detail"])
        XCTAssertTrue(shifted.intersection(corner).isEmpty || shifted.intersection(corner).isNull)
    }

    func testDraggingOneSettledCardDoesNotRepackItsPeersEvenWhenTheyOverlap() throws {
        let d = definition(), size = CGSize(width: 1320, height: 780)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(d)
        let initial = CompositionCanvasLayout.frames(in: d, viewport: size)
        let retained = CompositionCanvasLayout.retainingPositions([:], frames: initial, viewport: size)
        let peer = try XCTUnwrap(initial["left"])
        // Cross an occupied card. Overlap is an intentional user choice, not
        // permission to move every other window out of the pointer's way.
        for step in 0...60 {
            var positions = retained
            positions["bottom"] = CGPoint(x: (peer.minX + CGFloat(step)) / size.width, y: peer.minY / size.height)
            let moved = CompositionCanvasLayout.frames(in: d, viewport: size, positions: positions)
            for id in ["left", "detail"] {
                XCTAssertLessThan(abs(try XCTUnwrap(moved[id]).minX - XCTUnwrap(initial[id]).minX), 0.001)
                XCTAssertLessThan(abs(try XCTUnwrap(moved[id]).minY - XCTUnwrap(initial[id]).minY), 0.001)
            }
        }
        XCTAssertEqual(try encoder.encode(d), encoded)
    }

    func testPanningSelectedMapPointDoesNotMoveAnAlreadyPresentedDetail() throws {
        let d = definition(), size = CGSize(width: 1320, height: 780)
        let first = CompositionCanvasLayout.frames(in: d, viewport: size, anchors: ["main": .init(x: 1180, y: 180)])
        let positions = CompositionCanvasLayout.retainingPositions([:], frames: first, viewport: size)
        for point in [CGPoint(x: 50, y: 700), .init(x: -1000, y: 500), .init(x: 4000, y: -2000)] {
            let next = CompositionCanvasLayout.frames(in: d, viewport: size, anchors: ["main": point], positions: positions)
            for id in first.keys {
                XCTAssertLessThan(abs(try XCTUnwrap(next[id]).minX - XCTUnwrap(first[id]).minX), 0.001)
                XCTAssertLessThan(abs(try XCTUnwrap(next[id]).minY - XCTUnwrap(first[id]).minY), 0.001)
            }
        }
    }

    func testShowingHidingAndCollapsingCardsRetainsOtherOrigins() throws {
        let d = definition(), size = CGSize(width: 1320, height: 780)
        let initial = CompositionCanvasLayout.frames(in: d, viewport: size, visible: ["left", "bottom"])
        var positions = CompositionCanvasLayout.retainingPositions([:], frames: initial, viewport: size)
        let opened = CompositionCanvasLayout.frames(in: d, viewport: size, positions: positions)
        positions = CompositionCanvasLayout.retainingPositions(positions, frames: opened, viewport: size)
        for id in initial.keys {
            try assertSameFrame(opened[id], initial[id])
        }
        let collapsed = CompositionCanvasLayout.frames(in: d, viewport: size, collapsed: ["axis"], positions: positions)
        try assertSameFrame(collapsed["left"], opened["left"])
        try assertSameFrame(collapsed["detail"], opened["detail"])
        XCTAssertLessThan(abs(try XCTUnwrap(collapsed["bottom"]).minX - XCTUnwrap(opened["bottom"]).minX), 0.001)
        XCTAssertLessThan(abs(try XCTUnwrap(collapsed["bottom"]).minY - XCTUnwrap(opened["bottom"]).minY), 0.001)
        XCTAssertEqual(try XCTUnwrap(collapsed["bottom"]).height, 60)
        let hidden = CompositionCanvasLayout.frames(in: d, viewport: size, visible: ["left", "bottom"], positions: positions)
        positions = CompositionCanvasLayout.retainingPositions(positions, frames: hidden, viewport: size)
        for id in opened.keys { try assertSameFrame(CompositionCanvasLayout.frames(in: d, viewport: size, positions: positions)[id], opened[id]) }
        // Returning to a narrower window may clamp the same cards, but never
        // mutates the retained positions or the declarative composition.
        let narrow = CGSize(width: 480, height: 480)
        for rect in CompositionCanvasLayout.frames(in: d, viewport: narrow, positions: positions).values {
            XCTAssertGreaterThanOrEqual(rect.minX, 0); XCTAssertGreaterThanOrEqual(rect.minY, 0)
            XCTAssertLessThanOrEqual(rect.maxX, narrow.width); XCTAssertLessThanOrEqual(rect.maxY, narrow.height)
        }
        for id in opened.keys { try assertSameFrame(CompositionCanvasLayout.frames(in: d, viewport: size, positions: positions)[id], opened[id]) }
    }

    func testRetainingNewOriginsDoesNotOverwriteManualPositionsOrStoreInvalidFrames() {
        let positions = ["manual": CGPoint(x: 0.4, y: 0.3)]
        let frames: [String: CGRect] = ["manual": .init(x: 10, y: 20, width: 200, height: 100),
            "new": .init(x: 100, y: 200, width: 200, height: 100), "bad": .infinite, "empty": .zero]
        let result = CompositionCanvasLayout.retainingPositions(positions, frames: frames, viewport: .init(width: 1000, height: 800))
        XCTAssertEqual(result["manual"], positions["manual"]); XCTAssertEqual(result["new"], .init(x: 0.1, y: 0.25))
        XCTAssertNil(result["bad"]); XCTAssertNil(result["empty"])
        XCTAssertEqual(CompositionCanvasLayout.retainingPositions(positions, frames: frames, viewport: .zero), positions)
    }

}
