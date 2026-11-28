import Foundation
import XCTest
@testable import ReadingCore

final class ReadingPresentationReviewTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }
    private func fixture(uncertain: Bool = true) throws -> (BookProject, ReadingWorkspaceSnapshot) {
        var b = BookProject(title: "调查过程", originalName: "source.txt", sourceHash: "source", units: [
            .init(id: "u1", order: 0, chapter: "一", page: 1, text: "调查队到甲地。"),
            .init(id: "u2", order: 1, chapter: "二", page: 2, text: "未分享的后续内容。")])
        PluginEngine.seed(&b)
        b.events = [.init(id: "e1", name: "到达甲地", evidence: [.init(unitID: "u1", quote: b.units[0].text)]),
                    .init(id: "secret", name: "未分享的事件", evidence: [.init(unitID: "u2", quote: b.units[1].text)])]
        let anchors = try b.units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: b.sourceHash, unitID: $0.id, quote: $0.text, in: b) }
        b.temporalKnowledge = .init(anchors: anchors, eventMetadata: b.events.enumerated().map { index, event in
            .init(eventID: event.id, extent: .init(calendar: "公历", start: .init(year: 2032), precision: .year,
                uncertainty: uncertain ? .approximate : .exact, assertion: .explicit), sourceAnchorIDs: [anchors[index].id], assertion: .explicit)
        })
        let view = ReadingWorkspaceSnapshot(bookID: b.id, sourceHash: b.sourceHash, rendererID: "view", visibleObjects: .init(rendererID: "view", objectIDs: []),
            timeWindows: [.init(groupID: "g", axis: "calendar:公历", from: 2032, to: 2032, current: 2032)], observationStatus: .ready,
            presentation: .init(parts: [.init(partID: "axis", primitive: .timeline, placement: .bottomCenter)]))
        return (b, view)
    }
    private func session(_ b: BookProject) throws -> ReadingQuerySession {
        .init(snapshot: try .freeze(scope: .page, in: b, context: .init(unitID: "u1", page: b.units.first?.page)), history: [], loader: nil,
            providedDocuments: ["private": "不分享的笔记"], project: b)
    }
    private func opened() throws -> Data {
        try JSONSerialization.data(withJSONObject: ["ok": true, "status": "success", "opened": true,
            "viewID": "view", "rendererID": "reading.composition", "confirmationOnly": false, "analysisCreated": false])
    }
    private func call() -> ProviderClient.Result {
        .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
            .init(id: "open", type: "function", function: .init(name: "component_show", arguments: #"{"viewID":"view","confirmationOnly":false}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
    }
    private func text(_ content: String, finish: String = "stop") -> ProviderClient.Result {
        .init(message: .init(role: "assistant", content: content, refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: finish, tokenCost: 20)
    }
    private func run(_ b: BookProject, host: ReadingHostToolAccess, requests: Int = 3,
                     request: @escaping ReadingAnswerEngine.Request) async throws -> ReadingAnswerResult {
        try await ReadingAnswerEngine.run(question: "打开已有视图并核对阶段是否在范围内", project: b,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "u1", page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: nil,
            loader: nil, operationLimit: 128_000, remainingRequests: requests, hostTools: host,
            preferences: .init(interaction: .functional), request: request)
    }
    private func table(_ messages: [[String: Any]]) throws -> [String: Any] {
        let text = try XCTUnwrap(messages.last?["content"] as? String)
        let suffix = try XCTUnwrap(text.range(of: "软件核对表：\n"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text[suffix.upperBound...].utf8)) as? [String: Any])
    }
    private func envelope(_ messages: [[String: Any]], answer: String = "已打开；仅可能匹配，尚未确认包含。",
                          overrides: [String: String] = [:], issues: [String] = []) throws -> String {
        let sheet = try table(messages)
        let facts = try XCTUnwrap(sheet["facts"] as? [[String: String]])
        let pending = try XCTUnwrap(sheet["requiredChecks"] as? [String])
        var checks = Dictionary(uniqueKeysWithValues: facts.filter { pending.contains($0["id"]!) }.map { ($0["id"]!, $0["value"]!) })
        checks.merge(overrides) { _, new in new }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["answer": answer, "checks": checks, "issues": issues]), as: UTF8.self)
    }
    private func host(_ view: ReadingWorkspaceSnapshot, actions: Counter? = nil) throws -> ReadingHostToolAccess {
        let data = try opened()
        return ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in actions?.increment(); return data }, readWorkspaceAfterOpening: { _ in view })
    }
    private func state() -> ReadingPresentationReview.State {
        .init(plan: .init(bookID: "b", sourceHash: "s", scopeFingerprint: "f", facts: [
            .init(id: "time.possible", label: "可能匹配", value: "2"),
            .init(id: "map.visible", label: "独立可见", value: "3")], partial: false))
    }
    private func json(_ value: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }
    func testReviewUsesOnlyLatestScopedObservationAndDoesNotResurrectCoveredState() throws {
        let (b, view) = try fixture(); var s = try session(b)
        let display = try XCTUnwrap(s.displayContext(view, scoped: try XCTUnwrap(s.scopedKnowledgeProject()), boundary: .all))
        try s.recordHostReceipt(s.json(["actualView": ["displayContext": display]]), tool: "component_show")
        let context = try XCTUnwrap(ReadingPresentationReview.context(s))
        XCTAssertTrue(context.contains("possible")); XCTAssertFalse(context.contains("secret")); XCTAssertFalse(context.contains("不分享"))
        try s.recordHostReceipt(s.json(["actualView": ["status": "obscured"]]), tool: "workspace_context_get")
        XCTAssertNil(try ReadingPresentationReview.context(s))
        XCTAssertTrue(s.sourceExcerpts.isEmpty)
    }
    func testSourceWindowReportsSameVisiblePagesAsTimelineAndChecksThemSeparately() throws {
        var (b, view) = try fixture()
        b.units[0].order = 37; b.units[0].page = 104
        b.units[1].order = 91; b.units[1].page = 208
        view.timeWindows = [.init(groupID: "g", axis: "narrative-domain:source-order", from: 37, to: 37, current: 37)]
        var s = try session(b)
        let display = try XCTUnwrap(s.displayContext(view, scoped: b, boundary: .init(allowedUnitIDs: ["u1"])))
        let windows = try XCTUnwrap(display["eventWindows"] as? [[String: Any]])
        XCTAssertEqual(windows.first?["from"] as? Double, 37)
        XCTAssertEqual(windows.first?["rangeLabel"] as? String, "第104页")
        // Preserve the matching and authorization facts; a presentation label
        // is neither a source excerpt nor a date.
        XCTAssertEqual(windows.first?["usesCalendarDates"] as? Bool, false)
        try s.recordHostReceipt(s.json(["actualView": ["displayContext": display], "complete": false]), tool: "component_show")
        let plan = try XCTUnwrap(ReadingPresentationReview.plan(s))
        XCTAssertEqual(plan.facts.first { $0.id == "time.0.range" }?.value, "37..37")
        XCTAssertEqual(plan.facts.first { $0.id == "time.0.rangeLabel" }?.value, "第104页")
        var state = ReadingPresentationReview.State(plan: plan)
        let checks = Dictionary(uniqueKeysWithValues: plan.facts.map { ($0.id, $0.value) })
        let wrong = try state.evaluate(json(["answer": "第37页", "checks": checks.merging(["time.0.rangeLabel": "第37页"]) { _, value in value }, "issues": []]))
        XCTAssertFalse(wrong.passed)
        XCTAssertTrue(state.pendingIDs.contains("time.0.rangeLabel"))
        XCTAssertTrue(s.sourceExcerpts.isEmpty)
    }
    func testWindowLabelsDoNotRevealUnsharedPageOrChapterAndCalendarStillUsesDates() throws {
        var (b, view) = try fixture(); b.units[0].order = 37; b.units[0].page = 104
        b.units[1].order = 91; b.units[1].page = 208; b.units[1].chapter = "隐藏章节"
        let s = try session(b)
        view.timeWindows = [.init(groupID: "g", axis: "narrative-domain:source-order", from: 37, to: 91, current: 37)]
        let display = try XCTUnwrap(s.displayContext(view, scoped: b, boundary: .init(allowedUnitIDs: ["u1"])))
        let windows = try XCTUnwrap(display["eventWindows"] as? [[String: Any]])
        XCTAssertEqual(windows.first?["rangeLabel"] as? String, "第104页 — 原文位置 91")
        let raw = try s.json(display)
        XCTAssertFalse(raw.contains("第208页")); XCTAssertFalse(raw.contains("隐藏章节")); XCTAssertFalse(raw.contains("未分享的后续内容"))
        view.timeWindows = [.init(groupID: "g", axis: "calendar:公历", from: 2032, to: 2033, current: 2032)]
        let calendar = try XCTUnwrap(s.displayContext(view, scoped: b, boundary: .init(allowedUnitIDs: ["u1"])))
        XCTAssertEqual((calendar["eventWindows"] as? [[String: Any]])?.first?["rangeLabel"] as? String, "2032年 — 2033年")
    }
    func testDefiniteObservationAndMissingObservationDoNotScheduleReview() throws {
        let (b, view) = try fixture(uncertain: false); var s = try session(b)
        XCTAssertNil(try ReadingPresentationReview.context(s))
        let display = try XCTUnwrap(s.displayContext(view, scoped: try XCTUnwrap(s.scopedKnowledgeProject()), boundary: .all))
        try s.recordHostReceipt(s.json(["actualView": ["displayContext": display]]), tool: "component_show")
        XCTAssertNil(try ReadingPresentationReview.context(s))
    }
    func testSmallBudgetDoesNotDiscardDraftOrExpandCitationPermission() throws {
        let (b, view) = try fixture(); var s = try session(b)
        let display = try XCTUnwrap(s.displayContext(view, scoped: try XCTUnwrap(s.scopedKnowledgeProject()), boundary: .all))
        try s.recordHostReceipt(s.json(["actualView": ["displayContext": display]]), tool: "component_show")
        XCTAssertNil(try ReadingPresentationReview.prepare(draft: "旧草稿", session: s, prefix: [], model: "offline", capacity: 128, outputReserve: 64))
        XCTAssertTrue(s.sourceExcerpts.isEmpty); XCTAssertTrue(s.sourceReferences.isEmpty)
    }
    func testEnginePerformsOneReadOnlyFeedbackRoundAndKeepsComponentWork() async throws {
        let (b, view) = try fixture(); let data = try opened(); let actions = Counter(); var calls = 0
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in actions.increment(); return data }, readWorkspaceAfterOpening: { _ in view })
        let result = try await run(b, host: host) { messages, tools, _, final in
            calls += 1
            if calls == 1 { return self.call() }
            if calls == 2 { return self.text("这个阶段确定包含在范围里。") }
            XCTAssertTrue(final); XCTAssertTrue(tools.isEmpty)
            XCTAssertEqual(messages.last?["role"] as? String, "system")
            XCTAssertTrue((messages.last?["content"] as? String)?.contains("不是读者发言") == true)
            let payload = try JSONSerialization.data(withJSONObject: messages), raw = String(decoding: payload, as: UTF8.self)
            XCTAssertTrue(raw.contains("软件发布前复核")); XCTAssertTrue(raw.contains("这个阶段确定包含在范围里。"))
            XCTAssertTrue(raw.contains("possible")); XCTAssertFalse(raw.contains("未分享的")); XCTAssertFalse(raw.contains("retainedReadObjects"))
            return self.text(try self.envelope(messages, answer: "已打开；该阶段仅可能匹配，尚未确认包含。"))
        }
        XCTAssertEqual(calls, 3); XCTAssertEqual(actions.value, 1)
        XCTAssertTrue(result.message.content.contains("仅可能匹配")); XCTAssertFalse(result.message.content.contains("确定包含在范围里"))
        XCTAssertTrue(result.diagnostics.notices.contains { $0.contains("已依据最新界面回执复核") })
    }
    func testNoRemainingRequestKeepsValidDraftWithoutHiddenRetry() async throws {
        let (b, view) = try fixture(); let data = try opened(); var calls = 0
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in data }, readWorkspaceAfterOpening: { _ in view })
        let result = try await run(b, host: host, requests: 2) { _, _, _, _ in
            calls += 1; return calls == 1 ? self.call() : self.text("保留的回答草稿。")
        }
        XCTAssertEqual(calls, 2); XCTAssertTrue(result.message.content.contains("保留的回答草稿"))
        XCTAssertTrue(result.diagnostics.notices.contains { $0.contains("预算不足") })
    }
    func testFailedTruncatedOrInvalidCorrectionPreservesDraftAndStopsBoundedly() async throws {
        for mode in 0..<4 {
            let (b, view) = try fixture(); var calls = 0; let actions = Counter()
            let result = try await run(b, host: host(view, actions: actions), requests: 6) { messages, _, _, _ in
                calls += 1
                if calls == 1 { return self.call() }
                if calls == 2 { return self.text("保留的回答草稿。") }
                if mode == 0 { throw URLError(.timedOut) }
                if mode == 1 { return self.text("没有完整返回", finish: "length") }
                if mode == 2 { return self.text(try self.envelope(messages, answer: "未经分享的引用[unit:u2]")) }
                return self.text(try self.envelope(messages, answer: "<tool_call>internal</tool_call>"))
            }
            XCTAssertEqual(calls, mode == 0 ? 3 : (mode == 1 ? 4 : 5)); XCTAssertEqual(actions.value, 1)
            XCTAssertTrue(result.message.content.contains("保留的回答草稿"))
            XCTAssertTrue(result.diagnostics.notices.contains { $0.contains("复核未完成") })
        }
    }
    func testCancellationDuringReviewPropagatesInsteadOfPublishingDraft() async throws {
        let (b, view) = try fixture(); let data = try opened(); var calls = 0
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in data }, readWorkspaceAfterOpening: { _ in view })
        do {
            _ = try await run(b, host: host) { _, _, _, _ in
                calls += 1
                if calls == 1 { return self.call() }; if calls == 2 { return self.text("草稿") }; throw CancellationError()
            }
            XCTFail("Cancellation must propagate")
        } catch is CancellationError {} catch { XCTFail("Unexpected error") }
        XCTAssertEqual(calls, 3)
    }
    func testInvalidAndOverBudgetReviewUsageStopsInsteadOfBeingSwallowedAsTransportFailure() async throws {
        for cost in [0, -1, Int.max] {
            let (b, view) = try fixture(); let data = try opened(); var calls = 0
            let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in data }, readWorkspaceAfterOpening: { _ in view })
            do {
                _ = try await run(b, host: host) { _, _, _, _ in
                    calls += 1
                    if calls == 1 { return self.call() }; if calls == 2 { return self.text("草稿") }
                    return .init(message: .init(role: "assistant", content: "复核回答", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: cost)
                }
                XCTFail("Invalid usage must stop the task")
            } catch is ReadingWorkflowBudgetPause {} catch { XCTFail("Unexpected error") }
            XCTAssertEqual(calls, 3)
        }
    }
    func testManifestValuesDistinguishScopedPossibleFromHiddenAndActualVisibility() throws {
        let (b, view) = try fixture(); var s = try session(b)
        let display = try XCTUnwrap(s.displayContext(view, scoped: try XCTUnwrap(s.scopedKnowledgeProject()), boundary: .all))
        try s.recordHostReceipt(s.json(["complete": false, "observed": true, "missing": ["action_visibility"],
            "goal": ["eventID": "e1", "axis": "source", "knownActionCount": 2, "sourceUnitIDs": ["u1"], "sourceListPartial": false],
            "actualView": ["displayContext": display, "mapViewports": [["visibleObjectCount": 3, "visibleRouteCount": 1, "projectedRouteCount": 2, "markerGroupCount": 0]]]]), tool: "view_show_event")
        let plan = try XCTUnwrap(ReadingPresentationReview.plan(s)), facts = Dictionary(uniqueKeysWithValues: plan.facts.map { ($0.id, $0.value) })
        XCTAssertEqual(facts["time.0.possible"], "1"); XCTAssertEqual(facts["time.0.matches"], "0")
        XCTAssertEqual(facts["map.0.visibleObjectCount"], "3"); XCTAssertEqual(facts["map.0.visibleRouteCount"], "1")
        XCTAssertEqual(facts["map.0.projectedRouteCount"], "2"); XCTAssertEqual(facts["goal.complete"], "false")
        XCTAssertEqual(facts["goal.missing"], "action_visibility"); XCTAssertEqual(facts["goal.sources"], "u1")
        XCTAssertFalse(plan.facts.contains { $0.label.contains("未分享") }); XCTAssertTrue(s.sourceExcerpts.isEmpty)
    }
    func testAllErrorsReportedTogetherAndCorrectChecksSurviveRepair() throws {
        var s = state()
        let first = try s.evaluate(json(["answer": "草稿", "checks": ["time.possible": "2", "map.visible": "9", "invented": "x"], "issues": [], "unexpected": true]))
        XCTAssertEqual(first.newChecks, 1); XCTAssertFalse(first.passed)
        XCTAssertEqual(Set(s.problems.map(\.code)), Set(["extra_field", "unknown_check", "check_value"]))
        XCTAssertEqual(s.pendingIDs, ["map.visible"])
        let second = try s.evaluate(json(["answer": "已纠正", "checks": ["map.visible": "3"], "issues": []]))
        XCTAssertTrue(second.passed); XCTAssertEqual(second.newChecks, 1); XCTAssertEqual(s.accepted.count, 2)
    }
    func testConflictingPreviouslyAcceptedCheckCannotBeSilentlyOmitted() throws {
        var s = state()
        XCTAssertTrue(try s.evaluate(json(["answer": "回答", "checks": ["time.possible": "2", "map.visible": "3"], "issues": []])).passed)
        XCTAssertFalse(try s.evaluate(json(["answer": "回答", "checks": ["map.visible": "4"], "issues": []])).passed)
        XCTAssertFalse(try s.evaluate(json(["answer": "回答", "checks": [:], "issues": []])).passed)
        XCTAssertEqual(s.pendingIDs, ["map.visible"])
        XCTAssertTrue(try s.evaluate(json(["answer": "回答", "checks": ["map.visible": "3"], "issues": []])).passed)
    }
    func testDuplicateKeysWrongTypesAndMissingFieldsNeverPass() throws {
        for raw in [#"{"answer":"a","answer":"b","checks":{},"issues":[]}"#,
                    #"{"answer":3,"checks":[],"issues":"none"}"#, #"{"checks":{},"issues":[]}"#] {
            var s = state(); let result = try s.evaluate(raw)
            XCTAssertFalse(result.passed); XCTAssertFalse(s.problems.isEmpty); XCTAssertFalse(s.pendingIDs.isEmpty)
        }
        var s = state()
        let result = try s.evaluate(json(["answer": "回答", "checks": ["time.possible": 2, "map.visible": 3], "issues": []]))
        XCTAssertFalse(result.passed); XCTAssertEqual(result.newChecks, 0)
    }
    func testFenceAcceptedAndReportedIssuesRemainForNextFeedback() throws {
        var s = state()
        let raw = try json(["answer": "仍需纠正", "checks": ["time.possible": "2", "map.visible": "3"], "issues": ["正文错误地声称全部可见"]])
        let result = try s.evaluate("```json\n" + raw + "\n```")
        XCTAssertFalse(result.passed); XCTAssertTrue(result.tableComplete); XCTAssertEqual(s.reportedIssues.count, 1)
        XCTAssertTrue(try s.evaluate(json(["answer": "只部分可见", "checks": [:], "issues": []])).passed)
    }
    func testReviewStateCannotCrossScopeBoundary() throws {
        let (b, view) = try fixture(); var s = try session(b)
        let display = try XCTUnwrap(s.displayContext(view, scoped: try XCTUnwrap(s.scopedKnowledgeProject()), boundary: .all))
        try s.recordHostReceipt(s.json(["actualView": ["displayContext": display]]), tool: "component_show")
        let plan = try XCTUnwrap(ReadingPresentationReview.plan(s)); let foreign = ReadingPresentationReview.Plan(bookID: plan.bookID, sourceHash: plan.sourceHash, scopeFingerprint: "other", facts: plan.facts, partial: false)
        XCTAssertThrowsError(try ReadingPresentationReview.prepare(draft: "草稿", session: s, prefix: [], model: "offline", capacity: 128_000, outputReserve: 512, state: .init(plan: foreign)))
    }
    func testSameRendererChecksIntentAndAnswerTogetherAndKeepsValidSource() async throws {
        let (book, view) = try fixture()
        let receipt = try JSONSerialization.data(withJSONObject: [
            "ok": true, "status": "success", "opened": true, "viewID": "view", "rendererID": "reading.composition",
            "compositionParts": ["parts": [["id": "axis", "primitive": "time.axis", "title": "阶段"]]]
        ])
        let opens = Counter()
        // Opening has not reported a clock yet. The fresh observation used
        // when publishing already has it; a separate screen query is not needed.
        let opening = ReadingWorkspaceSnapshot(bookID: book.id, sourceHash: book.sourceHash,
            rendererID: "view", observationStatus: .pending)
        let access = ReadingHostToolAccess(viewActions: ["component_show"],
            performViewAction: { _, _ in opens.increment(); return receipt },
            readWorkspace: { view }, readWorkspaceAfterOpening: { _ in opening })
        for dropsSource in [false, true] {
            var requests = 0
            let original = "已打开。到达甲地确定在范围内。[unit:u1]"
            let revised = "已打开。到达甲地仅可能在此时间范围内。[unit:u1]"
            let result = try await run(book, host: access, requests: 6) { messages, tools, _, finalOnly in
                requests += 1
                if requests == 1 { return self.call() }
                if requests == 2 { return self.text(original) }
                XCTAssertTrue(finalOnly); XCTAssertTrue(tools.isEmpty)
                let payload = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                XCTAssertTrue(payload.contains("软件实际回执"))
                XCTAssertTrue(payload.contains("matchCounts"))
                XCTAssertTrue(payload.contains("timeSummary"))
                XCTAssertTrue(payload.contains("调查队到甲地。"))
                XCTAssertFalse(payload.contains("未分享的"))
                XCTAssertFalse(payload.contains("requiredChecks"))
                if dropsSource && requests == 3 {
                    return self.text(try self.json(["complete": true, "gaps": [], "answer": "已打开。仅可能在范围内。"]))
                }
                if dropsSource { XCTAssertTrue(payload.contains("请恢复草稿中已通过校验的出处：[unit:u1]")) }
                return self.text(try self.json(["complete": true, "gaps": [], "answer": revised]))
            }
            XCTAssertEqual(requests, dropsSource ? 4 : 3)
            XCTAssertEqual(result.message.content, revised)
            XCTAssertEqual(result.message.evidence.map(\.unitID), ["u1"])
            XCTAssertEqual(result.diagnostics.completionReview?.status, .passed)
        }
        XCTAssertEqual(opens.value, 2)
        XCTAssertThrowsError(try ReadingTaskCompletionReview.publication(#"{"complete":false,"gaps":["缺少元件"],"answer":"已完成"}"#))
    }
    func testEngineRepairsOnlyRemainingCheckAndStopsAfterSecondReview() async throws {
        let (b, view) = try fixture(); var calls = 0; let actions = Counter()
        let result = try await run(b, host: host(view, actions: actions), requests: 8) { messages, tools, _, final in
            calls += 1
            if calls == 1 { return self.call() }; if calls == 2 { return self.text("错误草稿") }
            XCTAssertTrue(tools.isEmpty); XCTAssertTrue(final)
            if calls == 3 { return self.text(try self.envelope(messages, overrides: ["time.0.possible": "999"])) }
            let table = try self.table(messages)
            XCTAssertEqual(table["requiredChecks"] as? [String], ["time.0.possible"])
            XCTAssertTrue((table["acceptedChecks"] as? Int ?? 0) > 0)
            XCTAssertTrue(String(describing: table["problems"]!).contains("check_value"))
            return self.text(try self.envelope(messages, answer: "修正完成，仅可能匹配。"))
        }
        XCTAssertEqual(calls, 4); XCTAssertEqual(actions.value, 1)
        XCTAssertTrue(result.message.content.contains("修正完成")); XCTAssertTrue(result.diagnostics.notices.contains { $0.contains("复核2轮") })
    }
    func testEngineRepairsReportedMeaningIssueWithoutRepeatingPassedChecks() async throws {
        let (b, view) = try fixture(); var calls = 0
        let result = try await run(b, host: host(view), requests: 8) { messages, _, _, _ in
            calls += 1
            if calls == 1 { return self.call() }; if calls == 2 { return self.text("草稿") }
            if calls == 3 { return self.text(try self.envelope(messages, issues: ["正文还未明确只可能匹配"])) }
            XCTAssertEqual(try self.table(messages)["requiredChecks"] as? [String], [])
            return self.text(try self.envelope(messages, answer: "现在明确只可能匹配，不确认包含。"))
        }
        XCTAssertEqual(calls, 4); XCTAssertTrue(result.message.content.contains("现在明确"))
    }
    func testEngineNoProgressStopsAfterTwoMatchingFailures() async throws {
        let (b, view) = try fixture(); var calls = 0
        let result = try await run(b, host: host(view), requests: 20) { _, _, _, _ in
            calls += 1
            return calls == 1 ? self.call() : self.text(calls == 2 ? "原草稿" : "not JSON")
        }
        XCTAssertEqual(calls, 4); XCTAssertTrue(result.message.content.contains("原草稿"))
        XCTAssertTrue(result.diagnostics.notices.contains { $0.contains("连续两轮同类问题没有进展") })
    }
    func testEngineAtMostThreeReviewsAndKeepsLastCheckedCandidate() async throws {
        let (b, view) = try fixture(); var calls = 0
        let result = try await run(b, host: host(view), requests: 20) { messages, _, _, _ in
            calls += 1
            if calls == 1 { return self.call() }; if calls == 2 { return self.text("原草稿") }
            return self.text(try self.envelope(messages, answer: "候选\(calls)，仅可能匹配", issues: ["待改问题\(calls)"]))
        }
        XCTAssertEqual(calls, 5); XCTAssertTrue(result.message.content.contains("候选5"))
        XCTAssertTrue(result.diagnostics.notices.contains { $0.contains("达到本次复核轮数") })
    }
    func testEngineSharedRequestBudgetEndsBetweenRepairRounds() async throws {
        let (b, view) = try fixture(); var calls = 0
        let result = try await run(b, host: host(view), requests: 3) { messages, _, _, _ in
            calls += 1
            if calls == 1 { return self.call() }; if calls == 2 { return self.text("原草稿") }
            return self.text(try self.envelope(messages, overrides: ["time.0.possible": "999"]))
        }
        XCTAssertEqual(calls, 3); XCTAssertTrue(result.message.content.contains("原草稿"))
        XCTAssertTrue(result.diagnostics.notices.contains { $0.contains("预算不足") })
    }
    func testDefiniteEngineObservationDoesNotSpendReviewRequests() async throws {
        let (b, view) = try fixture(uncertain: false); var calls = 0
        _ = try await run(b, host: host(view), requests: 8) { _, _, _, _ in
            calls += 1; return calls == 1 ? self.call() : self.text("已打开并确认")
        }
        XCTAssertEqual(calls, 2)
    }

}
