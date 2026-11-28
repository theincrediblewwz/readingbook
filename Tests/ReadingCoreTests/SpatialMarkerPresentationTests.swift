import Foundation
import XCTest
@testable import ReadingCore

final class SpatialMarkerPresentationTests: XCTestCase {
    private func point(_ id: String, _ x: Double, _ y: Double, affinity: String? = nil) -> SpatialMarkerScreenPoint {
        .init(seed: .init(id: id, objectID: id, title: "记录" + id,
            coordinate: .init(latitude: 30, longitude: 110), assetID: "event", affinityID: affinity), x: x, y: y)
    }
    func testNearThresholdZoomReversalKeepsTheCurrentGrouping() {
        func layout(_ distance: Double, previous: [SpatialMarkerNode] = []) -> [SpatialMarkerNode] {
            SpatialMarkerPacking.layout([point("a", 100, 150), point("b", 100 + distance, 150)],
                width: 800, height: 600, previousNodes: previous).nodes
        }
        let grouped = layout(40)
        XCTAssertEqual(layout(47, previous: grouped).map(\.id), grouped.map(\.id))
        let separated = layout(51, previous: grouped)
        XCTAssertEqual(separated.map(\.id), ["a", "b"])
        XCTAssertEqual(layout(47, previous: separated).map(\.id), separated.map(\.id))
        XCTAssertEqual(layout(40, previous: separated).map(\.id), grouped.map(\.id))
    }
    func testAssetsAcceptFreeKindsAndUseTitlesOnlyAsDisplayHints() {
        XCTAssertEqual(SpatialMarkerAssets.resolve(kind: "火攻").id, "fire")
        XCTAssertEqual(SpatialMarkerAssets.resolve(kind: "密渡").id, "water")
        XCTAssertEqual(SpatialMarkerAssets.resolve(kind: "retreat", title: "火攻后撤退").id, "retreat")
        XCTAssertEqual(SpatialMarkerAssets.resolve(kind: "event", title: "黃蓋火攻").id, "fire")
        XCTAssertEqual(SpatialMarkerAssets.resolve(kind: "event", title: "海岸採樣").id, "sample")
        XCTAssertEqual(SpatialMarkerAssets.resolve(kind: "event", title: "Mountain observation").id, "observation")
        XCTAssertEqual(SpatialMarkerAssets.resolve(kind: "sailing").id, "water")
        XCTAssertEqual(SpatialMarkerAssets.asset("water").title, "水上行程")
        XCTAssertEqual(SpatialMarkerAssets.resolve(kind: "自定义登月", title: "任意事件").id, "event")
        XCTAssertEqual(SpatialMarkerAssets.resolve(kind: "entityLocation", title: "火攻镇", fallback: "place").id, "place")
        XCTAssertEqual(SpatialMarkerAssets.resolve(kind: "presence", title: "火攻将军", fallback: "person").id, "person")
        XCTAssertEqual(Set(SpatialMarkerAssets.all.map(\.id)).count, SpatialMarkerAssets.all.count)
    }
    func testDistanceGroupsPreserveEveryIdentityAndNeverInventBattleMembership() {
        let source = [point("a", 80, 90), point("b", 90, 100), point("c", 360, 200)]
        let result = SpatialMarkerPacking.layout(source, width: 800, height: 600)
        XCTAssertEqual(result.nodes.count, 2)
        XCTAssertEqual(Set(result.nodes.flatMap(\.members).map(\.id)), ["a", "b", "c"])
        XCTAssertEqual(result.nodes.first?.title, "同处记录")
        XCTAssertNil(result.nodes.first?.members.first?.affinityID)
        XCTAssertEqual(result.nodes.first?.coordinate, source[0].seed.coordinate)
        XCTAssertEqual(source[0].seed.coordinate, .init(latitude: 30, longitude: 110))
    }
    func testRealDistanceRatherThanBucketBoundariesControlsMembership() {
        let original = [point("a", 84, 150), point("b", 122, 150), point("c", 180, 150)]
        let moved = original.map { SpatialMarkerScreenPoint(seed: $0.seed, x: $0.x + 17, y: $0.y + 11) }
        let a = SpatialMarkerPacking.layout(original, width: 800, height: 600)
        let b = SpatialMarkerPacking.layout(moved.reversed(), width: 800, height: 600)
        XCTAssertEqual(a.nodes.map { $0.members.map(\.id) }, b.nodes.map { $0.members.map(\.id) })
        XCTAssertEqual(a.nodes.map(\.id), b.nodes.map(\.id))
    }
    func testLeaderBoundsStopTransitiveChainsAndZoomRevealsDetails() {
        let source = (0..<10).map { point(String(format: "%02d", $0), 60 + Double($0) * 30, 120) }
        let far = SpatialMarkerPacking.layout(source, width: 1000, height: 600)
        let near = SpatialMarkerPacking.layout(source.map { .init(seed: $0.seed, x: $0.x * 2, y: $0.y) }, width: 1200, height: 600)
        XCTAssertEqual(far.nodes.count, 5)
        XCTAssertEqual(near.nodes.count, 10)
        XCTAssertTrue(far.nodes.allSatisfy { $0.members.count <= 2 })
        XCTAssertEqual(Set(far.nodes.flatMap(\.members).map(\.id)), Set(near.nodes.flatMap(\.members).map(\.id)))
    }
    func testDetailScaleFansCoincidentRecordsWithoutMovingGeography() {
        let source = (0..<8).map { point(String($0), 400, 300) }
        let far = SpatialMarkerPacking.layout(source, width: 1000, height: 700)
        let near = SpatialMarkerPacking.layout(source, width: 1000, height: 700, revealCoincident: true)
        XCTAssertEqual(far.nodes.count, 1); XCTAssertEqual(near.nodes.count, 8)
        XCTAssertTrue(near.nodes.allSatisfy { $0.isExpandedMember && !$0.isGroup && $0.coordinate == source[0].seed.coordinate })
        XCTAssertEqual(Set(near.nodes.flatMap(\.members).map(\.id)), Set(source.map { $0.seed.id }))
        for (index, node) in near.nodes.enumerated() {
            let frame = CGRect(x: 400 + node.offsetX - 22, y: 300 + node.offsetY - 22, width: 44, height: 44)
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1000, height: 700).contains(frame))
            for peer in near.nodes.dropFirst(index + 1) {
                XCTAssertFalse(frame.intersects(CGRect(x: 400 + peer.offsetX - 22, y: 300 + peer.offsetY - 22, width: 44, height: 44)))
            }
        }
        XCTAssertEqual(SpatialMarkerPacking.layout(source, width: 1000, height: 700).nodes, far.nodes, "缩远重新合并，不把展开写成事实")
    }
    func testDistinctCoordinatesMustSeparateByZoomNotBySamePlaceFan() {
        var a = point("a", 400, 300), b = point("b", 405, 300)
        a.seed.coordinate = .init(latitude: 30, longitude: 110)
        b.seed.coordinate = .init(latitude: 30, longitude: 110.01)
        let close = SpatialMarkerPacking.layout([a, b], width: 1000, height: 700, revealCoincident: true)
        XCTAssertEqual(close.nodes.count, 1); XCTAssertFalse(close.nodes[0].isExpandedMember)
        b.x = 500
        let separated = SpatialMarkerPacking.layout([a, b], width: 1000, height: 700, revealCoincident: true)
        XCTAssertEqual(separated.nodes.count, 2)
        XCTAssertTrue(separated.nodes.allSatisfy { !$0.isExpandedMember })
    }
    func testDenseAndNarrowSamePlaceGroupsKeepEveryRecordReachable() {
        for count in [8, 17, 200] {
            let source = (0..<count).map { point(String($0), 70, 70) }
            let result = SpatialMarkerPacking.layout(source, width: 140, height: 140, revealCoincident: true)
            XCTAssertEqual(result.nodes.count, 1)
            XCTAssertEqual(result.nodes[0].members.count, count)
            XCTAssertFalse(result.nodes[0].isExpandedMember)
        }
    }
    func testFansNearViewportEdgesStayInsideAndSelectionStaysReachable() {
        let source = (0..<5).map { point(String($0), 10, 10) }
        let result = SpatialMarkerPacking.layout(source, width: 800, height: 600, selectedObjectIDs: ["0"], revealCoincident: true)
        XCTAssertTrue(result.nodes.contains { $0.members.first?.id == "0" && $0.isSelected })
        XCTAssertEqual(Set(result.nodes.flatMap(\.members).map(\.id)), Set(source.map { $0.seed.id }))
        for node in result.nodes where node.isExpandedMember {
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 800, height: 600).contains(CGRect(x: 10 + node.offsetX - 22, y: 10 + node.offsetY - 22, width: 44, height: 44)))
        }
    }
    func testSelectedObjectsAndRoutesStayIndividuallyReachable() {
        var route = point("route", 110, 110); route.seed.objectID = nil; route.seed.routeID = "r"
        let result = SpatialMarkerPacking.layout([point("a", 100, 100), point("b", 105, 100), route], width: 600, height: 500,
            selectedObjectIDs: ["a"], selectedRouteID: "r")
        XCTAssertEqual(result.nodes.count, 3)
        XCTAssertEqual(result.nodes.filter(\.isSelected).count, 2)
        XCTAssertTrue(result.nodes.filter(\.isSelected).allSatisfy { !$0.isGroup && $0.showsTitle })
    }
    func testExplicitParentsAreNotMergedWithUnrelatedCampaignsOrUnknowns() {
        var a = point("a", 150, 150, affinity: "campaign-a"); a.seed.affinityTitle = "明载战役"
        var b = point("b", 152, 150, affinity: "campaign-a"); b.seed.affinityTitle = "明载战役"
        let c = point("c", 151, 150, affinity: "campaign-b"), d = point("d", 150, 151)
        let result = SpatialMarkerPacking.layout([a, b, c, d], width: 800, height: 600)
        XCTAssertEqual(result.nodes.count, 3)
        XCTAssertEqual(result.nodes.first?.title, "明载战役")
        XCTAssertEqual(result.nodes.first?.members.map(\.id), ["a", "b"])
    }
    func testDuplicatesAndInvalidOffscreenCoordinatesDoNotBecomeMarkers() {
        var bad = point("bad", 100, 100); bad.seed.coordinate.latitude = .nan
        let result = SpatialMarkerPacking.layout([point("a", 80, 90), point("a", 80, 90), point("off", -400, 60), point("nan", .nan, 60), bad], width: 600, height: 500)
        XCTAssertEqual(result.candidateCount, 1); XCTAssertEqual(result.nodes.first?.members.first?.id, "a")
        XCTAssertTrue(SpatialMarkerPacking.layout([], width: .infinity, height: 500).nodes.isEmpty)
        XCTAssertTrue(SpatialMarkerPacking.layout([], width: 500, height: 500, radius: 0).nodes.isEmpty)
        XCTAssertTrue(SpatialMarkerPacking.layout(Array(repeating: point("x", 1, 1), count: 2049), width: 500, height: 500).nodes.isEmpty)
        let retained = SpatialMarkerPacking.layout([point("a", 80, 90), point("outside", -400, 60)], width: 600, height: 500, retainOffscreen: true)
        XCTAssertEqual(Set(retained.nodes.flatMap(\.members).map(\.id)), ["a", "outside"])
    }
    func testSparseLargeMapUsesBoundedNeighbourAndLabelChecks() {
        let points = (0..<2048).map { point(String(format: "%04d", $0), 50 + Double($0 % 64) * 60, 50 + Double($0 / 64) * 60) }
        let result = SpatialMarkerPacking.layout(points, width: 4000, height: 2100)
        XCTAssertEqual(result.nodes.count, 2048)
        XCTAssertLessThan(result.distanceChecks, 2048 * 10)
        XCTAssertLessThan(result.overlapChecks, 2048 * 20)
    }
    func testGroupBadgesReserveTheirFullVisualAndPointerArea() {
        let result = SpatialMarkerPacking.layout([point("a", 100, 150), point("b", 102, 150), point("c", 164, 150), point("d", 166, 150)], width: 800, height: 600)
        XCTAssertEqual(result.nodes.count, 2)
        XCTAssertTrue(result.nodes.allSatisfy(\.isGroup))
        XCTAssertGreaterThanOrEqual(abs(result.nodes[1].offsetY - result.nodes[0].offsetY), 44)
    }
    func testSeedProjectionUsesSharedIDsAndLeavesStoredKnowledgeUntouched() throws {
        let points = [CompositionMapPoint(id: "event.e.place", targetID: "e", title: "黃蓋火攻", subtitle: "赤壁",
            latitude: 30, longitude: 110, evidence: [], kind: "eventLocation", markerKind: "event")]
        let seeds = SpatialMarkerSeeds.make(points: points, routes: [])
        XCTAssertEqual(seeds.first?.objectID, "e"); XCTAssertEqual(seeds.first?.assetID, "fire")
        XCTAssertEqual(seeds.first?.category, .event)
        XCTAssertNil(seeds.first?.affinityID); XCTAssertNil(points[0].affinityID)
        XCTAssertEqual(points[0].markerKind, "event")
        XCTAssertEqual(SpatialMarkerPacking.bootstrap(seeds).flatMap(\.members), seeds)
    }
    func testGroupCategoriesComeFromMarkerIdentityAndCountEveryPlacement() {
        let points = ["eventLocation", "eventLocation", "entityLocation", "presence", "other"].enumerated().map { index, kind in
            CompositionMapPoint(id: "marker-\(index)", targetID: index < 2 ? "same-event" : "object-\(index)",
                title: kind, subtitle: "", latitude: 30, longitude: 110, evidence: [], kind: kind)
        }
        var seeds = SpatialMarkerSeeds.make(points: points, routes: [])
        seeds[0].assetID = "place"
        seeds.append(.init(id: "route", routeID: "r", title: "路线", coordinate: seeds[0].coordinate, assetID: "event"))
        let counts = Dictionary(grouping: seeds, by: \.category).mapValues(\.count)
        XCTAssertEqual(counts, [.event: 2, .place: 1, .person: 1, .route: 1, .other: 1])
        XCTAssertEqual(counts.values.reduce(0, +), seeds.count)
        XCTAssertEqual(seeds[0].objectID, seeds[1].objectID)
    }
    func testLegacyViewportDecodesAndGroupsAreBounded() throws {
        let old = try JSONDecoder().decode(ReadingMapViewport.self, from: Data(#"{"partID":"map","latitude":30,"longitude":110,"latitudeDelta":3,"longitudeDelta":3,"objectIDs":[],"visibleRouteIDs":[],"projectedRouteIDs":[]}"#.utf8))
        XCTAssertNil(old.markerGroups); XCTAssertNil(old.openGroupMarkers); XCTAssertTrue(old.isValid)
        var new = old; new.markerGroups = [.init(id: "group", objectIDs: ["a", "b"], routeIDs: ["r"])]
        XCTAssertTrue(new.isValid)
        XCTAssertEqual(try JSONDecoder().decode(ReadingMapViewport.self, from: JSONEncoder().encode(new)), new)
        new.markerGroups = Array(repeating: .init(id: "group", objectIDs: [], routeIDs: []), count: 513)
        XCTAssertFalse(new.isValid)
    }
    func testOversizedPresentationRetainsSelectionInsteadOfBecomingEmpty() {
        let seeds = (0..<3000).map { point(String($0), 100, 100).seed }
        let bounded = SpatialMarkerPacking.boundedSeeds(seeds, selectedObjectIDs: ["2999"])
        XCTAssertEqual(bounded.count, 2048); XCTAssertEqual(bounded.first?.objectID, "2999")
        XCTAssertEqual(Set(bounded.map(\.id)).count, 2048)
        let nodes = SpatialMarkerPacking.bootstrap(seeds, selectedObjectIDs: ["2999"])
        XCTAssertEqual(nodes.count, 2048); XCTAssertEqual(nodes.first?.isSelected, true)
        XCTAssertEqual(seeds.count, 3000, "显示上限不删除共享资料")
    }
    func testGroupReceiptReappliesScopeAndNeverLeaksInternalLeaderOrChronology() async throws {
        var book = BookProject(id: "b", title: "范围", originalName: "book.txt", sourceHash: "h", units: [
            .init(id: "u1", order: 0, chapter: "一", page: 1, text: "甲地。"), .init(id: "u2", order: 1, chapter: "二", page: 2, text: "秘密地点。")])
        PluginEngine.seed(&book)
        book.entities = [.init(id: "a", typeID: "place", name: "甲地", evidence: [.init(unitID: "u1", quote: "甲地。")]),
                         .init(id: "secret", typeID: "place", name: "秘密地点", evidence: [.init(unitID: "u2", quote: "秘密地点。")])]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "u1", page: 1))
        let map = ReadingMapViewport(partID: "map", latitude: 30, longitude: 110, latitudeDelta: 3, longitudeDelta: 3,
            objectIDs: [], visibleRouteIDs: [], projectedRouteIDs: [], markerGroups: [.init(id: "secret-leader", objectIDs: ["a", "secret"], routeIDs: ["secret-route"])],
            openGroupMarkers: [.init(targetID: "a", category: .place), .init(targetID: "secret", category: .place)])
        let workspace = ReadingWorkspaceSnapshot(bookID: "b", sourceHash: "h", rendererID: "composition", visibleObjects: .init(rendererID: "composition", objectIDs: []), mapViewports: [map])
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book,
            hostTools: .init(viewActions: [], performViewAction: { _, _ in Data() }, readWorkspace: { workspace }))
        let output = try await session.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 8000)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        let maps = try XCTUnwrap(root["mapViewports"] as? [[String: Any]])
        XCTAssertEqual(maps[0]["visibleObjectCount"] as? Int, 0)
        XCTAssertEqual(maps[0]["groupedObjectCount"] as? Int, 1)
        XCTAssertEqual(maps[0]["markerGroupCount"] as? Int, 1)
        XCTAssertEqual(maps[0]["markerGroupsExpandable"] as? Bool, true)
        XCTAssertNil(maps[0]["openMarkerGroupSummary"])
        XCTAssertFalse(output.contains("secret")); XCTAssertTrue(output.contains("not chronology"))
        let routeNote = try XCTUnwrap(maps[0]["note"] as? String)
        XCTAssertTrue(routeNote.contains("visibleRouteCount为确认有线段可见数，含中心线完整可见"))
        try session.recordHostReceipt(output, tool: "workspace_context_get")
        let summary = try XCTUnwrap(session.closingHostReceiptSummaries().last?["actualView"] as? [String: Any])
        let closing = try XCTUnwrap(summary["mapViewports"] as? [[String: Any]])
        XCTAssertEqual(closing[0]["groupedObjectCount"] as? Int, 1)
        XCTAssertEqual(closing[0]["visibleObjectCount"] as? Int, 0)
        XCTAssertEqual(closing[0]["markerGroupsExpandable"] as? Bool, true)
        XCTAssertTrue((summary["note"] as? String)?.contains("不代表本次已实际展开") == true)
    }
}
