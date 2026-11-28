import Foundation
import XCTest
@testable import ReadingCore

private actor ToolPresentationRequests {
    var values: [Data] = []
    func record(_ messages: [[String: Any]]) throws -> Int {
        values.append(try JSONSerialization.data(withJSONObject: messages)); return values.count
    }
}
private final class ToolPresentationProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [AIProgressEvent] = []
    func record(_ value: AIProgressEvent) { lock.lock(); defer { lock.unlock() }; values.append(value) }
    func traces() -> [AIToolTrace] { lock.lock(); defer { lock.unlock() }; return values.compactMap(\.toolTrace) }
}

final class ReadingToolPresentationTests: XCTestCase {
    private func book() -> BookProject {
        let quote = String(repeating: "黃蓋火攻。\n曹操退軍。", count: 30)
        var book = BookProject(id: "wire-test", title: "合成阅读测试", originalName: "book.txt", sourceHash: "wire-source", units: [
            .init(id: "u1", order: 0, chapter: "一", page: 1, text: quote),
            .init(id: "u2", order: 1, chapter: "二", page: 2, text: "后文未提供。")])
        PluginEngine.seed(&book)
        book.entities = [.init(id: "gai", typeID: "person", name: "黃蓋", evidence: [.init(unitID: "u1", quote: quote)])]
        return book
    }
    private func session() throws -> ReadingQuerySession {
        let book = book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: "u1", page: 1))
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        _ = try session.initialSource(maximumBytes: 8000); return session
    }
    private func object(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
    func testOnlyWholeAlreadySuppliedEvidenceCompactsAndRoundTripsLiterally() throws {
        let session = try session(), quote = book().units[0].text
        let raw = try session.json(["ok": true, "version": "unchanged-hash", "object": ["id": "gai", "summary": quote,
            "evidence": [["unitID": "u1", "quote": quote, "locator": "第 1 页"]]], "nextOffset": 20, "partial": true])
        let output = try session.modelReadToolResult(raw, tool: "object_get"), row = try object(output)
        let nested = try XCTUnwrap(row["object"] as? [String: Any]), evidence = try XCTUnwrap(nested["evidence"] as? [[String: Any]])
        XCTAssertEqual(evidence.count, 1); XCTAssertEqual(evidence.first?["sourceRef"] as? String, "u1")
        XCTAssertEqual(evidence.first?["locator"] as? String, "第 1 页")
        XCTAssertNil(evidence.first?["quote"]); XCTAssertEqual(nested["summary"] as? String, quote)
        XCTAssertEqual(row["version"] as? String, "unchanged-hash"); XCTAssertEqual(row["nextOffset"] as? Int, 20); XCTAssertEqual(row["partial"] as? Bool, true)
        XCTAssertLessThan(output.utf8.count, raw.utf8.count)
        let sourceRef = try XCTUnwrap(evidence.first?["sourceRef"] as? String)
        let expanded = try session.resolveSourceReferences(in: JSONSerialization.data(withJSONObject: ["evidence": [["sourceRef": sourceRef]]]))
        let decoded = try object(String(decoding: expanded, as: UTF8.self))
        let restored = try XCTUnwrap((decoded["evidence"] as? [[String: String]])?.first)
        XCTAssertTrue(restored["quote"]?.utf8.elementsEqual(quote.utf8) == true); XCTAssertEqual(restored["unitID"], "u1")
        XCTAssertEqual(session.sourceExcerpts.count, 1); XCTAssertEqual(session.sourceReferences.count, 2)
    }
    func testUnsentPartialUnicodeEquivalentAndAdditionalEvidenceFieldsAreNotRewritten() throws {
        var session = try session()
        let quote = book().units[0].text
        let decomposed = "e\u{301}" + quote, composed = "é" + quote
        session.sourceReferences["unicode"] = .init(unitID: "u1", quote: decomposed)
        session.sourceExcerpts.append(("u1", decomposed))
        XCTAssertEqual(decomposed, composed, "Swift规范等价不等于引文逐字节相同")
        let rows: [[String: Any]] = [["unitID": "u1", "quote": String(quote.prefix(5))], ["unitID": "u2", "quote": "后文未提供。"],
            ["unitID": "u1", "quote": composed], ["unitID": "u1", "quote": quote, "custom": true]]
        let raw = try session.json(["evidence": rows, "quote": quote])
        XCTAssertEqual(try session.modelReadToolResult(raw, tool: "relations_list"), raw)
        XCTAssertEqual(try session.modelReadToolResult(raw, tool: "source_read"), raw)
        XCTAssertEqual(try session.modelReadToolResult("invalid", tool: "object_get"), "invalid")
        session.sourceExcerpts = []
        XCTAssertEqual(try session.modelReadToolResult(try session.json(["evidence": [["unitID": "u1", "quote": quote]]]), tool: "object_get"), try session.json(["evidence": [["unitID": "u1", "quote": quote]]]))
    }

    func testRelationEvidenceIssuesExactQuoteOnlyWhenFullProofWasReturned() async throws {
        var project = book()
        let proof = Evidence(unitID: "u1", quote: "船上的人登岸查看。")
        let repeated = Evidence(unitID: "u1", quote: "黃蓋火攻。")
        project.units[0].text += "\n" + proof.quote
        project.entities[0].evidence = [proof]
        project.entities.append(.init(id: "jun", typeID: "person", name: "曹操", evidence: [proof]))
        project.relations = [.init(id: "r1", fromID: "gai", toID: "jun", label: "交战", evidence: [proof, repeated])]
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: project, context: .init(unitID: "u1"))
        var query = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: project)
        let compact = try await query.execute(name: "relations_list", arguments: ["objectID": "gai", "includeEvidence": false], maximumBytes: 8_000)
        XCTAssertFalse(compact.contains("answerQuote"))
        XCTAssertFalse(compact.contains(proof.quote))
        XCTAssertTrue(query.answerQuoteReferences.isEmpty)
        let wire = try await query.execute(name: "relations_list", arguments: ["objectID": "gai", "includeEvidence": true], maximumBytes: 8_000)
        let row = try XCTUnwrap((try object(wire)["items"] as? [[String: Any]])?.first)
        let relation = try XCTUnwrap(row["relation"] as? [String: Any])
        let references = try XCTUnwrap(relation["evidence"] as? [[String: String]])
        let reference = try XCTUnwrap(references.first { $0["quote"] == proof.quote })
        XCTAssertEqual(reference["citation"], "[unit:u1]")
        let marker = try XCTUnwrap(reference["answerQuote"])
        XCTAssertEqual(try ReadingAnswerEngine.citations(marker, session: query), [proof])
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("[quote:u1]", session: query))
        let ambiguous = try XCTUnwrap(references.first { $0["quote"] == repeated.quote })
        XCTAssertEqual(ambiguous["citation"], "[unit:u1]")
        XCTAssertNil(ambiguous["answerQuote"])
    }

    func testExactRelationReadsOnlyItsTimeAndSourceAndRespectsFrozenScope() async throws {
        var project = book()
        let passage = "黃蓋交書給曹操。"
        let time = "是年六月。"
        project.units[0].text += "\n" + passage + time
        let proof = Evidence(unitID: "u1", quote: passage)
        project.entities[0].evidence = [proof]
        project.entities.append(.init(id: "jun", typeID: "person", name: "曹操", evidence: [proof]))
        let hidden = Evidence(unitID: "u2", quote: project.units[1].text)
        project.relations = [
            .init(id: "letter", fromID: "gai", toID: "jun", label: "交書", evidence: [proof]),
            .init(id: "later", fromID: "gai", toID: "jun", label: "未分享", evidence: [hidden]),
            .init(id: "unknown", fromID: "jun", toID: "gai", label: "另有往來", evidence: [proof])
        ]
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: project.sourceHash, unitID: "u1", quote: time, in: project)
        let extent = TemporalExtent(sourceText: time, calendar: "gregorian", start: .init(year: 208, month: 6),
            precision: .month, uncertainty: .approximate, assertion: .inferred, explanation: "根据同段落的纪年推算。")
        project.temporalKnowledge = .init(anchors: [anchor],
            relationMetadata: [.init(id: "month", relationID: "letter", validity: extent, sourceAnchorIDs: [anchor.id])])
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: project, context: .init(unitID: "u1"))
        var query = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: project)
        let raw = try await query.execute(name: "relations_list", arguments: ["relationID": "letter"], maximumBytes: 8_000)
        let reply = try object(raw)
        let row = try XCTUnwrap((reply["items"] as? [[String: Any]])?.first)
        let relation = try XCTUnwrap(row["relation"] as? [String: Any])
        XCTAssertEqual(reply["total"] as? Int, 1)
        XCTAssertEqual(relation["id"] as? String, "letter")
        XCTAssertTrue((row["timeSummary"] as? String)?.contains("推算时间") == true)
        XCTAssertTrue(raw.contains("根据同段落的纪年推算。"))
        XCTAssertNil((row["metadata"] as? [String: Any])?["validity"])
        XCTAssertEqual(row["timeExplanation"] as? String, "根据同段落的纪年推算。")
        XCTAssertNil(row["sourceExtent"], "派生的原文轴位置不应当作关系记下的时间")
        let clock = try XCTUnwrap((row["timeEvidence"] as? [[String: String]])?.first)
        XCTAssertEqual(clock["quote"], time)
        let evidence = try XCTUnwrap((relation["evidence"] as? [[String: String]])?.first)
        let mark = try XCTUnwrap(evidence["answerQuote"])
        XCTAssertEqual(try ReadingAnswerEngine.citations(mark, session: query), [proof])
        XCTAssertTrue(evidence["locator"]?.contains("第 1 页") == true)
        XCTAssertTrue(query.renderAnswerQuotes(mark).contains("/unit/u1?quote="))
        let detailed = try object(try await query.execute(name: "relations_list", arguments: ["relationID": "letter", "includeTimeDetails": true], maximumBytes: 8_000))
        let record = try XCTUnwrap((detailed["items"] as? [[String: Any]])?.first)
        XCTAssertNotNil((record["metadata"] as? [String: Any])?["validity"])
        XCTAssertEqual(row["timeSummary"] as? String, record["timeSummary"] as? String)
        XCTAssertFalse(raw.contains("另有往來") || raw.contains(hidden.quote))
        let absent = try object(try await query.execute(name: "relations_list", arguments: ["relationID": "later"], maximumBytes: 8_000))
        XCTAssertEqual(absent["total"] as? Int, 0)
        let unknown = try await query.execute(name: "relations_list", arguments: ["relationID": "unknown"], maximumBytes: 8_000)
        XCTAssertTrue(unknown.contains("没有单独记录日期，也没有单独标注叙事顺序"))
    }

    func testExactRelationOffersAShortSourceLinkFromLongEvidenceWithLineWraps() async throws {
        var project = book()
        project.originalName = "book.pdf"
        let quote = "周寧把地圖交給林羽，請她明早帶\n來同看。"
        let passage = "小鎮紀事\n" + String(repeating: "倉房的窗戶整晚開著。", count: 25) + "\n" + quote
        project.units[0].text = passage
        let longProof = Evidence(unitID: "u1", quote: passage)
        project.entities = [
            .init(id: "first", typeID: "person", name: "周寧", evidence: [longProof]),
            .init(id: "second", typeID: "person", name: "林羽", evidence: [longProof])
        ]
        project.relations = [.init(id: "map", fromID: "first", toID: "second", label: "交付地圖", evidence: [longProof])]
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: project.sourceHash, unitID: "u1", quote: passage, in: project)
        let analysis = "整理者依页序标注。"
        let order = TemporalExtent(precision: .narrative, narrativeStart: 0, assertion: .explicit, explanation: analysis, narrativeDomain: "source-order")
        project.temporalKnowledge = .init(anchors: [anchor],
            relationMetadata: [.init(id: "order", relationID: "map", validity: order, sourceAnchorIDs: [anchor.id])])
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: project, context: .init(unitID: "u1"))
        var query = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: project)

        let overview = try await query.execute(name: "relations_list", arguments: ["relationID": "map", "includeEvidence": false], maximumBytes: 8_000)
        XCTAssertFalse(overview.contains("answerQuote"))
        XCTAssertTrue(query.answerQuoteReferences.isEmpty)

        query.recordSourceExcerpt("u1", text: quote)
        let raw = try await query.execute(name: "relations_list", arguments: ["relationID": "map"], maximumBytes: 8_000)
        XCTAssertFalse(raw.contains(analysis))
        let row = try XCTUnwrap((try object(raw)["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["timeSummary"] as? String, "原文先后，非史事日期")
        let short = try XCTUnwrap((row["answerQuotes"] as? [[String: String]])?.first)
        let marker = try XCTUnwrap(short["answerQuote"])
        XCTAssertEqual(short["quote"], quote)
        XCTAssertEqual(try ReadingAnswerEngine.citations(marker, session: query), [Evidence(unitID: "u1", quote: quote)])
        XCTAssertTrue(query.renderAnswerQuotes(marker).contains("%0A"))
        XCTAssertEqual(query.sourceExcerpts.filter { $0.0 == "u1" }.map(\.1), [passage])
        let direct = "「\(ReadingReviewQuote.display(quote))」[unit:u1]"
        XCTAssertTrue(query.checkQuotedCitations(direct, guide: true).issues.isEmpty)
        XCTAssertTrue(query.renderAnswerQuotes(direct).contains("%0A"))
        let relation = try XCTUnwrap(row["relation"] as? [String: Any])
        XCTAssertEqual((relation["evidence"] as? [[String: String]])?.first?["quote"], passage)
    }

    func testParallelRelationAndEventReadsKeepIndependentResults() async throws {
        var fixture = book()
        let proof = Evidence(unitID: "u1", quote: "黃蓋火攻。")
        fixture.entities.append(.init(id: "other", typeID: "person", name: "曹操", evidence: [proof]))
        fixture.relations = [.init(id: "record", fromID: "gai", toID: "other", label: "交接文书", evidence: [proof])]
        fixture.events = [.init(id: "saved-event", name: "水上交战", startYear: 208, participantIDs: ["gai"], evidence: [proof])]
        for (hasCatalog, hasEvents) in [(false, false), (true, false), (true, true)] {
            var scopedFixture = fixture
            if !hasCatalog { scopedFixture.events = [] }
            let project = scopedFixture
            let wire = ToolPresentationRequests()
            let readEvent = hasEvents ? #"{"entityID":"gai"}"# : #"{"entityID":"other"}"#
            _ = try await ReadingAnswerEngine.run(question: "核对这条已存关系的时间，并查这个人的已存事件。", project: project,
                settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
                context: .init(unitID: "u1"), scope: .page, history: [], memory: nil, memoryEnabled: false,
                documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 3,
                preferences: .init(interaction: .functional)) { messages, _, _, _ in
                let step = try await wire.record(messages)
                if step == 1 {
                    let event = ProviderClient.ToolCall(id: "event", type: "function", function: .init(name: "events_query", arguments: readEvent))
                    let relation = ProviderClient.ToolCall(id: "relation", type: "function",
                        function: .init(name: "relations_list", arguments: #"{"relationID":"record"}"#))
                    let calls = hasEvents ? [event, relation] : [relation, event]
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: calls, reasoning_content: nil),
                                 finishReason: "tool_calls", tokenCost: 10)
                }
                return .init(message: .init(role: "assistant", content: "这条关系没有单独记录日期。[unit:u1]", refusal: nil,
                                           tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 10)
            }
            let requests = await wire.values
            XCTAssertEqual(requests.count, 2)
            let messages = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(requests.last)) as? [[String: Any]])
            let response = try XCTUnwrap(messages.first { $0["tool_call_id"] as? String == "event" }?["content"] as? String)
            let receipt = try object(response)
            XCTAssertEqual(receipt["total"] as? Int, hasEvents ? 1 : 0)
            XCTAssertEqual(response.contains("saved-event"), hasEvents)
            XCTAssertEqual(receipt["eventCatalogEmpty"] as? Bool, hasCatalog ? nil : true)
            XCTAssertEqual(receipt["queryFeedback"] != nil, hasCatalog && !hasEvents)
            let exact = try XCTUnwrap(messages.first { $0["tool_call_id"] as? String == "relation" }?["content"] as? String)
            let row = try XCTUnwrap((try object(exact)["items"] as? [[String: Any]])?.first)
            XCTAssertTrue((row["timeSummary"] as? String)?.contains("没有单独标注叙事顺序") == true)
            XCTAssertNil(row["sourceExtent"])
            XCTAssertFalse(exact.contains("saved-event"))
        }
    }

    func testShortRelationContextStaysWithinTheFrozenSourceSlice() async throws {
        var project = book()
        let quote = "林言把包裹交给周宁。"
        let nearby = "周宁到了晚上才打开包裹。"
        let distant = "多日以后的独立记载。"
        project.units[0].text = quote + "\n\n" + nearby + String(repeating: "后续阅读段落。", count: 150) + distant
        let proof = Evidence(unitID: "u1", quote: quote)
        project.entities = [
            .init(id: "a", typeID: "person", name: "林言", evidence: [proof]),
            .init(id: "b", typeID: "person", name: "周宁", evidence: [proof]),
        ]
        project.relations = [.init(id: "record", fromID: "a", toID: "b", label: "移交包裹", evidence: [proof])]
        let context = ReadingContext(unitID: "u1", selectedText: quote, page: 1)
        let page = try ReadingQuerySnapshot.freeze(scope: .page, in: project, context: context)
        let selection = try ReadingQuerySnapshot.freeze(scope: .selection, in: project, context: context)
        for (scope, bytes, widened) in [(page, 8_000, true), (page, 1_000, false), (selection, 8_000, false)] {
            var query = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: project)
            let raw = try await query.execute(name: "relations_list", arguments: ["relationID": "record"], maximumBytes: bytes)
            let row = try XCTUnwrap((try object(raw)["items"] as? [[String: Any]])?.first)
            XCTAssertFalse(raw.contains(distant))
            XCTAssertTrue(raw.contains(quote))
            XCTAssertEqual(raw.contains(nearby), widened)
            if widened {
                let sample = try XCTUnwrap(row["sourceContext"] as? [String: String])
                XCTAssertEqual(sample["unitID"], "u1")
                XCTAssertTrue(sample["locator"]?.contains("第 1 页") == true)
                XCTAssertTrue(query.checkQuotedCitations("「\(nearby)」[unit:u1]").issues.isEmpty)
                XCTAssertTrue(query.renderAnswerQuotes("「\(nearby)」[unit:u1]").contains("/unit/u1?quote="))
            } else { XCTAssertNil(row["sourceContext"]) }
        }
    }

    func testRelationPagesCanExcludeAlreadySuppliedIDsWithinFrozenScope() async throws {
        var project = book()
        let proof = Evidence(unitID: "u1", quote: "黃蓋火攻。")
        project.entities[0].evidence = [proof]
        project.entities.append(.init(id: "jun", typeID: "person", name: "曹操", evidence: [proof]))
        let expected = (0..<19).map { "record-\($0)" }
        project.relations = expected.enumerated().map { index, id in
            .init(id: id, fromID: index.isMultiple(of: 2) ? "gai" : "jun", toID: index.isMultiple(of: 2) ? "jun" : "gai",
                  label: "记录\(index)", evidence: [proof])
        }
        project.relations.append(.init(id: "not-shared", fromID: "gai", toID: "jun", label: "后文",
                                       evidence: [.init(unitID: "u2", quote: project.units[1].text)]))
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: project, context: .init(unitID: "u1"))
        let definition = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.chronologyTemplateID))
        let view = ViewDefinition(id: "board", title: "事件", kind: .knowledge, rendererID: "reading.composition", scope: "current", composition: definition)
        let request = try ReadingComponentDirectoryRequest.decode(Data(#"{"viewID":"board"}"#.utf8))
        var directory = try ReadingComponentDeclaration.page(view, request: request)
        try ReadingComponentDeclaration.addScopedRelationBindings(to: &directory, view: view, project: project, snapshot: scope)
        let preview = try XCTUnwrap(directory["scopedRelationBindings"] as? [String: Any])
        let groups = try XCTUnwrap(preview["groups"] as? [[String: Any]])
        let known = groups.flatMap { ($0["links"] as? [[String: String]] ?? []).compactMap { $0["id"] } }
        XCTAssertEqual(known.count, 16)
        XCTAssertEqual(preview["partial"] as? Bool, true)
        XCTAssertEqual(preview["endpointTotals"] as? [String: Int], ["gai": 19, "jun": 19])
        XCTAssertFalse(known.contains("not-shared"))
        var query = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: project)
        var arguments: [String: Any] = ["objectID": "gai", "includeEvidence": false, "excludeIDs": known, "limit": 2]
        let first = try object(try await query.execute(name: "relations_list", arguments: arguments, maximumBytes: 8_000))
        XCTAssertEqual(first["total"] as? Int, 3)
        arguments["offset"] = try XCTUnwrap(first["nextOffset"] as? Int)
        let second = try object(try await query.execute(name: "relations_list", arguments: arguments, maximumBytes: 8_000))
        let rows = (first["items"] as? [[String: Any]] ?? []) + (second["items"] as? [[String: Any]] ?? [])
        let ids = rows.compactMap { ($0["relation"] as? [String: Any])?["id"] as? String }
        XCTAssertEqual(ids.count, 3)
        XCTAssertEqual(Set(ids), Set(expected).subtracting(known))
        XCTAssertTrue(second["nextOffset"] is NSNull)
        XCTAssertTrue(query.answerQuoteReferences.isEmpty)
        let covered = try object(try await query.execute(name: "relations_list",
            arguments: ["objectID": "gai", "includeEvidence": false, "excludeIDs": expected], maximumBytes: 8_000))
        XCTAssertEqual(covered["allMatchedRelationsExcluded"] as? Bool, true)
        XCTAssertEqual(covered["total"] as? Int, 0)
        XCTAssertNil(covered["queryFeedback"])

        query.preparedRelations = try query.json(try XCTUnwrap(directory["scopedRelationBindings"]))
        let omittedID = try XCTUnwrap(known.last)
        let incompleteExclusions = Array(known.dropLast())
        let supplement: [String: Any] = ["objectID": "gai", "excludeIDs": incompleteExclusions]
        let compact = try object(try await query.execute(name: "relations_list", arguments: supplement, maximumBytes: 8_000))
        XCTAssertEqual(compact["reusedPreparedRelations"] as? Int, 1)
        XCTAssertEqual(compact["total"] as? Int, 3)
        XCTAssertTrue(query.answerQuoteReferences.isEmpty)
        let bare = try object(try await query.execute(name: "relations_list", arguments: ["objectID": "gai"], maximumBytes: 8_000))
        XCTAssertEqual(bare["total"] as? Int, 3)
        XCTAssertEqual(bare["reusedPreparedRelations"] as? Int, known.count)
        let reloaded = try object(try await query.execute(name: "relations_list",
            arguments: ["objectID": "gai", "includeKnown": true, "includeEvidence": false], maximumBytes: 16_000))
        XCTAssertEqual(reloaded["total"] as? Int, expected.count)
        XCTAssertNil(reloaded["reusedPreparedRelations"])

        let changedIndex = try XCTUnwrap(project.relations.firstIndex(where: { $0.id == omittedID }))
        let originalLabel = project.relations[changedIndex].label
        project.relations[changedIndex].label = "新核对的关系"
        query.project = project
        let revised = try object(try await query.execute(name: "relations_list", arguments: supplement, maximumBytes: 8_000))
        XCTAssertEqual(revised["total"] as? Int, 4)
        XCTAssertNil(revised["reusedPreparedRelations"])
        XCTAssertTrue(try query.json(revised).contains("新核对的关系"))

        let explicitDetails = supplement.merging(["includeEvidence": true]) { _, replacement in replacement }
        query.project?.relations[changedIndex].label = originalLabel
        let detailWire = try await query.execute(name: "relations_list", arguments: explicitDetails, maximumBytes: 16_000)
        let detail = try object(detailWire)
        XCTAssertEqual(detail["total"] as? Int, 4)
        XCTAssertNil(detail["reusedPreparedRelations"])
        XCTAssertTrue(detailWire.contains(proof.quote))
    }
    func testReceiptOriginsAndLatestDecisionsSurviveRepeatedDiscovery() throws {
        var session = try session()
        try session.recordHostReceipt(#"{"tool":"component_show","status":"needs_confirmation","proposalID":"p1","applied":false}"#, tool: "knowledge_changes_propose")
        try session.recordHostReceipt(#"{"status":"success","proposalID":"p1","applied":true,"operationID":"saved"}"#, tool: "knowledge_changes_propose")
        try session.recordHostReceipt(#"{"status":"needs_confirmation","proposalID":"p2","applied":false}"#, tool: "knowledge_changes_propose")
        try session.recordHostReceipt(#"{"status":"needs_confirmation","proposalID":"p3","applied":false}"#, tool: "knowledge_changes_propose")
        try session.recordHostReceipt(#"{"status":"discarded","proposalID":"p3","applied":false}"#, tool: "knowledge_changes_propose")
        try session.recordHostReceipt(#"{"status":"success","opened":true,"viewID":"map","actualView":{"status":"unsupported"}}"#, tool: "component_show")
        for _ in 0..<20 { try session.recordHostReceipt(#"{"status":"success","message":"目录返回"}"#, tool: "components_list") }
        let summaries = session.closingHostReceiptSummaries()
        XCTAssertEqual(summaries.count, 4)
        XCTAssertEqual(summaries.first?["applied"] as? Bool, true); XCTAssertEqual(summaries.first?["tool"] as? String, "knowledge_changes_propose")
        XCTAssertEqual(summaries[1]["status"] as? String, "needs_confirmation"); XCTAssertEqual(summaries[2]["status"] as? String, "discarded")
        XCTAssertEqual(summaries.last?["opened"] as? Bool, true)
        let final = try object(try XCTUnwrap(session.finalEvidence(maximumBytes: 7000)))
        XCTAssertEqual((final["hostToolReceipts"] as? [[String: Any]])?.count, 4)
        let small = try XCTUnwrap(session.finalEvidence(maximumBytes: 600)); XCTAssertLessThanOrEqual(small.utf8.count, 600)
    }
    func testClosingKeepsEarlierSavedLayoutAfterReopenAndManyViewActions() throws {
        var q = try session()
        let manifest: [String: Any] = ["basis": "saved_view_definition", "partial": false, "parts": [
            ["id": "related", "title": "相关记录", "presentation": "contextual"],
            ["id": "note", "title": "阅读方法", "tabConditional": true]]]
        try q.recordHostReceipt(try q.json(["ok": true, "opened": true, "viewID": "same", "layoutAdjusted": true,
            "definitionUpdated": false, "layoutRevision": "saved-revision", "compositionParts": manifest]), tool: "component_show")
        try q.recordHostReceipt(try q.json(["ok": true, "opened": true, "viewID": "same", "layoutAdjusted": false,
            "compositionParts": manifest]), tool: "component_show")
        for _ in 0..<9 { try q.recordHostReceipt(#"{"ok":true,"status":"success","message":"已选中"}"#, tool: "view_focus") }
        let rows = q.closingHostReceiptSummaries()
        XCTAssertEqual(rows.count, 6)
        let saved = try XCTUnwrap(rows.last?["lastOpenedWorkbench"] as? [String: Any])
        XCTAssertEqual(saved["viewID"] as? String, "same")
        XCTAssertEqual(saved["layoutAdjustedDuringTask"] as? Bool, true)
        XCTAssertEqual(saved["createdDuringTask"] as? Bool, false)
        XCTAssertEqual(saved["definitionUpdatedDuringTask"] as? Bool, false)
        let actual = try XCTUnwrap(saved["compositionParts"] as? [String: Any])
        XCTAssertEqual(try q.json(actual), try q.json(manifest))
        XCTAssertNil(saved["actualView"], "The saved definition must not pretend to be a fresh pixel observation")
        let packed = try XCTUnwrap(q.finalEvidence(maximumBytes: 7000))
        XCTAssertTrue(packed.contains("相关记录") && packed.contains("阅读方法"))
        XCTAssertTrue(packed.contains("layoutAdjustedDuringTask"))
    }
    func testSavedViewHistoryExcludesOtherViewsFailuresAndDiscoveryClaims() throws {
        var q = try session()
        try q.recordHostReceipt(#"{"ok":true,"opened":true,"viewID":"other","layoutAdjusted":true,"created":true}"#, tool: "component_show")
        try q.recordHostReceipt(#"{"ok":true,"opened":true,"viewID":"same","layoutAdjusted":true}"#, tool: "components_list")
        try q.recordHostReceipt(#"{"ok":false,"opened":true,"viewID":"same","layoutAdjusted":true}"#, tool: "component_show")
        try q.recordHostReceipt(#"{"ok":true,"opened":false,"viewID":"same","definitionUpdated":true}"#, tool: "component_show")
        try q.recordHostReceipt(#"{"ok":true,"opened":true,"viewID":"same","layoutAdjusted":false}"#, tool: "component_show")
        let saved = try XCTUnwrap(q.closingHostReceiptSummaries().last?["lastOpenedWorkbench"] as? [String: Any])
        XCTAssertEqual(saved["viewID"] as? String, "same")
        XCTAssertEqual(saved["layoutAdjustedDuringTask"] as? Bool, false)
        XCTAssertEqual(saved["definitionUpdatedDuringTask"] as? Bool, false)
        XCTAssertEqual(saved["createdDuringTask"] as? Bool, false)
    }
    func testSavedDefinitionCannotReplaceNewerPendingOrOtherRendererObservation() throws {
        var q = try session()
        try q.recordHostReceipt(#"{"ok":true,"opened":true,"viewID":"earlier","layoutAdjusted":true,"actualView":{"status":"ready","rendererID":"earlier"}}"#, tool: "component_show")
        try q.recordHostReceipt(#"{"ok":true,"rendererID":"now","status":"pending"}"#, tool: "workspace_context_get")
        let latest = try XCTUnwrap(q.closingHostReceiptSummaries().last)
        let observation = try XCTUnwrap(latest["actualView"] as? [String: Any])
        XCTAssertEqual(observation["status"] as? String, "pending")
        XCTAssertEqual(observation["rendererID"] as? String, "now")
        let saved = try XCTUnwrap(latest["lastOpenedWorkbench"] as? [String: Any])
        XCTAssertEqual(saved["viewID"] as? String, "earlier")
        XCTAssertNil(saved["actualView"])
    }
    func testOversizedSavedDefinitionIsExplicitlyOmittedWithoutLosingTheSave() throws {
        var q = try session()
        try q.recordHostReceipt(try q.json(["ok": true, "opened": true, "viewID": "same", "definitionUpdated": true,
            "compositionParts": ["oversized": String(repeating: "x", count: 5000)]]), tool: "component_show")
        let saved = try XCTUnwrap(q.closingHostReceiptSummaries().last?["lastOpenedWorkbench"] as? [String: Any])
        XCTAssertEqual(saved["definitionUpdatedDuringTask"] as? Bool, true)
        XCTAssertEqual(saved["definitionOmitted"] as? Bool, true)
        XCTAssertNil(saved["compositionParts"])
        let small = try XCTUnwrap(q.finalEvidence(maximumBytes: 600))
        XCTAssertLessThanOrEqual(small.utf8.count, 600)
    }

    func testClosingRetainsTypedSavedCountsWithoutCopyingBodiesOrInventingActions() throws {
        var q=try session()
        try q.recordHostReceipt(try q.json(["status":"success","applied":true,"newlyApplied":true,"proposalID":"anchors-only","actualChanges":[
            "temporalAnchors":["created":2],"unknown":["created":900],"entities":["created":10001],"events":["secretBody":"not retained"]],"idMap":["alias":"long-original-id"],"body":"not copied"]),tool:"knowledge_changes_propose")
        let summary=try XCTUnwrap(q.closingHostReceiptSummaries().first)
        let counts=try XCTUnwrap(summary["actualChanges"] as? [String:[String:Int]])
        XCTAssertEqual(counts,["temporalAnchors":["created":2]])
        XCTAssertNil(counts["relationMetadata"]); XCTAssertEqual(summary["newlyApplied"] as? Bool,true)
        XCTAssertNil(summary["idMap"]); XCTAssertNil(summary["body"])
        let final=try XCTUnwrap(q.finalEvidence(maximumBytes:7000))
        XCTAssertTrue(final.contains("actualChanges")); XCTAssertTrue(final.contains("temporalAnchors")); XCTAssertFalse(final.contains("long-original-id"))
    }
    private func savedTimeSession(count: Int = 1) throws -> ReadingQuerySession {
        var q = try session(), p = try XCTUnwrap(q.project)
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: p.sourceHash, unitID: "u1", quote: p.units[0].text, in: p)
        var temporal = TemporalKnowledgeState(); temporal.anchors = [anchor]
        temporal.relationMetadata = (0..<count).map { index in
            RelationTemporalMetadata(id: "time-\(index)", relationID: "relation-\(index)",
                validity: .init(sourceText: index == 0 ? "" : "黃蓋火攻。", precision: .narrative, narrativeStart: 0), sourceAnchorIDs: [anchor.id])
        }
        p.temporalKnowledge = temporal
        let patches = try temporal.relationMetadata.map { value in
            ControlledRecordPatch(collection: .relationMetadata, id: value.id, before: nil, after: try JSONEncoder().encode(value))
        }
        p.controlledChanges = ControlledChangeState()
        p.controlledChanges!.receipts = [.init(operationID: "saved-time", originBookID: p.id, digest: "digest", grantID: "grant", createdAt: Date(),
            idMap: [:], groups: [.knowledge], patches: patches, documents: [])]
        q.project = p
        try q.recordHostReceipt(try q.json(["status": "success", "applied": true, "operationID": "saved-time",
            "actualChanges": ["relationMetadata": ["created": count]]]), tool: "knowledge_changes_propose")
        return q
    }
    func testClosingShowsActualSavedTimeFieldsWithoutGrantingNewCitations() throws {
        var q = try savedTimeSession(count: 2)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(q.project), sourceIDs = q.sourceExcerpts.map(\.0), refs = q.sourceReferences
        let summary = try XCTUnwrap(q.closingHostReceiptSummaries().first?["savedTimeSources"] as? [String: Any])
        let rows = try XCTUnwrap(summary["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 2); XCTAssertEqual(rows[0]["sourceText"] as? String, "")
        XCTAssertEqual(rows[1]["sourceText"] as? String, "黃蓋火攻。")
        XCTAssertEqual(rows[1]["unitIDs"] as? [String], ["u1"])
        XCTAssertEqual(summary["partial"] as? Bool, false)
        XCTAssertTrue(try XCTUnwrap(q.finalEvidence(maximumBytes: 7000)).contains("savedTimeSources"))
        XCTAssertFalse(q.hasSavedBackgroundWorkbench)
        let committed = try q.json(["status": "success", "applied": true, "operationID": "saved-time"])
        let modelReceipt = try q.modelSavedTimeReceipt(committed, maximumBytes: 4000)
        XCTAssertTrue(modelReceipt.contains("savedTimeSources"), "An ordinary write should expose the actual saved dates too.")
        XCTAssertEqual(try q.modelSavedTimeReceipt(committed, maximumBytes: 160), committed)
        let failed = try q.json(["status": "failed", "applied": true, "operationID": "saved-time"])
        XCTAssertEqual(try q.modelSavedTimeReceipt(failed, maximumBytes: 4000), failed)
        XCTAssertEqual(try encoder.encode(q.project), before); XCTAssertEqual(q.sourceExcerpts.map(\.0), sourceIDs); XCTAssertEqual(q.sourceReferences, refs)
    }
    func testClosingTimeFieldsRejectUncommittedChangedUndoneAndOutsideScopeRows() throws {
        var q = try savedTimeSession()
        XCTAssertNil(q.closingSavedTimeSources(operationID: "not-this-operation"))
        q.project!.temporalKnowledge!.relationMetadata[0].validity.sourceText = "different later value"
        XCTAssertNil(q.closingSavedTimeSources(operationID: "saved-time"))
        q = try savedTimeSession(); q.project!.controlledChanges!.receipts[0].undoneAt = Date()
        XCTAssertNil(q.closingSavedTimeSources(operationID: "saved-time"))
        q = try savedTimeSession(); q.project!.temporalKnowledge!.anchors[0].unitID = "u2"
        q.project!.temporalKnowledge!.anchors[0].quote = "后文未提供。"
        XCTAssertNil(q.closingSavedTimeSources(operationID: "saved-time"))
        q = try savedTimeSession(); q.project!.temporalKnowledge!.anchors[0].sourceHash = "other-edition"
        XCTAssertNil(q.closingSavedTimeSources(operationID: "saved-time"))
        q = try savedTimeSession(); q.project!.controlledChanges!.receipts[0].originBookID = "another-book"
        XCTAssertNil(q.closingSavedTimeSources(operationID: "saved-time"))
    }
    func testClosingTimeFieldSampleIsByteBoundedAndExplicitlyPartial() throws {
        let q = try savedTimeSession(count: 100)
        let summary = try XCTUnwrap(q.closingSavedTimeSources(operationID: "saved-time"))
        XCTAssertEqual(summary["recordCount"] as? Int, 100); XCTAssertEqual(summary["partial"] as? Bool, true)
        let rows = try XCTUnwrap(summary["rows"] as? [[String: Any]])
        XCTAssertGreaterThan(rows.count, 0); XCTAssertLessThan(rows.count, 100)
        XCTAssertLessThanOrEqual(try JSONSerialization.data(withJSONObject: summary).count, 3200)
        XCTAssertFalse(try q.json(summary).contains("sourceAnchorIDs"))
    }
    func testClosingShortensReasonsBeforeDroppingSavedDates() throws {
        var q = try savedTimeSession(count: 0)
        var book = try XCTUnwrap(q.project)
        let anchor = try XCTUnwrap(book.temporalKnowledge?.anchors.first)
        book.events = (1...5).map { .init(id: "event-\($0)", name: "第\($0)条经核对的事件",
            evidence: [.init(unitID: anchor.unitID, quote: anchor.quote)]) }
        let records = book.events.enumerated().map { index, event in
            EventTemporalMetadata(eventID: event.id, extent: nil, sourceAnchorIDs: [anchor.id], inferredDate: .init(
                extent: .init(sourceText: anchor.quote, calendar: "史书记年", start: .init(year: 3, month: index + 1),
                    precision: .month, uncertainty: .approximate, assertion: .inferred,
                    explanation: String(repeating: "这段线索来自两处相连的历史叙述。", count: 14)), sourceAnchorIDs: [anchor.id]))
        }
        book.temporalKnowledge?.eventMetadata = records
        book.controlledChanges?.receipts[0].patches = try records.map {
            .init(collection: .eventMetadata, id: $0.id, before: nil, after: try JSONEncoder().encode($0))
        }
        q.project = book
        let summary = try XCTUnwrap(q.closingSavedTimeSources(operationID: "saved-time"))
        let rows = try XCTUnwrap(summary["rows"] as? [[String: Any]])
        XCTAssertEqual(Set(rows.compactMap { $0["recordID"] as? String }), Set(records.map(\.id)))
        XCTAssertEqual(summary["partial"] as? Bool, false)
        XCTAssertTrue(rows.allSatisfy { $0["dateInferred"] as? Bool == true && $0["datePrecision"] as? String == "month"
            && $0["inferenceReasonPartial"] as? Bool == true && ($0["inferenceReason"] as? String)?.count == 48 })
        XCTAssertLessThanOrEqual(try JSONSerialization.data(withJSONObject: summary).count, 3200)
    }
    func testClosingTimeFieldsRespectTheExactOccurrenceInACroppedSelection() throws {
        var p = try XCTUnwrap(savedTimeSession().project)
        p.units[0].text = "第一处黃蓋火攻。隔开。第二处黃蓋火攻。"
        let first = try ReadingExperienceRuntime.createAnchor(sourceHash: p.sourceHash, unitID: "u1", quote: "黃蓋火攻。",
            prefix: "第一处", suffix: "隔开。第二处黃蓋火攻。", in: p)
        let second = try ReadingExperienceRuntime.createAnchor(sourceHash: p.sourceHash, unitID: "u1", quote: "黃蓋火攻。",
            prefix: "第一处黃蓋火攻。隔开。第二处", suffix: "", in: p)
        let context = ReadingContext(sourceHash: p.sourceHash, unitID: "u1", selectedText: first.quote,
            selectedPrefix: first.prefix, selectedSuffix: first.suffix, page: 1, selectedSourceAnchor: first)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .selection, in: p, context: context)
        XCTAssertTrue(snapshot.admits(Evidence(unitID: "u1", quote: second.quote)), "Equal text alone does not identify the permitted occurrence")
        func session(anchor: SourceAnchor) throws -> ReadingQuerySession {
            var project = p
            project.temporalKnowledge!.anchors = [anchor]
            project.temporalKnowledge!.relationMetadata[0].sourceAnchorIDs = [anchor.id]
            project.controlledChanges!.receipts[0].patches[0].after = try JSONEncoder().encode(project.temporalKnowledge!.relationMetadata[0])
            return ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: project)
        }
        XCTAssertNil(try session(anchor: second).closingSavedTimeSources(operationID: "saved-time"))
        XCTAssertNotNil(try session(anchor: first).closingSavedTimeSources(operationID: "saved-time"))
    }
    func testClosingTimeFieldsKeepEventValuesButDoNotCallReplaysNewSaves() throws {
        var q = try savedTimeSession()
        let event = EventTemporalMetadata(eventID: "event", extent: .init(sourceText: "黃蓋火攻。", precision: .narrative, narrativeStart: 0), sourceAnchorIDs: [try XCTUnwrap(q.project?.temporalKnowledge?.anchors.first?.id)])
        q.project!.temporalKnowledge!.eventMetadata = [event]
        q.project!.controlledChanges!.receipts[0].patches.append(.init(collection: .eventMetadata, id: event.id, before: nil, after: try JSONEncoder().encode(event)))
        let rows = try XCTUnwrap(q.closingSavedTimeSources(operationID: "saved-time")?["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.last?["collection"] as? String, "eventMetadata"); XCTAssertEqual(rows.last?["recordID"] as? String, "event")
        q.hostReceipts = []
        try q.recordHostReceipt(try q.json(["status": "success", "applied": true, "replayed": true, "operationID": "saved-time", "actualChanges": [:]]), tool: "knowledge_changes_propose")
        XCTAssertNil(q.closingHostReceiptSummaries().first?["savedTimeSources"])
        q.hostReceipts = []
        try q.recordHostReceipt(try q.json(["status": "needs_confirmation", "applied": false, "operationID": "saved-time", "actualChanges": [:]]), tool: "knowledge_changes_propose")
        XCTAssertNil(q.closingHostReceiptSummaries().first?["savedTimeSources"])
    }
    func testActualWireMatchesProgressAndKeepsCanonicalKnowledgeUntouched() async throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let book = book(), before = try encoder.encode(book), requests = ToolPresentationRequests(), progress = ToolPresentationProgress()
        let result = try await ReadingAnswerEngine.run(question: "黃蓋是谁？", project: book,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:], context: .init(unitID: "u1", page: 1),
            scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 512_000, remainingRequests: 4, progress: { progress.record($0) }) { messages, _, _, _ in
                let count = try await requests.record(messages)
                if count == 1 {
                    let call = ProviderClient.ToolCall(id: "read", type: "function", function: .init(name: "object_get", arguments: #"{"id":"gai"}"#))
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [call], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 10)
                }
                return .init(message: .init(role: "assistant", content: "原文记载黃蓋火攻。[unit:u1]", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 10)
            }
        let sent = await requests.values
        let messages = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(sent.last)) as? [[String: Any]])
        let wire = try XCTUnwrap(messages.first { $0["tool_call_id"] as? String == "read" }?["content"] as? String)
        let row = try object(wire), nested = try XCTUnwrap(row["object"] as? [String: Any])
        let evidence = try XCTUnwrap((nested["evidence"] as? [[String: Any]])?.first)
        XCTAssertEqual(evidence["sourceRef"] as? String, "u1"); XCTAssertNil(evidence["quote"])
        XCTAssertNotNil(row["previouslySaved"], "派生旧简介保持独立，不把它的片段自动替换成新原文权限")
        XCTAssertEqual(progress.traces().last?.result.text, wire)
        XCTAssertEqual(result.diagnostics.sourceReadIDs, ["u1"]); XCTAssertEqual(try encoder.encode(book), before)
    }
    func testBudgetClosingGetsAppliedDecisionInsteadOfEarlierPendingReceipt() async throws {
        let book = book(), requests = ToolPresentationRequests()
        let proposals = ReadingProposalToolAccess(proposalTools: ["knowledge_changes_propose"], prepare: { _, _ in
            Data(#"{"status":"needs_confirmation","proposalID":"reviewed","applied":false}"#.utf8)
        }, currentProject: { book }, awaitReview: { _ in
            Data(#"{"status":"success","proposalID":"reviewed","applied":true,"message":"已实际保存"}"#.utf8)
        })
        _ = try await ReadingAnswerEngine.run(question: "整理已有资料", project: book,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "u1", page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false,
            documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 2, proposalAccess: proposals,
            preferences: .init(interaction: .functional)) { messages, _, _, _ in
                let count = try await requests.record(messages)
                if count == 1 {
                    let call = ProviderClient.ToolCall(id: "proposal", type: "function", function: .init(name: "knowledge_changes_propose", arguments: #"{"batch":{"knowledge":{}}}"#))
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [call], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 10)
                }
                return .init(message: .init(role: "assistant", content: "已实际保存。[unit:u1]", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 10)
            }
        let sent = await requests.values
        let messages = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(sent.last)) as? [[String: Any]])
        let receipt = try XCTUnwrap(messages.compactMap { $0["content"] as? String }.first { $0.contains("软件回执（非正文）") })
        XCTAssertTrue(receipt.contains("knowledge_changes_propose")); XCTAssertTrue(receipt.contains("\"applied\":true"))
        XCTAssertTrue(receipt.contains("\"status\":\"success\"")); XCTAssertFalse(receipt.contains("needs_confirmation"))
        XCTAssertEqual(sent.count, 2)
    }
    func testClosingKeepsBoundedActualMapCountsScopeAndTimeInsteadOfOnlyOpened() throws {
        var session = try session()
        let observation: [String: Any] = ["status":"success", "rendererID":"map", "sourceScope":"本次第43–50回", "partial":true,
            "items":Array(repeating:["name":String(repeating:"不应复制的大文本",count:1000)],count:100),
            "mapViewports":[["partID":"main","projectedRouteCount":9,"visibleRouteCount":8,"partial":false,
                             "visibleRouteIDs":Array(repeating:"不要保留的大数组",count:1000)]],
            "timeFilterApplied":true,"timeWindows":[["groupID":"main","axis":"narrative","from":1,"to":4,"current":3]]]
        try session.recordHostReceipt(try session.json(["status":"success","opened":true,"viewID":"map","actualView":observation]),tool:"component_show")
        let packed = try XCTUnwrap(session.finalEvidence(maximumBytes:2400)), final = try object(packed)
        let receipts = try XCTUnwrap(final["hostToolReceipts"] as? [[String:Any]])
        let actual = try XCTUnwrap(receipts.last?["actualView"] as? [String:Any])
        XCTAssertEqual(actual["status"] as? String,"success");XCTAssertEqual(actual["sourceScope"] as? String,"本次第43–50回")
        let map = try XCTUnwrap((actual["mapViewports"] as? [[String:Any]])?.first)
        XCTAssertEqual(map["projectedRouteCount"] as? Int,9);XCTAssertEqual(map["visibleRouteCount"] as? Int,8)
        XCTAssertEqual(actual["timeFilterApplied"] as? Bool,true)
        XCTAssertEqual((actual["timeWindows"] as? [[String:Any]])?.first?["current"] as? Int,3)
        XCTAssertNil(actual["items"]);XCTAssertNil(map["visibleRouteIDs"]);XCTAssertLessThanOrEqual(packed.utf8.count,2400)
    }
    func testClosingLatestPendingObservationSupersedesEarlierReadyMap() throws {
        var session = try session()
        try session.recordHostReceipt(#"{"status":"success","opened":true,"viewID":"map","actualView":{"status":"success","mapViewports":[{"projectedRouteCount":9,"visibleRouteCount":8}]}}"#,tool:"component_show")
        try session.recordHostReceipt(#"{"rendererID":"map","observationStatus":"pending","timeFilterApplied":false,"mapViewports":[],"timeWindows":[]}"#,tool:"workspace_context_get")
        let receipts = session.closingHostReceiptSummaries()
        XCTAssertEqual(receipts.count,2);XCTAssertNil(receipts.first?["actualView"])
        let actual = try XCTUnwrap(receipts.last?["actualView"] as? [String:Any])
        XCTAssertEqual(actual["observationStatus"] as? String,"pending")
        XCTAssertEqual(actual["timeFilterApplied"] as? Bool,false)
        XCTAssertEqual((actual["mapViewports"] as? [[String:Any]])?.count,0)
        XCTAssertFalse(try session.json(receipts).contains("visibleRouteCount"))
    }
    func testBudgetClosingModelActuallyReceivesOpenedCanvasReceipt() async throws {
        let book=book(),requests=ToolPresentationRequests()
        let workspace=ReadingWorkspaceSnapshot(bookID:book.id,sourceHash:book.sourceHash,rendererID:"map",
            visibleObjects:.init(rendererID:"map",objectIDs:["gai"]),mapViewports:[.init(partID:"main",latitude:30,longitude:110,
                latitudeDelta:2,longitudeDelta:3,objectIDs:["gai"],visibleRouteIDs:[],projectedRouteIDs:[])],observationStatus:.ready)
        let host=ReadingHostToolAccess(viewActions:["component_show"],performViewAction:{_,_ in
            Data(#"{"ok":true,"status":"success","opened":true,"viewID":"map"}"#.utf8)
        },readWorkspaceAfterOpening:{_ in workspace})
        _ = try await ReadingAnswerEngine.run(question:"打开已有地图并核对实际画面",project:book,
            settings:.init(model:"offline",maxOutputTokens:512,contextWindowTokens:128_000),documents:[:],context:.init(unitID:"u1",page:1),
            scope:.page,history:[],memory:nil,memoryEnabled:false,documentIDs:nil,loader:nil,operationLimit:128_000,remainingRequests:2,
            hostTools:host,preferences:.init(interaction:.functional)) { messages,_,_,_ in
                let count=try await requests.record(messages)
                if count==1 {
                    return .init(message:.init(role:"assistant",content:nil,refusal:nil,tool_calls:[.init(id:"show",type:"function",
                        function:.init(name:"component_show",arguments:#"{"viewID":"map","confirmationOnly":false}"#))],reasoning_content:nil),finishReason:"tool_calls",tokenCost:10)
                }
                return .init(message:.init(role:"assistant",content:"已打开，当前全时段，没有行动路线。",refusal:nil,tool_calls:nil,reasoning_content:nil),finishReason:"stop",tokenCost:10)
            }
        let sent=await requests.values
        let messages=try XCTUnwrap(JSONSerialization.jsonObject(with:try XCTUnwrap(sent.last)) as? [[String:Any]])
        let summary=try XCTUnwrap(messages.compactMap{$0["content"] as? String}.first{$0.contains("软件回执（非正文）")})
        XCTAssertTrue(summary.contains("actualView"));XCTAssertTrue(summary.contains("projectedRouteCount"))
        XCTAssertTrue(summary.contains("visibleRouteCount"));XCTAssertTrue(summary.contains("timeFilterApplied"))
        XCTAssertTrue(summary.contains("\"status\":\"success\""));XCTAssertEqual(sent.count,2)
    }
    func testReadingModeUsesHostObservationWithoutAcquiringOtherSources() async throws {
        let book=book(),requests=ToolPresentationRequests(),observations=ToolPresentationRequests(),progress=ToolPresentationProgress()
        let value=ReadingWorkspaceSnapshot(bookID:book.id,sourceHash:book.sourceHash,rendererID:"map",
            visibleObjects:.init(rendererID:"map",objectIDs:["gai"]),observationStatus:.ready)
        let host=ReadingHostToolAccess(viewActions:["component_show"],performViewAction:{_,_ in
            Data(#"{"ok":true,"status":"success","opened":true,"viewID":"map"}"#.utf8)
        },readWorkspace:{_ = try await observations.record([["kind":"read"]]);return value},
          readWorkspaceAfterOpening:{_ in _ = try await observations.record([["kind":"settle"]]);return value})
        _ = try await ReadingAnswerEngine.run(question:"打开已有地图",project:book,
            settings:.init(model:"offline",maxOutputTokens:512,contextWindowTokens:128_000),documents:[:],context:.init(unitID:"u1",page:1),
            scope:.page,history:[],memory:nil,memoryEnabled:false,documentIDs:nil,loader:nil,operationLimit:128_000,remainingRequests:2,
            hostTools:host,progress:{progress.record($0)},preferences:.init(interaction:.reading)) { messages,_,_,_ in
                let count=try await requests.record(messages)
                if count==1 {
                    return .init(message:.init(role:"assistant",content:nil,refusal:nil,tool_calls:[.init(id:"show",type:"function",
                        function:.init(name:"component_show",arguments:#"{"viewID":"map","confirmationOnly":false}"#))],reasoning_content:nil),finishReason:"tool_calls",tokenCost:10)
                }
                return .init(message:.init(role:"assistant",content:"已打开地图。",refusal:nil,tool_calls:nil,reasoning_content:nil),finishReason:"stop",tokenCost:10)
            }
        let seen=await observations.values
        XCTAssertFalse(seen.isEmpty)
        let sent=await requests.values
        let raw=try XCTUnwrap(progress.traces().last?.result.text)
        XCTAssertEqual((try object(raw)["actualView"] as? [String:Any])?["status"] as? String,"success")
        XCTAssertFalse(String(decoding:try XCTUnwrap(sent.last),as:UTF8.self).contains("后文未提供。"))
    }
}
