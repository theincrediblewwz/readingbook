import Foundation
import XCTest
@testable import ReadingCore

private actor BackgroundLayoutHost {
    private(set) var saved: [ReadingComponentRequest] = []

    func show(_ data: Data, in project: BookProject) throws -> Data {
        let request = try ReadingComponentRequest.decode(data)
        try request.validateProgressReferences(in: project)
        saved.append(request)
        return Data(#"{"ok":true,"status":"success","saved":true,"presentationDeferred":true,"opened":false,"analysisCreated":false,"rendererID":"reading.composition","viewID":"workbench","componentTitle":"渡江进程"}"#.utf8)
    }
}

final class ReadingBackgroundLayoutTests: XCTestCase {
    private func fixture() -> BookProject {
        let local = SourceUnit(id: "local", order: 0, chapter: "第一章", page: 1, text: "队伍启程，后在渡口会合。")
        let hidden = SourceUnit(id: "other", order: 1, chapter: "第二章", page: 2, text: "未分享的事件叙述。")
        var book = BookProject(title: "进程回归", originalName: "book.txt", sourceHash: "scope", units: [local, hidden])
        PluginEngine.seed(&book)
        book.events = [
            .init(id: "start", name: "启程", evidence: [.init(unitID: local.id, quote: "队伍启程")]),
            .init(id: "end", name: "会合", evidence: [.init(unitID: local.id, quote: "在渡口会合")]),
            .init(id: "secret", name: "未分享的事件", evidence: [.init(unitID: hidden.id, quote: hidden.text)])
        ]
        return book
    }

    func testBackgroundResultOriginSurvivesRoundTripAndRecognizesEarlierAnswers() throws {
        let book = fixture()
        let context = ReadingContext(unitID: "local")
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: context)
        let navigation = try ReadingAnswerWorkbenchNavigation(rendererID: "workbench", snapshot: snapshot, context: context)
        for isBackground in [true, false] {
            var answer = ChatMessage(role: "assistant", content: "工作台已保存。")
            navigation.attach(to: &answer, savedInBackground: isBackground)
            let data = try JSONEncoder().encode(answer)
            var restored = try JSONDecoder().decode(ChatMessage.self, from: data)
            restored.content = "已编辑答复。"
            XCTAssertEqual(restored.pendingWorkbench?.isBackgroundResult(in: restored), isBackground)

            var earlier = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var entry = try XCTUnwrap(earlier["pendingWorkbench"] as? [String: Any])
            entry.removeValue(forKey: "presentation")
            earlier["pendingWorkbench"] = entry
            let legacy = try JSONDecoder().decode(ChatMessage.self, from: JSONSerialization.data(withJSONObject: earlier))
            XCTAssertEqual(legacy.pendingWorkbench?.isBackgroundResult(in: legacy), isBackground)
            XCTAssertEqual(try legacy.pendingWorkbench?.source.restore(in: book).unitIDs, ["local"])
        }
    }

    func testAppendedScopeLinkUsesOnlyThisGrantsNewRecordsAndKeepsTheRenderer() throws {
        var book = fixture()
        let renderer = "existing-workbench"
        let composition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        book.views.append(ViewDefinition(id: renderer, title: "原工作台", kind: .knowledge, composition: composition))
        let previous = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "local"))
        var context = ReadingContext(unitID: "local", page: 1)
        context.queryRange = .init(pageStart: 1, pageEnd: 2)
        let extended = try ReadingQuerySnapshot.freeze(scope: .range, in: book, context: context)
        book.controlledChanges = ControlledChangeState()
        book.controlledChanges?.receipts = [ControlledChangeReceipt(operationID: "added", originBookID: book.id, digest: "digest",
            grantID: "this-turn", createdAt: Date(), undoneAt: nil, idMap: [:], groups: [.knowledge],
            patches: [.init(collection: .events, id: "secret", before: nil, after: Data([1]))], documents: [])]

        func answer(grant: String, scope: ReadingQuerySnapshot) -> ChatMessage {
            var answer = ChatMessage(role: "assistant", content: "已核对。")
            ReadingAnswerWorkbenchNavigation.attachAppendedScope(to: &answer, rendererID: renderer, previous: previous,
                snapshot: scope, context: context, grantID: grant, in: book)
            return answer
        }

        XCTAssertNil(answer(grant: "earlier-turn", scope: extended).pendingWorkbench)
        XCTAssertNil(answer(grant: "this-turn", scope: previous).pendingWorkbench)
        let result = answer(grant: "this-turn", scope: extended)
        let target = try XCTUnwrap(result.pendingWorkbench)
        XCTAssertEqual(target.rendererID, renderer)
        XCTAssertEqual(try target.source.restore(in: book).unitIDs, ["local", "other"])
        XCTAssertFalse(target.isBackgroundResult(in: result))
        XCTAssertTrue(result.content.contains("在同一工作台查看本次整理范围"))
        XCTAssertEqual(target.removingAttachedFooter(from: result), "已核对。")

        book.controlledChanges?.receipts[0].undoneAt = Date()
        XCTAssertNil(answer(grant: "this-turn", scope: extended).pendingWorkbench)
    }

    func testShortWholeBookPreloadsOnlyForFreshAuthorizedBackgroundReading() async throws {
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in throw CancellationError() },
            savesWorkbenchInBackground: true)
        let proposals = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { _, _ in throw CancellationError() })
        var short = fixture()
        short.events = []
        short.units[0].text = "The first witness spoke."
        short.units[1].text = "The second source disagrees."
        var long = short
        long.units[0].text += String(repeating: "More text. ", count: 4_000)
        for (book, history, shouldPreload) in [(short, [], true), (long, [], false),
            (short, [ChatMessage(role: "assistant", content: "此前问答")], false)] {
            _ = try await ReadingAnswerEngine.run(question: "请做能对照两种说法的工作台。", project: book,
                settings: .init(model: "offline", maxOutputTokens: 1024, contextWindowTokens: 128_000), documents: [:],
                context: .init(unitID: "local"), scope: .book, history: history, memory: nil, memoryEnabled: false,
                documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 5, hostTools: access,
                proposalAccess: proposals, preferences: .init(interaction: .functional)) { messages, _, _, _ in
                    let text = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                    XCTAssertEqual(text.contains("The first witness spoke."), shouldPreload)
                    XCTAssertEqual(text.contains("The second source disagrees."), shouldPreload)
                    XCTAssertEqual(text.contains("【原文 [unit:other]｜本范围完整】"), shouldPreload)
                    return .init(message: .init(role: "assistant", content: "已检查可用范围。", refusal: nil,
                        tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 40)
                }
        }
    }

    func testInterruptedLayoutRetriesSameDraftAndKeepsSuccessfulWorkbench() async throws {
        let book = fixture(), host = BackgroundLayoutHost()
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "local"))
        let scoped = try ReadingComponentProjection.project(scope, in: book)
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, data in
            try await host.show(data, in: scoped)
        }, savesWorkbenchInBackground: true)
        let groups = [TimelineProgressGroup(id: "first", title: "启程", eventIDs: ["start"]),
                      TimelineProgressGroup(id: "next", title: "会合", eventIDs: ["start"])]
        var originalDraftID: String?
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "后台用地图和时间轴呈现渡江进程。", project: book,
            settings: .init(model: "offline", maxOutputTokens: 1600, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "local"), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 128_000, remainingRequests: 6, hostTools: access, preferences: .init(interaction: .functional)) { messages, tools, _, finalOnly in
                requests += 1
                switch requests {
                case 1:
                    let draft = ReadingComponentRequest(componentID: "reading.composition", title: "渡江进程",
                        templateID: ReadingWorkbench.timeMapTemplateID, progressGroups: groups)
                    return self.call("component_show", data: try JSONEncoder().encode(draft), number: requests)
                case 2:
                    let receipt = try XCTUnwrap(messages.last?["content"] as? String)
                    let row = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any])
                    let repair = try XCTUnwrap(row["repair"] as? [String: Any])
                    originalDraftID = try XCTUnwrap(repair["draftID"] as? String)
                    XCTAssertTrue((row["compositionIssues"] as? [[String: Any]])?.contains {
                        $0["path"] as? String == "/progressGroups/1/eventIDs/0"
                    } == true)
                    throw ProviderClient.Interrupted(code: .timedOut, reservedTokens: 5_000)
                case 3:
                    let input = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                    let draftID = try XCTUnwrap(originalDraftID)
                    XCTAssertFalse(finalOnly)
                    XCTAssertTrue(input.contains("从未完成的工作台布局继续"))
                    XCTAssertTrue(input.contains(draftID))
                    XCTAssertTrue(input.replacingOccurrences(of: #"\/"#, with: "/").contains("/progressGroups/1/eventIDs/0"))
                    XCTAssertFalse(input.contains("未分享的事件"))
                    XCTAssertTrue(tools.contains { ($0["function"] as? [String: Any])?["name"] as? String == "tool_draft_repair" })
                    let repair: [String: Any] = ["draftID": draftID, "edits": [
                        ["operation": "set", "path": "/progressGroups/1/eventIDs/0", "value": "end"]]]
                    return self.call("tool_draft_repair", data: try JSONSerialization.data(withJSONObject: repair), number: requests)
                case 4:
                    XCTAssertTrue((messages.last?["content"] as? String)?.contains("presentationDeferred") == true)
                    throw URLError(.networkConnectionLost)
                default:
                    XCTFail("The saved view must not trigger a third layout request.")
                    throw CancellationError()
                }
            }
        let saved = await host.saved
        XCTAssertEqual(requests, 4)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.progressGroups, [groups[0], .init(id: "next", title: "会合", eventIDs: ["end"])])
        XCTAssertTrue(result.message.content.contains("已在后台保存"))
        XCTAssertTrue(result.diagnostics.notices.contains { $0.contains("从已保存资料或待修布局继续") })
    }

    func testAnInterruptionBeforeAnySavedWorkOrDraftIsNotRepeated() async throws {
        let book = fixture()
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in throw CancellationError() },
            savesWorkbenchInBackground: true)
        var requests = 0
        do {
            _ = try await ReadingAnswerEngine.run(question: "后台安排地图", project: book,
                settings: .init(model: "offline", contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "local"),
                scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
                operationLimit: 128_000, remainingRequests: 6, hostTools: access, preferences: .init(interaction: .functional)) { _, _, _, _ in
                    requests += 1
                    throw URLError(.timedOut)
                }
            XCTFail("A layout was not yet proposed or backed by a new save.")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
        XCTAssertEqual(requests, 1)
    }

    func testBackgroundTextWithoutWorkbenchGetsOneScopedAssemblyContinuation() async throws {
        let book = fixture(), host = BackgroundLayoutHost()
        let context = ReadingContext(unitID: "local")
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: context)
        let scoped = try ReadingComponentProjection.project(scope, in: book)
        let access = ReadingHostToolAccess(viewActions: ["components_list", "component_show"], performViewAction: { tool, data in
            if tool == "components_list" {
                return Data(#"{"ok":true,"status":"success","components":[{"id":"reading.composition"}]}"#.utf8)
            }
            return try await host.show(data, in: scoped)
        }, savesWorkbenchInBackground: true)
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "用已有资料在后台做一张可打开的工作台。", project: book,
            settings: .init(model: "offline", maxOutputTokens: 1600, contextWindowTokens: 128_000), documents: [:], context: context,
            scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 128_000, remainingRequests: 7, hostTools: access, preferences: .init(interaction: .functional)) { messages, tools, _, finalOnly in
                requests += 1
                let prompt = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                switch requests {
                case 1:
                    return self.call("components_list", data: Data("{}".utf8), number: requests)
                case 2:
                    XCTAssertTrue(prompt.contains("用 component_show 保存一版"))
                    XCTAssertTrue(prompt.contains("软件已保存的当前范围资料"))
                    return .init(message: .init(role: "assistant", content: "资料已经可用，工作台尚未组装。", refusal: nil,
                        tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 40)
                case 3:
                    XCTAssertFalse(finalOnly)
                    XCTAssertTrue(prompt.contains("尚无这次保存工作台的回执"))
                    XCTAssertTrue(prompt.contains("会合"))
                    XCTAssertFalse(prompt.contains("未分享的事件"))
                    let function = tools.compactMap { $0["function"] as? [String: Any] }.first { $0["name"] as? String == "component_show" }
                    let properties = (function?["parameters"] as? [String: Any])?["properties"] as? [String: Any]
                    XCTAssertNotNil(properties?["composition"])
                    let entry = ReadingComponentRequest(componentID: "reading.composition", templateID: ReadingWorkbench.timeMapTemplateID)
                    return self.call("component_show", data: try JSONEncoder().encode(entry), number: requests)
                default:
                    return .init(message: .init(role: "assistant", content: "工作台已保存，可从左下角打开。", refusal: nil,
                        tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 40)
                }
            }
        let saved = await host.saved
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(requests, 4)
        XCTAssertTrue(result.message.content.contains("工作台已保存"))
    }

    func testSavedReceiptReusesOnlyAlreadyReadDateTextAndRetainsDeferredStatus() throws {
        var book = fixture()
        book.units[0].text = "歲在十月，隊伍啟程。"
        let extent = TemporalExtent(sourceText: "歲在十月", calendar: "某紀年", start: .init(year: 1, month: 10),
            precision: .month, uncertainty: .exact, assertion: .explicit)
        book.temporalKnowledge = .init(eventMetadata: [.init(eventID: "start", extent: extent, sourceAnchorIDs: [])])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "local"))
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in throw CancellationError() },
            savesWorkbenchInBackground: true)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: host)
        let receipt = #"{"ok":true,"status":"success","saved":true,"presentationDeferred":true,"opened":false,"viewID":"bench","boundContent":{"parts":[{"partID":"timeline","datedEventExamples":[{"eventID":"start","sourceUnitIDs":["local","other"]}]}]}}"#
        session.sourceExcerpts = [("local", "隊伍啟程。"), ("other", "歲在十月")]
        XCTAssertEqual(try session.modelBackgroundWorkbenchReceipt(receipt, maximumBytes: 4_000), receipt)
        session.sourceExcerpts.insert(("local", "歲在十月"), at: 0)
        let enriched = try session.modelBackgroundWorkbenchReceipt(receipt, maximumBytes: 4_000)
        let value = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(enriched.utf8)) as? [String: Any])
        let quote = try XCTUnwrap((value["previouslyReadDateQuotes"] as? [[String: String]])?.first)
        XCTAssertEqual(quote["citation"], "[unit:local]")
        XCTAssertEqual(quote["literal"], "歲在十月")
        XCTAssertEqual(try session.modelBackgroundWorkbenchReceipt(receipt, maximumBytes: 100), receipt)
        try session.recordHostReceipt(receipt, tool: "component_show")
        for number in 0..<7 {
            try session.recordHostReceipt(try session.json(["status": "success", "message": "检查 \(number)"]), tool: "events_query")
        }
        let compact = try session.json(session.closingHostReceiptSummaries())
        XCTAssertTrue(compact.contains("lastSavedWorkbench"))
        XCTAssertTrue(compact.contains("saved_workbench_scope_without_screen_observation"))
        XCTAssertFalse(compact.contains("lastOpenedWorkbench"))
        XCTAssertNil(try session.taskCompletionRevision())
    }

    func testCitationRepairReceivesTheConfirmedBackgroundSaveAndOnlyAdmittedSourceText() async throws {
        let book = fixture(), host = BackgroundLayoutHost()
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, data in
            try await host.show(data, in: book)
        }, savesWorkbenchInBackground: true)
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "后台整理并引用这页。", project: book,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "local", page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false,
            documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 3, hostTools: access,
            preferences: .init(interaction: .functional)) { messages, tools, _, finalOnly in
                requests += 1
                if requests == 1 {
                    let request = ReadingComponentRequest(componentID: "reading.composition", title: "渡江进程",
                        templateID: ReadingWorkbench.timeMapTemplateID)
                    return self.call("component_show", data: try JSONEncoder().encode(request), number: requests)
                }
                if requests == 3 {
                    XCTAssertTrue(finalOnly); XCTAssertTrue(tools.isEmpty)
                    let status = try XCTUnwrap(messages.first { ($0["content"] as? String)?.hasPrefix("软件确认的操作状态") == true })
                    XCTAssertEqual(status["role"] as? String, "system")
                    let text = try XCTUnwrap(status["content"] as? String)
                    for fact in [#""saved":true"#, #""opened":false"#, #""presentationDeferred":true"#,
                                 #""viewID":"workbench""#, "渡江进程"] { XCTAssertTrue(text.contains(fact)) }
                    XCTAssertFalse(messages.compactMap { $0["content"] as? String }.joined().contains("未分享的事件叙述"))
                }
                let answer = requests == 2 ? "已保存。引句[quote:wrong-ID]。"
                    : "已保存渡江进程。原文「队伍启程，后在渡口会合。」[unit:local]"
                return .init(message: .init(role: "assistant", content: answer, refusal: nil, tool_calls: nil, reasoning_content: nil),
                    finishReason: "stop", tokenCost: 25)
            }
        XCTAssertEqual(requests, 3)
        let saved = await host.saved
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(result.message.evidence, [.init(unitID: "local", quote: "队伍启程，后在渡口会合。")])
        XCTAssertEqual(result.message.pendingWorkbench?.rendererID, "workbench")
        XCTAssertEqual(result.message.pendingWorkbench?.source.context?.unitID, "local")
        XCTAssertTrue(result.message.content.contains("已保存工作台 · [打开](readingbook://book/"))
    }

    func testSavedDateAnchorSharesOnlyTheBoundedAdmittedLiteral() throws {
        var book = fixture()
        let date = "歲在十月，隊伍啟程"
        book.units[0].text = String(repeating: "前文", count: 180) + "。" + date + "。之後去了南門。"
        book.units[1].text = "次年正月，方至北門。"
        let local = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "local",
            quote: book.units[0].text, in: book)
        let outOfScope = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: book.units[1].id,
            quote: book.units[1].text, in: book)
        let extent = TemporalExtent(sourceText: date, calendar: "某紀年", start: .init(year: 1, month: 10),
            precision: .month, uncertainty: .exact, assertion: .explicit)
        book.temporalKnowledge = .init(anchors: [local, outOfScope], eventMetadata: [
            .init(eventID: "start", extent: extent, sourceAnchorIDs: [local.id]),
            .init(eventID: "incomplete", extent: extent, sourceAnchorIDs: [local.id, outOfScope.id])
        ])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "local"))
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        let receipt = #"{"ok":true,"status":"success","saved":true,"presentationDeferred":true,"opened":false,"viewID":"bench","boundContent":{"parts":[{"datedEventExamples":[{"eventID":"start"},{"eventID":"incomplete"}]}]}}"#
        XCTAssertEqual(try session.modelBackgroundWorkbenchReceipt(receipt, maximumBytes: 180), receipt)
        let enriched = try session.modelBackgroundWorkbenchReceipt(receipt, maximumBytes: 4_000)
        let value = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(enriched.utf8)) as? [String: Any])
        let quotes = try XCTUnwrap(value["savedDateQuotes"] as? [[String: String]])
        XCTAssertEqual(quotes.count, 1)
        let quote = try XCTUnwrap(quotes.first?["quote"])
        XCTAssertTrue(SourceTextLiteral.contains(date, in: quote))
        XCTAssertTrue(SourceTextLiteral.contains(quote, in: book.units[0].text))
        XCTAssertLessThan(quote.count, 180)
        let answer = "「" + date + "」[unit:local]"
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(answer, session: session))
        try session.recordWorkbenchDateQuotes(enriched)
        XCTAssertEqual(try ReadingAnswerEngine.citations(answer, session: session).first?.quote, date)
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("[unit:" + book.units[1].id + "]", session: session))
        session.sourceExcerpts.append(("local", book.units[0].text))
        let packed = try XCTUnwrap(session.finalEvidence(maximumBytes: 500))
        XCTAssertTrue(packed.contains(date))
        XCTAssertEqual(try ReadingAnswerEngine.citations(answer, session: session).first?.quote, date)
    }

    func testBackgroundOffersWorkWithoutAnUnobservableScreenAndKeepsTheLastFullSave() async throws {
        let book = fixture()
        let scope = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var host = ReadingHostToolAccess(viewActions: ["components_list", "component_show"], performViewAction: { _, _ in throw CancellationError() },
            savesWorkbenchInBackground: true)
        let screen = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash, rendererID: "reader")
        var session = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:],
            project: book, workspace: screen, hostTools: host)
        func names(_ tools: [[String: Any]]) -> Set<String> {
            Set(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
        }
        let tools = ReadingQueryToolCatalog.schemas(snapshot: scope, host: host, proposals: nil)
        XCTAssertFalse(names(tools).contains("workspace_context_get"))
        XCTAssertFalse(names(tools).contains("visible_objects_list"))
        XCTAssertTrue(names(tools).contains("components_list"))
        let offered = ReadingComponentExposure.schemas(tools, discovery: .init(discoveredComponents: true), backgroundSave: true)
        let function = offered.compactMap { $0["function"] as? [String: Any] }.first { $0["name"] as? String == "component_show" }
        let properties = (function?["parameters"] as? [String: Any])?["properties"] as? [String: Any]
        XCTAssertNil(properties?["confirmationOnly"])
        XCTAssertNotNil(properties?["composition"])
        XCTAssertNotNil(properties?["progressGroups"])
        let notObserved = try await session.execute(name: "workspace_context_get", arguments: [:], maximumBytes: 8_000)
        XCTAssertTrue(notObserved.contains("unsupported"))
        host.readWorkspace = { screen }
        XCTAssertTrue(names(ReadingQueryToolCatalog.schemas(snapshot: scope, host: host, proposals: nil)).contains("workspace_context_get"))

        try session.recordHostReceipt(#"{"ok":true,"status":"success","saved":true,"opened":false,"presentationDeferred":true,"viewID":"bench","layoutRevision":"rev","compositionParts":{"partCount":2},"boundContent":{"parts":[{"partID":"map","routes":3}]}}"#,
                                      tool: "component_show")
        let repeated = #"{"ok":true,"status":"success","saved":true,"opened":false,"presentationDeferred":true,"viewID":"bench","layoutRevision":"rev","confirmationOnly":true}"#
        for _ in 0..<8 { try session.recordHostReceipt(repeated, tool: "component_show") }
        let summaries = session.closingHostReceiptSummaries()
        XCTAssertEqual(summaries.filter { $0["tool"] as? String == "component_show" }.count, 1)
        let saved = try XCTUnwrap(summaries.compactMap { $0["lastSavedWorkbench"] as? [String: Any] }.first)
        XCTAssertEqual(saved["layoutRevision"] as? String, "rev")
        XCTAssertEqual((saved["partDetails"] as? [[String: Any]])?.first?["routes"] as? Int, 3)
        try session.recordHostReceipt(repeated.replacingOccurrences(of: #""rev""#, with: #""changed""#), tool: "component_show")
        let changed = session.closingHostReceiptSummaries().compactMap { $0["lastSavedWorkbench"] as? [String: Any] }.first
        XCTAssertEqual(changed?["layoutRevision"] as? String, "changed")
        XCTAssertNil(changed?["partDetails"])
    }

    func testSavedPanelUsageSeparatesBindingsFromContinuousOriginal() throws {
        let book = fixture(), scope = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in throw CancellationError() },
            savesWorkbenchInBackground: true)
        var session = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: book, hostTools: host)
        let parts: [[String: Any]] = [
            ["id": "people", "title": "人物", "selectionGroup": "g", "data": ["relation": "none"]],
            ["id": "nearby", "title": "相邻记录", "selectionGroup": "g", "data": ["relation": "neighbors"]],
            ["id": "excerpt", "title": "所选依据", "selectionGroup": "g", "data": ["relation": "selected", "collection": "evidence"]],
            ["id": "original", "title": "两章正文", "selectionGroup": "g", "data": ["relation": "none", "collection": "evidence"]]
        ]
        let readers: [[String: Any]] = [["partID": "original", "title": "两章正文", "coversSharedRange": true],
            ["partID": "partial", "title": "节选", "coversSharedRange": false]]
        try session.recordHostReceipt(try session.json(["ok": true, "status": "success", "saved": true, "presentationDeferred": true,
             "opened": false, "viewID": "bench-one", "compositionParts": ["parts": parts], "rangeReading": readers]), tool: "component_show")
        try session.recordHostReceipt(#"{"ok":true,"opened":true,"viewID":"different"}"#, tool: "view_select")
        let summaries = session.closingHostReceiptSummaries()
        XCTAssertEqual(summaries.compactMap { ($0["lastOpenedWorkbench"] as? [String: Any])?["viewID"] as? String }, ["different"])
        let saved = try XCTUnwrap(summaries.compactMap { $0["lastSavedWorkbench"] as? [String: Any] }.first)
        XCTAssertEqual(saved["面板用法"] as? [String], ["「相邻记录」、「所选依据」随点选更新。", "可在「两章正文」连读本次分享范围。"])
        let message = try XCTUnwrap(try session.savedBackgroundStatusMessage()?["content"] as? String)
        XCTAssertTrue(message.contains("两章正文"))
        XCTAssertTrue(message.contains("相邻记录"))
        XCTAssertFalse(message.contains("followsSelection") || message.contains("keepsReadingRange"))
    }

    func testUnconfirmedWorkbenchLinkRepairsCurrentTaskBeforePublishing() async throws {
        var book = fixture()
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.chronologyTemplateID))
        let view = ViewDefinition(id: "workbench", title: "渡江进程", kind: .knowledge, rendererID: "reading.composition",
                                  scope: "current", composition: definition)
        book.views = [view]
        let context = ReadingContext(unitID: "local")
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: context)
        var past = ChatMessage(role: "assistant", content: "这里是上次处理。")
        try ReadingAnswerWorkbenchNavigation(rendererID: view.id, snapshot: snapshot, context: context).attach(to: &past, savedInBackground: true)
        XCTAssertEqual(past.modelReadableContent, "这里是上次处理。")
        XCTAssertTrue(past.content.contains("已保存工作台 · [打开]"))
        let host = BackgroundLayoutHost()
        let scoped = try ReadingComponentProjection.project(snapshot, in: book)
        let access = ReadingHostToolAccess(viewActions: ["components_list", "component_show"], performViewAction: { name, data in
            if name == "component_show" { return try await host.show(data, in: scoped) }
            var row = try ReadingComponentDeclaration.page(view, request: ReadingComponentDirectoryRequest.decode(data))
            row["ok"] = true
            return try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
        }, savesWorkbenchInBackground: true)
        let proposals = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { _, _ in throw CancellationError() })
        let badURL = "readingbook://book/another-book/workbench/guessed?answer=wrong"
        let guessed = "工作台已保存。 [打开](\(badURL))"
        let question = "在「渡江进程」的工作台显示阶段名，保存后告诉我怎么用。"
        var count = 0
        let result = try await ReadingAnswerEngine.run(question: question, project: book,
            settings: .init(model: "offline", maxOutputTokens: 1024, contextWindowTokens: 128_000), documents: [:],
            context: context, scope: .page, history: [past], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 128_000, remainingRequests: 7, hostTools: access, proposalAccess: proposals,
            preferences: .init(interaction: .functional)) { messages, _, _, _ in
                count += 1
                let input = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                XCTAssertTrue(input.contains(question))
                XCTAssertFalse(input.contains("已保存工作台 · [打开]") || input.contains(badURL))
                if count == 2 {
                    XCTAssertTrue(input.contains("尚未收到本次工作台保存回执"))
                    let draft = ReadingComponentRequest(componentID: "reading.composition", viewID: view.id)
                    return self.call("component_show", data: try JSONEncoder().encode(draft), number: count)
                }
                return .init(message: .init(role: "assistant", content: guessed, refusal: nil,
                    tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 40)
            }
        XCTAssertEqual(count, 3)
        XCTAssertEqual(result.message.pendingWorkbench?.rendererID, view.id)
        XCTAssertTrue(result.message.content.contains("已保存工作台 · [打开]"))
        XCTAssertFalse(result.message.content.contains(badURL))
        XCTAssertEqual(MarkdownReferenceLinks.withoutWorkbenchLinks("`[示例](\(badURL))`"), "`[示例](\(badURL))`")
        XCTAssertEqual(result.diagnostics.toolCalls, 1)
    }

    func testSavedKnowledgeSuppliesTemplateAndScopesAnInterruptedLayout() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingBook-layout-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        var book = fixture()
        let body = Data(book.units.map(\.text).joined(separator: "\n").utf8)
        book.sourceHash = try BookImporter.sha256(body)
        let source = directory.appendingPathComponent("book.txt")
        try body.write(to: source)
        let repository = LibraryRepository(rootURL: directory.appendingPathComponent("library"))
        book = try await repository.create(book, sourceURL: source)
        let grant = try await repository.issueChangeGrant(bookID: book.id, permissions: [.knowledge], allowedUnitIDs: ["local"],
            requiresReceipts: false, reason: "布局回归")
        let proposals = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { name, data in
            let prepared = try await repository.prepareChanges(ReadingProposalTools.decode(name: name, arguments: data), grant: grant)
            let result = try await repository.commitChanges(proposalID: prepared.id, grant: grant)
            return try JSONSerialization.data(withJSONObject: ["ok": true, "applied": true, "status": "success",
                "operationID": result.receipt.operationID, "replayed": result.replayed])
        }, currentProject: { try await repository.loadAll().first })
        let host = BackgroundLayoutHost()
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "local"))
        let views = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, data in
            let loaded = try await repository.loadAll()
            let canonical = try XCTUnwrap(loaded.first)
            return try await host.show(data, in: ReadingComponentProjection.project(scope, in: canonical))
        }, savesWorkbenchInBackground: true)
        var calls = 0
        let result = try await ReadingAnswerEngine.run(question: "整理本页会合与进程，后台制作地图和时间轴。", project: book,
            settings: .init(model: "offline", maxOutputTokens: 1600, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "local"),
            scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000,
            remainingRequests: 7, hostTools: views, proposalAccess: proposals, preferences: .init(interaction: .functional)) { messages, tools, _, _ in
                calls += 1
                let prompt = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                if calls == 1 {
                    let change = Data(#"{"batch":{"knowledge":{"newEventIDs":["meet"],"events":[{"id":"meet","name":"渡口会合","dateText":"","summary":"队伍在渡口会合。","participantIDs":[],"placeIDs":[],"evidence":[{"sourceRef":"local"}]}]}}}"#.utf8)
                    return self.call("knowledge_changes_propose", data: change, number: calls)
                }
                if calls == 2 {
                    guard prompt.contains("软件已保存的当前范围资料") else {
                        throw ReadingError.invalid("没有保存后的布局目录。回执：" + String((messages.last?["content"] as? String ?? "").prefix(2000)))
                    }
                    XCTAssertTrue(prompt.contains("渡口会合"))
                    let functions = tools.compactMap { $0["function"] as? [String: Any] }
                    let fields = (functions.first { $0["name"] as? String == "component_show" }?["parameters"] as? [String: Any])?["properties"] as? [String: Any]
                    XCTAssertNotNil(fields?["templateID"])
                    XCTAssertNil(fields?["composition"])
                    throw ProviderClient.Interrupted(code: .timedOut, reservedTokens: 5_000)
                }
                if calls == 3 {
                    XCTAssertTrue(prompt.contains("从未完成的工作台布局继续"))
                    XCTAssertFalse(prompt.contains("未分享的事件"))
                    let canonical = try await repository.loadAll()
                    let event = try XCTUnwrap(canonical.first?.events.first(where: { $0.name == "渡口会合" }))
                    XCTAssertTrue(prompt.contains(event.id))
                    let layout = ReadingComponentRequest(componentID: "reading.composition",
                        templateID: ReadingWorkbench.timeMapTemplateID,
                        progressGroups: [.init(id: "meeting", title: "会合", eventIDs: [event.id])])
                    return self.call("component_show", data: try JSONEncoder().encode(layout), number: calls)
                }
                return .init(message: .init(role: "assistant", content: "工作台已保存。", refusal: nil, tool_calls: nil, reasoning_content: nil),
                    finishReason: "stop", tokenCost: 40)
            }
        let saved = await host.saved
        let persisted = try await repository.loadAll()
        XCTAssertEqual(calls, 4)
        XCTAssertEqual(persisted.first?.controlledChanges?.receipts.count, 1)
        XCTAssertEqual(saved.count, 1)
        XCTAssertTrue(result.diagnostics.notices.contains { $0.contains("从已保存资料或待修布局继续") })
    }

    private func call(_ tool: String, data: Data, number: Int) -> ProviderClient.Result {
        .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
            .init(id: "call-\(number)", type: "function", function: .init(name: tool, arguments: String(decoding: data, as: UTF8.self)))
        ], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 40)
    }
}
