import Foundation
import XCTest
@testable import ReadingCore

final class WorkspaceStructureTests: XCTestCase {
    func testSelectionReadingPanelsRemoveTheEmptyColumnAndKeepExplicitViews() {
        let value = CompositionDefinition(sources: [
            .init(id: "rows", collection: .objects),
            .init(id: "selection", collection: .evidence, relation: .selected),
            .init(id: "full", collection: .evidence)
        ], parts: [
            .init(id: "list", primitive: .table, sourceID: "rows"),
            .init(id: "detail", primitive: .objectDetail, sourceID: "rows"),
            .init(id: "excerpt", primitive: .sourceExcerpt, sourceID: "selection"),
            .init(id: "issues", primitive: .objectDetail, sourceID: "rows"),
            .init(id: "reader", primitive: .sourceExcerpt, sourceID: "full")
        ], layout: [
            .init(id: "root", kind: .column, children: ["main", "views"]),
            .init(id: "main", kind: .row, children: ["browse", "reading"]),
            .init(id: "browse", kind: .part, partID: "list"),
            .init(id: "reading", kind: .column, children: ["details", "passage"]),
            .init(id: "details", kind: .part, partID: "detail"),
            .init(id: "passage", kind: .part, partID: "excerpt"),
            .init(id: "views", kind: .tabs, children: ["edit", "all-text"]),
            .init(id: "edit", kind: .part, partID: "issues"),
            .init(id: "all-text", kind: .part, partID: "reader")
        ], rootID: "root")
        let hidden = Set(value.selectionReadingPanels.map(\.id))
        XCTAssertEqual(hidden, ["details", "passage"])
        XCTAssertEqual(value.layoutOmissions(hiding: hidden), ["details", "passage", "reading"])
        XCTAssertEqual(value.layoutOmissions(hiding: hidden.subtracting(["details"])), ["passage"])
        XCTAssertEqual(value.visibleParts(inLayout: "views", selectedTabs: ["views": "all-text"]).map(\.id), ["reader"])
    }

    private func layout() -> CompositionDefinition {
        .init(sources: [.init(id: "s", collection: .events)],
            parts: [.init(id: "map", primitive: .map, sourceID: "s"), .init(id: "a", primitive: .objectList, sourceID: "s"),
                    .init(id: "b", primitive: .objectDetail, sourceID: "s"), .init(id: "c", primitive: .timeline, sourceID: "s")],
            layout: [.init(id: "root", kind: .overlay, children: ["map", "tabs"]), .init(id: "map", kind: .part, partID: "map"),
                     .init(id: "tabs", kind: .tabs, children: ["a", "column"], preferredHeight: 400), .init(id: "a", kind: .part, partID: "a"),
                     .init(id: "column", kind: .column, children: ["b", "c"]), .init(id: "b", kind: .part, partID: "b"), .init(id: "c", kind: .part, partID: "c")], rootID: "root")
    }
    func testCurrentTabCollapseShrinksFrameAndKeepsOtherTabState() {
        let d = layout(), size = CGSize(width: 1200, height: 800)
        let open = CompositionCanvasLayout.frames(in: d, viewport: size)["tabs"]!
        let folded = CompositionCanvasLayout.frames(in: d, viewport: size, collapsed: ["a"])["tabs"]!
        XCTAssertEqual(open.height, 400); XCTAssertEqual(folded.height, 132)
        XCTAssertEqual(CompositionCanvasLayout.frames(in: d, viewport: size, collapsed: ["a"], selectedTabs: ["tabs": "column"])["tabs"]!.height, 400)
        XCTAssertEqual(CompositionCanvasLayout.frames(in: d, viewport: size, collapsed: ["b", "c"], selectedTabs: ["tabs": "column"])["tabs"]!.height, 210)
        XCTAssertTrue(folded.width > 0); XCTAssertEqual(d, layout())
    }
    func testNestedRowsAndTabsUseTheirActualHeaderAndResponsiveStack() {
        var d = layout(); d.layout[4].kind = .row
        XCTAssertEqual(CompositionCanvasLayout.collapsedHeight(in: d, layoutID: "column", width: 900, collapsed: ["b", "c"]), 60)
        XCTAssertEqual(CompositionCanvasLayout.collapsedHeight(in: d, layoutID: "column", width: 600, collapsed: ["b", "c"]), 138)
        d.layout[4].kind = .overlay
        XCTAssertEqual(CompositionCanvasLayout.collapsedHeight(in: d, layoutID: "column", width: 900, collapsed: ["b", "c"]), 440)
        XCTAssertEqual(CompositionCanvasLayout.collapsedHeight(in: d, layoutID: "column", width: 600, collapsed: ["b", "c"]), 138)
        d.layout[4].kind = .tabs
        XCTAssertEqual(CompositionCanvasLayout.collapsedHeight(in: d, layoutID: "tabs", width: 600, collapsed: ["c"], selectedTabs: ["tabs": "column", "column": "c"]), 204)
        XCTAssertNil(CompositionCanvasLayout.collapsedHeight(in: d, layoutID: "tabs", width: 600, collapsed: ["c"], selectedTabs: ["tabs": "column"]))
        d.layout[4].children = ["tabs"]
        XCTAssertNil(CompositionCanvasLayout.collapsedHeight(in: d, layoutID: "tabs", width: 600, collapsed: ["c"], selectedTabs: ["tabs": "column"]))
    }
    func testHierarchyUsesOnlyAdmittedParentsAndDoesNotMakeUpDates() {
        let entries: [TimelineHierarchy.Entry] = [
            .init(id: "p", title: "调查", start: nil), .init(id: "a", title: "采样", parentID: "p", start: 10, end: 12),
            .init(id: "b", title: "修复", parentID: "p", start: 20), .init(id: "c", title: "域外父项", parentID: "hidden", start: 3)]
        let bands = TimelineHierarchy.bands(entries)
        XCTAssertEqual(bands.count, 1); XCTAssertEqual(bands[0].id, "p"); XCTAssertEqual(bands[0].range, 10...20)
        XCTAssertEqual(bands[0].childCount, 2); XCTAssertTrue(bands[0].usesChildrenOnly)
        XCTAssertTrue(TimelineHierarchy.bands(Array(entries.dropFirst())).isEmpty)
        XCTAssertTrue(TimelineHierarchy.bands([.init(id: "p", title: "未知", start: nil), .init(id: "a", title: "未知", parentID: "p", start: nil)]).isEmpty)
    }
    func testHierarchyRetainsOwnRangeNestedDepthAndSkipsCycles() {
        let entries: [TimelineHierarchy.Entry] = [.init(id: "p", title: "总过程", start: 0, end: 100),
            .init(id: "s", title: "阶段", parentID: "p", start: 10, end: 30), .init(id: "e", title: "记录", parentID: "s", start: 20),
            .init(id: "x", title: "循环", parentID: "y", start: 1), .init(id: "y", title: "循环", parentID: "x", start: 2)]
        let values = TimelineHierarchy.bands(entries)
        XCTAssertEqual(values.map(\.id), ["p", "s"]); XCTAssertEqual(values.map(\.depth), [0, 1])
        XCTAssertEqual(values.map(\.range), [0...100, 10...30]); XCTAssertFalse(values[0].usesChildrenOnly)
        XCTAssertEqual(TimelineHierarchy.bands(entries + [entries[1]]), values)
    }
    func testHierarchyPackingClipsAndKeepsAllGroupsInOriginalList() {
        let bands = (0..<8).map { TimelineHierarchy.Band(id: "p\($0)", title: "分组", range: Double($0)...Double($0 + 20), depth: 0, childCount: 1, usesChildrenOnly: false) }
        let placements = TimelineHierarchy.placements(bands, viewport: 5...15, width: 360)
        XCTAssertEqual(placements.count, 2)
        for p in placements { XCTAssertGreaterThanOrEqual(p.x, 0); XCTAssertLessThanOrEqual(p.x + p.width, 360); XCTAssertLessThanOrEqual(p.labelX + p.labelWidth, 360) }
        XCTAssertTrue(TimelineHierarchy.placements(bands, viewport: 100...200, width: 360).isEmpty)
        XCTAssertEqual(bands.count, 8)
        XCTAssertTrue(TimelineHierarchy.placements(bands, viewport: 5...15, width: .infinity).isEmpty)
    }
    func testGraphDocumentIndexPreservesFirstMountAndPhysicalIdentity() {
        var a = CanvasNode(id: "a", targetID: "other", x: 10, y: 20); a.documentIDs = ["doc", "mounted"]
        var b = CanvasNode(id: "b", targetID: "doc", x: 30, y: 40); b.documentIDs = ["mounted", "other"]
        let nodes = [a, b, CanvasNode(id: "doc", targetID: "missing")], index = GraphDocumentNodeIndex(nodes: nodes)
        for id in ["doc", "mounted", "other", "missing", "none"] {
            XCTAssertEqual(index.byDocumentID[id], nodes.firstIndex { $0.targetID == id || ($0.documentIDs ?? []).contains(id) })
            XCTAssertEqual(index.byNodeID[id], nodes.firstIndex { $0.id == id })
        }
        XCTAssertEqual(index.byDocumentID["doc"], 0); XCTAssertEqual(index.byNodeID["doc"], 2)
        b.x = 100; XCTAssertEqual(GraphDocumentNodeIndex(nodes: [b, a]).byDocumentID["doc"], 0)
    }
    func testPagedConversationSearchRetainsExactHashSnippetAndTotal() async throws {
        let book = BookProject(id: "b", title: "资料", originalName: "a.txt", sourceHash: "h", units: [.init(id: "u", order: 0, chapter: "一", text: "原文。")])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book, context: .init(unitID: "u"))
        let history = (0..<30).map { ChatMessage(id: "m\($0)", role: "assistant", content: "记录\($0) e\u{301} 😀。" + ($0.isMultiple(of: 3) ? "貂蟬的解释。" : "无相关词。")) }
        var session = ReadingQuerySession(snapshot: snapshot, history: history, loader: nil, providedDocuments: [:], project: book)
        let raw = try await session.execute(name: "conversation_search", arguments: ["keywords": ["貂蝉"], "offset": 2, "limit": 3], maximumBytes: 16000)
        let value = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any], hits = value["hits"] as! [[String: Any]]
        XCTAssertEqual(value["totalMatches"] as? Int, 10); XCTAssertEqual(hits.compactMap { $0["id"] as? String }, ["m6", "m9", "m12"])
        for hit in hits {
            let message = history.first { $0.id == hit["id"] as? String }!
            XCTAssertEqual(hit["hash"] as? String, try BookImporter.sha256(Data(message.content.utf8)))
            XCTAssertEqual(hit["snippet"] as? String, message.content)
        }
        let empty = try await session.execute(name: "conversation_search", arguments: ["keywords": ["不存在"], "offset": 0], maximumBytes: 16000)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(empty.utf8)) as! [String: Any])["totalMatches"] as? Int, 0)
    }
    func testClosingLabelsActualToolReceiptsAsCurrentQuestion() throws {
        let book = BookProject(id: "b", title: "资料", originalName: "a.txt", sourceHash: "h", units: [.init(id: "u", order: 0, chapter: "一", text: "原文。")])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book, context: .init(unitID: "u"))
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        try session.recordHostReceipt(#"{"status":"success","opened":true,"viewID":"v","message":"已打开"}"#, tool: "component_show")
        let packed = try XCTUnwrap(session.finalEvidence(maximumBytes: 2000))
        let clean = try session.modelSourceText(packed)
        XCTAssertTrue(clean.contains("本次提问的软件回执（非正文）"))
        XCTAssertTrue(clean.contains("\"opened\":true")); XCTAssertLessThanOrEqual(clean.utf8.count, packed.utf8.count)
    }
}
