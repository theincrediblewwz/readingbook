import Foundation
import XCTest
@testable import ReadingCore

final class ReadingWorkbenchContentsTests: XCTestCase {
    private let quote = "自甲地进军乙地"

    private actor CardObservationFeed {
        private var observations: [(ReadingWorkspaceSnapshot, ReadingWorkbenchContents)]

        init(_ observations: [(ReadingWorkspaceSnapshot, ReadingWorkbenchContents)]) {
            self.observations = observations
        }

        func next() -> (ReadingWorkspaceSnapshot?, ReadingWorkbenchContents?) {
            guard !observations.isEmpty else { return (nil, nil) }
            let (workspace, contents) = observations.removeFirst()
            return (workspace, contents)
        }
    }

    private func fixture() throws -> (BookProject, ReadingWorkbenchContents) {
        var book = BookProject(id: "workbench", title: "行军记录", originalName: "book.txt", sourceHash: "source", units: [
            .init(id: "page-one", order: 0, chapter: "起程", page: 1, text: "🏞️ 某日，甲军自甲地进军乙地。"),
            .init(id: "page-two", order: 1, chapter: "后文", page: 2, text: "丙地的后续事件。")])
        PluginEngine.seed(&book)
        let local = Evidence(unitID: "page-one", quote: quote)
        let outside = Evidence(unitID: "page-two", quote: "丙地的后续事件。")
        book.entities = [.init(id: "place-a", typeID: "place", name: "甲地", latitude: 30, longitude: 110, evidence: [local]),
                         .init(id: "place-b", typeID: "place", name: "乙地", latitude: 30, longitude: 111, evidence: [local])]
        book.events = [.init(id: "march", name: "进军", placeIDs: ["place-a", "place-b"], evidence: [local]),
                       .init(id: "spoiler", name: "后续事件", evidence: [outside])]
        book.relations = [.init(id: "route", fromID: "place-a", toID: "place-b", label: "行军", evidence: [local])]
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: local.unitID, quote: local.quote, in: book)
        book.temporalKnowledge = .init(anchors: [anchor], relationMetadata: [
            .init(id: "time", relationID: "route", validity: .init(), sourceAnchorIDs: [anchor.id], assertion: .explicit,
                  spatial: .init(kind: "行军", eventID: "march"))])
        book.documents = [.init(id: "private", title: "私密笔记"), .init(id: "shared", title: "附加笔记")]
        return (book, .init(bookID: book.id, sourceHash: book.sourceHash, rendererID: "workbench-a", parts: [
            .init(id: "map", title: "地图", primitive: .map, records: [.object("place-a"), .route("route", .possible)]),
            .init(id: "timeline", title: "时间轴", primitive: .timeline, records: [.object("march"), .object("spoiler"), .object("march")]),
            .init(id: "source", title: "出处", primitive: .sourceExcerpt, records: [.source(local), .source(outside)]),
            .init(id: "notes", title: "随书笔记", primitive: .markdown, records: [.document("private"), .document("shared")])]))
    }

    private func json(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func rows(_ text: String) throws -> [[String: Any]] {
        try XCTUnwrap(json(text)["items"] as? [[String: Any]])
    }

    func testOpenTimelinePaginationTracksLiveOrderAndReadingScope() async throws {
        var (book, _) = try fixture()
        book.events.append(.init(id: "camp", name: "驻地", evidence: [book.events[0].evidence[0]]))
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "page-one", page: 1))
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: "workbench-a", observationStatus: .ready)
        func shown(_ ids: [String]?) -> ReadingWorkbenchContents {
            .init(bookID: book.id, sourceHash: book.sourceHash, rendererID: "workbench-a", parts: [
                .init(id: "timeline", title: "时间轴", primitive: .timeline, records: book.events.map { .object($0.id) },
                      timelineFocus: .init(axis: "narrative-domain:source-order", selectedEventIDs: [],
                        openList: ids.map { .init(phaseID: "phase", title: "含后续内容", eventIDs: $0) },
                        openIntervals: [
                            .init(id: "first", objectID: "march", title: "第一项", range: 0...0),
                            .init(id: "outside", objectID: "spoiler", title: "范围外标题", range: 1...1),
                            .init(id: "aggregate", objectID: "march", title: "范围外汇总", range: 0...1, envelopeObjectIDs: ["march", "spoiler"])
                        ]))
            ], observesReadingFocus: true)
        }
        let open = shown(["camp", "spoiler", "march"])
        let switched = shown(["march", "camp"])
        let closed = shown(nil)
        let feed = CardObservationFeed([(workspace, open), (workspace, open), (workspace, switched), (workspace, closed), (workspace, closed), (workspace, switched)])
        let tools = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkbenchContents: { open },
                                          readWorkspaceWithWorkbench: { await feed.next() })
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: tools)
        let args: [String: Any] = ["partID": "timeline", "recordKind": "timeline_events", "limit": 1]
        let first = try await query.execute(name: "workspace_content_read", arguments: args, maximumBytes: 4000)
        XCTAssertEqual(try json(first)["nextOffset"] as? Int, 1)
        XCTAssertEqual(try json(first)["partial"] as? Bool, true)
        XCTAssertEqual(try rows(first).compactMap { $0["eventID"] as? String }, ["camp"])
        XCTAssertFalse(first.contains("spoiler")); XCTAssertFalse(first.contains("含后续内容"))
        let next = args.merging(["listID": try XCTUnwrap(json(first)["listID"] as? String), "offset": 1]) { _, value in value }
        let second = try await query.execute(name: "workspace_content_read", arguments: next, maximumBytes: 4000)
        XCTAssertEqual(try rows(second).compactMap { $0["eventID"] as? String }, ["march"])
        let stale = try await query.execute(name: "workspace_content_read", arguments: next, maximumBytes: 4000)
        XCTAssertEqual(try json(stale)["status"] as? String, "list_changed")
        let intervals = try await query.execute(name: "workspace_content_read",
            arguments: ["partID": "timeline", "recordKind": "timeline_intervals"], maximumBytes: 4000)
        XCTAssertEqual(try rows(intervals).compactMap { $0["id"] as? String }, ["first"])
        XCTAssertFalse(intervals.contains("范围外")); XCTAssertEqual(try json(intervals)["partial"] as? Bool, true)
        let closedList = try await query.execute(name: "workspace_content_read", arguments: args, maximumBytes: 4000)
        let availability = try json(closedList)
        XCTAssertEqual(availability["status"] as? String, "list_closed")
        XCTAssertEqual(availability["listStates"] as? [String: String], ["timeline_events": "closed", "timeline_intervals": "open"])
        let reopened = try await query.execute(name: "workspace_content_read", arguments: args, maximumBytes: 4000)
        XCTAssertEqual(try rows(reopened).compactMap { $0["eventID"] as? String }, ["march"])
    }

    func testCalendarListReportsBothEndsAndTheMeaningOfAnEstimatedRange() async throws {
        var (book, _) = try fixture()
        let first = book.units[0], last = book.units[1]
        let anchors = try [first, last].map {
            try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: $0.id, quote: $0.text, in: book)
        }
        book.temporalKnowledge?.anchors = anchors
        book.temporalKnowledge?.eventMetadata = [.init(eventID: "march", sourceAnchorIDs: [anchors[0].id], assertion: .explicit, inferredDate: .init(
            extent: .init(sourceText: "十二月至正月", calendar: "建安", start: .init(year: 24, month: 12),
                end: .init(year: 25, month: 1), precision: .month, uncertainty: .approximate, kind: .uncertainRange,
                assertion: .inferred, explanation: "发生在相邻两条有年月的原文之间。"), sourceAnchorIDs: anchors.map(\.id)))]
        let axis = "calendar-month:建安"
        let view = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: "workbench-a", parts: [
            .init(id: "timeline", title: "时间轴", primitive: .timeline, records: [.object("march")],
                timelineFocus: .init(axis: axis, selectedEventIDs: [], openList: .init(title: "全部事件", eventIDs: ["march"])))
        ], observesReadingFocus: true)
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: view.rendererID, observationStatus: .ready)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkbenchContents: { view },
            initialWorkbenchContents: view, readWorkspaceWithWorkbench: { (workspace, view) })
        var session = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: book), history: [], loader: nil,
            providedDocuments: [:], project: book, workspace: workspace, hostTools: host)
        let result = try await session.execute(name: "workspace_content_read", arguments: ["recordKind": "timeline_events"], maximumBytes: 4000)
        let range = try XCTUnwrap(rows(result).first)
        XCTAssertEqual(range["axisPosition"] as? String, "24年12月 — 25年1月")
        XCTAssertEqual(range["inferredKind"] as? String, "uncertainRange")
        XCTAssertTrue(result.contains("可能发生在建安24年12月—25年1月"))
        XCTAssertTrue(try XCTUnwrap(session.workbenchAnswerContext(view)).text.contains("没有展开区间清单"))
    }

    func testMountedListIsPagedAndRespectsOriginalAndNoteGrants() async throws {
        let (book, contents) = try fixture()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "page-one", page: 1), appendedDocumentIDs: ["shared"])
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkbenchContents: { contents })
        var q = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: host)
        let directory = try await q.execute(name: "workspace_content_read", arguments: ["limit": 2], maximumBytes: 4000)
        XCTAssertEqual(try rows(directory).compactMap { $0["partID"] as? String }, ["map", "timeline"])
        XCTAssertEqual(try json(directory)["nextOffset"] as? Int, 2)
        let timeline = try await q.execute(name: "workspace_content_read", arguments: ["partID": "timeline"], maximumBytes: 4000)
        XCTAssertEqual(try rows(timeline).compactMap { $0["id"] as? String }, ["march"])
        let notes = try await q.execute(name: "workspace_content_read", arguments: ["partID": "notes"], maximumBytes: 4000)
        XCTAssertEqual(try rows(notes).compactMap { $0["id"] as? String }, ["shared"])
        XCTAssertFalse(notes.contains("私密笔记"))
        XCTAssertTrue(q.sourceExcerpts.isEmpty)
        XCTAssertTrue(q.documentExcerpts.isEmpty)
    }

    func testRouteAndEvidenceAreUsableWithoutGrantingAnUnreadCitation() async throws {
        let (book, contents) = try fixture()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "page-one", page: 1))
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkbenchContents: { contents })
        var q = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: host)
        let routeJSON = try await q.execute(name: "workspace_content_read", arguments: ["recordKind": "route"], maximumBytes: 4000)
        let routes = try rows(routeJSON)
        XCTAssertEqual(routes.compactMap { $0["id"] as? String }, ["route"])
        XCTAssertEqual(routes.first?["places"] as? [String], ["甲地", "乙地"])
        XCTAssertEqual(routes.first?["timeMatch"] as? String, "possible")
        XCTAssertEqual(routes.first?["sourceUnitIDs"] as? [String], ["page-one"])
        let sourceJSON = try await q.execute(name: "workspace_content_read", arguments: ["partID": "source"], maximumBytes: 4000)
        let sources = try rows(sourceJSON)
        XCTAssertEqual(sources.compactMap { $0["unitID"] as? String }, ["page-one"])
        XCTAssertFalse(sourceJSON.contains(quote))
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("此次进军有原文依据[unit:page-one]", session: q))
        let source = try XCTUnwrap(sources.first)
        let result = try await q.execute(name: "source_read", arguments: ["id": "page-one", "offset": try XCTUnwrap(source["offset"] as? Int),
            "length": try XCTUnwrap(source["length"] as? Int)], maximumBytes: 4000)
        XCTAssertEqual(try json(result)["text"] as? String, quote)
        XCTAssertEqual(try ReadingAnswerEngine.citations("此次进军有原文依据[unit:page-one]", session: q).map(\.unitID), ["page-one"])
    }

    func testOnlyCurrentRendererAndOpenPanelsCanBeRequested() async throws {
        let (book, contents) = try fixture()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "page-one", page: 1))
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkbenchContents: { contents })
        var q = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: host)
        let switched = try await q.execute(name: "workspace_content_read", arguments: ["rendererID": "old", "partID": "map"], maximumBytes: 4000)
        XCTAssertEqual(try json(switched)["status"] as? String, "workspace_changed")
        let closed = try await q.execute(name: "workspace_content_read", arguments: ["partID": "closed"], maximumBytes: 4000)
        XCTAssertEqual(try json(closed)["status"] as? String, "part_unavailable")
        let absent = ReadingQueryToolCatalog.schemas(snapshot: snapshot, host: nil, proposals: nil)
        let present = ReadingQueryToolCatalog.schemas(snapshot: snapshot, host: host, proposals: nil)
        XCTAssertFalse(absent.contains { ($0["function"] as? [String: Any])?["name"] as? String == "workspace_content_read" })
        XCTAssertTrue(present.contains { ($0["function"] as? [String: Any])?["name"] as? String == "workspace_content_read" })
        XCTAssertTrue(ReadingAnswerPreferences.readingToolNames.contains("workspace_content_read"))
    }

    func testGraphBriefUsesAdmittedMountedEdgesInTheirActualDirection() async throws {
        var (book, original) = try fixture()
        let local = Evidence(unitID: "page-one", quote: quote)
        let secondPair = Evidence(unitID: "page-one", quote: "丁站折返丙站。")
        book.units[0].text += secondPair.quote
        let outside = Evidence(unitID: "page-two", quote: "丙地的后续事件。")
        book.entities += [.init(id: "place-c", typeID: "place", name: "丙站", evidence: [secondPair]),
                          .init(id: "place-d", typeID: "place", name: "丁站", evidence: [secondPair])]
        book.relations.append(.init(id: "unmounted", fromID: "place-b", toID: "place-c", label: "仅见于已存资料", evidence: [local]))
        let graph = ReadingWorkbenchContents.Part(id: "graph", title: "连线", primitive: .relations, records: [
            .connection(.init(id: "forward", fromID: "place-a", toID: "place-b", label: "经过", kind: "relation", evidence: [local])),
            .connection(.init(id: "reverse", fromID: "place-d", toID: "place-c", label: "折返", kind: "relation", evidence: [secondPair])),
            .connection(.init(id: "excluded", fromID: "place-b", toID: "place-c", label: "依据在范围外", kind: "relation", evidence: [outside]))
        ])
        let contents = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: original.rendererID, parts: [graph])
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: original.rendererID,
                                                 observationStatus: .ready)
        let context = ReadingContext(unitID: "page-one", page: 1)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: context)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() },
            readWorkspace: { workspace }, readWorkbenchContents: { contents }, initialWorkbenchContents: contents)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: host)
        let response = try await session.execute(name: "workspace_content_read", arguments: ["recordKind": "connection"], maximumBytes: 4_000)
        XCTAssertEqual(try json(response)["partID"] as? String, "graph")
        XCTAssertEqual(try json(response)["projectionPartial"] as? Bool, true)
        XCTAssertEqual(try rows(response).compactMap { $0["fromName"] as? String }, ["甲地", "丁站"])
        XCTAssertEqual(try rows(response).compactMap { $0["toName"] as? String }, ["乙地", "丙站"])

        let answer = try await ReadingAnswerEngine.run(question: "甲地能沿着箭头到丙站吗？", project: book,
            settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: context, scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 4, workspace: workspace, hostTools: host, preferences: .init(interaction: .functional)) { messages, _, _, _ in
                let brief = try XCTUnwrap(messages.compactMap { $0["content"] as? String }.first { $0.contains("提问时已展开的关系图") })
                XCTAssertTrue(brief.contains("可核实 2 条连线，连线端点分为 2 组"))
                XCTAssertTrue(brief.contains("本轮只核实获准或已展开的部分"))
                XCTAssertTrue(brief.contains("甲地 〔经过〕→ 乙地"))
                XCTAssertTrue(brief.contains("丁站 〔折返〕→ 丙站"))
                XCTAssertFalse(brief.contains("仅见于已存资料"))
                XCTAssertFalse(brief.contains("依据在范围外"))
                return .init(message: .init(role: "assistant", content: "[screen:current]\n两组连线没有接上。", refusal: nil,
                    tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 100)
            }
        XCTAssertEqual(answer.message.content, "两组连线没有接上。")
        XCTAssertTrue(answer.message.evidence.isEmpty)
    }

    func testMountedShortWorkbenchPreloadsOnlyWhenTheWholeAuthorizedTextFits() async throws {
        let (original, source) = try fixture()
        let mounted = ReadingWorkbenchContents(bookID: original.id, sourceHash: original.sourceHash, rendererID: source.rendererID,
            parts: [.init(id: "list", title: "行程清单", primitive: .objectList, records: [.object("march")])])
        for (oversized, current) in [(false, true), (true, true), (false, false)] {
            var book = original
            if oversized { book.units[1].text += String(repeating: "未列入简报的文字。", count: 480) }
            let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash,
                rendererID: current ? mounted.rendererID : "other-workbench", observationStatus: .ready)
            let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() },
                readWorkspace: { workspace }, readWorkbenchContents: { mounted }, initialWorkbenchContents: mounted)
            let fits = !oversized && current
            let answer = try await ReadingAnswerEngine.run(question: "现在的工作台有几处原文？", project: book,
                settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
                context: nil, scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
                operationLimit: 128_000, remainingRequests: 4, workspace: workspace, hostTools: host, preferences: .init(interaction: .functional)) { messages, schemas, _, _ in
                    let payload = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                    XCTAssertEqual(payload.contains("丙地的后续事件。"), fits)
                    XCTAssertEqual(payload.contains("甲军自甲地进军乙地。"), fits)
                    XCTAssertEqual(payload.contains("工作台中可复用的已存条目"), fits)
                    XCTAssertEqual(payload.contains("- 进军"), fits)
                    XCTAssertFalse(payload.contains("- 后续事件"))
                    XCTAssertTrue(schemas.contains { ($0["function"] as? [String: Any])?["name"] as? String == "source_read" })
                    let reply = fits ? "一处在甲地。[unit:page-one]" : "请指定要看的条目。"
                    return .init(message: .init(role: "assistant", content: reply, refusal: nil,
                        tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 100)
                }
            XCTAssertEqual(answer.message.evidence.map(\.unitID), fits ? ["page-one"] : [])
        }
    }

    func testClickedRelationProvidesOnlyItsActuallyDisplayedPassageOnTheFirstRequest() async throws {
        let (book, original) = try fixture()
        let local = Evidence(unitID: "page-one", quote: quote)
        let unrelated = Evidence(unitID: "page-two", quote: "丙地的后续事件。")
        let edge = CompositionEdge(id: "forward", fromID: "place-a", toID: "place-b", label: "经过", kind: "relation", evidence: [local])
        var absent = edge; absent.id = "absent"; absent.label = "未绘连线"
        let graph = ReadingWorkbenchContents.Part(id: "graph", title: "连线", primitive: .relations, records: [.connection(edge)])
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: original.rendererID,
                                                 observationStatus: .ready)
        for (selected, shouldPreload) in [(edge, true), (absent, false)] {
            let detail = ReadingWorkbenchContents.Part(id: "relation-details-graph", title: "所选关系与原文", primitive: .objectDetail,
                records: [.connection(selected), .source(local), .source(unrelated)])
            let contents = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: original.rendererID, parts: [graph, detail])
            let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() },
                readWorkbenchContents: { contents }, initialWorkbenchContents: contents)
            let result = try await ReadingAnswerEngine.run(question: "刚点开的连线是哪一条？", project: book,
                settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
                context: nil, scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
                operationLimit: 128_000, remainingRequests: 4, workspace: workspace, hostTools: host, preferences: .init(interaction: .functional)) { messages, _, _, _ in
                    let text = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                    XCTAssertEqual(text.contains("已保存的画面方向：甲地 → 乙地"), shouldPreload)
                    XCTAssertEqual(text.contains("【卡内出处 "), shouldPreload)
                    XCTAssertEqual(text.contains("自甲地进军乙地"), shouldPreload)
                    XCTAssertFalse(text.contains("丙地的后续事件。"))
                    XCTAssertFalse(text.contains("未绘连线"))
                    let reply = shouldPreload ? "「自甲地进军乙地」[unit:page-one]" : "[screen:current]\n图上有甲地指向乙地的箭头。"
                    return .init(message: .init(role: "assistant", content: reply, refusal: nil,
                        tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 100)
                }
            XCTAssertEqual(result.message.evidence.map(\.unitID), shouldPreload ? ["page-one"] : [])
            XCTAssertEqual(result.message.content.contains("?quote="), shouldPreload)
        }
    }

    func testExplicitSingleRelationQuestionKeepsOtherEdgesAndHistoryAvailableOnDemand() async throws {
        var (book, original) = try fixture()
        let local = Evidence(unitID: "page-one", quote: quote)
        let neighbor = Evidence(unitID: "page-one", quote: "另一个段落里船队返回码头。")
        book.units[0].text += neighbor.quote
        let edge = CompositionEdge(id: "forward", fromID: "place-a", toID: "place-b", label: "整理为从甲到乙", kind: "relation", evidence: [local])
        let adjacent = CompositionEdge(id: "return", fromID: "place-b", toID: "place-a", label: "相邻折返连线", kind: "relation", evidence: [neighbor])
        let graph = ReadingWorkbenchContents.Part(id: "graph", title: "连线", primitive: .relations, records: [.connection(edge), .connection(adjacent)])
        let detail = ReadingWorkbenchContents.Part(id: "relation-details-graph", title: "所选关系与原文", primitive: .objectDetail,
            records: [.connection(edge), .source(local), .source(neighbor)])
        let contents = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: original.rendererID, parts: [graph, detail])
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: original.rendererID, observationStatus: .ready)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() },
            readWorkspace: { workspace }, readWorkbenchContents: { contents }, initialWorkbenchContents: contents)
        XCTAssertTrue(ReadingGraphQuestion.limitsToSelection("Please only explain the selected edge."))
        XCTAssertTrue(ReadingGraphQuestion.limitsToSelection("那这条箭头从哪里指向哪里？"))
        XCTAssertTrue(ReadingGraphQuestion.limitsToSelection("Where does this arrow point?"))
        XCTAssertFalse(ReadingGraphQuestion.limitsToSelection("这条箭头和上一条有什么区别？"))
        XCTAssertFalse(ReadingGraphQuestion.limitsToSelection("Compare this arrow to the previous one."))
        XCTAssertFalse(ReadingGraphQuestion.limitsToSelection("只看当前工作台里面的所有连线。"))
        for (question, focuses, readsAttribution) in [("请只讲这条点开的连线，附一句可以回到原文的引文。", true, false),
                                    ("只讲这条连线，说明这句是角色还是叙述者说的。", true, true),
                                    ("那这条箭头呢？", true, false),
                                    ("只看当前图里的全部连线，它们是怎样相接的？", false, false)] {
            let answer = try await ReadingAnswerEngine.run(question: question, project: book,
                settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
                context: .init(unitID: "page-one", page: 1), scope: .page,
                history: [.init(role: "assistant", content: "上一轮讨论的无关问题。")], memory: nil, memoryEnabled: false,
                documentIDs: [], loader: nil, operationLimit: 128_000, remainingRequests: 4, workspace: workspace,
                hostTools: host, preferences: .init(interaction: .functional)) { messages, schemas, _, _ in
                    let payload = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                    XCTAssertEqual(payload.contains("已保存的画面方向：甲地 → 乙地"), focuses)
                    XCTAssertEqual(payload.contains("工作台整理的连线说明：整理为从甲到乙"), focuses)
                    XCTAssertTrue(payload.contains("原句具体支持哪一步"))
                    XCTAssertTrue(payload.contains("卡内出处"))
                    XCTAssertEqual(payload.contains("相邻折返连线"), !focuses)
                    XCTAssertEqual(payload.contains(neighbor.quote), !focuses || readsAttribution)
                    XCTAssertEqual(payload.contains("辨认卡内原句归属的同处上下文"), readsAttribution)
                    XCTAssertEqual(payload.contains("上一轮讨论的无关问题。"), !focuses)
                    let names = schemas.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
                    XCTAssertTrue(names.contains("source_read"))
                    XCTAssertTrue(names.contains("workspace_content_read"))
                    return .init(message: .init(role: "assistant", content: "「\(local.quote)」[unit:page-one]",
                        refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 100)
                }
            XCTAssertEqual(answer.message.evidence, [local])
            XCTAssertTrue(answer.message.content.contains("?quote="))
        }
    }

    func testRelationReplyLinksOnlyCurrentPersistedAndProjectedAdditions() throws {
        var (book, contents) = try fixture()
        let local = book.relations[0].evidence
        let offPage = book.events[1].evidence
        let added = KnowledgeRelation(id: "added", fromID: "place-b", toID: "place-a", label: "[返回]", evidence: local)
        let hidden = KnowledgeRelation(id: "hidden", fromID: "place-a", toID: "place-b", label: "后文", evidence: offPage)
        let old = book.relations[0]
        book.relations.append(contentsOf: [added, hidden])
        book.views.append(.init(id: contents.rendererID, title: "关系工作台", kind: .relations,
                                rendererID: "reading.composition", scope: "current", composition: .init(
            sources: [.init(id: "relations", collection: .relations)],
            parts: [.init(id: "graph", primitive: .relations, sourceID: "relations")],
            layout: [.init(id: "root", kind: .part, partID: "graph")], rootID: "root"
        )))
        func receipt(_ operation: String, oldRecord: KnowledgeRelation?, newRecord: KnowledgeRelation) throws -> ControlledChangeReceipt {
            let encoder = JSONEncoder()
            return .init(operationID: operation, originBookID: book.id, digest: operation, grantID: "grant",
                         createdAt: Date(), idMap: [:], groups: [],
                         patches: [.init(collection: .relations, id: newRecord.id,
                                         before: try oldRecord.map { try encoder.encode($0) }, after: try encoder.encode(newRecord))],
                         documents: [])
        }
        var state = ControlledChangeState()
        state.receipts = [try receipt("created", oldRecord: nil, newRecord: added),
                          try receipt("old", oldRecord: nil, newRecord: old),
                          try receipt("outside", oldRecord: nil, newRecord: hidden),
                          try receipt("edited", oldRecord: old, newRecord: old)]
        book.controlledChanges = state
        let context = ReadingContext(unitID: "page-one", page: 1)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: context)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, initialWorkbenchContents: contents)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: host)
        var answer = ChatMessage(role: "assistant", content: "已保存。")
        try session.bindRelationLinks(to: &answer, context: context)
        XCTAssertNil(answer.relationNavigation)
        for operation in ["created", "outside", "edited"] {
            try session.recordHostReceipt("{\"status\":\"success\",\"applied\":true,\"operationID\":\"\(operation)\"}", tool: "knowledge_changes_propose")
        }
        try session.recordHostReceipt("{\"status\":\"success\",\"applied\":true,\"replayed\":true,\"operationID\":\"old\"}", tool: "knowledge_changes_propose")
        try session.bindRelationLinks(to: &answer, context: context)
        let copy = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(answer))
        let target = try XCTUnwrap(copy.relationNavigation)
        XCTAssertEqual(target.rendererID, contents.rendererID)
        XCTAssertEqual(target.graphParts, ["added": "graph"])
        XCTAssertEqual(try target.source.restore(in: book).scopeFingerprint, snapshot.scopeFingerprint)
        XCTAssertTrue(copy.content.contains("乙地 → 甲地 · \\[返回\\]"))
        XCTAssertTrue(copy.content.contains("/relation/added?answer=\(answer.id)"))
        XCTAssertFalse(copy.content.contains("/relation/hidden"))
        XCTAssertFalse(copy.content.contains("/relation/route"))
        XCTAssertEqual(MarkdownReferenceLinks.withoutNavigationLinks("[旧箭头](readingbook://book/workbench/relation/route?answer=x) [出处](readingbook://book/workbench/unit/page-one)", kind: "relation"),
                       "旧箭头 [出处](readingbook://book/workbench/unit/page-one)")
    }

    func testReplyKeepsParallelArrowIDsDistinctAcrossTheCurrentGraphAndReadPage() async throws {
        var (book, mounted) = try fixture()
        let local = book.relations[0].evidence
        let parallel = KnowledgeRelation(id: "parallel", fromID: "place-a", toID: "place-b", label: "运粮", evidence: local)
        let reverse = KnowledgeRelation(id: "reverse", fromID: "place-b", toID: "place-a", label: "返回", evidence: local)
        book.relations.append(contentsOf: [parallel, reverse])
        let definition = CompositionDefinition(sources: [.init(id: "relations", collection: .relations)],
            parts: [.init(id: "graph", primitive: .relations, sourceID: "relations")],
            layout: [.init(id: "root", kind: .part, partID: "graph")], rootID: "root")
        book.views.append(.init(id: mounted.rendererID, title: "关系工作台", kind: .relations, rendererID: "reading.composition",
                                scope: "current", composition: definition))
        let first = CompositionEdge(id: "route", fromID: "place-a", toID: "place-b", label: "行军", kind: "knowledge", evidence: local)
        let similar = CompositionEdge(id: parallel.id, fromID: parallel.fromID, toID: parallel.toID, label: parallel.label, kind: "knowledge", evidence: local)
        let opposite = CompositionEdge(id: reverse.id, fromID: reverse.fromID, toID: reverse.toID, label: reverse.label, kind: "knowledge", evidence: local)
        let screen = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: mounted.rendererID, parts: [
            .init(id: "graph", title: "关系图", primitive: .relations, records: [.connection(first)], partial: true)
        ])
        let later = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: mounted.rendererID, parts: [
            .init(id: "graph", title: "关系图", primitive: .relations, records: [.connection(first), .connection(similar), .connection(opposite)])
        ])
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: mounted.rendererID, observationStatus: .ready)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() },
            readWorkbenchContents: { later }, initialWorkbenchContents: screen)
        let output = try await ReadingAnswerEngine.run(question: "比较两条并行的已显示箭头。", project: book,
            settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: nil, scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 4, workspace: workspace, hostTools: host, preferences: .init(interaction: .functional)) { messages, _, _, _ in
            let payload = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
            if !messages.contains(where: { ($0["role"] as? String) == "tool" }) {
                XCTAssertTrue(payload.contains("连线ID: route"))
                XCTAssertFalse(payload.contains("连线ID: parallel"))
                return .init(message: .init(role: "assistant", content: nil, refusal: nil,
                    tool_calls: [.init(id: "page", type: "function", function: .init(name: "workspace_content_read",
                        arguments: #"{"partID":"graph","recordKind":"connection","offset":1,"limit":1}"#))],
                    reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            XCTAssertTrue(payload.contains(#""id":"parallel""#))
            let answer = "[screen:current]\n[旧](relation:route)和[并行](relation:parallel)。[未提供](relation:reverse)。 [旧链接](readingbook://book/workbench/relation/reverse?answer=fake)"
            return .init(message: .init(role: "assistant", content: answer, refusal: nil, tool_calls: nil, reasoning_content: nil),
                         finishReason: "stop", tokenCost: 20)
        }.message
        XCTAssertEqual(output.relationNavigation?.graphParts, ["route": "graph", "parallel": "graph"])
        XCTAssertTrue(output.content.contains("甲地 → 乙地 · 行军"))
        XCTAssertTrue(output.content.contains("甲地 → 乙地 · 运粮"))
        XCTAssertFalse(output.content.contains("(relation:"))
        XCTAssertFalse(output.content.contains("/relation/reverse"))
        XCTAssertTrue(output.content.contains("未提供"))
        XCTAssertFalse(output.modelReadableContent.contains("readingbook://"))
        let detail = ReadingWorkbenchContents.Part(id: "relation-details-graph", title: "出处", primitive: .objectDetail,
            records: [.connection(similar)] + local.map(ReadingWorkbenchContents.Record.source))
        let selected = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: screen.rendererID,
            parts: later.parts + [detail], mostRecentArrow: .relation(partID: "graph", edgeID: similar.id))
        let focusedHost = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, initialWorkbenchContents: selected)
        let focusedReply = try await ReadingAnswerEngine.run(question: "这条箭头是从哪里指到哪里的？", project: book,
            settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: nil, scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 4, workspace: workspace, hostTools: focusedHost,
            preferences: .init(interaction: .functional)) { _, _, _, _ in
            .init(message: .init(role: "assistant", content: "[screen:current]\n运粮从甲地指向乙地。", refusal: nil,
                tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
        }.message
        XCTAssertEqual(focusedReply.relationNavigation?.graphParts, ["parallel": "graph"])
        XCTAssertEqual(focusedReply.content.components(separatedBy: "/relation/parallel?").count, 2)
        XCTAssertFalse(focusedReply.content.contains("/relation/route?"))
        XCTAssertEqual(ReadingGraphQuestion.focus("这条箭头说明什么？", mostRecent: .mapRoute(partID: "map", versionID: "r")), .map)
        XCTAssertEqual(ReadingGraphQuestion.focus("地图这条箭头说明什么？", mostRecent: .relation(partID: "graph", edgeID: "r")), .map)
        XCTAssertEqual(ReadingGraphQuestion.focus("关系图这条箭头说明什么？", mostRecent: .mapRoute(partID: "map", versionID: "r")), .graph)
        XCTAssertNil(ReadingGraphQuestion.focus("这条箭头在地图和关系图里各表示什么？", mostRecent: nil))
    }

    func testComparisonReceivesEachAdmittedRelationsOwnShortQuotesWithoutReadingAgain() async throws {
        var (book, mounted) = try fixture()
        let attack = "林軍自甲地啟程，到乙地後拔下原來的旗號。"
        let relief = "沈將軍親自往乙地接應，命另一隊留守甲地。"
        let neutral = String(repeating: "這段記著其他事情。", count: 60)
        let text = neutral + attack + relief + neutral + book.units[0].text
        book.units[0].text = text
        let proofs = [Evidence(unitID: "page-one", quote: neutral + attack), .init(unitID: "page-one", quote: relief + neutral)]
        let edges = zip(["林軍拔旗", "沈將軍接應"], proofs).enumerated().map { index, entry in
            CompositionEdge(id: "edge-\(index)", fromID: "place-a", toID: "place-b", label: entry.0, kind: "knowledge", evidence: [entry.1])
        }
        book.relations += edges.map { .init(id: $0.id, fromID: $0.fromID, toID: $0.toID, label: $0.label, evidence: $0.evidence) }
        let outside = CompositionEdge(id: "outside", fromID: "place-a", toID: "place-b", label: "不能显示的线", kind: "knowledge",
                                      evidence: [.init(unitID: "page-two", quote: book.units[1].text)])
        book.views.append(.init(id: mounted.rendererID, title: "关系工作台", kind: .relations, rendererID: "reading.composition", scope: "current",
            composition: .init(sources: [.init(id: "relations", collection: .relations)], parts: [.init(id: "graph", primitive: .relations, sourceID: "relations")],
                               layout: [.init(id: "root", kind: .part, partID: "graph")], rootID: "root")))
        let contents = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: mounted.rendererID,
            parts: [.init(id: "graph", title: "关系", primitive: .relations, records: (edges + [outside]).map(ReadingWorkbenchContents.Record.connection))])
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: contents.rendererID, observationStatus: .ready)
        let context = ReadingContext(unitID: "page-one", page: 1)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, initialWorkbenchContents: contents)
        let reply = try await ReadingAnswerEngine.run(question: "比较甲地到乙地的两条关系，谁拔旗、谁接应？给我各自的原句。", project: book,
            settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: context, scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 4, workspace: workspace, hostTools: host, preferences: .init(interaction: .functional)) { messages, _, _, _ in
            let payload = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
            XCTAssertTrue(payload.contains("连线ID: edge-0") && payload.contains("连线ID: edge-1"))
            XCTAssertFalse(payload.contains(neutral)); XCTAssertFalse(payload.contains("不能显示的线")); XCTAssertFalse(payload.contains("page-two"))
            XCTAssertTrue(payload.contains(attack)); XCTAssertTrue(payload.contains(relief))
            let markers = MarkdownReferenceLinks.answerQuoteSpans(payload).map { "[quote:\($0.id)]" }
            let actual = markers.filter { !$0.contains("编号") }
            XCTAssertGreaterThanOrEqual(actual.count, 2)
            let body = "[拔旗下令](relation:edge-0) \(actual.suffix(2).first ?? "")\n\n[前去接应](relation:edge-1) \(actual.last ?? "")"
            return .init(message: .init(role: "assistant", content: body, refusal: nil, tool_calls: nil, reasoning_content: nil),
                         finishReason: "stop", tokenCost: 20)
        }
        XCTAssertEqual(reply.message.relationNavigation?.graphParts, ["edge-0": "graph", "edge-1": "graph"])
        XCTAssertTrue(reply.message.evidence.contains { $0.quote.contains(attack) })
        XCTAssertTrue(reply.message.evidence.contains { $0.quote.contains(relief) })
        XCTAssertEqual(reply.diagnostics.toolCalls, 0)
    }

    func testMapAnswerBindsOnlyExactVersionsFromTheMapAndItsReturnedPage() async throws {
        var (book, mounted) = try fixture()
        let first = try XCTUnwrap(book.temporalKnowledge?.relationMetadata.first)
        for id in ["via", "hidden"] {
            book.temporalKnowledge?.relationMetadata.append(.init(id: id, relationID: first.relationID, validity: first.validity,
                sourceAnchorIDs: first.sourceAnchorIDs, assertion: .explicit, spatial: .init(kind: id, eventID: "march")))
        }
        book.views.append(.init(id: mounted.rendererID, title: "地图", kind: .map, rendererID: "map", scope: "current"))
        let observed = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: mounted.rendererID, parts: [
            .init(id: "map", title: "地图", primitive: .map, records: [.route("route", .matches, versionID: "via")])
        ])
        let later = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: mounted.rendererID, parts: [
            .init(id: "map", title: "地图", primitive: .map, records: ["via", first.id, "hidden"].map { .route("route", .matches, versionID: $0) })
        ])
        let keys = try ["via", first.id, "hidden"].map { id in
            try XCTUnwrap(ReadingAnswerRouteTarget.make(partID: "map", relationID: "route", versionID: id, name: "行军", places: [])).key
        }
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: mounted.rendererID,
            mapViewports: [.init(partID: "map", latitude: 30, longitude: 110, latitudeDelta: 3, longitudeDelta: 3,
                objectIDs: [], visibleRouteIDs: ["route"], projectedRouteIDs: ["route"], fullyVisibleRouteIDs: ["route"])], observationStatus: .ready)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkbenchContents: { later }, initialWorkbenchContents: observed)
        let rendered = try await ReadingAnswerEngine.run(question: "说说现在地图上的路线。", project: book,
            settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:], context: nil,
            scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 4, workspace: workspace, hostTools: host, preferences: .init(interaction: .reading)) { messages, _, _, _ in
            let payload = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
            if !messages.contains(where: { $0["role"] as? String == "tool" }) {
                XCTAssertTrue(payload.contains(keys[0])); XCTAssertFalse(payload.contains(keys[1])); XCTAssertFalse(payload.contains(keys[2]))
                return .init(message: .init(role: "assistant", content: nil, refusal: nil,
                    tool_calls: [.init(id: "page", type: "function", function: .init(name: "workspace_content_read",
                        arguments: #"{"partID":"map","recordKind":"route","offset":1,"limit":1}"#))], reasoning_content: nil),
                    finishReason: "tool_calls", tokenCost: 20)
            }
            XCTAssertTrue(payload.contains(keys[1])); XCTAssertFalse(payload.contains(keys[2]))
            let body = "[screen:current]\n[行军](route:\(keys[0]))，[行军](route:\(keys[1]))，[未读](route:\(keys[2]))。"
                + " [旧链接](readingbook://book/workbench/route/\(keys[2])?answer=made-up)"
            return .init(message: .init(role: "assistant", content: body, refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
        }.message
        let saved = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(rendered))
        XCTAssertEqual(saved.routeNavigation?.routes[keys[0]]?.versionID, "via")
        XCTAssertEqual(saved.routeNavigation?.routes[keys[1]]?.versionID, first.id)
        XCTAssertEqual(saved.routeNavigation?.routes.count, 2)
        XCTAssertFalse(saved.content.contains(keys[2])); XCTAssertFalse(saved.content.contains("](route:"))
        XCTAssertFalse(saved.modelReadableContent.contains("readingbook://"))
        XCTAssertNil(saved.relationNavigation)
    }

    func testFirstModelRequestUsesRenderedRoutesAndBindsOnlyAdmittedStages() async throws {
        var (book, original) = try fixture()
        var hidden = book.relations[0]
        hidden.id = "hidden-action"; hidden.label = "未显示的原书行动"
        book.relations.append(hidden)
        var metadata = try XCTUnwrap(book.temporalKnowledge?.relationMetadata.first)
        metadata.id = "hidden-time"; metadata.relationID = hidden.id
        book.temporalKnowledge?.relationMetadata.append(metadata)
        let contents = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: original.rendererID,
            parts: original.parts, navigableEventIDs: ["march", "spoiler"], sourceExcerptTitles: ["saved-excerpt": "对应原文"])
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: original.rendererID,
            mapViewports: [.init(partID: "map", latitude: 30, longitude: 110, latitudeDelta: 0.2, longitudeDelta: 0.4,
                objectIDs: [], visibleRouteIDs: ["route"], projectedRouteIDs: ["route", "hidden-action"], fullyVisibleRouteIDs: [],
                withoutReadingPanels: .init(objectIDs: [], visibleRouteIDs: ["route", "hidden-action"],
                    fullyVisibleRouteIDs: ["route", "hidden-action"], markerGroups: []),
                openGroupEventIDs: ["march"], measuredRouteIDs: ["route", "hidden-action"],
                openGroupMarkers: [.init(targetID: "march", category: .event), .init(targetID: "route", category: .route), .init(targetID: "march", category: .event)])],
            sourceScopeTitle: "指定范围 · 第 1–2 页", observationStatus: .ready)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() },
            readWorkspace: { workspace }, readWorkbenchContents: { contents }, initialWorkbenchContents: contents)
        let result = try await ReadingAnswerEngine.run(question: "这张地图上的行动如何连起来？", project: book,
            settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "page-one", page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false,
            documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 4, workspace: workspace, hostTools: host) { messages, tools, _, _ in
                let system = try XCTUnwrap(messages.first { $0["role"] as? String == "system" }?["content"] as? String)
                XCTAssertTrue(system.contains("事件名可定位工作台，出处页码可回原文"))
                XCTAssertTrue(system.contains("只有读者问用法或两个动作容易混淆时才解释链接"))
                XCTAssertTrue(system.contains("画面随后变化或简报缺失时，用 workspace_context_get"))
                let toolNames = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
                XCTAssertTrue(toolNames.contains("workspace_context_get")); XCTAssertTrue(toolNames.contains("workspace_content_read"))
                let brief = try XCTUnwrap(messages.compactMap { $0["content"] as? String }.first { $0.hasPrefix("提问时的地图画面") })
                XCTAssertTrue(brief.contains("当前画面确认有线段可见 1 条（含完整可见）。其中中心线完整可见 0 条，部分可见 1 条。"))
                XCTAssertTrue(brief.contains("本轮可读的已绘路线 1 条。已确认整条无可见线段 0 条。"))
                XCTAssertTrue(brief.contains("都是 3 个标记。分类为事件 2、路线 1。"))
                XCTAssertTrue(brief.contains("工作台原文范围：指定范围 · 第 1–2 页。"))
                XCTAssertTrue(brief.contains("原文面板「对应原文」已收起（panelID: saved-excerpt）"))
                XCTAssertTrue(brief.contains("只收起伴读与进度，取景和筛选保持原样：本轮可读路线有线段可见 1 条，其中中心线完整可见 1 条。"))
                XCTAssertTrue(brief.contains("行军｜画面：只露出一段｜收起后：中心线完整可见"))
                XCTAssertTrue(brief.contains("｜属于当前展开组"))
                XCTAssertTrue(brief.contains("甲地 → 乙地"))
                XCTAssertEqual(messages.dropLast().last?["content"] as? String, brief)
                XCTAssertEqual(brief.components(separatedBy: "进军｜march").count, 2)
                XCTAssertFalse(brief.contains("未显示的原书行动")); XCTAssertFalse(brief.contains("后续事件"))
                return .init(message: .init(role: "assistant", content: "[进军](event:march)[unit:page-one]。\n请点 **进军** 或 [进军](event:missing-prefix)。**后续事件**。[范围外阶段](event:spoiler)和[猜测](event:invented)。`[示例](event:march)`，`**进军**`。",
                    refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 100)
            }
        let target = try XCTUnwrap(result.message.eventNavigation)
        XCTAssertEqual(target.rendererID, "workbench-a")
        XCTAssertEqual(target.eventIDs, ["march"])
        XCTAssertEqual(try target.source.restore(in: book).unitIDs, ["page-one"])
        XCTAssertEqual(result.message.evidence.map(\.unitID), ["page-one"])
        XCTAssertTrue(result.message.content.contains("[进军](readingbook://book/workbench/event/march?answer=" + result.message.id + ")"))
        XCTAssertTrue(result.message.content.contains("[**进军**](readingbook://book/workbench/event/march?answer=" + result.message.id + ")"))
        XCTAssertFalse(result.message.content.contains("missing-prefix"))
        XCTAssertEqual(result.message.content.components(separatedBy: "](readingbook://book/workbench/event/march?answer=").count, 4)
        XCTAssertTrue(result.message.content.contains("**后续事件**。"))
        XCTAssertTrue(result.message.content.contains("`**进军**`"))
        XCTAssertTrue(result.message.content.contains("范围外阶段和猜测。`[示例](event:march)`"))
        XCTAssertFalse(result.message.content.contains("event:spoiler"))
    }

    func testCrossPageEventOffersBoundedNeighborTextWithoutReplacingCardSources() throws {
        let opening = "检查员在码头找到一本"
        let continuation = "旧账册。"
        let prior = "船队把查获的箱子搬进仓房。"
        let next = "检查员和船长逐项核对。随后把账册交还船主。"
        let units = [
            SourceUnit(id: "p40", order: 0, chapter: "拾遗", page: 40, lineEnd: 3, text: "港口档案\n此前经过。\n40"),
            SourceUnit(id: "p41", order: 1, chapter: "拾遗", page: 41, lineEnd: 5, text: "港口档案\n前一段未列为依据。\n" + prior + "\n" + opening + "\n41"),
            SourceUnit(id: "p42", order: 2, chapter: "拾遗", page: 42, lineEnd: 6, text: "港口档案\n" + continuation + next + "\n\n另一个段落不应加入。\n42")
        ]
        var book = BookProject(id: "journal", title: "港口档案", originalName: "journal.pdf", sourceHash: "journal-hash", units: units)
        book.events = [.init(id: "register", name: "查验账册", evidence: [
            .init(unitID: "p41", quote: prior + "\n" + opening), .init(unitID: "p42", quote: units[2].text)
        ])]
        let card = ReadingWorkbenchCard(partID: "event", title: "事件详情", reference: .event("register"), summary: "查验账册", evidence: [
            .init(unitID: "p41", quote: opening), .init(unitID: "p42", quote: continuation)
        ])
        var context = ReadingContext(unitID: "p41", page: 41)
        context.queryRange = .init(pageStart: 41, pageEnd: 42)
        var query = ReadingQuerySession(snapshot: try .freeze(scope: .range, in: book, context: context), history: [],
                                        loader: nil, providedDocuments: [:], project: book)
        let normal = try XCTUnwrap(query.initialWorkbenchCardSources([card], header: "event", maximumBytes: 2_000))
        XCTAssertFalse(normal.contains("相邻正文"))
        let result = try XCTUnwrap(query.initialWorkbenchCardSources([card], header: "event", maximumBytes: 2_000, includeAdjacentEventText: true))
        XCTAssertTrue(result.contains("卡内出处 1 · 第 41 页 · 行 4"))
        XCTAssertTrue(result.contains("卡内出处 2 · 第 42 页 · 行 2"))
        XCTAssertTrue(result.contains("卡内引文的相邻正文 · 第 41 页 · 行 3"))
        XCTAssertTrue(result.contains(prior) && result.contains(next))
        XCTAssertFalse(result.contains("另一个段落") || result.contains("前一段未列") || result.contains("港口档案"))
        let nearby = MarkdownReferenceLinks.answerQuoteSpans(result).compactMap { query.admittedAnswerQuote($0.id) }
        XCTAssertEqual(Set(nearby.map(\.quote)), Set([opening, continuation, prior, next]))
        var onePage = ReadingQuerySession(snapshot: try .freeze(scope: .page, in: book, context: context), history: [],
                                          loader: nil, providedDocuments: [:], project: book)
        let restricted = try XCTUnwrap(onePage.initialWorkbenchCardSources([card], header: "event", maximumBytes: 2_000, includeAdjacentEventText: true))
        XCTAssertFalse(restricted.contains("相邻正文") || restricted.contains(continuation))
        let tight = try XCTUnwrap(query.initialWorkbenchCardSources([card], header: "event", maximumBytes: normal.utf8.count, includeAdjacentEventText: true))
        XCTAssertEqual(tight, normal)
    }

    func testLongCrossPageProofsReuseThePositionOfASavedExcerptAndOfferCompleteSentences() throws {
        let prefix = (0..<24).map { "The register lists inventory record \($0) under the previous heading." }.joined(separator: "\n")
        let beginning = "May 5. The path was known to be damaged. The crew left with the spare equipment and a guide."
        let small = "ay 5. The path was kn"
        let continuation = "They named the station for its curved landing."
        let units = [
            SourceUnit(id: "p8", order: 0, chapter: "Trip", page: 8, lineEnd: 25, text: prefix + "\n" + beginning),
            SourceUnit(id: "p9", order: 1, chapter: "Trip", page: 9, lineEnd: 25, text: prefix + "\n" + continuation)
        ]
        var book = BookProject(id: "log", title: "Trip log", originalName: "trip.pdf", sourceHash: "trip", units: units)
        let wide = units.map { Evidence(unitID: $0.id, quote: $0.text) }
        book.events = [.init(id: "landing", name: "寻找停靠点", evidence: wide)]
        let precise = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "p8", quote: small, in: book)
        let card = ReadingWorkbenchCard(partID: "axis", title: "过程", reference: .event("landing"), summary: "",
                                        sources: [.anchor(precise)] + wide.map(ReadingEvidenceDestination.quotation))
        let scope = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var query = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: book)
        let packets = try XCTUnwrap(query.initialWorkbenchCardSources([card], header: "event", maximumBytes: 4_500,
                                                                      includeAdjacentEventText: true))
        XCTAssertTrue(packets.contains(beginning))
        XCTAssertTrue(packets.contains(continuation))
        XCTAssertTrue(packets.utf8.count <= 4_500)
        let marked = MarkdownReferenceLinks.answerQuoteSpans(packets).compactMap { query.admittedAnswerQuote($0.id) }
        XCTAssertTrue(marked.contains(.init(unitID: "p8", quote: "The crew left with the spare equipment and a guide.")))
        XCTAssertTrue(marked.contains(.init(unitID: "p9", quote: continuation)))
    }

    func testOpenedRouteSendsTheSelectedVersionAndItsCitablePassagesInTheFirstRequest() async throws {
        var (book, established) = try fixture()
        let second = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "page-one", quote: "某日，甲军", in: book)
        var selected = try XCTUnwrap(book.temporalKnowledge?.relationMetadata.first)
        selected.id = "selected-version"; selected.assertion = .inferred
        selected.sourceAnchorIDs.append(second.id)
        book.temporalKnowledge?.anchors.append(second)
        book.temporalKnowledge?.relationMetadata.append(selected)
        let card = ReadingWorkbenchContents.Part(id: "detail", title: "行动与出处", primitive: .objectDetail,
            records: [.route("route", .matches)], openMapCard: .route(relationID: "route", versionID: selected.id))
        let contents = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: established.rendererID,
            parts: established.parts + [card])
        let scope = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: contents.rendererID, observationStatus: .ready)
        let host = ReadingHostToolAccess(viewActions: ["components_list"], performViewAction: { _, _ in Data() },
            readWorkspace: { workspace }, readWorkbenchContents: { contents }, initialWorkbenchContents: contents)
        let result = try await ReadingAnswerEngine.run(question: "打开的路线有哪两段出处？", project: book,
            settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:], context: nil,
            scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 128_000, remainingRequests: 4, workspace: workspace, hostTools: host) { messages, tools, _, _ in
                let brief = try XCTUnwrap(messages.compactMap { $0["content"] as? String }.first { $0.hasPrefix("提问时的地图画面") })
                XCTAssertTrue(brief.contains("提问时展开的地图卡「行动与出处」(partID: detail)"))
                XCTAssertTrue(brief.contains("依据原文推断的行动"))
                let passages = try XCTUnwrap(messages.dropLast().last?["content"] as? String)
                XCTAssertTrue(passages.contains("软件会生成可点的原文链接"))
                XCTAssertTrue(passages.contains("【卡内出处 1 · 第 1 页 · 行 1 [unit:page-one]｜节选】\n某日，甲军"))
                XCTAssertTrue(passages.contains("【卡内出处 2 · 第 1 页 · 行 1 [unit:page-one]｜节选】\n自甲地进军乙地"))
                XCTAssertFalse(passages.contains("丙地的后续事件"))
                let names = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
                XCTAssertTrue(names.contains("source_read")); XCTAssertTrue(names.contains("components_list"))
                return .init(message: .init(role: "assistant", content: "原书有两处短句[unit:page-one]。", refusal: nil, tool_calls: nil, reasoning_content: nil),
                             finishReason: "stop", tokenCost: 100)
            }
        XCTAssertEqual(result.message.evidence.map(\.unitID), ["page-one"])
        XCTAssertEqual(result.diagnostics.sourceReadIDs, ["page-one"])
        XCTAssertEqual(result.diagnostics.toolCalls, 0)

        var query = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: book, workspace: workspace, hostTools: host)
        let wire = try await query.execute(name: "workspace_content_read", arguments: ["partID": "detail", "recordKind": "route"], maximumBytes: 4_000)
        XCTAssertEqual(try rows(wire).first?["assertion"] as? String, KnowledgeAssertion.inferred.rawValue)
        query.workspace?.observationStatus = .pending
        let pending = try XCTUnwrap(query.workbenchAnswerContext(contents))
        XCTAssertTrue(pending.mapCards.isEmpty)
        XCTAssertTrue(pending.text.contains("未核实路线或范围卡是否展开"))
        XCTAssertFalse(pending.text.contains("没有展开路线或范围卡"))
        query.workspace?.observationStatus = .ready
        let closed = try XCTUnwrap(query.workbenchAnswerContext(established))
        XCTAssertTrue(closed.mapCards.isEmpty)
        XCTAssertTrue(closed.text.contains("提问时没有展开路线或范围卡"))
        let outside = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "page-two", page: 2))
        var restricted = ReadingQuerySession(snapshot: outside, history: [], loader: nil, providedDocuments: [:], project: book, workspace: workspace)
        let limited = try XCTUnwrap(restricted.workbenchAnswerContext(contents))
        XCTAssertTrue(limited.mapCards.isEmpty)
        XCTAssertEqual(limited.mapCardObservation?.status, "open")
        XCTAssertTrue(limited.text.contains("部分详情在本轮范围内不可读"))
        XCTAssertFalse(limited.text.contains("行动与出处"))
        let admitted = try XCTUnwrap(query.workbenchAnswerContext(contents)).mapCards
        XCTAssertNil(try restricted.initialMapCardSources(admitted, maximumBytes: 2_800))
        XCTAssertTrue(restricted.sourceExcerpts.isEmpty)
        XCTAssertNil(try query.initialMapCardSources(admitted, maximumBytes: 20))
        XCTAssertTrue(query.sourceExcerpts.isEmpty)
    }

    func testLiveMapCardCheckTracksChangesAndOnlySuppliesEachAdmittedPassageOnce() async throws {
        let (book, closed) = try fixture()
        let card = ReadingWorkbenchContents.Part(id: "new-detail", title: "路线详情", primitive: .objectDetail,
            records: [.route("route", .matches)], openMapCard: .route(relationID: "route", versionID: "time"))
        let opened = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash,
            rendererID: closed.rendererID, parts: closed.parts + [card])
        let ready = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash,
            rendererID: closed.rendererID, observationStatus: .ready)
        var waiting = ready; waiting.observationStatus = .pending
        var covered = ready; covered.observationStatus = .obscured
        var other = ready; other.rendererID = "another-workbench"
        let observations = CardObservationFeed([(ready, closed), (ready, opened), (ready, opened),
                                                (waiting, opened), (covered, opened), (other, opened), (ready, closed)])
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() },
            readWorkspace: { ready }, readWorkbenchContents: { opened }, initialWorkbenchContents: closed,
            readWorkspaceWithWorkbench: { await observations.next() })
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "page-one", page: 1))
        var query = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:],
                                        project: book, workspace: ready, hostTools: host)
        query.mapCardsAtQuestion = try query.workbenchAnswerContext(closed)?.mapCardObservation
        func cardState(_ wire: String) throws -> [String: Any] {
            try XCTUnwrap(json(wire)["mapCards"] as? [String: Any])
        }
        func sources(_ state: [String: Any]) throws -> [[String: Any]] {
            let cards = try XCTUnwrap(state["cards"] as? [[String: Any]])
            XCTAssertEqual(cards.first?["partID"] as? String, "new-detail")
            return try XCTUnwrap(cards.first?["sources"] as? [[String: Any]])
        }
        let same = try cardState(try await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 6_000))
        XCTAssertEqual(same["status"] as? String, "closed")
        XCTAssertEqual(same["unchangedFromQuestion"] as? Bool, true)
        // A page read does not identify which sentence belongs to the later card.
        query.recordSourceExcerpt("page-one", text: try XCTUnwrap(book.units.first?.text))
        let changed = try cardState(try await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 6_000))
        XCTAssertEqual(changed["status"] as? String, "open")
        XCTAssertEqual(changed["unchangedFromQuestion"] as? Bool, false)
        XCTAssertEqual(try sources(changed).first?["quote"] as? String, quote)
        XCTAssertEqual(query.sourceExcerpts.first?.0, "page-one")
        let repeated = try cardState(try await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 6_000))
        let repeatedSources = try sources(repeated)
        XCTAssertNil(repeatedSources.first?["quote"])
        XCTAssertEqual(repeatedSources.first?["alreadyProvided"] as? Bool, true)
        for _ in 0..<3 {
            let state = try cardState(try await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 6_000))
            XCTAssertEqual(state["status"] as? String, "unverified")
            XCTAssertNil(state["cards"]); XCTAssertNil(state["unchangedFromQuestion"])
        }
        let closedAgain = try cardState(try await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 6_000))
        XCTAssertEqual(closedAgain["status"] as? String, "closed")
        let latest = try XCTUnwrap(query.closingHostReceiptSummaries().last?["actualView"] as? [String: Any])
        XCTAssertEqual((latest["mapCards"] as? [String: Any])?["status"] as? String, "closed")

        let outside = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "page-two", page: 2))
        var limitedHost = host; limitedHost.readWorkspaceWithWorkbench = { (ready, opened) }
        var restricted = ReadingQuerySession(snapshot: outside, history: [], loader: nil, providedDocuments: [:],
                                             project: book, workspace: ready, hostTools: limitedHost)
        let wire = try await restricted.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 6_000)
        let limited = try cardState(wire)
        XCTAssertEqual(limited["status"] as? String, "open")
        XCTAssertEqual(limited["detailsPartial"] as? Bool, true)
        XCTAssertNil(limited["cards"])
        XCTAssertFalse(wire.contains("new-detail"))
        XCTAssertFalse(wire.contains(quote))
        XCTAssertTrue(restricted.sourceExcerpts.isEmpty)
    }

    func testRoutePreviewLinksToTheSavedOccurrenceAndReusesItsTextOnRecapture() async throws {
        var (book, base) = try fixture()
        let keySentence = "甲軍渡過清河，抵達乙地。"
        let unrelated = String(repeating: "這裡另有幾項紀錄。", count: 30)
        let saved = unrelated + keySentence + unrelated
        book.units[0].text += "\n摘錄中的一句\n" + keySentence + "\n實際路線的記錄\n" + saved
        book.units[0].lineEnd = 5
        let proof = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "page-one", quote: saved, in: book)
        let areaProof = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "page-one",
            quote: keySentence, prefix: "摘錄中的一句\n", in: book)
        let areaEvidence = ReadingEvidenceDestination.anchor(areaProof).evidence
        book.entities.append(.init(id: "place-c", typeID: "place", name: "清河", latitude: 31, longitude: 110, evidence: [areaEvidence]))
        book.events.append(.init(id: "zone", name: "观察范围", placeIDs: ["place-a", "place-b", "place-c"], evidence: [areaEvidence]))
        book.relations[0].label = "甲军渡过清河"
        book.relations[0].evidence = [.init(unitID: proof.unitID, quote: proof.quote)]
        book.temporalKnowledge?.anchors += [proof, areaProof]
        book.temporalKnowledge?.relationMetadata[0].sourceAnchorIDs = [proof.id]
        book.temporalKnowledge?.eventMetadata = [.init(eventID: "zone", extent: .init(), sourceAnchorIDs: [areaProof.id], assertion: .explicit,
            area: .init(title: "清河一带", placeIDs: ["place-a", "place-b", "place-c"], sourceAnchorIDs: [areaProof.id], explanation: "按地点示意。"))]

        let route = try XCTUnwrap(SpatialKnowledgeRuntime.routes(in: book).first)
        let picked = try XCTUnwrap(route.cardSources(in: book).first)
        XCTAssertEqual(picked.evidence.quote, keySentence)
        XCTAssertEqual(route.sourceDestinations, [.anchor(proof)])
        guard case .anchor(let excerpt) = picked else { throw ReadingError.invalid("同页重复的原句需要精确锚点。") }
        let resolved = try ReadingExperienceRuntime.resolve(excerpt, in: book)
        let lastOccurrence = (book.units[0].text as NSString).range(of: keySentence, options: [.literal, .backwards])
        XCTAssertEqual(resolved.range, lastOccurrence)
        XCTAssertEqual(picked.locators(in: book.units[0]).full, "第 1 页 · 行 5")

        let record = ReadingWorkbenchContents.Record.route(route.relationID, .matches, versionID: route.id)
        let card = ReadingWorkbenchContents.Part(id: "route-detail", title: "路线详情", primitive: .objectDetail, records: [record],
            openMapCard: .route(relationID: route.relationID, versionID: route.id))
        let areaRecord = ReadingWorkbenchContents.Record.area("zone", .matches)
        let map = ReadingWorkbenchContents.Part(id: "map", title: "地图", primitive: .map, records: [record, areaRecord])
        let contents = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: base.rendererID,
            parts: [map, card],
            mostRecentArrow: .mapRoute(partID: "map", versionID: route.id))
        let areaCard = ReadingWorkbenchContents.Part(id: card.id, title: "范围详情", primitive: .objectDetail, records: [areaRecord],
            openMapCard: .area(eventID: "zone"))
        let areaContents = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: base.rendererID,
            parts: [map, areaCard])
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: base.rendererID, observationStatus: .ready)
        let feed = CardObservationFeed([(workspace, contents), (workspace, areaContents), (workspace, contents)])
        let tools = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkbenchContents: { contents },
            initialWorkbenchContents: contents, readWorkspaceWithWorkbench: { await feed.next() })
        var query = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: book), history: [], loader: nil,
            providedDocuments: [:], project: book, workspace: workspace, hostTools: tools)
        let initial = try XCTUnwrap(query.workbenchAnswerContext(contents, arrowFocus: .map))
        query.mapCardsAtQuestion = initial.mapCardObservation
        let sent = try XCTUnwrap(query.initialMapCardSources(initial.mapCards, maximumBytes: 2_800))
        XCTAssertTrue(sent.contains("第 1 页 · 行 5")); XCTAssertTrue(sent.contains(keySentence)); XCTAssertFalse(sent.contains(unrelated))
        func firstSource(_ wire: String, unchanged: Bool) throws -> [String: Any] {
            let status = try XCTUnwrap(json(wire)["mapCards"] as? [String: Any])
            XCTAssertEqual(status["unchangedFromQuestion"] as? Bool, unchanged)
            let cards = try XCTUnwrap(status["cards"] as? [[String: Any]])
            let sources = try XCTUnwrap(cards.first?["sources"] as? [[String: Any]])
            return try XCTUnwrap(sources.first)
        }
        let routeSource = try firstSource(await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 6_000), unchanged: true)
        let routeMark = try XCTUnwrap(routeSource["answerQuote"] as? String)
        XCTAssertEqual(routeSource["locator"] as? String, "第 1 页 · 行 5")
        XCTAssertEqual(routeSource["alreadyProvided"] as? Bool, true); XCTAssertNil(routeSource["quote"])
        XCTAssertEqual(query.sourceExcerpts.map { $0.1 }, [keySentence])

        let newSource = try firstSource(await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 6_000), unchanged: false)
        let areaMark = try XCTUnwrap(newSource["answerQuote"] as? String)
        XCTAssertNotEqual(routeMark, areaMark)
        XCTAssertEqual(newSource["locator"] as? String, "第 1 页 · 行 3")
        XCTAssertEqual(newSource["quote"] as? String, keySentence)
        let returned = try firstSource(await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 6_000), unchanged: true)
        XCTAssertEqual(returned["answerQuote"] as? String, routeMark)
        XCTAssertEqual(returned["alreadyProvided"] as? Bool, true); XCTAssertNil(returned["quote"])

        let compact = try query.modelSourceText(XCTUnwrap(query.finalEvidence(maximumBytes: 6_000)))
        XCTAssertTrue(compact.contains(routeMark)); XCTAssertTrue(compact.contains(areaMark))
        for (marker, exact) in [(routeMark, excerpt), (areaMark, areaProof)] {
            let rendered = query.renderAnswerQuotes(marker)
            XCTAssertTrue(rendered.contains(ReadingEvidenceDestination.anchor(exact).locators(in: book.units[0]).full))
            let link = try XCTUnwrap(rendered.split(separator: "(").last?.dropLast())
            let fields = try XCTUnwrap(URLComponents(string: String(link))?.queryItems)
            XCTAssertEqual(fields.first(where: { $0.name == "anchor" })?.value, exact.id)
            let start = try XCTUnwrap(fields.first(where: { $0.name == "location" })?.value.flatMap(Int.init))
            let length = try XCTUnwrap(fields.first(where: { $0.name == "length" })?.value.flatMap(Int.init))
            XCTAssertEqual(ReadingExperienceRuntime.restoreAnchor(id: exact.id, unitID: exact.unitID, location: start, length: length, in: book), exact)
            XCTAssertNil(ReadingExperienceRuntime.restoreAnchor(id: exact.id, unitID: exact.unitID, location: start + 1, length: length, in: book))
        }
        let context = ReadingContext(unitID: areaProof.unitID, selectedText: keySentence, page: 1, selectedSourceAnchor: areaProof)
        let restricted = ReadingQuerySession(snapshot: try .freeze(scope: .selection, in: book, context: context), history: [],
            loader: nil, providedDocuments: [:], project: book)
        XCTAssertNotNil(restricted.workbenchCardPassage(.anchor(areaProof), limit: 180))
        XCTAssertNil(restricted.workbenchCardPassage(picked, limit: 180))
    }

    func testScreenOnlyAnswerUsesMeasuredMapWithoutRepairingAnUnneededBookCitation() async throws {
        let (book, contents) = try fixture()
        var workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: contents.rendererID,
            mapViewports: [.init(partID: "map", latitude: 30, longitude: 110, latitudeDelta: 0.2, longitudeDelta: 0.4,
                objectIDs: [], visibleRouteIDs: ["route"], projectedRouteIDs: ["route"], fullyVisibleRouteIDs: ["route"],
                measuredRouteIDs: ["route"])], observationStatus: .ready)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() },
            readWorkbenchContents: { contents }, initialWorkbenchContents: contents)
        for (status, firstText, expectedRequests) in [
            (ReadingWorkspaceObservationStatus.ready, "[screen:current]\n画面可见一条路线。", 1),
            (.ready, "[screen:current]  \n画面可见一条路线。", 1),
            (.ready, "[screen:current]\r\n画面可见一条路线。", 1),
            (.ready, "[screen:current]\n画面可见一条路线。[unit:page-two]", 2),
            (.pending, "[screen:current]\n画面可见一条路线。", 2)
        ] {
            workspace.observationStatus = status
            var requests = 0
            let result = try await ReadingAnswerEngine.run(question: "当前画面画了几条路线？", project: book,
                settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
                context: .init(unitID: "page-one", page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false,
                documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 3, workspace: workspace, hostTools: host) { messages, _, _, _ in
                    requests += 1
                    let content = requests == 1 ? firstText : "书中写到进军。[unit:page-one]"
                    XCTAssertEqual((messages.first?["content"] as? String)?.contains("[screen:current]"), status == .ready)
                    let viewNotices = messages.compactMap { $0["content"] as? String }
                    XCTAssertEqual(viewNotices.contains { $0.hasPrefix("提问时的界面还在载入") }, status == .pending)
                    return .init(message: .init(role: "assistant", content: content, refusal: nil, tool_calls: nil, reasoning_content: nil),
                        finishReason: "stop", tokenCost: 100)
                }
            XCTAssertEqual(requests, expectedRequests)
            XCTAssertEqual(result.message.content, expectedRequests == 1 ? "画面可见一条路线。" : "书中写到进军。[unit:page-one]")
            XCTAssertEqual(result.message.evidence.map(\.unitID), expectedRequests == 1 ? [] : ["page-one"])
        }
    }

    func testTimelineListsUseTheRendererOrderAndStaySeparateFromSelectionAndClock() async throws {
        let (book, _) = try fixture()
        let axis = "narrative-domain:source-order"
        func contents(open list: ReadingWorkbenchContents.TimelineFocus.EventList?, selected: [String] = []) -> ReadingWorkbenchContents {
            .init(bookID: book.id, sourceHash: book.sourceHash, rendererID: "timeline-workbench", parts: [
                .init(id: "axis", title: "阅读顺序", primitive: .timeline, records: [.object("march"), .object("spoiler")],
                    timeGroup: "main", timelineFocus: .init(axis: axis, selectedEventIDs: selected, openList: list))
            ], observesReadingFocus: true)
        }
        let open = contents(open: .init(phaseID: "actual", title: "当前阶段", eventIDs: ["spoiler", "march"]))
        let closed = contents(open: nil, selected: ["march"])
        let ready = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: open.rendererID,
            selectedObjectIDs: ["march"], timeWindows: [.init(groupID: "other", axis: axis, from: 0, to: 1, current: 0)], observationStatus: .ready)
        var filtered = ready
        filtered.timeWindows?.append(.init(groupID: "main", axis: axis, from: 1, to: 1, current: 1))
        var pending = filtered; pending.observationStatus = .pending
        let feed = CardObservationFeed([(filtered, closed), (pending, open)])
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkspace: { ready },
            readWorkbenchContents: { open }, initialWorkbenchContents: open, readWorkspaceWithWorkbench: { await feed.next() })
        let scope = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var query = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:],
                                        project: book, workspace: ready, hostTools: host)
        let initial = try XCTUnwrap(query.workbenchAnswerContext(open))
        query.timelineAtQuestion = initial.timelineObservation
        XCTAssertTrue(initial.text.contains("已展开阶段清单「当前阶段」"))
        XCTAssertTrue(initial.text.contains("未加时间筛选"))
        XCTAssertTrue(initial.text.contains("没有选中事件"))
        XCTAssertTrue(initial.text.contains("没有展开事件详情卡"))
        let list = try XCTUnwrap(initial.timelineObservation?.panels.first?.list)
        XCTAssertEqual(list.rows.map(\.id), ["spoiler", "march"])
        XCTAssertEqual(list.rows.map(\.pages), ["第2页", "第1页"])
        let crowded = ReadingWorkbenchAnswerContext(rendererID: initial.rendererID, stages: [], stageTitles: [:],
            text: String(repeating: "显示资料", count: 1_000), hasMapObservation: true, mapCardObservation: nil,
            timelineObservation: initial.timelineObservation)
        let compact = try XCTUnwrap(crowded.bounded(to: 2_000))
        XCTAssertFalse(compact.hasMapObservation)
        XCTAssertTrue(compact.text.contains("已展开阶段清单「当前阶段」"))
        let later = try await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 8_000)
        let actual = try XCTUnwrap(json(later)["timelineFocus"] as? [String: Any])
        XCTAssertEqual(actual["unchangedFromQuestion"] as? Bool, false)
        XCTAssertTrue((actual["summary"] as? String)?.contains("当前时间筛选：第2页") == true)
        XCTAssertTrue((actual["summary"] as? String)?.contains("时间轴选中｜进军") == true)
        XCTAssertFalse(later.contains("当前阶段"))
        let unavailable = try await query.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 8_000)
        let unknown = try XCTUnwrap(json(unavailable)["timelineFocus"] as? [String: Any])
        XCTAssertEqual(unknown["status"] as? String, "unverified")
        XCTAssertNil(unknown["summary"])

        let narrow = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "page-one", page: 1))
        let restricted = ReadingQuerySession(snapshot: narrow, history: [], loader: nil, providedDocuments: [:],
                                             project: book, workspace: ready, hostTools: host)
        let limited = try XCTUnwrap(restricted.workbenchAnswerContext(open)?.timelineObservation?.panels.first?.list)
        XCTAssertTrue(limited.partial)
        XCTAssertNil(limited.title)
        XCTAssertEqual(limited.rows.map(\.id), ["march"])
    }

    func testOpenedEventSuppliesTheFullAdmittedEvidenceOfBothPagesOnTheFirstRequest() async throws {
        var (book, _) = try fixture()
        let latePassage = String(repeating: "前文资料", count: 75) + "页末才记载要点。"
        book.units[0].text += "\n" + latePassage
        book.units[0].lineEnd = 2
        let proof = [Evidence(unitID: "page-one", quote: latePassage), .init(unitID: "page-two", quote: "丙地的后续事件。")]
        let destinations = try proof.map { evidence in
            ReadingEvidenceDestination.anchor(try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash,
                unitID: evidence.unitID, quote: evidence.quote, in: book))
        }
        book.events.append(.init(id: "two-pages", name: "跨页事件", evidence: proof))
        let card = ReadingWorkbenchContents.OpenEventCard(eventID: "two-pages", sources: destinations)
        let details = ReadingWorkbenchContents.Part(id: "story", title: "详情", primitive: .objectDetail,
            records: [.object("two-pages")], openEventCard: card)
        let inline = ReadingWorkbenchContents.Part(id: "axis", title: "时间轴", primitive: .timeline,
            records: [.object("two-pages")], timelineFocus: .init(axis: "narrative-domain:source-order",
                selectedEventIDs: ["two-pages"], openList: nil), openEventCard: card)
        func rendered(_ parts: [ReadingWorkbenchContents.Part]) -> ReadingWorkbenchContents {
            .init(bookID: book.id, sourceHash: book.sourceHash, rendererID: "event-workbench", parts: parts, observesReadingFocus: true)
        }
        let contents = rendered([inline])
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: contents.rendererID, observationStatus: .ready)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkbenchContents: { contents },
                                         initialWorkbenchContents: contents)
        let result = try await ReadingAnswerEngine.run(question: "给出这张事件详情卡的两处出处。", project: book,
            settings: .init(model: "fixture", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:], context: nil,
            scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000,
            remainingRequests: 3, workspace: workspace, hostTools: host, preferences: .init(interaction: .functional)) { messages, _, _, _ in
                let packet = try XCTUnwrap(messages.dropLast().last?["content"] as? String)
                XCTAssertTrue(packet.hasPrefix("以下是本轮展开的事件详情"))
                XCTAssertTrue(packet.contains("第 1 页 · 行 2 [unit:page-one]｜节选】\n" + latePassage))
                XCTAssertTrue(packet.contains("第 2 页 · 行 1 [unit:page-two]｜节选】\n丙地的后续事件。"))
                return .init(message: .init(role: "assistant", content: "第一处[unit:page-one]，第二处[unit:page-two]。",
                    refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 100)
            }
        XCTAssertEqual(result.diagnostics.toolCalls, 0)
        XCTAssertEqual(result.message.evidence.map(\.unitID), ["page-one", "page-two"])

        let narrow = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "page-one", page: 1))
        var session = ReadingQuerySession(snapshot: narrow, history: [], loader: nil, providedDocuments: [:],
                                         project: book, workspace: workspace, hostTools: host)
        let focus = try XCTUnwrap(session.workbenchAnswerContext(contents)?.timelineObservation)
        XCTAssertTrue(focus.eventCardsPartial)
        XCTAssertEqual(focus.eventCards.first?.title, "事件详情")
        XCTAssertEqual(focus.eventCards.first?.evidence, [proof[0]])
        let wire = try session.timelineFocusReceipt(focus, maximumBytes: 5_000)
        let text = try session.json(wire)
        XCTAssertTrue(text.contains(latePassage))
        XCTAssertFalse(text.contains("跨页事件"))
        XCTAssertFalse(text.contains("丙地的后续事件"))
        XCTAssertFalse(text.contains("unit:page-two"))

        let full = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let open = ReadingQuerySession(snapshot: full, history: [], loader: nil, providedDocuments: [:],
                                       project: book, workspace: workspace, hostTools: host)
        let combined = try XCTUnwrap(open.workbenchAnswerContext(rendered([inline, details]))?.timelineObservation)
        XCTAssertEqual(combined.eventCardCount, 1)
        XCTAssertEqual(combined.eventCards.first?.partID, details.id)
        XCTAssertEqual(combined.eventCards.first?.sources, destinations)
        let closed = ReadingWorkbenchContents.Part(id: inline.id, title: inline.title, primitive: .timeline,
            records: inline.records, timelineFocus: inline.timelineFocus)
        XCTAssertEqual(try open.workbenchAnswerContext(rendered([closed]))?.timelineObservation?.eventCardCount, 0)
    }

    func testMapBriefKeepsTheVisibleMapAndItsOwnTimeFilterTogether() throws {
        let (book, original) = try fixture()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let maps = ["early", "late", "whole"]
        let contents = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: original.rendererID,
            parts: maps.map { .init(id: $0, title: $0, primitive: .map, records: [.route("route", .matches)], timeGroup: $0) })
        let axis = "narrative-domain:source-order"
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: contents.rendererID,
            mapViewports: maps.map { .init(partID: $0, latitude: 30, longitude: 110, latitudeDelta: 1,
                longitudeDelta: 1, objectIDs: [], visibleRouteIDs: ["route"], projectedRouteIDs: ["route"],
                framing: $0 == "late" ? .local : .overview) },
            timeWindows: [.init(groupID: "late", axis: axis, from: 1, to: 1, current: 1),
                          .init(groupID: "early", axis: axis, from: 0, to: 0, current: 0)], observationStatus: .ready)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, workspace: workspace)
        let brief = try XCTUnwrap(session.workbenchAnswerContext(contents)?.text)
        XCTAssertTrue(brief.contains("「early」，全览视角\n当前地图时间筛选：第1页（原文顺序）。"))
        XCTAssertTrue(brief.contains("「late」，局部视角\n当前地图时间筛选：第2页（原文顺序）。"))
        XCTAssertTrue(brief.contains("「whole」，全览视角\n当前地图时间筛选：全段（沿用工作台原文范围，未加时间筛选）。"))
        session.workspace?.observationStatus = .pending
        let pending = try XCTUnwrap(session.workbenchAnswerContext(contents))
        XCTAssertFalse(pending.hasMapObservation)
        XCTAssertFalse(pending.text.contains("当前地图时间筛选"))
    }

    func testUnavailableMapDetailsDoNotMasqueradeAsACompleteRouteList() throws {
        let (book, original) = try fixture()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "page-one", page: 1))
        let contents = ReadingWorkbenchContents(bookID: book.id, sourceHash: book.sourceHash, rendererID: original.rendererID, parts: [
            .init(id: "map", title: "地图", primitive: .map, records: [.route("route", .matches), .route("outside-scope", .unknown)])])
        let workspace = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: contents.rendererID)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, workspace: workspace)
        let brief = try XCTUnwrap(session.workbenchAnswerContext(contents)?.text)
        XCTAssertTrue(brief.contains("仅列出本次可读的部分路线"))
        XCTAssertTrue(brief.contains("画面：未取得屏幕核对"))
        XCTAssertFalse(brief.contains("outside-scope")); XCTAssertFalse(brief.contains("已绘路线"))
        session.workspace?.rendererID = "another-renderer"
        XCTAssertNil(try session.workbenchAnswerContext(contents))
    }

    func testRouteToolUsesLiveProjectionAndDistinguishesUnknownFromHidden() async throws {
        let (book, contents) = try fixture()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "page-one", page: 1))
        var map = ReadingMapViewport(partID: "map", latitude: 30, longitude: 110, latitudeDelta: 0.2, longitudeDelta: 0.4,
            objectIDs: [], visibleRouteIDs: ["route"], projectedRouteIDs: ["route"], fullyVisibleRouteIDs: ["route"],
            measuredRouteIDs: ["route"])
        XCTAssertEqual(map.routeCoverage("route"), .complete)
        XCTAssertEqual(map.routeCoverage("not-drawn"), .notDrawn)
        map.fullyVisibleRouteIDs = nil
        XCTAssertEqual(map.routeCoverage("route"), .visible)
        map.fullyVisibleRouteIDs = []
        XCTAssertEqual(map.routeCoverage("route"), .segment)
        map.visibleRouteIDs = []
        XCTAssertEqual(map.routeCoverage("route"), .notVisible)
        let current = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: contents.rendererID,
            mapViewports: [map], observationStatus: .ready)
        map.measuredRouteIDs = nil
        XCTAssertEqual(map.routeCoverage("route"), .unverified)
        var prior = current
        prior.mapViewports = [map]
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() }, readWorkspace: { current },
            readWorkbenchContents: { contents })
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:],
            project: book, workspace: prior, hostTools: host)
        let result = try await query.execute(name: "workspace_content_read", arguments: ["recordKind": "route"], maximumBytes: 4000)
        XCTAssertEqual(try rows(result).first?["screenCoverage"] as? String, "not_visible")
        XCTAssertEqual(try rows(result).first?["places"] as? [String], ["甲地", "乙地"])
        query.workspace?.observationStatus = .pending
        XCTAssertNil(query.readyMapViewport(rendererID: contents.rendererID, partID: "map"))
    }
}
