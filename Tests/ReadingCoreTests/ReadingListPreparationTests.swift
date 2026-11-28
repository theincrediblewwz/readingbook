import Foundation
import XCTest
@testable import ReadingCore

final class ReadingListPreparationTests: XCTestCase {
    private func bytes<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(value)
    }
    private func project() throws -> BookProject {
        var p = BookProject(id: "00000000-0000-4000-8000-000000000076", title: "列表边界", originalName: "book.pdf", sourceHash: "source", units: [
            .init(id: "u1", order: 0, chapter: "一", page: 1, text: "一 e\u{301} 👩🏽‍💻"),
            .init(id: "u2", order: 1, chapter: "二", page: 2, text: "二")])
        p.chats = [.init(id: "orphan", role: "assistant", content: "没有提问的回答"),
                   .init(id: "q", role: "user", content: "前面的未显示问题 e\u{301} 👩🏽‍💻"),
                   .init(id: "a", role: "assistant", content: "完整回答\n$x^2$ e\u{301} 👩🏽‍💻", evidence: [.init(unitID: "u2", quote: "二")]),
                   .init(id: "empty", role: "user", content: ""), .init(id: "after-empty", role: "assistant", content: "空问题后的回答")]
        p.documents = [.init(id: "n", title: "普通笔记", evidence: [.init(unitID: "u1", quote: "一")])]
        p.readingExperience = .init(anchors: [
            .init(id: "a2", sourceHash: "source", unitID: "u2", quote: "二"),
            .init(id: "a1", sourceHash: "source", unitID: "u1", quote: "一 e\u{301}"),
            .init(id: "a1", sourceHash: "legacy", unitID: "u2", quote: "旧重复锚点")], layers: [
                .init(id: "l", kind: "explanation", title: "释义", markdown: "完整释义\n$\\alpha$", sourceAnchorIDs: ["a1", "a2", "a1", "missing"]),
                .init(id: "l", kind: "explanation", title: "后面的重复项", markdown: "不应代替第一条", sourceAnchorIDs: [])], alignments: [
                .init(id: "r", sourceAnchorIDs: ["a1"], title: "对读", markdown: "不同资料 👩🏽‍💻")])
        return p
    }
    func testBatchReferencesPreserveOrderRepeatedIDsMissingAndLegacyFirstMatches() throws {
        let p = try project(), before = try bytes(p)
        let ids = ["alignment:r", "missing", "chat:a", "layer:l", "chat:orphan", "layer:l", "chat:after-empty", "chat:q"]
        let actual = ReaderCollectionRuntime.references(for: ids, in: p)
        let oracle = ids.compactMap { ReaderCollectionRuntime.reference($0, in: p) }
        XCTAssertEqual(try bytes(actual), try bytes(oracle)); XCTAssertEqual(try bytes(p), before)
        XCTAssertEqual(actual.map(\.id), ["alignment:r", "chat:a", "layer:l", "chat:orphan", "layer:l", "chat:after-empty"])
        XCTAssertEqual(actual.last?.title, "", "批量查阅沿用单条引用的空问题标题语义，不擅自改历史。")
        XCTAssertTrue(ReaderCollectionRuntime.references(for: [], in: p).isEmpty)
    }
    func testBatchCompanionEvidenceKeepsAnchorStorageOrderAndDuplicateLegacyRows() throws {
        let p = try project(), actual = ReaderCollectionRuntime.references(for: ["layer:l"], in: p)
        XCTAssertEqual(actual.first?.evidence.map(\.quote), ["二", "一 e\u{301}", "旧重复锚点"])
        XCTAssertEqual(actual.first?.title, "释义")
        XCTAssertEqual(Data(actual[0].content.utf8), Data(p.readingExperience!.layers[0].markdown.utf8))
    }
    func testCompleteReferenceListKeepsChatFallbackAndArchivedCallerOrder() throws {
        var p = try project(); var state = ReaderCollectionState()
        state.archivedCompanionIDs = ["alignment:r", "layer:l", "missing", "layer:l"];p.readerCollections = state
        let values = ReaderCollectionRuntime.references(in: p)
        XCTAssertEqual(values.map(\.id), ["chat:orphan", "chat:a", "chat:after-empty", "alignment:r", "layer:l", "layer:l"])
        XCTAssertEqual(values[2].title, "空问题后的回答", "全列表原来的空问题回退保持不变。")
        XCTAssertEqual(try bytes(Array(values.suffix(3))), try bytes(state.archivedCompanionIDs.compactMap { ReaderCollectionRuntime.reference($0, in: p) }))
    }
    func testReferenceBatchUsesOnlyItsCurrentProjectAfterSameIDEdits() throws {
        var p = try project();let old = ReaderCollectionRuntime.references(for: ["chat:a", "layer:l"], in: p)
        p.chats[2].content = "改后的回答";p.readingExperience!.layers[0].markdown = "改后的解释"
        let new = ReaderCollectionRuntime.references(for: ["chat:a", "layer:l"], in: p)
        XCTAssertEqual(new.map(\.content), ["改后的回答", "改后的解释"])
        XCTAssertNotEqual(try bytes(old), try bytes(new))
        p.chats = [];p.readingExperience = nil
        XCTAssertTrue(ReaderCollectionRuntime.references(for: ["chat:a", "layer:l"], in: p).isEmpty)
    }
    func testSubsetCatalogNamesAnswerFromUnlistedQuestionAndKeepsSourceGrouping() throws {
        var p = try project();p.readingExperience = nil
        let before = try bytes(p), wanted: Set<String> = ["note:n", "chat:a", "chat:after-empty"]
        let full = try ReadingRecordCatalog.prepare(in: p, recordIDs: nil, deferredPreviews: true)
        let selected = try ReadingRecordCatalog.prepare(in: p, recordIDs: wanted, deferredPreviews: true)
        XCTAssertEqual(selected.records, full.records.filter { wanted.contains($0.key) })
        XCTAssertEqual(selected.records["chat:a"]?.title, "回答：前面的未显示问题 e\u{301} 👩🏽‍💻")
        XCTAssertEqual(selected.records["chat:a"]?.chapterTitle, "第 2 页")
        XCTAssertEqual(selected.records["chat:after-empty"]?.title, "回答：空问题后的回答")
        XCTAssertEqual(try bytes(p), before)
    }
    func testUnlistedDuplicateIdentitiesStillRejectCatalogAcrossEachRecordKind() throws {
        var p = try project();p.readingExperience = nil
        let duplicateChat = p.chats[2];p.chats.append(duplicateChat)
        XCTAssertThrowsError(try ReadingRecordCatalog.prepare(in: p, recordIDs: ["note:n"], deferredPreviews: true))
        p.chats.removeLast();p.documents.append(p.documents[0])
        XCTAssertThrowsError(try ReadingRecordCatalog.prepare(in: p, recordIDs: ["chat:a"]))
        p.documents.removeLast();p.readingExperience = try project().readingExperience
        XCTAssertThrowsError(try ReadingRecordCatalog.prepare(in: p, recordIDs: ["note:n"]))
        p.readingExperience!.layers.removeLast();p.readingExperience!.alignments.append(p.readingExperience!.alignments[0])
        XCTAssertThrowsError(try ReadingRecordCatalog.prepare(in: p, recordIDs: []))
    }
    func testCatalogFullAndDeferredPreviewKeepUnicodeTitlesAndGroupingInputOrder() throws {
        var p = try project();p.readingExperience = nil
        p.chats[1].content = String(repeating: "e\u{301} 👩🏽‍💻", count: 140)
        let full = try ReadingRecordCatalog.prepare(in: p)
        let deferred = try ReadingRecordCatalog.prepare(in: p, recordIDs: ["chat:a", "note:n"], deferredPreviews: true)
        XCTAssertEqual(full.records["chat:a"]?.title, "回答：" + String(p.chats[1].content.prefix(120)))
        XCTAssertEqual(deferred.records["chat:a"]?.deferredPreview?.make(), full.records["chat:a"]?.preview)
        XCTAssertEqual(deferred.groups(ids: ["chat:a", "note:n", "missing"], by: .none).first?.records.map(\.id), ["chat:a", "note:n"])
    }
    func testMixedPageProjectionIgnoresRepeatedAndMissingIDsWithoutChangingResult() throws {
        var p = try project();p.readingExperience = nil
        p.chats = [.init(id: "wide", role: "assistant", content: "跨页", evidence:
            (["missing"] + Array(repeating: "u2", count: 100) + ["u1", "u2"]).map { Evidence(unitID: $0, quote: "") })]
        let value = try ReadingRecordCatalog.prepare(in: p, recordIDs: ["chat:wide"]).records["chat:wide"]
        XCTAssertEqual(value?.chapterKey, "@multiple");XCTAssertEqual(value?.chapterTitle, "跨章节或页面");XCTAssertEqual(value?.chapterOrder, Int.max - 1)
    }
    func testSingleChapterProjectionKeepsMinimumOrderAndMissingSourcesStayUnbound() throws {
        var p = try project();p.readingExperience = nil;p.originalName = "book.txt"
        p.units[0].chapter = "同章";p.units[1].chapter = "同章"
        p.documents[0].evidence = ["u2", "missing", "u2", "u1"].map { Evidence(unitID: $0, quote: "") }
        var value = try ReadingRecordCatalog.prepare(in: p, recordIDs: ["note:n"]).records["note:n"]
        XCTAssertEqual(value?.chapterTitle, "同章");XCTAssertEqual(value?.chapterOrder, 0)
        p.documents[0].evidence = [.init(unitID: "missing", quote: "")]
        value = try ReadingRecordCatalog.prepare(in: p, recordIDs: ["note:n"]).records["note:n"]
        XCTAssertEqual(value?.chapterKey, "@unbound");XCTAssertEqual(value?.chapterOrder, Int.max)
    }

}
