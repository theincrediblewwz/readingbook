import Foundation
import XCTest
@testable import ReadingCore

final class PresentationContextTests: XCTestCase {
    private func fixture(_ count: Int = 4) throws -> BookProject {
        let units = (0..<count).map { SourceUnit(id: "u\($0)", order: 100 + $0, chapter: "过程", page: $0 + 1, text: "第\($0)项调查记录。") }
        var b = BookProject(title: "调查", originalName: "source.txt", sourceHash: "source", units: units)
        PluginEngine.seed(&b)
        b.events = units.enumerated().map { .init(id: "e\($0.offset)", name: "调查阶段\($0.offset)", evidence: [.init(unitID: $0.element.id, quote: $0.element.text)]) }
        let anchors = try units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: b.sourceHash, unitID: $0.id, quote: $0.text, in: b) }
        b.temporalKnowledge = .init(anchors: anchors, eventMetadata: units.enumerated().map { index, _ in
            .init(eventID: "e\(index)", sourceAnchorIDs: [anchors[index].id], assertion: .explicit)
        })
        return b
    }
    private func state(_ b: BookProject, from: Double = 100, to: Double = 103, status: ReadingWorkspaceObservationStatus = .ready) -> ReadingWorkspaceSnapshot {
        .init(bookID: b.id, sourceHash: b.sourceHash, rendererID: "view", selectedObjectIDs: ["e3"],
            visibleObjects: .init(rendererID: "view", objectIDs: ["e0"]),
            timeWindows: [.init(groupID: "g", axis: "narrative-domain:source-order", from: from, to: to, current: from)], observationStatus: status,
            presentation: .init(parts: [.init(partID: "map", primitive: .map, placement: .background), .init(partID: "axis", primitive: .timeline, placement: .bottomLeading)]))
    }
    private func session(_ b: BookProject, snapshot: ReadingQuerySnapshot? = nil) throws -> ReadingQuerySession {
        .init(snapshot: try snapshot ?? .freeze(scope: .book, in: b), history: [], loader: nil, providedDocuments: [:], project: b)
    }
    func testLayoutUsesVisibleTabActualGeometryAndCollapseInsteadOfConfiguredDock() throws {
        let d = CompositionDefinition(sources: [.init(id: "s", collection: .events)],
            parts: [.init(id: "map", primitive: .map, sourceID: "s"), .init(id: "list", primitive: .objectList, sourceID: "s"), .init(id: "axis", primitive: .timeline, sourceID: "s")],
            layout: [.init(id: "root", kind: .overlay, children: ["map", "tabs"]), .init(id: "map", kind: .part, partID: "map"),
                     .init(id: "tabs", kind: .tabs, children: ["list", "axis"]), .init(id: "list", kind: .part, partID: "list"), .init(id: "axis", kind: .part, partID: "axis")], rootID: "root")
        let observed = try XCTUnwrap(ReadingPresentationLayout.canvas(d, viewport: .init(width: 1200, height: 900),
            frames: ["tabs": .init(x: 30, y: 700, width: 400, height: 150)], collapsed: ["axis"], selectedTabs: ["tabs": "axis"]))
        XCTAssertEqual(observed.parts.map(\.partID), ["map", "axis"])
        XCTAssertEqual(observed.parts[1].placement, .bottomLeading); XCTAssertTrue(observed.parts[1].collapsed)
        XCTAssertTrue(observed.isValid)
        let hidden = try XCTUnwrap(ReadingPresentationLayout.canvas(d, viewport: .init(width: 1200, height: 900), frames: [:], collapsed: [], selectedTabs: [:]))
        XCTAssertEqual(hidden.parts.map(\.partID), ["map"])
        let tall = try XCTUnwrap(ReadingPresentationLayout.canvas(d, viewport: .init(width: 1200, height: 900),
            frames: ["tabs": .init(x: 20, y: 310, width: 700, height: 570)], collapsed: [], selectedTabs: ["tabs": "axis"]))
        XCTAssertEqual(tall.parts[1].placement, .bottomLeading, "A tall bottom-docked panel is still at the bottom")
        XCTAssertEqual(tall.parts[0].panelWidthFraction, 1)
        XCTAssertLessThan(abs(try XCTUnwrap(tall.parts[1].panelWidthFraction) - 700.0 / 1200), 0.00001)
        XCTAssertLessThan(abs(try XCTUnwrap(tall.parts[1].panelHeightFraction) - 570.0 / 900), 0.00001)
        XCTAssertNil(ReadingPresentationLayout.canvas(d, viewport: .zero, frames: [:], collapsed: [], selectedTabs: [:]))
    }
    func testRendererLayoutValidationAndBackwardCompatibleDecoding() throws {
        let part = ReadingPresentationLayout.Part(partID: "axis", primitive: .timeline, placement: .bottomCenter)
        XCTAssertFalse(ReadingPresentationLayout(parts: [part, part]).isValid)
        XCTAssertFalse(ReadingPresentationLayout(parts: [.init(partID: "", primitive: .map, placement: .background)]).isValid)
        for fraction in [Double.nan, .infinity, -0.1, 0, 1.01] {
            XCTAssertFalse(ReadingPresentationLayout(parts: [.init(partID: "axis", primitive: .timeline, placement: .center,
                panelWidthFraction: fraction)]).isValid)
        }
        let legacyPart = try JSONDecoder().decode(ReadingPresentationLayout.Part.self,
            from: Data(#"{"partID":"axis","primitive":"time.axis","placement":"bottomCenter","collapsed":false}"#.utf8))
        XCTAssertNil(legacyPart.panelWidthFraction); XCTAssertNil(legacyPart.panelHeightFraction)
        let old = try JSONDecoder().decode(ReadingWorkspaceSnapshot.self, from: Data(#"{"bookID":"b","sourceHash":"s","selectedObjectIDs":[],"selectedNodeIDs":[]}"#.utf8))
        XCTAssertNil(old.presentation)
        let b = try fixture(); var bad = state(b); bad.presentation = .init(parts: [part, part])
        XCTAssertThrowsError(try session(b).validateWorkspace(bad))
    }
    func testWholeSourceWindowIncludesLaterStagesWithoutClaimingTheirScreenVisibility() throws {
        let b = try fixture(), s = try session(b), value = try XCTUnwrap(s.displayContext(state(b), scoped: b, boundary: .all))
        let windows = try XCTUnwrap(value["eventWindows"] as? [[String: Any]]), window = windows[0]
        XCTAssertEqual((window["matchCounts"] as? [String: Int])?["matches"], 4)
        XCTAssertEqual(window["membershipBasis"] as? String, "source-order"); XCTAssertEqual(window["usesCalendarDates"] as? Bool, false)
        XCTAssertNil((window["matchCounts"] as? [String: Int])?["outside"])
        let members = try XCTUnwrap(window["events"] as? [[String: Any]])
        XCTAssertEqual(members.first?["id"] as? String, "e3"); XCTAssertEqual(Set(members.compactMap { $0["windowMatch"] as? String }), ["matches"])
        XCTAssertEqual(Set(members.compactMap { $0["timeAssertion"] as? String }), ["explicit"])
        XCTAssertFalse(try s.json(value).contains("lineVisible")); XCTAssertTrue(s.sourceExcerpts.isEmpty)
    }
    func testCalendarUnknownIsNotOutsideAndNeverBorrowedFromSourceOrder() throws {
        var b = try fixture()
        b.temporalKnowledge?.eventMetadata[0].extent = .init(sourceText: "2032年", calendar: "公历", start: .init(year: 2032), precision: .year, uncertainty: .exact, assertion: .explicit)
        var view = state(b); view.timeWindows = [.init(groupID: "dates", axis: "calendar:公历", from: 2032, to: 2032, current: 2032)]
        let value = try XCTUnwrap(try session(b).displayContext(view, scoped: b, boundary: .all))
        let window = (value["eventWindows"] as! [[String: Any]])[0], counts = window["matchCounts"] as! [String: Int]
        XCTAssertEqual(window["membershipBasis"] as? String, "recorded-calendar"); XCTAssertEqual(window["usesCalendarDates"] as? Bool, true)
        XCTAssertEqual(counts["matches"], 1); XCTAssertEqual(counts["unknown"], 3); XCTAssertNil(counts["outside"])
    }
    func testScopedPayloadCannotRevealOtherStageNamesOrGrantSourceEvidence() async throws {
        let b = try fixture(), snap = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "u0", page: 1)), view = state(b)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _,_ in Data() }, readWorkspace: { view })
        var s = ReadingQuerySession(snapshot: snap, history: [], loader: nil, providedDocuments: [:], project: b, hostTools: host)
        let raw = try await s.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 8000)
        let value = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
        let windows = (value["displayContext"] as! [String: Any])["eventWindows"] as! [[String: Any]]
        XCTAssertEqual((windows[0]["events"] as! [[String: Any]]).compactMap { $0["id"] as? String }, ["e0"])
        XCTAssertFalse(raw.contains("调查阶段1")); XCTAssertFalse(raw.contains("调查阶段3"))
        XCTAssertTrue(s.sourceReferences.isEmpty); XCTAssertTrue(s.sourceExcerpts.isEmpty)
    }
    func testRecordAssertionMatchesCanonicalWindowProjection() throws {
        var b = try fixture(3)
        let extent = TemporalExtent(sourceText: "推定2032年", calendar: "公历", start: .init(year: 2032), precision: .year, uncertainty: .exact, assertion: .explicit)
        b.temporalKnowledge?.eventMetadata[0].extent = extent; b.temporalKnowledge?.eventMetadata[0].assertion = .inferred
        b.temporalKnowledge?.eventMetadata[1].extent = extent; b.temporalKnowledge?.eventMetadata[1].assertion = .unknown
        var view = state(b); view.timeWindows = [.init(groupID: "dates", axis: "calendar:公历", from: 2032, to: 2032, current: 2032)]
        let s = try session(b), value = try XCTUnwrap(s.displayContext(view, scoped: b, boundary: .all))
        let members = ((value["eventWindows"] as! [[String: Any]])[0]["events"] as! [[String: Any]])
        let window = TemporalQueryWindow.date(from: .init(year: 2032), to: .init(year: 2032), calendar: "公历")
        let canonical = try TemporalKnowledgeRuntime.events(in: b, within: window, boundary: .all)
        for member in members {
            let event = try XCTUnwrap(canonical.first { $0.object.id == member["id"] as? String })
            XCTAssertEqual(member["windowMatch"] as? String, event.match.rawValue)
        }
        XCTAssertEqual(members.first { $0["id"] as? String == "e0" }?["windowMatch"] as? String, "possible")
        XCTAssertEqual(members.first { $0["id"] as? String == "e1" }?["windowMatch"] as? String, "unknown")
        XCTAssertEqual(members.first { $0["id"] as? String == "e0" }?["timeAssertion"] as? String, "inferred")
        XCTAssertEqual(members.first { $0["id"] as? String == "e1" }?["timeAssertion"] as? String, "unknown")
    }
    func testPendingAndObscuredSnapshotsNeverReuseLayoutOrEventMembership() throws {
        let b = try fixture(), s = try session(b)
        for status: ReadingWorkspaceObservationStatus in [.pending, .obscured, .failed, .unsupported] {
            XCTAssertNil(try s.displayContext(state(b, status: status), scoped: b, boundary: .all))
        }
    }
    func testBoundedListsRetainAllCountsAndClearlyMarkOmission() throws {
        let b = try fixture(40), s = try session(b)
        let value = try XCTUnwrap(s.displayContext(state(b, to: 110), scoped: b, boundary: .all, maximumBytes: 1600))
        XCTAssertLessThanOrEqual(try s.json(value).utf8.count, 1600)
        let window = (value["eventWindows"] as! [[String: Any]])[0], counts = window["matchCounts"] as! [String: Int]
        XCTAssertEqual(window["eventCount"] as? Int, 40); XCTAssertEqual(counts["matches"], 11); XCTAssertEqual(counts["outside"], 29)
        XCTAssertEqual(window["eventsPartial"] as? Bool, true)
        XCTAssertEqual((window["events"] as? [[String: Any]])?.first?["id"] as? String, "e3")
    }
    func testClosingRetainsOnlyNewestObservationAndMembershipAfterRangeChange() async throws {
        let b = try fixture(), first = state(b), last = state(b, from: 102, to: 103)
        var s = try session(b)
        let a = try XCTUnwrap(s.displayContext(first, scoped: b, boundary: .all)), z = try XCTUnwrap(s.displayContext(last, scoped: b, boundary: .all))
        try s.recordHostReceipt(s.json(["opened": true, "actualView": ["rendererID": "view", "displayContext": a]]), tool: "component_show")
        try s.recordHostReceipt(s.json(["actualView": ["rendererID": "view", "displayContext": z]]), tool: "view_set_time_window")
        let receipts = s.closingHostReceiptSummaries()
        XCTAssertNil(receipts.first?["actualView"])
        let observed = receipts.last?["actualView"] as! [String: Any], context = observed["displayContext"] as! [String: Any]
        let window = (context["eventWindows"] as! [[String: Any]])[0]
        XCTAssertEqual(window["from"] as? Double, 102); XCTAssertEqual((window["matchCounts"] as? [String: Int])?["outside"], 2)
        let layout = context["layout"] as! [String: Any]
        XCTAssertEqual((layout["parts"] as! [[String: Any]])[1]["placement"] as? String, "bottomLeading")
    }
    func testLargeOptionalDeclarationDoesNotEraseActualDisplayReceipt() async throws {
        let b = try fixture(), view = state(b)
        let opening = try JSONSerialization.data(withJSONObject: ["ok": true, "status": "success", "opened": true, "viewID": "view", "layout": String(repeating: "x", count: 10_000)])
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _,_ in opening }, readWorkspaceAfterOpening: { _ in view })
        var s = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: b), history: [], loader: nil, providedDocuments: [:], project: b, hostTools: host)
        let raw = try await s.execute(name: "component_show", arguments: ["viewID": "view"], maximumBytes: 12_000)
        let result = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any]
        XCTAssertLessThanOrEqual(raw.utf8.count, 12_000)
        XCTAssertEqual(result["opened"] as? Bool, true)
        XCTAssertNotNil((result["actualView"] as? [String: Any])?["displayContext"])
    }
    func testTimeSummarySeparatesDefinitePossibleUnknownAndOutsideRecords() throws {
        var b = try fixture()
        b.temporalKnowledge?.eventMetadata[0].extent = .init(calendar: "公历", start: .init(year: 2032), precision: .year, uncertainty: .exact, assertion: .explicit)
        b.temporalKnowledge?.eventMetadata[1].extent = .init(calendar: "公历", start: .init(year: 2032), precision: .year, uncertainty: .approximate, assertion: .explicit)
        b.temporalKnowledge?.eventMetadata[3].extent = .init(calendar: "公历", start: .init(year: 2033), precision: .year, uncertainty: .exact, assertion: .explicit)
        var view = state(b); view.timeWindows = [.init(groupID: "dates", axis: "calendar:公历", from: 2032, to: 2032, current: 2032)]
        let s = try session(b), value = try XCTUnwrap(s.displayContext(view, scoped: b, boundary: .all))
        let window = (value["eventWindows"] as! [[String: Any]])[0], counts = window["matchCounts"] as! [String: Int]
        XCTAssertEqual(counts, ["matches": 1, "possible": 1, "unknown": 1, "outside": 1])
        let summary = try XCTUnwrap(window["timeMatchSummary"] as? String)
        for part in ["已共享事件4条", "确定匹配1条", "可能匹配1条", "无法判定1条", "范围外1条", "不是地图可见事件数"] { XCTAssertTrue(summary.contains(part)) }
        XCTAssertTrue(s.sourceExcerpts.isEmpty); XCTAssertTrue(s.sourceReferences.isEmpty)
    }
    func testSourceOrderPossibleReportsStoredUncertaintyWithoutInventingCalendarReason() throws {
        var b = try fixture()
        b.temporalKnowledge?.eventMetadata[0].extent = .init(precision: .narrative, uncertainty: .unknown,
            narrativeStart: 100, narrativeEnd: 100, assertion: .explicit, narrativeDomain: "source-order")
        let s = try session(b), value = try XCTUnwrap(s.displayContext(state(b), scoped: b, boundary: .all))
        let window = (value["eventWindows"] as! [[String: Any]])[0]
        let row = try XCTUnwrap((window["events"] as! [[String: Any]]).first { $0["id"] as? String == "e0" })
        XCTAssertEqual(row["windowMatch"] as? String, "possible"); XCTAssertEqual(row["timeUncertainty"] as? String, "unknown")
        XCTAssertEqual(row["timeAssertion"] as? String, "explicit"); XCTAssertEqual(window["usesCalendarDates"] as? Bool, false)
        XCTAssertTrue((window["timeMatchSummary"] as? String)?.contains("可能匹配1条") == true)
        XCTAssertNil(row["calendar"]); XCTAssertNil(row["reason"])
    }
    func testTimeSummarySurvivesBoundedNamesAndClosingCompression() throws {
        let b = try fixture(40), s = try session(b), view = state(b, to: 110)
        let full = try XCTUnwrap(s.displayContext(view, scoped: b, boundary: .all))
        let bounded = try XCTUnwrap(s.displayContext(view, scoped: b, boundary: .all, maximumBytes: 1600))
        let original = (full["eventWindows"] as! [[String: Any]])[0], small = (bounded["eventWindows"] as! [[String: Any]])[0]
        XCTAssertEqual(small["timeMatchSummary"] as? String, original["timeMatchSummary"] as? String)
        XCTAssertEqual(small["eventsPartial"] as? Bool, true); XCTAssertEqual(small["eventCount"] as? Int, 40)
        let closed = s.closingWorkspaceObservation(["status": "success", "displayContext": bounded])
        let kept = ((closed["displayContext"] as! [String: Any])["eventWindows"] as! [[String: Any]])[0]
        XCTAssertEqual(kept["timeMatchSummary"] as? String, small["timeMatchSummary"] as? String)
    }
}
