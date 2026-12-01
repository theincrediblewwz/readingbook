import Foundation
import XCTest
@testable import ReadingCore

final class ChapterQueryScopeTests: XCTestCase {
    private func book() throws -> BookProject {
        var book = BookProject(title: "章界书", originalName: "book.pdf",
            sourceHash: try BookImporter.sha256(Data("chapter-source".utf8)), units: [
                SourceUnit(id: "shared", order: 0, chapter: "章界书", page: 1, text: "第一章\n甲章原文。\n第二章\n乙章原文。é"),
                SourceUnit(id: "blank", order: 1, chapter: "章界书", page: 2, text: "")])
        let entries = try ["第一章", "第二章"].map { title -> BookOutlineEntry in
            let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "shared", quote: title, in: book)
            return BookOutlineEntry(id: anchor.id, title: title, page: 1, anchor: anchor)
        }
        book.originalBookOutline = BookChapterOutline(sourceHash: book.sourceHash,
            sourceFingerprint: try BookOutlineRuntime.fingerprint(in: book), scannedUnitCount: 2, totalUnitCount: 2, entries: entries)
        return book
    }
    private func context(_ book: BookProject, title: String) throws -> ReadingContext {
        let anchor = try XCTUnwrap(book.originalBookOutline?.entries.first { $0.title == title }?.anchor)
        return ReadingContext(sourceHash: book.sourceHash, unitID: anchor.unitID, page: 1, selectedSourceAnchor: anchor)
    }

    func testChapterQueryAndSourceReadStopBeforeNextHeadingInSharedUnit() async throws {
        let book = try book(), context = try context(book, title: "第一章")
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .chapter, in: book, context: context)
        XCTAssertEqual(snapshot.sources.map(\.text), ["第一章\n甲章原文。\n"])
        XCTAssertEqual(snapshot.displayTitle, "当前章节 · 第一章")
        XCTAssertFalse(snapshot.admits(Evidence(unitID: "shared", quote: "乙章原文。")))
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        let content = try await query.execute(name: "source_read", arguments: ["id": "shared"], maximumBytes: 8_000)
        XCTAssertTrue(content.contains("甲章原文")); XCTAssertFalse(content.contains("乙章原文"))
        XCTAssertThrowsError(try ReadingQuerySnapshot.freeze(scope: .chapter, in: book, context: ReadingContext(unitID: "shared", page: 1)))
        let second = try ReadingQuerySnapshot.freeze(scope: .chapter, in: book, context: self.context(book, title: "第二章"))
        XCTAssertNotEqual(snapshot.scopeFingerprint, second.scopeFingerprint)
        XCTAssertEqual(try snapshot.scopedSourceUnits(in: book).map(\.text), snapshot.sources.map(\.text))
    }

    func testFirstChapterQuestionSendsOnlyTheAuthorizedPartOfTheCurrentPage() async throws {
        let book = try book()
        let prepared = try ReadingPreparedAnswer.freeze(project: book, scope: .chapter, context: context(book, title: "第一章"))
        let reader = AIReader(transport: { prepared in
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(prepared.request.httpBody)) as? [String: Any])
            let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
            let prompt = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
            XCTAssertTrue(prompt.contains("可读原文首末位置为PDF 文件第 1 页"))
            XCTAssertTrue(prompt.contains("原文ID为shared"))
            XCTAssertTrue(prompt.contains("甲章原文。"))
            XCTAssertFalse(prompt.contains("乙章原文。"))
            return ProviderClient.Result(message: .init(role: "assistant", content: "「甲章原文。」[unit:shared]", refusal: nil,
                tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 12)
        })
        let result = try await reader.answerDetailed(question: "请摘引当前章节的一句原文。", prepared: prepared,
            settings: ProviderSettings(model: "offline-fixture", maxRequestsPerRun: 1, maxOutputTokens: 1_000), apiKey: "")
        XCTAssertEqual(result.diagnostics.sourceReadIDs, ["shared"])
    }

    func testFirstChapterRangeReportsActualBoundsAndDoesNotSendAnOutsideCurrentPage() async throws {
        var book = BookProject(title: "记录", originalName: "record.pdf",
            sourceHash: try BookImporter.sha256(Data("range-source".utf8)), units: (1...8).map { page in
                SourceUnit(id: "range-\(page)", order: page, chapter: "记录", page: page, text: "题目\(page)\n只在这一页的原文\(page)。")
            })
        let entries = try [2, 5, 7].map { page in
            let title = "题目\(page)"
            let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "range-\(page)", quote: title, in: book)
            return BookOutlineEntry(id: anchor.id, title: title, page: page, anchor: anchor)
        }
        book.originalBookOutline = BookChapterOutline(sourceHash: book.sourceHash,
            sourceFingerprint: try BookOutlineRuntime.fingerprint(in: book), scannedUnitCount: 8, totalUnitCount: 8, entries: entries)
        var context = ReadingContext(unitID: "range-8", page: 8)
        context.queryRange = .init(chapterStartID: entries[0].id, chapterEndID: entries[1].id)
        let reader = AIReader(transport: { prepared in
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(prepared.request.httpBody)) as? [String: Any])
            let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
            let prompt = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
            XCTAssertTrue(prompt.contains("PDF 文件第 2–6 页"))
            XCTAssertTrue(prompt.contains("当前阅读位置没有本轮获准的原文单元"))
            XCTAssertFalse(prompt.contains("range-8"))
            XCTAssertFalse(prompt.contains("只在这一页的原文"))
            return ProviderClient.Result(message: .init(role: "assistant", content: "本轮选择的是文件第 2–6 页。", refusal: nil,
                tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 12)
        })
        _ = try await reader.answer(question: "这个提问授权到哪些页？", project: book,
            settings: ProviderSettings(model: "offline-fixture", maxRequestsPerRun: 1, maxOutputTokens: 1_000), apiKey: "",
            readingContext: context, queryScope: .range,
            workspace: .init(bookID: book.id, sourceHash: book.sourceHash, rendererID: "query", context: context))
    }

    func testFrozenSliceRejectsUnicodeEquivalentSourceChangeAndBlankBookProjectionSurvives() throws {
        let book = try book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .chapter, in: book, context: context(book, title: "第一章"))
        var changed = book; changed.units[0].text = changed.units[0].text.replacingOccurrences(of: "é", with: "e\u{301}")
        XCTAssertEqual(book.units[0].text, changed.units[0].text)
        XCTAssertThrowsError(try snapshot.sourceRanges(in: changed), "原句未变也不能把旧范围认作当前字节版本")
        let whole = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        XCTAssertEqual(try whole.sourceRanges(in: book).count, 1)
        XCTAssertEqual(try whole.scopedSourceUnits(in: book).map(\.text), book.units.map(\.text))
    }

    func testRepeatedSentenceHistoryUsesItsActualPositionAndChapterHistoryStaysInScope() throws {
        var book = try book()
        let first = try ReadingQuerySnapshot.freeze(scope: .chapter, in: book, context: context(book, title: "第一章"))
        let page = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: ReadingContext(unitID: "shared", page: 1))
        let preferences = ReadingAnswerPreferences(interaction: .functional, style: .research)
        var foreign = ChatMessage(role: "user", content: "整页里乙章的秘密")
        foreign.conversationMode = .functional; foreign.answerStyle = .research
        foreign.readingContext = try ReadingChatContext(snapshot: page, avoidsSpoilers: true)
        var local = ChatMessage(role: "user", content: "继续第一章")
        local.conversationMode = .functional; local.answerStyle = .research
        local.readingContext = try ReadingChatContext(snapshot: first, avoidsSpoilers: true)
        book.chats = [foreign, local]
        XCTAssertEqual(ReadingChatHistory.automaticHistory(in: book, preferences: preferences, snapshot: first).map(\.id), [local.id])
        book.units[0].text = "甲\n重复句。\n乙\n重复句。"
        func selected(_ prefix: String) throws -> ReadingQuerySnapshot {
            let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "shared", quote: "重复句。", prefix: prefix, in: book)
            return try ReadingQuerySnapshot.freeze(scope: .selection, in: book,
                context: ReadingContext(unitID: "shared", selectedText: anchor.quote, page: 1, selectedSourceAnchor: anchor))
        }
        let a = try selected("甲\n"), b = try selected("乙\n")
        XCTAssertNotEqual(a.scopeFingerprint, b.scopeFingerprint)
        XCTAssertNotEqual(try ReadingChatContext(snapshot: a, avoidsSpoilers: true).scopeFingerprint,
                          try ReadingChatContext(snapshot: b, avoidsSpoilers: true).scopeFingerprint)
    }

    func testScopedManualEnrichmentUsesOnlyExcerptAndDoesNotForgeReadingCoverage() async throws {
        var book = try book(); PluginEngine.seed(&book); book.plan = ReadingPlan(methodIDs: ["genre.history"])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .chapter, in: book, context: context(book, title: "第一章"))
        let ranges = try snapshot.sourceRanges(in: book)
        let reader = AIReader(transport: { prepared in
            let data = try XCTUnwrap(prepared.request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
            let prompt = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
            XCTAssertTrue(prompt.contains("甲章原文")); XCTAssertFalse(prompt.contains("乙章原文"))
            XCTAssertFalse(prompt.contains("é"))
            let arguments = String(decoding: try JSONSerialization.data(withJSONObject: ["noChangesReason": "本章已有内容足够，无需补充。"]), as: UTF8.self)
            return ProviderClient.Result(message: .init(role: "assistant", content: nil, refusal: nil,
                tool_calls: [.init(id: "excerpt-call", type: "function", function: .init(name: "reading_enrich", arguments: arguments))], reasoning_content: nil),
                finishReason: "tool_calls", tokenCost: 10)
        })
        let saved = try await reader.enrichCurrent(project: book, unitID: "shared",
            settings: ProviderSettings(model: "offline-fixture", maxRequestsPerRun: 2, maxOutputTokens: 1_000), apiKey: "", sourceRanges: ranges)
        XCTAssertEqual(saved.units, book.units)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try encoder.encode(saved.coverage), try encoder.encode(book.coverage))
        XCTAssertEqual(saved.paragraphReceipts, book.paragraphReceipts)
        XCTAssertNil(saved.smartReading)
        XCTAssertEqual(saved.audit.last?.name, "reading_enrich")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChapterEnrichMerge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("book.pdf")
        try Data("chapter-source".utf8).write(to: source)
        let repository = LibraryRepository(rootURL: directory.appendingPathComponent("library"))
        try await repository.create(book, sourceURL: source)
        var concurrent = book
        concurrent.entities.append(KnowledgeEntity(id: "peer", typeID: "person", name: "另一条已保存资料",
            evidence: [Evidence(unitID: "shared", quote: "甲章原文。")]))
        _ = try await repository.commitAIResult(base: book, result: concurrent, operationID: "peer-while-enriching")
        let merged = try await repository.commitAIResult(base: book, result: saved, operationID: "manual-chapter-enrich")
        XCTAssertEqual(merged.entities.map(\.id), ["peer"], "手动伴读的旧快照不能覆盖等待期间另一条分析已保存的资料")
        XCTAssertEqual(merged.audit.last?.name, "reading_enrich")
    }

    func testExcerptGrantRejectsOtherChapterFactsAndExistingAnchorReuse() throws {
        var book = try book(); PluginEngine.seed(&book)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .chapter, in: book, context: context(book, title: "第一章"))
        let ranges = try snapshot.sourceRanges(in: book)
        let outside = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "shared", quote: "乙章原文。", in: book)
        book.readingExperience = ReadingExperienceState(); book.readingExperience?.anchors = [outside]
        let grant = ReadingEnrichmentAuthority.Grant(bookID: book.id, sourceHash: book.sourceHash, unitID: "shared",
            unitHash: try BookImporter.sha256(Data(book.units[0].text.utf8)), ranges: ranges)
        try ReadingEnrichmentAuthority.$current.withValue(grant) {
            var candidate = book
            let fact: [String: Any] = ["entities": [["id": "foreign", "typeID": "person", "name": "乙章", "summary": "不得越章写入", "evidence": [["unitID": "shared", "quote": "乙章原文。"]]]]]
            XCTAssertThrowsError(try PluginEngine.apply(name: "cards_upsert", arguments: JSONSerialization.data(withJSONObject: fact), to: &candidate, allowedUnitIDs: ["shared"], phase: .reading))
            let layer: [String: Any] = ["layers": [["id": "foreign-layer", "kind": "explanation", "title": "越章", "markdown": "乙章资料", "sourceAnchorIDs": [outside.id], "sourceLabel": "AI"]]]
            XCTAssertThrowsError(try PluginEngine.apply(name: "reading_enrich", arguments: JSONSerialization.data(withJSONObject: layer), to: &candidate, allowedUnitIDs: ["shared"], phase: .reading))
            XCTAssertEqual(candidate.entities, book.entities)
            XCTAssertEqual(candidate.readingExperience, book.readingExperience)
        }
    }

    func testNativeOutlineCanonicalSavePreservesUserContentAndCannotBeForgedByAI() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChapterStore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("book.pdf"), bytes = Data("chapter-source".utf8)
        try bytes.write(to: source)
        var book = try book(); let outline = try XCTUnwrap(book.originalBookOutline); book.originalBookOutline = nil
        let repository = LibraryRepository(rootURL: directory.appendingPathComponent("library"))
        try await repository.create(book, sourceURL: source)
        let note = DocumentRecord(id: "own", title: "我的理解")
        let stale = try await repository.saveDocument(project: book, document: note, markdown: "保留我的原文笔记。")
        let saved = try await repository.saveOriginalBookOutline(bookID: book.id, outline: outline)
        XCTAssertEqual(saved.documents, stale.documents)
        let retained = try await repository.save(stale)
        XCTAssertEqual(retained.originalBookOutline, outline)
        var forged = book; forged.originalBookOutline = outline
        XCTAssertThrowsError(try AIProjectMerge.merge(base: book, result: forged, latest: saved))
        XCTAssertEqual(try AIProjectMerge.merge(base: book, result: book, latest: saved).originalBookOutline, outline)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        let body = try await repository.readDocument(bookID: book.id, document: note)
        XCTAssertEqual(body, "保留我的原文笔记。")
        let exported = directory.appendingPathComponent("export.readingbook", isDirectory: true)
        try await repository.exportProject(retained, to: exported)
        let reload = try JSONDecoder().decode(BookProject.self, from: Data(contentsOf: exported.appendingPathComponent("project.json")))
        XCTAssertEqual(reload.originalBookOutline, outline)
    }
}
