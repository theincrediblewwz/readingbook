import Foundation
import XCTest
@testable import ReadingCore

final class ReadingComponentExposureTests: XCTestCase {
    private var full: [[String: Any]] { ReadingQueryToolCatalog.componentSchemas }
    private func canonical(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }
    private func messages(_ value: [String: Any] = ["ok": true, "status": "success", "components": [["id": "reading.composition"]]]) throws -> [[String: Any]] {
        [["role": "assistant", "tool_calls": [["id": "directory", "type": "function", "function": ["name": "components_list", "arguments": "{}"]]]],
         ["role": "tool", "tool_call_id": "directory", "content": String(decoding: try canonical(value), as: UTF8.self)]]
    }
    private func properties(_ tools: [[String: Any]]) throws -> [String: Any] {
        let tool = try XCTUnwrap(tools.first { ($0["function"] as? [String: Any])?["name"] as? String == "component_show" })
        let function = try XCTUnwrap(tool["function"] as? [String: Any])
        return try XCTUnwrap((function["parameters"] as? [String: Any])?["properties"] as? [String: Any])
    }
    private func assertRestoredCatalog(_ tools: [[String: Any]], original: [[String: Any]]) throws {
        XCTAssertEqual(tools.count, original.count)
        XCTAssertEqual(try canonical(XCTUnwrap(tools.first)), try canonical(XCTUnwrap(original.first)))
        let restored = try XCTUnwrap(tools.last?["function"] as? [String: Any])
        let full = try XCTUnwrap(original.last?["function"] as? [String: Any])
        XCTAssertEqual(try canonical(restored.filter { $0.key != "description" }),
                       try canonical(full.filter { $0.key != "description" }))
        let description = try XCTUnwrap(restored["description"] as? String)
        XCTAssertTrue(description.hasPrefix(try XCTUnwrap(full["description"] as? String)))
        XCTAssertTrue(description.contains("默认只保存") && description.contains("saveOnly:false"))
    }
    func testReadingInitiallyPreservesBasicOpenAndDiscoveryWithoutChangingFrozenCatalog() throws {
        let original = full, before = try canonical(original)
        let compact = ReadingComponentExposure.schemas(original, messages: [], preferences: .init())
        XCTAssertEqual(Set(try properties(compact).keys), ["componentID", "viewID", "title", "confirmationOnly"])
        XCTAssertEqual(try canonical(compact[0]), try canonical(original[0]))
        XCTAssertEqual(try canonical(original), before)
        XCTAssertLessThan(try canonical(compact).count, before.count)
        for key in ["componentID", "viewID", "title", "confirmationOnly"] {
            XCTAssertEqual(try canonical(try XCTUnwrap(properties(compact)[key])), try canonical(try XCTUnwrap(properties(original)[key])))
        }
    }
    func testSuccessfulDirectoryRestoresEveryOperationAndKeepsTheLocalFormShort() throws {
        let catalog = full
        let restored = ReadingComponentExposure.schemas(catalog, messages: try messages(), preferences: .init())
        try assertRestoredCatalog(restored, original: catalog)
        let edits = try XCTUnwrap(properties(restored)["compositionEdits"])
        XCTAssertLessThan(try canonical(edits).count, try canonical(ReadingCompositionEdits.schema()).count)
        let sections = try XCTUnwrap((edits as? [String: Any])?["properties"] as? [String: [String: Any]])
        let source = try XCTUnwrap(sections["sources"]?["items"] as? [String: Any])
        let bindings = try XCTUnwrap(source["properties"] as? [String: Any])
        XCTAssertNotNil(bindings["traversal"])
        XCTAssertNotNil(bindings["includeSelected"])
        XCTAssertNotNil(bindings["typeIDs"])
    }
    func testFunctionalModeDiscoversTheSameCompleteComponentGrammar() throws {
        XCTAssertNil(try properties(ReadingComponentExposure.schemas(full, messages: [], preferences: .init(interaction: .functional)))["composition"])
        let opened = try messages()
        XCTAssertEqual(try canonical(ReadingComponentExposure.schemas(full, messages: opened, preferences: .init(interaction: .functional))),
                       try canonical(ReadingComponentExposure.schemas(full, messages: opened, preferences: .init())))
    }

    func testStartupUsesTheFormsActuallyExposedWithinTheBudget() async throws {
        let page = SourceUnit(id: "p1", order: 1, chapter: "日志", page: 1, text: "两处样地在同一天核对。")
        let book = BookProject(title: "日志", originalName: "log.txt", sourceHash: "log", units: [page])
        let context = ReadingContext(unitID: page.id, page: page.page)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: context)
        let host = ReadingHostToolAccess(viewActions: ReadingQueryToolCatalog.viewNames.union(ReadingQueryToolCatalog.componentNames),
            performViewAction: { _, _ in throw CancellationError() }, readWorkspace: { nil }, readWorkbenchContents: { nil })
        let proposals = ReadingProposalToolAccess(proposalTools: ReadingQueryToolCatalog.proposalNames,
            prepare: { _, _ in throw CancellationError() })
        let settings = ProviderSettings(model: "fixture", maxOutputTokens: 3000, contextWindowTokens: 100_000)
        let complete = ReadingQueryToolCatalog.schemas(snapshot: snapshot, host: host, proposals: proposals)
        XCTAssertGreaterThan(try QueryBudget.inputBytes([], tools: complete, model: settings.model), 100_000)
        let result = try await ReadingAnswerEngine.run(question: "把已有资料放进一个工作台。", project: book, settings: settings,
            documents: [:], context: context, scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: nil,
            loader: nil, operationLimit: 100_000, remainingRequests: 3, hostTools: host, proposalAccess: proposals,
            preferences: .init(interaction: .functional)) { messages, tools, limit, final in
                XCTAssertFalse(final)
                XCTAssertNil(try self.properties(tools)["composition"])
                let names = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
                XCTAssertTrue(names.contains("components_list"))
                XCTAssertTrue(names.contains("knowledge_changes_propose"))
                XCTAssertLessThan(try QueryBudget.inputBytes(messages, tools: tools, model: settings.model), limit)
                return .init(message: .init(role: "assistant", content: "我可以先查看现有工作台。", refusal: nil,
                    tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 55)
            }
        XCTAssertTrue(result.message.content.contains("现有工作台"))
    }

    func testFollowUpOmitsEditingGuideUntilTheModelRequestsLayout() async throws {
        let first = SourceUnit(id: "p1", order: 1, chapter: "日志", page: 1, text: "两处样地在同一天核对。")
        let hidden = SourceUnit(id: "p2", order: 2, chapter: "日志", page: 2, text: "这页本轮没有分享。")
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.chronologyTemplateID))
        let view = ViewDefinition(id: "field-reading", title: "样地日志", kind: .knowledge,
            rendererID: "reading.composition", scope: "current", composition: definition)
        var project = BookProject(title: "日志", originalName: "log.txt", sourceHash: "log", units: [first, hidden])
        project.views = [view]
        let host = ReadingHostToolAccess(viewActions: ["components_list", "component_show"], performViewAction: { name, data in
            XCTAssertEqual(name, "components_list")
            let request = try ReadingComponentDirectoryRequest.decode(data)
            var receipt = try ReadingComponentDeclaration.page(view, request: request)
            receipt["ok"] = true
            receipt["status"] = "success"
            receipt["components"] = [["id": "reading.composition"]]
            return try JSONSerialization.data(withJSONObject: receipt)
        }, savesWorkbenchInBackground: true)
        let proposals = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { _, _ in
            XCTFail("读取布局不应该写书籍资料")
            throw CancellationError()
        })
        var requests = 0
        let answer = try await ReadingAnswerEngine.run(question: "先核对「样地日志」里这句话，然后查看现有布局。",
            project: project, settings: .init(model: "offline", maxOutputTokens: 1600, contextWindowTokens: 128_000),
            documents: [:], context: .init(unitID: first.id, page: first.page), scope: .page, history: [],
            memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000,
            remainingRequests: 5, hostTools: host, proposalAccess: proposals, preferences: .init(interaction: .functional)) { messages, tools, _, _ in
                requests += 1
                let system = messages.first?["content"] as? String ?? ""
                let input = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                XCTAssertTrue(input.contains(first.text))
                XCTAssertFalse(input.contains(hidden.text))
                XCTAssertFalse(system.contains("给既有叙事顺序补日期"))
                XCTAssertTrue(tools.contains { ($0["function"] as? [String: Any])?["name"] as? String == "capabilities_list" })
                if requests == 1 {
                    XCTAssertFalse(input.contains("layoutRevision") || input.contains("宿主整理起点"))
                    XCTAssertNil(try self.properties(tools)["composition"])
                    let call = ProviderClient.ToolCall(id: "discover-layout", type: "function",
                        function: .init(name: "components_list", arguments: #"{"viewID":"field-reading"}"#))
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [call], reasoning_content: nil),
                        finishReason: "tool_calls", tokenCost: 55)
                }
                XCTAssertTrue(system.contains("compositionEdits"))
                XCTAssertTrue(input.contains(try ReadingComponentLayout.revision(view)))
                XCTAssertNotNil(try self.properties(tools)["composition"])
                if requests == 2 {
                    let call = ProviderClient.ToolCall(id: "repeat-layout", type: "function",
                        function: .init(name: "components_list", arguments: #"{"viewID":"field-reading","section":"layout"}"#))
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [call], reasoning_content: nil),
                        finishReason: "tool_calls", tokenCost: 55)
                }
                XCTAssertEqual(requests, 3)
                let last = try XCTUnwrap(messages.last?["content"] as? String)
                let reuse = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any])
                XCTAssertEqual(reuse["definitionAlreadySupplied"] as? Bool, true)
                XCTAssertEqual(reuse["reusePath"] as? String, "composition.layout")
                XCTAssertNil(reuse["items"])
                XCTAssertFalse(input.contains("软件已保存的当前范围资料"))
                return .init(message: .init(role: "assistant", content: "两处样地在同一天核对。[unit:p1]", refusal: nil,
                    tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 65)
            }
        XCTAssertEqual(requests, 3)
        XCTAssertEqual(answer.message.evidence.first?.unitID, first.id)
    }

    func testNamedCardsExposeOnlyTheExistingQuickEditFormBeforeDiscovery() throws {
        let definition = CompositionDefinition(sources: [.init(id: "facts", collection: .objects)], parts: [
            .init(id: "chart", primitive: .relations, sourceID: "facts", title: "主图"),
            .init(id: "selected", primitive: .objectList, sourceID: "facts", title: "相关对象"),
            .init(id: "details", primitive: .objectDetail, sourceID: "facts", title: "对象和原文"),
            .init(id: "same-a", primitive: .objectList, sourceID: "facts", title: "摘要"),
            .init(id: "same-b", primitive: .objectList, sourceID: "facts", title: "摘要")
        ], layout: [
            .init(id: "root", kind: .overlay, children: ["map-node", "side"]), .init(id: "map-node", kind: .part, partID: "chart"),
            .init(id: "side", kind: .column, children: ["one", "two", "three", "four"]), .init(id: "one", kind: .part, partID: "selected"),
            .init(id: "two", kind: .part, partID: "details"), .init(id: "three", kind: .part, partID: "same-a"),
            .init(id: "four", kind: .part, partID: "same-b")
        ], rootID: "root")
        let view = ViewDefinition(id: "board", title: "专题阅读", kind: .knowledge, rendererID: "reading.composition", scope: "current", composition: definition)
        let targets = try XCTUnwrap(ReadingComponentDeclaration.namedCardEdits(in: view,
            question: "比较主图和两张摘要，把「相关对象」放在「对象和原文」下面。", types: []))
        let cards = try XCTUnwrap(targets["cards"] as? [[String: String]])
        XCTAssertEqual(cards.map { $0["partID"] }, ["chart", "selected", "details"])
        XCTAssertEqual(cards.map { $0["reorderGroup"] }, [nil, "side", "side"])
        XCTAssertEqual(Set(targets.keys), ["viewID", "layoutRevision", "cards", "requestedMove"])
        XCTAssertEqual(targets["requestedMove"] as? [String: String], ["partID": "selected", "afterPartID": "details", "direction": "下面"])
        XCTAssertEqual(targets["layoutRevision"] as? String, try ReadingComponentLayout.revision(view))
        XCTAssertNil(try ReadingComponentDeclaration.namedCardEdits(in: view, question: "打开摘要。", types: []))
        var discovery = ReadingComponentExposure.Discovery(); discovery.offeredPartEdits = true
        let props = try properties(ReadingComponentExposure.schemas(full, discovery: discovery))
        let edit = try XCTUnwrap((props["compositionEdits"] as? [String: Any])?["properties"] as? [String: Any])
        XCTAssertEqual(Set(edit.keys), ["partEdits"])
        XCTAssertNotNil(props["layoutRevision"])
        XCTAssertNil(props["composition"])
        XCTAssertNil(props["layoutEdits"])
        discovery.offeredCardPlacements = true
        let crossGroup = try properties(ReadingComponentExposure.schemas(full, discovery: discovery))
        let crossFields = (crossGroup["compositionEdits"] as? [String: Any])?["properties"] as? [String: Any]
        XCTAssertNil(crossGroup["title"])
        XCTAssertNotNil(crossFields?["placements"])
        discovery.offeredCompositionStart = true
        XCTAssertNotNil(try properties(ReadingComponentExposure.schemas(full, discovery: discovery))["title"])
        let move = try XCTUnwrap(ReadingComponentDeclaration.namedCardEdits(in: view,
            question: "把「相关对象」改称「清单」，放在「对象和原文」上方。然后看看主图。", types: []))
        XCTAssertEqual(move["requestedMove"] as? [String: String], ["partID": "selected", "beforePartID": "details", "direction": "上方"])
        let checked = try XCTUnwrap(ReadingComponentDeclaration.NamedCardMove(move))
        let wrong: [String: Any] = ["viewID": "board", "compositionEdits": ["partEdits": [["partID": "selected", "title": "清单", "afterPartID": "details"]]]]
        XCTAssertThrowsError(try checked.check(wrong)) { error in
            let issue = (error as? ReadingToolArgumentError)?.issues.first
            XCTAssertEqual(issue?["path"] as? String, "/compositionEdits/partEdits/0/afterPartID")
            XCTAssertEqual((issue?["suggestedEdits"] as? [[String: String]])?.last?["value"], "details")
        }
        try checked.check(["viewID": "board", "compositionEdits": ["partEdits": [["partID": "selected", "title": "清单", "beforePartID": "details"]]]])
    }

    func testDirectoryStillReturnsChangedOrExplicitlyTargetedLayout() throws {
        let complete: [String: Any] = ["ok": true, "definitionComplete": true, "viewID": "board", "layoutRevision": "old",
            "composition": ["layout": [["id": "a"]]]]
        let retained = try messages(complete)
        let layout: [String: Any] = ["ok": true, "section": "layout", "viewID": "board", "layoutRevision": "old", "items": [["id": "a"]]]
        for row in [layout.merging(["layoutRevision": "next"]) { _, new in new }, layout.merging(["requestedIDs": ["a"]]) { _, new in new }] {
            let literal = String(decoding: try canonical(row), as: UTF8.self)
            XCTAssertEqual(try ReadingComponentDeclaration.reuseSuppliedDefinition(literal, in: retained), literal)
        }
        let literal = String(decoding: try canonical(layout), as: UTF8.self)
        XCTAssertEqual(try ReadingComponentDeclaration.reuseSuppliedDefinition(literal, in: []), literal)
    }

    func testReversedCardMoveDoesNotReachTheWriterAndRepairsOnlyItsPosition() async throws {
        let book = BookProject(title: "旅程", originalName: "travel.txt", sourceHash: "source", units: [
            .init(id: "p1", order: 1, chapter: "开头", page: 1, text: "沿江而下。")
        ])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "p1"))
        let view = "board", revision = String(repeating: "a", count: 64)
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { name, data in
            XCTAssertEqual(name, "component_show")
            let request = try ReadingComponentRequest.decode(data)
            let edit = try XCTUnwrap(request.compositionEdits?.partEdits?.first)
            XCTAssertEqual(edit.beforePartID, "detail")
            XCTAssertNil(edit.afterPartID)
            XCTAssertEqual(edit.title, "更新后")
            XCTAssertEqual(request.layoutRevision, revision)
            return Data(#"{"ok":true,"saved":true,"viewID":"board","status":"success"}"#.utf8)
        }, savesWorkbenchInBackground: true)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: host)
        session.expectedCardMove = ReadingComponentDeclaration.NamedCardMove(["viewID": view,
            "requestedMove": ["partID": "list", "beforePartID": "detail", "direction": "上方"]])
        let wrong: [String: Any] = ["viewID": view, "layoutRevision": revision,
            "compositionEdits": ["partEdits": [["partID": "list", "title": "更新后", "afterPartID": "detail"]]]]
        var corrections: [[String: Any]] = []
        do {
            _ = try await session.execute(name: "component_show", arguments: wrong, maximumBytes: 8_000)
            XCTFail("反向移动不应保存")
        } catch let error as ReadingToolArgumentError {
            corrections = try XCTUnwrap(error.issues.first?["suggestedEdits"] as? [[String: Any]])
        }
        let draft = try XCTUnwrap(session.rejectedComponentDraft)
        let data = try await session.execute(name: "tool_draft_repair", arguments: ["draftID": draft.id,
            "targetTool": "component_show", "edits": corrections], maximumBytes: 8_000)
        XCTAssertTrue(data.contains(#""saved":true"#))
    }

    func testNamedCardPreviewUsesItsActualScopedSelectionInsteadOfTheGraphRoster() throws {
        let local = Evidence(unitID: "read", quote: "安德烈·林遇到孟舟，孟舟另外认识许清。")
        let future = Evidence(unitID: "unread", quote: "后来才遇到洛川。")
        var book = BookProject(title: "访谈", originalName: "visits.txt", sourceHash: "visits", units: [
            .init(id: local.unitID, order: 1, chapter: "访谈", page: 1, text: local.quote),
            .init(id: future.unitID, order: 2, chapter: "后续", page: 2, text: future.quote)
        ])
        PluginEngine.seed(&book)
        book.entities = [
            .init(id: "andre", typeID: "person", name: "安德烈·林", evidence: [local]),
            .init(id: "neighbor", typeID: "person", name: "孟舟", evidence: [local]),
            .init(id: "other", typeID: "person", name: "许清", evidence: [local]),
            .init(id: "future-person", typeID: "person", name: "洛川", evidence: [future])
        ]
        book.relations = [
            .init(id: "direct", fromID: "neighbor", toID: "andre", label: "见过", evidence: [local]),
            .init(id: "else", fromID: "neighbor", toID: "other", label: "认识", evidence: [local]),
            .init(id: "later", fromID: "andre", toID: "future-person", label: "见过", evidence: [future])
        ]
        let definition = CompositionDefinition(sources: [
            .init(id: "links", collection: .relations, selectionGroup: "entry"),
            .init(id: "neighbors", collection: .objects, selectionGroup: "entry", relation: .neighbors)
        ], parts: [
            .init(id: "graph", primitive: .relations, sourceID: "links", selectionGroup: "entry"),
            .init(id: "contacts", primitive: .objectList, sourceID: "neighbors", title: "来往名单", selectionGroup: "entry")
        ], layout: [.init(id: "root", kind: .column, children: ["chart", "list"]), .init(id: "chart", kind: .part, partID: "graph"),
            .init(id: "list", kind: .part, partID: "contacts")], rootID: "root")
        let view = ViewDefinition(id: "board", title: "人物访谈", kind: .knowledge, rendererID: "reading.composition", scope: "current", composition: definition)
        book.views = [view]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: local.unitID))
        let tools = ReadingHostToolAccess(viewActions: ["components_list", "component_show"], performViewAction: { _, _ in Data() },
            savesWorkbenchInBackground: true)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: tools)
        let text = try XCTUnwrap(session.followUpWorkbenchReading(question: "在「人物访谈」改来往名单。点安德烈会看到谁？", maximumBytes: 4_500))
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let selected = try XCTUnwrap((row["selectionExamples"] as? [[String: Any]])?.first)
        XCTAssertEqual(selected["selectedName"] as? String, "安德烈·林")
        XCTAssertEqual(selected["otherNames"] as? [String], ["孟舟"])
        XCTAssertEqual(selected["partID"] as? String, "contacts")
        XCTAssertEqual(selected["partial"] as? Bool, false)
        XCTAssertFalse(text.contains("洛川"))
    }

    func testActualSaveOffersCurrentFieldKeysAndTheShortCompositionForm() throws {
        let type = EntityType(id: "field-note", name: "观察记录", fields: [.init(key: "observed", label: "亲见"), .init(key: "reported", label: "转述")])
        let other = EntityType(id: "elsewhere", name: "另卷资料", fields: [.init(key: "outOfScopeKey", label: "另卷")])
        var book = BookProject(title: "游记", originalName: "reader.txt", sourceHash: "scope", units: [
            .init(id: "local", order: 0, chapter: "一", text: "现场记下一件事。")
        ])
        book.types = [type, other]
        let commit = ControlledChangeReceipt(operationID: "applied", originBookID: book.id, digest: "digest", grantID: "grant",
            createdAt: Date(), undoneAt: nil, idMap: ["localType": type.id], groups: [.knowledge],
            patches: [.init(collection: .types, id: type.id, before: nil, after: try JSONEncoder().encode(type))], documents: [])
        var changeState = ControlledChangeState()
        changeState.receipts = [commit]
        book.controlledChanges = changeState
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in Data() })
        let session = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: book), history: [], loader: nil,
            providedDocuments: [:], project: book, hostTools: host)
        let raw = #"{"ok":true,"applied":true,"operationID":"applied","idMap":{"localType":"field-note"}}"#
        let enriched = try session.receiptWithCompositionInputs(raw, maximumBytes: 4_000)
        let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(enriched.utf8)) as? [String: Any])
        let inputs = try XCTUnwrap(receipt["compositionInputs"] as? [String: Any])
        let rows = try XCTUnwrap(inputs["tableFieldKeysByType"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["typeID"] as? String, type.id)
        let source = CompositionDataSource(id: "field-notes", collection: .objects, typeIDs: [type.id])
        XCTAssertEqual(rows.first?["fieldKeys"] as? [String], CompositionRuntime.tableFields(for: source, types: book.types))
        XCTAssertEqual(receipt["idMap"] as? [String: String], ["localType": type.id])
        XCTAssertFalse(enriched.contains(other.id) || enriched.contains("outOfScopeKey"))
        XCTAssertEqual(try session.receiptWithCompositionInputs(raw, maximumBytes: 70), raw)
        let missingOperation = #"{"ok":true,"applied":true,"operationID":"unknown"}"#
        XCTAssertEqual(try session.receiptWithCompositionInputs(missingOperation, maximumBytes: 4_000), missingOperation)
        let transcript: [[String: Any]] = [["role": "tool", "tool_call_id": "save", "content": enriched]]
        let exposed = ReadingComponentExposure.schemas(full, discovery: ReadingComponentExposure.discovery(in: transcript))
        let props = try properties(exposed)
        XCTAssertEqual(Set(props.keys), ["componentID", "viewID", "title", "confirmationOnly", "composition"])
        XCTAssertLessThan(try canonical(exposed).count, try canonical(full).count)
        try assertRestoredCatalog(ReadingComponentExposure.schemas(full, messages: transcript + messages(), preferences: .init()), original: full)
    }
    func testDirectoryClampsPageSizeAndKeepsItsCursor() throws {
        let definition = CompositionDefinition(sources: [], parts: [],
            layout: (0..<17).map { .init(id: "node-\($0)", kind: .part, partID: "part-\($0)") }, rootID: "node-0")
        let saved = ViewDefinition(id: "field-guide", title: "野外记录", kind: .knowledge,
                                   rendererID: "reading.composition", composition: definition)
        let first = try ReadingComponentDirectoryRequest.decode(Data(#"{"viewID":"field-guide","section":"layout","limit":10}"#.utf8))
        let firstPage = try ReadingComponentDeclaration.page(saved, request: first)
        XCTAssertEqual(firstPage["pageLimit"] as? Int, 8)
        XCTAssertEqual(firstPage["nextOffset"] as? Int, 8)
        let next = try ReadingComponentDirectoryRequest.decode(canonical(["viewID": saved.id, "section": "layout",
            "limit": Int.max, "offset": try XCTUnwrap(firstPage["nextOffset"] as? Int)]))
        let secondPage = try ReadingComponentDeclaration.page(saved, request: next)
        let rows = try XCTUnwrap(secondPage["items"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 8)
        XCTAssertEqual(rows.first?["id"] as? String, "node-8")
        XCTAssertEqual(secondPage["nextOffset"] as? Int, 16)
        XCTAssertEqual(secondPage["layoutRevision"] as? String, firstPage["layoutRevision"] as? String)
        XCTAssertEqual(try ReadingComponentDirectoryRequest.decode(Data(#"{"offset":256}"#.utf8)).offset, 256)
        XCTAssertThrowsError(try ReadingComponentDirectoryRequest.decode(Data(#"{"limit":0,"offset":-1,"section":"parts"}"#.utf8))) { error in
            let issues = (error as? ReadingToolArgumentError)?.issues ?? []
            XCTAssertEqual(Set(issues.compactMap { $0["path"] as? String }), ["/limit", "/offset", "/viewID"])
        }
        XCTAssertThrowsError(try ReadingComponentDirectoryRequest.decode(Data(#"{"limit":true}"#.utf8)))
    }

    func testTableSourceOptionsUseTheAdmittedRecordsAndKeepTheOriginalListSource() throws {
        let units = [SourceUnit(id: "read", order: 0, chapter: "观察", page: 1, text: "可读的论证。"),
                     SourceUnit(id: "later", order: 1, chapter: "后文", page: 2, text: "后文的项目。")]
        var book = BookProject(title: "观察", originalName: "test.txt", sourceHash: "test-table", units: units)
        book.types = [.init(id: "claim", name: "论点", fields: [.init(key: "theme", label: "要点")]),
                      .init(id: "other", name: "后文分类", fields: [.init(key: "future", label: "后文属性")])]
        book.entities = [.init(id: "first", typeID: "claim", name: "第一项", properties: ["theme": "论证"],
                               evidence: [.init(unitID: units[0].id, quote: units[0].text)]),
                         .init(id: "laterItem", typeID: "other", name: "后文的名称", evidence: [.init(unitID: units[1].id, quote: units[1].text)])]
        let mixed = CompositionDataSource(id: "mix", collection: .objects, scope: .book, selectionGroup: "review", timeGroup: "reading", limit: 15)
        let definition = CompositionDefinition(sources: [mixed],
            parts: [.init(id: "list", primitive: .objectList, sourceID: mixed.id, selectionGroup: "review", timeGroup: "reading")],
            layout: [.init(id: "root", kind: .part, partID: "list")], rootID: "root")
        let view = ViewDefinition(id: "workbench", title: "观察", kind: .knowledge, rendererID: "reading.composition", composition: definition)
        let request = try ReadingComponentDirectoryRequest.decode(canonical(["viewID": view.id]))
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: units[0].id, page: 1))
        var page = try ReadingComponentDeclaration.page(view, request: request, types: book.types)
        XCTAssertNil(page["tableFieldKeysBySource"])
        try ReadingComponentDeclaration.addTableSourceOptions(to: &page, view: view, project: book, snapshot: scope)
        let rows = try XCTUnwrap(page["tableSourceOptions"] as? [[String: Any]])
        let candidates = try XCTUnwrap(rows.first?["candidates"] as? [[String: Any]])
        XCTAssertEqual(candidates.compactMap { $0["typeID"] as? String }, ["claim"])
        XCTAssertEqual(candidates[0]["fieldLabels"] as? [[String: String]], [["field": "properties.theme", "title": "要点"]])
        let typed = try JSONDecoder().decode(CompositionDataSource.self, from: canonical(try XCTUnwrap(candidates[0]["sourceDefinition"])))
        var expected = mixed; expected.id = typed.id; expected.typeIDs = ["claim"]
        XCTAssertEqual(typed, expected)
        XCTAssertNotEqual(typed.id, mixed.id)
        let wire = String(decoding: try canonical(page), as: UTF8.self)
        XCTAssertFalse(wire.contains(units[0].text) || wire.contains("后文分类") || wire.contains("laterItem"))
        XCTAssertEqual(view.composition?.sources, [mixed])
    }
    func testOrganizationStartingPointOffersOnlyTheCurrentOwnedWorkbenchRead() throws {
        var project = BookProject(title: "实地记录", originalName: "notes.txt", sourceHash: "field",
                                  units: [.init(id: "u", order: 0, chapter: "起点", text: "仅在获准正文读取中提供的文本。")])
        let known = ViewDefinition(id: "known", title: "野外观察", kind: .knowledge,
            rendererID: "reading.composition", composition: .init(sources: [], parts: [], layout: [], rootID: "root"))
        project.views = [known]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: project)
        let grants = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { _, _ in Data() })
        func startingPoint(visible: ReadingWorkbenchContents) throws -> [String: Any] {
            let host = ReadingHostToolAccess(viewActions: ["components_list", "component_show"],
                performViewAction: { _, _ in Data() }, initialWorkbenchContents: visible)
            let query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:],
                                            project: project, hostTools: host, proposalAccess: grants)
            let encoded = try XCTUnwrap(query.organizationStartingPoint(maximumBytes: 4_000))
            XCTAssertFalse(encoded.contains("仅在获准正文读取中提供"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any])
        }
        let visible = ReadingWorkbenchContents(bookID: project.id, sourceHash: project.sourceHash, rendererID: known.id, parts: [])
        let current = try XCTUnwrap(startingPoint(visible: visible)["currentWorkbench"] as? [String: Any])
        XCTAssertEqual(current["readTool"] as? String, "components_list")
        XCTAssertEqual(current["readArguments"] as? [String: String], ["viewID": known.id])
        XCTAssertNil(current["composition"])
        let foreign = ReadingWorkbenchContents(bookID: project.id, sourceHash: "other", rendererID: known.id, parts: [])
        XCTAssertNil(try startingPoint(visible: foreign)["currentWorkbench"])
        let page = try ReadingComponentDeclaration.page(known, request: .decode(Data(#"{"viewID":"known"}"#.utf8)))
        let guide = try XCTUnwrap(page["listAndTableGuide"] as? String)
        XCTAssertTrue(guide.contains("object.list") && guide.contains("object.table") && guide.contains("columns"))
    }
    func testSameRangeFollowUpKeepsScopedFactsAndReadsLiveLayoutOnDemand() async throws {
        var project = BookProject(title: "航记", originalName: "log.txt", sourceHash: "log", units: [
            .init(id: "p1", order: 1, chapter: "航记", page: 1, text: "九月初三。离开港口。"),
            .init(id: "p2", order: 2, chapter: "航记", page: 2, text: "抵达小岛。"),
            .init(id: "p3", order: 3, chapter: "航记", page: 3, text: "未选第三页。")
        ])
        project.entities = [.init(id: "harbor", typeID: "custom-site", name: "港口", evidence: [.init(unitID: "p1", quote: "离开港口。")])]
        project.events = [
            .init(id: "departure", name: "离开港口", summary: "从本港出发", placeIDs: ["harbor"], evidence: [.init(unitID: "p1", quote: "离开港口。")]),
            .init(id: "unshared", name: "未来航程", summary: "范围外资料", evidence: [.init(unitID: "p3", quote: "未选第三页。")])
        ]
        let day = try ReadingExperienceRuntime.createAnchor(sourceHash: project.sourceHash, unitID: "p1", quote: "九月初三", in: project)
        project.temporalKnowledge = .init(anchors: [day], eventMetadata: [
            .init(eventID: "departure", sourceAnchorIDs: [day.id], assertion: .inferred, explanation: "出港记在这一日的条目里。",
                recordedDay: .init(text: day.quote, sourceAnchorID: day.id, role: .occurrence))
        ])
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.chronologyTemplateID))
        let view = ViewDefinition(id: "board", title: "航记", kind: .knowledge,
            rendererID: "reading.composition", scope: "current", composition: definition)
        project.views = [view]
        var context = ReadingContext()
        context.queryRange = ReadingQueryRange(pageStart: 1, pageEnd: 2)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .range, in: project, context: context)
        var prior = ChatMessage(role: "assistant", content: "完成整理。")
        prior.readingContext = try .init(snapshot: snapshot, avoidsSpoilers: true)
        let host = ReadingHostToolAccess(viewActions: ["components_list", "component_show"], performViewAction: { name, data in
            XCTAssertEqual(name, "components_list")
            let request = try ReadingComponentDirectoryRequest.decode(data)
            XCTAssertEqual(request.viewID, view.id)
            var receipt = try ReadingComponentDeclaration.page(view, request: request)
            receipt["ok"] = true
            return try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
        }, savesWorkbenchInBackground: true)
        var query = ReadingQuerySession(snapshot: snapshot, history: [prior], loader: nil, providedDocuments: [:], project: project, hostTools: host)
        let retained = try query.followUpWorkbenchReading(question: "这天为什么标为推测？港口有哪些关联事件？", maximumBytes: 4_500)
        let wire = try XCTUnwrap(retained)
        let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [String: Any])
        let events = try XCTUnwrap(receipt["scopedEventsForReuse"] as? [[String: Any]])
        XCTAssertEqual(events.map { $0["id"] as? String }, ["departure"])
        XCTAssertEqual(events.first?["summary"] as? String, "从本港出发")
        XCTAssertEqual(events.first?["sourceUnitIDs"] as? [String], ["p1"])
        XCTAssertEqual(events.first?["dateStatus"] as? String, "从原文上下文推测在九月初三 · 年份未记")
        XCTAssertEqual(events.first?["timeExplanation"] as? String, "出港记在这一日的条目里。")
        let places = try XCTUnwrap(receipt["namedObjects"] as? [[String: String]])
        XCTAssertEqual(places, [["id": "harbor", "name": "港口", "eventLookupField": "placeID"]])
        let dateProof = try XCTUnwrap(events.first?["dateEvidence"] as? [String: String])
        XCTAssertEqual(dateProof["quote"], project.units[0].text)
        let marker = try XCTUnwrap(dateProof["answerQuote"])
        XCTAssertEqual(query.renderAnswerQuotes(marker), marker)
        try query.recordReturnedEvidence(wire)
        XCTAssertTrue(query.renderAnswerQuotes(marker).contains("/unit/p1?quote="))
        XCTAssertFalse(wire.contains("未选第三页") || wire.contains("未来航程"))
        XCTAssertNil(receipt["composition"])
        XCTAssertNil(receipt["layoutRevision"])
        XCTAssertNil(receipt["tableFieldKeysBySource"])
        let argument: [String: Any] = ["viewID": view.id]
        let detail = try await query.execute(name: "components_list", arguments: argument, maximumBytes: 12_000)
        let definitionReceipt = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(detail.utf8)) as? [String: Any])
        XCTAssertEqual(definitionReceipt["layoutRevision"] as? String, try ReadingComponentLayout.revision(view))
        XCTAssertNotNil(definitionReceipt["composition"])
        let rows = try XCTUnwrap(definitionReceipt["tableFieldKeysBySource"] as? [[String: Any]])
        XCTAssertEqual(rows.count, definition.sources.count)
        for source in definition.sources {
            let fields = rows.first { ($0["sourceID"] as? String) == source.id }?["fieldKeys"] as? [String]
            XCTAssertEqual(fields, CompositionRuntime.tableFields(for: source, types: []))
            XCTAssertTrue(fields?.contains("properties.dateText") == true)
            XCTAssertFalse(fields?.contains("evidence") == true)
        }
        let section = try await query.execute(name: "components_list", arguments: ["viewID": view.id, "section": "parts"], maximumBytes: 12_000)
        XCTAssertTrue(section.contains("\"items\""))
        let other = try ReadingQuerySnapshot.freeze(scope: .page, in: project, context: .init(unitID: "p2"))
        var unrelated = ReadingQuerySession(snapshot: other, history: [prior], loader: nil, providedDocuments: [:], project: project, hostTools: host)
        let inappropriate = try unrelated.followUpWorkbenchReading(question: "现在说哪个事件？", maximumBytes: 4_500)
        XCTAssertNil(inappropriate)
    }

    func testRelationBindingsUseLiveScopedEvidenceWithoutExposingQuotes() throws {
        let passage = Evidence(unitID: "p1", quote: "岸边记录到两株树。")
        let later = Evidence(unitID: "p2", quote: "未分享的样地记录。")
        var project = BookProject(title: "观察记录", originalName: "field.txt", sourceHash: "field", units: [
            .init(id: passage.unitID, order: 1, chapter: "记录", page: 1, text: passage.quote),
            .init(id: later.unitID, order: 2, chapter: "记录", page: 2, text: later.quote)
        ])
        project.entities = [
            .init(id: "site", typeID: "site-type", name: "样地", evidence: [passage]),
            .init(id: "trees", typeID: "observation-type", name: "树", evidence: [passage]),
            .init(id: "hidden-object", typeID: "observation-type", name: "另一个样地", evidence: [later])
        ]
        project.relations = [
            .init(id: "admitted", fromID: "site", toID: "trees", label: "现场记录", evidence: [passage]),
            .init(id: "partly-hidden", fromID: "site", toID: "trees", label: "跨页记录", evidence: [passage, later]),
            .init(id: "hidden-endpoint", fromID: "site", toID: "hidden-object", label: "外部关联", evidence: [passage]),
            .init(id: "unverified", fromID: "site", toID: "trees", label: "无出处", evidence: [])
        ]
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.chronologyTemplateID))
        let view = ViewDefinition(id: "field-board", title: "样地记录", kind: .knowledge,
            rendererID: "reading.composition", scope: "current", composition: definition)
        let request = try ReadingComponentDirectoryRequest.decode(canonical(["viewID": view.id]))
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: project, context: .init(unitID: passage.unitID))
        let base = try ReadingComponentDeclaration.page(view, request: request)
        var first = base
        try ReadingComponentDeclaration.addScopedRelationBindings(to: &first, view: view, project: project, snapshot: snapshot, maximumBytes: 8_000)
        let reuse = try XCTUnwrap(first["scopedRelationBindings"] as? [String: Any])
        XCTAssertEqual(reuse["total"] as? Int, 1)
        XCTAssertEqual(reuse["returned"] as? Int, 1)
        XCTAssertEqual(reuse["partial"] as? Bool, false)
        XCTAssertEqual(reuse["endpointNames"] as? [String: String], ["site": "本段关联对象", "trees": "树"])
        let groups = try XCTUnwrap(reuse["groups"] as? [[String: Any]])
        XCTAssertEqual(groups.first?["label"] as? String, "现场记录")
        XCTAssertEqual(groups.first?["links"] as? [[String: String]], [["id": "admitted", "fromID": "site", "toID": "trees"]])
        let text = String(decoding: try canonical(first), as: UTF8.self)
        XCTAssertFalse(text.contains(passage.quote) || text.contains(later.quote) || text.contains("hidden-object"))

        project.relations[0].label = "读者修正"
        var latest = base
        try ReadingComponentDeclaration.addScopedRelationBindings(to: &latest, view: view, project: project, snapshot: snapshot)
        XCTAssertEqual(latest["layoutRevision"] as? String, first["layoutRevision"] as? String)
        let latestText = String(decoding: try canonical(latest), as: UTF8.self)
        XCTAssertTrue(latestText.contains("读者修正"))
        XCTAssertFalse(latestText.contains("现场记录"))

        let newScope = try ReadingQuerySnapshot.freeze(scope: .page, in: project, context: .init(unitID: later.unitID))
        latest = base
        try ReadingComponentDeclaration.addScopedRelationBindings(to: &latest, view: view, project: project, snapshot: newScope)
        XCTAssertNil(latest["scopedRelationBindings"])
        try ReadingComponentDeclaration.addScopedRelationBindings(to: &latest, view: view, project: project, snapshot: snapshot, maximumBytes: 100)
        XCTAssertEqual(try canonical(base), try canonical(latest))
    }

    func testNamedWorkbenchReadsItsSavedIdentityWithoutFetchingLayout() throws {
        let unit = SourceUnit(id: "p1", order: 1, chapter: "行程", page: 1, text: "在码头出发。")
        var book = BookProject(title: "行程笔记", originalName: "journey.txt", sourceHash: "journey", units: [unit])
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.chronologyTemplateID))
        let first = ViewDefinition(id: "first", title: "路线复盘", kind: .knowledge, rendererID: "reading.composition",
                                   scope: "current", composition: definition)
        let named = ViewDefinition(id: "named", title: "沿途见闻", kind: .knowledge, rendererID: "reading.composition",
                                   scope: "current", composition: definition)
        book.views = [first, named]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: unit.id))
        let host = ReadingHostToolAccess(viewActions: ["components_list", "component_show"],
            performViewAction: { _, _ in
                XCTFail("阅读摘要不应调用现场布局")
                throw CancellationError()
            }, savesWorkbenchInBackground: true)
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:],
                                        project: book, hostTools: host)
        let prepared = try query.followUpWorkbenchReading(question: "请在「沿途见闻」看下当时发生了什么。", maximumBytes: 4_500)
        let receipt = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(XCTUnwrap(prepared).utf8)) as? [String: Any])
        XCTAssertEqual(receipt["viewID"] as? String, named.id)
        XCTAssertNil(receipt["layoutRevision"])
        XCTAssertNil(receipt["composition"])
        let ambiguous = try query.followUpWorkbenchReading(question: "比较「路线复盘」和「沿途见闻」。", maximumBytes: 4_500)
        XCTAssertNil(ambiguous)
        let absent = try query.followUpWorkbenchReading(question: "整理一下码头见闻。", maximumBytes: 4_500)
        XCTAssertNil(absent)
    }

    func testPartialRelationPreviewKeepsEveryReturnedEndpointName() throws {
        let evidence = Evidence(unitID: "u1", quote: "这里是已保存关系的依据。")
        var book = BookProject(title: "调查记录", originalName: "survey.txt", sourceHash: "survey", units: [
            .init(id: evidence.unitID, order: 0, chapter: "记录", page: 1, text: evidence.quote)
        ])
        let idPrefix = "point-" + String(repeating: "x", count: 32)
        let nameSuffix = String(repeating: "原名可区分", count: 5)
        book.entities = (0..<23).map { index in
            let name = "观测点\(index) · " + nameSuffix
            return KnowledgeEntity(id: idPrefix + String(index), typeID: "observation", name: name,
                                   evidence: [.init(unitID: evidence.unitID, quote: name)])
        }
        book.units[0].text += "\n" + book.entities.map(\.name).joined(separator: "\n")
        let origin = try XCTUnwrap(book.entities.first)
        book.relations = book.entities.dropFirst().enumerated().map { index, entity in
            KnowledgeRelation(id: "rel-\(index)", fromID: origin.id, toID: entity.id, label: "相邻候选 \(index)", evidence: [evidence])
        }
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.chronologyTemplateID))
        let view = ViewDefinition(id: "survey-board", title: "调查", kind: .knowledge, rendererID: "reading.composition",
                                  scope: "current", composition: definition)
        let request = try ReadingComponentDirectoryRequest.decode(canonical(["viewID": view.id]))
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: evidence.unitID))
        var page = try ReadingComponentDeclaration.page(view, request: request)
        let cap = try canonical(page).count + 1_950
        try ReadingComponentDeclaration.addScopedRelationBindings(to: &page, view: view, project: book, snapshot: scope, maximumBytes: cap)
        let directory = try XCTUnwrap(page["scopedRelationBindings"] as? [String: Any])
        let groups = try XCTUnwrap(directory["groups"] as? [[String: Any]])
        let ids = Set(groups.flatMap { ($0["links"] as? [[String: String]] ?? []).flatMap {
            [$0["fromID"], $0["toID"]].compactMap { $0 }
        } })
        XCTAssertTrue(ids.count > 1)
        XCTAssertEqual(directory["partial"] as? Bool, true)
        XCTAssertEqual(directory["total"] as? Int, 22)
        XCTAssertEqual(directory["endpointNames"] as? [String: String],
                       Dictionary(uniqueKeysWithValues: book.entities.filter { ids.contains($0.id) }.map { ($0.id, $0.name) }))
        XCTAssertTrue(try canonical(page).count <= cap)
    }

    private func formMessages(_ group: String, value: [String: Any]? = nil) throws -> [[String: Any]] {
        let result = value ?? ["ok": true, "group": group, "schema": ["type": "object", "properties": [:]]]
        return [["role": "assistant", "tool_calls": [["id": "form", "type": "function", "function": ["name": "capabilities_list", "arguments": String(decoding: try canonical(["schemaFor": group]), as: UTF8.self)]]]],
                ["role": "tool", "tool_call_id": "form", "content": String(decoding: try canonical(result), as: UTF8.self)]]
    }
    private func tool(_ name: String, in tools: [[String: Any]]) throws -> [String: Any] {
        try XCTUnwrap(tools.first { ($0["function"] as? [String: Any])?["name"] as? String == name })
    }
    func testSavedPlaceFeedbackExposesOnlyTheFocusedFormBeforeDirectoryDiscovery() throws {
        let original = ReadingProposalSchemas.schemas(names: ["knowledge_changes_propose"])
        let prior = ReadingComponentExposure.schemas(original, discovery: .init())
        let receipt: [String: Any] = ["ok": true, "saved": true, "boundContent": ["eventPlaceReview": ["count": 1]]]
        let transcript: [[String: Any]] = [
            ["role": "assistant", "tool_calls": [["id": "save", "function": ["name": "component_show", "arguments": "{}"]]]],
            ["role": "tool", "tool_call_id": "save", "content": String(decoding: try canonical(receipt), as: UTF8.self)]
        ]
        let exposed = ReadingComponentExposure.schemas(original, discovery: ReadingComponentExposure.discovery(in: transcript))
        let payload = String(decoding: try canonical(exposed), as: UTF8.self)
        XCTAssertTrue(payload.contains("eventPlaceLinks"))
        XCTAssertFalse(payload.contains("spellingMatches"))
        XCTAssertFalse(payload.contains("newEventIDs"))
        XCTAssertFalse(String(decoding: try canonical(prior), as: UTF8.self).contains("eventPlaceLinks"))
        XCTAssertTrue(ReadingComponentExposure.schemas([], discovery: .init(offeredEventPlaceLinks: true)).isEmpty)

        var variant = transcript
        variant[1]["content"] = String(decoding: try canonical(["ok": true, "boundContent": ["eventPlaceReview": ["count": 1, "needsSpellingReview": true]]]), as: UTF8.self)
        let discovered = ReadingComponentExposure.discovery(in: variant)
        XCTAssertTrue(String(decoding: try canonical(ReadingComponentExposure.schemas(original, discovery: discovered)), as: UTF8.self).contains("spellingMatches"))
        XCTAssertFalse(String(decoding: try canonical(original), as: UTF8.self).contains("spellingMatches"))
    }
    func testCalendarDraftOffersOrdinaryWritersOnlyTheUsefulFieldsAndKeepsFullDiscovery() throws {
        let original = ReadingProposalSchemas.schemas(names: ["knowledge_changes_propose", "graph_changes_propose"])
        let compact = ReadingComponentExposure.schemas(original, discovery: .init())
        let dated = ReadingComponentExposure.schemas(original, discovery: .init(offeredCalendarForm: true))
        func knowledge(in tools: [[String: Any]]) throws -> [String: Any] {
            let function = try XCTUnwrap(try tool("knowledge_changes_propose", in: tools)["function"] as? [String: Any])
            let fields = try XCTUnwrap((function["parameters"] as? [String: Any])?["properties"] as? [String: Any])
            let groups = try XCTUnwrap((fields["batch"] as? [String: Any])?["properties"] as? [String: Any])
            return try XCTUnwrap(groups["knowledge"] as? [String: Any])
        }
        let form = try knowledge(in: dated)
        let fields = try XCTUnwrap(form["properties"] as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["newEventIDs", "events", "anchors", "eventMetadata", "newEntityIDs", "entities", "participations", "types", "relations"])
        XCTAssertEqual(form["additionalProperties"] as? Bool, true)
        let participation = try XCTUnwrap((fields["participations"] as? [String: Any])?["items"] as? [String: Any])
        let roleFields = try XCTUnwrap(participation["properties"] as? [String: Any])
        XCTAssertNotNil(roleFields["role"])
        XCTAssertNil(roleFields["extent"])
        XCTAssertEqual(participation["additionalProperties"] as? Bool, true)
        let entity = try XCTUnwrap((fields["entities"] as? [String: Any])?["items"] as? [String: Any])
        let entityFields = try XCTUnwrap(entity["properties"] as? [String: Any])
        XCTAssertNotNil(entityFields["evidence"])
        XCTAssertNotNil(entityFields["create"])
        XCTAssertNil(entityFields["latitude"])
        XCTAssertEqual(try canonical(tool("graph_changes_propose", in: dated)), try canonical(tool("graph_changes_propose", in: compact)))
        let basic = try knowledge(in: ReadingComponentExposure.schemas(original, discovery: .init(offeredKnowledgeForm: true)))
        let basicFields = try XCTUnwrap(basic["properties"] as? [String: Any])
        XCTAssertEqual(Set(basicFields.keys), ["types", "entities", "events", "relations", "anchors"])
        XCTAssertEqual(basic["additionalProperties"] as? Bool, true)
        let graph = ReadingComponentExposure.schemas(original, discovery: .init(offeredRelationForm: true))
        let relationForm = try knowledge(in: graph)
        let relationFields = try XCTUnwrap(relationForm["properties"] as? [String: Any])
        XCTAssertEqual(Set(relationFields.keys), ["relations"])
        XCTAssertEqual(relationForm["additionalProperties"] as? Bool, true)
        XCTAssertEqual(try canonical(relationFields), try canonical(basicFields.filter { $0.key == "relations" }))
        XCTAssertEqual(try canonical(tool("graph_changes_propose", in: graph)), try canonical(tool("graph_changes_propose", in: compact)))
        let restored = ReadingComponentExposure.schemas(original, discovery: .init(forms: ["knowledge"], offeredCalendarForm: true))
        XCTAssertEqual(try canonical(knowledge(in: restored)), try canonical(knowledge(in: original)))
        XCTAssertTrue(ReadingComponentExposure.schemas([], discovery: .init(offeredCalendarForm: true)).isEmpty)
    }

    func testProposalFormsAreIndependentAndRestoreTheExactCanonicalTool() throws {
        let original = ReadingProposalSchemas.schemas(names: ReadingQueryToolCatalog.proposalNames)
        let before = try canonical(original)
        let compact = ReadingComponentExposure.schemas(original, messages: [], preferences: .init(interaction: .functional))
        XCTAssertLessThan(try canonical(compact).count, before.count / 4)
        for name in ReadingQueryToolCatalog.proposalNames {
            let group = try XCTUnwrap(ReadingProposalTools.group(for: name)).rawValue
            let restored = ReadingComponentExposure.schemas(original, messages: try formMessages(group), preferences: .init(interaction: .functional))
            XCTAssertEqual(try canonical(tool(name, in: restored)), try canonical(tool(name, in: original)))
            for other in ReadingQueryToolCatalog.proposalNames where other != name {
                XCTAssertEqual(try canonical(tool(other, in: restored)), try canonical(tool(other, in: compact)))
            }
            let base = try tool(name, in: original)["function"] as! [String: Any]
            let staged = try tool(name, in: compact)["function"] as! [String: Any]
            XCTAssertEqual(base["name"] as? String, staged["name"] as? String)
            let baseParameters = base["parameters"] as! [String: Any], stagedParameters = staged["parameters"] as! [String: Any]
            XCTAssertEqual(try canonical(baseParameters["required"]!), try canonical(stagedParameters["required"]!))
            let baseProperties = baseParameters["properties"] as! [String: Any], stagedProperties = stagedParameters["properties"] as! [String: Any]
            XCTAssertEqual(Set(baseProperties.keys), Set(stagedProperties.keys))
        }
        XCTAssertEqual(try canonical(original), before)
    }
    func testFormExposureNeedsAnActualMatchingToolReceiptAndNeverAddsPermission() throws {
        let original = ReadingProposalSchemas.schemas(names: ["knowledge_changes_propose", "graph_changes_propose"])
        let compact = try canonical(ReadingComponentExposure.schemas(original, messages: [], preferences: .init(interaction: .functional)))
        for row: [String: Any] in [["ok": false, "group": "knowledge", "schema": ["type": "object", "properties": [:]]],
                                  ["ok": true, "group": "graph", "schema": ["type": "object", "properties": [:]]],
                                  ["ok": true, "group": "knowledge"],
                                  ["ok": true, "group": "knowledge", "schema": "not a form"]] {
            XCTAssertEqual(try canonical(ReadingComponentExposure.schemas(original, messages: try formMessages("knowledge", value: row), preferences: .init(interaction: .functional))), compact)
        }
        let valid = try formMessages("knowledge")
        var wrongID = valid; wrongID[1]["tool_call_id"] = "different"
        var wrongRole = valid; wrongRole[0]["role"] = "user"
        var wrongName = valid; wrongName[0]["tool_calls"] = [["id": "form", "function": ["name": "source_read", "arguments": "{\"schemaFor\":\"knowledge\"}"]]]
        for rows in [wrongID, wrongRole, wrongName, Array(valid.suffix(1)), [["role": "user", "content": String(decoding: try canonical(valid), as: UTF8.self)]]] {
            XCTAssertEqual(try canonical(ReadingComponentExposure.schemas(original, messages: rows, preferences: .init(interaction: .functional))), compact)
        }
        XCTAssertEqual(ReadingComponentExposure.schemas([], messages: valid, preferences: .init(interaction: .functional)).count, 0)
        let graphOnly = [try tool("graph_changes_propose", in: original)]
        XCTAssertEqual(ReadingComponentExposure.schemas(graphOnly, messages: valid, preferences: .init(interaction: .functional)).count, 1)
        XCTAssertEqual(try canonical(ReadingComponentExposure.schemas(original, messages: [], preferences: .init(interaction: .functional))), compact)
    }

    func testFieldSpecificFormDoesNotExpandTheFullToolOrGrantOtherCapabilities() async throws {
        let book = BookProject(title: "地方志", originalName: "book.txt", sourceHash: "field", units: [
            .init(id: "p", order: 0, chapter: "一", text: "渡河后继续向北。")
        ])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let access = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { _, _ in Data() })
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, proposalAccess: access)
        let selected = try await query.execute(name: "capabilities_list", arguments: ["schemaFor": "knowledge", "fields": ["relations"]],
                                               maximumBytes: 64_000)
        let whole = try await query.execute(name: "capabilities_list", arguments: ["schemaFor": "knowledge"], maximumBytes: 64_000)
        let form = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(selected.utf8)) as? [String: Any])
        let fields = try XCTUnwrap((form["schema"] as? [String: Any])?["properties"] as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["relations"])
        XCTAssertEqual(form["schemaPartial"] as? Bool, true)
        XCTAssertLessThan(selected.utf8.count * 3, whole.utf8.count)
        let discovered = ReadingComponentExposure.discovery(in: try formMessages("knowledge", value: form))
        XCTAssertFalse(discovered.forms.contains("knowledge"))
        let available = ReadingProposalSchemas.schemas(names: ["knowledge_changes_propose"])
        let wholeReceipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(whole.utf8)) as? [String: Any])
        let original = try formMessages("knowledge", value: wholeReceipt)
        let referenced = try ReadingComponentExposure.referencingProposalForms(in: original, tools: available)
        let bytes = try XCTUnwrap((referenced[1]["content"] as? String)?.data(using: .utf8))
        let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let difference = try XCTUnwrap((receipt["schema"] as? [String: Any])?["properties"] as? [String: Any])
        XCTAssertEqual(receipt["schemaFromTool"] as? String, "knowledge_changes_propose")
        XCTAssertEqual(Set(difference.keys), ["eventPlaceLinks"])
        XCTAssertEqual(try canonical(receipt["referenceGuide"]!), try canonical(wholeReceipt["referenceGuide"]!))
        XCTAssertEqual(try canonical(difference["eventPlaceLinks"]!),
                       try canonical(ReadingProposalSchemas.eventPlaceLinks(includeSpelling: true)))
        XCTAssertLessThan(bytes.count * 3, whole.utf8.count)
        let partial = try formMessages("knowledge", value: form)
        XCTAssertEqual(try canonical(ReadingComponentExposure.referencingProposalForms(in: partial, tools: available)), try canonical(partial))
        XCTAssertEqual(try canonical(ReadingComponentExposure.referencingProposalForms(in: original, tools: [])), try canonical(original))
        do {
            _ = try await query.execute(name: "capabilities_list", arguments: ["schemaFor": "composition", "fields": ["parts"]],
                                        maximumBytes: 64_000)
            XCTFail("Selected forms must not grant a host action.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("未加载"))
        }
    }
    func testFunctionalFormDiscoveryThenSubmissionStillUsesCanonicalValidation() async throws {
        var book = BookProject(title: "读书疑问", originalName: "text.txt", sourceHash: "fixture", units: [SourceUnit(id: "u1", order: 0, chapter: "一", page: 1, text: "两人相遇。")])
        PluginEngine.seed(&book)
        let recorder = FormSubmissionRecorder()
        let proposals = ReadingProposalToolAccess(proposalTools: ["document_changes_propose"], prepare: { name, data in
            let batch = try ReadingProposalTools.decode(name: name, arguments: data)
            await recorder.record(batch.documents?.create?.count ?? 0)
            return Data(#"{"ok":true,"status":"success","applied":true,"message":"已保存读者疑问"}"#.utf8)
        })
        var round = 0
        _ = try await ReadingAnswerEngine.run(question: "把我的疑问‘为什么如此’记入笔记，不作原文结论。", project: book, settings: .init(model: "fixture", maxOutputTokens: 6000), documents: [:], context: .init(unitID: "u1", page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil, operationLimit: 200_000, remainingRequests: 4, proposalAccess: proposals, preferences: .init(interaction: .functional)) { messages, tools, _, _ in
            round += 1
            let function = try self.tool("document_changes_propose", in: tools)["function"] as! [String: Any]
            let parameters = function["parameters"] as! [String: Any], properties = parameters["properties"] as! [String: Any]
            let batch = properties["batch"] as! [String: Any], groups = batch["properties"] as! [String: Any], form = groups["documents"] as! [String: Any]
            if round == 1 {
                XCTAssertNil(form["properties"])
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: "discover", type: "function", function: .init(name: "capabilities_list", arguments: #"{"schemaFor":"documents"}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            if round == 2 {
                XCTAssertNotNil(form["properties"])
                let content = try XCTUnwrap(messages.first { $0["tool_call_id"] as? String == "discover" }?["content"] as? String)
                let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
                XCTAssertEqual(receipt["schemaFromTool"] as? String, "document_changes_propose")
                XCTAssertEqual(receipt["toolArgumentPath"] as? String, "/batch/documents")
                XCTAssertNil(receipt["schema"])
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: "save", type: "function", function: .init(name: "document_changes_propose", arguments: #"{"batch":{"documents":{"create":[{"clientID":"question-note","title":"我的疑问","markdown":"为什么如此？"}]}}}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            return .init(message: .init(role: "assistant", content: "疑问已记下。", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
        }
        let count = await recorder.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(round, 3)
    }
    func testFailedBusyIncompleteAndMalformedDirectoriesDoNotUnlockDescription() throws {
        for value: [String: Any] in [["ok": false, "status": "success", "components": []], ["ok": true, "status": "busy", "components": []],
                                    ["ok": true, "components": []], ["ok": true, "status": "success"], ["ok": true, "status": "success", "components": "not a directory"]] {
            XCTAssertNil(try properties(ReadingComponentExposure.schemas(full, messages: try messages(value), preferences: .init()))["composition"])
        }
        var malformed = try messages(); malformed[1]["content"] = "not json"
        XCTAssertNil(try properties(ReadingComponentExposure.schemas(full, messages: malformed, preferences: .init()))["composition"])
    }
    func testUserSourceTextAndUnmatchedToolResultsDoNotPretendToBeDiscovery() throws {
        var wrongID = try messages(); wrongID[1]["tool_call_id"] = "other"
        var wrongRole = try messages(); wrongRole[0]["role"] = "user"
        var wrongTool = try messages(); wrongTool[0]["tool_calls"] = [["id": "directory", "function": ["name": "source_read"]]]
        let text: [[String: Any]] = [["role": "user", "content": String(decoding: try canonical(messages()), as: UTF8.self)]]
        for value in [wrongID, wrongRole, wrongTool, text, Array(try messages().suffix(1))] {
            XCTAssertNil(try properties(ReadingComponentExposure.schemas(full, messages: value, preferences: .init()))["composition"])
        }
    }
    func testDescriptionsDoNotGrantMissingToolsOrCarryDiscoveryAcrossQuestions() throws {
        let onlyDirectory = Array(full.prefix(1))
        XCTAssertEqual(try canonical(ReadingComponentExposure.schemas(onlyDirectory, messages: try messages(), preferences: .init())), try canonical(onlyDirectory))
        XCTAssertEqual(ReadingComponentExposure.schemas([], messages: try messages(), preferences: .init()).count, 0)
        _ = ReadingComponentExposure.schemas(full, messages: try messages(), preferences: .init())
        XCTAssertNil(try properties(ReadingComponentExposure.schemas(full, messages: [], preferences: .init()))["composition"])
    }
    func testBothReadingVoicesUseSameDiscoveryAndAllOtherToolsStayUnchanged() throws {
        let source = ReadingQueryToolCatalog.function("source_read", "read allowed source", ["id": ["type": "string"]])
        let tools = [source] + full
        for style in [ReadingAnswerStyle.mentor, .research] {
            let result = ReadingComponentExposure.schemas(tools, messages: [], preferences: .init(style: style))
            XCTAssertEqual(try canonical(result[0]), try canonical(source))
            XCTAssertNil(try properties(result)["composition"])
        }
    }
    func testReadingWithoutAnInteractiveHostDoesNotAdvertiseDisplayActions() async throws {
        let book = BookProject(title: "本地阅读", originalName: "text.txt", sourceHash: "fixture",
            units: [SourceUnit(id: "u1", order: 0, chapter: "一", page: 1, text: "一段原文。")])
        for style in [ReadingAnswerStyle.mentor, .research] {
            _ = try await ReadingAnswerEngine.run(question: "解释这段话", project: book, settings: .init(model: "fixture", maxOutputTokens: 6000),
                documents: [:], context: .init(unitID: "u1", page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false,
                documentIDs: [], loader: nil, operationLimit: 200_000, remainingRequests: 2, preferences: .init(style: style)) { _, tools, _, _ in
                let names = Set(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
                XCTAssertTrue(names.isDisjoint(with: ReadingQueryToolCatalog.viewNames))
                XCTAssertFalse(names.contains("workspace_context_get")); XCTAssertFalse(names.contains("visible_objects_list"))
                return .init(message: .init(role: "assistant", content: "这是本段的意思。", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
            }
        }
    }
    func testEngineRevealsCompositionAfterRealDirectoryReceiptInSameTask() async throws {
        var book = BookProject(title: "对照", originalName: "text.txt", sourceHash: "fixture", units: [SourceUnit(id: "u1", order: 0, chapter: "一", page: 1, text: "两人相遇。")])
        PluginEngine.seed(&book)
        let host = ReadingHostToolAccess(viewActions: ["components_list", "component_show"], performViewAction: { name, _ in
            if name == "components_list" { return Data(#"{"ok":true,"status":"success","components":[{"id":"reading.composition"}],"views":[]}"#.utf8) }
            return Data(#"{"ok":true,"status":"success","opened":true,"created":true,"analysisCreated":false,"viewID":"new-view","rendererID":"reading.composition","componentTitle":"对照","confirmationOnly":true}"#.utf8)
        })
        var round = 0
        let result = try await ReadingAnswerEngine.run(question: "现在换成可交互的组合视图", project: book, settings: .init(model: "fixture", maxOutputTokens: 6000), documents: [:], context: .init(unitID: "u1", page: 1), scope: .page, history: [.init(role: "user", content: "刚才读过这段")], memory: nil, memoryEnabled: false, documentIDs: [], loader: nil, operationLimit: 200_000, remainingRequests: 4, hostTools: host) { _, tools, _, _ in
            round += 1
            if round == 1 {
                XCTAssertNil(try self.properties(tools)["composition"])
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: "directory", type: "function", function: .init(name: "components_list", arguments: "{}"))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            XCTAssertNotNil(try self.properties(tools)["composition"])
            let arguments = #"{"componentID":"reading.composition","confirmationOnly":true,"composition":{"sources":[{"id":"people","collection":"objects"},{"id":"text","collection":"evidence"}],"parts":[{"id":"list","primitive":"object.list","sourceID":"people"},{"id":"excerpt","primitive":"source.excerpt","sourceID":"text"}],"layout":[{"id":"tabs","kind":"tabs","children":["a","b"]},{"id":"a","kind":"part","partID":"list"},{"id":"b","kind":"part","partID":"excerpt"}],"rootID":"tabs"}}"#
            return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: "show", type: "function", function: .init(name: "component_show", arguments: arguments))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
        }
        XCTAssertEqual(round, 2)
        XCTAssertFalse(result.message.content.isEmpty)
    }
}

private actor FormSubmissionRecorder {
    var count = 0
    func record(_ value: Int) { count += value }
}
