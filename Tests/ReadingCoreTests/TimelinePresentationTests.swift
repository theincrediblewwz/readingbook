import Foundation
import XCTest
@testable import ReadingCore

final class TimelinePresentationTests: XCTestCase {
    func testCalendarStagesFollowYearsAndMonthsInTheirOwnOrder() throws {
        let months = TemporalAxis("calendar-month:建安")
        let years = TemporalAxis("calendar:建安")
        let input: [(String, TemporalDate)] = [("later-page-earlier-date", .init(year: 12, month: 11, day: 15)),
            ("earlier-page-later-date", .init(year: 13, month: 7)), ("first-month", .init(year: 12, month: 10)),
            ("year-only", .init(year: 7))]
        let saved = [TimelineProgressGroup(id: "story", title: "叙事阶段", eventIDs: input.map(\.0))]
        let yearStages = TimelineEventLayout.sections(input.map { .init(id: $0.0, title: $0.0, value: years.coordinate(for: $0.1)) },
                                                     on: years, named: saved)
        XCTAssertEqual(yearStages.map(\.title), ["建安7年", "建安12年", "建安13年"])
        XCTAssertEqual(yearStages[1].records.map(\.id), ["later-page-earlier-date", "first-month"])
        let monthStages = TimelineEventLayout.sections(input.map { .init(id: $0.0, title: $0.0, value: months.coordinate(for: $0.1)) },
                                                      on: months, named: saved)
        XCTAssertEqual(monthStages.map(\.title), ["建安12年10月", "建安12年11月", "建安13年7月", "此刻度未定位的事件"])
        XCTAssertEqual(monthStages.map { $0.records[0].id }, ["first-month", "later-page-earlier-date", "earlier-page-later-date", "year-only"])
        let date = TemporalExtent(sourceText: "建安十二年冬十一月十五日", calendar: "建安",
                                  start: input[0].1, precision: .day, uncertainty: .exact, assertion: .explicit)
        let source = TemporalExtent(narrativeStart: 593, narrativeDomain: "source-order")
        XCTAssertEqual(ReadingEventPresentationPlan.presentationWindow(recorded: date, source: source, preferredAxis: months.id)?.axis, months.id)
        XCTAssertEqual(ReadingEventPresentationPlan.presentationWindow(recorded: date, source: source, preferredAxis: years.id)?.axis, years.id)
    }

    func testProgressSectionsKeepEventEndsWithoutMovingStartDots() throws {
        let crossPage = TimelineEventLayout.Record(id: "span", title: "跨页记录", value: 385, endValue: 386)
        let point = TimelineEventLayout.Record(id: "single", title: "同页记录", value: 385)
        let invalid = TimelineEventLayout.Record(id: "unknown", title: "终点无效", value: 385, endValue: .infinity)
        let group = TimelineProgressGroup(id: "section", title: "进程", eventIDs: ["span", "single", "unknown"])
        let input = [point, invalid, crossPage]
        let section = try XCTUnwrap(TimelineEventLayout.overview(input, named: [group]).first)
        XCTAssertEqual(section.records.map(\.id), group.eventIDs)
        XCTAssertEqual(section.range, 385...386)
        XCTAssertEqual(crossPage.range, 385...386)
        XCTAssertEqual(point.range, 385...385)
        XCTAssertEqual(invalid.range, 385...385)
        let dots = TimelineEventLayout.groups(input, viewport: 385...386, width: 200, selectedID: "span")
        XCTAssertEqual(dots.count, 1)
        XCTAssertEqual(dots.first?.x, 0)
    }

    func testDenseIntervalsKeepEveryRecordReachableAndSparseIntervalsStayDirect() {
        let dense = (0..<200).map { TimelineRangeAnnotation(id: "r\($0)", objectID: "o\($0)", title: "同一范围的长记录\($0)", range: 45...55) }
        let groups = TimelineAnnotationLayout.groups(dense, viewport: 0...100, width: 700)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.members, Array(dense.indices))
        XCTAssertEqual(Set(groups.flatMap(\.members)), Set(dense.indices))
        XCTAssertEqual(groups.first?.annotation.range, 45...55)
        let sparse = [TimelineRangeAnnotation(id: "a", objectID: "a", title: "起点", range: 0...1),
                      TimelineRangeAnnotation(id: "b", objectID: "b", title: "终点", range: 90...100)]
        XCTAssertTrue(TimelineAnnotationLayout.groups(sparse, viewport: 0...100, width: 700).allSatisfy { $0.members.count == 1 })
        XCTAssertEqual(dense.count, 200)
    }
    func testAnnotationTextTravelsWithItsPointRatherThanStickingToViewportEdge() {
        let values = [TimelineRangeAnnotation(id: "point", objectID: "point", title: "很长的区间标签", range: 1...1)]
        let a = TimelineAnnotationLayout.placements(values, viewport: 0...100, width: 600)[0]
        let b = TimelineAnnotationLayout.placements(values, viewport: 1...101, width: 600)[0]
        XCTAssertLessThan(b.labelX, 0)
        let partlyVisible = TimelineAnnotationLayout.placements(values, viewport: 2...102, width: 600)
        XCTAssertEqual(partlyVisible.count, 1)
        XCTAssertFalse(partlyVisible[0].showsStart)
        XCTAssertEqual(TimelineAnnotationLayout.groups(values, viewport: 2...102, width: 600).count, 1)
        XCTAssertLessThan(abs(a.labelX - b.labelX - 6), 0.001)
    }

    func testCountButtonStaysReachableWhenBracketMidpointIsOutsideTheViewport() throws {
        let values = (0..<3).map { index in
            TimelineRangeAnnotation(id: "r\(index)", objectID: "o\(index)", title: "同一区间", range: 10...90)
        }
        let bounds = 0.0...100
        let group = try XCTUnwrap(TimelineAnnotationLayout.groups(values, viewport: bounds, width: 360).first)
        XCTAssertEqual(group.members.count, 3)
        let placement = try XCTUnwrap(TimelineAnnotationLayout.placements([group], viewport: 75...95, width: 360, bounds: bounds).first)
        XCTAssertEqual(placement.x, 0)
        XCTAssertEqual(placement.endX, 270)
        XCTAssertLessThan(placement.middleX, 0)
        XCTAssertFalse(placement.showsStart)
        XCTAssertTrue(placement.showsEnd)
        XCTAssertGreaterThan(placement.labelCenter, 0)
        XCTAssertLessThanOrEqual(placement.labelX + placement.labelWidth, 360)
        XCTAssertTrue(TimelineAnnotationLayout.placements([group], viewport: 91...100, width: 360, bounds: bounds).isEmpty)
    }

    func testAnnotationShelfGrowsAbovePinnedBottomWithinWindowAndKeepsManualSize() throws {
        var composition = definition()
        composition.parts.insert(.init(id: "map", primitive: .map, sourceID: "events"), at: 0)
        composition.layout = [
            .init(id: "root", kind: .overlay, children: ["mapNode", "axisNode"]),
            .init(id: "mapNode", kind: .part, partID: "map"),
            .init(id: "axisNode", kind: .part, partID: "axis", dock: .bottomCenter, preferredHeight: 480),
        ]
        let size = CGSize(width: 720, height: 550)
        let ordinary = try XCTUnwrap(CompositionCanvasLayout.frames(in: composition, viewport: size)["axisNode"])
        let collapsed = try XCTUnwrap(CompositionCanvasLayout.frames(in: composition, viewport: size, timelineShelves: ["axis": .annotations])["axisNode"])
        let details = try XCTUnwrap(CompositionCanvasLayout.frames(in: composition, viewport: size, timelineShelves: ["axis": .intervalDetails])["axisNode"])
        let manual = try XCTUnwrap(CompositionCanvasLayout.frames(in: composition, viewport: size,
            sizes: ["axisNode": collapsed.size], timelineShelves: ["axis": .intervalDetails])["axisNode"])
        XCTAssertGreaterThan(collapsed.height, ordinary.height)
        XCTAssertGreaterThan(details.height, collapsed.height)
        XCTAssertEqual(details.maxY, ordinary.maxY)
        XCTAssertGreaterThanOrEqual(details.minY, 76)
        XCTAssertEqual(manual, collapsed)
    }

    func testActiveWindowKeepsEndpointsBeyondTheFirstAndLastVisibleRecord() {
        let records = [613.0, 614, 620, 623]
        XCTAssertEqual(TimelineViewport.covering(records, selection: 607...623), 607...623)
        XCTAssertEqual(TimelineViewport.covering(records, selection: 614...629), 613...629)
        XCTAssertEqual(TimelineViewport.covering(records, selection: 616...620), 613...623)
        XCTAssertEqual(TimelineViewport.covering(records, selection: 640...650), 613...650)
        let bounds = TimelineViewport.covering(records, selection: 607...623)
        let view = TimelineViewport(bounds: bounds).zoomed(by: 0.5).panned(by: 2)
        XCTAssertEqual(view.bounds, 607...623)
        XCTAssertEqual(records, [613, 614, 620, 623])
        let narrowed = TimelineViewport.covering(records, selection: 609...623, previous: bounds)
        XCTAssertEqual(narrowed, 607...623, "Dragging a handle must not remove the range it can return to")
        XCTAssertEqual(TimelineViewport.covering(records, selection: 607...623, previous: narrowed), 607...623)
        XCTAssertEqual(TimelineViewport.covering(records), 613...623, "Explicit reset restores record bounds")
    }
    func testTimelineGeometryHandlesEmptyAndNonFiniteRecordsWithoutInventingAnEndpoint() {
        XCTAssertEqual(TimelineViewport.covering([]), 0...1)
        XCTAssertEqual(TimelineViewport.covering([], selection: 607...623), 607...623)
        XCTAssertEqual(TimelineViewport.covering([.nan, .infinity, 7]), 7...7)
        XCTAssertEqual(TimelineViewport.covering([7, 8], selection: .infinity ... .infinity), 7...8)
    }
    private func fixture() throws -> BookProject {
        var value = BookProject(title: "时间轨道边界回归", originalName: "sample.txt", sourceHash: "time-tracks", units: [
            .init(id: "u1", order: 0, chapter: "前文", page: 1, text: "人物甲出生于155年，190年开始远行。"),
            .init(id: "u2", order: 1, chapter: "后文", page: 2, text: "人物甲于220年去世。")])
        PluginEngine.seed(&value)
        value.events = [
            .init(id: "birth", name: "出生", startYear: 155, evidence: [.init(unitID: "u1", quote: "人物甲出生于155年")]),
            .init(id: "journey", name: "远行", startYear: 190, evidence: [.init(unitID: "u1", quote: "190年开始远行")]),
            .init(id: "death", name: "去世", startYear: 220, evidence: [.init(unitID: "u2", quote: "人物甲于220年去世")])]
        let anchors = try value.events.map { event in
            try ReadingExperienceRuntime.createAnchor(sourceHash: value.sourceHash, unitID: event.evidence[0].unitID, quote: event.evidence[0].quote, in: value)
        }
        value.temporalKnowledge = .init(anchors: anchors, eventMetadata: zip(value.events, anchors).map { event, anchor in
            .init(eventID: event.id, extent: .init(sourceText: "已记载时间", calendar: "gregorian", start: .init(year: event.startYear!), precision: .year, uncertainty: .exact), sourceAnchorIDs: [anchor.id], assertion: .explicit)
        })
        return value
    }
    private func definition() -> CompositionDefinition {
        .init(sources: [.init(id: "events", collection: .events, scope: .book),
            .init(id: "period", collection: .events, scope: .book, filters: [.init(field: "name", operation: .oneOf, values: ["出生", "去世"])])],
            parts: [.init(id: "axis", primitive: .timeline, sourceID: "events", timelineTracks: [
                .init(id: "life", sourceID: "period", title: "生卒区间", style: .bracket, tint: .teal, rangeMode: .envelope)])],
            layout: [.init(id: "root", kind: .part, partID: "axis")], rootID: "root")
    }
    func testTracksRoundTripAndReadSameSharedRecordsWithoutChangingBook() throws {
        let book = try fixture(), before = try JSONEncoder().encode(book), value = definition()
        let projected = try CompositionRuntime.project(value, in: book)
        XCTAssertEqual(projected["period"]?.items.map(\.id), ["birth", "death"], String(describing: projected["period"]))
        XCTAssertEqual(Set(projected["period"]?.items.map(\.id) ?? []), Set(book.events.filter { ["birth", "death"].contains($0.id) }.map(\.id)))
        XCTAssertEqual(try JSONDecoder().decode(CompositionDefinition.self, from: JSONEncoder().encode(value)), value)
        XCTAssertEqual(try JSONDecoder().decode(BookProject.self, from: before).events, book.events)
        XCTAssertEqual(value.parts[0].timelineTracks?.first?.rangeMode, .envelope)
    }
    func testExtraTrackCannotExpandFrozenSourceAuthority() throws {
        let book = try fixture(), context = ReadingContext(unitID: "u1", page: 1)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: context)
        let projected = try CompositionRuntime.project(CompositionRuntime.prepare(definition(), in: book, context: context, sourceSnapshot: snapshot))
        XCTAssertEqual(projected["period"]?.items.map(\.id), ["birth"], String(describing: projected["period"]))
        XCTAssertFalse(projected.values.flatMap(\.items).contains { $0.id == "death" })
    }
    func testUnknownDatesAndExecutablePayloadCannotBeSmuggledIntoTrack() throws {
        let old = try JSONDecoder().decode(CompositionPart.self, from: Data(#"{"id":"axis","primitive":"time.axis","sourceID":"events"}"#.utf8))
        XCTAssertNil(old.timelineTracks)
        for extra in ["start", "end", "script", "html", "path"] {
            let data = try JSONSerialization.data(withJSONObject: ["id": "life", "sourceID": "events", extra: "not a supported field"])
            XCTAssertThrowsError(try JSONDecoder().decode(CompositionTimelineTrack.self, from: data))
        }
    }
    func testRepairReportsExactSourceGroupPathAndRejectsOtherPrimitives() throws {
        let book = try fixture()
        var value = definition(); value.sources[1].timeGroup = "other"
        do { try CompositionRuntime.validate(value, in: book); XCTFail("Mismatched time group") }
        catch let error as ReadingCompositionError {
            XCTAssertTrue(error.issues.contains { $0.path == "sources[1].timeGroup" && $0.expectedValue == "main" })
        }
        value = definition(); value.parts[0].primitive = .objectList
        XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book))
        value = definition(); value.parts[0].timelineTracks?[0].sourceID = "missing"
        do { try CompositionRuntime.validate(value, in: book); XCTFail("Missing source") }
        catch let error as ReadingCompositionError { XCTAssertTrue(error.issues.contains { $0.path == "parts[0].timelineTracks[0].sourceID" }) }
    }
    func testOmittedGroupsResolveAcrossExtraTracksAndExplicitGroupsStillValidate() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(definition())) as! [String: Any]
        json["sources"] = (json["sources"] as! [[String: Any]]).map { row in var result = row; result.removeValue(forKey: "selectionGroup"); result.removeValue(forKey: "timeGroup"); return result }
        var parts = json["parts"] as! [[String: Any]]; parts[0]["selectionGroup"] = "shared"; parts[0]["timeGroup"] = "clock"; json["parts"] = parts
        let value = try JSONDecoder().decode(CompositionDefinition.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(value.sources.map(\.selectionGroup), ["shared", "shared"])
        XCTAssertEqual(value.sources.map(\.timeGroup), ["clock", "clock"])
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: fixture()))
    }
    func testClippedAnnotationsDoNotInventVisibleEndpointsAndDenseTracksUseSeparateLanes() {
        let values = [TimelineRangeAnnotation(id: "span", objectID: "s", title: "跨范围区间", range: 0...100)]
        let placement = TimelineAnnotationLayout.placements(values, viewport: 20...80, width: 600)
        XCTAssertEqual(placement.count, 1); XCTAssertEqual(placement[0].x, 0); XCTAssertEqual(placement[0].endX, 600)
        XCTAssertFalse(placement[0].showsStart); XCTAssertFalse(placement[0].showsEnd)
        let crowded = (0..<200).map { TimelineRangeAnnotation(id: "v\($0)", objectID: "o\($0)", title: "长标题\($0)", range: 45...55) }
        let packed = TimelineAnnotationLayout.placements(crowded, viewport: 0...100, width: 320)
        XCTAssertEqual(packed.count, 12); XCTAssertEqual(Set(packed.map(\.lane)).count, 12)
        XCTAssertTrue(packed.allSatisfy { $0.labelX >= 0 && $0.labelX + $0.labelWidth <= 320 })
        XCTAssertTrue(TimelineAnnotationLayout.placements(values, viewport: 101...110, width: 600).isEmpty)
        XCTAssertTrue(TimelineAnnotationLayout.placements(values, viewport: 0...100, width: .infinity).isEmpty)
    }
    func testCurveRetainsWaypointsAndDatelineGeometryStaysFiniteAndLocal() {
        let path = [SpatialCoordinate(latitude: 30, longitude: 110), .init(latitude: 31, longitude: 111), .init(latitude: 30, longitude: 112)]
        let curve = SpatialRouteGeometry.displayCurve(path)
        XCTAssertEqual(curve.first, path.first); XCTAssertEqual(curve.last, path.last)
        XCTAssertTrue(path.allSatisfy { curve.contains($0) }); XCTAssertGreaterThan(curve.count, path.count)
        XCTAssertTrue(SpatialRouteGeometry.ribbon(curve).allSatisfy { $0.latitude.isFinite && $0.longitude.isFinite })
        let crossing = SpatialRouteGeometry.displayCurve([.init(latitude: 10, longitude: 179), .init(latitude: 11, longitude: -179), .init(latitude: 10, longitude: -177)])
        XCTAssertTrue(crossing.allSatisfy { abs($0.longitude) > 170 && abs($0.longitude) <= 180 })
        XCTAssertTrue(SpatialRouteGeometry.displayCurve([.init(latitude: .nan, longitude: 0), .init(latitude: 1, longitude: 1)]).isEmpty)
        XCTAssertTrue(SpatialRouteGeometry.ribbon([.init(latitude: 1, longitude: 1), .init(latitude: 1, longitude: 1)]).isEmpty)
    }
    func testExtendedTimelineStillCollapsesToTheExistingCompactHeader() throws {
        var value = definition()
        value.parts.insert(.init(id: "map", primitive: .map, sourceID: "events"), at: 0)
        value.layout = [.init(id: "root", kind: .overlay, children: ["mapNode", "axisNode"]),
            .init(id: "mapNode", kind: .part, partID: "map"),
            .init(id: "axisNode", kind: .part, partID: "axis", dock: .bottomCenter, preferredHeight: 480)]
        let size = CGSize(width: 1320, height: 860)
        let expanded = try XCTUnwrap(CompositionCanvasLayout.frames(in: value, viewport: size)["axisNode"])
        let collapsed = try XCTUnwrap(CompositionCanvasLayout.frames(in: value, viewport: size, collapsed: ["axis"])["axisNode"])
        XCTAssertEqual(expanded.height, 480)
        XCTAssertEqual(collapsed.height, 60)
        XCTAssertEqual(collapsed.maxY, expanded.maxY)
        XCTAssertEqual(value.layout.last?.preferredHeight, 480)
        XCTAssertGreaterThanOrEqual(expanded.minY, 76)
    }
    func testManualCardPositionWinsAndAutomaticNeighborsAvoidItWithoutEditingDefinition() throws {
        var value = definition()
        value.parts += [.init(id: "map", primitive: .map, sourceID: "events"), .init(id: "list", primitive: .objectList, sourceID: "events")]
        value.layout = [.init(id: "root", kind: .overlay, children: ["mapNode", "axisNode", "listNode"]),
            .init(id: "mapNode", kind: .part, partID: "map"),
            .init(id: "axisNode", kind: .part, partID: "axis", dock: .bottomCenter, preferredHeight: 300),
            .init(id: "listNode", kind: .part, partID: "list", fraction: 0.3, dock: .topTrailing)]
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(value), size = CGSize(width: 1320, height: 860)
        let frames = CompositionCanvasLayout.frames(in: value, viewport: size, positions: ["axisNode": .init(x: 0.1, y: 0.3)])
        let manual = try XCTUnwrap(frames["axisNode"]), list = try XCTUnwrap(frames["listNode"])
        XCTAssertEqual(manual.origin, CGPoint(x: 132, y: 258))
        XCTAssertTrue(manual.intersection(list).isNull)
        let collapsed = try XCTUnwrap(CompositionCanvasLayout.frames(in: value, viewport: size, collapsed: ["axis"], positions: ["axisNode": .init(x: 0.1, y: 0.3)])["axisNode"])
        XCTAssertEqual(collapsed.origin, manual.origin); XCTAssertEqual(collapsed.height, 60)
        XCTAssertEqual(try encoder.encode(value), before)
        XCTAssertEqual(CompositionCanvasLayout.frames(in: value, viewport: size, positions: ["axisNode": .init(x: .nan, y: 0.3)]), CompositionCanvasLayout.frames(in: value, viewport: size))
    }
    func testExpandedTimelineCanUseAvailableHeightAndManualCardsStayInsideNarrowWindows() throws {
        var value = definition(); value.parts.insert(.init(id: "map", primitive: .map, sourceID: "events"), at: 0)
        value.layout = [.init(id: "root", kind: .overlay, children: ["mapNode", "axisNode"]),
            .init(id: "mapNode", kind: .part, partID: "map"),
            .init(id: "axisNode", kind: .part, partID: "axis", dock: .bottomCenter, preferredHeight: 700)]
        let size = CGSize(width: 1320, height: 860)
        let compact = try XCTUnwrap(CompositionCanvasLayout.frames(in: value, viewport: size)["axisNode"])
        let expanded = try XCTUnwrap(CompositionCanvasLayout.frames(in: value, viewport: size, expandedTimelines: ["axis"])["axisNode"])
        XCTAssertEqual(expanded.height, 700); XCTAssertGreaterThan(expanded.height, compact.height)
        for size in [CGSize(width: 420, height: 420), CGSize(width: 1320, height: 860)] {
            let frame = CompositionCanvasLayout.positioned(size: .init(width: 760, height: 700), origin: .init(x: 10_000, y: -100), in: size)
            XCTAssertGreaterThanOrEqual(frame.minX, 0); XCTAssertGreaterThanOrEqual(frame.minY, 0)
            XCTAssertLessThanOrEqual(frame.maxX, size.width); XCTAssertLessThanOrEqual(frame.maxY, size.height)
        }
    }
    func testEventDotsGroupOnlyTheSamePositionAndKeepSelectedRealTitle() {
        let records: [TimelineEventLayout.Record] = [.init(id:"b",title:"第二条真实事件",value:10), .init(id:"a",title:"第一条真实事件",value:10), .init(id:"late",title:"后续",value:20), .init(id:"hidden",title:"范围外",value:30), .init(id:"bad",title:"非有限",value:.nan)]
        let groups=TimelineEventLayout.groups(records,viewport:10...20,width:400,selectedID:"b")
        XCTAssertEqual(groups.count,2);XCTAssertEqual(groups[0].records.map(\.id),["a","b"])
        XCTAssertEqual(groups[0].representative.title,"第二条真实事件");XCTAssertTrue(groups[0].isSelected)
        XCTAssertEqual(groups.map(\.x),[0,400]);XCTAssertFalse(groups.flatMap(\.records).contains{$0.id=="hidden"})
        XCTAssertTrue(TimelineEventLayout.groups(records,viewport:10...20,width:.infinity,selectedID:nil).isEmpty)
        XCTAssertEqual(TimelineEventLayout.groups(records,viewport:10...10,width:400,selectedID:nil).first?.x,200)
    }
    func testCrossYearEstimateRemainsReachableAfterItsStartLeavesTheViewport() throws {
        let axis = TemporalAxis("calendar-month:建安")
        let december = try XCTUnwrap(axis.coordinate(for: .init(year: 24, month: 12)))
        let january = try XCTUnwrap(axis.coordinate(for: .init(year: 25, month: 1)))
        let estimate = TimelineEventLayout.Record(id: "estimate", title: "可能发生的范围", value: december, endValue: january)
        let explicit = TimelineEventLayout.Record(id: "explicit", title: "原文明示正月", value: january)
        let records = [estimate, explicit]
        let viewport = january...(january + 6)
        let groups = TimelineEventLayout.groups(records, viewport: viewport, width: 380, selectedID: "estimate",
                                               includeEdgeLabels: true, continuingRangeIDs: [estimate.id])
        let group = try XCTUnwrap(groups.first)
        XCTAssertEqual(group.records.map(\.id).sorted(), ["estimate", "explicit"])
        XCTAssertEqual(group.x, 0)
        XCTAssertTrue(group.includesContinuingRange)
        XCTAssertEqual(group.representative, estimate)
        XCTAssertEqual(TimelineEventLayout.labels(groups, width: 380, measuredWidths: [:], projectedTrack: -260...380).first?.x, 0)
        XCTAssertTrue(TimelineEventLayout.groups(records, viewport: (january + 1)...(january + 6), width: 380,
                                                  selectedID: nil, continuingRangeIDs: [estimate.id]).isEmpty)
    }

    func testDenseTimelineLabelsNeverOverlapOrDropTheSelectedLabel() {
        let records=(0..<200).map { TimelineEventLayout.Record(id:"e\($0)",title:"真实事件\($0)",value:Double($0)) }
        for width in [48.0,220,720,1400] {
            let groups=TimelineEventLayout.groups(records,viewport:0...199,width:width,selectedID:"e98")
            let labels=TimelineEventLayout.labels(groups,width:width,measuredWidths:Dictionary(records.map{($0.id,180.0)},uniquingKeysWith:{a,_ in a}))
            XCTAssertTrue(labels.contains{$0.group.isSelected});XCTAssertLessThanOrEqual(labels.count,8)
            XCTAssertTrue(labels.allSatisfy{$0.x>=0 && $0.x+$0.width<=width})
            for pair in zip(labels,labels.dropFirst()) { XCTAssertLessThanOrEqual(pair.0.x+pair.0.width+12,pair.1.x) }
        }
        XCTAssertTrue(TimelineEventLayout.labels([],width:0,measuredWidths:[:]).isEmpty)
        XCTAssertEqual(records.count,200)
    }
    func testTimelineLabelsSlidePastBothViewportEdgesAndKeepFullTrackEndsReadable() throws {
        let records: [TimelineEventLayout.Record] = [
            .init(id: "start", title: "开头", value: 0), .init(id: "end", title: "结尾", value: 100),
            .init(id: "left", title: "从左离开", value: 30), .init(id: "right", title: "从右离开", value: 70)
        ]
        func positions(_ window: ClosedRange<Double>) -> [TimelineEventLayout.Label] {
            let width = 400.0
            let scale = width / (window.upperBound - window.lowerBound)
            let track = (-window.lowerBound * scale)...((100 - window.lowerBound) * scale)
            let groups = TimelineEventLayout.groups(records, viewport: window, width: width, selectedID: nil, includeEdgeLabels: true)
            return TimelineEventLayout.labels(groups, width: width, measuredWidths: ["left": 80, "right": 80], projectedTrack: track)
        }
        let leftAtEdge = try XCTUnwrap(positions(30...70).first { $0.id == "left" })
        let leftBeyondEdge = try XCTUnwrap(positions(32...72).first { $0.id == "left" })
        XCTAssertEqual(leftAtEdge.x, -40)
        XCTAssertEqual(leftBeyondEdge.x, -60)
        XCTAssertFalse(positions(35...75).contains { $0.id == "left" })
        let rightBeyondEdge = try XCTUnwrap(positions(28...68).first { $0.id == "right" })
        XCTAssertEqual(rightBeyondEdge.x, 380)
        XCTAssertFalse(positions(25...65).contains { $0.id == "right" })
        let full = positions(0...100)
        XCTAssertEqual(full.first { $0.id == "start" }?.x, 0)
        let end = try XCTUnwrap(full.first { $0.id == "end" })
        XCTAssertEqual(end.x + end.width, 400)
    }
    func testArrowSequenceUsesSavedOuterPhaseOrderAndDoesNotMakeUpGroups() {
        let records: [TimelineEventLayout.Record] = [.init(id:"root",title:"整场事件",value:0), .init(id:"last",title:"后段",value:20,parentID:"root",phaseOrder:2), .init(id:"first",title:"前段",value:10,parentID:"root",phaseOrder:1), .init(id:"child",title:"子事件",value:21,parentID:"last",phaseOrder:1)]
        XCTAssertEqual(TimelineEventLayout.sequence(records).map(\.id),["first","last"])
        let plain: [TimelineEventLayout.Record] = [.init(id:"b",title:"原名称乙",value:20),.init(id:"a",title:"原名称甲",value:10)]
        XCTAssertEqual(TimelineEventLayout.sequence(plain).map(\.title),["原名称甲","原名称乙"])
        XCTAssertEqual(records[0].title,"整场事件")
    }

    func testDenseOverviewKeepsEquivalentPositionsTogetherAndAllRecordsReachable() {
        let events = (0..<18).map {
            TimelineEventLayout.Record(id: "event-\($0)", title: "事件\($0)", value: Double($0 / 2))
        }
        let unplaced = TimelineEventLayout.Record(id: "unplaced", title: "时间未明", value: nil)
        let groups = TimelineEventLayout.overview(events + [events[0], unplaced])
        XCTAssertEqual(groups.count, 5)
        XCTAssertEqual(groups.last?.records, [unplaced])
        let displayed = groups.flatMap(\.records)
        XCTAssertEqual(Set(displayed.map(\.id)), Set(events.map(\.id) + ["unplaced"]))
        XCTAssertEqual(displayed.count, 19)
        for value in Set(events.compactMap(\.value)) {
            XCTAssertEqual(groups.filter { $0.records.contains { $0.value == value } }.count, 1)
        }
        for group in groups.dropLast() { XCTAssertNotNil(group.range) }
        XCTAssertEqual(TimelineEventLayout.overview(Array(events.prefix(3))).flatMap(\.records).count, 3)
    }

    func testNamedOverviewUsesScopedRecordsAndRetainsRemainder() {
        let first = TimelineEventLayout.Record(id: "early", title: "初始", value: 10)
        let precedingOnSamePage = TimelineEventLayout.Record(id: "same-page", title: "同一页更早提到", value: 10)
        let last = TimelineEventLayout.Record(id: "late", title: "之后", value: 30)
        let remainder = TimelineEventLayout.Record(id: "middle", title: "期间", value: 20)
        let overview = TimelineEventLayout.overview([last, first, remainder, precedingOnSamePage], named: [
            .init(id: "opening", title: "首段", eventIDs: ["outside", "same-page", "early"]),
            .init(id: "later", title: "后段", eventIDs: ["early", "late"]),
            .init(id: "unavailable", title: "超出范围", eventIDs: ["outside"])
        ])
        XCTAssertEqual(overview.map(\.id), ["named.opening", "named.later", "other"])
        XCTAssertEqual(overview.map { $0.records.map(\.id) }, [["same-page", "early"], ["late"], ["middle"]])
        XCTAssertEqual(overview.first?.title, "首段")

        let child = TimelineEventLayout.Record(id: "child", title: "后续细节", value: 31, parentID: "phase")
        let phase = TimelineEventLayout.Record(id: "phase", title: "已保存阶段", value: 30, parentID: "root", phaseOrder: 1)
        let root = TimelineEventLayout.Record(id: "root", title: "全程", value: 10)
        let legacy = TimelineEventLayout.overview([child, phase, root])
        XCTAssertEqual(legacy.first?.title, phase.title)
        XCTAssertEqual(legacy.first?.records, [phase, child])
        XCTAssertEqual(legacy.last?.records, [root])
    }

    func testShortEventEvidenceHasOneLiteralSpanAndKeepsTheFactualTimePhrase() throws {
        let sentence = "四更已盡，軍士依次渡河。"
        let unit = "版頭\n" + String(repeating: "前段另有記事。", count: 25) + sentence + "稍後，眾人回營。"
        let full = Evidence(unitID: "u", quote: unit)
        let excerpt = try XCTUnwrap(ReadingEvidenceExcerpt.short([full], near: "四更已盡") { $0 == "u" ? unit : nil })
        XCTAssertEqual(excerpt.quote, sentence)
        XCTAssertNotNil(NativeQuoteRangeMatcher.range(of: excerpt.quote, in: unit as NSString))
        XCTAssertNil(ReadingEvidenceExcerpt.short([full], near: "未寫過的日期") { _ in unit })
        XCTAssertNil(ReadingEvidenceExcerpt.short([full], near: "四更已盡") { _ in unit + unit })
        XCTAssertEqual(ReadingEvidenceExcerpt.short([excerpt], near: nil) { _ in unit }, excerpt)
        XCTAssertNil(ReadingEvidenceExcerpt.short([excerpt], near: nil) { _ in nil })
        let nearbyAction = "及至河口，四更已盡。軍士依次渡河。"
        let fullAction = unit.replacingOccurrences(of: sentence, with: nearbyAction)
        XCTAssertEqual(ReadingEvidenceExcerpt.short([.init(unitID: "u", quote: fullAction)], near: "四更已盡") { _ in fullAction }?.quote, nearbyAction)
        let other = Evidence(unitID: "other", quote: "次日，舟回營。")
        let split = unit.replacingOccurrences(of: "四更已盡", with: "四更\n已盡")
        let preview = ReadingEvidenceExcerpt.short([other, .init(unitID: "u", quote: split)], near: "四更已盡") {
            $0 == "u" ? split : other.quote
        }
        XCTAssertEqual(preview, Evidence(unitID: "u", quote: "四更\n已盡，軍士依次渡河。"))
    }

    func testDateExcerptExpandsClippedAnchorToCompleteLiteralAndRespectsScope() throws {
        let sentence = "May 2. We record a low gauge and move\nour supplies upstream."
        let source = "The night had passed.\n" + sentence + "\nAt noon we rest."
        let clipped = Evidence(unitID: "journal", quote: "passed.\nMay 2. We record a lo")
        let result = ReadingEvidenceExcerpt.date(.quotation(clipped), near: "May 2", in: source)
        XCTAssertEqual(result?.quote, sentence)
        XCTAssertNil(ReadingEvidenceExcerpt.date(.quotation(clipped), near: "May 2", in: "Elsewhere. " + sentence))
        XCTAssertNil(ReadingEvidenceExcerpt.date(.quotation(clipped), near: "May 7", in: source))
        XCTAssertEqual(ReadingEvidenceExcerpt.date(.quotation(clipped), near: "May 2", in: clipped.quote)?.quote, "May 2.")
        XCTAssertNil(ReadingEvidenceExcerpt.date(.quotation(clipped), near: "May 2", in: source + source))
        XCTAssertNil(ReadingEvidenceExcerpt.date(.quotation(.init(unitID: "journal", quote: "May 20. The gauge rose.")),
            near: "May 2", in: "May 20. The gauge rose."))
        let chinese = "復行三日。四更\n已盡，眾人依次渡河。翌日回返。"
        let proof = Evidence(unitID: "journey", quote: "四更\n已盡，眾人依")
        XCTAssertEqual(ReadingEvidenceExcerpt.date(.quotation(proof), near: "四更已盡", in: chinese)?.quote, "四更\n已盡，眾人依次渡河。")
    }

    func testProgressEditsReportTheExactOutOfScopeFieldAndPreserveExistingGroups() throws {
        var book = BookProject(title: "旅途", originalName: "route.txt", sourceHash: "source", units: [])
        book.events = [.init(id: "walk", name: "启程", dateText: "早晨")]
        let groups: [TimelineProgressGroup] = [.init(id: "morning", title: "早行", eventIDs: ["walk", "outside"])]
        let definition = CompositionDefinition(sources: [.init(id: "events", collection: .events)],
            parts: [.init(id: "timeline", primitive: .timeline, sourceID: "events", progressGroups: groups)],
            layout: [.init(id: "root", kind: .part, partID: "timeline")], rootID: "root")
        let request = ReadingComponentRequest(composition: definition)
        XCTAssertThrowsError(try request.validateProgressReferences(in: book)) { error in
            let issue = (error as? ReadingToolArgumentError)?.issues.first
            XCTAssertEqual(issue?["path"] as? String, "/composition/parts/0/progressGroups/0/eventIDs/1")
        }
        XCTAssertNoThrow(try request.validateProgressReferences(in: book, preserving: definition))
        let roundTrip = try JSONDecoder().decode(CompositionDefinition.self, from: JSONEncoder().encode(definition))
        XCTAssertEqual(roundTrip.parts.first?.progressGroups, groups)
        let receipt = try XCTUnwrap(ReadingComponentManifest.summary(definition)["parts"] as? [[String: Any]])
        let declaredGroups = try XCTUnwrap(receipt.first?["progressGroups"] as? [[String: Any]])
        XCTAssertEqual(declaredGroups.first?["title"] as? String, "早行")
        XCTAssertEqual(declaredGroups.first?["eventCount"] as? Int, 2)
        var duplicate = definition
        duplicate.parts[0].progressGroups?.append(.init(id: "noon", title: "午后", eventIDs: ["walk"]))
        XCTAssertTrue(CompositionRuntime.repairIssues(duplicate).contains { $0.path == "parts[0].progressGroups[1].eventIDs[0]" })
    }

    func testReviewCountsOnlyAdmittedProgressGroupMembers() throws {
        let book = try fixture()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "u1", page: 1))
        var value = definition()
        value.parts[0].progressGroups = [
            .init(id: "life", title: "生卒", eventIDs: ["birth", "death"]),
            .init(id: "journey", title: "出行", eventIDs: ["journey"])
        ]
        let receipt = try ReadingComponentManifest.boundContent(value, project: book, snapshot: snapshot)
        let rows = try XCTUnwrap(receipt["parts"] as? [[String: Any]])
        let groups = try XCTUnwrap(rows.first?["progressGroups"] as? [[String: Any]])
        XCTAssertEqual(groups.map { $0["title"] as? String }, ["生卒", "出行"])
        XCTAssertEqual(groups.map { $0["availableEvents"] as? Int }, [1, 1])
    }

    func testNarrowTimelineCanKeepItsSameSourceListFromOverlapping() throws {
        var value = definition()
        value.parts += [.init(id: "map", primitive: .map, sourceID: "events"),
                        .init(id: "list", primitive: .objectList, sourceID: "events")]
        value.layout = [
            .init(id: "root", kind: .overlay, children: ["map-node", "list-node", "axis-node"]),
            .init(id: "map-node", kind: .part, partID: "map"),
            .init(id: "list-node", kind: .part, partID: "list", fraction: 0.4, dock: .topLeading, preferredHeight: 420),
            .init(id: "axis-node", kind: .part, partID: "axis", fraction: 0.72, dock: .bottomCenter, preferredHeight: 250)
        ]
        let viewport = CGSize(width: 720, height: 550)
        let frames = CompositionCanvasLayout.frames(in: value, viewport: viewport)
        let list = try XCTUnwrap(frames["list-node"]), timeline = try XCTUnwrap(frames["axis-node"])
        XCTAssertFalse(list.intersects(timeline))
        XCTAssertGreaterThanOrEqual(list.height, 152)
        let retained = ["list-node": CGPoint(x: 12.0 / 1320, y: 76.0 / 860),
                        "axis-node": CGPoint(x: 0.28, y: 0.7)]
        let resized = CompositionCanvasLayout.frames(in: value, viewport: viewport, positions: retained)
        let resizedList = try XCTUnwrap(resized["list-node"]), resizedAxis = try XCTUnwrap(resized["axis-node"])
        XCTAssertFalse(resizedList.intersects(resizedAxis))
        let manual = CompositionCanvasLayout.frames(in: value, viewport: viewport, sizes: ["list-node": .init(width: 280, height: 290)])
        XCTAssertEqual(manual["list-node"]?.height, 290)
    }
    func testCompactMapKeepsTimelineClearOfAnIndependentTable() throws {
        var value = definition()
        value.parts += [.init(id: "map", primitive: .map, sourceID: "events"),
                        .init(id: "table", primitive: .table, sourceID: "steps")]
        value.layout = [
            .init(id: "root", kind: .overlay, children: ["map-node", "table-node", "axis-node"]),
            .init(id: "map-node", kind: .part, partID: "map"),
            .init(id: "table-node", kind: .part, partID: "table", fraction: 0.4, dock: .topTrailing, preferredHeight: 520),
            .init(id: "axis-node", kind: .part, partID: "axis", fraction: 0.68, dock: .bottomLeading, preferredHeight: 320)
        ]
        let size = CGSize(width: 760, height: 570)
        let frames = CompositionCanvasLayout.frames(in: value, viewport: size)
        let table = try XCTUnwrap(frames["table-node"]), axis = try XCTUnwrap(frames["axis-node"])
        XCTAssertFalse(table.intersects(axis))
        XCTAssertGreaterThanOrEqual(table.height, 170)
        XCTAssertGreaterThanOrEqual(axis.height, 220)
        XCTAssertEqual(axis.maxY, 558)
        let room = try XCTUnwrap(CompositionCanvasLayout.spaceAboveTimeline([axis], in: size))
        let detail = CompositionCanvasLayout.contextual(size: .init(width: 360, height: room), near: .init(x: 320, y: 250),
                                                        in: size, avoiding: [table, axis])
        XCTAssertFalse(detail.intersects(axis))
        XCTAssertFalse(detail.intersects(table))

        let manual = CompositionCanvasLayout.frames(in: value, viewport: size,
            positions: ["table-node": .init(x: 0.43, y: 0.3)], sizes: ["table-node": .init(width: 300, height: 270)])
        XCTAssertEqual(manual["table-node"]?.size, .init(width: 300, height: 270))
        XCTAssertEqual(manual["table-node"]?.origin, .init(x: 326.8, y: 171))
    }
    func testArrowSequenceRejectsCyclesAndDuplicatesWithoutHanging() {
        let cyclic: [TimelineEventLayout.Record] = [.init(id:"a",title:"甲",value:1,parentID:"b",phaseOrder:1),.init(id:"b",title:"乙",value:2,parentID:"a",phaseOrder:2)]
        XCTAssertTrue(TimelineEventLayout.sequence(cyclic).isEmpty)
        let single=TimelineEventLayout.Record(id:"a",title:"甲",value:1)
        XCTAssertEqual(TimelineEventLayout.sequence([single,single]),[single])
        XCTAssertEqual(TimelineEventLayout.groups([single,single],viewport:0...2,width:300,selectedID:nil).count,1)
    }

    func testArrowSequenceHandlesDeepHierarchyAndNonFiniteDates() {
        let deep = (0..<10000).reversed().map { index in
            TimelineEventLayout.Record(id:"n\(index)", title:"原事件\(index)", value:Double(index), parentID:index == 0 ? nil : "n\(index-1)", phaseOrder:index)
        }
        XCTAssertEqual(TimelineEventLayout.sequence(deep).map(\.id), ["n1"])
        let records: [TimelineEventLayout.Record] = [.init(id:"root",title:"全程",value:0),
            .init(id:"nan",title:"时间待定甲",value:.nan,parentID:"root",phaseOrder:1),
            .init(id:"inf",title:"时间待定乙",value:.infinity,parentID:"root",phaseOrder:1),
            .init(id:"valid",title:"有据时间",value:2,parentID:"root",phaseOrder:1)]
        XCTAssertEqual(TimelineEventLayout.sequence(records).map(\.id), ["valid","inf","nan"])
    }

    func testAnnotationEndpointsUseAxisProportionsAndClippingKeepsTrueMidpoint() throws {
        let item = TimelineRangeAnnotation(id: "span", objectID: "record", title: "已有区间", range: 20...60)
        let full = try XCTUnwrap(TimelineAnnotationLayout.placements([item], viewport: 0...100, width: 600).first)
        XCTAssertEqual(full.x, 120); XCTAssertEqual(full.endX, 360); XCTAssertEqual(full.middleX, 240)
        let clipped = try XCTUnwrap(TimelineAnnotationLayout.placements([item], viewport: 40...80, width: 600).first)
        XCTAssertEqual(clipped.x, 0); XCTAssertEqual(clipped.endX, 300); XCTAssertEqual(clipped.middleX, 0)
        XCTAssertFalse(clipped.showsStart); XCTAssertTrue(clipped.showsEnd)
        let small = TimelineRangeAnnotation(id: "fraction", objectID: "record", title: "短区间", range: 0.1...0.4)
        let narrow = try XCTUnwrap(TimelineAnnotationLayout.placements([small], viewport: 0...0.5, width: 500).first)
        XCTAssertEqual(narrow.x, 100); XCTAssertEqual(narrow.endX, 400); XCTAssertEqual(narrow.middleX, 250)
        let dots = TimelineEventLayout.groups([.init(id: "a", title: "起点", value: 0.1), .init(id: "b", title: "终点", value: 0.4)], viewport: 0...0.5, width: 500, selectedID: nil)
        XCTAssertEqual(dots.map(\.x), [narrow.x, narrow.endX])
    }
    func testDenseBracketCoversActualUnionRatherThanEqualWidthBuckets() throws {
        let ranges: [ClosedRange<Double>] = [0...5, 20...35, 70...80]
        let values = ranges.enumerated().map { TimelineRangeAnnotation(id: "r\($0.offset)", objectID: "o\($0.offset)", title: String(repeating: "完整原始记录", count: 8), range: $0.element) }
        let grouped = TimelineAnnotationLayout.groups(values, viewport: 0...100, width: 300)
        XCTAssertEqual(grouped.count, 1); XCTAssertEqual(grouped.first?.members, [0, 1, 2])
        XCTAssertEqual(grouped.first?.annotation.range, 0...80)
        let placement = try XCTUnwrap(TimelineAnnotationLayout.placements(grouped.map(\.annotation), viewport: 0...100, width: 300).first)
        XCTAssertEqual(placement.x, 0); XCTAssertEqual(placement.endX, 240); XCTAssertEqual(placement.middleX, 120)
        XCTAssertEqual(values.map(\.range), ranges)
    }


    func testSinglePointAnnotationAndEventShareTheCenterWithoutInventingAnInterval() throws {
        let value = TimelineRangeAnnotation(id: "point", objectID: "p", title: "唯一时点", range: 12...12)
        let placement = try XCTUnwrap(TimelineAnnotationLayout.placements([value], viewport: 12...12, width: 600).first)
        XCTAssertEqual(placement.x, 300); XCTAssertEqual(placement.endX, 300); XCTAssertEqual(placement.middleX, 300)
        XCTAssertEqual(TimelineEventLayout.groups([.init(id: "p", title: "唯一时点", value: 12)], viewport: 12...12, width: 600, selectedID: nil).first?.x, placement.x)
        XCTAssertEqual(value.range, 12...12)
    }

}
