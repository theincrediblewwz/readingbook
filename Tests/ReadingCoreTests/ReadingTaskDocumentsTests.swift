import Foundation
import XCTest
@testable import ReadingCore

final class ReadingTaskDocumentsTests: XCTestCase {
    private func book() -> BookProject {
        var b = BookProject(id: "output-readback", title: "普通研究", originalName: "source.txt", sourceHash: "source", units: [
            .init(id: "u1", order: 0, chapter: "当前章", page: 1, text: "这一段原书并未提供给模型。"),
            .init(id: "u2", order: 1, chapter: "后章", page: 2, text: "不能顺带读取的后文。")])
        PluginEngine.seed(&b); b.documents = [.init(id: "private", title: "未分享笔记")]; return b
    }
    private func receipt(_ body: String = "# 人物联动的读法\n\n先点人物，再点事件，最后核对出处。", operation: String = "created", grant: String = "grant") throws -> ControlledChangeReceipt {
        .init(operationID: operation, originBookID: "output-readback", digest: "digest", grantID: grant, createdAt: Date(),
            idMap: ["draft": "new"], groups: [.documents],
            patches: [.init(collection: .documents, id: "new", before: nil, after: Data("metadata".utf8))],
            documents: [.init(documentID: "new", afterHash: try BookImporter.sha256(Data(body.utf8)), beforeHash: nil)])
    }
    private func wire(_ receipt: ControlledChangeReceipt, applied: Bool = true) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: ["ok": true, "applied": applied,
            "status": applied ? "success" : "needs_confirmation", "operationID": receipt.operationID]), as: UTF8.self)
    }
    private func query(loader: ReadingDocumentLoader? = nil) throws -> ReadingQuerySession {
        let b = book()
        return ReadingQuerySession(snapshot: try .freeze(scope: .page, in: b, context: .init(unitID: "u1")), history: [], loader: loader,
            providedDocuments: ["private": "未分享的秘密"], project: b)
    }
    private func saved(_ receipt: ControlledChangeReceipt) -> BookProject {
        var b = book(); b.documents.append(.init(id: "new", title: "新建读法笔记", origin: "ai-organized"))
        b.controlledChanges = .init(); b.controlledChanges!.receipts = [receipt]; return b
    }
    private func admit(_ q: inout ReadingQuerySession, _ r: ControlledChangeReceipt, applied: Bool = true) throws {
        try q.recordHostReceipt(wire(r, applied: applied), tool: "document_changes_propose")
        let fresh = saved(r); q.project = fresh; q.refreshTaskDocuments(in: fresh)
    }
    private func object(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
    func testVerifiedSaveProvidesCitableOutputWithoutReadingOriginalOrSharingOldNotes() async throws {
        let body = "# 人物联动的读法\n\n先点人物，再点事件，最后核对出处。", r = try receipt()
        var q = try query(loader: { _ in body }); try admit(&q, r)
        let value = try await q.receiptWithSavedDocuments(wire(r), maximumBytes: 8000)
        let rows = try XCTUnwrap(object(value)["savedDocuments"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["text"] as? String, body)
        XCTAssertEqual(rows.first?["hash"] as? String, r.documents[0].afterHash)
        XCTAssertEqual(rows.first?["basis"] as? String, "task_saved_document")
        XCTAssertEqual(q.readableDocumentIDs, ["new"]); XCTAssertTrue(q.snapshot.documentIDs.isEmpty)
        XCTAssertTrue(q.sourceExcerpts.isEmpty); XCTAssertEqual(q.documentExcerpts.map(\.0), ["new"])
        _ = try ReadingAnswerEngine.citations("笔记已保存[doc:new]", session: q)
        _ = try ReadingAnswerEngine.citations(ReadingAnswerEngine.normalizedCitationDelimiters("[打开](doc:new)"), session: q)
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(ReadingAnswerEngine.normalizedCitationDelimiters("[未分享](doc:private)"), session: q))
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("原书结论[unit:u1]", session: q))
        do { _ = try await q.execute(name: "document_read", arguments: ["id": "private"], maximumBytes: 8000); XCTFail("old unshared note") } catch {}
        do { _ = try await q.execute(name: "source_read", arguments: ["id": "u2"], maximumBytes: 8000); XCTFail("frozen range") } catch {}
        let listed = try await q.execute(name: "documents_list", arguments: [:], maximumBytes: 8000)
        XCTAssertTrue(listed.contains("new")); XCTAssertFalse(listed.contains("private"))
    }
    func testPendingForeignUndoneAndForgedReceiptsNeverGrantReadback() async throws {
        let original = try receipt()
        for index in 0..<5 {
            var r = original, q = try query(loader: { _ in "secret" })
            if index == 1 { r.originBookID = "other" }
            if index == 2 { r.undoneAt = Date() }
            if index == 3 { r.patches = [] }
            if index == 4 { r.documents[0].beforeHash = "already existed" }
            try admit(&q, r, applied: index != 0)
            XCTAssertTrue(q.readableDocumentIDs.isEmpty)
            let value = try await q.receiptWithSavedDocuments(wire(r), maximumBytes: 8000)
            XCTAssertNil(try object(value)["savedDocuments"])
        }
        var q = try query(); let fresh = saved(original); q.project = fresh; q.refreshTaskDocuments(in: fresh)
        XCTAssertTrue(q.readableDocumentIDs.isEmpty, "canonical receipt alone is not a task receipt")
    }
    func testCreatedNoteAccessEndsWithQuestionAndNeverAdmitsAnExistingID() throws {
        let r = try receipt(); var q = try query(); try admit(&q, r)
        let fresh = try XCTUnwrap(q.project)
        var next = ReadingQuerySession(snapshot: try .freeze(scope: .page, in: fresh, context: .init(unitID: "u1")), history: [], loader: nil, providedDocuments: [:], project: fresh)
        try next.recordHostReceipt(wire(r), tool: "document_changes_propose"); next.refreshTaskDocuments(in: fresh)
        XCTAssertTrue(next.readableDocumentIDs.isEmpty)
    }
    func testMismatchedOrMissingBodyDoesNotInvalidateSaveOrGrantCitation() async throws {
        for loader: ReadingDocumentLoader? in [nil, { _ in "changed body" }] {
            let r = try receipt(); var q = try query(loader: loader); try admit(&q, r)
            let result = try await q.receiptWithSavedDocuments(wire(r), maximumBytes: 8000)
            XCTAssertEqual(try object(result)["applied"] as? Bool, true)
            XCTAssertTrue(q.documentExcerpts.isEmpty)
            XCTAssertThrowsError(try ReadingAnswerEngine.citations("[doc:new]", session: q))
        }
    }
    func testLongOutputIsBoundedAndContinuationHasExactHashAndCharacters() async throws {
        let body = String(repeating: "中文🙂连续笔记。", count: 4000), r = try receipt(body)
        var q = try query(loader: { _ in body }); try admit(&q, r)
        let result = try await q.receiptWithSavedDocuments(wire(r), maximumBytes: 4100)
        XCTAssertLessThanOrEqual(result.utf8.count, 4100)
        let row = try XCTUnwrap((try object(result)["savedDocuments"] as? [[String: Any]])?.first)
        let first = try XCTUnwrap(row["text"] as? String), offset = try XCTUnwrap(row["nextOffset"] as? Int)
        XCTAssertEqual(offset, first.count); XCTAssertEqual(first, String(body.prefix(offset)))
        let more = try object(await q.execute(name: "document_read", arguments: ["id": "new", "offset": offset, "expectedHash": r.documents[0].afterHash, "length": 15], maximumBytes: 4000))
        XCTAssertEqual(more["text"] as? String, String(body.dropFirst(offset).prefix(15)))
    }
    func testInsufficientRoomDoesNotMarkLocallyLoadedTextAsSupplied() async throws {
        let r = try receipt(); var q = try query(loader: { _ in "unused" }); try admit(&q, r)
        let value = try await q.receiptWithSavedDocuments(wire(r), maximumBytes: 700)
        XCTAssertNil(try object(value)["savedDocuments"]); XCTAssertTrue(q.documentExcerpts.isEmpty)
    }
    func testNewNoteCanBeFoundAndEditedOnlyWithItsReadHash() async throws {
        let body = "查阅方法", r = try receipt(body); var q = try query(loader: { _ in body }); try admit(&q, r)
        let args: [String: Any] = ["batch": ["documents": ["edits": [["documentID": "new", "mode": "append", "markdown": "补充", "expectedHash": r.documents[0].afterHash]]]]]
        let data = try JSONSerialization.data(withJSONObject: args)
        XCTAssertThrowsError(try q.preflightProposal(name: "document_changes_propose", data: data))
        let result = try await q.execute(name: "documents_search", arguments: ["keywords": ["查阅"]], maximumBytes: 4000)
        XCTAssertTrue(result.contains("new")); XCTAssertFalse(result.contains("private"))
        _ = try q.preflightProposal(name: "document_changes_propose", data: data)
    }
    func testNewOutputCanBeAttachedToAMidTaskGraphWithoutAdmittingPrivateNotes() throws {
        let r = try receipt(); var q = try query(); try admit(&q, r)
        func batch(_ id: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["batch": ["graph": ["createNodes": [["clientID": "output-node", "title": "方法", "documentIDs": [id], "x": 0, "y": 0]]]]])
        }
        try q.validateProposal(name: "graph_changes_propose", data: batch("new"))
        XCTAssertThrowsError(try q.validateProposal(name: "graph_changes_propose", data: batch("private")))
    }

    func testReviewingOwnRevisionRefreshesHashAndInvalidatesEarlierExcerpt() async throws {
        var q = try query(loader: { _ in "初稿" }), r = try receipt("初稿"); try admit(&q, r)
        _ = try await q.receiptWithSavedDocuments(wire(r), maximumBytes: 8000)
        var next = r; next.operationID = "edit"; next.createdAt = r.createdAt.addingTimeInterval(1)
        next.documents[0].beforeHash = r.documents[0].afterHash
        next.documents[0].afterHash = try BookImporter.sha256(Data("修订".utf8))
        next.patches[0].before = Data("old".utf8)
        var fresh = saved(r); fresh.controlledChanges!.receipts.append(next)
        try q.recordHostReceipt(wire(next), tool: "document_changes_propose"); q.project = fresh; q.refreshTaskDocuments(in: fresh)
        XCTAssertTrue(q.documentExcerpts.isEmpty); XCTAssertNil(q.documentHashes["new"])
        XCTAssertEqual(q.taskDocumentHashes["new"], next.documents[0].afterHash)
        r.undoneAt = Date(); fresh.controlledChanges!.receipts[0] = r; q.project = fresh; q.refreshTaskDocuments(in: fresh)
        XCTAssertTrue(q.readableDocumentIDs.isEmpty)
    }
    func testToolsAvailableForNewOutputsWithoutSharingOldDocuments() throws {
        let q = try query(), host = ReadingProposalToolAccess(proposalTools: ["document_changes_propose"], prepare: { _, _ in Data() })
        func names(_ access: ReadingProposalToolAccess?) -> Set<String> {
            Set(ReadingQueryToolCatalog.schemas(snapshot: q.snapshot, host: nil, proposals: access).compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
        }
        XCTAssertFalse(names(nil).contains("document_read")); XCTAssertTrue(names(host).contains("document_read"))
        XCTAssertTrue(q.readableDocumentIDs.isEmpty)
    }
    func testRepositoryOwnNewOutputRevisionStillRequiresConfirmationAndOtherGrantCannotEdit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let b = book(), source = root.appendingPathComponent("source.txt")
        try Data("original".utf8).write(to: source)
        var input = b; input.id = UUID().uuidString; input.sourceHash = try BookImporter.sha256(Data("original".utf8)); input.documents = []
        let repository = LibraryRepository(rootURL: root.appendingPathComponent("library")); try await repository.create(input, sourceURL: source)
        let grant = try await repository.issueChangeGrant(bookID: input.id, permissions: [.documents], allowedUnitIDs: [], requiresReceipts: false, reason: "new output")
        let create = try await repository.prepareChanges(.init(documents: .init(create: [.init(clientID: "draft", title: "读法", markdown: "初稿")])), grant: grant)
        let result = try await repository.commitChanges(proposalID: create.id, grant: grant)
        let id = try XCTUnwrap(create.idMap["draft"]), hash = try XCTUnwrap(result.receipt.documents.first?.afterHash)
        let edit = ControlledChangeBatch(documents: .init(edits: [.init(documentID: id, expectedHash: hash, mode: .append, markdown: "\n补充")]))
        let proposed = try await repository.prepareChanges(edit, grant: grant)
        XCTAssertTrue(proposed.requiresConfirmation)
        do { _ = try await repository.commitChanges(proposalID: proposed.id, grant: grant); XCTFail("review still required") } catch {}
        let loaded = try await repository.loadAll()
        let current = try XCTUnwrap(loaded.first)
        let body = try await repository.readDocument(bookID: input.id, document: current.activeDocuments[0]); XCTAssertEqual(body, "初稿")
        let other = try await repository.issueChangeGrant(bookID: input.id, permissions: [.documents], allowedUnitIDs: [], requiresReceipts: false, reason: "other question")
        do { _ = try await repository.prepareChanges(edit, grant: other); XCTFail("other task") } catch {}
        let approval = try await repository.approveChanges(proposalID: proposed.id, digest: proposed.digest)
        let revision = try await repository.commitChanges(proposalID: proposed.id, grant: grant, approval: approval)
        let revised = try await repository.readDocument(bookID: input.id, document: revision.project.activeDocuments.first { $0.id == id }!)
        XCTAssertEqual(revised, "初稿\n补充")
        XCTAssertEqual(revision.receipt.documents.first?.beforeHash, hash)
        XCTAssertNotNil(revision.receipt.documents.first?.backupDocumentID)
    }
    func testEngineClosesOnNewNoteLinkInTwoRequestsWithoutForcedBookReread() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.txt"), body = "# 读法\n\n先选人物，再选事件。这是阅读方法，不是原书事实。"
        try Data("original".utf8).write(to: source)
        var input = book(); input.id = UUID().uuidString; input.documents = []; input.sourceHash = try BookImporter.sha256(Data("original".utf8))
        let b = input, repository = LibraryRepository(rootURL: root.appendingPathComponent("library"))
        try await repository.create(b, sourceURL: source)
        let grant = try await repository.issueChangeGrant(bookID: b.id, permissions: [.documents], allowedUnitIDs: ["u1"], requiresReceipts: false, reason: "write methods note")
        let access = ReadingProposalToolAccess(proposalTools: ["document_changes_propose"], prepare: { _, data in
            let batch = try ReadingProposalTools.decode(name: "document_changes_propose", arguments: data)
            let proposal = try await repository.prepareChanges(batch, grant: grant)
            let saved = try await repository.commitChanges(proposalID: proposal.id, grant: grant)
            return try JSONSerialization.data(withJSONObject: ["ok": true, "status": "success", "applied": true,
                "operationID": saved.receipt.operationID, "idMap": saved.receipt.idMap])
        }, currentProject: { try await repository.loadAll().first })
        var count = 0
        var context = ReadingContext(unitID: "u1", page: 1); context.queryRange = .init(pageStart: 1, pageEnd: 2)
        let result = try await ReadingAnswerEngine.run(question: "写一篇阅读方法笔记", project: b,
            settings: .init(model: "offline", maxOutputTokens: 1024, contextWindowTokens: 128000), documents: [:],
            context: context, scope: .range, history: [], memory: nil, memoryEnabled: false, documentIDs: nil,
            loader: { document in try await repository.readDocument(bookID: b.id, document: document) }, operationLimit: 128000,
            remainingRequests: 4, proposalAccess: access, preferences: .init(interaction: .functional)) { messages, _, _, _ in
                count += 1
                if count == 1 {
                    let args: [String: Any] = ["batch": ["documents": ["create": [["clientID": "draft-method-output", "title": "读法", "markdown": body]]]]]
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [.init(id: "save", type: "function",
                        function: .init(name: "document_changes_propose", arguments: String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
                }
                XCTAssertEqual(count, 2)
                XCTAssertTrue(messages.contains { ($0["role"] as? String) == "tool" && ($0["content"] as? String)?.contains("先选人物") == true }, String(describing: messages.last))
                let books = try await repository.loadAll(), id = try XCTUnwrap(books.first?.activeDocuments.first?.id)
                return .init(message: .init(role: "assistant", content: "阅读方法笔记已经保存。[读法](doc:\(id))", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(count, 2); XCTAssertTrue(result.diagnostics.sourceReadIDs.isEmpty)
        XCTAssertEqual(result.diagnostics.documentReadIDs.count, 1)
        XCTAssertTrue(result.diagnostics.disclosure.contains("本任务新建笔记1篇"))
        XCTAssertFalse(result.diagnostics.disclosure.contains("已分享笔记1/0"))
        XCTAssertTrue(result.message.content.contains("阅读方法笔记已经保存"))
    }

}
