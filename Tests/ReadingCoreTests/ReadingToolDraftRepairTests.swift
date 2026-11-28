import Foundation
import XCTest
@testable import ReadingCore

private actor DraftRepairHost {
    var calls: [(String, Data)] = []
    var reviews = 0
    func show(_ name: String, _ data: Data) -> Data {
        calls.append((name, data))
        return Data(#"{"ok":true,"status":"success","opened":true,"analysisCreated":false,"rendererID":"reading.composition","viewID":"map"}"#.utf8)
    }
    func prepare(_ name: String, _ data: Data) -> Data {
        calls.append((name, data))
        return Data(#"{"ok":false,"status":"needs_confirmation","applied":false,"proposalID":"review-repaired"}"#.utf8)
    }
    func review(_ id: String) -> Data {
        reviews += 1
        return Data(#"{"ok":true,"status":"success","applied":true,"proposalID":"review-repaired"}"#.utf8)
    }
}

final class ReadingToolDraftRepairTests: XCTestCase {
    private func book() -> BookProject {
        var value = BookProject(title: "草案修正合成回归", originalName: "book.txt", sourceHash: "draft-repair", units: [
            .init(id: "u1", order: 0, chapter: "第一回", page: 1, text: "黄盖乘风火攻。"),
            .init(id: "u2", order: 1, chapter: "后文", page: 2, text: "未分享的后文，不可带入。")])
        PluginEngine.seed(&value); return value
    }
    private func object(_ value: Any) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: value)) as? [String: Any])
    }
    private func patch(_ id: String, _ path: String, _ value: Any) -> [String: Any] {
        ["draftID": id, "edits": [["operation": "set", "path": path, "value": value]]]
    }
    private func query(_ value: BookProject, host: ReadingHostToolAccess? = nil, proposals: ReadingProposalToolAccess? = nil) throws -> ReadingQuerySession {
        var q = ReadingQuerySession(snapshot: try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u1")), history: [], loader: nil,
            providedDocuments: [:], project: value, hostTools: host, proposalAccess: proposals)
        _ = try q.initialSource(maximumBytes: 16_000); return q
    }
    private func invalidComposition() throws -> [String: Any] {
        var value = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        value.parts[2].timeGroup = "wrong"; value.layout[0].children[0] = "map"
        return try object(JSONSerialization.jsonObject(with: JSONEncoder().encode(ReadingComponentRequest(componentID: "reading.composition", composition: value))))
    }
    private func invalidKnowledge() -> [String: Any] {
        ["batch": ["knowledge": ["newEntityIDs": ["new"], "entities": [["id": "new", "typeID": "person", "name": "黄盖", "summary": "乘风火攻", "properties": [:], "aliases": [], "evidence": [["sourceRef": "missing"]]]]]]]
    }
    func testPointerEditsPreserveUntouchedFieldsAndEscapedPropertyNames() throws {
        let original: [String: Any] = ["a/b": ["~key": ["old", "kept"]], "dot.key": "original", "other": ["keep": true]]
        let draft = ReadingToolDraft(tool: "knowledge_changes_propose", arguments: try JSONSerialization.data(withJSONObject: original))
        let repaired = try draft.applying(["draftID": draft.id, "edits": [["operation": "set", "path": "/a~1b/~0key/0", "value": "new"], ["operation": "set", "path": "/dot.key", "value": NSNull()], ["operation": "set", "path": "/added", "value": ["valid": 1]]]])
        XCTAssertEqual((repaired["a/b"] as? [String: [String]])?["~key"], ["new", "kept"])
        XCTAssertTrue(repaired["dot.key"] is NSNull); XCTAssertEqual((repaired["other"] as? [String: Bool])?["keep"], true)
        XCTAssertEqual((repaired["added"] as? [String: Int])?["valid"], 1)
        XCTAssertEqual(try draft.applying(patch(draft.id, "/dot.key", "again"))["dot.key"] as? String, "again")
        XCTAssertTrue(String(decoding: draft.arguments, as: UTF8.self).contains("original"))
    }
    func testMalformedAndOversizedPatchesAreAtomicAndDoNotReplaceTheRoot() throws {
        let draft = ReadingToolDraft(tool: "component_show", arguments: Data(#"{"array":[1,2],"keep":"yes"}"#.utf8))
        for path in ["", "$", "array/0", "/array/-/nested", "/array/-1", "/array/00", "/array/2", "/array/+0", "/array/999999999999999999999", "/keep/child", "/bad~2", "/absent/child", "/" + Array(repeating: "a", count: 17).joined(separator: "/")] {
            XCTAssertThrowsError(try draft.applying(patch(draft.id, path, "bad")), path)
        }
        XCTAssertEqual(try draft.applying(patch(draft.id, "/array/-", 3))["array"] as? [Int], [1, 2, 3])
        XCTAssertThrowsError(try draft.applying(["draftID": draft.id, "edits": [["operation": "remove", "path": "/array/-"]]]))
        XCTAssertThrowsError(try draft.applying(patch("stale", "/keep", "no")))
        XCTAssertThrowsError(try draft.applying(patch(draft.id, "/keep", String(repeating: "x", count: 17_000))))
        XCTAssertThrowsError(try draft.applying(["draftID": draft.id, "edits": Array(repeating: ["operation": "set", "path": "/keep", "value": "x"], count: 33)]))
        XCTAssertThrowsError(try draft.applying(["draftID": draft.id, "edits": [["operation": "set", "path": "/keep", "value": "no"], ["operation": "remove", "path": "/absent"]]]))
        XCTAssertEqual(try draft.applying(patch(draft.id, "/keep", "yes"))["keep"] as? String, "yes")
    }
    func testRejectedPatchReportsTheFailingOperationAndKeepsTheDraft() throws {
        let draft = ReadingToolDraft(tool: "knowledge_changes_propose", arguments: Data(#"{"batch":{"knowledge":{"keep":true,"drop":1}}}"#.utf8))
        let prefix = "/batch/knowledge/"
        let first: [String: Any] = ["operation": "remove", "path": prefix + "drop"]
        let invalid: [String: Any] = ["operation": "remove", "path": prefix + "missing"]
        do {
            _ = try draft.applying(["draftID": draft.id, "edits": [first, invalid]])
            XCTFail("An invalid patch must not partially modify the saved draft.")
        } catch let error as ReadingToolArgumentError {
            XCTAssertEqual(error.issues.first?["path"] as? String, "/edits/1")
            XCTAssertEqual(error.issues.first?["pathBase"] as? String, "repair_request")
            XCTAssertEqual(error.issues.first?["draftPath"] as? String, prefix + "missing")
            XCTAssertNil(error.rawArguments)
        }
        let changed = try draft.applying(["draftID": draft.id, "edits": [first]])
        let group = (changed["batch"] as? [String: Any])?["knowledge"] as? [String: Any]
        XCTAssertEqual(group?["keep"] as? Bool, true)
        XCTAssertNil(group?["drop"])
    }

    func testArrayRemovalIsExplicitAndUnknownOperationsCannotExecute() throws {
        let draft = ReadingToolDraft(tool: "knowledge_changes_propose", arguments: Data(#"{"rows":["a","b","c"],"field":true}"#.utf8))
        let result = try draft.applying(["draftID": draft.id, "edits": [["operation": "remove", "path": "/rows/2"], ["operation": "remove", "path": "/field"]]])
        XCTAssertEqual(result["rows"] as? [String], ["a", "b"]); XCTAssertNil(result["field"])
        for edit: [String: Any] in [["operation": "move", "path": "/rows/0"], ["operation": "remove", "path": "/field", "value": false], ["operation": "set", "path": "/field"], ["operation": "set", "path": "/field", "value": false, "approved": true]] {
            XCTAssertThrowsError(try draft.applying(["draftID": draft.id, "edits": [edit]]))
        }
    }
    func testWorkflowLayerDependencyOffersOnlyItsOwnDraftRemoval() throws {
        let value = book()
        let session = try query(value)
        let input = Data(#"{"batch":{"knowledge":{"newEntityIDs":["new"],"entities":[{"id":"new","typeID":"person","name":"黄盖","summary":"乘风火攻","properties":{},"aliases":[],"evidence":[{"unitID":"u1","quote":"黄盖乘风火攻。"}]}],"anchors":[{"clientID":"anchor","unitID":"u1","quote":"黄盖乘风火攻。"}],"layers":[{"id":"layer","kind":"commentary","title":"附加释义","markdown":"先看原文。","sourceAnchorIDs":["anchor"],"sourceLabel":"依据原文"}]}}}"#.utf8)
        let draft = ReadingToolDraft(tool: "knowledge_changes_propose", arguments: input)
        do {
            _ = try session.preflightProposal(name: draft.tool, data: input)
            XCTFail("The layered addition needs its own reading workflow")
        } catch let error as ReadingProposalPreflightError {
            let edits = error.issues.compactMap { $0["suggestedEdit"] as? [String: String] }
            XCTAssertEqual(edits, [["operation": "remove", "path": "/batch/knowledge/layers"]])
            let revisited = try draft.applying(["draftID": draft.id, "edits": edits])
            let result = try session.preflightProposal(name: draft.tool, data: JSONSerialization.data(withJSONObject: revisited))
            let changes = try ReadingProposalTools.decode(name: draft.tool, arguments: result)
            XCTAssertEqual(changes.knowledge?.entities?.first?.name, "黄盖")
            XCTAssertNil(changes.knowledge?.layers)
        }
    }
    func testSessionKeepsLocalFixesButRejectsStaleDraftAndOnlyCallsHostAfterFullValidation() async throws {
        let value = book(), host = DraftRepairHost()
        let access = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { await host.show($0, $1) })
        var q = try query(value, host: access)
        do { _ = try await q.execute(name: "component_show", arguments: invalidComposition(), maximumBytes: 16_000); XCTFail("invalid layout") } catch { XCTAssertTrue(error is ReadingCompositionError) }
        let first = try XCTUnwrap(q.rejectedComponentDraft)
        do { _ = try await q.execute(name: "tool_draft_repair", arguments: patch(first.id, "/composition/parts/2/timeGroup", "main"), maximumBytes: 16_000); XCTFail("other layout error remains") } catch { XCTAssertTrue(error is ReadingCompositionError) }
        let second = try XCTUnwrap(q.rejectedComponentDraft); XCTAssertNotEqual(second.id, first.id)
        let raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: second.arguments) as? [String: Any])
        let composition = raw["composition"] as? [String: Any]; XCTAssertEqual((composition?["parts"] as? [[String: Any]])?[2]["timeGroup"] as? String, "main")
        do { _ = try await q.execute(name: "tool_draft_repair", arguments: patch(first.id, "/composition/layout/0/children/0", "map-frame"), maximumBytes: 16_000); XCTFail("stale draft") } catch { }
        let before = await host.calls.count; XCTAssertEqual(before, 0)
        let result = try await q.execute(name: "tool_draft_repair", arguments: patch(second.id, "/composition/layout/0/children/0", "map-frame"), maximumBytes: 16_000)
        XCTAssertTrue(result.contains("repairedTool")); XCTAssertEqual(q.lastEffectiveTool, "component_show"); XCTAssertNil(q.rejectedComponentDraft)
        let calls = await host.calls; XCTAssertEqual(calls.count, 1); XCTAssertEqual(calls.first?.0, "component_show")
        XCTAssertEqual(q.project?.entities.count, 0); XCTAssertTrue(q.project?.views.isEmpty == true)
        do { _ = try await q.execute(name: "tool_draft_repair", arguments: patch(second.id, "/title", "again"), maximumBytes: 16_000); XCTFail("consumed") } catch { }
        let after = await host.calls.count; XCTAssertEqual(after, 1)
    }
    func testExplicitSameTargetRepairsComponentWithoutProposalPermission() async throws {
        let value = book(), host = DraftRepairHost()
        var q = try query(value, host: .init(viewActions: ["component_show"], performViewAction: { await host.show($0, $1) }))
        do { _ = try await q.execute(name: "component_show", arguments: invalidComposition(), maximumBytes: 16_000); XCTFail("invalid") } catch { }
        let draft = try XCTUnwrap(q.rejectedComponentDraft)
        let result = try await q.execute(name: "tool_draft_repair", arguments: ["draftID":draft.id,"targetTool":"component_show","edits":[
            ["operation":"set","path":"/composition/parts/2/timeGroup","value":"main"],
            ["operation":"set","path":"/composition/layout/0/children/0","value":"map-frame"]]], maximumBytes:16_000)
        XCTAssertTrue(result.contains("repairedTool")); XCTAssertNil(q.rejectedComponentDraft)
        let count = await host.calls.count; XCTAssertEqual(count, 1)
    }
    func testSavedKnowledgeAndOpeningExistingViewKeepUnresolvedLayoutDraft() async throws {
        let value = book(), host = DraftRepairHost()
        let reads = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { await host.show($0, $1) })
        let proposals = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { _, _ in
            Data(#"{"ok":true,"status":"success","applied":true,"operationID":"saved-separately"}"#.utf8)
        })
        var q = try query(value, host: reads, proposals: proposals)
        do { _ = try await q.execute(name: "component_show", arguments: invalidComposition(), maximumBytes: 16_000); XCTFail("invalid") } catch is ReadingCompositionError {}
        let layout = try XCTUnwrap(q.rejectedComponentDraft)
        do { _ = try await q.execute(name: "knowledge_changes_propose", arguments: invalidKnowledge(), maximumBytes: 16_000); XCTFail("invalid") } catch is ReadingSourceReferenceError {}
        let knowledge = try XCTUnwrap(q.rejectedToolDraft)
        _ = try await q.execute(name: "component_show", arguments: ["viewID": "existing"], maximumBytes: 16_000)
        XCTAssertEqual(q.rejectedComponentDraft?.id, layout.id)
        _ = try await q.execute(name: "tool_draft_repair", arguments: patch(knowledge.id, "/batch/knowledge/entities/0/evidence/0/sourceRef", "u1"), maximumBytes: 16_000)
        XCTAssertNil(q.rejectedToolDraft)
        XCTAssertEqual(q.rejectedComponentDraft?.id, layout.id)
    }
    func testPatchCannotTurnUnsharedSourceIntoEvidenceOrAddHostApproval() async throws {
        let value = book(), host = DraftRepairHost()
        let access = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { await host.prepare($0, $1) })
        var q = try query(value, proposals: access)
        do { _ = try await q.execute(name: "knowledge_changes_propose", arguments: invalidKnowledge(), maximumBytes: 16_000); XCTFail("missing source") } catch { XCTAssertTrue(error is ReadingSourceReferenceError) }
        let draft = try XCTUnwrap(q.rejectedToolDraft)
        do { _ = try await q.execute(name: "tool_draft_repair", arguments: patch(draft.id, "/batch/knowledge/entities/0/evidence/0/sourceRef", "u2"), maximumBytes: 16_000); XCTFail("unshared") } catch { XCTAssertTrue(error is ReadingSourceReferenceError) }
        let current = try XCTUnwrap(q.rejectedToolDraft)
        let count = await host.calls.count; XCTAssertEqual(count, 0)
        do { _ = try await q.execute(name: "tool_draft_repair", arguments: ["draftID": current.id, "tool": "book_scheme_propose", "edits": []], maximumBytes: 16_000); XCTFail("tool override") } catch { }
        let stillCurrent = try XCTUnwrap(q.rejectedToolDraft); XCTAssertEqual(stillCurrent.id, current.id)
        let result = try await q.execute(name: "tool_draft_repair", arguments: patch(current.id, "/batch/knowledge/entities/0/evidence/0/sourceRef", "u1"), maximumBytes: 16_000)
        XCTAssertTrue(result.contains("needs_confirmation")); XCTAssertNil(q.rejectedToolDraft)
        let calls = await host.calls; XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(String(decoding: calls[0].1, as: UTF8.self).contains("黄盖乘风火攻。"))
        XCTAssertFalse(String(decoding: calls[0].1, as: UTF8.self).contains("未分享的后文"))
    }
    func testRepairToolCatalogAndDraftDoNotAddWritePermissions() throws {
        let value = book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: .init(unitID: "u1"))
        let names: ([[String: Any]]) -> [String] = { $0.compactMap { ($0["function"] as? [String: Any])?["name"] as? String } }
        XCTAssertFalse(names(ReadingQueryToolCatalog.schemas(snapshot: snapshot, host: nil, proposals: nil)).contains("tool_draft_repair"))
        let host = ReadingHostToolAccess(viewActions: ["component_show"], performViewAction: { _, _ in Data() })
        XCTAssertTrue(names(ReadingQueryToolCatalog.schemas(snapshot: snapshot, host: host, proposals: nil)).contains("tool_draft_repair"))
        var q = try query(value, host: host)
        q.rejectedToolDraft = ReadingToolDraft(tool: "knowledge_changes_propose", arguments: Data(#"{"batch":{"knowledge":{}}}"#.utf8))
        XCTAssertFalse(q.repairableToolNames.contains("knowledge_changes_propose"))
        XCTAssertThrowsError(try q.resolveToolDraft(name: "tool_draft_repair", arguments: patch(q.rejectedToolDraft!.id, "/batch/knowledge/newEntityIDs", [])))
    }
    func testEngineRepairStillWaitsForOriginalProposalReview() async throws {
        let value = book(), host = DraftRepairHost()
        let access = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { await host.prepare($0, $1) }, currentProject: { value }, awaitReview: { await host.review($0) })
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "按本页原文整理黄盖", project: value, settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u1"), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 4, proposalAccess: access, preferences: .init(interaction: .functional)) { messages, tools, _, _ in
            requests += 1
            if requests <= 2 {
                var name = "knowledge_changes_propose", arguments = self.invalidKnowledge()
                if requests == 2 {
                    let text = try XCTUnwrap(messages.last?["content"] as? String)
                    let receipt = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
                    let offer = try XCTUnwrap(receipt["repair"] as? [String: Any]); let id = try XCTUnwrap(offer["draftID"] as? String)
                    arguments = self.patch(id, "/batch/knowledge/entities/0/evidence/0/sourceRef", "u1"); name = "tool_draft_repair"
                    XCTAssertTrue(tools.contains { ($0["function"] as? [String: Any])?["name"] as? String == name })
                    let count = await host.calls.count; XCTAssertEqual(count, 0)
                }
                let text = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: "call-\(requests)", type: "function", function: .init(name: name, arguments: text))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            let text = messages.last?["content"] as? String ?? ""
            XCTAssertTrue(text.contains("review-repaired")); XCTAssertTrue(text.contains("success")); XCTAssertFalse(text.contains("needs_confirmation"))
            return .init(message: .init(role: "assistant", content: "已整理。[unit:u1]", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
        }
        let reviews = await host.reviews, count = await host.calls.count
        XCTAssertEqual(reviews, 1); XCTAssertEqual(count, 1); XCTAssertEqual(requests, 3)
        XCTAssertFalse(result.diagnostics.awaitingReview); XCTAssertEqual(result.diagnostics.toolCalls, 2)
    }
    func testMovingLargeGroupsDoesNotResendOrOverwriteTheirContents() throws {
        let text = String(repeating: "原始资料不应重新生成。", count: 3000)
        let raw: [String: Any] = ["batch": ["bookScheme": ["entities": [["summary": text]]]], "kept": "outside"]
        let draft = ReadingToolDraft(tool: "book_scheme_propose", arguments: try JSONSerialization.data(withJSONObject: raw))
        let edit: [String: Any] = ["draftID": draft.id, "targetTool": "knowledge_changes_propose", "edits": [["operation": "move", "from": "/batch/bookScheme", "path": "/batch/knowledge"]]]
        XCTAssertLessThan(try JSONSerialization.data(withJSONObject: edit).count, 512)
        let repaired = try draft.applying(edit), batch = try XCTUnwrap(repaired["batch"] as? [String: Any])
        XCTAssertNil(batch["bookScheme"])
        XCTAssertEqual((((batch["knowledge"] as? [String: Any])?["entities"] as? [[String: Any]])?.first?["summary"]) as? String, text)
        XCTAssertEqual(repaired["kept"] as? String, "outside")
        for (from, to) in [("/batch/bookScheme", "/kept"), ("/batch/bookScheme", "/batch/bookScheme/child"),
                           ("/batch/missing", "/batch/knowledge"), ("/batch/bookScheme", "/absent/knowledge")] {
            XCTAssertThrowsError(try draft.applying(["draftID": draft.id, "edits": [["operation": "move", "from": from, "path": to]]]))
        }
        XCTAssertTrue(String(decoding: draft.arguments, as: UTF8.self).contains("bookScheme"))
    }
    func testMisgroupedDraftCanChangeToAuthorizedProposalToolAndReentersEvidenceAndReview() async throws {
        let value = book(), host = DraftRepairHost()
        let access = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose", "book_scheme_propose"], prepare: { await host.prepare($0, $1) })
        var q = try query(value, proposals: access)
        let facts: [String: Any] = ["newEntityIDs": ["new"], "entities": [["id": "new", "typeID": "person", "name": "黄盖", "summary": "火攻", "properties": [:], "aliases": [], "evidence": [["sourceRef": "u1"]]]]]
        do { _ = try await q.execute(name: "book_scheme_propose", arguments: ["batch": ["bookScheme": facts]], maximumBytes: 16_000); XCTFail("must not discard facts") }
        catch { XCTAssertTrue(error is ReadingProposalShapeError) }
        let before = await host.calls.count; XCTAssertEqual(before, 0)
        let draft = try XCTUnwrap(q.rejectedToolDraft)
        let result = try await q.execute(name: "tool_draft_repair", arguments: ["draftID": draft.id, "targetTool": "knowledge_changes_propose", "edits": [["operation": "move", "from": "/batch/bookScheme", "path": "/batch/knowledge"]]], maximumBytes: 16_000)
        XCTAssertTrue(result.contains("needs_confirmation")); XCTAssertNil(q.rejectedToolDraft)
        let calls = await host.calls; XCTAssertEqual(calls.count, 1); XCTAssertEqual(calls.first?.0, "knowledge_changes_propose")
        let batch = try ReadingProposalTools.decode(name: "knowledge_changes_propose", arguments: calls[0].1)
        XCTAssertEqual(batch.knowledge?.entities?.first?.evidence.first?.quote, "黄盖乘风火攻。")
        XCTAssertNil(batch.bookScheme); XCTAssertTrue(q.project?.entities.isEmpty == true)
    }
    func testChangingDraftToolCannotAcquireAnUnsharedSourceOrNewPermission() async throws {
        let value = book(), host = DraftRepairHost()
        let onlyScheme = ReadingProposalToolAccess(proposalTools: ["book_scheme_propose"], prepare: { await host.prepare($0, $1) })
        var q = try query(value, proposals: onlyScheme)
        q.rejectedToolDraft = ReadingToolDraft(tool: "book_scheme_propose", arguments: Data(#"{"batch":{"bookScheme":{"entities":[]}}}"#.utf8))
        let draft = try XCTUnwrap(q.rejectedToolDraft)
        XCTAssertThrowsError(try q.resolveToolDraft(name: "tool_draft_repair", arguments: ["draftID": draft.id, "targetTool": "knowledge_changes_propose", "edits": [["operation": "move", "from": "/batch/bookScheme", "path": "/batch/knowledge"]]]))
        let allowed = ReadingProposalToolAccess(proposalTools: ["book_scheme_propose", "knowledge_changes_propose"], prepare: { await host.prepare($0, $1) })
        q = try query(value, proposals: allowed)
        q.rejectedToolDraft = ReadingToolDraft(tool: "book_scheme_propose", arguments: try JSONSerialization.data(withJSONObject: ["batch": ["bookScheme": ["newEntityIDs": ["new"], "entities": [["id": "new", "typeID": "person", "name": "黄盖", "summary": "", "aliases": [], "properties": [:], "evidence": [["sourceRef": "u2"]]]]]]]))
        let unshared = try XCTUnwrap(q.rejectedToolDraft)
        do { _ = try await q.execute(name: "tool_draft_repair", arguments: ["draftID": unshared.id, "targetTool": "knowledge_changes_propose", "edits": [["operation": "move", "from": "/batch/bookScheme", "path": "/batch/knowledge"]]], maximumBytes: 16_000); XCTFail("unshared source") }
        catch { XCTAssertTrue(error is ReadingSourceReferenceError) }
        let calls = await host.calls.count; XCTAssertEqual(calls, 0)
    }
    func testEngineExplainsMisgroupedFieldsAndAcceptsAMoveOnlyAfterFullReview() async throws {
        let value = book(), host = DraftRepairHost()
        let access = ReadingProposalToolAccess(proposalTools: ["book_scheme_propose", "knowledge_changes_propose"], prepare: { await host.prepare($0, $1) }, currentProject: { value }, awaitReview: { await host.review($0) })
        var request = 0
        let result = try await ReadingAnswerEngine.run(question: "整理火攻资料", project: value, settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u1"), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 4, proposalAccess: access, preferences: .init(interaction: .functional)) { messages, _, _, _ in
            request += 1
            if request < 3 {
                var tool = "book_scheme_propose"
                var arguments: [String: Any] = ["batch": ["bookScheme": ["newEntityIDs": ["new"], "entities": [["id": "new", "typeID": "person", "name": "黄盖", "summary": "火攻", "properties": [:], "aliases": [], "evidence": [["sourceRef": "u1"]]]]]]]
                if request == 2 {
                    let text = try XCTUnwrap(messages.last?["content"] as? String)
                    let receipt = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
                    XCTAssertEqual(receipt["ok"] as? Bool, false)
                    XCTAssertFalse((receipt["shapeIssues"] as? [[String: String]] ?? []).isEmpty)
                    let move = try XCTUnwrap((receipt["groupMoves"] as? [[String: String]])?.first)
                    let repair = try XCTUnwrap(receipt["repair"] as? [String: Any])
                    arguments = ["draftID": try XCTUnwrap(repair["draftID"]), "targetTool": try XCTUnwrap(move["targetTool"]), "edits": [["operation": "move", "from": try XCTUnwrap(move["from"]), "path": try XCTUnwrap(move["path"])]]]
                    tool = "tool_draft_repair"
                    let count = await host.calls.count; XCTAssertEqual(count, 0)
                }
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: "shape-\(request)", type: "function", function: .init(name: tool, arguments: String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
            }
            return .init(message: .init(role: "assistant", content: "已整理。[unit:u1]", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
        }
        let calls = await host.calls, reviews = await host.reviews
        XCTAssertEqual(request, 3); XCTAssertEqual(reviews, 1); XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.0, "knowledge_changes_propose"); XCTAssertFalse(result.diagnostics.awaitingReview)
    }
}
