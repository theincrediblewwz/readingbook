import Foundation
import XCTest
@testable import ReadingCore

final class TemporalSourceOrderTests: XCTestCase {
    private func fixture() throws -> BookProject {
        let units = [SourceUnit(id: "fire", order: 50, chapter: "火攻", page: 51, text: "十一月二十日，火攻开始。"),
                     SourceUnit(id: "retreat", order: 51, chapter: "撤退", page: 52, text: "曹操随后退往华容。"),
                     SourceUnit(id: "later", order: 52, chapter: "后文", page: 53, text: "后文补叙。")]
        var book = BookProject(title: "日期与出处", originalName: "test.txt", sourceHash: "source", units: units)
        PluginEngine.seed(&book)
        let proof = units.map { Evidence(unitID: $0.id, quote: $0.text) }
        book.entities = [.init(id: "a", typeID: "place", name: "甲地", evidence: [proof[0]]),
                         .init(id: "b", typeID: "place", name: "乙地", evidence: [proof[0]])]
        book.events = zip(["fire", "retreat", "later"], proof).map { .init(id: $0.0, name: $0.0, evidence: [$0.1]) }
        book.relations = [.init(id: "route", fromID: "a", toID: "b", label: "撤退", evidence: [proof[1]])]
        let anchors = try units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: $0.id, quote: $0.text, in: book) }
        let date = TemporalExtent(sourceText: "十一月二十日", calendar: "建安", start: .init(year: 12, month: 11, day: 20), precision: .day, uncertainty: .exact)
        book.temporalKnowledge = .init(anchors: anchors, eventMetadata: [
            .init(eventID: "fire", kind: "fire", extent: date, sourceAnchorIDs: [anchors[0].id], assertion: .explicit),
            .init(eventID: "retreat", kind: "retreat", sourceAnchorIDs: [anchors[1].id], assertion: .explicit)],
            relationMetadata: [.init(id: "route-time", relationID: "route", validity: date,
                sourceAnchorIDs: [anchors[1].id], assertion: .explicit)])
        return book
    }
    private func encoded(_ book: BookProject) throws -> Data { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return try e.encode(book) }

    func testMixedDatesUseSourceCoordinatesWithoutMutatingSavedDatesOrProject() throws {
        let book = try fixture(), before = try encoded(book)
        let events = try TemporalKnowledgeRuntime.events(in: book, boundary: .all)
        XCTAssertEqual(events.map { $0.sourceExtent?.narrativeStart }, [50, 51, 52])
        XCTAssertEqual(events.first?.extent.calendar, "建安"); XCTAssertEqual(events.first?.extent.start?.day, 20)
        XCTAssertEqual(events[1].extent.precision, .unknown)
        XCTAssertEqual(TemporalAxis.preferred(for: events.map { [$0.extent, $0.sourceExtent].compactMap { $0 } }), "narrative-domain:source-order")
        XCTAssertEqual(TemporalKnowledgeRuntime.eventSourceExtents(in: book, boundary: .all), events.compactMap(\.sourceExtent))
        let dates = events.prefix(1).map { [$0.extent, $0.sourceExtent].compactMap { $0 } }
        XCTAssertEqual(TemporalAxis.preferred(for: dates), "calendar-day:建安", "同样完整时仍优先原有日期轴")
        XCTAssertEqual(try encoded(book), before)
        XCTAssertFalse(String(decoding: before, as: UTF8.self).contains("sourceExtent"))
    }

    func testSourcePointAndWindowFilterDatedAndUndatedEventsByTheirOwnProof() throws {
        let book = try fixture()
        let point = try TemporalKnowledgeRuntime.events(in: book, at: .ordered(51, domain: "source-order"), boundary: .all)
        XCTAssertEqual(point.map(\.object.id), ["retreat"]); XCTAssertEqual(point.first?.match, .matches)
        let window = try TemporalKnowledgeRuntime.events(in: book, within: .ordered(from: 50, to: 51, domain: "source-order"), boundary: .all)
        XCTAssertEqual(window.map(\.object.id), ["fire", "retreat"])
        XCTAssertEqual(window.first?.extent.start?.day, 20)
        let date = try TemporalKnowledgeRuntime.events(in: book, at: .date(.init(year: 12, month: 11, day: 20), calendar: "建安"), boundary: .all)
        XCTAssertEqual(date.first?.match, .matches); XCTAssertEqual(date.first?.extent.precision, .day)
        XCTAssertEqual(date.first(where: { $0.object.id == "retreat" })?.match, .unknown)
        XCTAssertTrue(try TemporalKnowledgeRuntime.relations(in: book, within: .ordered(from: 50, to: 50, domain: "source-order"), boundary: .all).isEmpty)
        let route = try TemporalKnowledgeRuntime.relations(in: book, at: .ordered(51, domain: "source-order"), boundary: .all)
        XCTAssertEqual(route.first?.match, .matches); XCTAssertEqual(route.first?.metadata?.validity.start?.day, 20)
        XCTAssertEqual(route.first?.sourceExtent?.narrativeStart, 51)
    }

    func testSourceCoordinatesRespectProofBoundariesAndDoNotManufacturePresence() throws {
        var book = try fixture()
        book.events[0].participantIDs = ["a"]
        let boundary = KnowledgeReadBoundary(allowedUnitIDs: ["fire"])
        let events = try TemporalKnowledgeRuntime.events(in: book, boundary: boundary)
        XCTAssertEqual(events.map(\.object.id), ["fire"])
        XCTAssertEqual(TemporalKnowledgeRuntime.eventSourceExtents(in: book, boundary: boundary), events.compactMap(\.sourceExtent))
        XCTAssertTrue(try TemporalKnowledgeRuntime.relations(in: book, at: .ordered(51, domain: "source-order"), boundary: boundary).isEmpty)
        let person = try TemporalKnowledgeRuntime.entitySnapshot(entityID: "a", in: book, at: .ordered(50, domain: "source-order"), boundary: .all)
        XCTAssertTrue(person.presences.isEmpty); XCTAssertTrue(person.footprints.isEmpty); XCTAssertTrue(person.participations.isEmpty)
        book.events[0].evidence.append(.init(unitID: "later", quote: "后文补叙。"))
        XCTAssertTrue(TemporalKnowledgeRuntime.eventSourceExtents(in: book, boundary: boundary).isEmpty)
    }

    func testStoredSourcePointCannotTruncateAnEventsCompleteProof() throws {
        var book = try fixture()
        book.events[0].evidence.append(.init(unitID: "retreat", quote: book.units[1].text))
        book.temporalKnowledge?.eventMetadata[0].extent = .init(precision: .narrative, uncertainty: .exact,
            narrativeStart: 50, assertion: .explicit, narrativeDomain: "source-order")
        let before = try encoded(book)
        let events = try TemporalKnowledgeRuntime.events(in: book, boundary: .all)
        XCTAssertEqual(events[0].extent.narrativeStart, 50)
        XCTAssertNil(events[0].extent.narrativeEnd, "Recorded event time stays untouched")
        XCTAssertEqual(events[0].sourceExtent?.narrativeStart, 50)
        XCTAssertEqual(events[0].sourceExtent?.narrativeEnd, 51)
        XCTAssertEqual(events[0].sourceExtent?.kind, .interval)
        XCTAssertTrue(try TemporalKnowledgeRuntime.events(in: book, at: .ordered(51, domain: "source-order"), boundary: .all).contains { $0.object.id == "fire" })
        XCTAssertTrue(try TemporalKnowledgeRuntime.events(in: book, within: .ordered(from: 51, to: 51, domain: "source-order"), boundary: .all).contains { $0.object.id == "fire" })
        XCTAssertEqual(TemporalKnowledgeRuntime.eventSourceExtents(in: book, boundary: .all), events.compactMap(\.sourceExtent))
        XCTAssertEqual(try encoded(book), before)
    }

    func testDatedEventPositionUsesItsPassageAndStillPreservesVisibleDateProof() throws {
        var book = try fixture()
        book.events[0].evidence = [.init(unitID: "retreat", quote: book.units[1].text)]
        let all = try TemporalKnowledgeRuntime.events(in: book, boundary: .all)
        XCTAssertEqual(all[0].sourceExtent?.narrativeStart, 51)
        XCTAssertNil(all[0].sourceExtent?.narrativeEnd)
        XCTAssertEqual(all[0].extent.start?.day, 20)
        XCTAssertEqual(all[0].metadata?.sourceAnchorIDs, book.temporalKnowledge?.eventMetadata[0].sourceAnchorIDs)
        let boundary = KnowledgeReadBoundary(allowedUnitIDs: ["retreat"])
        let scoped = try TemporalKnowledgeRuntime.events(in: book, boundary: boundary)
        let event = try XCTUnwrap(scoped.first { $0.object.id == "fire" })
        XCTAssertNil(event.metadata)
        XCTAssertEqual(event.sourceExtent?.narrativeStart, 51)
        XCTAssertNil(event.sourceExtent?.narrativeEnd)
        XCTAssertTrue(event.object.sourceAnchorIDs.isEmpty)
        XCTAssertEqual(TemporalKnowledgeRuntime.eventSourceExtents(in: book, boundary: boundary), scoped.compactMap(\.sourceExtent))
    }

    func testInferredDatePremiseDoesNotMoveTheOccurrenceToItsPage() throws {
        var book = try fixture()
        book.events[0].evidence = [.init(unitID: "retreat", quote: book.units[1].text)]
        book.temporalKnowledge?.eventMetadata[0].extent?.assertion = .inferred
        book.temporalKnowledge?.eventMetadata[0].assertion = .inferred
        let event = try XCTUnwrap(try TemporalKnowledgeRuntime.events(in: book, boundary: .all).first { $0.object.id == "fire" })
        XCTAssertEqual(event.sourceExtent?.narrativeStart, 51)
        XCTAssertNil(event.sourceExtent?.narrativeEnd)
        XCTAssertEqual(event.extent.start?.day, 20)
        XCTAssertEqual(event.metadata?.sourceAnchorIDs, book.temporalKnowledge?.eventMetadata[0].sourceAnchorIDs)
        XCTAssertFalse(try TemporalKnowledgeRuntime.events(in: book, within: .ordered(from: 50, to: 50, domain: "source-order"), boundary: .all)
            .contains { $0.object.id == "fire" })
    }

    func testOriginalOrderUsesRecordedHeadlinesAndPreservesSavedGroupNames() {
        let rows = (0..<10).map { TimelineEventLayout.Record(id: "event-\($0)", title: "事件\($0)", value: Double($0)) }
        let axis = TemporalAxis("narrative-domain:source-order")
        XCTAssertEqual(TimelineEventLayout.sections(rows, on: axis).compactMap(\.title), ["事件0", "事件5"])
        let groups = [TimelineProgressGroup(id: "named", title: "既有阶段", eventIDs: rows.map(\.id))]
        XCTAssertEqual(TimelineEventLayout.sections(rows, on: axis, named: groups).compactMap(\.title), ["既有阶段"])
    }

    func testRelationValidityVersionsStaySeparateFromCompleteEventCoverage() throws {
        var book = try fixture()
        book.relations[0].evidence.append(.init(unitID: "later", quote: book.units[2].text))
        book.temporalKnowledge?.relationMetadata[0].validity = .init(precision: .narrative, uncertainty: .exact,
            narrativeStart: 51, assertion: .explicit, narrativeDomain: "source-order")
        let anchor = try XCTUnwrap(book.temporalKnowledge?.anchors.last)
        book.temporalKnowledge?.relationMetadata.append(.init(id: "route-later", relationID: "route",
            validity: .init(precision: .narrative, uncertainty: .exact, narrativeStart: 52, assertion: .explicit, narrativeDomain: "source-order"),
            sourceAnchorIDs: [anchor.id], assertion: .explicit))
        let first = try TemporalKnowledgeRuntime.relations(in: book, within: .ordered(from: 51, to: 51, domain: "source-order"), boundary: .all)
        let second = try TemporalKnowledgeRuntime.relations(in: book, at: .ordered(52, domain: "source-order"), boundary: .all)
        XCTAssertEqual(first.compactMap { $0.metadata?.id }, ["route-time"])
        XCTAssertEqual(second.compactMap { $0.metadata?.id }, ["route-later"])
        XCTAssertEqual(first.first?.sourceExtent?.narrativeStart, 51)
        XCTAssertNil(first.first?.sourceExtent?.narrativeEnd)
    }

    func testCompleteEventCoverageRetainsStoredUncertaintyAndAssertion() throws {
        var book = try fixture()
        book.events[0].evidence.append(.init(unitID: "retreat", quote: book.units[1].text))
        let stored = TemporalExtent(sourceText: "次序待考", precision: .narrative, uncertainty: .unknown,
            narrativeStart: 50, assertion: .inferred, explanation: "只按现有出处排列，实际次序待核对。", narrativeDomain: "source-order")
        book.temporalKnowledge?.eventMetadata[0].extent = stored
        let event = try XCTUnwrap(TemporalKnowledgeRuntime.events(in: book, within: .ordered(from: 51, to: 51, domain: "source-order"), boundary: .all).first { $0.object.id == "fire" })
        XCTAssertEqual(event.extent, stored)
        XCTAssertEqual(event.sourceExtent?.narrativeStart, 50); XCTAssertEqual(event.sourceExtent?.narrativeEnd, 51)
        XCTAssertEqual(event.sourceExtent?.uncertainty, .unknown); XCTAssertEqual(event.sourceExtent?.assertion, .inferred)
        XCTAssertEqual(event.sourceExtent?.sourceText, stored.sourceText); XCTAssertEqual(event.sourceExtent?.explanation, stored.explanation)
        XCTAssertEqual(event.match, .possible)
    }

    func testRangeFieldsResolvePhysicalPagesAndIncludeEveryUnitOnThePage() {
        let units = [SourceUnit(id:"a",order:10,chapter:"一",page:102,text:"前半页"),SourceUnit(id:"b",order:11,chapter:"一",page:102,text:"后半页"),SourceUnit(id:"c",order:15,chapter:"二",page:104,text:"下一页")]
        let axis = TemporalAxis("narrative-domain:source-order")
        XCTAssertEqual(axis.input(10,units:units),"102")
        XCTAssertEqual(axis.parse("102",units:units),10)
        XCTAssertEqual(axis.parse("102",units:units,end:true),11)
        XCTAssertEqual(axis.parse("104",units:units,end:true),15)
        XCTAssertNil(axis.parse("103",units:units));XCTAssertNil(axis.parse("10.5",units:units))
        XCTAssertNil(axis.parse("104",units:Array(units.prefix(2))))
        let textUnits = [SourceUnit(id:"chapter",order:3,chapter:"第三章",text:"正文")]
        XCTAssertEqual(axis.input(3,units:textUnits),"1");XCTAssertEqual(axis.parse("1",units:textUnits),3)
        let calendar = TemporalAxis("calendar-day:gregorian")
        XCTAssertEqual(calendar.parse("2026/11/13",units:units),calendar.parse("2026/11/13"))
    }
}
