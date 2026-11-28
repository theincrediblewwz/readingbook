import Foundation
import XCTest
@testable import ReadingCore

final class ReadingTaskObservationsTests: XCTestCase {
    private func book() -> BookProject {
        var b = BookProject(id: "observations", title: "观测", originalName: "r.txt", sourceHash: "obs", units: [
            .init(id: "u", order: 0, chapter: "已分享", page: 9, text: "仪器从东站移到西站，开始观测。"),
            .init(id: "hidden", order: 1, chapter: "后文", page: 10, text: "未分享地点与后续观测。")])
        PluginEngine.seed(&b)
        let proof = [Evidence(unitID: "u", quote: b.units[0].text)], hidden = [Evidence(unitID: "hidden", quote: b.units[1].text)]
        b.entities = [.init(id: "p", typeID: "place", name: "东站", evidence: proof),
            .init(id: "q", typeID: "place", name: "西站", evidence: proof), .init(id: "secret", typeID: "place", name: "未分享地点", evidence: hidden)]
        b.events = [.init(id: "e", name: "开始观测", placeIDs: ["p", "q"], evidence: proof)]
        b.relations = [.init(id: "line", fromID: "p", toID: "q", label: "移动仪器", evidence: proof),
            .init(id: "secret-line", fromID: "q", toID: "secret", label: "未分享行动", evidence: hidden)]
        return b
    }
    private func workspace(_ b: BookProject) -> ReadingWorkspaceSnapshot {
        .init(bookID: b.id, sourceHash: b.sourceHash, rendererID: "v", selectedObjectIDs: ["e", "secret"],
            mapViewports: [.init(partID: "map", latitude: 30, longitude: 110, latitudeDelta: 1, longitudeDelta: 1,
                objectIDs: ["p", "q", "secret"], visibleRouteIDs: ["line", "secret-line"], projectedRouteIDs: ["line", "secret-line"], fullyVisibleRouteIDs: ["line"])],
            timeWindows: [.init(groupID: "clock", axis: "narrative-domain:source-order", from: 0, to: 0, current: 0)], observationStatus: .ready)
    }
    private func session(_ b: BookProject, host: ReadingHostToolAccess? = nil) throws -> ReadingQuerySession {
        .init(snapshot: try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u", page: 9)), history: [], loader: nil, providedDocuments: [:], project: b, hostTools: host)
    }
    func testFreshReviewIncludesScopedNamesSourceLocationsClockAndVisibleRoute() throws {
        let b = book(); var query = try session(b); query.workspace = workspace(b)
        let observed = try XCTUnwrap(query.taskCurrentObservation(rendererID: "v"))
        let data = try query.json(observed)
        XCTAssertTrue(data.contains("开始观测")); XCTAssertTrue(data.contains("东站")); XCTAssertTrue(data.contains("西站")); XCTAssertTrue(data.contains("移动仪器"))
        XCTAssertTrue(data.contains("第9页")); XCTAssertTrue(data.contains("sourceLocations"))
        XCTAssertFalse(data.contains("未分享地点")); XCTAssertFalse(data.contains("secret")); XCTAssertFalse(data.contains(b.units[0].text))
        XCTAssertEqual(observed["bodyProvided"] as? Bool, false); XCTAssertEqual(observed["partial"] as? Bool, true)
        let selected = try XCTUnwrap(observed["selectedObjects"] as? [[String: Any]])
        XCTAssertEqual(selected.count, 1); XCTAssertEqual(selected[0]["id"] as? String, "e")
        let maps = try XCTUnwrap(observed["maps"] as? [[String: Any]])
        XCTAssertEqual(maps[0]["visibleObjectCount"] as? Int, 2); XCTAssertEqual(maps[0]["visibleRouteCount"] as? Int, 1)
        XCTAssertTrue(query.sourceExcerpts.isEmpty)
    }
    func testReadingPanelOcclusionKeepsActualVisibilityAndScopesTheAlternative() throws {
        let b = book()
        var query = try session(b)
        var observed = workspace(b)
        var viewport = try XCTUnwrap(observed.mapViewports?.first)
        viewport.objectIDs = ["p"]
        viewport.visibleRouteIDs = []
        viewport.fullyVisibleRouteIDs = []
        viewport.markerGroups = []
        viewport.withoutReadingPanels = .init(objectIDs: ["p", "q", "secret"], visibleRouteIDs: ["line", "secret-line"],
            fullyVisibleRouteIDs: ["line", "secret-line"], markerGroups: [
                .init(id: "stations", objectIDs: ["p", "q"], routeIDs: ["line"]),
                .init(id: "hidden-group", objectIDs: ["secret"], routeIDs: ["secret-line"])
            ])
        XCTAssertTrue(viewport.isValid)
        observed.mapViewports = [viewport]
        query.workspace = observed

        let current = try XCTUnwrap(query.taskCurrentObservation(rendererID: "v"))
        let maps = try XCTUnwrap(current["maps"] as? [[String: Any]])
        let map = try XCTUnwrap(maps.first)
        XCTAssertEqual(map["visibleObjectCount"] as? Int, 1)
        XCTAssertEqual(map["visibleRouteCount"] as? Int, 0)
        XCTAssertEqual(map["fullyVisibleRouteCount"] as? Int, 0)
        let alternative = try XCTUnwrap(map["withoutReadingPanels"] as? [String: Int])
        XCTAssertEqual(alternative, ["visibleObjectCount": 2, "visibleRouteCount": 1, "fullyVisibleRouteCount": 1, "markerGroupCount": 1])
        let wire = try query.json(current)
        XCTAssertFalse(wire.contains("secret"))
        XCTAssertFalse(wire.contains("hidden-group"))
    }

    func testCompletionLocallyWaitsForThePendingOpenedRenderer() async throws {
        let b = book(), ready = workspace(b)
        var pendingObservation = ready
        pendingObservation.observationStatus = .pending
        let pending = pendingObservation
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() },
            readWorkspace: { pending }, readWorkspaceAfterOpening: { id in
            XCTAssertEqual(id, "v")
            return ready
        })
        var query = try session(b, host: host)
        try query.recordHostReceipt(#"{"ok":true,"opened":true,"viewID":"v","compositionParts":{"parts":[]},"actualView":{"status":"pending"}}"#, tool: "component_show")
        let facts = try await query.taskCompletionFacts()
        let result = try XCTUnwrap(facts)
        XCTAssertTrue(result.contains(#""currentObservation":"ready""#))
        XCTAssertTrue(result.contains(#""observationStatusAtOpening":"pending""#))
        XCTAssertEqual(query.toolCalls, 0)
    }

    func testPendingOtherRendererAndWrongBookCannotBorrowReadyInteraction() throws {
        let b = book(); var query = try session(b); var value = workspace(b)
        value.observationStatus = .pending; query.workspace = value
        let pending = try XCTUnwrap(query.taskCurrentObservation(rendererID: "v"))
        XCTAssertEqual(pending["observationStatus"] as? String, "pending")
        XCTAssertNil(pending["selectedObjects"]); XCTAssertNil(pending["maps"]); XCTAssertNil(pending["timeWindows"])
        XCTAssertNil(try query.taskCurrentObservation(rendererID: "another"))
        value.bookID = "other"; value.observationStatus = .ready; query.workspace = value
        XCTAssertThrowsError(try query.taskCurrentObservation(rendererID: "v"))
    }
    func testMapFramingAndOpenEventGroupAreScopedToTheQuery() async throws {
        let b = book()
        var observed = workspace(b)
        var viewport = try XCTUnwrap(observed.mapViewports?.first)
        viewport.framing = .local
        viewport.crossRegionRouteIDs = ["secret-line"]
        viewport.openGroupEventIDs = ["e", "secret"]
        observed.mapViewports = [viewport]
        var query = try session(b)
        query.workspace = observed
        let wire = try await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 8000)
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [String: Any])
        let map = try XCTUnwrap((reply["mapViewports"] as? [[String: Any]])?.first)
        XCTAssertEqual(map["framing"] as? String, "local")
        XCTAssertEqual(map["crossRegionRouteCount"] as? Int, 0)
        XCTAssertEqual(map["openGroupEventIDs"] as? [String], ["e"])
        XCTAssertFalse(wire.contains("secret"))
    }
    func testModernLabelObservationKeepsTheSameHistoricalRoutes() async throws {
        let b = book()
        var query = try session(b)
        var observed = workspace(b)
        var viewport = try XCTUnwrap(observed.mapViewports?.first)
        let bases = ModernMapBasemap.allCases.map(Optional.some) + [nil]
        for base in bases {
            for detail in ModernMapLabelDetail.allCases {
                let count = detail == .standard ? nil : detail == .minimal ? 0 : 4
                viewport.basemap = base
                viewport.modernMapLabelDetail = detail
                viewport.modernPlaceCount = count
                observed.mapViewports = [viewport]
                query.workspace = observed
                let wire = try await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 8000)
                let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [String: Any])
                let map = try XCTUnwrap((reply["mapViewports"] as? [[String: Any]])?.first)
                let labels = try XCTUnwrap(map["modernMapLabels"] as? [String: Any])
                XCTAssertEqual(labels["detail"] as? String, detail.identifier)
                XCTAssertEqual(labels["basemap"] as? String, base?.rawValue)
                if let base {
                    let native = detail == .standard ? "normal" : base == .street ? "withoutPOI" : "hidden"
                    XCTAssertEqual(labels["nativeLabels"] as? String, native)
                } else { XCTAssertNil(labels["nativeLabels"]) }
                XCTAssertEqual(labels["referencePlaceCount"] as? Int, count)
                XCTAssertEqual(map["visibleRouteIDs"] as? [String], ["line"])
                XCTAssertEqual(map["visibleObjectIDs"] as? [String], ["p", "q"])
                XCTAssertFalse(wire.contains("secret"))
            }
        }
        viewport.modernPlaceCount = 4
        XCTAssertFalse(viewport.isValid)
    }

    func testBasemapMigrationPreservesPriorAppearanceAndRunsOnce() throws {
        let domain = "map-migration-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        ModernMapBasemap.migratePreference(in: defaults)
        XCTAssertEqual(defaults.string(forKey: ModernMapBasemap.preferenceKey), ModernMapBasemap.street.rawValue)
        defaults.removeObject(forKey: ModernMapBasemap.preferenceKey)
        defaults.set(ModernMapLabelDetail.majorPlaces.rawValue, forKey: ModernMapLabelDetail.preferenceKey)
        ModernMapBasemap.migratePreference(in: defaults)
        XCTAssertEqual(defaults.string(forKey: ModernMapBasemap.preferenceKey), ModernMapBasemap.satellite.rawValue)
        defaults.set(ModernMapLabelDetail.standard.rawValue, forKey: ModernMapLabelDetail.preferenceKey)
        ModernMapBasemap.migratePreference(in: defaults)
        XCTAssertEqual(defaults.string(forKey: ModernMapBasemap.preferenceKey), ModernMapBasemap.satellite.rawValue)
    }

    func testModernReferenceLabelsRespectZoomClippingAndHistoricalMarkerSpace() {
        func place(_ id: Int, _ longitude: Double, minimumZoom: Double = 0) -> ModernMapPlace {
            .init(id: id, name: "地名", type: .city, latitude: 0, longitude: longitude, rank: id, minimumZoom: minimumZoom)
        }
        let catalog = [place(1, 179), place(2, -179), place(3, -178), place(4, -177, minimumZoom: 7), place(5, -176), place(6, 112)]
        let points: [Double: CGPoint] = [179: .init(x: 120, y: 80), -179: .init(x: 250, y: 80), -178: .init(x: 260, y: 85),
            -177: .init(x: 380, y: 80), -176: .init(x: 6, y: 80), 112: .init(x: 495, y: 80)]
        let occupied = CGRect(x: 100, y: 60, width: 40, height: 40)
        let result = ModernMapLabelPlacement.visible(catalog, in: .init(width: 540, height: 300), center: .init(latitude: 0, longitude: 179),
            latitudeSpan: 18, longitudeSpan: 18, avoiding: [occupied]) { points[$0.longitude] }
        XCTAssertEqual(result.map(\.id), [2])
        XCTAssertEqual(result.first?.point, points[-179])
        XCTAssertEqual(result.first?.frame.minX, 257)
    }
    func testOrderedHistoryKeepsCollapseThenOpenAndSeparatesCurrentState() throws {
        let b = book(), query = try session(b)
        func panel(_ state: String, route: String = "v") -> [String: Any] {
            ["tool": "panel_present", "rendererID": route, "status": "success", "requestedPanelID": "events", "requestedState": state,
             "panelPresentation": ["confirmedByRenderer": true, "state": state]]
        }
        let receipts = [panel("collapse"), ["tool": "workspace_context_get", "rendererID": "v", "observationStatus": "ready", "timeWindows": [["groupID": "clock", "axis": "narrative-domain:source-order", "from": 0, "to": 0, "current": 0]]], panel("open"), panel("close", route: "another")]
        let history = try XCTUnwrap(query.taskInteractionHistory(receipts, rendererID: "v"))
        let rows = try XCTUnwrap(history["actions"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 3); XCTAssertEqual(rows.compactMap { $0["requestedState"] as? String }, ["collapse", "open"])
        XCTAssertEqual(rows.compactMap { $0["sequence"] as? Int }, [1, 2, 3]); XCTAssertEqual(history["historicalNotCurrent"] as? Bool, true)
        XCTAssertEqual(ReadingTaskCompletionReview.panelActions(receipts, rendererID: "v").first?["requestedState"] as? String, "open")
    }
    func testHistoryIsBoundedAndMarksOmittedEarlierActions() throws {
        let b = book(), query = try session(b)
        let receipts: [[String: Any]] = (0..<30).map { index in
            ["tool": "panel_present", "rendererID": "v", "status": "success", "requestedPanelID": "events", "requestedState": index % 2 == 0 ? "collapse" : "open",
             "panelPresentation": ["confirmedByRenderer": true, "state": index % 2 == 0 ? "collapse" : "open"]]
        }
        let history = try XCTUnwrap(query.taskInteractionHistory(receipts, rendererID: "v")), rows = try XCTUnwrap(history["actions"] as? [[String: Any]])
        XCTAssertEqual(history["actionCount"] as? Int, 30); XCTAssertEqual(history["partial"] as? Bool, true)
        XCTAssertLessThanOrEqual(rows.count, 20); XCTAssertLessThanOrEqual(try query.json(history).utf8.count, 8000)
        XCTAssertEqual(rows.suffix(2).compactMap { $0["requestedState"] as? String }, ["collapse", "open"])
    }
    func testTimeAndCameraReceiptsAllowRecheckingWithoutChangingPanelState() throws {
        let b = book(); var query = try session(b)
        try query.recordHostReceipt(#"{"ok":true,"opened":true,"viewID":"v","compositionParts":{"parts":[]}}"#, tool: "component_show")
        let before = try query.taskCompletionRevision(answerDraft: "已定位。")
        try query.recordHostReceipt(#"{"ok":true,"status":"success","rendererID":"v","actualView":{"rendererID":"v","observationStatus":"ready","timeWindows":[{"groupID":"time","axis":"narrative-domain:source-order","from":0,"to":0,"current":0}]}}"#, tool: "view_set_time_window")
        let timed = try query.taskCompletionRevision(answerDraft: "已定位。")
        XCTAssertNotEqual(before, timed)
        try query.recordHostReceipt(#"{"ok":true,"status":"success","requestedObjectIDs":["p","q"],"actualView":{"rendererID":"v","observationStatus":"ready"}}"#, tool: "map_fit_objects")
        XCTAssertNotEqual(timed, try query.taskCompletionRevision(answerDraft: "已定位。"))
    }
    func testMapFitRetainsIntentAndGetsLocalObservationWithoutASecondModelCall() async throws {
        let b = book(), observed = workspace(b)
        let host = ReadingHostToolAccess(viewActions: ["map_fit_objects"], performViewAction: { _, _ in Data(#"{"ok":true,"status":"success"}"#.utf8) }, readWorkspaceAfterOpening: { id in
            XCTAssertEqual(id, "v"); return observed
        })
        var query = try session(b, host: host); query.workspace = observed
        let wire = try await query.execute(name: "map_fit_objects", arguments: ["objectIDs": ["p", "q"]], maximumBytes: 8000)
        let returned = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [String: Any])
        let actual = try XCTUnwrap(returned["actualView"] as? [String: Any])
        XCTAssertEqual(actual["rendererID"] as? String, "v"); XCTAssertEqual(actual["observationStatus"] as? String, "ready")
        XCTAssertNil(returned["requestedObjectIDs"], "Intent bookkeeping need not enlarge the wire reply")
        let record = try XCTUnwrap(query.hostReceipts.last).data(using: .utf8)!
        let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: record) as? [String: Any])
        XCTAssertEqual(receipt["requestedObjectIDs"] as? [String], ["p", "q"])
        XCTAssertEqual(query.toolCalls, 1); XCTAssertTrue(query.sourceExcerpts.isEmpty)
    }
}
