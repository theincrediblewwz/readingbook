import Foundation
import XCTest
@testable import ReadingCore

final class CompositionParticipationTests: XCTestCase {
    private func year(_ n: Int, end: Int? = nil) -> TemporalExtent {
        TemporalExtent(sourceText: "记录时间", calendar: "gregorian", start: .init(year: n), end: end.map { .init(year: $0) },
            precision: .year, uncertainty: .exact, kind: end == nil ? .point : .interval, assertion: .explicit)
    }
    private func fixture() throws -> BookProject {
        let units = [SourceUnit(id: "u1", order: 0, chapter: "实验", page: 1, text: "阿岚、柏舟在实验室开展试验。阿岚提出方案，柏舟协助。"),
            SourceUnit(id: "u2", order: 1, chapter: "后续", page: 2, text: "后续试验由新同事主持。")]
        var b = BookProject(title: "研究日记", originalName: "research.txt", sourceHash: try BookImporter.sha256(Data("research".utf8)), units: units)
        PluginEngine.seed(&b)
        let first = Evidence(unitID: "u1", quote: units[0].text), second = Evidence(unitID: "u2", quote: units[1].text)
        b.entities = [KnowledgeEntity(id: "a", typeID: "person", name: "阿岚", evidence: [first]),
            KnowledgeEntity(id: "b", typeID: "person", name: "柏舟", evidence: [first]),
            KnowledgeEntity(id: "lab", typeID: "place", name: "实验室", latitude: 30, longitude: 110, evidence: [first]),
            KnowledgeEntity(id: "later", typeID: "person", name: "新同事", evidence: [second])]
        b.events = [KnowledgeEvent(id: "experiment", name: "开展试验", participantIDs: ["a", "b"], evidence: [first]),
            KnowledgeEvent(id: "later-event", name: "后续试验", participantIDs: ["later"], evidence: [second])]
        b.relations = [KnowledgeRelation(id: "collaboration", fromID: "a", toID: "b", label: "合作", evidence: [first])]
        let anchors = try units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: b.sourceHash, unitID: $0.id, quote: $0.text, in: b) }
        b.temporalKnowledge = TemporalKnowledgeState(anchors: anchors,
            participations: [Participation(id: "assist", entityID: "b", eventID: "experiment", role: "协助", extent: year(209), sourceAnchorIDs: [anchors[0].id], assertion: .explicit)],
            eventMetadata: [EventTemporalMetadata(eventID: "experiment", extent: year(208, end: 210), sourceAnchorIDs: [anchors[0].id], assertion: .explicit),
                EventTemporalMetadata(eventID: "later-event", extent: year(212), sourceAnchorIDs: [anchors[1].id], assertion: .explicit)])
        return b
    }
    private func definition(_ sources: [CompositionDataSource], primitives: [CompositionPrimitive]? = nil) -> CompositionDefinition {
        let parts = sources.enumerated().map { n, s in CompositionPart(id: "p\(n)", primitive: primitives?[n] ?? .relations, sourceID: s.id, selectionGroup: s.selectionGroup, timeGroup: s.timeGroup) }
        var layout = parts.map { CompositionLayoutNode(id: "l." + $0.id, kind: .part, partID: $0.id) }
        if parts.count > 1 { layout.append(.init(id: "root", kind: .column, children: layout.map(\.id))) }
        return CompositionDefinition(sources: sources, parts: parts, layout: layout, rootID: parts.count == 1 ? layout[0].id : "root")
    }
    private func project(_ b: BookProject, time: TemporalQueryPoint? = nil, window: TemporalQueryWindow? = nil) throws -> CompositionProjection {
        try CompositionRuntime.project(definition([.init(id: "members", collection: .participations, scope: .book)]), in: b,
            times: time.map { ["main": $0] } ?? [:], windows: window.map { ["main": $0] } ?? [:])["members"]!
    }
    func testLegacyMembershipProjectsWithoutCreatingKnowledgeRelations() throws {
        var b = try fixture(); b.relations = []; b.temporalKnowledge?.participations = []
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(b), p = try project(b)
        XCTAssertEqual(p.edges.count, 3)
        XCTAssertEqual(Set(p.edges.map(\.kind)), ["participation"])
        XCTAssertTrue(p.edges.allSatisfy { $0.label == "参与" && $0.temporalMatch == .unknown })
        XCTAssertEqual(try encoder.encode(b), before)
        XCTAssertTrue(b.relations.isEmpty)
    }
    func testSourcedRoleReplacesLegacyDuplicateAndKeepsExactProof() throws {
        let b = try fixture(), p = try project(b)
        let edges = p.edges.filter { $0.fromID == "b" && $0.toID == "experiment" }
        XCTAssertEqual(edges.count, 1); XCTAssertEqual(edges.first?.label, "协助")
        XCTAssertEqual(edges.first?.evidence, b.events[0].evidence)
        XCTAssertTrue(p.mapPoints.isEmpty); XCTAssertTrue(p.mapRoutes.isEmpty)
    }
    func testNarrowParticipationDoesNotBorrowWholeEventDate() throws {
        let b = try fixture()
        for query in [TemporalQueryPoint.date(.init(year: 208), calendar: "gregorian"), .date(.init(year: 210), calendar: "gregorian")] {
            XCTAssertFalse(try project(b, time: query).edges.contains { $0.fromID == "b" })
        }
        XCTAssertEqual(try project(b, time: .date(.init(year: 209), calendar: "gregorian")).edges.first { $0.fromID == "b" }?.temporalMatch, .matches)
    }
    func testWindowRequiresCommonEventAndParticipationIntersection() throws {
        var b = try fixture(); b.temporalKnowledge?.participations[0].extent = year(211)
        let p = try project(b, window: .date(from: .init(year: 208), to: .init(year: 212), calendar: "gregorian"))
        XCTAssertFalse(p.edges.contains { $0.fromID == "b" })
    }
    func testInferredAndUndatedRolesNeverBecomeCertain() throws {
        var b = try fixture(); b.temporalKnowledge?.participations[0].assertion = .inferred
        XCTAssertEqual(try project(b, time: .date(.init(year: 209), calendar: "gregorian")).edges.first { $0.fromID == "b" }?.temporalMatch, .possible)
        b.temporalKnowledge?.participations[0].extent = nil
        XCTAssertEqual(try project(b, time: .date(.init(year: 209), calendar: "gregorian")).edges.first { $0.fromID == "b" }?.temporalMatch, .unknown)
    }
    func testSourcedMembershipWorksWhenLegacyArrayIsEmpty() throws {
        var b = try fixture(); b.events[0].participantIDs = []
        let p = try project(b)
        XCTAssertEqual(p.edges.first { $0.toID == "experiment" }?.fromID, "b")
        XCTAssertEqual(p.edges.first { $0.toID == "experiment" }?.label, "协助")
    }
    func testEventLinkedPresenceUsesItsOwnRoleAndTimeOnly() throws {
        var b = try fixture(); b.temporalKnowledge?.participations = []
        let anchors = b.temporalKnowledge!.anchors
        b.temporalKnowledge?.presences = [EntityPresence(id: "observation", entityID: "b", placeID: "lab", eventID: "experiment",
            extent: year(209), action: "观察", sourceAnchorIDs: [anchors[0].id], assertion: .explicit)]
        XCTAssertFalse(try project(b, time: .date(.init(year: 208), calendar: "gregorian")).edges.contains { $0.fromID == "b" })
        let p = try project(b, time: .date(.init(year: 209), calendar: "gregorian"))
        XCTAssertEqual(p.edges.first { $0.fromID == "b" }?.label, "观察")
        XCTAssertTrue(p.mapPoints.isEmpty)
    }
    func testSourceOrderUsesRoleAnchorsNotWholeCampaign() throws {
        var b = try fixture()
        let anchors = b.temporalKnowledge!.anchors
        b.temporalKnowledge?.eventMetadata[0].sourceAnchorIDs = anchors.map(\.id)
        b.temporalKnowledge?.participations[0].sourceAnchorIDs = [anchors[1].id]
        XCTAssertFalse(try project(b, window: .ordered(from: 0, to: 0, domain: "source-order")).edges.contains { $0.fromID == "b" })
        XCTAssertTrue(try project(b, window: .ordered(from: 1, to: 1, domain: "source-order")).edges.contains { $0.fromID == "b" })
        XCTAssertEqual(try project(b, window: .ordered(from: 0, to: 0, domain: "source-order")).edges.first { $0.fromID == "a" }?.temporalMatch, .matches)
    }
    func testHiddenEndpointsAndRoleEvidenceCannotCrossBoundary() throws {
        var b = try fixture()
        let anchors = b.temporalKnowledge!.anchors
        b.temporalKnowledge?.participations.append(.init(id: "hidden-proof", entityID: "a", eventID: "experiment", role: "后文角色",
            sourceAnchorIDs: [anchors[1].id], assertion: .explicit))
        let d = definition([.init(id: "members", collection: .participations, scope: .book)])
        let p = try CompositionRuntime.project(d, in: b, boundary: .init(allowedUnitIDs: ["u1"]))["members"]!
        XCTAssertFalse(p.items.contains { $0.id == "later" || $0.id == "later-event" })
        XCTAssertFalse(p.edges.contains { $0.label == "后文角色" })
        XCTAssertTrue(p.edges.flatMap(\.evidence).allSatisfy { $0.unitID == "u1" })
    }
    func testCanonicalAndMembershipTraversalCachesAreIndependentInEitherOrder() throws {
        let b = try fixture()
        for reversed in [false, true] {
            let raw = [CompositionDataSource(id: "relations", collection: .relations, scope: .book, relation: .neighbors, traversal: .init(depth: 2)),
                CompositionDataSource(id: "members", collection: .participations, scope: .book, relation: .neighbors, traversal: .init(depth: 2))]
            let d = definition(reversed ? Array(raw.reversed()) : raw)
            let p = try CompositionRuntime.project(d, in: b, selections: ["main": ["a"]])
            XCTAssertEqual(Set(p["relations"]!.items.map(\.id)), ["a", "b"])
            XCTAssertTrue(p["members"]!.items.contains { $0.id == "experiment" })
            XCTAssertFalse(p["members"]!.edges.contains { $0.id == "collaboration" })
        }
    }
    func testNeighborsCacheAlsoSeparatesEdgeCollections() throws {
        let b = try fixture()
        let d = definition([.init(id: "r", collection: .relations, scope: .book, relation: .neighbors), .init(id: "p", collection: .participations, scope: .book, relation: .neighbors)])
        let p = try CompositionRuntime.project(d, in: b, selections: ["main": ["a"]])
        XCTAssertEqual(Set(p["r"]!.items.map(\.id)), ["a", "b"])
        XCTAssertEqual(Set(p["p"]!.items.map(\.id)), ["a", "experiment"])
    }
    func testParticipantsAndEventsCardsShareSourcedMembershipAndTime() throws {
        var b = try fixture(); b.events[0].participantIDs = []
        let d = definition([.init(id: "people", collection: .objects, scope: .book, relation: .participants), .init(id: "events", collection: .events, scope: .book, relation: .events)],
            primitives: [.objectList, .timeline])
        let during = ["main": TemporalQueryPoint.date(.init(year: 209), calendar: "gregorian")]
        XCTAssertEqual(try CompositionRuntime.project(d, in: b, selections: ["main": ["experiment"]], times: during)["people"]?.items.map(\.id), ["b"])
        XCTAssertEqual(try CompositionRuntime.project(d, in: b, selections: ["main": ["b"]], times: during)["events"]?.items.map(\.id), ["experiment"])
        XCTAssertTrue(try CompositionRuntime.project(d, in: b, selections: ["main": ["b"]], times: ["main": .date(.init(year: 208), calendar: "gregorian")])["events"]!.items.isEmpty)
    }
    func testRoleFilterNodeLimitAndMissingReferencesRemainBounded() throws {
        var b = try fixture(); b.events[0].participantIDs += ["missing"]
        let d = definition([.init(id: "p", collection: .participations, scope: .book, filters: [.init(field: "label", operation: .equals, value: "协助")], limit: 2)])
        let p = try CompositionRuntime.project(d, in: b)["p"]!
        XCTAssertEqual(p.edges.count, 1); XCTAssertEqual(p.items.count, 2)
        XCTAssertFalse(p.items.contains { $0.id == "missing" })
        let limited = try CompositionRuntime.project(definition([.init(id: "p", collection: .participations, scope: .book, limit: 1)]), in: b)["p"]!
        XCTAssertTrue(limited.partial); XCTAssertTrue(limited.edges.isEmpty)
    }
    func testCurrentAndBookMembershipKeepSeparateScopeCaches() throws {
        let b = try fixture()
        let d = definition([.init(id: "current", collection: .participations, scope: .current), .init(id: "book", collection: .participations, scope: .book)])
        let p = try CompositionRuntime.project(d, in: b, context: .init(sourceHash: b.sourceHash, unitID: "u1", page: 1))
        XCTAssertFalse(p["current"]!.items.contains { $0.id == "later-event" })
        XCTAssertTrue(p["book"]!.items.contains { $0.id == "later-event" })
    }
    func testSelectedQuoteCannotAuthorizeWholePageMembership() throws {
        let b = try fixture(), context = ReadingContext(sourceHash: b.sourceHash, unitID: "u1", selectedText: "阿岚提出方案", page: 1)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .selection, in: b, context: context)
        let d = definition([.init(id: "members", collection: .participations, scope: .book)])
        let prepared = try CompositionRuntime.prepare(d, in: b, context: context, sourceSnapshot: snapshot)
        let p = try CompositionRuntime.project(prepared)["members"]!
        XCTAssertTrue(p.edges.isEmpty)
        XCTAssertFalse(p.items.contains { $0.id == "later" })
    }
    func testIndependentRolesKeepStableDistinctReadOnlyIDs() throws {
        var b = try fixture()
        let anchors = b.temporalKnowledge!.anchors
        b.temporalKnowledge?.participations.append(.init(id: "author", entityID: "b", eventID: "experiment", role: "记录",
            extent: year(209), sourceAnchorIDs: [anchors[0].id], assertion: .explicit))
        let first = try project(b), again = try project(b)
        let edges = first.edges.filter { $0.fromID == "b" }
        XCTAssertEqual(Set(edges.map(\.label)), ["协助", "记录"])
        XCTAssertEqual(Set(edges.map(\.id)).count, 2)
        XCTAssertEqual(first.edges, again.edges)
        XCTAssertEqual(b.relations.count, 1)
    }
    func testNewCollectionRoundTripAndOldRelationsStayCompatible() throws {
        let b = try fixture(), d = definition([.init(id: "p", collection: .participations, scope: .book)])
        XCTAssertEqual(try JSONDecoder().decode(CompositionDefinition.self, from: JSONEncoder().encode(d)), d)
        XCTAssertEqual(try CompositionRuntime.project(definition([.init(id: "r", collection: .relations, scope: .book)]), in: b)["r"]!.edges.map(\.id), ["collaboration"])
        XCTAssertThrowsError(try CompositionRuntime.validate(definition([.init(id: "p", collection: .participations, scope: .book)], primitives: [.map]), in: b))
    }
}
