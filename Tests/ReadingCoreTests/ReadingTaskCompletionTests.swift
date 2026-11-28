import Foundation
import XCTest
@testable import ReadingCore

final class ReadingTaskCompletionTests: XCTestCase {
    func testContextualOriginalSpeechRequiresExactWordsEvenWithNoExtraLink() {
        let excerpts = [("u", "“The visitors acted!” she cried. They reached the village.")]
        let draft = "归属是人物原话。她喊出“The visitors act!”。卡片标签「前往附近村落」概括了下文。"
        let issues = ReadingQuotedCitation.contextualIssues(in: draft, excerpts: excerpts, allowsPDFWordWrap: false)
        XCTAssertEqual(issues.map(\.quote), ["The visitors act!"])
        XCTAssertEqual(issues.map(\.line), [1])
        XCTAssertTrue(ReadingQuotedCitation.contextualIssues(in: draft.replacingOccurrences(of: "act!", with: "acted!"),
            excerpts: excerpts, allowsPDFWordWrap: false).isEmpty)
    }

    func testPublicationReviewIgnoresEchoedDraftMetadataButChecksDecision() throws {
        let fence = String(repeating: String(UnicodeScalar(96)!), count: 3)
        let wrapped = fence + "json\r\n" + #"{"complete":true,"gaps":[],"answer":"已核对。"}"# + "\r\n" + fence
        XCTAssertEqual(try ReadingTaskCompletionReview.publication(wrapped).answer, "已核对。")
        XCTAssertThrowsError(try ReadingTaskCompletionReview.publication(wrapped + "\n额外说明"))
        let reviewed = try ReadingTaskCompletionReview.publication(
            #"{"partial":false,"complete":true,"gaps":[],"answer":"已核对。"}"#)
        XCTAssertTrue(reviewed.gaps.isEmpty)
        XCTAssertEqual(reviewed.answer, "已核对。")
        XCTAssertThrowsError(try ReadingTaskCompletionReview.publication(
            #"{"partial":false,"complete":true,"gaps":["缺出处"],"answer":null}"#))
        XCTAssertThrowsError(try ReadingTaskCompletionReview.publication(
            #"{"partial":false,"complete":true,"gaps":[]}"#))
    }

    private func definition(graph: Bool = false) -> CompositionDefinition {
        var sources = [CompositionDataSource(id: "people", collection: .objects)]
        var parts = [CompositionPart(id: "list", primitive: .objectList, sourceID: "people")]
        if graph {
            sources.append(.init(id: "roles", collection: .participations))
            parts.append(.init(id: "links", primitive: .relations, sourceID: "roles"))
        }
        var layout = parts.map { CompositionLayoutNode(id: "l." + $0.id, kind: .part, partID: $0.id) }
        layout.append(.init(id: "root", kind: .row, children: layout.map(\.id)))
        return .init(sources: sources, parts: parts, layout: layout, rootID: "root")
    }
    private func book() -> BookProject {
        var value = BookProject(title: "研究笔记", originalName: "notes.txt", sourceHash: "completion", units: [.init(id: "u", order: 0, chapter: "实验", text: "阿岚与柏舟参与试验。")])
        PluginEngine.seed(&value); return value
    }
    private func shown(_ definition: CompositionDefinition, view: String, confirmation: Bool = false) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["ok": true, "status": "success", "opened": true, "analysisCreated": false,
            "viewID": view, "rendererID": "reading.composition", "confirmationOnly": confirmation,
            "compositionParts": try ReadingComponentManifest.summary(definition)])
    }
    private func response(_ name: String, _ arguments: [String: Any]) throws -> ProviderClient.Result {
        .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: UUID().uuidString, type: "function",
            function: .init(name: name, arguments: String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
    }
    private func text(_ value: String) -> ProviderClient.Result { .init(message: .init(role: "assistant", content: value, refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20) }

    func testConfirmationOnlyOpenKeepsAnEarlierLayoutReview() async throws {
        let value = book()
        var session = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: value),
            history: [], loader: nil, providedDocuments: [:], project: value)
        let opening = String(decoding: try shown(definition(), view: "navigation", confirmation: true), as: UTF8.self)
        try session.recordHostReceipt(opening, tool: "component_show")
        XCTAssertNil(try session.taskCompletionRevision())
        let edited = String(decoding: try shown(definition(), view: "organized"), as: UTF8.self)
        try session.recordHostReceipt(edited, tool: "component_show")
        try session.recordHostReceipt(opening, tool: "component_show")
        let facts = try await session.taskCompletionFacts()
        XCTAssertTrue(try XCTUnwrap(facts).contains("organized"))
        XCTAssertTrue(try XCTUnwrap(session.taskCompletionRevision()).contains("organized"))
    }

    func testReviewUsesCommittedCardOrderWithoutRequiringAnOpenedView() async throws {
        let value = book()
        var session = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: value), history: [], loader: nil,
                                          providedDocuments: [:], project: value)
        let revision = String(repeating: "a", count: 64)
        let manifest = try ReadingComponentManifest.summary(definition())
        let orders: [[String: Any]] = [["parentID": "tabs", "children": [["title": "事件与出处"], ["title": "事件清单"]]]]
        let receipt: [String: Any] = ["ok": true, "status": "success", "viewID": "saved", "layoutRevision": revision,
            "opened": false, "openStatus": "not_requested", "layoutSaved": true, "layoutAdjusted": true,
            "compositionParts": manifest, "savedContainerOrders": orders]
        try session.recordHostReceipt(try session.json(receipt), tool: "component_show")
        let savedFacts = try await session.taskCompletionFacts()
        let saved = try XCTUnwrap(savedFacts)
        XCTAssertTrue(saved.contains("lastSavedLayout"))
        XCTAssertFalse(saved.contains("lastOpenedView"))
        XCTAssertTrue(saved.contains("事件清单"))
        XCTAssertTrue(try XCTUnwrap(session.taskCompletionRevision()).contains(revision))
        XCTAssertTrue(session.closingHostReceiptSummaries().contains { $0["lastSavedLayout"] != nil })

        var repeated = receipt
        repeated["savedContainerOrders"] = [["parentID": "column", "children": [["title": "日期轴"]]]]
        repeated["layoutAdjusted"] = false
        try session.recordHostReceipt(try session.json(repeated), tool: "component_show")
        let repeatedFacts = try await session.taskCompletionFacts()
        XCTAssertTrue(try XCTUnwrap(repeatedFacts).contains("事件清单"))
        XCTAssertTrue(try XCTUnwrap(repeatedFacts).contains("日期轴"))

        var reopened = receipt.filter { !["layoutSaved", "openStatus", "savedContainerOrders"].contains($0.key) }
        reopened["opened"] = true
        try session.recordHostReceipt(try session.json(reopened), tool: "component_show")
        let currentFacts = try await session.taskCompletionFacts()
        XCTAssertTrue(try XCTUnwrap(currentFacts).contains("事件清单"))
        reopened["layoutRevision"] = String(repeating: "b", count: 64)
        try session.recordHostReceipt(try session.json(reopened), tool: "component_show")
        let differentFacts = try await session.taskCompletionFacts()
        XCTAssertFalse(try XCTUnwrap(differentFacts).contains("事件清单"))
    }

    func testSaveClaimRequiresAReceiptForTheTargetLayout() throws {
        let value = book(), revision = String(repeating: "a", count: 64)
        var session = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: value),
            history: [], loader: nil, providedDocuments: [:], project: value)
        let draft = "已在同一工作台保存调整，两张卡位置都已更新。"
        let opened: [String: Any] = ["ok": true, "status": "success", "viewID": "board", "opened": true, "layoutRevision": revision]
        try session.recordHostReceipt(try session.json(opened), tool: "components_list")
        try session.recordHostReceipt(try session.json(opened), tool: "component_show")
        XCTAssertTrue(session.missingLayoutSave(in: draft, viewID: "board", namedCards: []))
        var saved = opened
        saved["viewID"] = "other"; saved["opened"] = false; saved["layoutSaved"] = true; saved["openStatus"] = "not_requested"
        try session.recordHostReceipt(try session.json(saved), tool: "component_show")
        XCTAssertTrue(session.missingLayoutSave(in: draft, viewID: "board", namedCards: []))
        saved["viewID"] = "board"
        try session.recordHostReceipt(try session.json(saved), tool: "component_show")
        XCTAssertFalse(session.missingLayoutSave(in: draft, viewID: "board", namedCards: []))
        XCTAssertEqual(session.unopenedLayoutSaveID(), "board")
        try session.recordHostReceipt(try session.json(opened), tool: "component_show")
        XCTAssertEqual(session.unopenedLayoutSaveID(), "other")

        for text in ["建议把卡片放到上方，确认以后再保存布局。", "工作台尚未保存。", "已打开工作台。",
                     "> 工作台已保存", "「这一页的工作台已保存」", "```\n布局已保存\n```", "The workbench has not been saved."] {
            XCTAssertFalse(ReadingLayoutSaveClaim.matches(text, namedCards: []), text)
        }
        for text in ["已保存：新增一条联系，人物、布局与当前选择均未改动。",
                     "关系已保存，本轮只更新了资料。工作台保持原样。",
                     "我已在工作台中保存一条资料。", "我已保存工作台里的原文依据。",
                     "I have saved the source in the workbench, and the layout remains unchanged."] {
            XCTAssertFalse(ReadingLayoutSaveClaim.matches(text, namedCards: []), text)
        }
        XCTAssertTrue(ReadingLayoutSaveClaim.matches("已在工作台中保存布局调整。", namedCards: []))
        XCTAssertTrue(ReadingLayoutSaveClaim.matches("已保存资料，工作台布局已调整。", namedCards: []))
        XCTAssertTrue(ReadingLayoutSaveClaim.matches("The layout has been saved.", namedCards: []))
        XCTAssertTrue(ReadingLayoutSaveClaim.matches("「调查名单」已改名。", namedCards: ["调查名单"]))
    }

    func testUnsupportedSaveContinuesInTheSameConversationAndLinksOnlyTheCommittedLayout() async throws {
        var value = book()
        let view = ViewDefinition(id: "board", title: "调研视图", kind: .knowledge, rendererID: "reading.composition",
            composition: definition(graph: true))
        value.views.append(view)
        let revision = try ReadingComponentLayout.revision(view)
        let receipt = try JSONSerialization.data(withJSONObject: ["ok": true, "status": "success", "viewID": view.id,
            "rendererID": "reading.composition", "componentTitle": view.title, "opened": false, "openStatus": "not_requested",
            "layoutSaved": true, "layoutAdjusted": true, "analysisCreated": false, "layoutRevision": revision,
            "compositionParts": try ReadingComponentManifest.summary(definition(graph: true))])
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { name, data in
            XCTAssertEqual(name, "component_show")
            let request = try ReadingComponentRequest.decode(data)
            XCTAssertEqual(request.viewID, view.id)
            XCTAssertEqual(request.saveOnly, true)
            return receipt
        })
        let question = "请把「调研视图」里的人物清单改名，保存布局后继续阅读。"
        let unsupported = "我已在调研工作台保存调整。"
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: question, project: value,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "u"), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 8, hostTools: access, preferences: .init(interaction: .functional, style: .research)) { messages, tools, _, _ in
            requests += 1
            switch requests {
            case 1: return self.text(unsupported)
            case 2:
                XCTAssertEqual(AITaskRequestPurpose.current, .correction)
                XCTAssertTrue(messages.contains { $0["content"] as? String == question })
                XCTAssertTrue(messages.contains { $0["content"] as? String == unsupported })
                XCTAssertTrue(String(describing: messages.last).contains("尚未收到本轮工作台布局的保存回执"))
                XCTAssertFalse(tools.isEmpty)
                return try self.response("component_show", ["viewID": view.id, "layoutRevision": revision, "saveOnly": true,
                    "compositionEdits": ["partEdits": [["partID": "list", "title": "调查名单"]]]])
            case 3: return self.text("已保存调研视图的布局。")
            default:
                XCTAssertEqual(requests, 4)
                XCTAssertTrue(tools.isEmpty)
                return self.text(#"{"complete":true,"gaps":[]}"#)
            }
        }
        XCTAssertEqual(requests, 4)
        XCTAssertEqual(result.diagnostics.completionReview?.status, .passed)
        XCTAssertEqual(result.message.pendingWorkbench?.rendererID, view.id)
        XCTAssertTrue(result.message.content.contains("[打开工作台](readingbook://book/"))
        XCTAssertEqual(try result.message.pendingWorkbench?.source.restore(in: value).unitIDs, ["u"])
    }

    func testUnsupportedSaveAtBudgetLimitReportsLayoutStatus() async throws {
        let value = book()
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in
            XCTFail("No tool ran"); return Data()
        })
        let result = try await ReadingAnswerEngine.run(question: "保存这张工作台布局。", project: value,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "u"), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 1, hostTools: access, preferences: .init(interaction: .functional, style: .research)) { _, _, _, finalOnly in
                XCTAssertTrue(finalOnly)
                return self.text("工作台布局已保存。")
            }
        XCTAssertEqual(result.message.content, ReadingLayoutSaveClaim.unconfirmed)
        XCTAssertTrue(result.diagnostics.layoutSavePending)
        XCTAssertNil(result.message.pendingWorkbench)
        XCTAssertTrue(result.message.evidence.isEmpty)
    }

    func testExactCardEditCanCloseFromTheMatchingStoredRevision() async throws {
        var value = book()
        var layout = definition(graph: true)
        layout.parts[0].title = "观察名单"
        layout.parts[1].title = "关系说明"
        let before = ViewDefinition(id: "study", title: "读书观察", kind: .knowledge, rendererID: "reading.composition", composition: layout)
        value.views.append(before)
        let question = "请在已有的「读书观察」工作台里，把「观察名单」放在「关系说明」之后，再把「观察名单」改名为「观察对象」。保持同一个组和资料，写回同一个工作台。只保存，先不打开工作台。告诉我两张卡现在的顺序。"
        let edit = try XCTUnwrap(ReadingExplicitCardEdit(question: question, view: before, types: value.types))
        var saved = before
        saved.composition?.parts[0].title = "观察对象"
        saved.composition?.layout[layout.layout.count - 1].children = ["l.links", "l.list"]
        XCTAssertEqual(saved.composition, edit.expected)
        let revision = try ReadingComponentLayout.revision(saved)
        var updated = value; updated.views[updated.views.count - 1] = saved
        let committed = updated
        let receipt = try JSONSerialization.data(withJSONObject: ["ok": true, "status": "success", "viewID": before.id,
            "rendererID": "reading.composition", "componentTitle": before.title, "opened": false, "openStatus": "not_requested",
            "layoutSaved": true, "layoutAdjusted": true, "analysisCreated": false, "layoutRevision": revision,
            "compositionParts": try ReadingComponentManifest.summary(edit.expected)])
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt })
        let proposals = ReadingProposalToolAccess(proposalTools: [], prepare: { _, _ in Data() }, currentProject: { committed })
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: question, project: value,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "u"), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 6, hostTools: access, proposalAccess: proposals,
            preferences: .init(interaction: .functional, style: .research)) { _, _, _, _ in
                requests += 1
                guard requests == 1 else { return self.text("多余的模型请求。") }
                return try self.response("component_show", ["viewID": before.id, "saveOnly": true,
                    "layoutRevision": ReadingComponentLayout.revision(before),
                    "compositionEdits": ["partEdits": [["partID": "list", "title": "观察对象", "afterPartID": "links"]]]])
            }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(result.diagnostics.completionReview?.status, .notRequired)
        XCTAssertFalse(result.diagnostics.layoutSavePending)
        XCTAssertTrue(result.diagnostics.notices.contains("软件已按保存回执核对卡名和位置。"))
        XCTAssertEqual(result.message.pendingWorkbench?.rendererID, before.id)
        XCTAssertTrue(result.message.content.contains("「观察对象」紧接在「关系说明」之后"))

        XCTAssertNil(ReadingExplicitCardEdit(question: question + "请解释这样是否适合双向联动。", view: before, types: []))
        XCTAssertNil(ReadingExplicitCardEdit(question: "把「观察名单」改名为「观察对象」，只保存。不对，请先问我。", view: before, types: []))
        XCTAssertNil(ReadingExplicitCardEdit(question: "把「观察名单」改名为「观察对象」，然后打开工作台。", view: before, types: []))
    }

    func testCrossGroupCardEditKeepsAPartialSavePending() async throws {
        var initial = book(), layout = definition(graph: true)
        layout.parts[0].title = "站点"
        layout.parts[1].title = "行程"
        layout.layout[2].children = ["first", "second"]
        layout.layout.append(.init(id: "first", kind: .tabs, children: ["l.list"]))
        layout.layout.append(.init(id: "second", kind: .tabs, children: ["l.links"]))
        let view = ViewDefinition(id: "route", title: "行程记录", kind: .knowledge, rendererID: "reading.composition", composition: layout)
        initial.views.append(view)
        let question = "把「站点」移到「行程」所在的页签组紧接其后面，把「站点」改叫「考察站点」。只保存。"
        let edit = try XCTUnwrap(ReadingExplicitCardEdit(question: question, view: view, types: []))
        XCTAssertEqual(edit.expected.layout.first { $0.id == "second" }?.children, ["l.links", "l.list"])
        XCTAssertNil(ReadingExplicitCardEdit(question: question + "保持原有页签组。", view: view, types: []))
        var renamed = view
        renamed.composition?.parts[0].title = "考察站点"
        var partial = initial; partial.views[partial.views.count - 1] = renamed
        let stored = partial
        let input = ReadingProposalToolAccess(proposalTools: [], prepare: { _, _ in Data() }, currentProject: { stored })
        var session = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: initial), history: [], loader: nil,
            providedDocuments: [:], project: initial, proposalAccess: input)
        let receipt: [String: Any] = ["ok": true, "status": "success", "viewID": view.id,
            "opened": false, "openStatus": "not_requested", "layoutSaved": true, "layoutRevision": try ReadingComponentLayout.revision(renamed)]
        try session.recordHostReceipt(try session.json(receipt), tool: "component_show")
        let observation = try await session.observedCardEdit(edit, permitLocalClose: true, question: question)
        let status = try XCTUnwrap(observation)
        XCTAssertEqual(status.items.map(\.saved), [true, false])
        XCTAssertFalse(status.locallyComplete)
        XCTAssertTrue(status.items[1].title.contains("页签组"))
        let pending = try XCTUnwrap(status.continuation)
        let reopened = try JSONDecoder().decode(ReadingLayoutContinuation.self, from: JSONEncoder().encode(pending))
        XCTAssertEqual(reopened, pending)
        let arguments: [String: Any] = ["viewID": view.id, "layoutRevision": try ReadingComponentLayout.revision(renamed), "saveOnly": true,
            "compositionEdits": ["partEdits": [["partID": "list", "afterPartID": "links"]],
                "placements": [["partID": "list", "parentID": "second", "nodeID": "l.list"]]]]
        func wire(_ row: [String: Any]) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self) }
        let admitted = try reopened.submission(wire(arguments))
        XCTAssertEqual(try admitted.applying(to: XCTUnwrap(renamed.composition)), edit.expected)
        var redundant = arguments
        redundant["compositionEdits"] = ["partEdits": [["partID": "list", "afterPartID": "links"]],
            "placements": [["partID": "list", "parentID": "second", "afterNodeID": "links"]]]
        XCTAssertEqual(try reopened.submission(wire(redundant)).applying(to: XCTUnwrap(renamed.composition)), edit.expected)
        redundant["compositionEdits"] = ["partEdits": [["partID": "list", "afterPartID": "links"]],
            "placements": [["partID": "list", "parentID": "first"]]]
        XCTAssertThrowsError(try reopened.submission(wire(redundant)))
        var stale = arguments
        stale["layoutRevision"] = try ReadingComponentLayout.revision(view)
        XCTAssertThrowsError(try reopened.submission(wire(stale)))
        var repeats = arguments
        repeats["compositionEdits"] = ["partEdits": [["partID": "list", "afterPartID": "links", "title": "考察站点"]],
            "placements": [["partID": "list", "parentID": "second", "nodeID": "l.list"]]]
        XCTAssertThrowsError(try reopened.submission(wire(repeats)))
    }

    func testMultipleExplicitCardEditsKeepReceiptedFieldsAndRebaseOnlyOverUnrelatedChanges() async throws {
        var initial = book(), layout = definition(graph: true)
        layout.parts[0].title = "站点"
        layout.parts[1].title = "行程"
        layout.parts += [.init(id: "anchor", primitive: .objectList, sourceID: "people", title: "地点对照"),
                         .init(id: "extra", primitive: .objectList, sourceID: "people", title: "我的资料")]
        layout.layout[2].children = ["first", "l.anchor", "l.extra"]
        layout.layout += [.init(id: "first", kind: .tabs, children: ["l.list", "l.links"]),
                          .init(id: "l.anchor", kind: .part, partID: "anchor"),
                          .init(id: "l.extra", kind: .part, partID: "extra")]
        let view = ViewDefinition(id: "route", title: "行程记录", kind: .knowledge, rendererID: "reading.composition", composition: layout)
        initial.views.append(view)
        let question = "把「站点」改名为「考察站点」，把「站点」移到「地点对照」所在的行紧接其后面，再把「行程」改名为「沿途记录」。只保存。"
        let edit = try XCTUnwrap(ReadingExplicitCardEdit(question: question, view: view, types: []))
        var renamed = view
        renamed.composition?.parts[0].title = "考察站点"
        var partial = initial; partial.views[partial.views.count - 1] = renamed
        let stored = partial
        let access = ReadingProposalToolAccess(proposalTools: [], prepare: { _, _ in Data() }, currentProject: { stored })
        var session = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: initial), history: [], loader: nil,
            providedDocuments: [:], project: initial, proposalAccess: access)
        let receipt: [String: Any] = ["ok": true, "status": "success", "viewID": view.id,
            "opened": false, "openStatus": "not_requested", "layoutSaved": true, "layoutRevision": try ReadingComponentLayout.revision(renamed)]
        try session.recordHostReceipt(try session.json(receipt), tool: "component_show")
        let outcome = try await session.observedCardEdit(edit, permitLocalClose: true, question: question)
        let status = try XCTUnwrap(outcome)
        XCTAssertEqual(status.items.map(\.id), ["title:list", "position:list", "title:links"])
        XCTAssertEqual(status.items.map(\.saved), [true, false, false])
        let pending = try XCTUnwrap(status.continuation)
        var serialized = ChatMessage(role: "assistant", content: pending.partialAnswer)
        serialized.pendingLayoutContinuation = pending
        let message = try JSONEncoder().encode(serialized)
        let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: message) as? [String: Any])
        XCTAssertNotNil(fields["layoutContinuation"])
        XCTAssertNil(fields["pendingLayoutContinuation"])
        XCTAssertEqual(try JSONDecoder().decode(ChatMessage.self, from: message).pendingLayoutContinuation, pending)
        let savedComposition = try XCTUnwrap(renamed.composition)
        XCTAssertEqual(pending.targetPartID(for: "position:list", in: savedComposition), "list")
        XCTAssertEqual(pending.targetPartID(for: "title:links", in: savedComposition), "links")
        XCTAssertNil(pending.targetPartID(for: "title:list", in: savedComposition))
        var replaced = savedComposition
        replaced.parts[0].primitive = .table
        XCTAssertNil(pending.targetPartID(for: "position:list", in: replaced))

        var manual = renamed
        manual.composition?.parts[3].title = "读者的新资料"
        manual.composition?.layout[5].fraction = 0.7
        let rechecked = try pending.plan(on: manual, in: initial)
        XCTAssertEqual(rechecked.revision, try ReadingComponentLayout.revision(manual))
        XCTAssertNotEqual(rechecked.revision, pending.revision)
        var arguments = try rechecked.arguments(preserveNodeIdentity: false)
        var submitted = try XCTUnwrap(arguments["compositionEdits"] as? [String: Any])
        var rows = try XCTUnwrap(submitted["partEdits"] as? [[String: String]])
        XCTAssertEqual(rows, [["partID": "list", "afterPartID": "anchor"], ["partID": "links", "title": "沿途记录"]])
        rows.reverse()
        submitted["partEdits"] = rows
        arguments["compositionEdits"] = submitted
        func wire(_ value: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }
        let admitted = try rechecked.submission(wire(arguments))
        let final = try admitted.applying(to: XCTUnwrap(manual.composition))
        XCTAssertEqual(final.layout[2].children, ["first", "l.anchor", "l.list", "l.extra"])
        XCTAssertEqual(final.parts.map(\.title), ["考察站点", "沿途记录", "地点对照", "读者的新资料"])
        XCTAssertEqual(final.layout.first { $0.id == "l.extra" }?.fraction, 0.7)
        XCTAssertThrowsError(try pending.submission(wire(arguments)))
        manual.composition?.parts[2].title = "读者重新命名参照卡"
        let anchoredConflict = try pending.plan(on: manual, in: initial)
        XCTAssertEqual(anchoredConflict.items[1].conflict, "参照卡片已改名，换位前需要确认。")
        XCTAssertTrue(try anchoredConflict.modelState().contains(#""partEdits":[{"partID":"links","title":"沿途记录"}]"#))
        XCTAssertFalse(try anchoredConflict.modelState().contains(#""afterPartID""#))
        let beforeMove = try XCTUnwrap(anchoredConflict.conflictComparison(for: "position:list", in: manual, types: []))
        XCTAssertEqual(beforeMove.heading, "「考察站点」的位置待确认")
        XCTAssertEqual(beforeMove.current, "页签组 · 第 1 个页签\n在「行程」之前")
        XCTAssertEqual(beforeMove.requested, "「站点」移到「地点对照」所在行，排在「地点对照」之后")
        var changedAgain = manual
        changedAgain.composition?.layout[3].children.reverse()
        let afterMove = try XCTUnwrap(anchoredConflict.conflictComparison(for: "position:list", in: changedAgain, types: []))
        XCTAssertEqual(afterMove.current, "页签组 · 第 2 个页签\n在「行程」之后")
        XCTAssertEqual(afterMove.requested, beforeMove.requested)
        changedAgain.composition?.parts.removeAll { $0.id == "list" }
        let removed = anchoredConflict.conflictComparison(for: "position:list", in: changedAgain, types: [])
        XCTAssertEqual(removed?.current, "原卡片已移除或更换")
        XCTAssertEqual(removed?.requested, beforeMove.requested)
        XCTAssertEqual(anchoredConflict.conflictComparison(for: "position:list", in: nil, types: [])?.current, "工作台当前不可用")
        manual = renamed
        manual.composition?.parts[0].title = "读者不同的新名字"
        let modifiedSavedName = try pending.plan(on: manual, in: initial)
        XCTAssertFalse(modifiedSavedName.items.first?.saved ?? true)
        XCTAssertNotNil(modifiedSavedName.items.first?.conflict)
        XCTAssertNotNil(modifiedSavedName.items[1].conflict)
        XCTAssertNil(modifiedSavedName.items[2].conflict)
        let rename = try XCTUnwrap(modifiedSavedName.conflictComparison(for: "title:list", in: manual, types: []))
        XCTAssertEqual(rename.current, "读者不同的新名字")
        XCTAssertEqual(rename.requested, "考察站点")
        XCTAssertNil(modifiedSavedName.conflictComparison(for: "title:links", in: manual, types: []))
        manual.composition = edit.expected
        let satisfied = try pending.plan(on: manual, in: initial)
        XCTAssertTrue(satisfied.items.allSatisfy(\.saved))
        let done = try XCTUnwrap(try satisfied.arguments()["compositionEdits"] as? [String: Any])
        XCTAssertTrue(done.isEmpty)
    }

    func testLayoutContinuationPausesDependentMovesAndCanKeepAnIndependentMove() throws {
        let ids = ["one", "two", "three", "four", "five", "six"]
        let titles = ["第一章", "第二章", "第三章", "第四章", "第五章", "第六章"]
        let parts = zip(ids, titles).map { CompositionPart(id: $0.0, primitive: .objectList, sourceID: "entries", title: $0.1) }
        var nodes = ids.map { CompositionLayoutNode(id: "node." + $0, kind: .part, partID: $0) }
        nodes.append(.init(id: "root", kind: .row, children: nodes.map(\.id)))
        let layout = CompositionDefinition(sources: [.init(id: "entries", collection: .objects)], parts: parts, layout: nodes, rootID: "root")
        let view = ViewDefinition(id: "chapters", title: "章节", kind: .knowledge, rendererID: "reading.composition", composition: layout)
        let question = "把「第一章」改名为「序章」，把「第一章」放到「第三章」之后，把「第四章」放到「第一章」之后，把「第五章」放到「第二章」之前。只保存。"
        let edit = try XCTUnwrap(ReadingExplicitCardEdit(question: question, view: view, types: []))
        var saved = layout; saved.parts[0].title = "序章"
        let remaining = try XCTUnwrap(edit.remainingEdit(in: saved))
        var live = view; live.composition = saved
        let checkpoint = try ReadingLayoutContinuation(viewID: view.id, revision: ReadingComponentLayout.revision(live),
            question: question, items: edit.items(in: saved), remaining: remaining, observed: saved,
            requested: edit.requested, viewTitle: view.title, confirmation: edit.confirmedAnswer)
        func applied(_ plan: ReadingLayoutContinuation, to view: ViewDefinition) throws -> CompositionDefinition {
            let raw = try JSONSerialization.data(withJSONObject: plan.arguments())
            return try plan.submission(String(decoding: raw, as: UTF8.self)).applying(to: XCTUnwrap(view.composition))
        }
        let complete = try checkpoint.plan(on: live, in: book())
        XCTAssertTrue(complete.items.allSatisfy { $0.conflict == nil })
        XCTAssertEqual(try applied(complete, to: live).layout.last?.children,
                       ["node.five", "node.two", "node.three", "node.one", "node.four", "node.six"])

        live.composition?.parts[2].title = "读者重新命名第三章"
        let collision = try checkpoint.plan(on: live, in: book())
        let problems = try XCTUnwrap(collision.items.first { $0.id == "position:one" }).conflict
        XCTAssertEqual(problems, "参照卡片已改名，换位前需要确认。")
        XCTAssertNotNil(collision.items.first { $0.id == "position:four" }?.conflict)
        XCTAssertNil(collision.items.first { $0.id == "position:five" }?.conflict)
        XCTAssertEqual(try applied(collision, to: live).layout.last?.children,
                       ["node.one", "node.five", "node.two", "node.three", "node.four", "node.six"])
        let notSubmitted = try checkpoint.plan(on: live, in: book(), permitted: ["position:one", "position:four"])
        XCTAssertTrue(try notSubmitted.modelState().contains(#""compositionEdits":{}"#))
        XCTAssertNil(notSubmitted.items.first { $0.id == "position:five" }?.conflict)
    }

    func testSavedManifestDistinguishesGraphBindingsFromAListWithoutClaimingVisibility() throws {
        let manifest = try ReadingComponentManifest.summary(definition(graph: true))
        XCTAssertEqual(manifest["basis"] as? String, "saved_view_definition")
        XCTAssertEqual(manifest["primitiveCounts"] as? [String: Int], ["object.list": 1, "relation.graph": 1])
        let rows = try XCTUnwrap(manifest["parts"] as? [[String: Any]])
        XCTAssertEqual((rows.last?["data"] as? [String: String])?["collection"], "participations")
        XCTAssertNil(manifest["visible"])
        XCTAssertNil(manifest["evidence"])
    }
    func testDefaultManifestTitlesDistinguishActualCollectionsAndRelations() throws {
        let sources = [CompositionDataSource(id: "all", collection: .events),
            .init(id: "related", collection: .events, relation: .events),
            .init(id: "people", collection: .objects, relation: .participants),
            .init(id: "notes", collection: .documents)]
        let parts = [CompositionPart(id: "all", primitive: .objectList, sourceID: "all"),
            .init(id: "related", primitive: .objectList, sourceID: "related"),
            .init(id: "people", primitive: .objectList, sourceID: "people"),
            .init(id: "notes", primitive: .markdown, sourceID: "notes"),
            .init(id: "original", primitive: .sourceExcerpt, sourceID: "all")]
        let declaration = CompositionDefinition(sources: sources, parts: parts, layout: [], rootID: "unused")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(declaration)
        let rows = try XCTUnwrap(ReadingComponentManifest.summary(declaration)["parts"] as? [[String: Any]])
        let labels = Dictionary(rows.map { ($0["id"] as! String, $0["title"] as! String) }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(labels["all"], "事件清单")
        XCTAssertEqual(labels["related"], "相关事件")
        XCTAssertEqual(labels["people"], "参与者")
        XCTAssertEqual(labels["notes"], "笔记")
        XCTAssertEqual(labels["original"], "原文依据")
        XCTAssertEqual(try encoder.encode(declaration), before)
    }
    func testExplicitAndTypeBasedLabelsAreSharedWithoutRenamingSavedParts() throws {
        var declaration = definition()
        declaration.sources[0].typeIDs = ["stratum"]
        let types = [EntityType(id: "stratum", name: "岩层"), .init(id: "private", name: "不应作为标题的类型")]
        let part = declaration.parts[0]
        XCTAssertEqual(CompositionLabels.title(for: part, in: declaration, types: types), "岩层")
        let manifest = try ReadingComponentManifest.summary(declaration, types: types)
        XCTAssertEqual((manifest["parts"] as? [[String: Any]])?.first?["title"] as? String, "岩层")
        XCTAssertFalse(String(describing: manifest).contains("不应作为标题的类型"))
        XCTAssertEqual(CompositionLabels.title(for: part, in: declaration), "书中要素")
        declaration.parts[0].title = "  自选层位 \n"
        XCTAssertEqual(CompositionLabels.title(for: declaration.parts[0], in: declaration, types: types), "自选层位")
        XCTAssertEqual(declaration.parts[0].title, "  自选层位 \n")
        declaration.parts[0].title = " \n"
        XCTAssertEqual(CompositionLabels.title(for: declaration.parts[0], in: declaration, types: types), "岩层")
        declaration.parts[0].primitive = .table
        XCTAssertEqual(CompositionLabels.title(for: declaration.parts[0], in: declaration, types: types), "岩层对照")
    }
    func testLargeManifestRetainsFullPrimitiveCountsWhenDetailsAreOmitted() throws {
        var value = definition()
        for index in 0..<23 { value.parts.append(.init(id: "extra-\(index)", primitive: index == 22 ? .relations : .objectList, sourceID: "people", title: String(repeating: "很长的元件标题", count: 30), selectionGroup: String(repeating: "s", count: 80), timeGroup: String(repeating: "t", count: 80))) }
        let manifest = try ReadingComponentManifest.summary(value)
        XCTAssertLessThanOrEqual(try JSONSerialization.data(withJSONObject: manifest).count, 4_000)
        XCTAssertEqual(manifest["partCount"] as? Int, 24)
        XCTAssertEqual((manifest["primitiveCounts"] as? [String: Int])?["relation.graph"], 1)
        XCTAssertEqual(manifest["partial"] as? Bool, true)
    }
    func testBoundContentDistinguishesLocationRoutesFromPersonEventParticipation() throws {
        var value = book()
        value.types += [.init(id: "actor", name: "实验人员"), .init(id: "site", name: "实验场所")]
        let proof = [Evidence(unitID: "u", quote: value.units[0].text)]
        value.entities = [.init(id: "a", typeID: "actor", name: "阿岚", evidence: proof),
                          .init(id: "p", typeID: "site", name: "东区", evidence: proof),
                          .init(id: "q", typeID: "site", name: "西区", evidence: proof)]
        value.events = [.init(id: "trial", name: "实验", participantIDs: ["a"], evidence: proof)]
        value.relations = [.init(id: "move", fromID: "p", toID: "q", label: "搬运", evidence: proof)]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u"))
        func content(_ collection: CompositionCollection) throws -> [String: Any] {
            let declaration = CompositionDefinition(sources: [.init(id: "s", collection: collection)],
                parts: [.init(id: "g", primitive: .relations, sourceID: "s", title: "人员与实验")],
                layout: [.init(id: "l", kind: .part, partID: "g")], rootID: "l")
            return try ReadingComponentManifest.boundContent(declaration, project: value, snapshot: snapshot)
        }
        let wrong = try content(.relations), right = try content(.participations)
        let wrongPart = try XCTUnwrap((wrong["parts"] as? [[String: Any]])?.first)
        let rightPart = try XCTUnwrap((right["parts"] as? [[String: Any]])?.first)
        XCTAssertEqual(wrongPart["kindCounts"] as? [String: Int], ["entity": 2])
        XCTAssertEqual((wrongPart["types"] as? [[String: Any]])?.first?["typeName"] as? String, "实验场所")
        XCTAssertEqual(rightPart["kindCounts"] as? [String: Int], ["entity": 1, "event": 1])
        XCTAssertEqual(rightPart["edgeCount"] as? Int, 1)
        XCTAssertEqual(right["basis"] as? String, "scoped_available_projection")
        XCTAssertEqual(right["uiSelectionAndTimeFiltersApplied"] as? Bool, false)
        XCTAssertNil(right["visible"]); XCTAssertFalse(String(describing: right).contains("搬运"))
    }
    func testBoundContentBudgetMarksOmissionsWithoutCopyingSourceText() throws {
        var value = book()
        value.types = [.init(id: "person", name: "人物")]
        value.entities = [.init(id: "candidate", typeID: "person", name: "阿岚", evidence: [.init(unitID: "u", quote: value.units[0].text)])]
        let source = CompositionDataSource(id: "objects", collection: .objects)
        let parts = (0..<24).map { CompositionPart(id: "p\($0)", primitive: .objectList, sourceID: source.id) }
        var nodes = parts.map { CompositionLayoutNode(id: "l." + $0.id, kind: .part, partID: $0.id) }
        for group in 0..<3 {
            nodes.append(.init(id: "row\(group)", kind: .row, children: Array(parts[(group*8)..<(group*8+8)]).map { "l." + $0.id }))
        }
        nodes.append(.init(id: "root", kind: .column, children: ["row0", "row1", "row2"]))
        let definition = CompositionDefinition(sources: [source], parts: parts, layout: nodes, rootID: "root")
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u"))
        let content = try ReadingComponentManifest.boundContent(definition, project: value, snapshot: snapshot)
        let encoded = try JSONSerialization.data(withJSONObject: content)
        XCTAssertLessThanOrEqual(encoded.count, 6_000)
        XCTAssertEqual(content["partCount"] as? Int, 24)
        XCTAssertEqual(content["partial"] as? Bool, true)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(value.units[0].text))
    }

    func testBoundContentNeverUsesOutOfRangeTypesAndMarksDependentEmptiness() throws {
        var value = book()
        value.units.append(.init(id: "later", order: 1, chapter: "后文", text: "后文人物。"))
        value.types.append(.init(id: "hidden-kind", name: "不应泄露的类型"))
        value.entities = [.init(id: "hidden", typeID: "hidden-kind", name: "后文人物", evidence: [.init(unitID: "later", quote: "后文人物。")])]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u"))
        let declaration = CompositionDefinition(sources: [.init(id: "s", collection: .objects, scope: .book, relation: .selected)],
            parts: [.init(id: "d", primitive: .objectDetail, sourceID: "s")], layout: [.init(id: "l", kind: .part, partID: "d")], rootID: "l")
        let result = try ReadingComponentManifest.boundContent(declaration, project: value, snapshot: snapshot)
        let row = try XCTUnwrap((result["parts"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["selectionDependent"] as? Bool, true); XCTAssertEqual(row["availableItems"] as? Int, 0)
        XCTAssertFalse(String(describing: result).contains("不应泄露")); XCTAssertFalse(String(describing: result).contains("后文人物"))
    }
    func testManifestKeepsConditionalPanelsAndBoundsLegacyBindingWarnings() throws {
        var value = definition(graph: true)
        value.layout = [.init(id: "list-layout", kind: .part, partID: "list"), .init(id: "graph-layout", kind: .part, partID: "links"),
            .init(id: "tabs", kind: .tabs, children: ["graph-layout"]),
            .init(id: "context", kind: .column, children: ["tabs"], presentation: .contextual),
            .init(id: "root", kind: .overlay, children: ["list-layout", "context"])]
        let manifest = try ReadingComponentManifest.summary(value)
        let row = try XCTUnwrap((manifest["parts"] as? [[String: Any]])?.last)
        XCTAssertEqual(row["presentation"] as? String, "contextual"); XCTAssertEqual(row["tabConditional"] as? Bool, true)
        value.sources = (0..<12).map { .init(id: "wrong-" + String($0), collection: .events, relation: .participants) }
        let bounded = try ReadingComponentManifest.summary(value)
        XCTAssertLessThanOrEqual(try JSONSerialization.data(withJSONObject: bounded).count, 4_000)
        XCTAssertEqual(bounded["bindingWarningCount"] as? Int, 12)
        XCTAssertEqual(bounded["bindingWarningsPartial"] as? Bool, true)
    }
    func testCompletionUsesFreshLayoutAndNeverKeepsAnInvalidOrFailedObservation() async throws {
        let value = book(), definition = definition()
        let receipt = try shown(definition, view: "active")
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u"))
        let layout = ReadingPresentationLayout(parts: [.init(partID: "list", primitive: .objectList, placement: .trailing)])
        let fresh = ReadingWorkspaceSnapshot(bookID: value.id, sourceHash: value.sourceHash, rendererID: "active", observationStatus: .ready, presentation: layout)
        actor Observation {
            let fresh: ReadingWorkspaceSnapshot
            var mode = 0
            init(_ fresh: ReadingWorkspaceSnapshot) { self.fresh = fresh }
            func set(_ mode: Int) { self.mode = mode }
            func read() throws -> ReadingWorkspaceSnapshot {
                if mode == 1 { throw ReadingError.invalid("unavailable") }
                if mode == 3 { throw CancellationError() }
                var value = fresh
                if mode == 2 { value.bookID = "other-book" }
                return value
            }
        }
        let observation = Observation(fresh)
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt }, readWorkspace: { try await observation.read() })
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value, hostTools: host)
        _ = try await query.execute(name: "component_show", arguments: ["viewID": "active", "confirmationOnly": false], maximumBytes: 16_000)
        query.workspace = .init(bookID: value.id, sourceHash: value.sourceHash, rendererID: "stale")
        let currentFacts = try await query.taskCompletionFacts()
        let facts = try XCTUnwrap(currentFacts)
        XCTAssertTrue(facts.contains("currentLayout") && facts.contains("trailing")); XCTAssertFalse(facts.contains("stale"))
        XCTAssertTrue(query.sourceExcerpts.isEmpty)
        await observation.set(1)
        let failedFacts = try await query.taskCompletionFacts()
        let failed = try XCTUnwrap(failedFacts)
        XCTAssertFalse(failed.contains("currentLayout")); XCTAssertNil(query.workspace)
        query.workspace = fresh
        await observation.set(2)
        let invalidFacts = try await query.taskCompletionFacts()
        let rejected = try XCTUnwrap(invalidFacts)
        XCTAssertFalse(rejected.contains("currentLayout")); XCTAssertNil(query.workspace)
        await observation.set(3)
        do { _ = try await query.taskCompletionFacts(); XCTFail("cancellation") } catch is CancellationError {} catch { XCTFail("wrong error") }
    }
    func testCompletionRetainsCreationInThisTaskAfterAdjustingThatSameView() async throws {
        let value = book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u"))
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value)
        func receipt(_ id: String, created: Bool, opened: Bool = true) throws -> String {
            try query.json(["ok": true, "viewID": id, "created": created, "opened": opened,
                "confirmationOnly": false, "compositionParts": try ReadingComponentManifest.summary(definition())])
        }
        try query.recordHostReceipt(receipt("new", created: true), tool: "component_show")
        try query.recordHostReceipt(receipt("new", created: false), tool: "component_show")
        let adjustedFacts = try await query.taskCompletionFacts()
        let adjusted = try XCTUnwrap(adjustedFacts)
        let row = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(adjusted.utf8)) as? [String: Any])?["lastOpenedView"] as? [String: Any])
        XCTAssertEqual(row["created"] as? Bool, false, "Last operation still means adjustment")
        XCTAssertEqual(row["createdDuringTask"] as? Bool, true)
        try query.recordHostReceipt(receipt("old", created: false), tool: "component_show")
        let currentOldFacts = try await query.taskCompletionFacts()
        let oldFacts = try XCTUnwrap(currentOldFacts)
        let old = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(oldFacts.utf8)) as? [String: Any])?["lastOpenedView"] as? [String: Any])
        XCTAssertEqual(old["createdDuringTask"] as? Bool, false, "Creation must match the opened view ID")
        var next = ReadingQuerySession(snapshot: snapshot, history: [.init(role: "assistant", content: "新建了new")], loader: nil, providedDocuments: [:], project: value)
        try next.recordHostReceipt(receipt("new", created: false), tool: "component_show")
        let currentNextFacts = try await next.taskCompletionFacts()
        let nextFacts = try XCTUnwrap(currentNextFacts)
        let nextRow = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(nextFacts.utf8)) as? [String: Any])?["lastOpenedView"] as? [String: Any])
        XCTAssertEqual(nextRow["createdDuringTask"] as? Bool, false, "A prior task or model claim is not a host receipt")
        try next.recordHostReceipt(receipt("failed", created: true, opened: false), tool: "component_show")
        try next.recordHostReceipt(receipt("failed", created: false), tool: "component_show")
        let failedFacts = try await next.taskCompletionFacts()
        let failedRow = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(try XCTUnwrap(failedFacts).utf8)) as? [String: Any])?["lastOpenedView"] as? [String: Any])
        XCTAssertEqual(failedRow["createdDuringTask"] as? Bool, false)
        try next.recordHostReceipt(receipt("directory", created: true), tool: "components_list")
        try next.recordHostReceipt(receipt("directory", created: false), tool: "component_show")
        let directoryFacts = try await next.taskCompletionFacts()
        let directoryRow = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(try XCTUnwrap(directoryFacts).utf8)) as? [String: Any])?["lastOpenedView"] as? [String: Any])
        XCTAssertEqual(directoryRow["createdDuringTask"] as? Bool, false)
    }

    func testIndependentCheckGetsActualScopeAndPanelNamesWithoutSourceText() async throws {
        let value = book()
        var declaration = definition()
        declaration.parts[0].title = "实验人员"
        let receipt = try shown(declaration, view: "active")
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u"))
        let fresh = ReadingWorkspaceSnapshot(bookID: value.id, sourceHash: value.sourceHash, rendererID: "active",
            visibleObjects: .init(rendererID: "active", objectIDs: []), sourceScopeTitle: "指定范围 · 第 7–9 页", observationStatus: .empty,
            presentation: .init(parts: [.init(partID: "list", primitive: .objectList, placement: .trailing)]))
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt }, readWorkspace: { fresh })
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value, hostTools: host)
        _ = try await query.execute(name: "component_show", arguments: ["viewID": "active", "confirmationOnly": false], maximumBytes: 16_000)
        let suppliedFacts = try await query.taskCompletionFacts()
        let text = try XCTUnwrap(suppliedFacts)
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(row["currentSourceScope"] as? String, "指定范围 · 第 7–9 页", "空数据显示状态也有真实查看范围，不能让模型误认为未切换")
        let view = try XCTUnwrap(row["lastOpenedView"] as? [String: Any])
        let layout = try XCTUnwrap(view["currentLayout"] as? [String: Any])
        let panels = try XCTUnwrap(layout["parts"] as? [[String: Any]])
        XCTAssertEqual(panels.first?["title"] as? String, "实验人员", "核查不必跨多个表按内部ID猜卡片名")
        XCTAssertFalse(text.contains(value.units[0].text))
        XCTAssertTrue(query.sourceExcerpts.isEmpty)
    }

    func testIndependentCheckDoesNotBorrowScopeFromAnotherRendererOrPendingView() async throws {
        let value = book(), declaration = definition(), receipt = try shown(declaration, view: "active")
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u"))
        for status in [ReadingWorkspaceObservationStatus.pending, .ready] {
            let fresh = ReadingWorkspaceSnapshot(bookID: value.id, sourceHash: value.sourceHash,
                rendererID: status == .ready ? "another" : "active", sourceScopeTitle: "不应被当作当前已确认范围", observationStatus: status)
            let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt }, readWorkspace: { fresh })
            var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value, hostTools: host)
            _ = try await query.execute(name: "component_show", arguments: ["viewID": "active", "confirmationOnly": false], maximumBytes: 16_000)
            let suppliedFacts = try await query.taskCompletionFacts()
            let text = try XCTUnwrap(suppliedFacts)
            let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            XCTAssertNil(row["currentSourceScope"], "旧视图、其他视图或尚未观察的范围不能冒充当前显示范围")
        }
    }

    func testNamedPanelLayoutKeepsPositionsAndOnlyUsesAdmittedNames() throws {
        let original: [String: Any] = ["partial": true, "parts": [
            ["partID": "a", "placement": "trailing"], ["partID": "not-admitted", "title": "不能借用的名字"],
            ["partID": "map-details-map", "mapDetails": "area", "primitive": "object.detail"]]]
        let manifest: [String: Any] = ["parts": [["id": "a", "title": String(repeating: "图", count: 100)]]]
        let joined = ReadingTaskCompletionReview.namedLayout(original, manifest: manifest)
        let rows = try XCTUnwrap(joined["parts"] as? [[String: Any]])
        XCTAssertEqual(rows[0]["placement"] as? String, "trailing")
        XCTAssertEqual((rows[0]["title"] as? String)?.count, 80)
        XCTAssertNil(rows[1]["title"])
        XCTAssertEqual(rows[2]["title"] as? String, "范围和出处")
        XCTAssertEqual(joined["partial"] as? Bool, true)
        XCTAssertNil((original["parts"] as? [[String: Any]])?[0]["title"])
    }

    func testLayoutEditAuditUsesSavedSettingsForUnchangedCards() async throws {
        let value = book(), renderer = "active"
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u"))
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value)
        let before: [[String: Any]] = [["id": "time", "fraction": 0.9, "preferredHeight": 190], ["id": "proof", "preferredHeight": 240]]
        let after: [[String: Any]] = [["id": "time", "fraction": 0.5, "preferredHeight": 280], before[1]]
        try query.recordHostReceipt(try query.json(["viewID": renderer, "composition": ["layout": before]]), tool: "components_list")
        let opening: [String: Any] = ["partial": false, "parts": [["partID": "proof", "placement": "topTrailing",
            "panelWidthFraction": 0.28, "panelHeightFraction": 0.28]]]
        try query.recordHostReceipt(try query.json(["viewID": renderer, "ok": true, "opened": true, "layoutAdjusted": true,
            "layout": after, "compositionParts": ReadingComponentManifest.summary(definition()),
            "actualView": ["displayContext": ["layout": opening]]]), tool: "component_show")
        let facts = try await query.taskCompletionFacts()
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(facts).utf8)) as? [String: Any])
        let view = try XCTUnwrap(result["lastOpenedView"] as? [String: Any])
        let layout = try XCTUnwrap(view["observedLayoutAtOpening"] as? [String: Any])
        let rows = try XCTUnwrap(layout["parts"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["placement"] as? String, "topTrailing")
        XCTAssertNil(rows.first?["panelHeightFraction"])
        XCTAssertNil(rows.first?["panelWidthFraction"])
        let comparison = try XCTUnwrap(view["savedLayoutComparison"] as? [String: Any])
        XCTAssertEqual(comparison["unchangedNodeIDs"] as? [String], ["proof"])
        let modified = try XCTUnwrap(comparison["currentChangedNodes"] as? [[String: Any]])
        XCTAssertEqual(modified.compactMap { $0["id"] as? String }, ["time"])
        XCTAssertEqual(modified.first?["preferredHeight"] as? Int, 280)
    }

    func testCompactLayoutChangeRequiresPersistedRevisionAndShowsFilteredResults() async throws {
        var initial = book()
        let evidence = [Evidence(unitID: "u", quote: initial.units[0].text)]
        initial.events = ["湿地样方", "干地样方", "边缘记录"].enumerated().map {
            .init(id: "observation-\($0.offset)", name: $0.element, evidence: evidence)
        }
        var before = definition()
        before.parts[0].title = "参与者"
        let view = ViewDefinition(id: "observations", title: "观察记录", kind: .knowledge,
                                  rendererID: "reading.composition", composition: before)
        initial.views.append(view)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: initial)
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() },
            initialWorkbenchContents: .init(bookID: initial.id, sourceHash: initial.sourceHash, rendererID: view.id, parts: []))
        var after = before
        after.sources.append(.init(id: "outcomes", collection: .events,
                                   filters: [.init(field: "name", operation: .contains, value: "样方")]))
        after.parts.append(.init(id: "results", primitive: .table, sourceID: "outcomes", title: "观测结果",
                                 columns: [.init(field: "name", title: "现象")]))
        after.layout[1].children.append("result-frame")
        after.layout.append(.init(id: "result-frame", kind: .part, partID: "results"))
        var saved = initial
        saved.views[saved.views.count - 1].composition = after
        let committed = saved
        let proposals = ReadingProposalToolAccess(proposalTools: [], prepare: { _, _ in Data() }, currentProject: { committed })
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:],
                                        project: initial, hostTools: host, proposalAccess: proposals)
        var opening: [String: Any] = ["viewID": view.id, "opened": true, "layoutAdjusted": true,
            "compositionParts": try ReadingComponentManifest.summary(after),
            "layoutRevision": try ReadingComponentLayout.revision(try XCTUnwrap(saved.views.last)),
            "boundContent": try ReadingComponentManifest.boundContent(after, project: saved, snapshot: snapshot)]
        try query.recordHostReceipt(try query.json(opening), tool: "component_show")
        let actualFacts = try await query.taskCompletionFacts(focused: true)
        let compact = try await query.verifiedLayoutChange(try XCTUnwrap(actualFacts))
        let proof = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(compact).utf8)) as? [String: Any])
        XCTAssertEqual(proof["existingPartsAndHierarchyPreserved"] as? [String], ["参与者"])
        let result = try XCTUnwrap((proof["addedSelectableLists"] as? [[String: Any]])?.first)
        XCTAssertEqual(result["selectionLinkedWith"] as? [String], ["参与者"])
        XCTAssertEqual(result["availableItems"] as? Int, 2)
        XCTAssertEqual(result["columns"] as? [String], ["现象"])
        XCTAssertEqual(Set(result["filteredItems"] as? [String] ?? []), ["湿地样方", "干地样方"])
        XCTAssertEqual(result["filteredItemsPartial"] as? Bool, false)
        XCTAssertEqual(proof["currentlyObservedAddedPanels"] as? [String], [])
        XCTAssertNil(proof["currentAddedPanelPlacements"])

        query.workspace = .init(bookID: initial.id, sourceHash: initial.sourceHash, rendererID: view.id, observationStatus: .ready,
            presentation: .init(parts: [.init(partID: "results", primitive: .table, placement: .topTrailing)]))
        let observedFacts = try await query.taskCompletionFacts(focused: true)
        let displayed = try await query.verifiedLayoutChange(try XCTUnwrap(observedFacts))
        let shown = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(displayed).utf8)) as? [String: Any])
        let placements = try XCTUnwrap(shown["currentAddedPanelPlacements"] as? [[String: Any]])
        XCTAssertEqual(placements.count, 1)
        XCTAssertEqual(placements.first?["title"] as? String, "观测结果")
        XCTAssertEqual(placements.first?["placement"] as? String, "topTrailing")

        opening["layoutRevision"] = "stale"
        try query.recordHostReceipt(try query.json(opening), tool: "component_show")
        let staleFacts = try await query.taskCompletionFacts(focused: true)
        let stale = try await query.verifiedLayoutChange(try XCTUnwrap(staleFacts))
        XCTAssertNil(stale)

        var other = committed
        other.views[other.views.count - 1].composition?.layout[0].fraction = 0.5
        let moved = other
        let changedProposals = ReadingProposalToolAccess(proposalTools: [], prepare: { _, _ in Data() }, currentProject: { moved })
        var changed = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:],
                                           project: initial, hostTools: host, proposalAccess: changedProposals)
        opening["layoutRevision"] = try ReadingComponentLayout.revision(try XCTUnwrap(moved.views.last))
        try changed.recordHostReceipt(try changed.json(opening), tool: "component_show")
        let changedFacts = try await changed.taskCompletionFacts(focused: true)
        let relaid = try await changed.verifiedLayoutChange(try XCTUnwrap(changedFacts))
        let movedProof = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(relaid).utf8)) as? [String: Any])
        let change = try XCTUnwrap((movedProof["savedLayoutChanges"] as? [[String: Any]])?.first)
        XCTAssertEqual(change["panels"] as? [String], ["参与者"])
        XCTAssertEqual(((change["fields"] as? [String: [String: Any]])?["fraction"]?["after"]) as? Double, 0.5)

        other.views[other.views.count - 1].composition?.layout[1].kind = .column
        let changedTree = other
        let structuralProposals = ReadingProposalToolAccess(proposalTools: [], prepare: { _, _ in Data() }, currentProject: { changedTree })
        var structural = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:],
                                             project: initial, hostTools: host, proposalAccess: structuralProposals)
        opening["layoutRevision"] = try ReadingComponentLayout.revision(try XCTUnwrap(changedTree.views.last))
        try structural.recordHostReceipt(try structural.json(opening), tool: "component_show")
        let structuralFacts = try await structural.taskCompletionFacts(focused: true)
        let compactAfterStructureChange = try await structural.verifiedLayoutChange(try XCTUnwrap(structuralFacts))
        XCTAssertNil(compactAfterStructureChange)
    }

    func testIndependentCheckRequiresAnIdentifiedOpenedView() async throws {
        let value = book()
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u"))
        for id in [NSNull() as Any, ""] {
            let receipt: [String: Any] = ["tool": "component_show", "opened": true, "viewID": id,
                "compositionParts": try ReadingComponentManifest.summary(definition())]
            var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value)
            query.hostReceipts = [String(decoding: try JSONSerialization.data(withJSONObject: receipt), as: UTF8.self)]
            query.workspace = .init(bookID: value.id, sourceHash: value.sourceHash,
                sourceScopeTitle: "无视图身份不能声称这是当前范围", observationStatus: .ready)
            let facts = try await query.taskCompletionFacts()
            XCTAssertNil(facts, "两个缺失的视图ID不能因nil相等而借用当前范围")
        }
    }
    func testCompletionFeedbackKeepsToolsAvailableForAnUnplannedNewComposition() async throws {
        let old = definition(), upgraded = definition(graph: true), book = book()
        actor Host {
            var shown = [String]()
            func record(_ view: String) { shown.append(view) }
        }
        let host = Host()
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, data in
            let request = try ReadingComponentRequest.decode(data)
            let view = request.viewID ?? "new-combination"
            await host.record(view)
            return try self.shown(request.resolvedComposition ?? old, view: view)
        })
        var requests = 0
        let answer = try await ReadingAnswerEngine.run(question: "用可交互的图梳理人员与实验，并保留名单，不重新分析。", project: book,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u"), scope: .page,
            history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil, operationLimit: 128_000, remainingRequests: 10,
            hostTools: access, preferences: .init(interaction: .functional, style: .mentor)) { messages, tools, _, finalOnly in
            requests += 1
            if requests == 1 { return try self.response("component_show", ["viewID": "old-list", "confirmationOnly": false]) }
            if requests == 2 { return self.text("已经全部完成。") }
            if requests == 3 {
                XCTAssertTrue(finalOnly)
                XCTAssertEqual(messages.count, 2, "Only task data and the separately labelled current draft are supplied")
                XCTAssertTrue(tools.isEmpty)
                XCTAssertTrue((messages.last?["content"] as? String)?.contains("待发送回答草稿") == true)
                XCTAssertTrue((messages.last?["content"] as? String)?.contains("已经全部完成") == true)
                return self.text(#"{"complete":false,"gaps":["已有名单但缺少人员与实验的图形关联。"]}"#)
            }
            if requests == 4 {
                XCTAssertFalse(finalOnly)
                XCTAssertTrue((messages.last?["content"] as? String)?.contains("任务收尾核对") == true)
                XCTAssertTrue(String(describing: tools).contains("component_show"))
                let data = try JSONEncoder().encode(ReadingComponentRequest(componentID: "reading.composition", composition: upgraded, confirmationOnly: false))
                return try self.response("component_show", try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]))
            }
            if requests == 6 {
                XCTAssertTrue(finalOnly)
                XCTAssertEqual(messages.count, 2)
                XCTAssertTrue((messages.last?["content"] as? String)?.contains("relation.graph") == true)
                return self.text(#"{"complete":true,"gaps":[]}"#)
            }
            return self.text("已加入人员参与图，名单也保留。")
        }
        XCTAssertEqual(requests, 6, "Verify the changed view once, and stop as soon as it passes")
        let opened = await host.shown
        XCTAssertEqual(opened, ["old-list", "new-combination"])
        XCTAssertTrue(answer.message.content.contains("已加入"))
        XCTAssertFalse(answer.message.content.contains("尚未确认"))
        XCTAssertEqual(book.units.count, 1)
    }
    func testReadingAndPureOpenDoNotPayForAnOrganizingReview() async throws {
        let value = book(), receipt = try shown(definition(), view: "opened", confirmation: true)
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt })
        var requests = 0
        _ = try await ReadingAnswerEngine.run(question: "仅打开已有名单。", project: value, settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000),
            documents: [:], context: .init(unitID: "u"), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 4, hostTools: access, preferences: .init(interaction: .functional)) { _, _, _, _ in
            requests += 1; return try self.response("component_show", ["componentID": "list", "confirmationOnly": true])
        }
        XCTAssertEqual(requests, 1)
    }
    func testCompressedClosingStillRunsIndependentCheckAndCanCreateDuringRepair() async throws {
        let value = book(), upgraded = definition(graph: true)
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, data in
            let request = try ReadingComponentRequest.decode(data)
            return try self.shown(request.resolvedComposition ?? self.definition(), view: request.viewID ?? "new-combination")
        })
        var requests = 0
        let oversizedOldContext = String(repeating: "旧工作过程的占位资料", count: 12_000)
        let result = try await ReadingAnswerEngine.run(question: "保留名单，补一个人员参与图并说明如何操作。", project: value,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "u"), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 10, hostTools: access,
            preferences: .init(interaction: .functional)) { messages, tools, _, finalOnly in
            requests += 1
            switch requests {
            case 1: return try self.response("component_show", ["viewID": "old-list", "confirmationOnly": false])
            case 2:
                let first = try self.response("capabilities_list", [:])
                return .init(message: .init(role: "assistant", content: nil, refusal: nil,
                    tool_calls: first.message.tool_calls, reasoning_content: oversizedOldContext), finishReason: "tool_calls", tokenCost: 20)
            case 3:
                XCTAssertTrue(finalOnly, "Oversized working context forces a bounded draft, even with task budget left")
                XCTAssertTrue(String(describing: messages).contains("本次任务准备收尾"))
                return self.text("名单已经打开，全部完成。")
            case 4:
                XCTAssertTrue(finalOnly); XCTAssertTrue(tools.isEmpty)
                XCTAssertEqual(messages.count, 2)
                XCTAssertFalse(String(describing: messages).contains("旧工作过程的占位资料"))
                return self.text(#"{"complete":false,"gaps":["还缺少人员参与图及操作指引。"]}"#)
            case 5:
                XCTAssertFalse(finalOnly)
                XCTAssertFalse(String(describing: messages).contains("本次任务准备收尾"))
                XCTAssertTrue(String(describing: tools).contains("component_show"))
                XCTAssertTrue(String(describing: tools).contains("components_list"))
                let data = try JSONEncoder().encode(ReadingComponentRequest(componentID: "reading.composition", composition: upgraded, confirmationOnly: false))
                return try self.response("component_show", try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]))
            case 6: return self.text("人员参与图已加入，点击图中对象查看详情。")
            default:
                XCTAssertEqual(requests, 7)
                XCTAssertTrue(finalOnly); XCTAssertTrue(tools.isEmpty)
                return self.text(#"{"complete":true,"gaps":[]}"#)
            }
        }
        XCTAssertEqual(requests, 7)
        XCTAssertEqual(result.diagnostics.completionReview?.status, .passed)
        XCTAssertEqual(result.diagnostics.completionReview?.reviewCount, 2)
        XCTAssertEqual(result.diagnostics.completionReview?.requestCount, 2)
        XCTAssertEqual(result.diagnostics.completionReview?.checkedAfterContextCompression, true)
        XCTAssertNil(result.diagnostics.completionReview?.skipReason)
        XCTAssertFalse(result.message.content.contains("尚未确认"))
        XCTAssertEqual(value.units[0].text, "阿岚与柏舟参与试验。")
    }
    func testExhaustedRequestBudgetRecordsSkippedCheckInsteadOfPassing() async throws {
        let value = book(), receipt = try shown(definition(), view: "opened")
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt })
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "打开名单并说明操作。", project: value,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u"), scope: .page,
            history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil, operationLimit: 128_000, remainingRequests: 2,
            hostTools: access, preferences: .init(interaction: .functional)) { _, _, _, _ in
            requests += 1
            return requests == 1 ? try self.response("component_show", ["componentID": "list", "confirmationOnly": false]) : self.text("名单已打开，点击条目查看。")
        }
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(result.diagnostics.completionReview?.status, .notRun)
        XCTAssertEqual(result.diagnostics.completionReview?.requestCount, 0)
        XCTAssertEqual(result.diagnostics.completionReview?.skipReason, .requestBudget)
        XCTAssertTrue(result.diagnostics.notices.contains { $0.contains("尚未独立核对") })
    }
    func testExhaustedTokenBudgetPreservesDraftAndRecordsUnperformedCheck() async throws {
        let value = book(), receipt = try shown(definition(), view: "opened")
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt })
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "打开名单并说明操作。", project: value,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u"), scope: .page,
            history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil, operationLimit: 128_000, remainingRequests: 8,
            hostTools: access, preferences: .init(interaction: .functional)) { _, _, limit, finalOnly in
            requests += 1
            if requests == 1 {
                let first = try self.response("component_show", ["componentID": "list", "confirmationOnly": false])
                return .init(message: first.message, finishReason: first.finishReason, tokenCost: limit - 1)
            }
            XCTAssertTrue(finalOnly)
            return self.text("名单已打开，点击条目查看。")
        }
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(result.diagnostics.completionReview?.status, .notRun)
        XCTAssertEqual(result.diagnostics.completionReview?.skipReason, .tokenBudget)
        XCTAssertEqual(result.message.content, "名单已打开，点击条目查看。")
    }
    func testParameterFeedbackGivesActualBoundsAndMissingTimeFields() throws {
        let value = book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u"))
        let query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value)
        for limit in [0, 30] {
            do { _ = try query.page([], ["limit": limit], 8000); XCTFail("Invalid limit") }
            catch { XCTAssertTrue(error.localizedDescription.contains("1至20")) }
        }
        let missing = try JSONSerialization.data(withJSONObject: ["at": ["narrativeOrder": 0, "narrativeDomain": "source-order"]])
        do { _ = try TemporalViewWindow(arguments: missing, availableAxes: ["narrative-domain:source-order"]); XCTFail("Missing range") }
        catch {
            XCTAssertTrue(error.localizedDescription.contains("from/to"))
            XCTAssertTrue(error.localizedDescription.contains("叙事刻度沿用软件返回的位置"))
        }
    }
    func testReviewFormatCannotDeclareAnIncompleteOrMalformedCheckPassed() throws {
        XCTAssertEqual(try ReadingTaskCompletionReview.gaps(#"{"complete":true,"gaps":[]}"#), [])
        XCTAssertEqual(try ReadingTaskCompletionReview.gaps(#"{"complete":false,"gaps":["缺少可交互的对照"]}"#), ["缺少可交互的对照"])
        for value in [#"{"complete":1,"gaps":[]}"#, #"{"complete":true,"gaps":["未实现"]}"#,
                      #"{"complete":false,"gaps":[]}"#, #"{"complete":true,"gaps":[],"hidden":"extra"}"#] {
            XCTAssertThrowsError(try ReadingTaskCompletionReview.gaps(value))
        }
    }
    func testIndependentContextKeepsReaderConstraintsButDropsOldModelClaims() throws {
        let messages = ReadingTaskCompletionReview.messages(question: "再加这个图", facts: "保存定义", history: [
            .init(role: "user", content: "保留地图和时间轴。"), .init(role: "assistant", content: "我已经完成所有关系图。")])
        let text = String(describing: messages)
        XCTAssertTrue(text.contains("保留地图和时间轴"))
        XCTAssertFalse(text.contains("我已经完成所有关系图"))
        XCTAssertEqual(messages.count, 2)
        XCTAssertTrue(text.contains("overlay"))
        XCTAssertTrue(text.contains("不要求重写事实"))
        let input = try XCTUnwrap(messages.last?["content"] as? String)
        let earlier = try XCTUnwrap(input.range(of: "保留地图和时间轴"))
        let current = try XCTUnwrap(input.range(of: "当前读者要求（本次验收标准，优先于历史）："))
        XCTAssertLessThan(earlier.lowerBound, current.lowerBound)
        XCTAssertTrue(input[current.upperBound...].hasPrefix("\n再加这个图\n"))
    }
    func testIndependentReviewSeparatesBoundedCurrentDraftFromHostFactsAndPriorClaims() throws {
        let draftMarker = "草稿载荷唯一标记"
        let text = String(repeating: draftMarker + "\"\n🌊", count: 4000) + "尾部草稿标记"
        let messages = ReadingTaskCompletionReview.messages(question: "给操作指引", facts: "宿主事实", history: [
            .init(role: "assistant", content: "旧执行者声称已完成，不应重放")], answerDraft: text)
        let system = try XCTUnwrap(messages.first?["content"] as? String)
        let input = try XCTUnwrap(messages.last?["content"] as? String)
        XCTAssertFalse(system.contains(draftMarker)); XCTAssertFalse(input.contains("旧执行者声称"))
        XCTAssertTrue(system.contains("不能用它证明")); XCTAssertTrue(input.contains("软件实际回执"))
        let marker = try XCTUnwrap(input.range(of: "待发送回答草稿（仅核对表达与操作指引，不是实际完成证据；partial为true时不把省略视为缺失）：\n"))
        let draft = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input[marker.upperBound...].utf8)) as? [String: Any])
        let prefix = try XCTUnwrap(draft["text"] as? String)
        XCTAssertLessThanOrEqual(prefix.utf8.count, 12_000); XCTAssertTrue(text.hasPrefix(prefix))
        XCTAssertEqual(draft["partial"] as? Bool, true); XCTAssertFalse(input.contains("尾部草稿标记"))
        let missing = ReadingTaskCompletionReview.messages(question: "给操作指引", facts: "宿主事实")
        XCTAssertTrue(String(describing: missing).contains("未提供待发送草稿，不能据此断言没有操作指引"))
    }
    func testAnInstructionOnlyRepairCanBeReviewedWithoutRebuildingTheView() async throws {
        let value = book(), receipt = try shown(definition(), view: "new")
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt })
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "打开名单并告诉我如何操作。", project: value,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u"), scope: .page,
            history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil, operationLimit: 128_000, remainingRequests: 8,
            hostTools: access, preferences: .init(interaction: .functional)) { messages, tools, _, finalOnly in
            requests += 1
            switch requests {
            case 1: return try self.response("component_show", ["componentID": "list", "confirmationOnly": false])
            case 2: return self.text("已打开。")
            case 3:
                XCTAssertTrue(finalOnly); XCTAssertTrue(tools.isEmpty)
                XCTAssertTrue((messages.last?["content"] as? String)?.contains("已打开。") == true)
                return self.text(#"{"complete":false,"gaps":["未说明名单怎样操作。"]}"#)
            case 4: return self.text("点击书中要素中的一项查看详情。")
            default:
                XCTAssertEqual(requests, 5); XCTAssertTrue(finalOnly); XCTAssertTrue(tools.isEmpty)
                XCTAssertTrue((messages.last?["content"] as? String)?.contains("点击书中要素中的一项查看详情。") == true)
                return self.text(#"{"complete":true,"gaps":[]}"#)
            }
        }
        XCTAssertEqual(requests, 5); XCTAssertFalse(result.message.content.contains("尚未确认"))
        XCTAssertEqual(result.message.content, "点击书中要素中的一项查看详情。")
    }

    func testVerifiedEditPublishesCorrectedInstructionsInItsFirstReviewWithoutReadingPages() async throws {
        var original = book()
        let before = ViewDefinition(id: "workbench", title: "观测工作台", kind: .knowledge,
                                    rendererID: "reading.composition", composition: definition(graph: true))
        original.views.append(before)
        var edited = before
        edited.composition?.layout[0].fraction = 0.65
        let current = edited
        var savedProject = original
        savedProject.views[savedProject.views.count - 1] = current
        let persisted = savedProject
        let composition = try XCTUnwrap(current.composition)
        var opening = try XCTUnwrap(JSONSerialization.jsonObject(with: shown(composition, view: before.id)) as? [String: Any])
        opening["layoutAdjusted"] = true
        opening["layoutRevision"] = try ReadingComponentLayout.revision(current)
        opening["componentTitle"] = current.title
        opening["boundContent"] = try ReadingComponentManifest.boundContent(composition, project: persisted,
            snapshot: .freeze(scope: .book, in: original))
        let receipt = try JSONSerialization.data(withJSONObject: opening)
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt },
            initialWorkbenchContents: .init(bookID: original.id, sourceHash: original.sourceHash, rendererID: before.id, parts: []))
        let proposals = ReadingProposalToolAccess(proposalTools: [], prepare: { _, _ in Data() }, currentProject: { persisted })
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "加宽原工作台的名单，再说明怎么选中条目。", project: original,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "u"), scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: [],
            loader: nil, operationLimit: 128_000, remainingRequests: 8, hostTools: access, proposalAccess: proposals,
            preferences: .init(interaction: .functional)) { messages, tools, _, finalOnly in
            requests += 1
            switch requests {
            case 1: return try self.response("component_show", ["componentID": "workbench", "confirmationOnly": false])
            case 2: return self.text("名单已加宽至 85%。")
            default:
                XCTAssertEqual(requests, 3); XCTAssertTrue(finalOnly); XCTAssertTrue(tools.isEmpty)
                let packet = String(describing: messages)
                XCTAssertTrue(packet.contains("savedLayoutChanges"))
                XCTAssertTrue(packet.contains("complete、gaps、answer"))
                XCTAssertTrue(packet.contains("目标已经可见时可保留原镜头"))
                XCTAssertFalse(packet.contains("阿岚与柏舟参与试验"))
                return self.text(#"{"complete":true,"gaps":[],"answer":"名单的保存宽度为 65%，点击一项即可选中。"}"#)
            }
        }
        XCTAssertEqual(requests, 3)
        XCTAssertEqual(result.diagnostics.completionReview?.requestCount, 1)
        XCTAssertEqual(result.diagnostics.completionReview?.status, .passed)
        XCTAssertEqual(result.message.content, "名单的保存宽度为 65%，点击一项即可选中。")
    }
    func testUnchangedViewCannotLoopOrSilentlyDiscardAnUnresolvedGap() async throws {
        let value = book(), receipt = try shown(definition(), view: "old")
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt })
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "做一个人员参与图。", project: value, settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000),
            documents: [:], context: .init(unitID: "u"), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 10, hostTools: access, preferences: .init(interaction: .functional)) { _, tools, _, _ in
            requests += 1
            if requests == 1 { return try self.response("component_show", ["componentID": "list", "confirmationOnly": false]) }
            if requests == 3 { XCTAssertTrue(tools.isEmpty); return self.text(#"{"complete":false,"gaps":["只有名单，尚无参与图。"]}"#) }
            return self.text("已经全部完成。")
        }
        XCTAssertEqual(requests, 4)
        XCTAssertTrue(result.message.content.contains("尚未确认"))
        XCTAssertTrue(result.message.content.contains("只有名单"))
    }
    func testMalformedIndependentCheckIsRepairedWithoutReplayingTheBookOrTools() async throws {
        let value = book(), receipt = try shown(definition(), view: "opened")
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt })
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "列出名单供查看。", project: value, settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000),
            documents: [:], context: .init(unitID: "u"), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil,
            operationLimit: 128_000, remainingRequests: 6, hostTools: access, preferences: .init(interaction: .functional)) { messages, tools, _, _ in
            requests += 1
            if requests == 1 { return try self.response("component_show", ["componentID": "list", "confirmationOnly": false]) }
            if requests == 2 { return self.text("名单已打开。") }
            XCTAssertTrue(tools.isEmpty)
            XCTAssertFalse(String(describing: messages).contains("阿岚与柏舟参与试验"))
            if requests == 3 { return self.text("已核对") }
            XCTAssertTrue((messages.last?["content"] as? String)?.contains("核对格式未通过") == true)
            XCTAssertEqual(messages.last?["role"] as? String, "system", "软件自动核对不能伪装成读者的新一轮发言")
            return self.text(#"{"complete":true,"gaps":[]}"#)
        }
        XCTAssertEqual(requests, 4)
        XCTAssertEqual(result.message.content, "名单已打开。")
    }

    func testIndependentReviewRetriesAfterOutputLimitAndStillPublishes() async throws {
        let result = try await savedViewAfterReviewOutputLimit(retrySucceeds: true)
        XCTAssertEqual(result.diagnostics.completionReview?.status, .passed)
        XCTAssertEqual(result.diagnostics.completionReview?.reviewCount, 1)
        XCTAssertEqual(result.diagnostics.completionReview?.requestCount, 2)
        XCTAssertNil(result.diagnostics.completionReview?.skipReason)
        XCTAssertEqual(result.message.content, "草稿里的阅读指引。")
    }

    func testIndependentReviewAtOutputLimitReportsOnlyConfirmedSavedWork() async throws {
        let result = try await savedViewAfterReviewOutputLimit(retrySucceeds: false)
        XCTAssertEqual(result.diagnostics.completionReview?.status, .unresolved)
        XCTAssertEqual(result.diagnostics.completionReview?.skipReason, .outputLimit)
        XCTAssertEqual(result.diagnostics.completionReview?.requestCount, 2)
        XCTAssertTrue(result.message.content.contains("工作台「试验工作台」已保存"))
        XCTAssertTrue(result.message.content.contains("回答草稿仍可在请求详情查看"))
        XCTAssertFalse(result.message.content.contains("草稿里的阅读指引"))
        XCTAssertTrue(result.message.content.contains("[打开工作台]"))
        XCTAssertEqual(result.message.pendingWorkbench?.rendererID, "opened")
        XCTAssertNotNil(result.message.pendingWorkbenchReview)
    }

    func testReviewFallbackRetainsVerbatimQuoteAndDropsUncheckedProse() async throws {
        let result = try await savedViewAfterReviewOutputLimit(retrySucceeds: false, draftQuote: true)
        XCTAssertTrue(result.message.content.contains("已核对的原文引句"))
        XCTAssertTrue(result.message.content.contains("阿岚与柏舟参与试验。"))
        XCTAssertTrue(result.message.content.contains("?quote="))
        XCTAssertFalse(result.message.content.contains("草稿里的阅读指引"))
        XCTAssertEqual(result.message.evidence.first?.unitID, "u")
        XCTAssertEqual(result.diagnostics.completionReview?.status, .unresolved)
        XCTAssertEqual(result.message.pendingWorkbenchReview?.exactQuotes, result.message.evidence)
    }

    func testReviewContinuationReopensWithoutExpandingScopeAndChecksVersionsAtCommit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.txt")
        let literal = "The crew took a fresh reading before sunrise."
        let unseen = "Unshared appendix from a different page."
        let bytes = Data((literal + "\n" + unseen).utf8)
        try bytes.write(to: source)
        var book = BookProject(title: "Survey log", originalName: source.lastPathComponent, sourceHash: try BookImporter.sha256(bytes),
            units: [.init(id: "u", order: 0, chapter: "Survey", page: 1, text: literal),
                    .init(id: "appendix", order: 1, chapter: "Appendix", page: 2, text: unseen)])
        book.views.append(.init(id: "readings", title: "Readings", kind: .knowledge,
                                rendererID: "reading.composition", composition: definition()))
        let proof = Evidence(unitID: "u", quote: literal)
        book.events.append(.init(id: "first-reading", name: "First reading", evidence: [proof]))
        let context = ReadingContext(unitID: "u", page: 1)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: context)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        session.sourceExcerpts = [("u", literal)]
        let navigation = try ReadingAnswerWorkbenchNavigation(rendererID: "readings", snapshot: snapshot, context: context)
        let draft = "> \(literal)\n\nSource: [unit:u]"
        let checkpoint = try XCTUnwrap(ReadingWorkbenchReviewCheckpoint(question: "Where is the reading documented?",
            draft: draft, facts: #"{"lastOpenedView":{"currentLayout":{"title":"stale-screen"},"componentTitle":"Readings"},"currentAddedPanelPlacements":[{"title":"stale-placement","placement":"topLeading"}]}"#,
            focused: true, compact: false, layoutRevision: ReadingComponentLayout.revision(try XCTUnwrap(book.views.first)),
            navigation: navigation, savedProject: book, session: session, exactQuotes: [proof]))
        var answer = ChatMessage(id: "paused", role: "assistant", content: "Review pending", evidence: [proof])
        answer.pendingWorkbench = navigation; answer.pendingWorkbenchReview = checkpoint
        book.chats = [answer]
        let repo = LibraryRepository(rootURL: root.appendingPathComponent("library"))
        _ = try await repo.create(book, sourceURL: source)
        let reopened = LibraryRepository(rootURL: root.appendingPathComponent("library"))
        let prepared = try await reopened.prepareWorkbenchReview(bookID: book.id, answerID: answer.id)
        let packet = String(describing: prepared.messages)
        XCTAssertTrue(packet.contains(literal))
        XCTAssertFalse(packet.contains(unseen))
        XCTAssertFalse(packet.contains("stale-screen"))
        XCTAssertFalse(packet.contains("stale-placement"))
        XCTAssertThrowsError(try prepared.evaluate(text(#"{"complete":true,"gaps":[],"answer":"[unit:appendix]"}"#)))

        let incomplete = try prepared.evaluate(text(#"{"complete":false,"gaps":["Check the time in the source."],"answer":null}"#))
        let stillPending = try await reopened.commitWorkbenchReview(incomplete, prepared: prepared)
        XCTAssertEqual(stillPending.chats.first?.content, answer.content)
        XCTAssertEqual(stillPending.chats.first?.pendingWorkbenchReview?.gaps, ["Check the time in the source."])
        let again = try await reopened.prepareWorkbenchReview(bookID: book.id, answerID: answer.id)
        let complete = try again.evaluate(text(#"{"complete":true,"gaps":[],"answer":"The entry documents a fresh measurement. [unit:u]"}"#))

        var changed = stillPending
        changed.events.removeAll()
        _ = try await reopened.save(changed)
        do {
            _ = try await reopened.commitWorkbenchReview(complete, prepared: again)
            XCTFail("Stale facts must not be published")
        } catch { XCTAssertTrue(error.localizedDescription.contains("资料或引文已变化")) }
        var layoutChanged = stillPending
        layoutChanged.views[0].composition?.layout[0].fraction = 0.63
        _ = try await reopened.save(layoutChanged)
        do {
            _ = try await reopened.prepareWorkbenchReview(bookID: book.id, answerID: answer.id)
            XCTFail("Stale layout must be detected before a request")
        } catch { XCTAssertTrue(error.localizedDescription.contains("工作台布局已修改")) }

        var withNewChat = stillPending
        let later = ChatMessage(id: "another-question", role: "user", content: "Another question from the reader.")
        withNewChat.chats.append(later)
        _ = try await reopened.save(withNewChat)
        let finished = try await reopened.commitWorkbenchReview(complete, prepared: again)
        XCTAssertEqual(finished.chats.map(\.id), [answer.id, later.id])
        XCTAssertNil(finished.chats.first?.pendingWorkbenchReview)
        XCTAssertTrue(finished.chats.first?.content.contains("?quote=") == true)
        XCTAssertTrue(finished.chats.first?.evidence.contains(proof) == true)
        XCTAssertEqual(finished.views, book.views)
    }

    func testReviewContinuationReusesCitedNoteAndEarlierQuestionExcerptsAndGuardsTheirVersions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("book.txt")
        var value = book()
        let source = Data(value.units[0].text.utf8)
        try source.write(to: file)
        value.sourceHash = try BookImporter.sha256(source)
        let view = ViewDefinition(id: "saved-inspection", title: "观测记录", kind: .knowledge,
                                  rendererID: "reading.composition", composition: definition(graph: true))
        value.views.append(view)
        let oldExcerpt = "旧问只比较观测和推测。", oldPrivateTail = "这一段历史尾部未读取。"
        let past = ChatMessage(id: "past-question", role: "user", content: oldExcerpt + "\n" + oldPrivateTail)
        value.chats = [past]
        let repo = LibraryRepository(rootURL: root.appendingPathComponent("library"))
        let created = try await repo.create(value, sourceURL: file)
        let note = DocumentRecord(id: "shared-note", title: "观测笔记")
        let unread = DocumentRecord(id: "other-note", title: "另一份笔记")
        let noteExcerpt = "笔记说，第二次观察约在傍晚。", notePrivateTail = "这里的笔记尾部未读取。"
        let markdown = noteExcerpt + "\n" + notePrivateTail
        let withNote = try await repo.saveDocument(project: created, document: note, markdown: markdown)
        let saved = try await repo.saveDocument(project: withNote, document: unread, markdown: "另一篇文档即使读过也没有被引用。")
        let composition = try XCTUnwrap(view.composition)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: shown(composition, view: view.id)) as? [String: Any])
        fields["layoutAdjusted"] = true; fields["layoutRevision"] = try ReadingComponentLayout.revision(view)
        let receipt = try JSONSerialization.data(withJSONObject: fields)
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt })
        let draft = "可从清单查看这次观察。记录估在傍晚 [doc:shared-note]，旧问题强调区分观测与推测 [message:past-question]。"
        var requests = 0
        let paused = try await ReadingAnswerEngine.run(question: "保存清单，再用我分享的笔记和旧问题说明时间。", project: saved,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: nil, scope: .book, history: [past], memory: nil, memoryEnabled: false, documentIDs: [],
            loader: { try await repo.readDocument(bookID: saved.id, document: $0) }, operationLimit: 128_000, remainingRequests: 10,
            appendedDocumentIDs: [note.id, unread.id], hostTools: host, preferences: .init(interaction: .functional)) { _, _, _, _ in
            requests += 1
            if requests == 1 {
                let replies = try [self.response("document_read", ["id": note.id, "length": noteExcerpt.count]),
                    self.response("document_read", ["id": unread.id]),
                    self.response("conversation_read", ["id": past.id, "length": oldExcerpt.count]),
                    self.response("component_show", ["viewID": view.id])]
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: replies.flatMap { $0.message.tool_calls ?? [] },
                                            reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            if requests == 2 { return self.text(draft) }
            throw ProviderClient.OutputLimit(tokenCost: 600)
        }
        XCTAssertEqual(requests, 4)
        XCTAssertNotNil(paused.message.pendingWorkbenchReview)
        var project = saved; project.chats.append(paused.message)
        _ = try await repo.save(project)
        let reopened = LibraryRepository(rootURL: root.appendingPathComponent("library"))
        let prepared = try await reopened.prepareWorkbenchReview(bookID: saved.id, answerID: paused.message.id)
        let packet = String(describing: prepared.messages)
        XCTAssertTrue(packet.contains(noteExcerpt) && packet.contains(oldExcerpt))
        XCTAssertFalse(packet.contains(notePrivateTail) || packet.contains(oldPrivateTail) || packet.contains("即使读过也没有被引用"))
        XCTAssertThrowsError(try prepared.evaluate(text(#"{"complete":true,"gaps":[],"answer":"只留下历史 [message:past-question]。"}"#)))
        XCTAssertThrowsError(try prepared.evaluate(text(#"{"complete":true,"gaps":[],"answer":"[直接打开](readingbook://book/another/document/hidden)"}"#)))
        XCTAssertThrowsError(try prepared.evaluate(text(#"{"complete":true,"gaps":[],"answer":"添一条 [doc:other-note]。"}"#)))
        let transport = ContextReviewTransport()
        let reader = AIReader(transport: { try await transport.perform($0) })
        let outcome = try await reader.reviewSavedWorkbenchAnswer(prepared,
            settings: .init(model: "offline", maxRequestsPerRun: 3, maxOutputTokens: 512), apiKey: "")
        let requestCount = await transport.requests
        XCTAssertEqual(requestCount, 2)

        let folder = try await reopened.bookDirectory(saved.id, mustExist: true)
        let noteFile = folder.appendingPathComponent(note.relativePath)
        try Data((markdown + "\n另一个版本。").utf8).write(to: noteFile, options: .atomic)
        do {
            _ = try await reopened.prepareWorkbenchReview(bookID: saved.id, answerID: paused.message.id)
            XCTFail("A new note body was admitted under an earlier version")
        } catch { XCTAssertTrue(error.localizedDescription.contains("笔记「观测笔记」已修改")) }
        do {
            _ = try await reopened.commitWorkbenchReview(outcome, prepared: prepared)
            XCTFail("A note edit during review was missed")
        } catch { XCTAssertTrue(error.localizedDescription.contains("笔记「观测笔记」已修改")) }
        try Data(markdown.utf8).write(to: noteFile, options: .atomic)
        var changed = project; changed.chats[0].content = "其他版本的旧问题。"
        _ = try await reopened.save(changed)
        do {
            _ = try await reopened.prepareWorkbenchReview(bookID: saved.id, answerID: paused.message.id)
            XCTFail("Changed history was reused")
        } catch { XCTAssertTrue(error.localizedDescription.contains("历史对话已修改或移除")) }
        _ = try await reopened.save(project)
        let finished = try await reopened.commitWorkbenchReview(outcome, prepared: prepared)
        let last = try XCTUnwrap(finished.chats.last)
        let rendered = MarkdownReferenceLinks.render(last.content, bookID: saved.id, project: finished)
        XCTAssertTrue(rendered.contains("/document/\(note.id)") && rendered.contains("/message/\(past.id)"))
        XCTAssertNil(last.pendingWorkbenchReview)
        XCTAssertEqual(finished.chats.map(\.id), project.chats.map(\.id))
        XCTAssertEqual(finished.documents, project.documents)
        XCTAssertEqual(finished.views, project.views)
    }

    private actor ContextReviewTransport {
        var requests = 0

        func perform(_ prepared: ProviderClient.Prepared) throws -> ProviderClient.Result {
            let json = try JSONSerialization.jsonObject(with: prepared.request.httpBody ?? Data()) as? [String: Any]
            guard json?["tools"] == nil, let messages = json?["messages"] as? [[String: Any]] else {
                throw ReadingError.invalid("Expected independent review without tools")
            }
            let content = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
            guard content.contains("第二次观察约在傍晚"), !content.contains("尾部未读取") else {
                throw ReadingError.invalid("Continuation widened its excerpts")
            }
            requests += 1
            let response: String
            if requests == 1 { response = #"{"complete":true,"gaps":[],"answer":"改完了。"}"# }
            else {
                guard requests == 2, content.contains("续核结果未通过"), content.contains("[doc:shared-note]") else {
                    throw ReadingError.invalid("Missing bounded citation repair")
                }
                response = #"{"complete":true,"gaps":[],"answer":"笔记将时间写为约傍晚 [doc:shared-note]，沿用旧问的区分 [message:past-question]。"}"#
            }
            return .init(message: .init(role: "assistant", content: response, refusal: nil, tool_calls: nil, reasoning_content: nil),
                         finishReason: "stop", tokenCost: 20)
        }
    }

    private func savedViewAfterReviewOutputLimit(retrySucceeds: Bool, draftQuote: Bool = false) async throws -> ReadingAnswerResult {
        var value = book()
        let stoppedView = ViewDefinition(id: "opened", title: "试验工作台", kind: .knowledge,
                                        rendererID: "reading.composition", composition: definition())
        value.views.append(stoppedView)
        let opening = try shown(definition(), view: "opened")
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: opening) as? [String: Any])
        fields["componentTitle"] = "试验工作台"
        fields["layoutAdjusted"] = true
        fields["layoutRevision"] = try ReadingComponentLayout.revision(stoppedView)
        let receipt = try JSONSerialization.data(withJSONObject: fields)
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in receipt })
        var requests = 0
        var firstReviewLimit = 0
        let result = try await ReadingAnswerEngine.run(question: "保存名单并告诉我怎么操作。", project: value,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "u"), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [],
            loader: nil, operationLimit: 128_000, remainingRequests: 8, hostTools: access,
            preferences: .init(interaction: .functional)) { messages, tools, remaining, finalOnly in
            requests += 1
            switch requests {
            case 1: return try self.response("component_show", ["componentID": "list", "confirmationOnly": false])
            case 2: return self.text("草稿里的阅读指引。" + (draftQuote ? "\n\n> 阿岚与柏舟参与试验。\n\n出处 [unit:u]" : ""))
            case 3:
                XCTAssertTrue(finalOnly); XCTAssertTrue(tools.isEmpty)
                XCTAssertEqual(AITaskRequestPurpose.current, .review)
                firstReviewLimit = remaining
                throw ProviderClient.OutputLimit(tokenCost: 4_000)
            default:
                XCTAssertEqual(requests, 4)
                XCTAssertTrue(finalOnly); XCTAssertTrue(tools.isEmpty)
                XCTAssertEqual(AITaskRequestPurpose.current, .correction)
                XCTAssertEqual(remaining, firstReviewLimit - 4_000)
                XCTAssertTrue((messages.last?["content"] as? String)?.contains("输出未完整返回") == true)
                XCTAssertEqual(String(describing: messages).contains("阿岚与柏舟参与试验"), draftQuote)
                if !retrySucceeds { throw ProviderClient.OutputLimit(tokenCost: 3_000) }
                return self.text(#"{"complete":true,"gaps":[]}"#)
            }
        }
        XCTAssertEqual(requests, 4)
        return result
    }

    func testSavedTableProofCarriesScopedDatesAndColumnsIntoIndependentReview() async throws {
        let included = SourceUnit(id: "u", order: 0, chapter: "航记", page: 1, text: "May 10. We reached the harbor.")
        let excluded = SourceUnit(id: "v", order: 1, chapter: "航记", page: 2, text: "July 6. We left the island.")
        var value = BookProject(title: "航记", originalName: "log.pdf", sourceHash: "log", units: [included, excluded])
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: value.sourceHash, unitID: included.id, quote: included.text, in: value)
        value.events = [
            .init(id: "included", name: "抵达港口", evidence: [.init(unitID: included.id, quote: included.text)]),
            .init(id: "excluded", name: "离开岛屿", dateText: "July 6", evidence: [.init(unitID: excluded.id, quote: excluded.text)])
        ]
        value.temporalKnowledge = .init(anchors: [anchor], eventMetadata: [.init(eventID: "included", sourceAnchorIDs: [anchor.id],
            assertion: .explicit, recordedDay: .init(text: "May 10", sourceAnchorID: anchor.id, role: .occurrence))])
        let layout = CompositionDefinition(sources: [.init(id: "events", collection: .events, scope: .book)],
            parts: [.init(id: "table", primitive: .table, sourceID: "events", title: "航程日期", columns: [
                .init(field: "name", title: "航程"), .init(field: "properties.dateText", title: "原记日期"),
                .init(field: "properties.phaseOrder", title: "次序")])],
            layout: [.init(id: "root", kind: .part, partID: "table")], rootID: "root")
        value.views.append(.init(id: "journal", title: "航程记录", kind: .knowledge, rendererID: "reading.composition", composition: layout))
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: included.id, page: 1))
        let content = try ReadingComponentManifest.boundContent(layout, project: value, snapshot: snapshot, preferredPartIDs: ["table"])
        let parts = try XCTUnwrap(content["parts"] as? [[String: Any]])
        let table = try XCTUnwrap(parts.first?["table"] as? [String: Any])
        XCTAssertEqual((table["columns"] as? [[String: String]])?.compactMap { $0["title"] }, ["航程", "原记日期"])
        XCTAssertEqual((table["foldedEmptyColumns"] as? [[String: String]])?.compactMap { $0["field"] }, ["properties.phaseOrder"])
        let rows = try XCTUnwrap(table["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0]["values"] as? [String: String], ["name": "本段关联事件",
            "properties.dateText": "原文月日 · May 10 · 年份未记"])
        XCTAssertEqual(value.views[0].composition?.parts[0].columns?.count, 3)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value)
        let catalogue: [String: Any] = ["views": [
            ["id": "journal", "enabled": true, "readingPacks": [["id": "field", "name": "实地记录", "version": 1]]],
            ["id": "other", "enabled": true, "readingPacks": [["id": "foreign", "name": "隔壁读法", "version": 1]]]
        ]]
        try session.recordHostReceipt(try session.json(catalogue), tool: "components_list")
        let save: [String: Any] = ["ok": true, "viewID": "journal", "layoutSaved": true, "layoutAdjusted": true,
            "opened": false, "layoutRevision": String(repeating: "a", count: 64),
            "boundContent": content, "compositionParts": try ReadingComponentManifest.summary(layout)]
        try session.recordHostReceipt(try session.json(save), tool: "component_show")
        XCTAssertTrue(session.focusesCompletionOnLayout())
        let evidence = try await session.taskCompletionFacts(focused: true)
        let facts = try XCTUnwrap(evidence)
        XCTAssertTrue(facts.contains("原记日期") && facts.contains("May 10") && facts.contains("实地记录"))
        XCTAssertFalse(facts.contains(included.text) || facts.contains("离开岛屿") || facts.contains("July 6") || facts.contains("隔壁读法"))
        let question = "在原工作台加回航程日期表。"
        let prepared = try XCTUnwrap(ReadingTaskCompletionReview.preparePublication(question: question, draft: "已保存航程日期。",
            facts: facts, history: [], session: session, model: "offline", capacity: 64_000, outputReserve: 512, focused: true))
        XCTAssertTrue(String(describing: prepared.messages).contains("May 10"))
        XCTAssertTrue(prepared.session.sourceExcerpts.isEmpty)
        session.requestedNewReading = true
        XCTAssertNil(try ReadingTaskCompletionReview.preparePublication(question: question, draft: "已保存航程日期。",
            facts: facts, history: [], session: session, model: "offline", capacity: 64_000, outputReserve: 512, focused: true))
    }

    func testFocusedLayoutReviewKeepsOnlyCitedNewReading() async throws {
        var value = book()
        let cited = "蘑菇在雨后长了出来。"
        let uncited = "另一节的原文不参与这次核对。"
        value.units.append(.init(id: "new", order: 1, chapter: "新章", text: cited))
        value.units.append(.init(id: "other", order: 2, chapter: "旁章", text: uncited))
        var session = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: value),
            history: [], loader: nil, providedDocuments: [:], project: value)
        session.sourceExcerpts = [("u", value.units[0].text), ("other", uncited)]
        XCTAssertFalse(session.requestedNewReading)
        _ = try await session.execute(name: "source_read", arguments: ["id": "new"], maximumBytes: 12_000)
        XCTAssertTrue(session.requestedNewReading)
        let prepared = try XCTUnwrap(ReadingTaskCompletionReview.preparePublication(
            question: "加图表，再说蘑菇是什么时候长出来的。", draft: "图表已保存。原文说「\(cited)」[unit:new]。",
            facts: "保存回执", history: [.init(role: "assistant", content: "旧答复不要带入")],
            session: session, model: "offline", capacity: 64_000, outputReserve: 512, focused: true))
        let input = String(describing: prepared.messages)
        XCTAssertTrue(input.contains("加图表，再说蘑菇是什么时候长出来的。"))
        XCTAssertTrue(input.contains(cited))
        XCTAssertFalse(input.contains(uncited))
        XCTAssertFalse(input.contains("旧答复不要带入"))
        XCTAssertEqual(prepared.session.sourceExcerpts.map { $0.0 }, ["new"])
    }
    func testSelectionCheckDistinguishesBroadcastFromRelatedEventFiltering() throws {
        var value = book(); value.types.append(.init(id: "actor", name: "实验人员"))
        let proof = [Evidence(unitID: "u", quote: value.units[0].text)]
        value.entities = [.init(id: "a", typeID: "actor", name: "阿岚", evidence: proof), .init(id: "b", typeID: "actor", name: "柏舟", evidence: proof)]
        value.events = [.init(id: "first", name: "第一项", participantIDs: ["a"], evidence: proof), .init(id: "second", name: "第二项", participantIDs: ["b"], evidence: proof)]
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(value), snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u"))
        func checks(_ relation: CompositionSelectionRelation) throws -> [[String: Any]] {
            let sources = [CompositionDataSource(id: "people", collection: .objects, typeIDs: ["actor"]), CompositionDataSource(id: "events", collection: .events, relation: relation)]
            let parts = [CompositionPart(id: "people", primitive: .objectList, sourceID: "people"), CompositionPart(id: "events", primitive: .objectList, sourceID: "events")]
            let layout = [CompositionLayoutNode(id: "p", kind: .part, partID: "people"), CompositionLayoutNode(id: "e", kind: .part, partID: "events"), CompositionLayoutNode(id: "root", kind: .row, children: ["p", "e"])]
            let result = try ReadingComponentManifest.boundContent(.init(sources: sources, parts: parts, layout: layout, rootID: "root"), project: value, snapshot: snapshot)
            return (result["selectionChecks"] as? [[String: Any]] ?? []).filter { $0["selectedTypeID"] as? String == "actor" && $0["toPartID"] as? String == "events" }
        }
        let wrong = try XCTUnwrap(checks(.none).first), right = try XCTUnwrap(checks(.events).first)
        XCTAssertEqual(wrong["filtersBySelection"] as? Bool, false); XCTAssertEqual(wrong["resultCount"] as? Int, 2)
        XCTAssertEqual(right["filtersBySelection"] as? Bool, true); XCTAssertEqual(right["resultCount"] as? Int, 1)
        XCTAssertEqual(right["resultKinds"] as? [String: Int], ["event": 1])
        XCTAssertEqual(try encoder.encode(value), before)
        XCTAssertFalse(String(describing: right).contains(value.units[0].text))
    }

    func testSmallTableProvidesAllRowsAndVerifiesBothSelectionEntries() throws {
        var value = book()
        value.types.append(.init(id: "observation", name: "观察", fields: [.init(key: "category", label: "分类")]))
        let evidence = [Evidence(unitID: value.units[0].id, quote: value.units[0].text)]
        value.entities = (1...5).map { .init(id: "item-\($0)", typeID: "observation", name: "观察\($0)",
                                           properties: ["category": "分类\($0)"], evidence: evidence) }
        let sources: [CompositionDataSource] = [.init(id: "mixed", collection: .objects),
            .init(id: "typed", collection: .objects, typeIDs: ["observation"]),
            .init(id: "detail", collection: .objects, relation: .selected, limit: 1),
            .init(id: "evidence", collection: .evidence, relation: .selected)]
        let parts: [CompositionPart] = [.init(id: "list", primitive: .objectList, sourceID: "mixed"),
            .init(id: "table", primitive: .table, sourceID: "typed", columns: [.init(field: "name"), .init(field: "properties.category")]),
            .init(id: "detail", primitive: .objectDetail, sourceID: "detail"),
            .init(id: "excerpt", primitive: .sourceExcerpt, sourceID: "evidence")]
        let leaves = parts.map { CompositionLayoutNode(id: "panel-" + $0.id, kind: .part, partID: $0.id) }
        let layout = leaves + [.init(id: "root", kind: .column, children: leaves.map(\.id))]
        let definition = CompositionDefinition(sources: sources, parts: parts, layout: layout, rootID: "root")
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: value)
        let receipt = try ReadingComponentManifest.boundContent(definition, project: value, snapshot: snapshot, preferredPartIDs: ["table"])
        let projected = try XCTUnwrap(receipt["parts"] as? [[String: Any]])
        let table = try XCTUnwrap(projected.first { $0["partID"] as? String == "table" }?["table"] as? [String: Any])
        let rows = try XCTUnwrap(table["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(table["rowsPartial"] as? Bool, false)
        XCTAssertEqual(Set(rows.compactMap { ($0["values"] as? [String: String])?["properties.category"] }), Set((1...5).map { "分类\($0)" }))
        let checks = try XCTUnwrap(receipt["selectionChecks"] as? [[String: Any]])
        for (entry, peer) in [("list", "table"), ("table", "list")] {
            let direction = checks.filter { $0["fromPartID"] as? String == entry }
            XCTAssertEqual(Set(direction.compactMap { $0["toPartID"] as? String }), [peer, "detail", "excerpt"])
            XCTAssertTrue(direction.allSatisfy { $0["selectedRecordPresent"] as? Bool == true })
            XCTAssertEqual(direction.first { $0["toPartID"] as? String == peer }?["filtersBySelection"] as? Bool, false)
            XCTAssertEqual(direction.first { $0["toPartID"] as? String == "excerpt" }?["selectedEvidenceCount"] as? Int, 1)
        }
        XCTAssertFalse(try JSONSerialization.data(withJSONObject: receipt).count > 6_000)
        XCTAssertFalse(String(describing: receipt).contains(value.units[0].text))
    }

    func testLongMixedTableReviewCoversAllAdmittedRowsAndReportsProjectionLimits() throws {
        var value = book()
        value.types = [.init(id: "fact", name: "事实", fields: [.init(key: "class", label: "类别"), .init(key: "confidence", label: "把握")]),
                       .init(id: "interpretation", name: "解释", fields: [.init(key: "class", label: "类别")])]
        let unit = value.units[0]
        let outside = SourceUnit(id: "outside", order: 1, chapter: "旁章", text: "另一范围的原文不参加核对。")
        value.units.append(outside)
        value.entities = (1...32).map { index in
            KnowledgeEntity(id: "note-\(index)", typeID: index <= 20 ? "fact" : "interpretation", name: "条目\(index)",
                properties: index <= 31 ? ["class": "类\(index)"] : [:], evidence: [.init(unitID: unit.id, quote: unit.text)])
        }
        value.entities.append(.init(id: "outside-id", typeID: "fact", name: "另一个范围", evidence: [.init(unitID: outside.id, quote: outside.text)]))
        let source = CompositionDataSource(id: "both", collection: .objects, typeIDs: ["fact", "interpretation"], limit: 50)
        var definition = CompositionDefinition(sources: [source], parts: [.init(id: "table", primitive: .table, sourceID: "both",
            columns: [.init(field: "name"), .init(field: "typeID"), .init(field: "properties.class")])],
            layout: [.init(id: "root", kind: .part, partID: "table")], rootID: "root")
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: unit.id))
        func proof(_ snapshot: ReadingQuerySnapshot) throws -> [String: Any] {
            try XCTUnwrap(ReadingComponentManifest.longTableReviews(definition, project: value, snapshot: snapshot, partIDs: ["table"]).first)
        }
        let visible = try proof(scope), pages = try XCTUnwrap(visible["rowPages"] as? [[String: Any]])
        XCTAssertEqual(pages.compactMap { $0["firstRow"] as? Int }, [1, 13, 25])
        XCTAssertEqual(pages.compactMap { $0["cells"] as? [[Any]] }.flatMap { $0 }.count, 32)
        XCTAssertEqual(visible["omittedProjectedRows"] as? Int, 0)
        XCTAssertEqual(visible["columnNonemptyCounts"] as? [Int], [32, 32])
        let wholeBook = try ReadingQuerySnapshot.freeze(scope: .book, in: value)
        XCTAssertEqual(try proof(wholeBook)["columnNonemptyCounts"] as? [Int], [33, 33, 31])
        XCTAssertEqual(visible["rowsWithEvidence"] as? Int, 32)
        XCTAssertEqual(visible["evidenceCountRange"] as? [Int], [1, 1])
        XCTAssertEqual(pages.compactMap { $0["evidenceCounts"] as? [Int] }.flatMap { $0 }, Array(repeating: 1, count: 32))
        XCTAssertEqual((visible["typeCounts"] as? [[String: Any]])?.compactMap { $0["rows"] as? Int }, [20, 12])
        let bytes = try JSONSerialization.data(withJSONObject: ["longTableReviews": [visible]], options: [.sortedKeys])
        let facts = String(decoding: bytes, as: UTF8.self)
        XCTAssertFalse(facts.contains(unit.text) || facts.contains(outside.text) || facts.contains("另一个范围"))
        let instructions = ReadingTaskCompletionReview.messages(question: "核对对照表", facts: facts, verifiedEdit: "{\"savedSameWorkbench\":\"研读\"}")
        XCTAssertTrue(String(describing: instructions).contains("rowPages"))
        let compact = try XCTUnwrap(ReadingTaskCompletionReview.withoutLongTablePages(facts))
        XCTAssertFalse(compact.contains("rowPages"))
        XCTAssertTrue(compact.contains("\"omittedProjectedRows\":32"))
        definition.sources[0].limit = 17
        let restricted = try proof(scope)
        XCTAssertEqual(restricted["projectionPartial"] as? Bool, true)
        XCTAssertEqual(restricted["totalBeforeLimit"] as? Int, 32)
        XCTAssertEqual(restricted["projectedRows"] as? Int, 17)
        definition.parts[0].columns?.append(.init(field: "properties.confidence"))
        XCTAssertThrowsError(try proof(scope))
    }


}
