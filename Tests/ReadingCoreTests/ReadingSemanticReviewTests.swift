import Foundation
import XCTest
@testable import ReadingCore

final class ReadingSemanticReviewTests: XCTestCase {
    private let source = "Lin handed the key to Qiao. Qiao still has it; the guard did not arrive."
    private let wrong = "The guard received the key. [doc:shared]"
    private let corrected = "Qiao still has the key. [doc:shared]"
    private func fixture(supplement: String? = nil) throws -> ReadingQuerySession {
        var project = BookProject(title: "Investigation", originalName: "source.txt", sourceHash: "source",
                                  units: [.init(id: "u1", order: 0, chapter: "One", page: 1, text: "Source page.")])
        project.documents = [.init(id: "shared", title: "Shared note"), .init(id: "private", title: "Private note")]
        if supplement != nil { project.documents.append(.init(id: "supplement", title: "Survey notes")) }
        let shared = supplement == nil ? ["shared"] : ["shared", "supplement"]
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .notes, in: project, documentIDs: shared)
        var documents = ["shared": source, "private": "PRIVATE_UNSHARED"]
        documents["supplement"] = supplement
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil,
            providedDocuments: documents, project: project)
        session.documentExcerpts = [("shared", source)]
        if let supplement { session.documentExcerpts.append(("supplement", supplement)) }
        return session
    }
    private func text(_ content: String, cost: Int = 20, finish: String = "stop") -> ProviderClient.Result {
        .init(message: .init(role: "assistant", content: content, refusal: nil, tool_calls: nil, reasoning_content: nil),
              finishReason: finish, tokenCost: cost)
    }
    private func json(_ value: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }
    private func issue(claim: String? = nil, quote: String? = nil, id: String = "doc:shared", missing: String = "") throws -> String {
        try json(["status": "issues", "issues": [["claim": claim ?? "The guard received the key.", "sourceID": id,
            "quote": quote ?? "the guard did not arrive", "missingText": missing, "reason": "The answer reverses the recorded outcome."]]])
    }
    private func run(session: ReadingQuerySession? = nil, draft: String? = nil, requests: Int = 8, used: Int = 0, limit: Int = 128_000,
                     request: ReadingAnswerEngine.Request) async throws -> ReadingSemanticReview.Result {
        try await ReadingSemanticReview.run(question: "Who has the key?", draft: draft ?? wrong, session: try session ?? fixture(),
            originalMessages: [["role": "system", "content": "Original reading instructions"],
                ["role": "user", "content": "ORIGINAL_HISTORY_CANARY"], ["role": "user", "content": "Who has the key?"]],
            model: "offline", window: limit, outputReserve: 512, operationLimit: limit, remainingRequests: requests,
            used: used, requests: 0, request: request)
    }
    private func string(_ messages: [[String: Any]]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: messages), as: UTF8.self)
    }

    func testPacketContainsOnlyActuallySuppliedCitedEvidence() throws {
        let s = try fixture(), packet = try XCTUnwrap(ReadingSemanticReview.packet(draft: wrong, session: s))
        XCTAssertEqual(Set(packet.fragments.keys), ["doc:shared"])
        XCTAssertTrue(packet.text.contains(source)); XCTAssertFalse(packet.text.contains("PRIVATE_UNSHARED"))
        XCTAssertNil(try ReadingSemanticReview.packet(draft: "Uncited explanation", session: s))
        XCTAssertNil(try ReadingSemanticReview.packet(draft: "[doc:private]", session: s))
        XCTAssertNil(try ReadingSemanticReview.packet(draft: String(repeating: "x", count: 12_001) + "[doc:shared]", session: s))
    }
    func testAttributionPreflightRequiresLiteralSupportAndFindsOnlyTheAffectedFields() throws {
        let original = "I saw the empty cistern. In a typical year water returns during the thaw, the caretaker said."
        let unit = SourceUnit(id: "observations", order: 1, chapter: "Field Notes", page: 3, text: original)
        let book = BookProject(title: "Field Notes", originalName: "field.txt", sourceHash: "field", units: [unit,
            .init(id: "excluded", order: 2, chapter: "Notes", page: 4, text: "PRIVATE_UNSHARED")])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: unit.id, page: 3))
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        _ = try session.initialSource(maximumBytes: 4_000, preloadWholeScope: true)
        let claim = "亲见融雪时水回来了"
        let evidence = ["unitID": unit.id, "quote": original]
        let rows: [[String: Any]] = [
            ["name": "水池", "summary": "作者亲见空池。", "evidence": [evidence]],
            ["name": "季节变动", "properties": ["note/status": claim], "evidence": [evidence]]
        ]
        let data = try JSONSerialization.data(withJSONObject: ["batch": ["knowledge": ["entities": rows]]])
        let audit = try XCTUnwrap(ReadingSourceAttributionReview.prepare(data, session: session))
        XCTAssertTrue(ReadingSourceAttributionReview.requested("請區分作者親見與轉述"))
        XCTAssertFalse(ReadingSourceAttributionReview.requested("按事件先后描述这段时间轴"))
        XCTAssertEqual(Set(audit.packet.fragments.keys), ["unit:observations"])
        XCTAssertFalse(audit.packet.text.contains("PRIVATE_UNSHARED"))
        XCTAssertTrue(audit.messages(question: "区分亲见和转述").allSatisfy { $0["role"] as? String != "assistant" })
        let finding = try issue(claim: claim, quote: "the caretaker said", id: "unit:observations")
        let feedback = try audit.issues(finding)
        XCTAssertEqual(feedback.map { $0["path"] as? String }, ["/batch/knowledge/entities/1/properties/note~1status"])
        XCTAssertEqual(feedback.first?["quote"] as? String, "the caretaker said")
        let concise = try json(["status": "issues", "issues": [["claim": claim, "sourceID": "unit:observations",
            "quote": "the caretaker said", "reason": "The source attributes the account to the caretaker."]]])
        XCTAssertEqual(try audit.issues(concise).first?["path"] as? String, feedback.first?["path"] as? String)
        XCTAssertThrowsError(try ReadingSemanticReview.parse(concise, draft: audit.draft, packet: audit.packet))
        XCTAssertThrowsError(try audit.issues(issue(claim: claim, quote: "invented proof", id: "unit:observations")))
        XCTAssertThrowsError(try audit.issues(issue(claim: "/batch/knowledge/entities/1/name", quote: "the caretaker said", id: "unit:observations")))
    }
    func testAttributionReviewerRepairsItsOwnQuoteBeforeTheHostCanWrite() async throws {
        let original = "The pool was empty. The keeper usually sees water in spring. The traveller left before spring."
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("attribution-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("field.txt")
        let bytes = Data(original.utf8)
        try bytes.write(to: file)
        let repo = LibraryRepository(rootURL: folder.appendingPathComponent("library"))
        let book = try await repo.create(BookProject(title: "Field Notes", originalName: "field.txt", sourceHash: try BookImporter.sha256(bytes),
            units: [.init(id: "first", order: 0, chapter: "Log", text: original)]), sourceURL: file)
        let grant = try await repo.issueChangeGrant(bookID: book.id, permissions: [.knowledge], allowedUnitIDs: ["first"], requiresReceipts: false, reason: "回归")
        let host = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { name, data in
            let proposal = try await repo.prepareChanges(ReadingProposalTools.decode(name: name, arguments: data), grant: grant)
            let commit = try await repo.commitChanges(proposalID: proposal.id, grant: grant)
            return try JSONSerialization.data(withJSONObject: ["ok": true, "applied": true, "status": "success", "operationID": commit.receipt.operationID])
        }, currentProject: { try await repo.loadAll().first })
        let claim = "旅人亲见泉水在春天回流", corrected = "看守人概述春天通常会有水。"
        let entry = ControlledChangeBatch(knowledge: .init(types: [.init(id: "seen", name: "见闻")],
            entities: [.init(id: "pool", typeID: "seen", name: "泉水", summary: claim, evidence: [.init(unitID: "first", quote: original)])],
            newTypeIDs: ["seen"], newEntityIDs: ["pool"]))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        func call(_ name: String, _ args: [String: Any]) throws -> ProviderClient.Result {
            let turn = ProviderClient.ToolCall(id: name, type: "function", function: .init(name: name, arguments: try json(args)))
            return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [turn], reasoning_content: nil),
                         finishReason: "tool_calls", tokenCost: 20)
        }
        var calls = 0
        _ = try await ReadingAnswerEngine.run(question: "区分作者亲见和转述，再保存。", project: book,
            settings: .init(model: "offline", maxOutputTokens: 1000), documents: [:], context: .init(unitID: "first"),
            scope: .book, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000,
            remainingRequests: 12, proposalAccess: host, preferences: .init(interaction: .functional)) { messages, tools, _, _ in
                calls += 1
                switch calls {
                case 1: return try call("source_read", ["id": "first"])
                case 2: return try call("knowledge_changes_propose", ["batch": body])
                case 3:
                    guard messages.count == 3, tools.isEmpty else {
                        throw ReadingError.invalid("Attribution fixture did not reach review: " + (messages.last?["content"] as? String ?? ""))
                    }
                    let stillEmpty = try await repo.loadAll().first?.entities.isEmpty
                    XCTAssertEqual(stillEmpty, true)
                    return try self.text(self.issue(claim: claim, quote: "The pool was empty. The traveller left before spring.", id: "unit:first"))
                case 4:
                    XCTAssertEqual(messages.count, 5); XCTAssertTrue(tools.isEmpty)
                    XCTAssertTrue((messages.last?["content"] as? String)?.contains("勿拼接原句") == true)
                    return try self.text(self.issue(claim: claim, quote: "The keeper usually sees water in spring.", id: "unit:first"))
                case 5:
                    let receiptText = try XCTUnwrap(messages.last(where: { $0["role"] as? String == "tool" })?["content"] as? String)
                    let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(receiptText.utf8)) as? [String: Any])
                    let draft = try XCTUnwrap((receipt["repair"] as? [String: Any])?["draftID"] as? String)
                    return try call("tool_draft_repair", ["draftID": draft, "edits": [["operation": "set", "path": "/batch/knowledge/entities/0/summary", "value": corrected]]])
                case 6:
                    XCTAssertEqual(messages.count, 3); XCTAssertTrue(tools.isEmpty)
                    XCTAssertTrue(try self.string(messages).contains(corrected))
                    return self.text(#"{"status":"supported","issues":[]}"#)
                case 7: return self.text(corrected + " [unit:first]")
                default: return self.text(#"{"status":"supported","issues":[]}"#)
                }
            }
        let saved = try await repo.loadAll().first
        XCTAssertEqual(saved?.entities.map(\.summary), [corrected])
        XCTAssertEqual(saved?.controlledChanges?.receipts.count, 1)
        XCTAssertEqual(calls, 8)
    }
    func testIndependentAuditGetsSoftwarePageAndExactQuoteEvenWithoutUnitMarker() throws {
        let excerpt = "The survey resumed at noon."
        let text = "Printed page 11\n" + excerpt + "\nThe camp moved the next day."
        let unit = SourceUnit(id: "field-report", order: 1, chapter: "Findings", page: 26, text: text)
        let book = BookProject(id: "report", title: "Field Report", originalName: "report.pdf", sourceHash: "findings", units: [unit])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: unit.id, page: 26))
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        _ = try session.initialSource(maximumBytes: 4_000)
        let proof = Evidence(unitID: unit.id, quote: excerpt)
        let marker = try XCTUnwrap(session.answerQuoteMarker(for: proof))
        try session.retainAnswerQuote(proof)
        let id = String(marker.dropFirst().dropLast())
        let checked = try XCTUnwrap(ReadingSemanticReview.packet(draft: "The report locates this on PDF page 26.\n\(marker)", session: session))
        XCTAssertTrue(checked.text.contains("软件阅读位置：PDF 第 26 页"))
        XCTAssertTrue(checked.text.contains("Printed page 11"))
        XCTAssertTrue(checked.text.contains("【已核原句 \(marker) · [unit:field-report]】\n" + excerpt))
        XCTAssertEqual(checked.fragments[id], [excerpt])
        XCTAssertNil(try ReadingSemanticReview.packet(draft: "[quote:source-unissued]", session: session))
    }

    func testReviewRevisionHidesTheScreenHeaderBeforePublication() async throws {
        var calls = 0
        let result = try await run { _, _, _, _ in
            calls += 1
            if calls == 1 { return try self.text(self.issue()) }
            if calls == 2 { return self.text("[screen:current]\n\n" + self.corrected) }
            return self.text(#"{"status":"supported","issues":[]}"#)
        }
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(result.answer, corrected)
        XCTAssertFalse(result.answer.contains("[screen:current]"))
    }
    func testFreshReviewerHasNoOriginalHistoryOrTools() async throws {
        var calls = 0
        let result = try await run { messages, tools, _, final in
            calls += 1; XCTAssertEqual(messages.count, 3); XCTAssertTrue(final); XCTAssertTrue(tools.isEmpty)
            let raw = try self.string(messages)
            XCTAssertFalse(raw.contains("ORIGINAL_HISTORY_CANARY")); XCTAssertFalse(raw.contains("PRIVATE_UNSHARED"))
            XCTAssertFalse(messages.contains { $0["role"] as? String == "assistant" })
            return self.text(#"{"status":"supported","issues":[]}"#)
        }
        XCTAssertEqual(calls, 1); XCTAssertEqual(result.answer, wrong)
        XCTAssertTrue(result.notice.contains("独立上下文核对")); XCTAssertEqual(result.used, 20)
    }
    func testFindingsReturnToOriginalConversationThenRecheckStartsFresh() async throws {
        let s = try fixture(); var calls = 0
        let result = try await run(session: s) { messages, tools, _, _ in
            calls += 1; XCTAssertTrue(tools.isEmpty)
            let raw = try self.string(messages)
            if calls == 1 { XCTAssertFalse(raw.contains("ORIGINAL_HISTORY_CANARY")); return self.text(try self.issue()) }
            if calls == 2 {
                XCTAssertTrue(raw.contains("ORIGINAL_HISTORY_CANARY")); XCTAssertTrue(raw.contains("The guard received the key."))
                XCTAssertTrue(raw.contains("the guard did not arrive"))
                XCTAssertEqual(messages.last?["role"] as? String, "system")
                XCTAssertTrue((messages.last?["content"] as? String)?.contains("不是读者的新发言") == true)
                return self.text(self.corrected)
            }
            XCTAssertEqual(messages.count, 3); XCTAssertFalse(raw.contains("ORIGINAL_HISTORY_CANARY"))
            XCTAssertTrue(raw.contains(self.corrected)); XCTAssertFalse(raw.contains("The answer reverses"))
            return self.text(#"{"status":"supported","issues":[]}"#)
        }
        XCTAssertEqual(calls, 3); XCTAssertEqual(result.answer, corrected); XCTAssertEqual(result.requests, 3)
        XCTAssertEqual(s.documentExcerpts.map(\.1), [source]); XCTAssertTrue(s.sourceExcerpts.isEmpty)
    }

    func testFocusedRecheckKeepsTheFullAnswerAndSendsOnlyRevisedParagraphAndItsEvidence() async throws {
        let supplement = String(repeating: "The team measured the spillway after the thaw. ", count: 20)
        let unchanged = "Water measurements were made after the thaw. [doc:supplement]"
        let before = wrong + "\n\n" + unchanged
        let after = corrected + "\n\n" + unchanged
        let session = try fixture(supplement: supplement)
        var calls = 0
        let result = try await run(session: session, draft: before) { messages, tools, _, _ in
            calls += 1
            XCTAssertTrue(tools.isEmpty)
            let raw = try self.string(messages)
            if calls == 1 {
                XCTAssertTrue(raw.contains(unchanged)); XCTAssertTrue(raw.contains(supplement))
                return self.text(try self.issue())
            }
            if calls == 2 { return self.text(after) }
            XCTAssertEqual(messages.count, 3)
            XCTAssertTrue(raw.contains("这轮只独立核对修订后的段落"))
            XCTAssertTrue(raw.contains(self.corrected)); XCTAssertTrue(raw.contains(self.source))
            for excluded in [unchanged, "spillway", "doc:supplement", "ORIGINAL_HISTORY_CANARY", "The answer reverses"] {
                XCTAssertFalse(raw.contains(excluded))
            }
            return self.text(#"{"status":"supported","issues":[]}"#)
        }
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(result.answer, after)
        XCTAssertTrue(result.notice.contains("复核了1段"))
    }

    func testRecheckCanAskForTheFullAnswerWhenTheChangedParagraphNeedsContext() async throws {
        let supplement = String(repeating: "The other observers were still on the quay. ", count: 22)
        let unchanged = "The notes locate the other observers on the quay. [doc:supplement]"
        let before = unchanged + "\n\n" + wrong
        let after = unchanged + "\n\n" + corrected
        let session = try fixture(supplement: supplement)
        var calls = 0
        let result = try await run(session: session, draft: before) { messages, _, _, _ in
            calls += 1
            let raw = try self.string(messages)
            switch calls {
            case 1: return self.text(try self.issue())
            case 2: return self.text(after)
            case 3:
                XCTAssertFalse(raw.contains(unchanged))
                return self.text(#"{"status":"insufficient","issues":[]}"#)
            default:
                XCTAssertTrue(raw.contains(unchanged)); XCTAssertTrue(raw.contains(supplement))
                XCTAssertTrue(raw.contains(self.corrected))
                XCTAssertFalse(raw.contains("这轮只独立核对修订后的段落"))
                XCTAssertFalse(raw.contains("ORIGINAL_HISTORY_CANARY"))
                return self.text(#"{"status":"supported","issues":[]}"#)
            }
        }
        XCTAssertEqual(calls, 4)
        XCTAssertEqual(result.answer, after)
        XCTAssertTrue(result.notice.contains("已用独立上下文"))
    }

    func testAmbiguousOrStructuralChangesUseFullRecheck() throws {
        let s = try fixture(supplement: String(repeating: "The harbour was quiet. ", count: 30))
        let unchanged = "The harbour account supplies a separate observation. [doc:supplement]"
        let cases = [
            (wrong + "\n\n" + wrong + "\n\n" + unchanged, corrected + "\n\n" + wrong + "\n\n" + unchanged),
            (wrong + "\n\n" + unchanged, corrected + "\n\n" + unchanged + "\n\nAdditional reading."),
            (wrong + "\n\n" + unchanged, "## " + corrected + "\n\n" + unchanged),
            (wrong + "\n\n" + unchanged, wrong + "\n\n" + unchanged.replacingOccurrences(of: "separate", with: "earlier"))
        ]
        for (before, after) in cases {
            let first = try XCTUnwrap(ReadingSemanticReview.packet(draft: before, session: s))
            let verdict = try ReadingSemanticReview.parse(issue(), draft: before, packet: first)
            let full = try XCTUnwrap(ReadingSemanticReview.packet(draft: after, session: s))
            XCTAssertNil(try ReadingSemanticReview.focusedRecheck(previous: before, revised: after, verdict: verdict, full: full, session: s))
        }
    }
    func testInvalidReviewerFormatGetsFeedbackWithinSameAuditOnly() async throws {
        var calls = 0
        let result = try await run { messages, _, _, _ in
            calls += 1
            if calls == 1 { return self.text("not JSON") }
            XCTAssertEqual(messages.count, 5)
            XCTAssertEqual(messages.last?["role"] as? String, "system")
            let raw = try self.string(messages)
            XCTAssertTrue(raw.contains("not JSON")); XCTAssertTrue(raw.contains("软件格式反馈"))
            XCTAssertFalse(raw.contains("ORIGINAL_HISTORY_CANARY"))
            return self.text(#"{"status":"supported","issues":[]}"#)
        }
        XCTAssertEqual(calls, 2); XCTAssertEqual(result.answer, wrong)
        XCTAssertTrue(result.notice.contains("已用独立上下文"))
    }
    func testForgedClaimQuoteOrPrivateIdentityCannotBecomeCorrectionFeedback() throws {
        let packet = try XCTUnwrap(ReadingSemanticReview.packet(draft: wrong, session: fixture()))
        for raw in [try issue(claim: "not in the answer"), try issue(quote: "not in the source"), try issue(id: "doc:private"), try issue(id: "shared")] {
            XCTAssertThrowsError(try ReadingSemanticReview.parse(raw, draft: wrong, packet: packet))
        }
        XCTAssertEqual(try ReadingSemanticReview.parse(issue(id: "[doc:shared]"), draft: wrong, packet: packet).findings.first?.sourceID, "doc:shared")
    }
    func testDuplicateKeysAndInconsistentStatusNeverPass() throws {
        let packet = try XCTUnwrap(ReadingSemanticReview.packet(draft: wrong, session: fixture()))
        for raw in [#"{"status":"supported","status":"issues","issues":[]}"#,
                    #"{"status":"issues","issues":[]}"#, #"{"status":"supported","issues":[],"save":true}"#,
                    #"{"status":"supported","issues":"none"}"#] {
            XCTAssertThrowsError(try ReadingSemanticReview.parse(raw, draft: wrong, packet: packet))
        }
    }
    func testInsufficientEvidenceCanAbstainWithoutInventingAQuote() async throws {
        var calls = 0
        let result = try await run { _, _, _, _ in
            calls += 1; return self.text(#"{"status":"insufficient","issues":[]}"#)
        }
        XCTAssertEqual(calls, 1); XCTAssertEqual(result.answer, wrong)
        XCTAssertTrue(result.notice.contains("证据不足")); XCTAssertFalse(result.notice.contains("已用独立上下文核对"))
    }
    func testInsufficientFindingMayStateMissingEvidenceButCannotForgePresentQuote() throws {
        let packet = try XCTUnwrap(ReadingSemanticReview.packet(draft: wrong, session: fixture()))
        let row: [String: Any] = ["status": "insufficient", "issues": [["claim": "The guard received the key.",
            "sourceID": "doc:shared", "quote": "", "missingText": "", "reason": "The provided record does not establish this conclusion."]]]
        XCTAssertEqual(try ReadingSemanticReview.parse(json(row), draft: wrong, packet: packet).status, "insufficient")
        let forged = try json(["status": "insufficient", "issues": [["claim": "The guard received the key.",
            "sourceID": "doc:shared", "quote": "FORGED", "missingText": "", "reason": "Missing evidence"]]])
        XCTAssertThrowsError(try ReadingSemanticReview.parse(forged, draft: wrong, packet: packet))
    }
    func testFalseAbsenceInLaterParagraphReturnsToReviewerBeforeAnyRevision() async throws {
        var s = try fixture(); let full = source + "\n\nOpen question: Why was the gate locked?"
        s.documentExcerpts = [("shared", full)]
        let draft = "The note leaves this question open: Why was the gate locked? [doc:shared]"
        var calls = 0
        let result = try await run(session: s, draft: draft) { messages, tools, _, _ in
            calls += 1; XCTAssertTrue(tools.isEmpty)
            if calls == 1 { return self.text(try self.issue(claim: "The note leaves this question open:", missing: "Why was the gate locked?")) }
            let raw = try self.string(messages)
            XCTAssertEqual(messages.count, 5); XCTAssertTrue(raw.contains("Open question: Why was the gate locked?"))
            XCTAssertTrue(raw.contains("missingText")); XCTAssertFalse(raw.contains("ORIGINAL_HISTORY_CANARY"))
            return self.text(#"{"status":"supported","issues":[]}"#)
        }
        XCTAssertEqual(calls, 2); XCTAssertEqual(result.answer, draft); XCTAssertTrue(result.notice.contains("已用独立上下文"))
    }
    func testLayoutQuotationRestoresActualSourceBeforeRevisionWithoutFormatRetry() async throws {
        var s = try fixture()
        let actual = "甲把钥匙交给乙。\n乙仍保管钥匙，\r\n守卫尚未到场。"
        s.documentExcerpts = [("shared", actual)]
        let flat = "甲把钥匙交给乙。乙仍保管钥匙，守卫尚未到场。"
        var calls = 0
        let result = try await run(session: s) { messages, tools, _, _ in
            calls += 1; XCTAssertTrue(tools.isEmpty)
            if calls == 1 { return self.text(try self.issue(quote: flat)) }
            if calls == 2 {
                let feedback = (messages.last!["content"] as! String).components(separatedBy: "\n")[1]
                let rows = try JSONSerialization.jsonObject(with: Data(feedback.utf8)) as! [[String: Any]]
                XCTAssertEqual(rows.first?["quote"] as? String, actual)
                XCTAssertTrue(try self.string(messages).contains("ORIGINAL_HISTORY_CANARY"))
                return self.text(self.corrected)
            }
            XCTAssertEqual(messages.count, 3)
            return self.text(#"{"status":"supported","issues":[]}"#)
        }
        XCTAssertEqual(calls, 3); XCTAssertEqual(result.answer, corrected)
        XCTAssertTrue(result.notice.contains("已用独立上下文")); XCTAssertEqual(s.documentExcerpts.first?.1, actual)
    }
    func testReviewQuotePreservesExactDuplicatesAndRestoresUniqueLayoutSpan() {
        XCTAssertEqual(ReadingReviewQuote.resolve("甲乙", fragments: ["甲乙；甲乙"]), "甲乙")
        XCTAssertEqual(ReadingReviewQuote.resolve("甲乙，丙丁", fragments: ["前言。甲\n乙，\r\n丙丁。后文"]), "甲\n乙，\r\n丙丁")
        XCTAssertNil(ReadingReviewQuote.resolve("甲乙", fragments: ["甲\n乙；甲\n乙"]))
        XCTAssertNil(ReadingReviewQuote.resolve("甲乙", fragments: ["甲\n乙", "甲\r\n乙"]))
    }
    func testReviewQuoteCannotCrossFragmentsOrChangeNonLayoutText() {
        XCTAssertNil(ReadingReviewQuote.resolve("甲乙", fragments: ["甲", "乙"]))
        XCTAssertNil(ReadingReviewQuote.resolve("甲乙", fragments: ["甲\n丙"]))
        XCTAssertNil(ReadingReviewQuote.resolve("甲乙，丙", fragments: ["甲\n乙；丙"]))
        XCTAssertNil(ReadingReviewQuote.resolve("甲 乙", fragments: ["甲\n乙"]))
        XCTAssertNil(ReadingReviewQuote.resolve("甲乙", fragments: ["甲 乙"]))
        XCTAssertNil(ReadingReviewQuote.resolve("甲乙", fragments: ["甲\n\n乙"]))
    }
    func testReviewQuoteKeepsAlphabeticWordBoundariesAndSpellingLiteral() {
        XCTAssertEqual(ReadingReviewQuote.resolve("not able", fragments: ["was not\nable to travel"]), "not\nable")
        XCTAssertNil(ReadingReviewQuote.resolve("notable", fragments: ["was not\nable to travel"]))
        XCTAssertNil(ReadingReviewQuote.resolve("received", fragments: ["recei\nved"]))
        XCTAssertNil(ReadingReviewQuote.resolve("guard did arrive", fragments: ["guard did not\narrive"]))
        XCTAssertNil(ReadingReviewQuote.resolve("not able", fragments: ["not  able"]))
    }
    func testReviewQuoteUTF16MappingKeepsSupplementaryCharactersAndSourceBytes() {
        let actual = "😀𠀀\n乙🧭"
        let restored = ReadingReviewQuote.resolve("𠀀乙", fragments: [actual])
        XCTAssertEqual(restored, "𠀀\n乙")
        XCTAssertTrue(SourceTextLiteral.contains(restored ?? "", in: actual))
        XCTAssertNil(ReadingReviewQuote.resolve("𠀀丙", fragments: [actual]))
    }
    func testReviewQuoteDoesNotNormalizeUnicodeOrAttachCombiningMarks() {
        XCTAssertNil(ReadingReviewQuote.resolve("é乙", fragments: ["e\u{301}乙"]))
        XCTAssertNil(ReadingReviewQuote.resolve("é 乙", fragments: ["e\u{301}\n乙"]))
        XCTAssertNil(ReadingReviewQuote.resolve("甲\u{301}乙", fragments: ["甲\n\u{301}乙"]))
        XCTAssertNil(ReadingReviewQuote.resolve("甲乙", fragments: ["甲\u{200D}\n乙"]))
    }
    func testReviewQuoteSupportsKanaButRetainsSpacedLanguageBoundary() {
        XCTAssertEqual(ReadingReviewQuote.resolve("カナ", fragments: ["カ\nナ"]), "カ\nナ")
        XCTAssertEqual(ReadingReviewQuote.resolve("안 돼", fragments: ["안\n돼"]), "안\n돼")
        XCTAssertNil(ReadingReviewQuote.resolve("안돼", fragments: ["안\n돼"]))
    }
    func testCanonicalReviewQuoteStillCannotUseAnotherOrUnsharedSource() throws {
        let packet = ReadingSemanticReview.Packet(text: "unused", fragments: ["doc:shared": ["甲\n乙"], "doc:other": ["丙\n丁"]])
        let canonical = try ReadingSemanticReview.parse(issue(quote: "甲乙"), draft: wrong, packet: packet)
        XCTAssertEqual(canonical.findings.first?.quote, "甲\n乙")
        XCTAssertThrowsError(try ReadingSemanticReview.parse(issue(quote: "丙丁"), draft: wrong, packet: packet))
        XCTAssertThrowsError(try ReadingSemanticReview.parse(issue(quote: "甲乙", id: "doc:private"), draft: wrong, packet: packet))
        XCTAssertTrue(SourceTextLiteral.contains(canonical.findings.first?.quote ?? "", in: "甲\n乙"))
    }
    func testActuallyAbsentTextIsAcceptedButInventedMissingTextIsNot() throws {
        let packet = try XCTUnwrap(ReadingSemanticReview.packet(draft: wrong, session: fixture()))
        let valid = try ReadingSemanticReview.parse(issue(missing: "guard received the key"), draft: wrong, packet: packet)
        XCTAssertEqual(valid.findings.first?.missingText, "guard received the key")
        XCTAssertThrowsError(try ReadingSemanticReview.parse(issue(missing: "not in the answer"), draft: wrong, packet: packet))
    }
    func testRepeatedFalseAbsencePreservesAnswerWithoutForwardingToOriginalConversation() async throws {
        let draft = "Qiao still has it; the guard did not arrive. [doc:shared]"
        var calls = 0
        let result = try await run(draft: draft) { messages, _, _, _ in
            calls += 1; XCTAssertFalse(try self.string(messages).contains("ORIGINAL_HISTORY_CANARY"))
            return self.text(try self.issue(claim: "Qiao still has it", missing: "Qiao still has it"))
        }
        XCTAssertEqual(calls, 2); XCTAssertEqual(result.answer, draft)
        XCTAssertTrue(result.notice.contains("未完成")); XCTAssertFalse(result.notice.contains("已用独立上下文"))
    }
    func testAbsenceCheckDoesNotReadUnsharedMaterial() throws {
        let draft = "PRIVATE_UNSHARED received the key. [doc:shared]"
        let packet = try XCTUnwrap(ReadingSemanticReview.packet(draft: draft, session: fixture()))
        let result = try ReadingSemanticReview.parse(issue(claim: "PRIVATE_UNSHARED received the key.", missing: "PRIVATE_UNSHARED"), draft: draft, packet: packet)
        XCTAssertEqual(result.findings.first?.missingText, "PRIVATE_UNSHARED")
        XCTAssertNil(packet.fragments["doc:private"])
    }
    func testRepeatedInvalidReviewerStopsWithoutChangingAnswer() async throws {
        var calls = 0
        let result = try await run { _, _, _, _ in calls += 1; return self.text(try self.issue(quote: "FORGED")) }
        XCTAssertEqual(calls, 2); XCTAssertEqual(result.answer, wrong)
        XCTAssertTrue(result.notice.contains("未完成")); XCTAssertFalse(result.notice.contains("已用独立上下文核对"))
    }
    func testWrongRevisionCitationPreservesDraftAndAddsVisibleWarning() async throws {
        var calls = 0
        let result = try await run { _, _, _, _ in
            calls += 1; return calls == 1 ? self.text(try self.issue()) : self.text("Hidden evidence [doc:private]")
        }
        XCTAssertEqual(calls, 2); XCTAssertTrue(result.answer.contains(wrong))
        XCTAssertFalse(result.answer.contains("Hidden evidence")); XCTAssertTrue(result.answer.hasPrefix("> 核对提示"))
        XCTAssertTrue(result.notice.contains("出处未通过"))
    }
    func testUnchangedRevisionStopsWithoutAnotherAudit() async throws {
        var calls = 0
        let result = try await run { _, _, _, _ in
            calls += 1
            return calls == 2 || calls == 4 ? self.text(self.wrong) : self.text(try self.issue())
        }
        XCTAssertEqual(calls, 2); XCTAssertTrue(result.answer.contains(wrong)); XCTAssertTrue(result.answer.hasPrefix("> 核对提示"))
        XCTAssertEqual(result.requests, 2); XCTAssertEqual(result.used, 40)
        XCTAssertTrue(result.notice.contains("修订原样返回")); XCTAssertFalse(result.notice.contains("已用独立上下文核对"))
    }
    func testCitationPunctuationOnlyRevisionAlsoStopsWithoutAnotherAudit() async throws {
        var calls = 0
        let result = try await run { _, _, _, _ in
            calls += 1
            return calls == 1 ? self.text(try self.issue()) : self.text(self.wrong.replacingOccurrences(of: "[doc:shared]", with: "［doc：shared］"))
        }
        XCTAssertEqual(calls, 2); XCTAssertTrue(result.answer.contains(wrong)); XCTAssertTrue(result.notice.contains("修订原样返回"))
    }
    func testUnchangedSecondRevisionKeepsLatestUsableDraftAndWarning() async throws {
        var calls = 0
        let intermediate = "Lin still has the key. [doc:shared]"
        let result = try await run { _, _, _, _ in
            calls += 1
            if calls == 1 { return self.text(try self.issue()) }
            if calls == 3 { return self.text(try self.issue(claim: "Lin still has the key.", quote: "Qiao still has it")) }
            return self.text(intermediate)
        }
        XCTAssertEqual(calls, 4); XCTAssertTrue(result.answer.contains(intermediate)); XCTAssertFalse(result.answer.contains(wrong))
        XCTAssertTrue(result.answer.hasPrefix("> 核对提示")); XCTAssertTrue(result.notice.contains("修订原样返回"))
    }
    func testSecondRevisionRetainsPriorFeedbackWhileEveryAuditStartsFresh() async throws {
        var calls = 0
        let intermediate = "Lin still has the key. [doc:shared]"
        let result = try await run { messages, _, _, _ in
            calls += 1; let raw = try self.string(messages)
            if calls == 1 { return self.text(try self.issue()) }
            if calls == 2 { return self.text(intermediate) }
            if calls == 3 {
                XCTAssertEqual(messages.count, 3); XCTAssertFalse(raw.contains("ORIGINAL_HISTORY_CANARY"))
                return self.text(try self.issue(claim: "Lin still has the key.", quote: "Qiao still has it"))
            }
            if calls == 4 {
                XCTAssertTrue(raw.contains("ORIGINAL_HISTORY_CANARY")); XCTAssertTrue(raw.contains("The guard received the key."))
                XCTAssertTrue(raw.contains("Lin still has the key.")); return self.text(self.corrected)
            }
            XCTAssertEqual(messages.count, 3); XCTAssertFalse(raw.contains("ORIGINAL_HISTORY_CANARY"))
            return self.text(#"{"status":"supported","issues":[]}"#)
        }
        XCTAssertEqual(calls, 5); XCTAssertEqual(result.answer, corrected); XCTAssertTrue(result.notice.contains("已用独立上下文核对"))
    }
    func testNoRequestOrSmallBudgetDoesNotSpendOrClaimPass() async throws {
        for (requests, limit) in [(0, 128_000), (8, 512)] {
            var calls = 0
            let result = try await run(requests: requests, limit: limit) { _, _, _, _ in calls += 1; return self.text("unused") }
            XCTAssertEqual(calls, 0); XCTAssertEqual(result.answer, wrong); XCTAssertTrue(result.notice.contains("未完成"))
        }
    }
    func testNoRecheckBudgetKeepsRevisionWithWarningInsteadOfClaimingItPassed() async throws {
        var calls = 0
        let result = try await run(requests: 2) { _, _, _, _ in
            calls += 1; return calls == 1 ? self.text(try self.issue()) : self.text(self.corrected)
        }
        XCTAssertEqual(calls, 2); XCTAssertTrue(result.answer.contains(corrected)); XCTAssertTrue(result.answer.hasPrefix("> 核对提示"))
        XCTAssertTrue(result.notice.contains("预算"))
    }
    func testNetworkFailureStopsWithoutAutomaticRetry() async throws {
        var calls = 0
        let result = try await run { _, _, _, _ in calls += 1; throw URLError(.timedOut) }
        XCTAssertEqual(calls, 1); XCTAssertEqual(result.answer, wrong); XCTAssertTrue(result.notice.contains("没有完整返回"))
    }
    func testCancellationAndInvalidUsagePropagate() async throws {
        do { _ = try await run { _, _, _, _ in throw CancellationError() }; XCTFail("Cancellation swallowed") }
        catch is CancellationError {} catch { XCTFail("Unexpected error") }
        for cost in [0, -1, Int.max] {
            do { _ = try await run { _, _, _, _ in self.text(#"{"status":"supported","issues":[]}"#, cost: cost) }; XCTFail("Invalid usage accepted") }
            catch is ReadingWorkflowBudgetPause {} catch { XCTFail("Unexpected error") }
        }
    }
    func testOnlyResearchReadingSchedulesIndependentAudit() async throws {
        for (style, functional, expected) in [(ReadingAnswerStyle.mentor, false, 1), (.research, false, 2), (.research, true, 1)] {
            let s = try fixture(), project = try XCTUnwrap(s.project); var calls = 0
            let result = try await ReadingAnswerEngine.run(question: "Who has the key?", project: project,
                settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: ["shared": source],
                context: nil, scope: .notes, history: [], memory: nil, memoryEnabled: false, documentIDs: ["shared"], loader: nil,
                operationLimit: 128_000, remainingRequests: 8, preferences: .init(interaction: functional ? .functional : .reading, style: style)) { messages, _, _, _ in
                    calls += 1
                    if calls == 1 {
                        if !functional { XCTAssertTrue(try self.string(messages).contains(self.source)) }
                        return self.text(functional ? "No changes requested." : self.corrected)
                    }
                    XCTAssertFalse(try self.string(messages).contains("Private note"))
                    return self.text(#"{"status":"supported","issues":[]}"#)
                }
            XCTAssertEqual(calls, expected)
            if !functional { XCTAssertTrue(result.message.content.contains(corrected)) }
        }
    }
    func testNoteScopeOmitsBookIdentityButRetainsAuthorizedComponentTools() async throws {
        let s = try fixture(); var project = try XCTUnwrap(s.project); project.title = "UNSHARED_BOOK_TITLE"
        var calls = 0
        let result = try await ReadingAnswerEngine.run(question: "Explain this note, clearly label your inference.", project: project,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: ["shared": source, "private": "PRIVATE_UNSHARED"],
            context: nil, scope: .notes, history: [], memory: nil, memoryEnabled: false, documentIDs: ["shared"], loader: nil,
            operationLimit: 128_000, remainingRequests: 8,
            hostTools: .init(viewActions: ReadingQueryToolCatalog.componentNames, performViewAction: { _, _ in throw ReadingError.invalid("Unexpected view action") }),
            preferences: .init(style: .mentor)) { messages, tools, _, _ in
                calls += 1; let raw = try self.string(messages)
                XCTAssertFalse(raw.contains("UNSHARED_BOOK_TITLE")); XCTAssertFalse(raw.contains("PRIVATE_UNSHARED")); XCTAssertTrue(raw.contains(self.source))
                let names = Set(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
                XCTAssertTrue(names.contains("component_show")); XCTAssertTrue(names.contains("document_read")); XCTAssertFalse(names.contains("source_read"))
                return self.text("The note says Qiao still has the key. My inference: the handover is not complete. [doc:shared]")
            }
        XCTAssertEqual(calls, 1); XCTAssertTrue(result.message.content.contains("My inference:"))
        XCTAssertTrue(result.diagnostics.sourceReadIDs.isEmpty); XCTAssertEqual(result.diagnostics.documentReadIDs, ["shared"])
    }
    func testFunctionalNoteScopeStillKeepsItsExistingIdentityAndCapabilities() async throws {
        let s = try fixture(), project = try XCTUnwrap(s.project); var calls = 0
        _ = try await ReadingAnswerEngine.run(question: "Show existing notes without editing.", project: project,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: ["shared": source],
            context: nil, scope: .notes, history: [], memory: nil, memoryEnabled: false, documentIDs: ["shared"], loader: nil,
            operationLimit: 128_000, remainingRequests: 8,
            preferences: .init(interaction: .functional, style: .mentor)) { messages, tools, _, _ in
                calls += 1
                XCTAssertTrue(try self.string(messages).contains(project.title))
                XCTAssertFalse(tools.isEmpty)
                return self.text("No edits requested.")
            }
        XCTAssertEqual(calls, 1)
    }
    func testImplicitNotesKeepOnDemandReadsWithoutAutomaticAudit() async throws {
        let s = try fixture(); var project = try XCTUnwrap(s.project); project.documents.removeAll { $0.id != "shared" }
        var calls = 0
        let result = try await ReadingAnswerEngine.run(question: "Read the shared note.", project: project,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: ["shared": source],
            context: nil, scope: .notes, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 128_000, remainingRequests: 8, preferences: .init(style: .mentor)) { _, _, _, _ in
                calls += 1
                if calls == 1 {
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil,
                        tool_calls: [.init(id: "read", type: "function", function: .init(name: "document_read", arguments: #"{"id":"shared"}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
                }
                return self.text(self.corrected)
            }
        XCTAssertEqual(calls, 2); XCTAssertTrue(result.message.content.contains(corrected))
        XCTAssertFalse(result.diagnostics.notices.contains { $0.contains("独立") })
    }
    func testResearchNoteAuditHonoursSingleRequestBudgetWithoutClaimingPass() async throws {
        let s = try fixture(), project = try XCTUnwrap(s.project); var calls = 0
        let result = try await ReadingAnswerEngine.run(question: "Read the selected note.", project: project,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: ["shared": source],
            context: nil, scope: .notes, history: [], memory: nil, memoryEnabled: false, documentIDs: ["shared"], loader: nil,
            operationLimit: 128_000, remainingRequests: 1, preferences: .init(style: .research)) { _, _, _, _ in
                calls += 1; return self.text(self.corrected)
            }
        XCTAssertEqual(calls, 1); XCTAssertEqual(result.message.content, corrected)
        XCTAssertTrue(result.diagnostics.notices.contains { $0.contains("独立证据核对未完成") })
        XCTAssertFalse(result.diagnostics.notices.contains { $0.hasPrefix("已用独立上下文") })
    }
    func testExplicitShortNotesPreloadFullBodyWithCleanPresentation() async throws {
        var s = try fixture(); s.documentExcerpts = []
        let initial = try await s.initialSelectedNotes(explicit: true, maximumBytes: 12_000)
        let payload = try XCTUnwrap(initial)
        let presented = try s.modelSourceText(payload)
        XCTAssertTrue(presented.contains(source)); XCTAssertTrue(presented.contains("Shared note"))
        XCTAssertTrue(presented.contains("[doc:shared]")); XCTAssertFalse(presented.contains("PRIVATE_UNSHARED"))
        XCTAssertEqual(s.documentExcerpts.map(\.1), [source]); XCTAssertFalse(presented.contains("\\n"))
    }
    func testImplicitNotesAndOversizedSelectionDoNotGrantPreloadCitations() async throws {
        var implicit = try fixture(); implicit.documentExcerpts = []
        let notSelected = try await implicit.initialSelectedNotes(explicit: false, maximumBytes: 12_000)
        XCTAssertNil(notSelected); XCTAssertTrue(implicit.documentExcerpts.isEmpty)
        var long = try fixture(); long.documentExcerpts = []
        long = ReadingQuerySession(snapshot: long.snapshot, history: [], loader: nil,
            providedDocuments: ["shared": String(repeating: "x", count: 9000)], project: long.project)
        let notSent = try await long.initialSelectedNotes(explicit: true, maximumBytes: 12_000)
        XCTAssertNil(notSent); XCTAssertTrue(long.documentExcerpts.isEmpty); XCTAssertTrue(long.documentHashes.isEmpty)
    }
    func testPreparedInputRetainsWhetherNotesWereExplicitlySelected() throws {
        let project = try XCTUnwrap(fixture().project)
        XCTAssertFalse(try ReadingPreparedAnswer.freeze(project: project, scope: .notes).explicitNoteSelection)
        XCTAssertTrue(try ReadingPreparedAnswer.freeze(project: project, scope: .notes, documentIDs: ["shared"]).explicitNoteSelection)
    }
    func testFailedOptionalPreloadFallsBackWithoutGrantingExcerpts() async throws {
        let original = try fixture()
        var s = ReadingQuerySession(snapshot: original.snapshot, history: [], loader: { _ in throw URLError(.fileDoesNotExist) },
            providedDocuments: [:], project: original.project)
        let value = try await s.initialSelectedNotes(explicit: true, maximumBytes: 12_000)
        XCTAssertNil(value); XCTAssertTrue(s.documentExcerpts.isEmpty); XCTAssertTrue(s.documentHashes.isEmpty)
        var cancelled = ReadingQuerySession(snapshot: original.snapshot, history: [], loader: { _ in throw CancellationError() },
            providedDocuments: [:], project: original.project)
        do { _ = try await cancelled.initialSelectedNotes(explicit: true, maximumBytes: 12_000); XCTFail("Cancellation swallowed") }
        catch is CancellationError {} catch { XCTFail("Unexpected error") }
    }
}
