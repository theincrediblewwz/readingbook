import Foundation
import XCTest
@testable import ReadingCore

final class ReadingSourcePresentationTests: XCTestCase {
    private func book(_ text: String = "甲行\n乙行。") -> BookProject {
        BookProject(id: "clean-source", title: "原书", originalName: "book.txt", sourceHash: "unchanged", units: [
            .init(id: "unit-000001", order: 605, chapter: "第一章", page: 104, text: text),
            .init(id: "unit-000002", order: 701, chapter: "后文", page: 105, text: "后文秘密")])
    }
    private func pageSession(_ value: BookProject, selection: String? = nil) throws -> ReadingQuerySession {
        let snapshot = try ReadingQuerySnapshot.freeze(scope: selection == nil ? .page : .selection, in: value,
            context: .init(unitID: value.units[0].id, selectedText: selection, page: 104))
        return ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value)
    }
    private func object(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
    private func reference(_ id: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["batch": ["knowledge": ["anchors": [["clientID": "anchor-one", "sourceRef": id]]]]])
    }
    func testPlainPresentationPreservesOriginalLineBreaksCodeQuotesAndLiteralEscapes() throws {
        let text = "甲行\n乙行。\n```swift\nlet s = \"\\n\"\n```\n$\\alpha+1$ 与 \"原引号\"。"
        let value = book(text); var session = try pageSession(value)
        let canonical = try XCTUnwrap(session.initialSource(maximumBytes: 4000)), clean = try session.modelSourceText(canonical)
        XCTAssertTrue(clean.contains(text), "不能用全局替换去改书中原有代码、公式或转义序列")
        XCTAssertTrue(clean.hasPrefix("【原文 [unit:unit-000001]｜本范围完整】\n"))
        XCTAssertFalse(clean.contains("actualReadFragments")); XCTAssertFalse(clean.contains("fragmentTruncated"))
        XCTAssertFalse(clean.contains("\"hash\"")); XCTAssertFalse(clean.contains("后文秘密"))
        XCTAssertLessThan(clean.utf8.count, canonical.utf8.count)
        XCTAssertEqual(value.units[0].text, text)
    }
    func testShortReferenceResolvesOnlyExactSelectionAndKeepsLegacyReference() throws {
        let value = book("前面的原文，选中的原句，后面的原文。"), selected = "选中的原句"
        var session = try pageSession(value, selection: selected)
        let payload = try XCTUnwrap(session.initialSource(maximumBytes: 3000)), clean = try session.modelSourceText(payload)
        XCTAssertTrue(clean.contains(selected)); XCTAssertFalse(clean.contains("前面的原文")); XCTAssertFalse(clean.contains("后面的原文"))
        let proof = Evidence(unitID: "unit-000001", quote: selected)
        let mark = try XCTUnwrap(session.answerQuoteMarker(for: proof))
        XCTAssertTrue(clean.contains(mark))
        XCTAssertEqual(try ReadingAnswerEngine.citations(mark, session: session), [proof])
        let resolved = try object(String(decoding: session.resolveSourceReferences(in: reference("unit-000001")), as: UTF8.self))
        let group = try XCTUnwrap((resolved["batch"] as? [String: Any])?["knowledge"] as? [String: Any])
        let row = try XCTUnwrap((group["anchors"] as? [[String: String]])?.first)
        XCTAssertEqual(row["unitID"], "unit-000001"); XCTAssertEqual(row["quote"], selected)
        let stable = try session.sourceReferenceID(unitID: "unit-000001", text: selected)
        XCTAssertEqual(try session.resolveSourceReferences(in: reference(stable)), try session.resolveSourceReferences(in: reference("unit-000001")))
        XCTAssertThrowsError(try session.resolveSourceReferences(in: reference("unit-000002")))
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("[unit:unit-000002]", session: session))
    }

    func testClosingRepackLabelsShortQuotesAndRestoresWholeUnitsInOriginalOrder() throws {
        let original = String(repeating: "a", count: BookImporter.maximumSegmentCharacters - 4) + " lea" + "ving the grove.\nNo missing words."
        let units = try BookImporter.splitText(original, chapter: "Walk")
        let project = BookProject(title: "Walk", originalName: "walk.txt", sourceHash: "legacy-text", units: units)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: project)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: project)
        _ = try session.initialSource(maximumBytes: 9_000, preloadWholeScope: true)
        let quote = Evidence(unitID: units[1].id, quote: "No missing words.")
        try session.retainAnswerQuote(quote)
        let packed = try XCTUnwrap(session.finalEvidence(maximumBytes: 8_000, preferredQuotes: [quote]))
        let wire = try session.modelSourceText(packed)
        let first = try XCTUnwrap(wire.range(of: "【原文 [unit:\(units[0].id)]｜本范围完整】"))
        let second = try XCTUnwrap(wire.range(of: "【原文 [unit:\(units[1].id)]｜本范围完整】"))
        let excerpt = try XCTUnwrap(wire.range(of: "【原文 [unit:\(units[1].id)]｜节选】"))
        XCTAssertTrue(first.lowerBound < second.lowerBound && second.lowerBound < excerpt.lowerBound)
        XCTAssertTrue(wire.contains("同一原文行的软件分段，原样直接相接"))
        XCTAssertTrue(wire.contains(units[0].text) && wire.contains(units[1].text)); XCTAssertEqual(units.map(\.text).joined(), original)
        XCTAssertLessThanOrEqual(wire.utf8.count, packed.utf8.count)
        session.sourceExcerpts = [(quote.unitID, quote.quote)]
        let small = try session.modelSourceText(try XCTUnwrap(session.finalEvidence(maximumBytes: 1_500)))
        XCTAssertTrue(small.contains("节选")); XCTAssertFalse(small.contains("本范围完整") || small.contains("原样直接相接"))
    }

    func testContinuityRequiresAdjacentSourceAndBothRealEdges() throws {
        let original = String(repeating: "x", count: BookImporter.maximumSegmentCharacters - 5) + " wind" + "ward."
        var units = try BookImporter.splitText(original, chapter: "Walk")
        let a = Evidence(unitID: units[0].id, quote: units[0].text)
        let b = Evidence(unitID: units[1].id, quote: units[1].text)
        XCTAssertEqual(ReadingSourceContinuity.between(a, in: units[0], and: b, in: units[1], format: "txt"), .sameLine)
        XCTAssertNil(ReadingSourceContinuity.between(a, in: units[0], and: b, in: units[1], format: "epub"))
        let clippedFromStart = Evidence(unitID: b.unitID, quote: "ard.")
        XCTAssertNil(ReadingSourceContinuity.between(a, in: units[0], and: clippedFromStart, in: units[1], format: "txt"))
        units[0].page = 51; units[1].page = 52
        XCTAssertEqual(ReadingSourceContinuity.between(a, in: units[0], and: b, in: units[1], format: "pdf"), .nextPDFPage)
        units[1].page = 53
        XCTAssertNil(ReadingSourceContinuity.between(a, in: units[0], and: b, in: units[1], format: "pdf"))
        units[1].page = 52; units[1].order += 1
        XCTAssertNil(ReadingSourceContinuity.between(a, in: units[0], and: b, in: units[1], format: "pdf"))
    }
    func testManualQuotationAndItsExactMarkerRenderOnePassageAndKeepMarkdown() throws {
        let first = "The gauge read 2*3.", other = "The clock stood still."
        let value = book(first + "\n" + other)
        var session = try pageSession(value)
        _ = try session.initialSource(maximumBytes: 3_000)
        let evidence = Evidence(unitID: value.units[0].id, quote: first)
        try session.retainAnswerQuote(evidence)
        let mark = try XCTUnwrap(session.answerQuoteMarker(for: evidence))
        let raw = "- **“The gauge read 2\\*3.”**" + mark + " [unit:" + evidence.unitID + "]"
        let rendered = session.renderAnswerQuotes(raw)
        XCTAssertTrue(rendered.hasPrefix("- **“The gauge read 2\\*3.”** ["))
        XCTAssertEqual(rendered.components(separatedBy: "The gauge read").count, 2)
        XCTAssertEqual(rendered.components(separatedBy: "readingbook://book/").count, 2)
        XCTAssertFalse(rendered.contains("[unit:"))
        XCTAssertEqual(try ReadingAnswerEngine.citations(raw, session: session), [evidence])

        let block = "> The gauge read 2*3. \(mark) [unit:\(evidence.unitID)]"
        XCTAssertEqual(try ReadingAnswerEngine.citations(block, session: session), [evidence])
        XCTAssertTrue(session.renderAnswerQuotes(block).hasPrefix("> The gauge read 2*3. ["))
        XCTAssertEqual(session.renderAnswerQuotes(block).components(separatedBy: "The gauge read").count, 2)
        XCTAssertEqual(try ReadingAnswerEngine.citations("> \(mark) [unit:\(evidence.unitID)]", session: session), [evidence])
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("> Different printed words. \(mark) [unit:\(evidence.unitID)]", session: session))

        let different = session.renderAnswerQuotes("“\(other)” " + mark)
        XCTAssertTrue(different.contains(other)); XCTAssertTrue(different.contains("「The gauge read 2\\*3\\.」"))
        let repeated = session.renderAnswerQuotes("第一次 " + mark + "\n\n再次核对 " + mark)
        XCTAssertEqual(repeated.components(separatedBy: "The gauge read").count, 2)
        XCTAssertEqual(repeated.components(separatedBy: "readingbook://book/").count, 3)
        let explicit = session.renderAnswerQuotes("“The gauge read 2\\*3.” [unit:\(evidence.unitID)]\n\n同一句 " + mark)
        XCTAssertEqual(explicit.components(separatedBy: "The gauge read").count, 2)
        XCTAssertEqual(explicit.components(separatedBy: "readingbook://book/").count, 3)
        let code = "`“\(first)” \(mark)`\n\n```txt\n\(mark)\n```"
        XCTAssertEqual(session.renderAnswerQuotes(code), code)
    }
    func testDuplicateTextKeepsTwoExactIdentitiesInsteadOfReverseSearchingFirstMatch() throws {
        var value = book("相同的一句话。"); value.units[1].text = value.units[0].text
        var context = ReadingContext(unitID: "unit-000001", page: 104); context.queryRange = .init(pageStart: 104, pageEnd: 105)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .range, in: value, context: context)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value)
        let clean = try session.modelSourceText(try XCTUnwrap(session.initialSource(maximumBytes: 4000)))
        XCTAssertTrue(clean.contains("[unit:unit-000001]")); XCTAssertTrue(clean.contains("[unit:unit-000002]"))
        XCTAssertEqual(session.sourceReferences["unit-000001"]?.unitID, "unit-000001")
        XCTAssertEqual(session.sourceReferences["unit-000002"]?.unitID, "unit-000002")
        XCTAssertEqual(try ReadingAnswerEngine.citations("[unit:unit-000002]", session: session).first?.unitID, "unit-000002")
    }

    func testTextLocatorsUseTheLiteralLineOrTheHonestUnitRange() throws {
        let name = "A long chapter about the original field notes"
        let unit = SourceUnit(id: "field", order: 2, chapter: name, lineStart: 30, lineEnd: 35,
            text: "Beginning\nRepeated\nHeading\u{2028}with a separator\nObserved the pass.\nMarked the ridge.\nRepeated")
        let book = BookProject(id: "field-notes", title: name, originalName: "survey.md", sourceHash: "field-notes-hash", units: [unit])
        let proof = Evidence(unitID: unit.id, quote: "Observed the pass.\nMarked the ridge.")
        let located = ReadingEvidenceDestination.quotation(proof).locators(in: unit)
        XCTAssertEqual(located.compact, "第 33–34 行")
        XCTAssertEqual(located.full, name + " · 第 33–34 行")
        let repeated = Evidence(unitID: unit.id, quote: "Repeated")
        XCTAssertEqual(ReadingEvidenceDestination.quotation(repeated).locators(in: unit).compact, "第 30–35 行")
        let marked = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: unit.id,
            quote: repeated.quote, prefix: "Marked the ridge.\n", in: book)
        XCTAssertEqual(ReadingEvidenceDestination.anchor(marked).locators(in: unit).compact, "第 35 行")
        var shifted = marked
        shifted.utf16Location = 0
        XCTAssertEqual(ReadingEvidenceDestination.anchor(shifted).locators(in: unit).compact, "第 30–35 行")
        var pdf = unit; pdf.page = 14
        XCTAssertEqual(ReadingEvidenceDestination.quotation(proof).locators(in: pdf).compact, "第 14 页")
        XCTAssertEqual(ReadingEvidenceDestination.quotation(proof).locators(in: pdf).full, "第 14 页 · 行 33–34")
        XCTAssertEqual(ReadingEvidenceDestination.quotation(.init(unitID: unit.id, quote: "Beginning")).locators(in: pdf).full,
            "第 14 页 · 行 30")
        XCTAssertEqual(ReadingEvidenceDestination.quotation(repeated).locators(in: pdf).full, "第 14 页 · 行 30–35")
        XCTAssertEqual(ReadingEvidenceDestination.anchor(marked).locators(in: pdf).full, "第 14 页 · 行 35")

        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        session.sourceExcerpts = [(unit.id, unit.text)]
        try session.retainAnswerQuote(proof)
        let mark = try XCTUnwrap(session.answerQuoteMarker(for: proof))
        let answer = session.renderAnswerQuotes(mark + " [unit:field]")
        XCTAssertTrue(answer.contains("[第 33–34 行](readingbook://"))
        XCTAssertFalse(answer.contains(name))
        XCTAssertEqual(try ReadingAnswerEngine.citations("\"Observed the pass.\"（第 33 行）[unit:field]", session: session).first?.unitID, unit.id)
    }

    func testMultipleExactDestinationsRetainTheirChapterOrOccurrenceContext() throws {
        let quote = "The report arrived."
        let a = SourceUnit(id: "a", order: 1, chapter: "Arrival", lineStart: 5, lineEnd: 6, text: "By boat: \(quote)\nBy post: \(quote)")
        let b = SourceUnit(id: "b", order: 2, chapter: "Appendix", lineStart: 5, lineEnd: 5, text: quote)
        let book = BookProject(id: "sources", title: "Field notes", originalName: "field.md", sourceHash: "source-version", units: [a, b])
        let boat = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: a.id, quote: quote, prefix: "By boat: ", in: book)
        let post = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: a.id, quote: quote, prefix: "By post: ", in: book)
        let extra = Evidence(unitID: b.id, quote: quote)
        let links = ReadingEvidenceDestination.ordered(evidence: [.init(unitID: a.id, quote: quote), extra],
            anchors: [post, boat, post], unitOrder: [a.id: a.order, b.id: b.order])
        XCTAssertEqual(links, [.anchor(boat), .anchor(post), .quotation(extra)])
        XCTAssertEqual(links[0].locators(in: a).full, "Arrival · 第 5 行")
        XCTAssertEqual(links[1].locators(in: a).full, "Arrival · 第 6 行")
        XCTAssertEqual(links[2].locators(in: b).full, "Appendix · 第 5 行")
    }

    func testEvidenceCanShareExactAnchorsDeclaredInTheSameKnowledgeBatch() throws {
        var session = try pageSession(book())
        _ = try session.initialSource(maximumBytes: 3_000)
        let body: [String: Any] = ["anchors": [
            ["clientID": "line", "unitID": "unit-000001", "quote": "乙行。"],
            ["clientID": "page", "sourceRef": "unit-000001"]
        ], "events": [["evidence": [["sourceRef": "line"], ["sourceRef": "page"]]]]]
        let wire = try JSONSerialization.data(withJSONObject: ["batch": ["knowledge": body]])
        let result = try object(String(decoding: session.resolveSourceReferences(in: wire), as: UTF8.self))
        let batch = try XCTUnwrap(result["batch"] as? [String: Any])
        let knowledge = try XCTUnwrap(batch["knowledge"] as? [String: Any])
        let events = try XCTUnwrap(knowledge["events"] as? [[String: Any]])
        XCTAssertEqual(events.first?["evidence"] as? [[String: String]], [
            ["unitID": "unit-000001", "quote": "乙行。"], ["unitID": "unit-000001", "quote": "甲行\n乙行。"]
        ])
        XCTAssertNil(session.sourceReferences["line"])
    }

    func testPDFProposalRestoresOnlyAUniquelyAnchoredLayoutBreakFromSuppliedText() throws {
        let unit = "unit-000001"
        let exact = "選定建\n興五年春三月丙寅日。"
        let folded = "選定建興五年春三月丙寅日。"
        var value = book("序言。\n" + exact + "\n後文。")
        value.originalName = "book.PDF"
        let body: [String: Any] = [
            "anchors": [["clientID": "date", "unitID": unit, "quote": folded]],
            "events": [["evidence": [["sourceRef": "date"], ["unitID": unit, "quote": folded]]]]
        ]
        let wire = try JSONSerialization.data(withJSONObject: ["batch": ["knowledge": body]])
        var session = try pageSession(value)
        XCTAssertThrowsError(try session.resolveProposalSourceReferences(in: wire, restoringPDFQuotes: true))
        _ = try session.initialSource(maximumBytes: 3000)
        XCTAssertThrowsError(try session.resolveSourceReferences(in: wire))
        let resolved = try session.resolveProposalSourceReferences(in: wire, restoringPDFQuotes: true)
        XCTAssertEqual(resolved.restored, 2)
        let content = try object(String(decoding: resolved.data, as: UTF8.self))
        let knowledge = try XCTUnwrap((content["batch"] as? [String: Any])?["knowledge"] as? [String: Any])
        XCTAssertEqual((knowledge["anchors"] as? [[String: String]])?.first?["quote"], exact)
        let events = try XCTUnwrap(knowledge["events"] as? [[String: Any]])
        XCTAssertEqual((events.first?["evidence"] as? [[String: String]])?.compactMap { $0["quote"] }, [exact, exact])

        var unsupplied = try pageSession(value, selection: "後文。")
        _ = try unsupplied.initialSource(maximumBytes: 3000)
        XCTAssertThrowsError(try unsupplied.resolveProposalSourceReferences(in: wire, restoringPDFQuotes: true))
        value.units[0].text += "\n" + exact
        var ambiguous = try pageSession(value)
        _ = try ambiguous.initialSource(maximumBytes: 3000)
        XCTAssertThrowsError(try ambiguous.resolveProposalSourceReferences(in: wire, restoringPDFQuotes: true))
        let altered = try JSONSerialization.data(withJSONObject: ["anchors": [["unitID": unit, "quote": folded.replacingOccurrences(of: "丙寅", with: "丁卯")]]])
        XCTAssertEqual(try session.resolveProposalSourceReferences(in: altered, restoringPDFQuotes: true).restored, 0)
    }

    func testPDFRelationRestoresEditorialQuotePairsWhileKeepingInnerDialogueAndPageIdentity() throws {
        let first = "沿山勢北\n行，溪口可以停舟。"
        let second = "領路人說：「\n再走一段就到村子。」"
        let wrapped = ["「沿山勢北行，溪口可以停舟。」", "「領路人說：「再走一段就到村子。」」"]
        var value = book("清晨記載。" + first)
        value.originalName = "route.pdf"
        value.units[1].text = second + "其他記載。"
        func resolve(_ book: BookProject, excerpts: [(String, String)], requested: [String]? = nil) throws -> (Int, [String]) {
            let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book, context: nil)
            var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
            session.sourceExcerpts = excerpts
            let proofs = zip(book.units, requested ?? wrapped).map { ["unitID": $0.0.id, "quote": $0.1] }
            let draft = try JSONSerialization.data(withJSONObject: ["relations": [["evidence": proofs]]])
            let restored = try session.resolveProposalSourceReferences(in: draft, restoringPDFQuotes: true)
            let rows = try XCTUnwrap(try object(String(decoding: restored.data, as: UTF8.self))["relations"] as? [[String: Any]])
            let evidence = try XCTUnwrap(rows.first?["evidence"] as? [[String: String]])
            XCTAssertEqual(evidence.compactMap { $0["unitID"] }, book.units.map(\.id))
            return (restored.restored, evidence.compactMap { $0["quote"] })
        }
        let all = value.units.map { ($0.id, $0.text) }
        let repaired = try resolve(value, excerpts: all)
        XCTAssertEqual(repaired.0, 2)
        XCTAssertEqual(repaired.1, [first, second])
        let unsupplied = try resolve(value, excerpts: Array(all.prefix(1)))
        XCTAssertEqual(unsupplied.1, [first, wrapped[1]])
        let changed = "「沿山勢南行，溪口可以停舟。」"
        XCTAssertEqual(try resolve(value, excerpts: all, requested: [changed, wrapped[1]]).1, [changed, second])
        value.units[0].text += "\n" + first
        let repeated = try resolve(value, excerpts: value.units.map { ($0.id, $0.text) })
        XCTAssertEqual(repeated.1, [wrapped[0], second])
        value.originalName = "route.txt"
        XCTAssertEqual(try resolve(value, excerpts: all).1, wrapped)
    }

    func testInvalidSharedAnchorReportsItsDeclarationOnceWithoutExpandingScope() throws {
        var session = try pageSession(book())
        _ = try session.initialSource(maximumBytes: 3_000)
        for anchor in [["clientID": "line", "unitID": "unit-000002", "quote": "后文秘密"],
                       ["clientID": "line", "unitID": "unit-000001", "quote": "改写"],
                       ["clientID": "line", "sourceRef": "other-anchor"]] {
            let body: [String: Any] = ["anchors": [anchor, ["clientID": "other-anchor", "sourceRef": "unit-000001"]],
                "events": [["evidence": [["sourceRef": "line"], ["sourceRef": "line"]]]]]
            let wire = try JSONSerialization.data(withJSONObject: ["batch": ["knowledge": body]])
            do {
                _ = try session.resolveSourceReferences(in: wire)
                XCTFail("An unverified declaration may not become book evidence.")
            } catch let error as ReadingSourceReferenceError {
                let issues = error.issueValues.filter { $0.sourceRef == "line" }
                XCTAssertEqual(issues.count, 1)
                XCTAssertEqual(issues.first?.path, "$.batch.knowledge.anchors[0]")
                XCTAssertFalse(issues.first?.sourceRefIsValid ?? true)
                XCTAssertGreaterThanOrEqual(error.affectedCount, 2)
            }
        }
        let duplicate: [String: Any] = ["anchors": [["clientID": "line", "sourceRef": "unit-000001"], ["clientID": "line", "sourceRef": "unit-000001"]],
            "events": [["evidence": [["sourceRef": "line"]]]]]
        let wire = try JSONSerialization.data(withJSONObject: ["batch": ["knowledge": duplicate]])
        XCTAssertThrowsError(try session.resolveSourceReferences(in: wire))
    }
    func testTruncatedLongPageDoesNotGainTheUnsentTailOrLoseItsBudget() throws {
        let value = book("开头" + String(repeating: "甲👨‍👩‍👧‍👦乙\n", count: 1200) + "未提供的末尾秘密")
        for cap in [700, 1600, 3000] {
            var session = try pageSession(value)
            let payload = try XCTUnwrap(session.initialSource(maximumBytes: cap)), clean = try session.modelSourceText(payload)
            XCTAssertLessThanOrEqual(clean.utf8.count, payload.utf8.count); XCTAssertLessThanOrEqual(clean.utf8.count, cap)
            XCTAssertTrue(clean.contains("｜节选】")); XCTAssertFalse(clean.contains("未提供的末尾秘密"))
            let retained = try XCTUnwrap(session.sourceExcerpts.first?.1)
            XCTAssertTrue(value.units[0].text.hasPrefix(retained)); XCTAssertTrue(clean.contains(retained))
            XCTAssertEqual(session.sourceReferences["unit-000001"]?.quote, retained)
        }
    }
    func testTooLargeRangeDoesNotRegisterIdentityOrPretendItsSubsetIsComplete() throws {
        let value = book(String(repeating: "长段正文", count: 1000))
        var context = ReadingContext(unitID: "unit-000001", page: 104); context.queryRange = .init(pageStart: 104, pageEnd: 105)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .range, in: value, context: context)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value)
        XCTAssertNil(try session.initialSource(maximumBytes: 1000))
        XCTAssertTrue(session.sourceExcerpts.isEmpty); XCTAssertTrue(session.sourceReferences.isEmpty)
    }
    func testExistingReferenceCannotBeReboundToDifferentFragment() throws {
        let value = book(); var session = try pageSession(value)
        let previous = Evidence(unitID: "unit-000002", quote: "另一个已读片段")
        session.sourceReferences["unit-000001"] = previous
        let payload = try XCTUnwrap(session.initialSource(maximumBytes: 3000)), clean = try session.modelSourceText(payload)
        XCTAssertEqual(session.sourceReferences["unit-000001"], previous)
        XCTAssertTrue(clean.contains("整理引用编号：source-"), "遇到歧义显式提供真正的已发编号，不覆盖旧引用")
        XCTAssertTrue(clean.contains(value.units[0].text))
    }
    func testLocationLookupDoesNotReadTextOrGrantCitationsAndUsesActualOrder() async throws {
        let value = book(); var session = try pageSession(value)
        let response = try object(try await session.execute(name: "source_locate", arguments: ["ids": ["unit-000001"]], maximumBytes: 1600))
        let row = try XCTUnwrap((response["locations"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["id"] as? String, "unit-000001"); XCTAssertEqual(row["order"] as? Int, 605)
        XCTAssertTrue((row["locator"] as? String)?.contains("104") == true)
        XCTAssertEqual(response["bodyProvided"] as? Bool, false)
        XCTAssertNil(row["text"]); XCTAssertNil(row["hash"]); XCTAssertNil(row["sourceRef"])
        XCTAssertTrue(session.sourceExcerpts.isEmpty); XCTAssertTrue(session.sourceReferences.isEmpty)
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("[unit:unit-000001]", session: session))
        do { _ = try await session.execute(name: "source_locate", arguments: ["ids": ["unit-000002"]], maximumBytes: 1600); XCTFail("不能查范围外原文") } catch {}
        XCTAssertTrue(session.sourceExcerpts.isEmpty)
    }
    func testLocationLookupRejectsBadListsAndKeepsAllGrantedSchemas() async throws {
        var session = try pageSession(book())
        for args: [String: Any] in [["ids": []], ["ids": ["unit-000001", "unit-000001"]], ["ids": [1]], ["ids": ["unit-000001"], "approve": true]] {
            do { _ = try await session.execute(name: "source_locate", arguments: args, maximumBytes: 1600); XCTFail("无效定位参数通过") } catch {}
        }
        XCTAssertTrue(ReadingQueryToolCatalog.readNames.contains("source_locate"))
        XCTAssertTrue(ReadingAnswerPreferences.readingToolNames.contains("source_locate"))
        XCTAssertTrue(ReadingQuerySession.tools.contains { ($0["function"] as? [String: Any])?["name"] as? String == "source_locate" })
    }
    func testClosingPresentationSeparatesBookNotesMessagesAndActualReceipts() throws {
        var session = try pageSession(book())
        session.sourceExcerpts = [("unit-000001", "甲行\n乙行。")]
        session.documentExcerpts = [("note", "我的笔记\n第二行")]
        session.conversationExcerpts = [("old-answer", "旧回答\n不是原书")]
        session.hostReceipts = [#"{"status":"success","applied":true,"message":"只保存了出处"}"#]
        let canonical = try XCTUnwrap(session.finalEvidence(maximumBytes: 2000)), clean = try session.modelSourceText(canonical)
        XCTAssertTrue(clean.contains("【原文 [unit:unit-000001]")); XCTAssertTrue(clean.contains("【已分享笔记 [doc:note]")); XCTAssertTrue(clean.contains("【旧问答 [message:old-answer]"))
        XCTAssertTrue(clean.contains("软件回执（非正文）")); XCTAssertTrue(clean.contains("只保存了出处"))
        XCTAssertTrue(clean.contains("我的笔记\n第二行")); XCTAssertLessThanOrEqual(clean.utf8.count, canonical.utf8.count)
        XCTAssertThrowsError(try session.modelSourceText("{}"))
    }
}
