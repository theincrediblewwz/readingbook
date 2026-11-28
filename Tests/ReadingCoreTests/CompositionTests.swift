import Foundation
import XCTest
@testable import ReadingCore

final class CompositionTests: XCTestCase {
    func testRelationLayoutUsesConnectedGroupsAndSeparatesCards() throws {
        let nodes = ["independent", "hub", "early", "later", "branch", "cycle", "pair-a", "pair-b"]
        func relation(_ id: String, _ from: String, _ to: String) -> CompositionEdge {
            .init(id: id, fromID: from, toID: to, label: id, kind: "relation")
        }
        let edges = [relation("in", "early", "hub"), relation("out", "hub", "later"), relation("also", "hub", "later"),
                     relation("other", "hub", "branch"), relation("follow", "later", "cycle"), relation("cycle", "cycle", "hub"),
                     relation("separate", "pair-a", "pair-b"), relation("out-of-scope", "hub", "hidden")]
        let size = CGSize(width: 232, height: 100)
        let layout = CompositionRelationLayout(nodeIDs: nodes, edges: edges, nodeSize: size)
        XCTAssertEqual(layout.primaryNodes.first, "hub")
        XCTAssertEqual(Set(layout.primaryNodes), Set(["hub", "early", "later", "branch", "cycle"]))
        XCTAssertEqual(Set(layout.positions.keys), Set(nodes))
        let hub = try XCTUnwrap(layout.positions["hub"])
        XCTAssertLessThan(try XCTUnwrap(layout.positions["early"]).x, hub.x)
        XCTAssertGreaterThan(try XCTUnwrap(layout.positions["later"]).x, hub.x)
        for (index, node) in nodes.enumerated() {
            let rect = CGRect(origin: try XCTUnwrap(layout.positions[node]), size: size)
            for other in nodes.dropFirst(index + 1) {
                XCTAssertFalse(rect.intersects(CGRect(origin: try XCTUnwrap(layout.positions[other]), size: size)))
            }
        }
        let shuffled = CompositionRelationLayout(nodeIDs: nodes, edges: edges.reversed(), nodeSize: size)
        XCTAssertEqual(layout.positions, shuffled.positions)
        let unlinked = CompositionRelationLayout(nodeIDs: ["a", "b", "c"], edges: [], nodeSize: size)
        XCTAssertEqual(unlinked.positions.count, 3)
        XCTAssertEqual(unlinked.primaryNodes, ["a"])
    }

    func testAppendingRelationsKeepsTheExistingGraphAndManuallyMovedNodesStill() throws {
        func relation(_ id: String, _ from: String, _ to: String) -> CompositionEdge {
            .init(id: id, fromID: from, toID: to, label: id, kind: "relation")
        }
        let ids = ["a", "b", "c", "d"]
        let size = CGSize(width: 232, height: 100)
        let original = [relation("ab", "a", "b"), relation("cd", "c", "d")]
        var previous = CompositionRelationLayout(nodeIDs: ids, edges: original, nodeSize: size)
        XCTAssertTrue(previous.moveNode("a", to: CGPoint(x: -800, y: 180)))
        XCTAssertFalse(previous.moveNode("d", to: CGPoint(x: CGFloat.infinity, y: 0)))
        let edges = original + [relation("bc", "b", "c"), relation("de", "d", "e")]
        let extended = CompositionRelationLayout(nodeIDs: ids + ["e"], edges: edges, nodeSize: size, extending: previous)
        for id in ids { XCTAssertEqual(extended.positions[id], previous.positions[id]) }
        let e = try XCTUnwrap(extended.positions["e"])
        let bottom = try XCTUnwrap(previous.positions.values.map(\.y).max()) + size.height
        XCTAssertGreaterThan(e.y, bottom)
        let reloaded = CompositionRelationLayout(nodeIDs: ids + ["e"], edges: edges.reversed(), nodeSize: size, extending: extended)
        XCTAssertEqual(reloaded.positions, extended.positions)
        let reduced = CompositionRelationLayout(nodeIDs: ["a", "b"], edges: [original[0]], nodeSize: size, extending: extended)
        XCTAssertEqual(reduced.positions, CompositionRelationLayout(nodeIDs: ["a", "b"], edges: [original[0]], nodeSize: size).positions)
    }

    func testSourceOrderSortsClaimsByVerifiedPassageBeforeApplyingTheLimit() throws {
        let passage = "🐯起行。二次提到渡口。渡口在东。最后下船。"
        let units = [SourceUnit(id: "u1", order: 0, chapter: "渡河", page: 1, text: passage),
                     SourceUnit(id: "u2", order: 1, chapter: "到岸", page: 2, text: "记下次日的见闻。")]
        var book = BookProject(title: "渡河读记", originalName: "notes.txt", sourceHash: try BookImporter.sha256(Data(passage.utf8)), units: units)
        book.types = [.init(id: "claim", name: "读记")]
        book.entities = [
            .init(id: "a-late", typeID: "claim", name: "抵岸", evidence: [.init(unitID: "u1", quote: "最后下船。")]),
            .init(id: "b-broad", typeID: "claim", name: "整页说明", evidence: [.init(unitID: "u1", quote: passage)]),
            .init(id: "c-repeat", typeID: "claim", name: "渡口", evidence: [.init(unitID: "u1", quote: "渡口")]),
            .init(id: "z-early", typeID: "claim", name: "出发", evidence: [.init(unitID: "u1", quote: "起行")]),
            .init(id: "a-next", typeID: "claim", name: "见闻", evidence: [.init(unitID: "u2", quote: units[1].text)])
        ]
        let full = definition([.init(id: "claims", collection: .objects, scope: .book, typeIDs: ["claim"])])
        XCTAssertEqual(try CompositionRuntime.project(full, in: book)["claims"]?.items.map(\.id),
                       ["z-early", "a-late", "b-broad", "c-repeat", "a-next"])
        var table = definition([.init(id: "claims", collection: .objects, scope: .book, typeIDs: ["claim"], limit: 2)], primitives: [.table])
        table.parts[0].columns = [.init(field: "name")]
        XCTAssertEqual(try CompositionRuntime.project(table, in: book)["claims"]?.items.map(\.id), ["z-early", "a-late"])

        table.sources[0].scope = .current
        let selection = try ReadingQuerySnapshot.freeze(scope: .selection, in: book,
            context: .init(sourceHash: book.sourceHash, unitID: "u1", selectedText: "渡口在东。最后下船。", page: 1))
        let prepared = try CompositionRuntime.prepare(table, in: book, sourceSnapshot: selection)
        XCTAssertEqual(try CompositionRuntime.project(prepared)["claims"]?.items.map(\.id), ["a-late", "c-repeat"])
    }

    func testTimelineSourceDestinationsPreserveDistinctAnchorsAndTheCurrentScope() throws {
        let units = [
            SourceUnit(id: "first", order: 0, chapter: "渡口", page: 1, text: "先報：同詞。後報：同詞。余話。"),
            SourceUnit(id: "middle", order: 1, chapter: "渡口", page: 2, text: "次段向西前行。"),
            SourceUnit(id: "last", order: 2, chapter: "渡口", page: 3, text: "到達渡口。")
        ]
        let hash = try BookImporter.sha256(Data(units.map(\.text).joined().utf8))
        var book = BookProject(title: "來源往返", originalName: "journey.txt", sourceHash: hash, units: units)
        let first = try ReadingExperienceRuntime.createAnchor(sourceHash: hash, unitID: "first", quote: "同詞", prefix: "先報：", in: book)
        let second = try ReadingExperienceRuntime.createAnchor(sourceHash: hash, unitID: "first", quote: "同詞", prefix: "後報：", in: book)
        let middle = try ReadingExperienceRuntime.createAnchor(sourceHash: hash, unitID: "middle", quote: "向西前行", in: book)
        var stale = middle
        stale.id = "stale"
        stale.sourceHash = "obsolete"
        let last = Evidence(unitID: "last", quote: "到達渡口")
        let repeated = Evidence(unitID: "first", quote: "同詞")
        book.events = [KnowledgeEvent(id: "journey", name: "到達渡口", evidence: [
            last, repeated, repeated, Evidence(unitID: "middle", quote: "錯誤引文")
        ])]
        book.temporalKnowledge = .init(anchors: [first, second, middle, stale],
            eventMetadata: [.init(eventID: "journey", sourceAnchorIDs: [second.id, middle.id, stale.id, first.id])])
        let timeline = definition([.init(id: "events", collection: .events, scope: .book)], primitives: [.timeline])

        let whole = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let prepared = try CompositionRuntime.prepare(timeline, in: book, sourceSnapshot: whole)
        let item = try XCTUnwrap(CompositionRuntime.project(prepared)["events"]?.items.first)
        XCTAssertEqual(item.sourceDestinations, [.anchor(first), .anchor(second), .anchor(middle), .quotation(last)])
        XCTAssertEqual(item.evidence, book.events[0].evidence, "Reader links are a transient projection.")

        let page = try ReadingQuerySnapshot.freeze(scope: .page, in: book,
            context: .init(sourceHash: hash, unitID: "last", page: 3))
        let scoped = try CompositionRuntime.prepare(timeline, in: book, sourceSnapshot: page)
        let local = try XCTUnwrap(CompositionRuntime.project(scoped)["events"]?.items.first)
        XCTAssertEqual(local.sourceDestinations, [.quotation(last)])
    }

    func testTimelineUsesVerifiedPassagesAndKeepsPageLevelRecordsInTheirSavedSlots() throws {
        let excerpt = "🐯起行。复称在北。转入山口。"
        let pageText = excerpt + "复称在南。收队。"
        let units = [SourceUnit(id: "before", order: 1, chapter: "山口", page: 2, text: "前页。"),
                     SourceUnit(id: "page", order: 2, chapter: "山口", page: 3, text: pageText)]
        let hash = try BookImporter.sha256(Data(pageText.utf8))
        var book = BookProject(title: "原文顺序", originalName: "order.txt", sourceHash: hash, units: units)
        func event(_ id: String, _ quote: String) -> KnowledgeEvent {
            KnowledgeEvent(id: id, name: quote, evidence: [.init(unitID: "page", quote: quote)])
        }
        let late = try ReadingExperienceRuntime.createAnchor(sourceHash: hash, unitID: "page", quote: "复称", suffix: "在南", in: book)
        book.events = [event("a-end", "收队"), event("b-whole", pageText), event("c-repeat", "复称"),
                       event("d-anchored", "复称"), event("z-begin", "起行"),
                       .init(id: "prior-page", name: "前页", evidence: [.init(unitID: "before", quote: "前页。")])]
        book.temporalKnowledge = .init(anchors: [late],
            eventMetadata: [.init(eventID: "d-anchored", sourceAnchorIDs: [late.id])])
        let group = TimelineProgressGroup(id: "stage", title: "山口", eventIDs: ["a-end", "b-whole", "c-repeat", "d-anchored", "z-begin", "prior-page"])
        var layout = definition([.init(id: "events", collection: .events, scope: .book)], primitives: [.timeline])
        layout.parts[0].progressGroups = [group]
        let axis = TemporalAxis("narrative-domain:source-order")
        let items = try XCTUnwrap(CompositionRuntime.project(layout, in: book)["events"]?.items)
        let ordered = CompositionTimelineOrder.ordered(items, on: axis, groups: [group])
        XCTAssertEqual(ordered.map(\.id), ["prior-page", "z-begin", "b-whole", "c-repeat", "d-anchored", "a-end"])
        XCTAssertNil(items.first { $0.id == "b-whole" }?.eventSourcePosition)
        XCTAssertNil(items.first { $0.id == "c-repeat" }?.eventSourcePosition)
        XCTAssertEqual(items.first { $0.id == "z-begin" }?.eventSourcePosition?.offsetUTF16, 2)
        XCTAssertEqual(items.first { $0.id == "d-anchored" }?.eventSourcePosition?.offsetUTF16, late.utf16Location)
        XCTAssertEqual(ordered.compactMap { CompositionTimelineOrder.value($0, on: axis) }, [1, 2, 2, 2, 2, 2])

        let records = ordered.enumerated().map {
            TimelineEventLayout.Record(id: $0.element.id, title: $0.element.title,
                value: CompositionTimelineOrder.value($0.element, on: axis), sourceOrderRank: $0.offset)
        }
        XCTAssertEqual(TimelineEventLayout.overview(records, named: [group]).first?.records.map(\.id), ordered.map(\.id))
        XCTAssertEqual(TimelineEventLayout.groups(records, viewport: 2...2, width: 400, selectedID: nil).first?.records.map(\.id),
                       Array(ordered.dropFirst().map(\.id)))

        // A duplicate outside the granted excerpt cannot position a bare quote
        // or an anchor that resolves to that occurrence.
        let scoped = try ReadingQuerySnapshot.freeze(scope: .selection, in: book,
            context: .init(sourceHash: hash, unitID: "page", selectedText: excerpt, page: 3))
        let prepared = try CompositionRuntime.prepare(layout, in: book, sourceSnapshot: scoped)
        let visible = try XCTUnwrap(CompositionRuntime.project(prepared)["events"]?.items)
        XCTAssertEqual(Set(visible.map(\.id)), ["z-begin", "c-repeat", "d-anchored"])
        XCTAssertNil(visible.first { $0.id == "c-repeat" }?.eventSourcePosition)
        XCTAssertNil(visible.first { $0.id == "d-anchored" }?.eventSourcePosition)
    }

    func testInvalidContainerFeedbackNamesChildrenBeforeAnyGenericLayoutError() throws {
        let source = CompositionDataSource(id: "events", collection: .events)
        var value = definition([source])
        value.layout.append(.init(id: "single-container", kind: .column, children: [value.rootID]))
        value.rootID = "single-container"
        do { try CompositionRuntime.validate(value, in: fixture()); XCTFail("Invalid one-child container must be repaired") }
        catch let error as ReadingCompositionError {
            XCTAssertTrue(error.issues.contains { $0.path == "layout[1].children" })
            let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
            let issues = error.issues.map { ["path": $0.path, "reason": $0.reason] }
            let feedback = ReadingQueryFeedback.compositionIssues(issues, arguments: ["composition": encoded])
            XCTAssertTrue(feedback.contains { ($0["path"] as? String) == "/composition/layout/1/children" })
        }
    }

    private func fixture() throws -> BookProject {
        let units = [SourceUnit(id: "u1", order: 0, chapter: "一", page: 1, text: "208年，神秘人到江陵，刘备参加南征。"),
                     SourceUnit(id: "u2", order: 1, chapter: "二", page: 2, text: "209年，神秘人其实是曹操，曹操返回许都。")]
        var book = BookProject(title: "组合读本", originalName: "history.txt", sourceHash: try BookImporter.sha256(Data(units.map(\.text).joined().utf8)), units: units)
        PluginEngine.seed(&book)
        let first = Evidence(unitID: "u1", quote: units[0].text), second = Evidence(unitID: "u2", quote: units[1].text)
        book.entities = [KnowledgeEntity(id: "cao", typeID: "person", name: "曹操", summary: "结局信息", properties: ["身份": "后文揭示"], aliases: ["神秘人"], evidence: [first, second]),
            KnowledgeEntity(id: "liu", typeID: "person", name: "刘备", evidence: [first]),
            KnowledgeEntity(id: "jiangling", typeID: "place", name: "江陵", latitude: 30.3, longitude: 112.2, evidence: [first]),
            KnowledgeEntity(id: "xudu", typeID: "place", name: "许都", latitude: 34, longitude: 113.8, evidence: [second])]
        book.events = [KnowledgeEvent(id: "campaign", name: "南征", dateText: "208年", startYear: 208, placeIDs: ["jiangling"], participantIDs: ["cao", "liu"], evidence: [first])]
        book.relations = [KnowledgeRelation(id: "relation", fromID: "cao", toID: "liu", label: "同行", evidence: [first])]
        book.documents = [DocumentRecord(id: "d1", title: "本页笔记", linkedIDs: ["cao"], evidence: [first]),
            DocumentRecord(id: "d2", title: "后页笔记", linkedIDs: ["cao"], evidence: [second]), DocumentRecord(id: "d3", title: "个人笔记")]
        book.nodes = [CanvasNode(id: "node1", targetID: "d1"), CanvasNode(id: "node2", targetID: "d2")]
        book.edges = [CanvasEdge(id: "edge", fromID: "node1", toID: "node2", label: "对比")]
        let anchors = try units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: $0.id, quote: $0.text, in: book) }
        func year(_ value: Int) -> TemporalExtent { TemporalExtent(sourceText: "\(value)年", calendar: "gregorian", start: TemporalDate(year: value), precision: .year, uncertainty: .exact) }
        book.temporalKnowledge = TemporalKnowledgeState(anchors: anchors,
            presences: [EntityPresence(id: "p208", entityID: "cao", placeID: "jiangling", extent: year(208), action: "抵达", sourceAnchorIDs: [anchors[0].id], assertion: .explicit),
                EntityPresence(id: "p209", entityID: "cao", placeID: "xudu", extent: year(209), action: "返回", sourceAnchorIDs: [anchors[1].id], assertion: .explicit)],
            participations: [Participation(id: "part", entityID: "liu", eventID: "campaign", role: "参加", extent: year(208), sourceAnchorIDs: [anchors[0].id], assertion: .explicit)],
            eventMetadata: [EventTemporalMetadata(eventID: "campaign", extent: year(208), sourceAnchorIDs: [anchors[0].id], assertion: .explicit)])
        return book
    }
    private func definition(_ sources: [CompositionDataSource], primitives: [CompositionPrimitive]? = nil) -> CompositionDefinition {
        let parts = sources.enumerated().map { index, source in CompositionPart(id: "p\(index)", primitive: primitives?[index] ?? .objectList,
            sourceID: source.id, selectionGroup: source.selectionGroup, timeGroup: source.timeGroup) }
        var layout = parts.map { CompositionLayoutNode(id: "l." + $0.id, kind: .part, partID: $0.id) }
        if parts.count > 1 { layout.append(CompositionLayoutNode(id: "root", kind: .column, children: layout.map(\.id))) }
        return CompositionDefinition(sources: sources, parts: parts, layout: layout, rootID: parts.count == 1 ? layout[0].id : "root")
    }

    private func traversalFixture() throws -> BookProject {
        let units = [SourceUnit(id: "u1", order: 0, chapter: "前文", page: 1, text: "概念甲、概念乙、概念丙、概念丁、概念庚。前提与结论。208年旧事，209年关系变更。"),
            SourceUnit(id: "u2", order: 1, chapter: "后文", page: 2, text: "后文概念戊带来新增关联。")]
        let hash = try BookImporter.sha256(Data(units.map(\.text).joined().utf8))
        var book = BookProject(title: "关系与对照", originalName: "arguments.txt", sourceHash: hash, units: units)
        PluginEngine.seed(&book)
        book.types += [EntityType(id: "proof-concept", name: "概念", fields: [TypeField(key: "definition", label: "定义"), TypeField(key: "condition", label: "条件")]),
            EntityType(id: "proof-claim", name: "论点", fields: [TypeField(key: "reason", label: "理由")])]
        let first = Evidence(unitID: "u1", quote: units[0].text), second = Evidence(unitID: "u2", quote: units[1].text)
        book.entities = [KnowledgeEntity(id: "a", typeID: "proof-concept", name: "概念甲", properties: ["definition": "前提", "condition": "结论"], evidence: [first]),
            KnowledgeEntity(id: "b", typeID: "proof-concept", name: "概念乙", properties: ["definition": "结论"], evidence: [first]),
            KnowledgeEntity(id: "c", typeID: "proof-concept", name: "概念丙", evidence: [first]),
            KnowledgeEntity(id: "d", typeID: "proof-claim", name: "概念丁", properties: ["reason": "前提"], evidence: [first]),
            KnowledgeEntity(id: "e", typeID: "proof-concept", name: "后文概念戊", properties: ["definition": "新增关联"], evidence: [second]),
            KnowledgeEntity(id: "g", typeID: "proof-concept", name: "概念庚", evidence: [first])]
        func proof(_ quote: String, future: Bool = false) -> [Evidence] { [Evidence(unitID: future ? "u2" : "u1", quote: quote)] }
        book.relations = [KnowledgeRelation(id: "ab", fromID: "a", toID: "b", label: "依赖", evidence: proof("前提")),
            KnowledgeRelation(id: "ab2", fromID: "a", toID: "b", label: "依赖", evidence: proof("结论")),
            KnowledgeRelation(id: "bc", fromID: "b", toID: "c", label: "依赖", evidence: proof("概念乙")),
            KnowledgeRelation(id: "ca", fromID: "c", toID: "a", label: "回指", evidence: proof("概念丙")),
            KnowledgeRelation(id: "self", fromID: "b", toID: "b", label: "依赖", evidence: proof("前提")),
            KnowledgeRelation(id: "ba", fromID: "b", toID: "a", label: "反对", evidence: proof("结论")),
            KnowledgeRelation(id: "ad", fromID: "a", toID: "d", label: "解释", evidence: proof("概念甲")),
            KnowledgeRelation(id: "dc", fromID: "d", toID: "c", label: "解释", evidence: proof("概念丁")),
            KnowledgeRelation(id: "future", fromID: "a", toID: "e", label: "依赖", evidence: proof("新增关联", future: true)),
            KnowledgeRelation(id: "futureBridge", fromID: "e", toID: "g", label: "依赖", evidence: proof("新增关联", future: true)),
            KnowledgeRelation(id: "eventIn", fromID: "a", toID: "ev", label: "事件链", evidence: proof("旧事")),
            KnowledgeRelation(id: "eventOut", fromID: "ev", toID: "c", label: "事件链", evidence: proof("旧事")),
            KnowledgeRelation(id: "timed", fromID: "a", toID: "g", label: "时限", evidence: proof("关系变更"))]
        book.events = [KnowledgeEvent(id: "ev", name: "旧事", dateText: "208年", startYear: 208, evidence: [first])]
        let anchors = try units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: hash, unitID: $0.id, quote: $0.text, in: book) }
        func extent(_ year: Int) -> TemporalExtent { TemporalExtent(sourceText: "\(year)年", calendar: "gregorian", start: TemporalDate(year: year), precision: .year, uncertainty: .exact) }
        book.temporalKnowledge = TemporalKnowledgeState(anchors: anchors,
            eventMetadata: [EventTemporalMetadata(eventID: "ev", extent: extent(208), sourceAnchorIDs: [anchors[0].id], assertion: .explicit)],
            relationMetadata: [RelationTemporalMetadata(id: "timed-209", relationID: "timed", validity: extent(209), sourceAnchorIDs: [anchors[0].id], assertion: .explicit)])
        return book
    }

    func testOldViewsRoundTripAndClosedTypedCompositionValidation() throws {
        let book = try fixture()
        let old = try JSONDecoder().decode(ViewDefinition.self, from: Data(#"{"id":"old","title":"旧组件","kind":"map"}"#.utf8))
        XCTAssertNil(old.composition)
        var value = definition([CompositionDataSource(id: "objects", collection: .objects)])
        value.layout[0].dock = .bottomTrailing
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(CompositionDefinition.self, from: data), value)
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: book))
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]); raw["script"] = "readFile('/secret')"
        XCTAssertThrowsError(try JSONDecoder().decode(CompositionDefinition.self, from: JSONSerialization.data(withJSONObject: raw)))
        value.version = 9; XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book))
        value.version = 1; value.layout.append(CompositionLayoutNode(id: "orphan", kind: .part, partID: value.parts[0].id))
        XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book))
        value = definition([CompositionDataSource(id: "objects", collection: .objects)])
        value.layout[0].children = [value.rootID]; XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book))
        value = definition([CompositionDataSource(id: "objects", collection: .objects)])
        value.sources[0].filters = [CompositionFilter(field: "properties.unregistered", operation: .exists)]
        XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book))
        value.sources[0].filters = []; value.parts[0].timeGroup = "other"
        XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book))
    }

    func testCanvasPresentationIsGenericRoundTripsAndDoesNotStoreFacts() throws {
        let book = try fixture()
        var value = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        try CompositionRuntime.validate(value, in: book)
        XCTAssertEqual(value.canvasMapPart?.primitive, .map)
        XCTAssertEqual(value.parts(inLayout: "detail-tabs").map(\.primitive), [.objectDetail, .objectList, .relations, .markdown])
        let before = try JSONEncoder().encode(book)
        let decoded = try JSONDecoder().decode(CompositionDefinition.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(decoded, value); XCTAssertEqual(Set([decoded, value]).count, 1)
        let empty = try CompositionRuntime.project(value, in: book)
        XCTAssertEqual(empty["details"]?.items.count, 0)
        let selected = try CompositionRuntime.project(value, in: book, selections: ["main": ["cao"]])
        XCTAssertEqual(selected["details"]?.items.first?.objectID, "cao")
        XCTAssertEqual(try JSONEncoder().encode(book).count, before.count)
        // Layout can put a list over a map without any historical/battle name.
        value.parts = [.init(id: "surface", primitive: .map, sourceID: "all"), .init(id: "card", primitive: .objectList, sourceID: "all")]
        value.sources = [.init(id: "all", collection: .objects, scope: .book)]
        value.layout = [.init(id: "root", kind: .overlay, children: ["background", "foreground"]),
            .init(id: "background", kind: .part, partID: "surface"),
            .init(id: "foreground", kind: .part, partID: "card", dock: .topLeading, presentation: .contextual)]
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: book))
        XCTAssertEqual(value.canvasMapPart?.id, "surface")
    }
    func testContextualPresentationOnlyBelongsToAnOverlayCard() throws {
        let book = try fixture()
        let valid = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        for target in ["root", "map-frame", "detail-frame"] {
            var value = valid
            value.layout[value.layout.firstIndex { $0.id == target }!].presentation = .contextual
            XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book), target)
        }
        var value = valid
        value.layout[value.layout.firstIndex { $0.id == "root" }!].kind = .column
        XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book))
        value = valid
        value.layout[value.layout.firstIndex { $0.id == "detail-tabs" }!].presentation = nil
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: book), "旧布局没有新字段仍可读")
        XCTAssertEqual(value.canvasMapPart?.id, "map")
    }
    func testFloatingCardsStayWithinViewportAndAvoidTimelineWhenRoomExists() throws {
        for viewport in [CGSize(width: 1320, height: 780), CGSize(width: 800, height: 580), CGSize(width: 360, height: 480), .zero] {
            for dock in FloatingPanelDock.allCases {
                let frame = CompositionCanvasLayout.docked(size: CGSize(width: 600, height: 280), in: viewport, dock: dock)
                XCTAssertTrue(frame.minX >= 0 && frame.minY >= 0)
                XCTAssertTrue(frame.width.isFinite && frame.height.isFinite)
                XCTAssertLessThanOrEqual(frame.maxX, max(1, viewport.width))
                XCTAssertLessThanOrEqual(frame.maxY, max(1, viewport.height))
                for point in [CGPoint.zero, CGPoint(x: 790, y: 570), CGPoint(x: -100, y: -100), CGPoint(x: CGFloat.infinity, y: CGFloat.nan)] {
                    let detail = CompositionCanvasLayout.contextual(size: CGSize(width: 410, height: 430), near: point, in: viewport, avoiding: [frame])
                    XCTAssertTrue(detail.minX >= 0 && detail.minY >= 0)
                    XCTAssertLessThanOrEqual(detail.maxX, max(1, viewport.width))
                    XCTAssertLessThanOrEqual(detail.maxY, max(1, viewport.height))
                }
            }
        }
        let size = CGSize(width: 1320, height: 780)
        let timeline = CompositionCanvasLayout.docked(size: CGSize(width: 600, height: 280), in: size, dock: .bottomLeading)
        let detail = CompositionCanvasLayout.contextual(size: CGSize(width: 400, height: 450), near: CGPoint(x: 720, y: 350), in: size, avoiding: [timeline])
        XCTAssertTrue(detail.intersection(timeline).isNull || detail.intersection(timeline).isEmpty)
        XCTAssertFalse(detail.contains(CGPoint(x: 720, y: 350)), "卡片不盖住选中的标记")
    }
    func testAutoSizedDetailsClearTheTimelineInATallNarrowWindow() throws {
        var value = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        let detail = try XCTUnwrap(value.layout.firstIndex { $0.id == "detail-tabs" })
        let axis = try XCTUnwrap(value.layout.firstIndex { $0.id == "timeline-frame" })
        value.layout[detail].preferredHeight = 334
        value.layout[axis].preferredHeight = 296
        let size = CGSize(width: 755, height: 690)
        let automatic = ["timeline-frame": CGPoint(x: 12 / 755.0, y: 338 / 690.0),
                         "detail-tabs": CGPoint(x: 483 / 755.0, y: 76 / 690.0)]
        let fitted = CompositionCanvasLayout.frames(in: value, viewport: size, automaticPositions: automatic)
        let tabs = try XCTUnwrap(fitted["detail-tabs"]), timeline = try XCTUnwrap(fitted["timeline-frame"])
        XCTAssertGreaterThanOrEqual(tabs.height, 190)
        XCTAssertLessThanOrEqual(tabs.maxY, timeline.minY - 12 + 0.001)
        XCTAssertLessThan(abs(tabs.minX - 483), 0.001)
        XCTAssertEqual(tabs.minY, 76)
        let manualPosition = CompositionCanvasLayout.frames(in: value, viewport: size,
            positions: ["detail-tabs": automatic["detail-tabs"]!], automaticPositions: automatic)
        XCTAssertEqual(manualPosition["detail-tabs"]?.height, 334)
        let manualSize = CompositionCanvasLayout.frames(in: value, viewport: size,
            sizes: ["detail-tabs": CGSize(width: 270, height: 315)], automaticPositions: automatic)
        XCTAssertEqual(manualSize["detail-tabs"]?.height, 315)
        XCTAssertEqual(CompositionCanvasLayout.collapsedHeight(in: value, layoutID: "detail-tabs", width: 260, collapsed: ["detail"]), 106)
    }

    func testAutomaticallySizedTabbedDetailLeavesShortTimelineControlsExposed() throws {
        var value = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        let detail = try XCTUnwrap(value.layout.firstIndex { $0.id == "detail-tabs" })
        let axis = try XCTUnwrap(value.layout.firstIndex { $0.id == "timeline-frame" })
        value.layout[detail].preferredHeight = 334
        value.layout[axis].preferredHeight = 312
        let viewport = CGSize(width: 760, height: 580)
        let origins = ["timeline-frame": CGPoint(x: 200 / 760.0, y: 255 / 580.0),
                       "detail-tabs": CGPoint(x: 480 / 760.0, y: 76 / 580.0)]
        let frames = CompositionCanvasLayout.frames(in: value, viewport: viewport, timelineShelves: ["timeline": .annotations],
                                                    automaticPositions: origins)
        let tabs = try XCTUnwrap(frames["detail-tabs"])
        let timeline = try XCTUnwrap(frames["timeline-frame"])
        XCTAssertLessThan(abs(tabs.height - 167), 0.01)
        XCTAssertLessThan(abs(timeline.minY - tabs.maxY - 12), 0.01)
    }
    func testCanvasCardsAvoidReservedControlsAndEachOtherWithoutMovingMapFacts() throws {
        var value = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        value.parts = [.init(id: "map", primitive: .map, sourceID: "all"),
            .init(id: "list", primitive: .objectList, sourceID: "all"),
            .init(id: "axis", primitive: .timeline, sourceID: "all"),
            .init(id: "detail", primitive: .objectDetail, sourceID: "all")]
        value.sources = [.init(id: "all", collection: .objects)]
        value.layout = [.init(id: "root", kind: .overlay, children: ["back", "left", "bottom", "right"]),
            .init(id: "back", kind: .part, partID: "map"),
            .init(id: "left", kind: .part, partID: "list", fraction: 0.3, dock: .topLeading),
            .init(id: "bottom", kind: .part, partID: "axis", fraction: 0.52, dock: .bottomCenter),
            .init(id: "right", kind: .part, partID: "detail", fraction: 0.33, presentation: .contextual)]
        let viewport = CGSize(width: 1320, height: 780)
        let control = CGRect(x: 1102, y: 76, width: 206, height: 52)
        let frames = CompositionCanvasLayout.frames(in: value, viewport: viewport,
            anchors: ["main": CGPoint(x: 1180, y: 180)], avoiding: [control])
        let rects = [control] + frames.keys.sorted().compactMap { frames[$0] }
        for i in rects.indices { for j in rects.indices where j > i {
            XCTAssertTrue(rects[i].intersection(rects[j]).isNull || rects[i].intersection(rects[j]).isEmpty)
        } }
        XCTAssertLessThan(try XCTUnwrap(frames["left"]).height, 480)
        XCTAssertLessThan(try XCTUnwrap(frames["right"]).height, 480)
        let collapsed = CompositionCanvasLayout.frames(in: value, viewport: viewport, collapsed: ["list"], visible: ["left", "bottom"])
        XCTAssertEqual(collapsed["left"]?.height, 60); XCTAssertNil(collapsed["right"])
        for size in [CGSize(width: 360, height: 480), .zero, CGSize(width: CGFloat.nan, height: CGFloat.infinity)] {
            for frame in CompositionCanvasLayout.frames(in: value, viewport: size).values {
                XCTAssertTrue(frame.width.isFinite && frame.height.isFinite && frame.minX >= 0 && frame.minY >= 0)
                XCTAssertLessThanOrEqual(frame.maxX, size.width.isFinite ? max(1, size.width) : 1)
                XCTAssertLessThanOrEqual(frame.maxY, size.height.isFinite ? max(1, size.height) : 1)
            }
        }
    }
    func testNarrowTableShortensAboveBottomAxisWithoutMovingEitherCard() throws {
        let viewport = CGSize(width: 740, height: 686)
        let value = CompositionDefinition(sources: [.init(id: "events", collection: .events)],
            parts: [.init(id: "map", primitive: .map, sourceID: "events"), .init(id: "axis", primitive: .timeline, sourceID: "events"),
                    .init(id: "table", primitive: .table, sourceID: "events", columns: [.init(field: "name")])],
            layout: [.init(id: "root", kind: .overlay, children: ["back", "top", "bottom"]), .init(id: "back", kind: .part, partID: "map"),
                     .init(id: "top", kind: .part, partID: "table", fraction: 0.34, dock: .topTrailing, preferredHeight: 380),
                     .init(id: "bottom", kind: .part, partID: "axis", fraction: 0.5, dock: .bottomLeading, preferredHeight: 300)], rootID: "root")
        let origins = ["top": CGPoint(x: 468 / 740.0, y: 76 / 686.0), "bottom": CGPoint(x: 12 / 740.0, y: 334 / 686.0)]
        let result = CompositionCanvasLayout.frames(in: value, viewport: viewport, automaticPositions: origins)
        let table = try XCTUnwrap(result["top"]), axis = try XCTUnwrap(result["bottom"])
        XCTAssertLessThan(abs(table.minX - 468), 0.001); XCTAssertLessThan(abs(table.minY - 76), 0.001)
        XCTAssertLessThan(abs(axis.minY - 334), 0.001); XCTAssertLessThan(abs(table.maxY - axis.minY + 12), 0.001)
        XCTAssertEqual(CompositionCanvasLayout.frames(in: value, viewport: viewport, visible: ["top"], automaticPositions: origins)["top"]?.height, 380)
        XCTAssertEqual(CompositionCanvasLayout.frames(in: value, viewport: viewport, positions: ["top": origins["top"]!], automaticPositions: origins)["top"]?.height, 380)
        XCTAssertEqual(CompositionCanvasLayout.frames(in: value, viewport: viewport, positions: ["bottom": origins["bottom"]!], automaticPositions: origins)["top"]?.height, 380)
        XCTAssertEqual(CompositionCanvasLayout.frames(in: value, viewport: viewport, sizes: ["top": CGSize(width: 260, height: 360)], automaticPositions: origins)["top"]?.height, 360)
    }
    func testPreferredHeightOnlyBelongsToOverlayCardsAndRoundTrips() throws {
        let book = try fixture()
        var value = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        let card = try XCTUnwrap(value.layout.firstIndex { $0.id == "detail-tabs" })
        value.layout[card].preferredHeight = 300
        try CompositionRuntime.validate(value, in: book)
        let decoded = try JSONDecoder().decode(CompositionDefinition.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(decoded, value); XCTAssertEqual(decoded.layout[card].preferredHeight, 300)
        for bad in [119.0, 641, Double.infinity, Double.nan] {
            value.layout[card].preferredHeight = bad; XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book))
        }
        value.layout[card].preferredHeight = nil
        value.layout[value.layout.firstIndex { $0.id == "map-frame" }!].preferredHeight = 300
        XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book))
    }
    func testLayoutFeedbackListsIndependentIDGroupAndUnusedSourceMistakesTogether() throws {
        var value = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        value.parts[2].timeGroup = "a-different-clock"
        value.parts[3].columns = [.init(field: "name")]
        value.sources.append(.init(id: "unused", collection: .relations))
        value.layout[0].children[0] = "map"
        do {
            try CompositionRuntime.validate(value, in: fixture()); XCTFail("不猜布局、不自动删除字段")
        } catch let error as ReadingCompositionError {
            let paths = error.issues.map(\.path)
            XCTAssertTrue(paths.contains("parts[2].timeGroup"))
            XCTAssertTrue(paths.contains("parts[3].columns"))
            XCTAssertTrue(paths.contains("sources[5]"))
            XCTAssertTrue(paths.contains("layout[0].children[0]"))
            XCTAssertLessThanOrEqual(paths.count, 32)
        }
    }
    func testDuplicateLayoutDoesNotHideIndependentDataSourceFailures() throws {
        let book = try traversalFixture()
        var value = definition([
            .init(id: "links", collection: .objects),
            .init(id: "comparison", collection: .objects),
            .init(id: "details", collection: .objects, typeIDs: ["unregistered"], limit: 201)
        ], primitives: [.relations, .table, .objectDetail])
        value.parts[1].columns = [.init(field: "name")]
        let detailLayoutID = value.layout[2].id
        value.layout[2].id = value.layout[1].id
        do {
            try CompositionRuntime.validate(value, in: book)
            XCTFail("必须先修正独立的布局与资料源错误")
        } catch let error as ReadingCompositionError {
            let paths = Set(error.issues.map(\.path))
            XCTAssertEqual(paths, ["layout[2].id", "parts[0].sourceID", "sources[1].typeIDs", "sources[2].typeIDs[0]", "sources[2].limit"])
            XCTAssertTrue(error.issues.contains { $0.path == "parts[0].sourceID" && $0.reason.contains("relations") })
            XCTAssertTrue(error.issues.contains { $0.path == "sources[2].typeIDs[0]" && $0.reason.contains("proof-concept") })
        }

        value.layout[2].id = detailLayoutID
        value.sources[0].collection = .relations
        value.sources[1].typeIDs = ["proof-concept"]
        value.sources[2].typeIDs = []
        value.sources[2].limit = 200
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: book))
    }
    func testOmittedGroupsFollowConnectedSourcesWithoutJoiningIndependentLayoutSiblings() throws {
        let raw = #"{"sources":[{"id":"events","collection":"events","scope":"book","selectionGroup":"events-selection","timeGroup":"events-time"},{"id":"places","collection":"objects","scope":"book","selectionGroup":"places-selection","timeGroup":"places-time"}],"parts":[{"id":"time","primitive":"time.axis","sourceID":"events"},{"id":"detail","primitive":"object.detail","sourceID":"events"},{"id":"map","primitive":"geo.map","sourceID":"places"}],"layout":[{"id":"root","kind":"row","children":["a","b","c"]},{"id":"a","kind":"part","partID":"time"},{"id":"b","kind":"part","partID":"detail"},{"id":"c","kind":"part","partID":"map"}],"rootID":"root"}"#
        let value = try JSONDecoder().decode(CompositionDefinition.self, from: Data(raw.utf8))
        XCTAssertEqual(value.parts.map(\.selectionGroup), ["events-selection", "events-selection", "places-selection"])
        XCTAssertEqual(value.parts.map(\.timeGroup), ["events-time", "events-time", "places-time"])
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: fixture()))
        let projection = try CompositionRuntime.project(value, in: fixture())
        XCTAssertEqual(projection["events"]?.items.map(\.id), ["campaign"])
        XCTAssertEqual(Set(projection["places"]?.items.map(\.id) ?? []), ["cao", "liu", "jiangling", "xudu", "campaign"])
    }
    func testMapAndIndependentActionSourceInheritUniqueExplicitGroupAndSaveItCanonically() throws {
        let raw = #"{"sources":[{"id":"places","collection":"objects","scope":"book"},{"id":"actions","collection":"relations","scope":"book"}],"parts":[{"id":"map","primitive":"geo.map","sourceID":"places","routeSourceID":"actions","selectionGroup":"battle","timeGroup":"clock"}],"layout":[{"id":"root","kind":"part","partID":"map"}],"rootID":"root"}"#
        let value = try JSONDecoder().decode(CompositionDefinition.self, from: Data(raw.utf8))
        XCTAssertEqual(value.sources.map(\.selectionGroup), ["battle", "battle"])
        XCTAssertEqual(value.sources.map(\.timeGroup), ["clock", "clock"])
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: fixture()))
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(CompositionDefinition.self, from: data), value)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sources = try XCTUnwrap(saved["sources"] as? [[String: Any]])
        XCTAssertEqual(sources[0]["timeGroup"] as? String, "clock", "下次打开不再依赖省略项推导")
    }
    func testCanvasMapAndItsSingleFloatingTimelineShareOnlyUnspecifiedGroups() throws {
        let raw = #"{"sources":[{"id":"places","collection":"objects"},{"id":"actions","collection":"relations"},{"id":"events","collection":"events","selectionGroup":"battle","timeGroup":"clock"}],"parts":[{"id":"map","primitive":"geo.map","sourceID":"places","routeSourceID":"actions"},{"id":"time","primitive":"time.axis","sourceID":"events"}],"layout":[{"id":"root","kind":"overlay","children":["base","float"]},{"id":"base","kind":"part","partID":"map"},{"id":"float","kind":"part","partID":"time","dock":"bottomCenter"}],"rootID":"root"}"#
        let value = try JSONDecoder().decode(CompositionDefinition.self, from: Data(raw.utf8))
        XCTAssertEqual(value.parts.map(\.selectionGroup), ["battle", "battle"])
        XCTAssertEqual(value.sources.map(\.timeGroup), ["clock", "clock", "clock"])
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: fixture()))
        XCTAssertEqual(try JSONDecoder().decode(CompositionDefinition.self, from: JSONEncoder().encode(value)), value)
        let independent = raw.replacingOccurrences(of: #""routeSourceID":"actions""#, with: #""routeSourceID":"actions","selectionGroup":"main","timeGroup":"main""#)
        let explicit = try JSONDecoder().decode(CompositionDefinition.self, from: Data(independent.utf8))
        XCTAssertEqual(explicit.parts.map(\.selectionGroup), ["main", "battle"])
        XCTAssertEqual(explicit.sources.map(\.timeGroup), ["main", "main", "clock"])
        XCTAssertNoThrow(try CompositionRuntime.validate(explicit, in: fixture()))
    }
    func testExplicitGroupConflictsStayInvalidAndFeedbackProvidesValuesToRepair() throws {
        var value = definition([CompositionDataSource(id: "events", collection: .events, timeGroup: "clock")], primitives: [.timeline])
        value.parts[0].timeGroup = "another-clock"
        let decoded = try JSONDecoder().decode(CompositionDefinition.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(decoded, value, "不能把显式冲突悄悄归并")
        do { try CompositionRuntime.validate(decoded, in: fixture()); XCTFail("明确冲突仍需模型修正") }
        catch let error as ReadingCompositionError {
            let issue = try XCTUnwrap(error.issues.first { $0.path == "parts[0].timeGroup" })
            XCTAssertEqual(issue.currentValue, "another-clock"); XCTAssertEqual(issue.expectedValue, "clock")
            XCTAssertTrue(issue.reason.contains("events")); XCTAssertFalse(issue.reason.contains("省略时默认main"))
        }
    }
    func testAllOmittedGroupsKeepLegacyMainAndDuplicateIDsReachValidationSafely() throws {
        let raw = #"{"sources":[{"id":"s","collection":"events","scope":"book"}],"parts":[{"id":"p","primitive":"time.axis","sourceID":"s"}],"layout":[{"id":"root","kind":"part","partID":"p"}],"rootID":"root"}"#
        let value = try JSONDecoder().decode(CompositionDefinition.self, from: Data(raw.utf8))
        XCTAssertEqual(value.sources[0].selectionGroup, "main"); XCTAssertEqual(value.parts[0].timeGroup, "main")
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: fixture()))
        var duplicate = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        let sources = try XCTUnwrap(duplicate["sources"] as? [[String: Any]]); duplicate["sources"] = sources + sources
        let decoded = try JSONDecoder().decode(CompositionDefinition.self, from: JSONSerialization.data(withJSONObject: duplicate))
        XCTAssertEqual(decoded.sources.count, 2)
        XCTAssertThrowsError(try CompositionRuntime.validate(decoded, in: fixture()))
    }
    func testAmbiguousGroupDefaultsNeverChooseBetweenTwoExplicitNames() throws {
        let raw = #"{"sources":[{"id":"events","collection":"events","scope":"book"}],"parts":[{"id":"time","primitive":"time.axis","sourceID":"events","timeGroup":"clock-a"},{"id":"detail","primitive":"object.detail","sourceID":"events","timeGroup":"clock-b"}],"layout":[{"id":"root","kind":"row","children":["a","b"]},{"id":"a","kind":"part","partID":"time"},{"id":"b","kind":"part","partID":"detail"}],"rootID":"root"}"#
        let value = try JSONDecoder().decode(CompositionDefinition.self, from: Data(raw.utf8))
        XCTAssertEqual(value.sources[0].timeGroup, "main")
        XCTAssertEqual(value.parts.map(\.timeGroup), ["clock-a", "clock-b"])
        XCTAssertThrowsError(try CompositionRuntime.validate(value, in: fixture()))
    }
    func testEventTableReadsSharedFieldsWithoutRedundantTypeDeclaration() throws {
        let book = try fixture()
        var value = definition([CompositionDataSource(id: "events", collection: .events, scope: .book)], primitives: [.table])
        value.parts[0].columns = [.init(field: "name"), .init(field: "properties.dateText"), .init(field: "properties.kind"), .init(field: "properties.phaseOrder")]
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: book))
        let item = try XCTUnwrap(CompositionRuntime.project(value, in: book)["events"]?.items.first)
        XCTAssertEqual(item.id, "campaign"); XCTAssertEqual(CompositionRuntime.tableValue("properties.dateText", in: item), "208年")
        let columns = try XCTUnwrap(value.parts[0].columns)
        let empty = CompositionRuntime.emptyTableFields(columns, items: [item], partial: false)
        XCTAssertTrue(empty.contains("properties.phaseOrder"))
        XCTAssertFalse(empty.contains("name") || empty.contains("properties.dateText"))
        XCTAssertTrue(CompositionRuntime.emptyTableFields(columns, items: [item], partial: true).isEmpty)
        XCTAssertTrue(CompositionRuntime.emptyTableFields(columns, items: [], partial: false).isEmpty)
        var invalid = value; invalid.parts[0].columns = [.init(field: "properties.unregistered")]
        XCTAssertThrowsError(try CompositionRuntime.validate(invalid, in: book), "省略类型不放开任意字段")
    }
    func testStageFilterUsesCanonicalParentAndEventMetadataWithoutChangingFacts() throws {
        var book = try fixture()
        let proof = book.events[0].evidence, anchor = try XCTUnwrap(book.temporalKnowledge?.anchors.first?.id)
        book.events.append(.init(id: "retreat", name: "返回江陵", dateText: "208年", placeIDs: ["jiangling"], evidence: proof))
        book.temporalKnowledge?.eventMetadata.append(.init(eventID: "retreat", kind: "retreat", parentEventID: "campaign", phaseOrder: 1,
            sourceAnchorIDs: [anchor], assertion: .explicit))
        let before = book
        let source = CompositionDataSource(id: "stages", collection: .events, scope: .book,
            filters: [.init(field: "parentEventID", operation: .equals, value: "campaign"), .init(field: "properties.kind", operation: .equals, value: "retreat")])
        let value = definition([source], primitives: [.timeline])
        let result = try CompositionRuntime.project(value, in: book)
        XCTAssertEqual(result["stages"]?.items.map(\.id), ["retreat"])
        XCTAssertEqual(result["stages"]?.items.first?.references["parentEvent"], ["campaign"])
        XCTAssertEqual(book.events, before.events); XCTAssertEqual(book.temporalKnowledge, before.temporalKnowledge)
        var hiddenParent = book
        hiddenParent.events[0].evidence = [Evidence(unitID: "u2", quote: hiddenParent.units[1].text)]
        let futureAnchor = try XCTUnwrap(hiddenParent.temporalKnowledge?.anchors.last?.id)
        hiddenParent.temporalKnowledge?.eventMetadata[0].sourceAnchorIDs = [futureAnchor]
        let scoped = try CompositionRuntime.project(value, in: hiddenParent, boundary: .init(allowedUnitIDs: ["u1"]))
        XCTAssertTrue(scoped["stages"]?.items.isEmpty == true, "父事件不可见时，筛选不能泄露阶段归属")
        let unfiltered = definition([.init(id: "visible", collection: .events, scope: .book)])
        let independentlyVisible = try CompositionRuntime.project(unfiltered, in: hiddenParent, boundary: .init(allowedUnitIDs: ["u1"]))
        XCTAssertTrue(independentlyVisible["visible"]?.items.contains { $0.id == "retreat" } == true, "不锁住有独立出处的子事件")
    }
    func testStageNamesInObjectKindReturnActionableFilterErrorRatherThanAnEmptyDisplay() throws {
        let source = CompositionDataSource(id: "stages", collection: .events, scope: .book,
            filters: [.init(field: "kind", operation: .oneOf, values: ["放火", "乌林", "华容道"])])
        do { try CompositionRuntime.validate(definition([source], primitives: [.timeline]), in: fixture()); XCTFail("不能把阶段名当对象类别静默显示空列表") }
        catch let error as ReadingCompositionError {
            let issue = try XCTUnwrap(error.issues.first { $0.path == "sources[0].filters[0]" })
            XCTAssertTrue(issue.reason.contains("parentEventID")); XCTAssertTrue(issue.reason.contains("properties.kind"))
        }
    }
    func testModelCanRepairLayoutFromStructuredFeedbackBeforeHostNavigation() async throws {
        actor Counter { var value = 0; func add() { value += 1 } }
        let book = try fixture(), valid = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        var invalid = valid; invalid.parts[2].timeGroup = "wrong"; invalid.layout[0].children[0] = "map"
        var requests = 0
        let hostCalls = Counter()
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in
            await hostCalls.add()
            return Data(#"{"ok":true,"status":"success","opened":true,"analysisCreated":false,"rendererID":"reading.composition","viewID":"opened"}"#.utf8)
        })
        _ = try await ReadingAnswerEngine.run(question: "把资料做成地图工作台", project: book,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "u1"), scope: .page, history: [], memory: nil, memoryEnabled: false,
            documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 3, hostTools: host,
            preferences: .init(interaction: .functional)) { messages, _, _, _ in
                requests += 1
                if requests == 2 {
                    let feedback = messages.last?["content"] as? String ?? ""
                    let receipt = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(feedback.utf8)) as? [String: Any])
                    let paths = (receipt["compositionIssues"] as? [[String: Any]])?.compactMap { $0["path"] as? String } ?? []
                    XCTAssertTrue(paths.contains("/composition/parts/2/timeGroup"))
                    XCTAssertTrue(paths.contains("/composition/layout/0/children/0"))
                    let count = await hostCalls.value; XCTAssertEqual(count, 0)
                }
                if requests <= 2 {
                    let args = String(decoding: try JSONEncoder().encode(ReadingComponentRequest(componentID: "reading.composition", composition: requests == 1 ? invalid : valid)), as: UTF8.self)
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil,
                        tool_calls: [.init(id: "show-\(requests)", type: "function", function: .init(name: "component_show", arguments: args))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
                }
                return .init(message: .init(role: "assistant", content: "工作台已打开。", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
            }
        let count = await hostCalls.value
        XCTAssertEqual(requests, 3); XCTAssertEqual(count, 1)
    }
    func testContextualCardNeedsAReachableSelectorButAllowsIndependentSelectionGroups() throws {
        let book = try fixture()
        var value = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        let consumer = value.sources.firstIndex { $0.id == "details" }!
        value.sources[consumer].selectionGroup = "unreachable"
        value.parts[value.parts.firstIndex { $0.id == "detail" }!].selectionGroup = "unreachable"
        do { try CompositionRuntime.validate(value, in: book); XCTFail("不能保存永远打不开的情境卡") }
        catch let error as ReadingCompositionError {
            XCTAssertTrue(error.issues.contains { $0.path == "layout[3].presentation" && $0.reason.contains("unreachable") })
        }
        // A separate, always-visible selector makes the independent group usable.
        value.sources[0].selectionGroup = "unreachable"
        for index in value.parts.indices where value.parts[index].sourceID == "objects" { value.parts[index].selectionGroup = "unreachable" }
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: book), "不强制所有元件只有一个联动组")
    }

    func testCurrentScopeUsesExactSelectionAndIdentityWithoutFutureSummary() throws {
        let book = try fixture()
        let value = definition([CompositionDataSource(id: "all", collection: .objects), CompositionDataSource(id: "quotes", collection: .evidence)], primitives: [.objectList, .sourceExcerpt])
        let context = ReadingContext(sourceHash: book.sourceHash, unitID: "u1", page: 1)
        let projection = try CompositionRuntime.project(value, in: book, context: context)
        let person = try XCTUnwrap(projection["all"]?.items.first { $0.id == "cao" })
        XCTAssertEqual(person.title, "神秘人"); XCTAssertEqual(person.summary, ""); XCTAssertTrue(person.fields.isEmpty)
        XCTAssertFalse(projection["all"]!.items.contains { $0.id == "xudu" })
        let selection = ReadingContext(sourceHash: book.sourceHash, unitID: "u1", selectedText: "刘备参加南征", page: 1)
        let selected = try CompositionRuntime.project(value, in: book, context: selection)
        XCTAssertEqual(selected["quotes"]?.items.first?.evidence.first?.quote, "刘备参加南征")
        XCTAssertTrue(selected["all"]!.items.isEmpty, "A whole-page evidence quote is not admitted by a smaller selected substring.")
        let noContext = try CompositionRuntime.project(value, in: book)
        XCTAssertTrue(noContext["all"]!.items.isEmpty); XCTAssertFalse(noContext["all"]!.diagnostics.isEmpty)
        let bookScope = definition([CompositionDataSource(id: "book", collection: .objects, scope: .book)])
        let bounded = try CompositionRuntime.project(bookScope, in: book, selections: ["main": ["xudu"]], boundary: KnowledgeReadBoundary(allowedUnitIDs: ["u1"]))
        XCTAssertFalse(bounded["book"]!.items.contains { $0.id == "xudu" })
        XCTAssertEqual(bounded["book"]!.items.first { $0.id == "cao" }?.title, "神秘人")
    }

    func testWorkbenchOnlyAcknowledgesWholeRangeReadingForTheActualIndependentOrderedProjection() throws {
        let book = try fixture()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var contract = definition([.init(id: "quotes", collection: .evidence, scope: .book)], primitives: [.sourceExcerpt])
        func coverage() throws -> [String: Any]? {
            let results = try ReadingComponentManifest.boundContent(contract, project: book, snapshot: snapshot)
            return (results["rangeReading"] as? [[String: Any]])?.first
        }
        XCTAssertEqual(try coverage()?["coversSharedRange"] as? Bool, true)
        contract.sources[0].limit = 1
        XCTAssertEqual(try coverage()?["coversSharedRange"] as? Bool, false)
        XCTAssertEqual(try coverage()?["availableUnits"] as? Int, 1)
        contract.sources[0].relation = .selected
        XCTAssertNil(try coverage())
    }

    func testSharedTopicSelectionFiltersBySavedRelationshipsAndRetainsTheTopicOnDrillDown() throws {
        let first = Evidence(unitID: "report", quote: "Samples were taken above the bank.")
        let second = Evidence(unitID: "report", quote: "Only the lower rocks were polished.")
        let unit = SourceUnit(id: "report", order: 0, chapter: "Survey", text: [first.quote, second.quote].joined(separator: "\n"))
        var book = BookProject(title: "Survey", originalName: "survey.txt", sourceHash: "survey", units: [unit])
        book.types = [.init(id: "topic", name: "Subject"), .init(id: "finding", name: "Finding")]
        book.entities = [.init(id: "upper", typeID: "topic", name: "Upper bank", evidence: [first]),
            .init(id: "lower", typeID: "topic", name: "Lower bank", evidence: [second]),
            .init(id: "sample", typeID: "finding", name: "Sampling", evidence: [first]),
            .init(id: "rock", typeID: "finding", name: "Polished rock", evidence: [second])]
        book.relations = [.init(id: "upper-sample", fromID: "upper", toID: "sample", label: "has finding", evidence: [first]),
            .init(id: "lower-rock", fromID: "lower", toID: "rock", label: "has finding", evidence: [second])]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var value = definition([
            .init(id: "topics", collection: .objects, scope: .book, typeIDs: ["topic"], selectionGroup: "topics"),
            .init(id: "findings", collection: .objects, scope: .book, typeIDs: ["finding"]),
            .init(id: "quote", collection: .evidence, scope: .book, relation: .selected)],
            primitives: [.objectList, .objectList, .sourceExcerpt])
        value.parts[0].selectionGroup = "topics"
        let before = try ReadingComponentManifest.boundContent(value, project: book, snapshot: snapshot)
        XCTAssertEqual(before["unsharedSelectionParts"] as? [String], [value.parts[0].id])
        value.sources[2].selectionGroup = "detached"
        value.parts[2].selectionGroup = "detached"
        let missingEntry = try ReadingComponentManifest.boundContent(value, project: book, snapshot: snapshot)
        XCTAssertEqual(missingEntry["selectionWithoutEntryParts"] as? [String], [value.parts[2].id])
        value.sources[2].selectionGroup = "main"
        value.parts[2].selectionGroup = "main"
        value.sources[0].selectionGroup = "main"
        value.parts[0].selectionGroup = "main"
        value.sources[1].relation = .neighbors
        let linked = try ReadingComponentManifest.boundContent(value, project: book, snapshot: snapshot)
        XCTAssertNil(linked["unsharedSelectionParts"])
        let checks = try XCTUnwrap(linked["selectionChecks"] as? [[String: Any]])
        XCTAssertTrue(checks.contains {
            $0["fromPartID"] as? String == value.parts[0].id && $0["toPartID"] as? String == value.parts[1].id
                && $0["relation"] as? String == "neighbors" && $0["resultCount"] as? Int == 1
        })
        let prepared = try CompositionRuntime.prepare(value, in: book, sourceSnapshot: snapshot)
        let focused = try CompositionRuntime.project(prepared, selections: ["main": ["sample"]], selectionContexts: ["main": ["upper"]])
        XCTAssertEqual(focused["findings"]?.items.map(\.id), ["sample"])
        XCTAssertEqual(focused["quote"]?.items.flatMap(\.evidence), [first])
        let changed = try CompositionRuntime.project(prepared, selections: ["main": ["lower"]], selectionContexts: ["main": ["lower"]])
        XCTAssertEqual(changed["findings"]?.items.map(\.id), ["rock"])
    }

    func testBookComponentCannotTreatCroppedEarlyPageAsFullIdentityPermission() throws {
        var book = try fixture()
        // A stored canonical identity can be backed by only the earlier alias;
        // the later reveal need not have been attached as a second evidence row.
        book.entities[0].evidence = [Evidence(unitID: "u1", quote: "神秘人")]
        book.events[0].name = "曹操称王"; book.events[0].summary = "曹操后来称王。"
        book.events[0].dateText = "209年"; book.events[0].startYear = 209
        let value = definition([CompositionDataSource(id: "objects", collection: .objects, scope: .book)])
        let result = try CompositionRuntime.project(value, in: book, boundary: KnowledgeReadBoundary(allowedUnitIDs: ["u1"]))["objects"]!
        let person = try XCTUnwrap(result.items.first { $0.id == "cao" })
        XCTAssertEqual(person.title, "神秘人"); XCTAssertTrue(person.summary.isEmpty); XCTAssertTrue(person.fields.isEmpty)
        let event = try XCTUnwrap(result.items.first { $0.id == "campaign" })
        XCTAssertEqual(event.title, "本段关联事件"); XCTAssertTrue(event.summary.isEmpty)
        XCTAssertFalse(event.fields.values.contains(where: { $0.contains("209") || $0.contains("曹操") }))
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let ordinary = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        XCTAssertEqual(ordinary.scopedKnowledgeProject()?.entities.first { $0.id == "cao" }?.name, "神秘人")
        let explicitlyAuthorized = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, allowsFullIdentity: true)
        XCTAssertEqual(explicitlyAuthorized.scopedKnowledgeProject()?.entities.first { $0.id == "cao" }?.name, "曹操",
            "仅宿主明确授予完整原书身份可读时保留原身份，不能从组件book字样推断授权。")
    }

    func testInlinePagePolicyKeepsLocatorAndExplicitSelectionBoundarySeparate() throws {
        var book = try fixture()
        book.units[1].page = 1 // A source whitelist still wins over page membership.
        let value = definition([CompositionDataSource(id: "objects", collection: .objects)])
        let context = ReadingContext(sourceHash: book.sourceHash, unitID: "u1", selectedText: "刘备", objectID: "liu", page: 1)
        let boundary = KnowledgeReadBoundary(allowedUnitIDs: ["u1"])
        let automatic = try CompositionRuntime.project(value, in: book, context: context, boundary: boundary)
        XCTAssertTrue(automatic["objects"]!.items.isEmpty)
        let page = try CompositionRuntime.project(value, in: book, context: context, boundary: boundary, currentScope: .page)
        XCTAssertTrue(page["objects"]!.items.contains { $0.id == "liu" })
        XCTAssertFalse(page["objects"]!.items.contains { $0.id == "xudu" })
        XCTAssertEqual(page["objects"]!.items.first { $0.id == "cao" }?.title, "神秘人")
        let selected = try CompositionRuntime.project(value, in: book, context: context, boundary: boundary, currentScope: .selection)
        XCTAssertTrue(selected["objects"]!.items.isEmpty)
    }

    func testPreparedInputIsBoundToCapturedProjectAndOnlyMapSourcesComputePoints() throws {
        var book = try fixture()
        let value = definition([CompositionDataSource(id: "objects", collection: .objects, scope: .book)])
        let prepared = try CompositionRuntime.prepare(value, in: book)
        book.entities.removeAll(); book.events.removeAll()
        let result = try CompositionRuntime.project(prepared)["objects"]!
        XCTAssertTrue(result.items.contains { $0.id == "jiangling" })
        XCTAssertTrue(result.mapPoints.isEmpty)
        XCTAssertFalse(result.partial)
        let map = definition([CompositionDataSource(id: "objects", collection: .objects, scope: .book)], primitives: [.map])
        let mapped = try CompositionRuntime.project(map, in: fixture())["objects"]!
        XCTAssertFalse(mapped.mapPoints.isEmpty)
    }

    func testWindowFiltersEventsAndRelationsWhileCursorAndMapModeStayDistinct() throws {
        var book = try fixture()
        let first = book.entities[1].evidence[0], second = book.entities[3].evidence[0]
        let anchors = book.temporalKnowledge!.anchors
        func year(_ year: Int) -> TemporalExtent {
            TemporalExtent(sourceText: "\(year)年", calendar: "gregorian", start: TemporalDate(year: year), precision: .year, uncertainty: .exact)
        }
        book.events.append(KnowledgeEvent(id: "return", name: "返回许都", dateText: "209年", startYear: 209,
            placeIDs: ["xudu"], participantIDs: ["cao"], evidence: [second]))
        book.events.append(KnowledgeEvent(id: "undated", name: "另一次行动", participantIDs: ["cao"], evidence: [first]))
        book.temporalKnowledge!.eventMetadata.append(EventTemporalMetadata(eventID: "return", extent: year(209),
            sourceAnchorIDs: [anchors[1].id], assertion: .explicit))
        book.temporalKnowledge!.relationMetadata = [RelationTemporalMetadata(id: "early-relation", relationID: "relation", validity: year(208),
            sourceAnchorIDs: [anchors[0].id], assertion: .explicit)]
        book.temporalKnowledge!.presences.append(EntityPresence(id: "inferred-location", entityID: "cao", placeID: "jiangling", extent: year(209),
            action: "推测到访", sourceAnchorIDs: [anchors[0].id], assertion: .inferred, explanation: "仅为推测"))
        let value = definition([
            CompositionDataSource(id: "people", collection: .objects, scope: .book, typeIDs: ["person"], relation: .selected),
            CompositionDataSource(id: "events", collection: .events, scope: .book, relation: .events),
            CompositionDataSource(id: "graph", collection: .relations, scope: .book, relation: .neighbors)], primitives: [.map, .timeline, .relations])
        let selection: [String: Set<String>] = ["main": ["cao"]]
        let cursor: [String: TemporalQueryPoint] = ["main": .date(TemporalDate(year: 209), calendar: "gregorian")]
        let window: [String: TemporalQueryWindow] = ["main": .date(from: TemporalDate(year: 208), to: TemporalDate(year: 209), calendar: "gregorian")]
        let prepared = try CompositionRuntime.prepare(value, in: book)
        let baseline = try CompositionRuntime.project(prepared, selections: selection)
        let instant = try CompositionRuntime.project(prepared, selections: selection, times: cursor, windows: window)
        XCTAssertEqual(Set(instant["events"]!.items.map(\.id)), ["campaign", "return", "undated"])
        XCTAssertEqual(instant["events"]!.items.first { $0.id == "undated" }?.fields["temporalMatch"], "unknown")
        XCTAssertFalse(instant["events"]!.diagnostics.isEmpty)
        XCTAssertEqual(instant["graph"]!.edges.map(\.id), ["relation"], "An in-window relation must not disappear solely because the cursor is later.")
        XCTAssertTrue(instant["people"]!.items.first!.fields["此时行动"]!.contains("返回"))
        XCTAssertEqual(instant["people"]!.mapPoints.filter { $0.kind == "presence" }.map(\.latitude), [34])
        let footprints = try CompositionRuntime.project(prepared, selections: selection, times: cursor, windows: window, mapModes: ["main": .windowFootprints])
        XCTAssertEqual(Set(footprints["people"]!.mapPoints.map(\.id)), ["presence.p208", "presence.p209"])
        let late = try CompositionRuntime.project(prepared, selections: selection, times: cursor,
            windows: ["main": .date(from: TemporalDate(year: 209), to: TemporalDate(year: 209), calendar: "gregorian")])
        XCTAssertFalse(late["events"]!.items.contains { $0.id == "campaign" })
        XCTAssertTrue(late["graph"]!.edges.isEmpty)
        XCTAssertEqual(baseline["events"]!.items.count, 3, "Filtering must leave the prepared full-period baseline intact.")
        let bounded = try CompositionRuntime.project(value, in: book, selections: selection, times: cursor,
            boundary: KnowledgeReadBoundary(allowedUnitIDs: ["u1"]), windows: window, mapModes: ["main": .windowFootprints])
        XCTAssertFalse(bounded["events"]!.items.contains { $0.id == "return" })
        XCTAssertEqual(bounded["people"]!.mapPoints.map(\.id), ["presence.p208"])
    }

    func testSharedTemporalQueriesPreserveScopeTimeAndOrderedEndpointEvidence() throws {
        var book = try fixture()
        let first = book.entities[1].evidence[0], second = book.entities[3].evidence[0]
        let person = Evidence(unitID: "u1", quote: "神秘人"), participant = Evidence(unitID: "u1", quote: "刘备")
        let place = Evidence(unitID: "u1", quote: "江陵"), yearQuote = Evidence(unitID: "u1", quote: "208年")
        book.relations = [
            KnowledgeRelation(id: "support", fromID: "cao", toID: "liu", label: "支持", evidence: [person, participant, person]),
            KnowledgeRelation(id: "against", fromID: "cao", toID: "jiangling", label: "反对", evidence: [place, participant]),
            KnowledgeRelation(id: "self", fromID: "cao", toID: "cao", label: "支持", evidence: [yearQuote, person])]
        let anchor = book.temporalKnowledge!.anchors[0]
        let extent = TemporalExtent(sourceText: "208年", calendar: "gregorian", start: TemporalDate(year: 208), precision: .year, uncertainty: .exact)
        book.temporalKnowledge!.relationMetadata = ["one", "two"].map {
            RelationTemporalMetadata(id: $0, relationID: "support", validity: extent, sourceAnchorIDs: [anchor.id], assertion: .explicit)
        }
        let sources = [
            CompositionDataSource(id: "all", collection: .relations, scope: .book, timeGroup: "wide", relation: .neighbors),
            CompositionDataSource(id: "supports", collection: .relations, scope: .book, timeGroup: "alsoWide", relation: .neighbors,
                filters: [CompositionFilter(field: "label", operation: .equals, value: "支持")]),
            CompositionDataSource(id: "local", collection: .relations, timeGroup: "wide", relation: .neighbors),
            CompositionDataSource(id: "pointEvents", collection: .events, scope: .book, timeGroup: "point", relation: .events),
            CompositionDataSource(id: "windowEvents", collection: .events, scope: .book, timeGroup: "wide", relation: .events),
            CompositionDataSource(id: "map", collection: .objects, scope: .book, typeIDs: ["person"], timeGroup: "wide", relation: .selected)]
        let primitives: [CompositionPrimitive] = [.relations, .relations, .relations, .timeline, .timeline, .map]
        let context = ReadingContext(sourceHash: book.sourceHash, unitID: "u1", page: 1)
        let selection: [String: Set<String>] = ["main": ["cao"]]
        let times: [String: TemporalQueryPoint] = ["wide": .date(TemporalDate(year: 209), calendar: "gregorian"),
            "alsoWide": .date(TemporalDate(year: 208), calendar: "gregorian"), "point": .date(TemporalDate(year: 209), calendar: "gregorian")]
        let window = TemporalQueryWindow.date(from: TemporalDate(year: 208), to: TemporalDate(year: 209), calendar: "gregorian")
        let windows = ["wide": window, "alsoWide": window]
        let combined = try CompositionRuntime.project(definition(sources, primitives: primitives), in: book, context: context,
            selections: selection, times: times, windows: windows)
        for (index, source) in sources.enumerated() {
            let single = try CompositionRuntime.project(definition([source], primitives: [primitives[index]]), in: book, context: context,
                selections: selection, times: times, windows: windows)[source.id]!
            let shared = combined[source.id]!
            XCTAssertEqual(shared.items, single.items); XCTAssertEqual(shared.edges, single.edges)
            XCTAssertEqual(shared.mapPoints, single.mapPoints); XCTAssertEqual(shared.total, single.total)
            XCTAssertEqual(shared.partial, single.partial); XCTAssertEqual(shared.diagnostics, single.diagnostics)
        }
        XCTAssertEqual(combined["all"]!.items.first { $0.id == "cao" }?.evidence, [first, second, person, participant, place, yearQuote])
        XCTAssertEqual(combined["supports"]!.items.first { $0.id == "cao" }?.evidence, [first, second, person, participant, yearQuote])
        XCTAssertEqual(combined["supports"]!.edges.map(\.id), ["support", "self"])
        XCTAssertEqual(combined["local"]!.items.first { $0.id == "cao" }?.title, "神秘人")
        XCTAssertTrue(combined["pointEvents"]!.items.isEmpty)
        XCTAssertEqual(combined["windowEvents"]!.items.map(\.id), ["campaign"])
        XCTAssertTrue(combined["all"]!.items.first { $0.id == "cao" }!.fields["此时行动"]!.contains("返回"))
        XCTAssertTrue(combined["supports"]!.items.first { $0.id == "cao" }!.fields["此时行动"]!.contains("抵达"))
    }

    func testSharedSelectionTimeAndNoInventedParticipantLocations() throws {
        let book = try fixture()
        let value = definition([
            CompositionDataSource(id: "people", collection: .objects, scope: .book, typeIDs: ["person"], relation: .selected),
            CompositionDataSource(id: "events", collection: .events, scope: .book, relation: .events),
            CompositionDataSource(id: "graph", collection: .relations, scope: .book, relation: .neighbors)], primitives: [.map, .timeline, .relations])
        let early = try CompositionRuntime.project(value, in: book, selections: ["main": ["cao"]], times: ["main": .date(TemporalDate(year: 208), calendar: "gregorian")])
        XCTAssertEqual(early["people"]?.mapPoints.filter { $0.kind == "presence" }.map(\.latitude), [30.3])
        XCTAssertEqual(early["events"]?.items.map(\.id), ["campaign"])
        XCTAssertEqual(early["graph"]?.edges.first?.fromID, "cao")
        let later = try CompositionRuntime.project(value, in: book, selections: ["main": ["cao"]], times: ["main": .date(TemporalDate(year: 209), calendar: "gregorian")])
        XCTAssertEqual(later["people"]?.mapPoints.filter { $0.kind == "presence" }.map(\.latitude), [34])
        XCTAssertTrue(later["people"]!.items.first!.fields["此时行动"]!.contains("返回"))
        XCTAssertTrue(later["events"]!.items.isEmpty)
        let participant = try CompositionRuntime.project(value, in: book, selections: ["main": ["liu"]], times: ["main": .date(TemporalDate(year: 208), calendar: "gregorian")])
        XCTAssertTrue(participant["people"]!.mapPoints.isEmpty, "A participant and an event place cannot fabricate a personal footprint.")
        let forged = try CompositionRuntime.project(value, in: book, selections: ["main": ["xudu"]], boundary: KnowledgeReadBoundary(allowedUnitIDs: ["u1"]))
        XCTAssertTrue(forged["people"]!.items.isEmpty); XCTAssertTrue(forged["events"]!.items.isEmpty)
        let noEdges = definition([CompositionDataSource(id: "graph", collection: .relations, scope: .book,
            filters: [CompositionFilter(field: "label", operation: .equals, value: "敌对")])], primitives: [.relations])
        XCTAssertTrue(try CompositionRuntime.project(noEdges, in: book)["graph"]!.items.isEmpty)
    }

    func testDocumentProjectionMapsPhysicalEdgesAndDoesNotReadMarkdown() throws {
        let book = try fixture()
        let value = definition([CompositionDataSource(id: "docs", collection: .documents, scope: .book)], primitives: [.documentGraph])
        let all = try CompositionRuntime.project(value, in: book)["docs"]!
        XCTAssertEqual(Set(all.items.compactMap(\.documentID)), ["d1", "d2", "d3"])
        XCTAssertEqual(all.edges.first?.fromID, "d1"); XCTAssertEqual(all.edges.first?.toID, "d2")
        XCTAssertTrue(all.items.allSatisfy { $0.summary.isEmpty && $0.fields["markdown"] == nil })
        let bounded = try CompositionRuntime.project(value, in: book, boundary: KnowledgeReadBoundary(allowedUnitIDs: ["u1"]))["docs"]!
        XCTAssertEqual(bounded.items.map(\.id), ["d1"]); XCTAssertTrue(bounded.edges.isEmpty)
        let current = definition([CompositionDataSource(id: "docs", collection: .documents)], primitives: [.markdown])
        let local = try CompositionRuntime.project(current, in: book, context: ReadingContext(unitID: "u1", page: 1))["docs"]!
        XCTAssertEqual(local.items.map(\.id), ["d1"])
        var mountedBook = book
        var standalone = CanvasNode(id: "standalone", targetID: "standalone"); standalone.isStandalone = true; standalone.documentIDs = ["d1", "d3"]
        var entity = CanvasNode(id: "entityNode", targetID: "cao"); entity.documentIDs = ["d2"]
        mountedBook.nodes = [standalone, entity]; mountedBook.edges = [CanvasEdge(id: "mounted", fromID: standalone.id, toID: entity.id)]
        let mounts = try CompositionRuntime.project(value, in: mountedBook)["docs"]!
        XCTAssertEqual(Set(mounts.edges.map(\.fromID)), ["d1", "d3"]); XCTAssertEqual(Set(mounts.edges.map(\.toID)), ["d2"])
        XCTAssertTrue(mounts.edges.allSatisfy { $0.kind == "layout" }); XCTAssertFalse(mounts.diagnostics.isEmpty)
        XCTAssertTrue(try CompositionRuntime.project(value, in: mountedBook, boundary: KnowledgeReadBoundary(allowedUnitIDs: ["u1"]))["docs"]!.edges.isEmpty)
    }

    func testConfigureToolsKeepDistinctViewsAndRejectInvalidBatchAtomically() throws {
        var book = try fixture()
        let value = definition([CompositionDataSource(id: "people", collection: .objects, typeIDs: ["person"])])
        let composition = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        let views: [[String: Any]] = ["one", "two"].map { ["id": $0, "title": $0, "kind": "knowledge", "rendererID": "reading.composition", "composition": composition] }
        _ = try PluginEngine.apply(name: "views_configure", arguments: JSONSerialization.data(withJSONObject: ["views": views]), to: &book, allowedUnitIDs: [])
        XCTAssertEqual(book.views.filter { $0.rendererID == "reading.composition" }.count, 2)
        XCTAssertEqual(book.views.first { $0.id == "one" }?.composition, value)
        XCTAssertNoThrow(try PluginEngine.validateSchemeConfiguration(BookSchemeConfiguration(project: book), in: book))
        let before = book.views
        var bad = views[0]; bad["id"] = "bad"; bad["composition"] = ["version": 1, "sources": [], "parts": [], "layout": [], "rootID": "missing"]
        XCTAssertThrowsError(try PluginEngine.apply(name: "views_configure", arguments: JSONSerialization.data(withJSONObject: ["views": [views[1], bad]]), to: &book, allowedUnitIDs: []))
        XCTAssertEqual(book.views, before)
    }

    func testMapProjectionBoundIsHonestAndDeterministic() throws {
        var book = try fixture()
        let anchor = book.temporalKnowledge!.anchors[0]
        book.temporalKnowledge!.presences = (0..<405).map { index in
            EntityPresence(id: "many.\(index)", entityID: "cao", placeID: "jiangling", action: "记录\(index)", sourceAnchorIDs: [anchor.id], assertion: .explicit)
        }
        let value = definition([CompositionDataSource(id: "people", collection: .objects, scope: .book, typeIDs: ["person"], relation: .selected)], primitives: [.map])
        let result = try CompositionRuntime.project(value, in: book, selections: ["main": ["cao"]])["people"]!
        XCTAssertEqual(result.mapPoints.count, 400); XCTAssertTrue(result.partial)
        XCTAssertFalse(result.diagnostics.isEmpty)
        XCTAssertEqual(result.mapPoints.map(\.id), try CompositionRuntime.project(value, in: book, selections: ["main": ["cao"]])["people"]!.mapPoints.map(\.id))
    }

    func testTraversalDirectionsCyclesParallelEdgesAndBudgets() throws {
        let book = try traversalFixture(), selected: [String: Set<String>] = ["main": ["a"]]
        var source = CompositionDataSource(id: "graph", collection: .relations, scope: .book, relation: .neighbors,
            traversal: CompositionTraversal(labels: ["依赖"], direction: .outgoing, depth: 1))
        func project(_ source: CompositionDataSource) throws -> CompositionProjection {
            try CompositionRuntime.project(definition([source], primitives: [.relations]), in: book, selections: selected)["graph"]!
        }
        let first = try project(source)
        XCTAssertEqual(Set(first.items.map(\.id)), ["a", "b", "e"])
        XCTAssertEqual(first.edges.filter { $0.fromID == "a" && $0.toID == "b" }.map(\.id), ["ab", "ab2"])
        XCTAssertEqual(first.edges.first { $0.id == "ab" }?.evidence.first?.quote, "前提")
        XCTAssertEqual(first.edges.first { $0.id == "ab2" }?.evidence.first?.quote, "结论")
        source.traversal!.depth = 2
        let second = try project(source)
        XCTAssertTrue(second.items.contains { $0.id == "c" }); XCTAssertTrue(second.items.contains { $0.id == "g" })
        XCTAssertEqual(second.edges.filter { $0.id == "self" }.count, 1)
        source.traversal = CompositionTraversal(labels: ["反对"], direction: .incoming)
        let incoming = try project(source)
        XCTAssertEqual(incoming.edges.map(\.id), ["ba"])
        XCTAssertEqual(incoming.edges.first?.fromID, "b"); XCTAssertEqual(incoming.edges.first?.toID, "a")
        source.traversal = CompositionTraversal(direction: .both, depth: 4)
        let cyclic = try project(source)
        XCTAssertEqual(cyclic.items.count, 7); XCTAssertEqual(cyclic.edges.count, book.relations.count); XCTAssertFalse(cyclic.partial)
        source.traversal = CompositionTraversal(labels: ["依赖"], direction: .outgoing, depth: 2, maxNodes: 2)
        let nodeBound = try project(source)
        XCTAssertEqual(Set(nodeBound.items.map(\.id)), ["a", "b"]); XCTAssertTrue(nodeBound.partial)
        source.traversal = CompositionTraversal(labels: ["依赖"], direction: .outgoing, depth: 2, maxEdges: 1)
        let edgeBound = try project(source)
        XCTAssertEqual(edgeBound.edges.map(\.id), ["ab"]); XCTAssertTrue(edgeBound.partial)
        XCTAssertEqual(try project(source).items, edgeBound.items, "Truncation must be deterministic.")
    }

    func testTraversalFiltersTimeAndPermissionBeforeWalkingAndDoesNotInventBridges() throws {
        var book = try traversalFixture()
        let selected: [String: Set<String>] = ["main": ["a"]]
        var source = CompositionDataSource(id: "graph", collection: .relations, scope: .book, typeIDs: ["proof-concept"], relation: .neighbors,
            traversal: CompositionTraversal(labels: ["解释"], direction: .outgoing, depth: 2))
        var value = definition([source], primitives: [.relations])
        let hidden = try CompositionRuntime.project(value, in: book, selections: selected)["graph"]!
        XCTAssertEqual(Set(hidden.items.map(\.id)), ["a", "c"]); XCTAssertTrue(hidden.edges.isEmpty)
        XCTAssertTrue(hidden.partial); XCTAssertTrue(hidden.diagnostics.contains { $0.contains("端点") })
        source.typeIDs = []; source.traversal!.labels = ["依赖"]; source.traversal!.depth = 4
        value = definition([source], primitives: [.relations])
        let bounded = try CompositionRuntime.project(value, in: book, selections: selected, boundary: KnowledgeReadBoundary(allowedUnitIDs: ["u1"]))["graph"]!
        XCTAssertEqual(Set(bounded.items.map(\.id)), ["a", "b", "c"])
        XCTAssertFalse(bounded.edges.contains { $0.id == "future" || $0.id == "futureBridge" })
        source.traversal!.labels = ["事件链"]
        value = definition([source], primitives: [.relations])
        func window(_ year: Int) -> [String: TemporalQueryWindow] { ["main": .date(from: TemporalDate(year: year), to: TemporalDate(year: year), calendar: "gregorian")] }
        let outside = try CompositionRuntime.project(value, in: book, selections: selected, windows: window(209))["graph"]!
        XCTAssertEqual(outside.items.map(\.id), ["a"]); XCTAssertTrue(outside.edges.isEmpty)
        let possible = try CompositionRuntime.project(value, in: book, selections: selected, windows: window(208))["graph"]!
        XCTAssertEqual(Set(possible.items.map(\.id)), ["a", "c", "ev"])
        XCTAssertTrue(possible.edges.allSatisfy { $0.temporalMatch == .unknown })
        XCTAssertTrue(possible.diagnostics.contains { $0.contains("时间待考") })
        source.traversal!.labels = ["时限"]; value = definition([source], primitives: [.relations])
        XCTAssertTrue(try CompositionRuntime.project(value, in: book, selections: selected, windows: window(208))["graph"]!.edges.isEmpty)
        let matched = try CompositionRuntime.project(value, in: book, selections: selected, windows: window(209))["graph"]!
        XCTAssertEqual(matched.edges.map(\.id), ["timed"]); XCTAssertEqual(matched.edges.first?.temporalMatch, .matches)
        XCTAssertTrue(matched.edges.first!.evidence.contains { $0.quote.contains("209年") }, "Keep the independent temporal provenance as well as the relation quote.")
        let first = book.entities[0].evidence[0], anchorID = book.temporalKnowledge!.anchors[0].id
        book.events.append(KnowledgeEvent(id: "undated", name: "前提", evidence: [first]))
        book.relations += [KnowledgeRelation(id: "unknownIn", fromID: "a", toID: "undated", label: "未知链", evidence: [first]),
            KnowledgeRelation(id: "unknownOut", fromID: "undated", toID: "c", label: "未知链", evidence: [first])]
        let time = TemporalExtent(sourceText: "209年", calendar: "gregorian", start: TemporalDate(year: 209), precision: .year, uncertainty: .exact)
        var state = book.temporalKnowledge!
        state.relationMetadata += ["unknownIn", "unknownOut"].map { RelationTemporalMetadata(id: "date." + $0, relationID: $0, validity: time, sourceAnchorIDs: [anchorID], assertion: .explicit) }
        book.temporalKnowledge = state
        source.traversal!.labels = ["未知链"]; value = definition([source], primitives: [.relations])
        let unknownNode = try CompositionRuntime.project(value, in: book, selections: selected, windows: window(209))["graph"]!
        XCTAssertTrue(unknownNode.edges.allSatisfy { $0.temporalMatch == .matches })
        XCTAssertEqual(unknownNode.items.first { $0.id == "undated" }?.fields["temporalMatch"], "unknown")
        XCTAssertTrue(unknownNode.diagnostics.contains { $0.contains("时间待考") }, "Dated edges cannot promote an undated intermediate event into a confirmed time.")
        let unauthorized = try CompositionRuntime.project(value, in: book, selections: ["main": ["e"]], boundary: KnowledgeReadBoundary(allowedUnitIDs: ["u1"]))["graph"]!
        XCTAssertTrue(unauthorized.items.isEmpty); XCTAssertTrue(unauthorized.edges.isEmpty)
    }

    func testObjectTableReadsDeclaredFieldsAndKeepsUnknownsSourcesAndFullValues() throws {
        var book = try traversalFixture()
        let longDefinition = String(repeating: "长内容", count: 300)
        book.entities[0].properties["definition"] = longDefinition
        let source = CompositionDataSource(id: "table", collection: .objects, scope: .book, typeIDs: ["proof-concept"])
        var value = definition([source], primitives: [.table])
        value.parts[0].columns = [CompositionTableColumn(field: "name", title: "概念"), CompositionTableColumn(field: "properties.definition", title: "定义"), CompositionTableColumn(field: "properties.condition")]
        XCTAssertNoThrow(try CompositionRuntime.validate(value, in: book))
        XCTAssertEqual(try JSONDecoder().decode(CompositionDefinition.self, from: JSONEncoder().encode(value)), value)
        let projected = try CompositionRuntime.project(value, in: book, boundary: KnowledgeReadBoundary(allowedUnitIDs: ["u1"]))["table"]!
        let first = try XCTUnwrap(projected.items.first { $0.id == "a" }), second = try XCTUnwrap(projected.items.first { $0.id == "b" })
        XCTAssertEqual(CompositionRuntime.tableValue("properties.definition", in: first), longDefinition)
        XCTAssertNil(CompositionRuntime.tableValue("properties.condition", in: second))
        XCTAssertEqual(first.evidence, book.entities[0].evidence)
        XCTAssertFalse(projected.items.contains { $0.id == "e" || $0.id == "d" || $0.id == "ev" })
        var invalid = value; invalid.parts[0].columns = [CompositionTableColumn(field: "properties.reason")]
        XCTAssertThrowsError(try CompositionRuntime.validate(invalid, in: book), "A field declared only by another type is not a table capability.")
        invalid = value; invalid.sources[0].typeIDs.append("proof-claim")
        XCTAssertThrowsError(try CompositionRuntime.validate(invalid, in: book))
        invalid = value; invalid.parts[0].columns = [CompositionTableColumn(field: "summary"), CompositionTableColumn(field: "summary")]
        XCTAssertThrowsError(try CompositionRuntime.validate(invalid, in: book))
        invalid = value; invalid.parts[0].primitive = .objectList
        XCTAssertThrowsError(try CompositionRuntime.validate(invalid, in: book))
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        _ = try PluginEngine.apply(name: "views_configure", arguments: JSONSerialization.data(withJSONObject: ["views": [["id": "compare", "title": "概念对照", "kind": "knowledge", "rendererID": "reading.composition", "composition": encoded]]]), to: &book, allowedUnitIDs: [])
        XCTAssertEqual(book.views.first { $0.id == "compare" }?.composition, value)
    }

    func testOptionalTraversalAndTableAreClosedCompatibleAndShareTheActualToolSchema() throws {
        let book = try traversalFixture()
        let legacy = definition([CompositionDataSource(id: "legacy", collection: .objects)])
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        XCTAssertNil((raw["sources"] as? [[String: Any]])?.first?["traversal"])
        XCTAssertNil((raw["parts"] as? [[String: Any]])?.first?["columns"])
        XCTAssertThrowsError(try JSONDecoder().decode(CompositionTraversal.self, from: Data(#"{"depth":2,"script":"run()"}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(CompositionTraversal.self, from: Data(#"{"direction":"sideways"}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(CompositionTableColumn.self, from: Data(#"{"field":"summary","request":"https://example.invalid"}"#.utf8)))
        var value = definition([CompositionDataSource(id: "graph", collection: .relations, scope: .book, relation: .neighbors, traversal: CompositionTraversal())], primitives: [.relations])
        XCTAssertEqual(try JSONDecoder().decode(CompositionDefinition.self, from: JSONEncoder().encode(value)), value)
        for invalid in [CompositionTraversal(depth: 0), CompositionTraversal(depth: 5), CompositionTraversal(maxNodes: 0), CompositionTraversal(maxNodes: 201), CompositionTraversal(maxEdges: 0), CompositionTraversal(maxEdges: 801), CompositionTraversal(labels: ["依赖", "依赖"])] {
            value.sources[0].traversal = invalid; XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book))
        }
        value.sources[0].traversal = CompositionTraversal(); value.sources[0].relation = .selected
        XCTAssertThrowsError(try CompositionRuntime.validate(value, in: book))
        let function = try XCTUnwrap(PluginEngine.tools.compactMap { $0["function"] as? [String: Any] }.first { $0["name"] as? String == "views_configure" })
        let parameters = try XCTUnwrap(function["parameters"] as? [String: Any])
        let properties = try XCTUnwrap(parameters["properties"] as? [String: Any])
        let views = try XCTUnwrap(properties["views"] as? [String: Any]), items = try XCTUnwrap(views["items"] as? [String: Any])
        let viewProperties = try XCTUnwrap(items["properties"] as? [String: Any]), actual = try XCTUnwrap(viewProperties["composition"] as? [String: Any])
        XCTAssertEqual(try JSONSerialization.data(withJSONObject: actual, options: .sortedKeys), try JSONSerialization.data(withJSONObject: CompositionSchema.definition, options: .sortedKeys))
        let compositionFields = try XCTUnwrap(actual["properties"] as? [String: [String: Any]])
        let source = try XCTUnwrap(compositionFields["sources"]?["items"] as? [String: Any])
        let sourceFields = try XCTUnwrap(source["properties"] as? [String: [String: Any]])
        XCTAssertNil(sourceFields["evidence"])
        XCTAssertTrue((sourceFields["collection"]?["enum"] as? [String])?.contains("evidence") == true)
        XCTAssertTrue(Set(["selected", "none"]).isSubset(of: sourceFields["relation"]?["enum"] as? [String] ?? []))
        XCTAssertTrue((sourceFields["relation"]?["description"] as? String)?.contains(CompositionSchema.excerptBindingGuide) == true)
        XCTAssertTrue(ReadingModelInstructions.components.contains(CompositionSchema.excerptBindingGuide))
    }
}
