import Foundation
import XCTest
@testable import ReadingCore

final class ReadingSourceBatchTests: XCTestCase {
    private func book() -> BookProject {
        BookProject(id: "batch-book", title: "批量原文", originalName: "book.pdf", sourceHash: "original", units: [
            .init(id: "one", order: 0, chapter: "一", page: 1, text: "甲行。\n乙行。🙂e\u{301}与原书的\\n。"),
            .init(id: "two", order: 1, chapter: "一", page: 2, text: "第二页，不改引号\"。\n下一行。"),
            .init(id: "three", order: 2, chapter: "二", page: 3, text: "后续未读结局。")])
    }
    private func session(_ b: BookProject) throws -> ReadingQuerySession {
        .init(snapshot: try .freeze(scope: .book, in: b), history: [], loader: nil, providedDocuments: [:], project: b)
    }
    private func object(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
    func testBatchMatchesSeparateReadsAndLiteralSourceReferencesWithoutReadingOtherPages() async throws {
        let b = book(); var batch = try session(b), one = try session(b)
        let result = try await batch.execute(name: "source_read", arguments: ["ids": ["one", "two"]], maximumBytes: 16000)
        let text = try batch.modelSourceReadText(result), value = try object(result)
        for id in ["one", "two"] {
            let part = try await one.execute(name: "source_read", arguments: ["id": id], maximumBytes: 16000)
            _ = try one.modelSourceReadText(part)
        }
        XCTAssertEqual(batch.sourceReferences, one.sourceReferences)
        XCTAssertEqual(batch.sourceExcerpts.map(\.0), ["one", "two"])
        XCTAssertEqual(batch.sourceExcerpts.map(\.1), Array(b.units.prefix(2).map(\.text)))
        XCTAssertTrue(text.contains(b.units[0].text)); XCTAssertTrue(text.contains(b.units[1].text))
        XCTAssertFalse(text.contains("后续未读结局")); XCTAssertFalse(text.contains("\"items\"")); XCTAssertFalse(text.contains("\"hash\""))
        XCTAssertTrue(text.contains("[unit:one] → [unit:two] 相邻 PDF 原页")); XCTAssertFalse(text.contains("[unit:three]"))
        XCTAssertEqual(value["partial"] as? Bool, false); XCTAssertEqual(value["remainingIDs"] as? [String], [])
        XCTAssertLessThanOrEqual(text.utf8.count, result.utf8.count)
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("[unit:three]", session: batch))
    }
    func testOutOfScopeOrDuplicateIDsAndMixedSingleArgumentsFailBeforeAnyRead() async throws {
        let b = book(); let snap = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "one", page: 1))
        for args: [String: Any] in [["ids": ["one", "two"]], ["ids": ["one", "missing"]], ["ids": ["one", "one"]],
                                   ["ids": [String]()], ["ids": ["one"], "id": "one"], ["ids": ["one"], "offset": 1],
                                   ["ids": ["one"], "expectedHash": "stale"], ["ids": ["one"], "length": 0],
                                   ["ids": ["one"], "length": true]] {
            var s = ReadingQuerySession(snapshot: snap, history: [], loader: nil, providedDocuments: [:], project: b)
            do { _ = try await s.execute(name: "source_read", arguments: args, maximumBytes: 16000); XCTFail("Invalid batch read succeeded") } catch {}
            XCTAssertTrue(s.sourceExcerpts.isEmpty); XCTAssertTrue(s.sourceReferences.isEmpty)
        }
    }
    func testSelectionBatchCannotRecoverUnselectedTextOfSamePage() async throws {
        let b = book(), chosen = "甲行。"
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .selection, in: b, context: .init(sourceHash: b.sourceHash, unitID: "one", selectedText: chosen, page: 1))
        var s = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: b)
        let raw = try await s.execute(name: "source_read", arguments: ["ids": ["one"]], maximumBytes: 4000)
        let text = try s.modelSourceReadText(raw)
        XCTAssertTrue(text.contains(chosen)); XCTAssertFalse(text.contains("乙行")); XCTAssertEqual(s.sourceExcerpts.map(\.1), [chosen])
        XCTAssertEqual(s.sourceReferences["one"]?.quote, chosen)
    }
    func testOneCharacterBudgetAcrossSeveralPagesHasExactContinuationAndNoUnreadCitation() async throws {
        let b = book(); var s = try session(b)
        let raw = try await s.execute(name: "source_read", arguments: ["ids": ["one", "two"], "length": 1], maximumBytes: 4000)
        let value = try object(raw), row = try XCTUnwrap((value["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["text"] as? String, "甲"); XCTAssertEqual(row["nextOffset"] as? Int, 1)
        XCTAssertEqual(value["remainingIDs"] as? [String], ["two"]); XCTAssertEqual(value["partial"] as? Bool, true)
        let formatted = try s.modelSourceReadText(raw)
        XCTAssertTrue(formatted.contains("后续起点：1")); XCTAssertTrue(formatted.contains("尚未读取的单元：two"))
        XCTAssertFalse(formatted.contains("相邻 PDF 原页"))
        XCTAssertEqual(s.sourceExcerpts.map(\.0), ["one"]); XCTAssertEqual(s.sourceReferences["one"]?.quote, "甲")
        XCTAssertNil(s.sourceReferences["two"])
        let remainder = try await s.execute(name: "source_read", arguments: ["id": "one", "offset": 1], maximumBytes: 4000)
        XCTAssertEqual(try object(remainder)["text"] as? String, String(b.units[0].text.dropFirst()))
    }
    func testWireByteLimitTruncatesOnlyWholeGraphemesAndSharesItAcrossUnits() async throws {
        var b = book(); let phrase = "🙂e\u{301}𠀀中\n"
        b.units[0].text = String(repeating: phrase, count: 3000)
        var s = try session(b)
        let raw = try await s.execute(name: "source_read", arguments: ["ids": ["one", "two", "three"]], maximumBytes: 900)
        let value = try object(raw), row = try XCTUnwrap((value["items"] as? [[String: Any]])?.first), text = try XCTUnwrap(row["text"] as? String)
        XCTAssertLessThanOrEqual(raw.utf8.count, 900); XCTAssertFalse(text.isEmpty)
        XCTAssertTrue(b.units[0].text.hasPrefix(text)); XCTAssertEqual(row["nextOffset"] as? Int, text.count)
        XCTAssertEqual(value["remainingIDs"] as? [String], ["two", "three"])
        XCTAssertEqual(s.sourceExcerpts.map(\.1), [text]); XCTAssertFalse(s.sourceExcerpts.contains { $0.0 == "two" })
        _ = try s.modelSourceReadText(raw); XCTAssertNil(s.sourceReferences["two"])
    }
    func testByteLimitedTailDoesNotGrantAnyUnitOmittedFromReturnedItems() async throws {
        var b = book();b.units[1].text = String(repeating: "第二页。", count: 3000)
        var s = try session(b)
        let raw = try await s.execute(name: "source_read", arguments: ["ids": ["one", "two", "three"]], maximumBytes: 1100)
        let value = try object(raw), rows = try XCTUnwrap(value["items"] as? [[String: Any]])
        XCTAssertLessThanOrEqual(raw.utf8.count, 1100)
        XCTAssertEqual(s.sourceExcerpts.map(\.0), rows.compactMap { $0["id"] as? String })
        XCTAssertFalse(rows.contains { $0["id"] as? String == "three" }); XCTAssertNil(s.sourceReferences["three"])
    }
    func testInconsistentBatchFormatterDoesNotIssueEarlierRowReferences() async throws {
        let b = book(); var s = try session(b)
        let raw = try await s.execute(name: "source_read", arguments: ["ids": ["one", "two"]], maximumBytes: 4000)
        var value = try object(raw), rows = try XCTUnwrap(value["items"] as? [[String: Any]])
        rows[1]["text"] = "伪造的原文。"; value["items"] = rows
        let forged = String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        XCTAssertThrowsError(try s.modelSourceReadText(forged)); XCTAssertTrue(s.sourceReferences.isEmpty)
        XCTAssertEqual(s.sourceExcerpts.map(\.1), Array(b.units.prefix(2).map(\.text)))
    }

    func testPageAliasesResolveOnlyWithinScopeAndExcessLengthKeepsAnExactContinuation() async throws {
        var b = book()
        b.units[0].text = String(repeating: "ab", count: 6600)
        var s = try session(b)
        let single = try await s.execute(name: "source_read", arguments: ["id": "第 1 页", "length": 20_000], maximumBytes: 16_000)
        let row = try object(single)
        XCTAssertEqual(row["id"] as? String, "one")
        XCTAssertEqual(row["appliedLength"] as? Int, 12_000)
        XCTAssertEqual(row["text"] as? String, String(b.units[0].text.prefix(12_000)))
        XCTAssertEqual(row["nextOffset"] as? Int, 12_000)
        XCTAssertEqual(row["resolvedFrom"] as? String, "第 1 页")
        let batch = try await s.execute(name: "source_read", arguments: ["ids": ["1", "[unit:two]"], "length": 20_000], maximumBytes: 16_000)
        let value = try object(batch)
        XCTAssertEqual(value["appliedLength"] as? Int, 12_000)
        XCTAssertEqual(value["remainingIDs"] as? [String], ["two"])

        let page = try ReadingQuerySnapshot.freeze(scope: .page, in: b, context: .init(unitID: "one", page: 1))
        var scoped = ReadingQuerySession(snapshot: page, history: [], loader: nil, providedDocuments: [:], project: b)
        for args: [String: Any] in [["id": "2"], ["ids": ["1", "one"]], ["id": "1", "length": -1], ["id": "1", "length": 1.4]] {
            do { _ = try await scoped.execute(name: "source_read", arguments: args, maximumBytes: 4000); XCTFail("An invalid read succeeded") }
            catch {}
        }
        XCTAssertTrue(scoped.sourceExcerpts.isEmpty)
        b.units[1].page = 1
        var shared = try session(b)
        do { _ = try await shared.execute(name: "source_read", arguments: ["id": "1"], maximumBytes: 4000); XCTFail("Ambiguous page succeeded") }
        catch { XCTAssertTrue(error.localizedDescription.contains("[unit:one]、[unit:two]")) }
        XCTAssertTrue(shared.sourceExcerpts.isEmpty)
    }

    func testOnlySealedAndStillVisibleCompleteOriginalsCanBeReused() async throws {
        let b = book()
        var s = try session(b)
        let first = try await s.execute(name: "source_read", arguments: ["id": "one"], maximumBytes: 4000)
        let wire = try s.modelSourceReadText(first)
        let full = try ReadingSourceDelivery.completeIDs(in: first, snapshot: s.snapshot)
        XCTAssertEqual(full, ["one"])
        var delivery = ReadingSourceDelivery()
        delivery.record(full, role: "tool", content: wire)
        XCTAssertTrue(delivery.visible(in: [["role": "user", "content": wire]]).isEmpty)
        XCTAssertTrue(delivery.visible(in: [["role": "tool", "content": wire + " altered"]]).isEmpty)
        s.completeSourcesOnWire = delivery.visible(in: [["role": "tool", "content": wire]])
        let batch = try await s.execute(name: "source_read", arguments: ["ids": ["1", "2"], "length": 20_000], maximumBytes: 16000)
        let packet = try object(batch)
        let returned = try XCTUnwrap(packet["items"] as? [[String: Any]])
        XCTAssertEqual(packet["reusedIDs"] as? [String], ["one"])
        XCTAssertEqual(returned.compactMap { $0["id"] as? String }, ["two"])
        let readable = try s.modelSourceReadText(batch)
        XCTAssertFalse(readable.contains(b.units[0].text))
        XCTAssertTrue(readable.contains("[unit:one]")); XCTAssertTrue(readable.contains(b.units[1].text))

        s.completeSourcesOnWire = delivery.visible(in: [])
        let again = try await s.execute(name: "source_read", arguments: ["id": "1", "length": 1], maximumBytes: 4000)
        XCTAssertEqual(try object(again)["text"] as? String, "甲")
        XCTAssertTrue(try ReadingSourceDelivery.completeIDs(in: again, snapshot: s.snapshot).isEmpty)
    }

    func testSearchKeepsMatchCountsAndOnlyRepeatsSnippetsOutsideTheVisibleOriginals() async throws {
        var b = book()
        b.units[0].text += " 两岸岩石"
        b.units[1].text += " 河边岩石"
        var s = try session(b)
        let read = try await s.execute(name: "source_read", arguments: ["id": "one"], maximumBytes: 4000)
        var delivered = ReadingSourceDelivery()
        let readable = try s.modelSourceReadText(read)
        delivered.record(try ReadingSourceDelivery.completeIDs(in: read, snapshot: s.snapshot), role: "tool", content: readable)
        s.completeSourcesOnWire = delivered.visible(in: [["role": "tool", "content": readable]])

        let search = try await s.execute(name: "source_search", arguments: ["keywords": ["岩石"], "limit": 1], maximumBytes: 1600)
        let first = try object(search), hit = try XCTUnwrap((first["hits"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["totalMatches"] as? Int, 2)
        XCTAssertEqual(first["nextOffset"] as? Int, 1)
        XCTAssertEqual(first["sourceUnitsAlreadyProvided"] as? Int, 1)
        XCTAssertEqual(hit["id"] as? String, "one")
        XCTAssertEqual(hit["bodyAlreadyProvided"] as? Bool, true)
        XCTAssertNil(hit["snippet"])
        let next = try await s.execute(name: "source_search", arguments: ["keywords": ["岩石"], "offset": 1], maximumBytes: 1600)
        let second = try object(next), newHit = try XCTUnwrap((second["hits"] as? [[String: Any]])?.first)
        XCTAssertEqual(newHit["id"] as? String, "two")
        XCTAssertTrue((newHit["snippet"] as? String)?.contains("河边岩石") == true)
        XCTAssertTrue(second["nextOffset"] is NSNull)

        s.completeSourcesOnWire = delivered.visible(in: [])
        let noLongerVisible = try await s.execute(name: "source_search", arguments: ["keywords": ["岩石"]], maximumBytes: 1600)
        let restored = try XCTUnwrap((try object(noLongerVisible)["hits"] as? [[String: Any]])?.first)
        XCTAssertNil(restored["bodyAlreadyProvided"])
        XCTAssertTrue((restored["snippet"] as? String)?.contains("两岸岩石") == true)
    }

    func testFollowUpStartsWithPriorCitedPageAndOnlyAReferenceForTheNextPage() async throws {
        var b = book()
        let context = ReadingContext(sourceHash: b.sourceHash, unitID: "two", page: 2)
        let snap = try ReadingQuerySnapshot.freeze(scope: .readSoFar, in: b, context: context)
        let chatContext = try ReadingChatContext(snapshot: snap, avoidsSpoilers: true)
        var prior = ChatMessage(role: "user", content: "首行写了什么？")
        prior.conversationMode = .reading; prior.answerStyle = .mentor; prior.readingContext = chatContext
        var answer = ChatMessage(role: "assistant", content: "写了甲行。", evidence: [.init(unitID: "one", quote: "甲行。")])
        answer.conversationMode = .reading; answer.answerStyle = .mentor; answer.readingContext = chatContext
        b.chats = [prior, answer]
        let prepared = try ReadingPreparedAnswer.freeze(project: b, scope: .readSoFar, context: context)
        let reader = AIReader { packet in
            let trace = try XCTUnwrap(AIRequestTrace.capture(packet))
            let text = trace.messages.map(\.content.text).joined()
            XCTAssertTrue(text.contains("下列为相邻位置，未附正文"))
            XCTAssertTrue(text.contains("【原文 [unit:one]") && text.contains("甲行。"))
            XCTAssertFalse(text.contains("后续未读结局。"))
            let tool = trace.messages.first { $0.role == "tool" }
            if tool == nil {
                XCTAssertTrue(text.contains("[unit:two]"))
                XCTAssertFalse(text.contains("下一行。"))
                let read = ProviderClient.ToolCall(id: "both", type: "function",
                    function: .init(name: "source_read", arguments: #"{"ids":["one","two"]}"#))
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [read], reasoning_content: "测试"),
                             finishReason: "tool_calls", tokenCost: 1000)
            }
            XCTAssertTrue(tool!.content.text.contains("下一行。"))
            XCTAssertTrue(tool!.content.text.contains("已在本次实际发送的上下文中提供完整的获准原文：[unit:one]"))
            XCTAssertFalse(tool!.content.text.contains("甲行。"))
            return .init(message: .init(role: "assistant", content: "首段是甲行。[unit:one] 次段在第二页。[unit:two]", refusal: nil,
                                         tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 1000)
        }
        let settings = ProviderSettings(baseURL: "https://api.xiaomimimo.com/v1", model: "mimo-v2.6-flash",
                                        maxRequestsPerRun: 4, maxOutputTokens: 4096)
        let result = try await reader.answerDetailed(question: "和下一页对照。", prepared: prepared, settings: settings,
                                                     apiKey: "test-key", memoryEnabled: false)
        XCTAssertEqual(result.message.evidence.map(\.unitID), ["one", "two"])
        let count = await reader.requestCount
        XCTAssertEqual(count, 2)
    }

    func testFollowUpOmitsPreviousEvidenceOutsideAuthorizationOrWithChangedText() throws {
        let b = book()
        let same = try ReadingQuerySnapshot.freeze(scope: .readSoFar, in: b, context: .init(unitID: "two", page: 2))
        let across = try ReadingQuerySnapshot.freeze(scope: .book, in: b)
        var old = ChatMessage(role: "assistant", content: "之前的答复。", evidence: [
            .init(unitID: "three", quote: "后续未读结局。"), .init(unitID: "one", quote: "已改版的旧原句。")
        ])
        old.readingContext = try ReadingChatContext(snapshot: across, avoidsSpoilers: true)
        var query = ReadingQuerySession(snapshot: same, history: [old], loader: nil, providedDocuments: [:], project: b)
        XCTAssertNil(try query.initialFollowUpSources(maximumBytes: 8_192))
        XCTAssertTrue(query.sourceExcerpts.isEmpty)
        old.evidence.append(.init(unitID: "two", quote: "下一行。"))
        query = ReadingQuerySession(snapshot: same, history: [old], loader: nil, providedDocuments: [:], project: b)
        let narrow = try XCTUnwrap(query.initialFollowUpSources(maximumBytes: 8_192))
        XCTAssertEqual(try ReadingSourceDelivery.completeIDs(in: narrow.packet, snapshot: same), ["two"])
        XCTAssertTrue(narrow.locations.contains("[unit:one]"))
        XCTAssertFalse(narrow.locations.contains("[unit:three]"))
        XCTAssertFalse(narrow.packet.contains("后续未读结局"))
    }

    func testShortBookFirstRequestIncludesTheWholeAuthorizedOriginalOrFallsBackToOnDemand() async throws {
        for fits in [true, false] {
            var b = book()
            if !fits { b.units[1].text += String(repeating: "超过完整预送预算的正文。", count: 960) }
            let original = b
            let reader = AIReader { prepared in
                let trace = try XCTUnwrap(AIRequestTrace.capture(prepared))
                let messages = trace.messages.filter { $0.role == "user" }.map(\.content.text)
                XCTAssertEqual(messages.contains { $0.contains("【原文 [unit:one]") }, fits)
                XCTAssertEqual(messages.contains { $0.contains("后续未读结局。") }, fits)
                let receipts = trace.messages.filter { $0.role == "tool" }.map(\.content.text)
                if receipts.isEmpty {
                    let call = fits
                        ? ProviderClient.ToolCall(id: "search", type: "function", function: .init(name: "source_search", arguments: #"{"keywords":["甲行"]}"#))
                        : ProviderClient.ToolCall(id: "read", type: "function", function: .init(name: "source_read", arguments: #"{"id":"one"}"#))
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [call], reasoning_content: "测试"),
                                 finishReason: "tool_calls", tokenCost: 1_000)
                }
                if fits {
                    let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(receipts[0].utf8)) as? [String: Any])
                    let hit = try XCTUnwrap((receipt["hits"] as? [[String: Any]])?.first)
                    XCTAssertEqual(receipt["sourceUnitsAlreadyProvided"] as? Int, original.units.count)
                    XCTAssertEqual(hit["bodyAlreadyProvided"] as? Bool, true)
                    XCTAssertNil(hit["snippet"])
                } else { XCTAssertTrue(receipts[0].contains(original.units[0].text)) }
                return .init(message: .init(role: "assistant", content: "首行写的是甲行。[unit:one]", refusal: nil, tool_calls: nil,
                                            reasoning_content: nil), finishReason: "stop", tokenCost: 1_000)
            }
            let settings = ProviderSettings(baseURL: "https://api.xiaomimimo.com/v1", model: "mimo-v2.6-flash",
                                           maxRequestsPerRun: 3, maxOutputTokens: 4096)
            let answer = try await reader.answerDetailed(question: "请说明首行。", project: original, settings: settings, apiKey: "test-key",
                queryScope: .book, memoryEnabled: false, preferences: .init(interaction: .reading))
            XCTAssertEqual(answer.message.evidence.first?.unitID, "one")
            let count = await reader.requestCount
            XCTAssertEqual(count, 2)
        }
    }

    func testReaderReplaysBothBadArgumentsAsReusableSourceReceiptsOnRealEntryPoint() async throws {
        let b = book()
        let reader = AIReader { prepared in
            let trace = try XCTUnwrap(AIRequestTrace.capture(prepared))
            let returned = trace.messages.filter { $0.role == "tool" }.map(\.content.text)
            let systemProvidedPage = trace.messages.contains { $0.role == "user" && $0.content.text.contains(b.units[0].text) }
            XCTAssertTrue(systemProvidedPage)
            if returned.isEmpty {
                let calls: [ProviderClient.ToolCall] = [
                    .init(id: "raw-page", type: "function", function: .init(name: "source_read", arguments: #"{"id":"1"}"#)),
                    .init(id: "excess-length", type: "function", function: .init(name: "source_read", arguments: #"{"ids":["one"],"length":20000}"#)),
                    .init(id: "tail", type: "function", function: .init(name: "source_read", arguments: #"{"id":"one","offset":2}"#))
                ]
                return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: calls, reasoning_content: "测试"),
                             finishReason: "tool_calls", tokenCost: 1_000)
            }
            XCTAssertEqual(returned.count, 3)
            for text in returned {
                let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
                XCTAssertEqual(receipt["ok"] as? Bool, true)
                XCTAssertEqual(receipt["reusedIDs"] as? [String], ["one"])
                XCTAssertEqual(receipt["bodyProvided"] as? Bool, false)
                XCTAssertFalse(text.contains(b.units[0].text))
            }
            return .init(message: .init(role: "assistant", content: "首行写的是甲行。[unit:one]", refusal: nil,
                         tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 1_000)
        }
        let settings = ProviderSettings(baseURL: "https://api.xiaomimimo.com/v1", model: "mimo-v2.6-flash",
                                       maxRequestsPerRun: 3, maxOutputTokens: 4096)
        let answer = try await reader.answerDetailed(question: "请说明首行。", project: b, settings: settings, apiKey: "test-key",
            readingContext: .init(sourceHash: b.sourceHash, unitID: "one", page: 1), queryScope: .page, memoryEnabled: false)
        XCTAssertEqual(answer.message.evidence.first?.unitID, "one")
        let count = await reader.requestCount
        XCTAssertEqual(count, 2)
    }
}
