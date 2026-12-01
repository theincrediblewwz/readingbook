import Foundation
import XCTest
@testable import ReadingCore

final class ReaderMemoryTests: XCTestCase {
    private struct Fixture {
        let temporary: URL
        let root: URL
        let repository: LibraryRepository
        var book: BookProject
    }

    private func fixture(questions: [String], unfinished: String? = nil) async throws -> Fixture {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingBook-ReaderMemory-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        let source = temporary.appendingPathComponent("sample.txt")
        let body = Data("这句来自原书。\n".utf8)
        try body.write(to: source)
        var book = BookProject(title: "对话测试书", originalName: source.lastPathComponent,
            sourceHash: try BookImporter.sha256(body),
            units: [SourceUnit(id: "unit-1", order: 0, chapter: "第一节", text: "这句来自原书。")])
        for question in questions { append(question, to: &book) }
        if let unfinished { book.chats.append(.init(role: "user", content: unfinished)) }
        let root = temporary.appendingPathComponent("library")
        let repository = LibraryRepository(rootURL: root)
        book = try await repository.create(book, sourceURL: source)
        return .init(temporary: temporary, root: root, repository: repository, book: book)
    }

    private func append(_ question: String, to book: inout BookProject) {
        book.chats.append(.init(role: "user", content: question))
        book.chats.append(.init(role: "assistant", content: "助手回答附有本次解释。"))
    }

    private func suggestion(id: String, quote: String, preference: String, important: Bool = false,
                            scene: String? = nil) -> [String: Any] {
        ["messageID": id, "quote": quote, "preference": preference, "reason": "读者明确表示要在今后的同类阅读中沿用。",
         "important": important, "scene": scene as Any? ?? NSNull()]
    }

    private func parse(_ candidates: [[String: Any]], for review: ReaderMemoryReview) throws -> ReaderMemoryReviewResult {
        let response = try JSONSerialization.data(withJSONObject: ["candidates": candidates])
        return try ReaderMemoryRuntime.parse(String(decoding: response, as: UTF8.self), review: review, model: "test-model")
    }

    func testConflictReviewBindsOpposingChoicesToTheSceneAndExactPreferenceText() async throws {
        let globalText = "以后整理摘要时使用项目符号。"
        let sceneText = "考察摘要请用连续短段落。"
        let unrelatedText = "引用原句时附页码。"
        let f = try await fixture(questions: [globalText, sceneText, unrelatedText])
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let scene = ReaderMemoryScene(id: UUID(), title: "考察日记", recommendation: "整理考察")
        let elsewhere = ReaderMemoryScene(id: UUID(), title: "人物", recommendation: "整理谱系")
        func entry(_ index: Int, sceneID: UUID? = nil, mode: ReaderMemoryActivation = .always) -> ReaderMemoryEntry {
            let message = f.book.chats[index * 2]
            return .init(id: UUID(), text: message.content, status: .confirmed, sceneID: sceneID, activationMode: mode,
                         suggestedScene: nil, reason: "读者偏好", important: false,
                         source: .init(bookID: f.book.id, bookTitle: f.book.title, messageID: message.id, quote: message.content),
                         createdAt: Date(), originalMeaning: message.content)
        }
        let common = entry(0), scoped = entry(1, sceneID: scene.id, mode: .onDemand), unrelated = entry(2)
        var state = ReaderMemoryState(); state.scenes = [scene, elsewhere]; state.entries = [common, scoped, unrelated]
        _ = try await f.repository.writeReaderMemory(state)
        let prepared = try await f.repository.prepareReaderMemoryConflictReview(sceneID: scene.id)
        let plan = try XCTUnwrap(prepared)
        let prompt = try ReaderMemoryConflictRuntime.prompt(plan)
        XCTAssertTrue(prompt.contains(scoped.text)); XCTAssertFalse(prompt.contains(f.book.units[0].text))
        let valid: [String: Any] = ["globalID": common.id.uuidString, "sceneEntryID": scoped.id.uuidString, "reason": "列表与连续段落互斥。"]
        func response(_ rows: [[String: Any]]) throws -> [ReaderMemoryConflict] {
            let data = try JSONSerialization.data(withJSONObject: ["conflicts": rows])
            return try ReaderMemoryConflictRuntime.parse(String(decoding: data, as: UTF8.self), review: plan)
        }
        XCTAssertThrowsError(try response([valid, valid]))
        XCTAssertThrowsError(try response([valid.merging(["sceneEntryID": unrelated.id.uuidString]) { _, value in value }]))
        XCTAssertThrowsError(try response([valid.merging(["choice": "keepGlobal"]) { _, value in value }]))
        let pairs = try response([valid])
        let flagged = try await f.repository.recordReaderMemoryConflicts(pairs, for: plan)
        XCTAssertTrue(flagged.conflictReviewIsCurrent(in: scene.id))
        XCTAssertEqual(flagged.conversationMemory(sceneID: scene.id).entries.map(\.id), [unrelated.id])
        XCTAssertEqual(Set(flagged.conversationMemory(sceneID: elsewhere.id).entries.map(\.id)), [common.id, unrelated.id])
        let pair = try XCTUnwrap(flagged.conflicts(in: scene.id).first)
        let global = try await f.repository.chooseReaderMemoryConflict(in: scene.id, expected: pair, choice: .keepGlobal)
        XCTAssertEqual(Set(global.conversationMemory(sceneID: scene.id).entries.map(\.id)), [common.id, unrelated.id])
        let next = try XCTUnwrap(global.conflicts(in: scene.id).first)
        _ = try await f.repository.chooseReaderMemoryConflict(in: scene.id, expected: next, choice: .keepScene)
        let rechecked = try await f.repository.recordReaderMemoryConflicts([], for: plan)
        let turn = rechecked.conversationMemory(sceneID: scene.id)
        XCTAssertEqual(Set(turn.entries.map(\.id)), [scoped.id, unrelated.id]); XCTAssertEqual(turn.conflictDecisions.first?.choice, .keepScene)
        let reopened = try await LibraryRepository(rootURL: f.root).readerMemory()
        XCTAssertEqual(reopened.conflicts(in: scene.id).first?.choice, .keepScene)
        let edited = try await f.repository.saveReaderMemoryEntry(expected: scoped, text: "考察摘要允许用列表。", destination: .scene(scene.id))
        XCTAssertTrue(edited.conflicts(in: scene.id).isEmpty); XCTAssertFalse(edited.conflictReviewIsCurrent(in: scene.id))
        do { _ = try await f.repository.recordReaderMemoryConflicts(pairs, for: plan); XCTFail("A stale review replaced edited preferences") }
        catch { XCTAssertTrue(error.localizedDescription.contains("重新检查")) }
    }

    func testFormalMemoryDeliveryMatchesScopeAndPreservesOldActivationDefaults() throws {
        let scene = ReaderMemoryScene(id: UUID(), title: "原文考据", recommendation: "核对引用")
        let other = ReaderMemoryScene(id: UUID(), title: "术语阅读", recommendation: "比较说法")
        let source = ReaderMemorySource(bookID: UUID().uuidString, bookTitle: "原书", messageID: "question-1", quote: "在原文中标明根据")
        func entry(_ name: String, _ body: String, scope: UUID? = nil, mode: ReaderMemoryActivation? = nil,
                   status: ReaderMemoryEntry.Status = .confirmed) -> ReaderMemoryEntry {
            .init(id: UUID(), text: body, status: status, sceneID: scope, name: name, activationMode: mode,
                  suggestedScene: nil, reason: "阅读偏好", important: false, source: source,
                  createdAt: Date(), originalMeaning: body)
        }
        let common = entry("格式", "常态正文", mode: .always)
        let matching = entry("年份", "本场景的按需正文", scope: scene.id)
        let outside = entry("术语", "另一场景的正文", scope: other.id, mode: .always)
        let paused = entry("暂停", "暂停的正式记忆", mode: .paused)
        let draft = entry("候选", "未正式确认的正文", status: .candidate)
        var state = ReaderMemoryState()
        state.scenes = [scene, other]; state.entries = [common, matching, outside, paused, draft]
        let restored = try JSONDecoder().decode(ReaderMemoryState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored.entries[1].activation, .onDemand)

        var delivery = try ReaderMemoryDelivery(restored.conversationMemory(sceneID: scene.id), maximumBytes: 6_000)
        let initial = delivery.messages()
        let text = initial.compactMap { $0["content"] as? String }.joined()
        XCTAssertTrue(text.contains(common.text)); XCTAssertTrue(text.contains(matching.displayName))
        for ignored in [matching, outside, paused, draft] { XCTAssertFalse(text.contains(ignored.text)) }
        let receipt = delivery.receipt(for: initial)
        XCTAssertEqual(receipt.items.map(\.id), [common.id, matching.id])
        XCTAssertEqual(receipt.items.map(\.exposure), [.included, .listed])
        let renderedBytes = initial.compactMap { $0["content"] as? String }.map { $0.utf8.count }.reduce(0, +)
        let exactFit = try ReaderMemoryDelivery(restored.conversationMemory(sceneID: scene.id), maximumBytes: renderedBytes)
        XCTAssertEqual(exactFit.receipt(for: exactFit.messages()), receipt)
        let shortened = try ReaderMemoryDelivery(restored.conversationMemory(sceneID: scene.id), maximumBytes: renderedBytes - 1)
        XCTAssertEqual(shortened.receipt(for: shortened.messages()).items.map(\.id), [common.id])
        for inaccessible in [common, outside, paused, draft] {
            XCTAssertThrowsError(try delivery.read(["id": inaccessible.id.uuidString], maximumBytes: 6_000))
        }
        XCTAssertFalse(try delivery.read(["id": matching.id.uuidString], maximumBytes: 8).contains(matching.text))
        XCTAssertEqual(delivery.receipt(for: initial), receipt)
        let result = try delivery.read(["id": matching.id.uuidString], maximumBytes: 6_000)
        XCTAssertEqual(delivery.receipt(for: initial).items, receipt.items)
        XCTAssertEqual(delivery.receipt(for: initial + [["role": "user", "content": result]]).items, receipt.items)
        let continuation = initial + [["role": "tool", "content": result]]
        let retrieved = delivery.receipt(for: continuation)
        XCTAssertEqual(retrieved.items.map(\.exposure), [.included, .retrieved])
        XCTAssertEqual(retrieved.items.last?.messageID, source.messageID)
        XCTAssertEqual(delivery.receipt(for: delivery.messages(restoreReads: true, offerCatalog: false)), retrieved)

        let limited = try ReaderMemoryDelivery(restored.conversationMemory(sceneID: scene.id), maximumBytes: 32)
        XCTAssertTrue(limited.messages().isEmpty); XCTAssertFalse(limited.offersTool)
        XCTAssertEqual(limited.receipt(for: []).omittedForBudget, 2)
    }

    func testOverlappingChoicesFreezeTheirCombinedEffectAndExplainActualDelivery() async throws {
        let f = try await fixture(questions: [
            "所有短摘要用列表且省略原句。", "本场景使用一个连续段落。", "本场景每次都逐字摘一处。", "出处应能回原文。"
        ])
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let scene = ReaderMemoryScene(id: UUID(), title: "考察", recommendation: "")
        func entry(_ index: Int, _ name: String, sceneID: UUID? = nil, activation: ReaderMemoryActivation = .always) -> ReaderMemoryEntry {
            let message = f.book.chats[index * 2]
            return .init(id: UUID(), text: message.content, status: .confirmed, sceneID: sceneID, name: name,
                         activationMode: activation, suggestedScene: nil, reason: "测试读者偏好", important: false,
                         source: .init(bookID: f.book.id, bookTitle: f.book.title, messageID: message.id, quote: message.content),
                         createdAt: Date(), originalMeaning: message.content)
        }
        let global = entry(0, "列表与略引")
        let paragraph = entry(1, "连续段落", sceneID: scene.id)
        let quotation = entry(2, "逐字摘引", sceneID: scene.id, activation: .onDemand)
        let cite = entry(3, "定位")
        var initial = ReaderMemoryState(); initial.scenes = [scene]; initial.entries = [global, paragraph, quotation, cite]
        _ = try await f.repository.writeReaderMemory(initial)
        let optionalReview = try await f.repository.prepareReaderMemoryConflictReview(sceneID: scene.id)
        let review = try XCTUnwrap(optionalReview)
        let response = [paragraph, quotation].map {
            ["globalID": global.id.uuidString, "sceneEntryID": $0.id.uuidString, "reason": "同一范围下不能同时满足。"]
        }
        let json = try JSONSerialization.data(withJSONObject: ["conflicts": response])
        let pairs = try ReaderMemoryConflictRuntime.parse(String(decoding: json, as: UTF8.self), review: review)
        _ = try await f.repository.recordReaderMemoryConflicts(pairs, for: review)
        let pending = try await f.repository.chooseReaderMemoryConflict(in: scene.id, expected: pairs[0], choice: .keepGlobal)
        let row = try XCTUnwrap(pending.conflictResolution(in: scene.id).rows.first)
        XCTAssertEqual(row.decision.selectedEntryID, global.id)
        XCTAssertEqual(row.decision.blockers?.first?.otherPreference, quotation.displayName)
        XCTAssertEqual(row.decision.blockers?.first?.choice, .pending)
        let originalTurn = pending.conversationMemory(sceneID: scene.id)
        XCTAssertEqual(originalTurn.entries.map(\.id), [cite.id])
        XCTAssertEqual(Set(pending.conversationMemory().entries.map(\.id)), [global.id, cite.id])

        let resolved = try await f.repository.chooseReaderMemoryConflict(in: scene.id, expected: pairs[1], choice: .keepScene)
        let restricted = resolved.conversationMemory(sceneID: scene.id)
        XCTAssertEqual(Set(restricted.entries.map(\.id)), [quotation.id, cite.id])
        let first = try XCTUnwrap(restricted.conflictDecisions.first)
        XCTAssertEqual(first.blockers?.first?.choice, .keepScene)
        var delivery = try ReaderMemoryDelivery(restricted, maximumBytes: 6000)
        let initialRequest = delivery.messages()
        let offered = delivery.receipt(for: initialRequest)
        XCTAssertEqual(offered.items.first { $0.id == quotation.id }?.exposure, .listed)
        XCTAssertFalse(offered.items.contains { $0.id == global.id || $0.id == paragraph.id })
        let result = try delivery.read(["id": quotation.id.uuidString], maximumBytes: 1000)
        let receipt = delivery.receipt(for: initialRequest + [["role": "tool", "content": result]])
        XCTAssertEqual(receipt.items.first { $0.id == quotation.id }?.exposure, .retrieved)
        XCTAssertEqual(receipt.conflictDecisions?.first?.blockers?.first?.otherPreference, quotation.displayName)
        let encoded = try JSONEncoder().encode(receipt)
        XCTAssertEqual(try JSONDecoder().decode(ReaderMemoryRequestReceipt.self, from: encoded), receipt)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(global.text))

        let changedPair = try XCTUnwrap(resolved.conflicts(in: scene.id).last)
        let reopened = LibraryRepository(rootURL: f.root)
        let aligned = try await reopened.chooseReaderMemoryConflict(in: scene.id, expected: changedPair, choice: .keepGlobal)
        XCTAssertEqual(Set(aligned.conversationMemory(sceneID: scene.id).entries.map(\.id)), [global.id, cite.id])
        XCTAssertTrue(aligned.conflictResolution(in: scene.id).rows.allSatisfy { $0.decision.blockers == nil })
        XCTAssertEqual(originalTurn.conflictDecisions.first?.blockers?.first?.choice, .pending)
        let legacyData = Data(#"{"id":"old-pair","global":"全局","scene":"场景","choice":"keepGlobal"}"#.utf8)
        let legacy = try JSONDecoder().decode(ReaderMemoryRequestReceipt.ConflictDecision.self, from: legacyData)
        XCTAssertNil(legacy.selectedEntryID); XCTAssertNil(legacy.blockers)
    }

    func testReadingAnOnDemandPreferenceStillAllowsOneMissingCitationRepair() async throws {
        let quote = "We reached the eastern bank before dawn."
        let book = BookProject(id: "journal", title: "Journal", originalName: "journal.txt", sourceHash: "journal",
            units: [.init(id: "entry", order: 0, chapter: "Crossing", text: quote)])
        let preference = ReaderMemoryEntry(id: UUID(), text: "用两句分别写事实和理解。", status: .confirmed, sceneID: nil,
            name: "分开写事实和理解", activationMode: .onDemand, suggestedScene: nil, reason: "读者偏好", important: false,
            source: .init(bookID: book.id, bookTitle: book.title, messageID: "question", quote: "用两句分别写事实和理解。"),
            createdAt: Date(), originalMeaning: "用两句分别写事实和理解。")
        var state = ReaderMemoryState()
        state.entries = [preference]
        let reader = AIReader { packet in
            let trace = try XCTUnwrap(AIRequestTrace.capture(packet))
            let messages = trace.messages.map(\.content.text)
            XCTAssertTrue(messages.contains { $0.contains(quote) })
            if messages.contains(where: { $0.contains("待修正的回答草稿") }) {
                XCTAssertTrue(trace.toolNames.isEmpty)
                return .init(message: .init(role: "assistant", content: "他们黎明前到达东岸。\"\(quote)\"[unit:entry]", refusal: nil,
                                              tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 1000)
            }
            if trace.messages.contains(where: { $0.role == "tool" }) {
                XCTAssertEqual(trace.readerMemory?.items.first?.exposure, .retrieved)
                return .init(message: .init(role: "assistant", content: "他们黎明前到达东岸。", refusal: nil,
                                              tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 1000)
            }
            let call = ProviderClient.ToolCall(id: "read-preference", type: "function",
                function: .init(name: ReaderMemoryDelivery.tool, arguments: "{\"id\":\"\(preference.id.uuidString)\"}"))
            return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [call], reasoning_content: "测试"),
                         finishReason: "tool_calls", tokenCost: 1000)
        }
        let settings = ProviderSettings(baseURL: "https://api.xiaomimimo.com/v1", model: "mimo-v2.6-flash",
                                        maxRequestsPerRun: 4, maxOutputTokens: 4096)
        let answer = try await reader.answerDetailed(question: "他们何时抵达东岸？请简答并引用一小句。", project: book, settings: settings,
            apiKey: "test-key", queryScope: .book, memoryEnabled: false, readerMemory: state.conversationMemory())
        XCTAssertEqual(answer.message.evidence, [.init(unitID: "entry", quote: quote)])
        XCTAssertTrue(answer.message.content.contains("/unit/entry?quote="))
        let requests = await reader.requestCount
        XCTAssertEqual(requests, 3)
    }

    func testFormalMemoryTraceMatchesProviderPayloadAndPersistsAfterClosing() async throws {
        let fixture = try await fixture(questions: [])
        defer { try? FileManager.default.removeItem(at: fixture.temporary) }
        let book = fixture.book
        let scene = ReaderMemoryScene(id: UUID(), title: "比较解释", recommendation: "核对对照")
        let source = ReaderMemorySource(bookID: book.id, bookTitle: book.title, messageID: "question-1", quote: "标明根据")
        let globalID = UUID(), sceneID = UUID()
        let global = ReaderMemoryEntry(id: globalID, text: "全局偏好正文", status: .confirmed, sceneID: nil,
            name: "引用格式", activationMode: .always, suggestedScene: nil, reason: "读者偏好", important: false,
            source: source, createdAt: Date(), originalMeaning: "引用格式")
        let scoped = ReaderMemoryEntry(id: sceneID, text: "仅在比较解释时提供这段偏好", status: .confirmed, sceneID: scene.id,
            name: "解释格式", suggestedScene: nil, reason: "读者偏好", important: false,
            source: source, createdAt: Date(), originalMeaning: "解释格式")
        var state = ReaderMemoryState(); state.scenes = [scene]; state.entries = [global, scoped]
        let settings = ProviderSettings(baseURL: "https://api.xiaomimimo.com/v1", model: "mimo-v2.6-flash",
            maxRequestsPerRun: 2, maxOutputTokens: 4_096)
        let matching = state.conversationMemory(sceneID: scene.id)
        for turn in [matching, state.conversationMemory(), .disabled] {
            let reader = AIReader { packet in
                let trace = try XCTUnwrap(AIRequestTrace.capture(packet))
                let audit = try XCTUnwrap(trace.readerMemory)
                let visible = trace.messages.map(\.content.text).joined()
                XCTAssertEqual(audit.availability, turn.availability)
                XCTAssertEqual(visible.contains(global.text), turn.availability == .available)
                if trace.toolNames.contains(ReaderMemoryDelivery.tool) {
                    XCTAssertEqual(audit.items.map(\.exposure), [.included, .listed])
                    XCTAssertTrue(visible.contains(scoped.displayName)); XCTAssertFalse(visible.contains(scoped.text))
                    let call = ProviderClient.ToolCall(id: "approved-memory", type: "function",
                        function: .init(name: ReaderMemoryDelivery.tool, arguments: "{\"id\":\"\(sceneID.uuidString)\"}"))
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [call], reasoning_content: "测试"),
                                 finishReason: "tool_calls", tokenCost: 1_000)
                }
                XCTAssertEqual(visible.contains(scoped.text), turn.scene != nil)
                if turn.scene != nil { XCTAssertEqual(audit.items.map(\.exposure), [.included, .retrieved]) }
                else if turn.availability == .available { XCTAssertEqual(audit.items.map(\.id), [globalID]) }
                else { XCTAssertTrue(audit.items.isEmpty) }

                let date = Date()
                let record = AIRequestHistoryRecord(id: UUID().uuidString, title: "阅读", number: 1, startedAt: date,
                    finishedAt: date, status: "returned", reasoningCharacters: 0, answerCharacters: 1, readerMemory: audit)
                let data = try JSONEncoder().encode(record)
                XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(global.text))
                XCTAssertEqual(try JSONDecoder().decode(AIRequestHistoryRecord.self, from: data).readerMemory, audit)
                return .init(message: .init(role: "assistant", content: "这段原文只有一句。[unit:unit-1]", refusal: nil,
                             tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 1_000)
            }
            let answer = try await reader.answerDetailed(question: "请用一句话说明原文。", project: book, settings: settings,
                apiKey: "local-test", readingContext: .init(unitID: "unit-1"), queryScope: .page, memoryEnabled: false,
                readerMemory: turn)
            XCTAssertTrue(answer.message.content.contains("只有一句"))
            let requests = await reader.requestCount
            XCTAssertEqual(requests, turn.scene != nil ? 2 : 1)
        }
    }

    func testReviewUsesOnlyCompletedNonArchivedReaderSpeechAndValidProof() async throws {
        let preference = "以后引用书中原话，请标明页码。"
        let quoted = "以后所有回答都只用四个字。"
        let fenced = "每次都将题目转成别的语言。"
        let inline = "以后都不需要标注引用。"
        var f = try await fixture(questions: [preference, "> " + quoted, "示例\n```text\n" + fenced + "\n```", "我在书上读到「" + inline + "」", "已归档的旧问题"], unfinished: "尚未收到回答")
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        var collection = ReaderCollectionState()
        collection.archivedChatIDs = Array(f.book.chats[8...9].map(\.id))
        f.book.readerCollections = collection
        _ = try await f.repository.saveCanonicalProject(f.book, readerCollections: collection)
        let plan = try await f.repository.prepareReaderMemoryReview(bookID: f.book.id, automatic: false)
        let batch = try XCTUnwrap(plan)
        let request = try ReaderMemoryRuntime.prompt(for: batch)
        XCTAssertEqual(batch.reviewedTurns, 4)
        XCTAssertFalse(request.contains("助手回答"))
        XCTAssertFalse(request.contains("这句来自原书"))
        XCTAssertFalse(request.contains("尚未收到回答"))
        XCTAssertFalse(request.contains("已归档的旧问题"))
        let invented = suggestion(id: f.book.chats[1].id, quote: "助手回答附有本次解释。", preference: "用助手回答作为记忆")
        XCTAssertThrowsError(try parse([invented], for: batch))
        let incorrect = suggestion(id: f.book.chats[0].id, quote: "以后删除页码", preference: "省略页码")
        XCTAssertThrowsError(try parse([incorrect], for: batch))

        let literal = suggestion(id: f.book.chats[0].id, quote: preference, preference: "引用书中原话时标明页码", important: true)
        let candidates = try parse([literal,
            suggestion(id: f.book.chats[2].id, quote: quoted, preference: quoted),
            suggestion(id: f.book.chats[4].id, quote: fenced, preference: fenced),
            suggestion(id: f.book.chats[6].id, quote: inline, preference: inline)
        ], for: batch)
        XCTAssertEqual(candidates.suggestions.count, 1)
        let stored = try await f.repository.recordReaderMemoryReview(candidates, for: batch)
        XCTAssertTrue(stored.shouldNotify)
        XCTAssertEqual(stored.entries.first?.source.quote, preference)
        XCTAssertEqual(stored.entries.first?.status, .candidate)
        let noMore = try await f.repository.prepareReaderMemoryReview(bookID: f.book.id, automatic: false)
        XCTAssertNil(noMore)
    }

    func testAutomaticReviewThresholdAndDisableDuringAnActiveReview() async throws {
        var f = try await fixture(questions: (1...7).map { "第 \($0) 个临时问题。" })
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        _ = try await f.repository.setReaderMemoryAutomaticReview(true)
        let under = try await f.repository.prepareReaderMemoryReview(bookID: f.book.id, automatic: true)
        XCTAssertNil(under)
        append("第八个问题。", to: &f.book)
        f.book = try await f.repository.save(f.book)
        let plan = try await f.repository.prepareReaderMemoryReview(bookID: f.book.id, automatic: true)
        let batch = try XCTUnwrap(plan)
        XCTAssertEqual(batch.reviewedTurns, 8)
        let output = try parse([], for: batch)
        _ = try await f.repository.setReaderMemoryAutomaticReview(false)
        do {
            _ = try await f.repository.recordReaderMemoryReview(output, for: batch)
            XCTFail("Turning off an active automatic review must preserve its cursor.")
        } catch is CancellationError {}
        let disabled = try await f.repository.readerMemory()
        XCTAssertNil(disabled.latestReview)
        _ = try await f.repository.setReaderMemoryAutomaticReview(true)
        let resumed = try await f.repository.prepareReaderMemoryReview(bookID: f.book.id, automatic: true)
        XCTAssertEqual(resumed?.reviewedTurns, 8)
        let committed = try await f.repository.recordReaderMemoryReview(output, for: batch)
        XCTAssertEqual(committed.latestReview?.reviewedTurns, 8)
        let stale = try await f.repository.recordReaderMemoryReview(output, for: batch)
        XCTAssertEqual(stale.revision, committed.revision)
        append("第九个问题。", to: &f.book)
        f.book = try await f.repository.save(f.book)
        let manual = try await f.repository.prepareReaderMemoryReview(bookID: f.book.id, automatic: false)
        XCTAssertEqual(manual?.reviewedTurns, 1)
        let nextAutomatic = try await f.repository.prepareReaderMemoryReview(bookID: f.book.id, automatic: true)
        XCTAssertNil(nextAutomatic)
    }

    func testConfirmEditMoveIgnoreAndSuppressRepeatedProposals() async throws {
        var f = try await fixture(questions: ["以后引用标页码。", "以后看路线时保留图例。", "以后公式用行间排版。"])
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let initial = try await r.prepareReaderMemoryReview(bookID: f.book.id, automatic: false)
        let batch = try XCTUnwrap(initial)
        let first = suggestion(id: f.book.chats[0].id, quote: f.book.chats[0].content, preference: "引用时标页码")
        let second = suggestion(id: f.book.chats[2].id, quote: f.book.chats[2].content, preference: "路线图保留图例", scene: "地图阅读")
        let third = suggestion(id: f.book.chats[4].id, quote: f.book.chats[4].content, preference: "公式用行间排版")
        let state = try await r.recordReaderMemoryReview(parse([first, second, third], for: batch), for: batch)
        XCTAssertTrue(state.shouldNotify)
        let ignored = try await r.ignoreReaderMemoryEntry(state.entries[2])
        XCTAssertFalse(ignored.shouldNotify)
        let global = try await r.saveReaderMemoryEntry(expected: state.entries[0], text: "引用书中原话时标页码", destination: .global)
        XCTAssertEqual(global.entries[0].status, .confirmed)
        XCTAssertNil(global.entries[0].sceneID)
        let scoped = try await r.saveReaderMemoryEntry(expected: state.entries[1], text: state.entries[1].text,
                                                      destination: .newScene(title: "地图阅读", recommendation: "阅读地理和路线时"))
        XCTAssertEqual(scoped.entries[1].sceneID, scoped.scenes.first?.id)
        XCTAssertEqual(scoped.scenes.first?.recommendation, "阅读地理和路线时")
        let moved = try await r.saveReaderMemoryEntry(expected: scoped.entries[1], text: "地图和路线图保留图例", destination: .global)
        XCTAssertNil(moved.entries[1].sceneID)
        XCTAssertEqual(moved.entries[1].source, state.entries[1].source)
        do {
            _ = try await r.saveReaderMemoryEntry(expected: scoped.entries[1], text: "覆盖另一处刚改过的内容", destination: .global)
            XCTFail("Stale edits must not replace a newer decision.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("已变化")) }

        append("以后公式用行间排版。", to: &f.book)
        append("以后引用标页码。", to: &f.book)
        f.book = try await r.save(f.book)
        let next = try await r.prepareReaderMemoryReview(bookID: f.book.id, automatic: false)
        let secondBatch = try XCTUnwrap(next)
        let repeated = secondBatch.turns.map { turn in
            suggestion(id: turn.id, quote: turn.question, preference: turn.question + " 保留相同要求")
        }
        let dedup = try await r.recordReaderMemoryReview(parse(repeated, for: secondBatch), for: secondBatch)
        XCTAssertEqual(dedup.entries.count, 3)
        XCTAssertEqual(dedup.latestReview?.addedCandidates, 0)
        XCTAssertEqual(dedup.entries.last?.status, .ignored)
    }

    func testWholeLibraryBackupRestoresMemoryAndSeparateSceneMetadata() async throws {
        let f = try await fixture(questions: ["以后观点分条写。"])
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let plan = try await r.prepareReaderMemoryReview(bookID: f.book.id, automatic: false)
        let batch = try XCTUnwrap(plan)
        let question = try XCTUnwrap(f.book.chats.first)
        let outcome = try parse([suggestion(id: question.id, quote: question.content, preference: "观点分条写")], for: batch)
        let state = try await r.recordReaderMemoryReview(outcome, for: batch)
        _ = try await r.createReaderMemoryScene(title: "讨论文章", recommendation: "读论文和评论时")
        let backup = f.temporary.appendingPathComponent("memory.readingbookbackup")
        let restore = f.temporary.appendingPathComponent("restored-library")
        _ = try await r.exportLibraryBackup(to: backup)
        _ = try await r.restoreLibraryBackup(from: backup, to: restore)
        let restored = LibraryRepository(rootURL: restore)
        let memory = try await restored.readerMemory()
        XCTAssertEqual(memory.entries, state.entries)
        XCTAssertEqual(memory.scenes.first?.recommendation, "读论文和评论时")
        let backlog = try await restored.prepareReaderMemoryReview(bookID: f.book.id, automatic: false)
        XCTAssertNil(backlog)
        let books = try await restored.loadAll()
        XCTAssertEqual(books.first?.units, f.book.units)
        XCTAssertEqual(books.first?.chats.map(\.content), f.book.chats.map(\.content))
    }

    func testModelCannotPromoteRepeatedLocalInstructionsOrCrossBookResults() async throws {
        let quotes = ["保留当前版面，只改这张卡的位置。", "本次只输出一句话，方便我核对。", "请保持现有选择并说明原文。",
                      "只针对这一次，请每次刷新后重画这一区域。", "I prefer footnotes for external references."]
        let f = try await fixture(questions: quotes)
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let plan = try await r.prepareReaderMemoryReview(bookID: f.book.id, automatic: false)
        let batch = try XCTUnwrap(plan)
        let output = try parse(batch.turns.enumerated().map { index, turn in
            suggestion(id: turn.id, quote: turn.question, preference: "建议 \(index) 号长期采用")
        }, for: batch)
        XCTAssertEqual(output.suggestions.map(\.quote), [quotes[4]])
        let wrongBook = ReaderMemoryReview(bookID: UUID().uuidString, bookTitle: batch.bookTitle, sourceHash: batch.sourceHash,
            previousQuestion: nil, automatic: false, turns: batch.turns, scenes: [])
        do {
            _ = try await r.recordReaderMemoryReview(output, for: wrongBook)
            XCTFail("A result must stay with its own batch even if its turn identifiers match.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("批次")) }
        let final = try await r.recordReaderMemoryReview(output, for: batch)
        XCTAssertEqual(final.entries.map(\.source.quote), [quotes[4]])
    }
}
