import Foundation
import XCTest
@testable import ReadingCore

final class ReadingCitationRepairTests: XCTestCase {
    func testReaderTextOnlyRephrasesVerifiedDocumentOpeningsAndLeavesLiteralsIntact() {
        let quote = "It was sent at six o’clock"
        let opening = "She opened the dispatch and began reading. " + quote + ", and was as follows:⁠—\n\n“Proceed to the station.”"
        let ending = "After the final paragraph came a short note. “" + quote + ".”"
        let draft = """
        记在文末的说明——"\(quote)"（六点发出） [unit:start]
        通知 at the end of the document: “\(quote)” [unit:start]
        不是文末的说明——"\(quote)" [unit:start]
        这份记录的末尾暂缺。[unit:start]
        原文 timeSummary：按 source-order。字段示例 `timeSummary`，引文“source-order”。
        > timeSummary，逐字原文。
        """
        let result = ReadingQuotedCitation.readerText(draft, excerpts: [("start", opening)], allowsPDFWordWrap: false)
        XCTAssertTrue(result.contains("引出正文前的交代——\"\(quote)\"（六点发出） [unit:start]"))
        XCTAssertTrue(result.contains("where the quoted text is introduced: “\(quote)” [unit:start]"))
        XCTAssertTrue(result.contains("不是文末的说明——"))
        XCTAssertTrue(result.contains("这份记录的末尾暂缺。"))
        XCTAssertTrue(result.contains("原文 时间说明：按 原文先后。字段示例 `timeSummary`，引文“source-order”。"))
        XCTAssertTrue(result.contains("> timeSummary，逐字原文。"))
        let trueEnding = "文末的说明——\"\(quote)\" [unit:end]"
        XCTAssertEqual(ReadingQuotedCitation.readerText(trueEnding, excerpts: [("start", opening), ("end", ending)], allowsPDFWordWrap: false), trueEnding)
    }

    func testOrdinaryAnswerLinksTwoVerbatimQuotesOnTheSameUnitAndLeavesParaphraseAtUnit() throws {
        let phrases = [
            "The elevation was measured first from the ridge and again from the opposite side of the stream, because the first marker had moved during the storm; both readings were kept with the original sketch so that the difference could be checked when the survey was repeated.",
            "The final estimate includes cloud cover."
        ]
        XCTAssertGreaterThan(phrases[0].count, 240)
        let unit = SourceUnit(id: "body-page", order: 1, chapter: "Findings", page: 8,
            text: phrases.joined(separator: "\n"))
        let book = BookProject(id: "report", title: "Field Report", originalName: "report.txt", sourceHash: "findings", units: [unit])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: .init(unitID: unit.id, page: 8))
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        _ = try session.initialSource(maximumBytes: 8_000)
        let draft = "“\(phrases[0])” [unit:body-page]\n“\(phrases[1])” [unit:body-page]\n此外还有一段讨论。[unit:body-page]"
        XCTAssertEqual(Set(try ReadingAnswerEngine.citations(draft, session: session).map(\.quote)), Set(phrases))
        let answer = session.renderAnswerQuotes(draft)
        let destinations = answer.split(separator: "\n").prefix(2).compactMap { row -> URLComponents? in
            guard let start = row.range(of: "(readingbook://"), let end = row.lastIndex(of: ")") else { return nil }
            return URLComponents(string: String(row[row.index(after: start.lowerBound)..<end]))
        }
        XCTAssertEqual(destinations.count, 2)
        XCTAssertEqual(destinations.compactMap { $0.queryItems?.first?.value }, phrases)
        XCTAssertTrue(answer.hasSuffix("此外还有一段讨论。[unit:body-page]"))
        let proof = Evidence(unitID: unit.id, quote: phrases[1])
        let mark = try XCTUnwrap(session.answerQuoteMarker(for: proof))
        try session.retainAnswerQuote(proof)
        XCTAssertFalse(session.renderAnswerQuotes(mark + " [unit:body-page]").contains("[unit:body-page]"))
        XCTAssertTrue(session.renderAnswerQuotes(mark + "\n[unit:body-page]").hasSuffix("\n[unit:body-page]"))
    }

    func testLiteralMistakenForQuoteIDUsesExplicitUnitAndOrdinaryVerification() throws {
        let canonical = "水退潮急，舟行稍偏，遂\n觸礁而止。"
        let displayed = canonical.replacingOccurrences(of: "\n", with: "")
        let unit = SourceUnit(id: "journal", order: 0, chapter: "航行", page: 12, text: "初仍順流。\n" + canonical)
        let other = SourceUnit(id: "other", order: 1, chapter: "航行", page: 13, text: "船員重新量了水深。")
        let book = BookProject(id: "voyage", title: "航行记录", originalName: "voyage.pdf", sourceHash: "voyage", units: [unit, other])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        session.sourceExcerpts = book.units.map { ($0.id, $0.text) }
        for mark in ["[quote:\(displayed)][unit:journal]", "［quote：\(displayed)］ [unit:journal]"] {
            let draft = ReadingAnswerEngine.normalizedCitationDelimiters("船触礁的原文是 \(mark)，随后清点船员。")
            XCTAssertFalse(draft.contains("[quote:"))
            XCTAssertEqual(try ReadingAnswerEngine.citations(draft, session: session), [.init(unitID: unit.id, quote: canonical)])
            let rendered = session.renderAnswerQuotes(draft)
            let start = try XCTUnwrap(rendered.range(of: "(readingbook://"))
            let end = try XCTUnwrap(rendered.lastIndex(of: ")"))
            let url = URLComponents(string: String(rendered[rendered.index(after: start.lowerBound)..<end]))
            XCTAssertEqual(url?.queryItems?.first?.value, canonical)
        }
        let incorrect = ReadingAnswerEngine.normalizedCitationDelimiters("[quote:\(displayed)][unit:other]")
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(incorrect, session: session))
        let unsupplied = ReadingAnswerEngine.normalizedCitationDelimiters("[quote:\(displayed)][unit:private]")
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(unsupplied, session: session))
        let identifier = "[quote:issued-ID][unit:journal]"
        XCTAssertEqual(ReadingAnswerEngine.normalizedCitationDelimiters(identifier), identifier)
        let raw = "[quote:\(displayed)][unit:journal]"
        let protected = "`" + raw + "`\n\n```markdown\n" + raw + "\n```"
        XCTAssertEqual(ReadingAnswerEngine.normalizedCitationDelimiters(protected), protected)
        let reference = raw + "\n\n[unit:journal]: https://example.org"
        XCTAssertEqual(ReadingAnswerEngine.normalizedCitationDelimiters(reference), reference)
    }

    func testIssuedQuoteMissingBracketsUsesOrdinaryVerificationAndLeavesMarkdownLiteralsIntact() throws {
        let quote = "河水轉急，船員用索渡過淺灘。"
        let book = BookProject(id: "journal", title: "水文调查", originalName: "river.pdf", sourceHash: "river",
                               units: [.init(id: "p", order: 0, chapter: "调查", page: 1, text: quote)])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        let evidence = Evidence(unitID: "p", quote: quote)
        let marker = try XCTUnwrap(session.answerQuoteMarker(for: evidence))
        let bare = ":" + marker.dropFirst().dropLast()
        let prose = "船继续往下游。\(bare)记录了通过浅滩的方法。"
        let normalized = ReadingAnswerEngine.normalizedCitationDelimiters(prose)
        XCTAssertEqual(normalized, "船继续往下游。\(marker)记录了通过浅滩的方法。")
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(normalized, session: session))
        try session.retainAnswerQuote(evidence)
        session.sourceExcerpts = [("p", quote)]
        XCTAssertEqual(try ReadingAnswerEngine.citations(normalized, session: session), [evidence])
        let rendered = session.renderAnswerQuotes(normalized)
        XCTAssertTrue(rendered.contains("readingbook://book/journal/unit/p?quote="))
        XCTAssertFalse(rendered.contains(bare))
        XCTAssertTrue(rendered.hasSuffix("记录了通过浅滩的方法。"))
        let protected = [
            "\u{60}\(bare)\u{60}", "\u{60}\u{60}\u{60}\n\(bare)\n\u{60}\u{60}\u{60}",
            "$\(bare)$", "[样例](https://example.org/\(bare))", "https://example.org/\(bare)",
            ">\(bare)", "\\\(bare)", "\(bare)abc"
        ]
        for literal in protected {
            XCTAssertEqual(ReadingAnswerEngine.normalizedCitationDelimiters(literal), literal)
        }
    }

    func testSourceLabelAfterBlockQuotePreservesExactEvidenceAndLink() throws {
        let quote = "The workers measured the height of the valley twice, first with the marker beside the stream and again with the marker on the ridge, and kept both measurements because the fog had obscured their first view."
        XCTAssertGreaterThan(quote.count, 180)
        XCTAssertLessThanOrEqual(quote.count, 240)
        let unit = SourceUnit(id: "field", order: 0, chapter: "Observations", lineStart: 32, lineEnd: 33,
                              text: "The party arrived at sunrise.\n" + quote)
        let other = SourceUnit(id: "other", order: 1, chapter: "Notes", text: "A later entry recorded the water level.")
        let book = BookProject(id: "journal", title: "Field notes", originalName: "field.txt", sourceHash: "field", units: [unit, other])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        query.sourceExcerpts = book.units.map { ($0.id, $0.text) }
        for label in ["出处：", "**原文出处**：", "Source:", "出处：观察记录 ", "Source: Field notes "] {
            let draft = "> " + quote + "\n\n" + label + "[unit:field]"
            XCTAssertEqual(try ReadingAnswerEngine.citations(draft, session: query), [.init(unitID: "field", quote: quote)])
            let published = query.renderAnswerQuotes(draft)
            let start = try XCTUnwrap(published.range(of: "(readingbook://"))
            let end = try XCTUnwrap(published.lastIndex(of: ")"))
            let link = URLComponents(string: String(published[published.index(after: start.lowerBound)..<end]))
            XCTAssertEqual(link?.queryItems?.first?.value, quote)
            XCTAssertTrue(published.contains("第 33 行"))
            XCTAssertThrowsError(try ReadingAnswerEngine.citations(draft.replacingOccurrences(of: "[unit:field]", with: "[unit:other]"), session: query))
        }
        let paraphrase = "> " + quote + "\n\n这个判断的出处是下一段。[unit:other]"
        XCTAssertEqual(query.renderAnswerQuotes(paraphrase), paraphrase)

        let named = ReadingAnswerEngine.normalizedCitationDelimiters("原句：“\(quote)” 出处：[观察记录](unit:field)。")
        let rendered = query.renderAnswerQuotes(named)
        let span = try XCTUnwrap(rendered.range(of: "(readingbook://"))
        let end = try XCTUnwrap(rendered.lastIndex(of: ")"))
        let link = URLComponents(string: String(rendered[rendered.index(after: span.lowerBound)..<end]))
        XCTAssertEqual(link?.queryItems?.first?.value, quote)
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(named.replacingOccurrences(of: "[unit:field]", with: "[unit:other]"), session: query))
    }

    func testVerbatimQuoteWithAnAccompanyingLocatorKeepsOneExactLink() throws {
        let original = "The party returned along the western bank."
        let second = "Clouds hid the second marker."
        let other = "The next report did not mention either marker."
        let value = BookProject(title: "Field notes", originalName: "field.txt", sourceHash: "locator", units: [
            .init(id: "field", order: 0, chapter: "Walk", text: original + "\n" + second),
            .init(id: "report", order: 1, chapter: "Notes", text: other)])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: value)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value)
        session.sourceExcerpts = value.units.map { ($0.id, $0.text) }
        let proof = Evidence(unitID: "field", quote: original)
        let marker = try XCTUnwrap(session.answerQuoteMarker(for: proof))
        try session.retainAnswerQuote(proof)
        let prefix = "> " + original + " " + marker
        for locator in ["（行 1–2 [unit:field]）", "（出自行 1–2 [unit:field]）", "（第 3 頁 · 行 1–2 [unit:field]）", " (lines 1-2 [unit:field])"] {
            let draft = prefix + locator
            XCTAssertEqual(try ReadingAnswerEngine.citations(draft, session: session), [proof])
            let answer = session.renderAnswerQuotes(draft)
            XCTAssertEqual(answer.components(separatedBy: "?quote=").count, 2)
            XCTAssertEqual(answer.components(separatedBy: original).count, 2)
            XCTAssertFalse(answer.contains(locator))
        }
        let adjacent = prefix + "（行 1–2 [unit:field]）\n\n“\(second)” [unit:field]"
        XCTAssertEqual(Set(try ReadingAnswerEngine.citations(adjacent, session: session)), [proof, .init(unitID: "field", quote: second)])
        XCTAssertEqual(session.renderAnswerQuotes(adjacent).components(separatedBy: "?quote=").count, 3)
        let list = "- **原句**（卡内提供）：\(original) \(marker)（出自第 2 行 [unit:field]）"
        XCTAssertEqual(try ReadingAnswerEngine.citations(list, session: session), [proof])
        let renderedList = session.renderAnswerQuotes(list)
        XCTAssertEqual(renderedList.components(separatedBy: original).count, 2)
        XCTAssertFalse(renderedList.contains("[unit:field]"))
        let reversed = "原话 \(marker)——“\(original)”"
        XCTAssertEqual(try ReadingAnswerEngine.citations(reversed, session: session), [proof])
        let renderedReverse = session.renderAnswerQuotes(reversed).replacingOccurrences(of: "\\.", with: ".")
        XCTAssertEqual(renderedReverse.components(separatedBy: original).count, 2)
        XCTAssertEqual(renderedReverse.components(separatedBy: "?quote=").count, 2)
        let different = marker + "——“\(other)” [unit:report]"
        XCTAssertTrue(session.renderAnswerQuotes(different).contains(other))
        XCTAssertEqual(Set(try ReadingAnswerEngine.citations(different, session: session)), [proof, .init(unitID: "report", quote: other)])
        for id in ["field", "report"] {
            let explanation = "（参见后续观察 [unit:\(id)]）"
            XCTAssertTrue(session.renderAnswerQuotes(marker + explanation).contains(explanation))
        }
        let sameTextOtherUnit = prefix + "（行 1–2 [unit:report]）"
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(sameTextOtherUnit, session: session))
        let fabricated = adjacent.replacingOccurrences(of: original, with: "The party returned along the eastern bank.")
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(fabricated, session: session))
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(adjacent.replacingOccurrences(of: marker, with: "[quote:unknown]"), session: session))
    }

    func testAnAdjacentParentheticalIsRemovedOnlyWhenItMatchesTheExactLink() throws {
        let literal = "River banks narrow.\nA new island appears."
        let unit = SourceUnit(id: "journal", order: 0, chapter: "Journal", page: 14, lineStart: 6, lineEnd: 9,
                              text: "Travel notes.\n" + literal + "\nNext report.")
        let book = BookProject(title: "Field notes", originalName: "journal.pdf", sourceHash: "precise-lines", units: [unit])
        var session = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: book), history: [],
                                          loader: nil, providedDocuments: [:], project: book)
        session.sourceExcerpts = [(unit.id, unit.text)]
        let evidence = Evidence(unitID: unit.id, quote: literal)
        try session.retainAnswerQuote(evidence)
        let marker = try XCTUnwrap(session.answerQuoteMarker(for: evidence))
        let rendered = session.renderAnswerQuotes(marker + "（第14頁 · 行7—8）\n\n下一条记录。")
        XCTAssertTrue(rendered.contains("[PDF 第 14 页 · 行 7–8](readingbook:"))
        XCTAssertFalse(rendered.contains("第14頁"))
        XCTAssertTrue(rendered.hasSuffix("\n\n下一条记录。"))
        for different in ["（第 14 页 · 行 8）", "（第 15 页 · 行 7–8）", "（第 14 页 · 行 7–8，另一稿有删节）"] {
            XCTAssertTrue(session.renderAnswerQuotes(marker + different).hasSuffix(different))
        }
        let literalAnswer = "> River banks narrow.\n> A new island appears. [unit:journal] (第 14 页 · 行 7–8)"
        XCTAssertFalse(session.renderAnswerQuotes(literalAnswer).contains("(第 14 页 · 行 7–8)"))
        let code = "~~~md\n" + marker + "（第 14 页 · 行 7–8）\n~~~"
        XCTAssertEqual(session.renderAnswerQuotes(code), code)
    }

    private func book() -> BookProject {
        BookProject(title: "出处标记合成回归", originalName: "book.txt", sourceHash: "citation-repair", units: [
            .init(id: "u1", order: 0, chapter: "本章", page: 1, text: "火起，曹操退走。"),
            .init(id: "u2", order: 1, chapter: "本章", page: 2, text: "張遼指向烏林。"),
            .init(id: "u3", order: 2, chapter: "后文", page: 3, text: "未提供的后文秘密。")])
    }
    private func session() throws -> ReadingQuerySession {
        let value = book(), snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: value)
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value)
        query.sourceExcerpts = value.units.prefix(2).map { ($0.id, $0.text) }
        return query
    }
    func testCompoundMarksSeparateOnlyWrittenIDsAndStillValidateEachSource() throws {
        let value = ReadingAnswerEngine.normalizedCitationDelimiters("原文［unit：u1、unit:u2］。后接[unit:u1, u2]。")
        XCTAssertEqual(value, "原文[unit:u1][unit:u2]。后接[unit:u1][unit:u2]。")
        XCTAssertEqual(try ReadingAnswerEngine.citations(value, session: session()).map(\.unitID), ["u1", "u2"])
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(ReadingAnswerEngine.normalizedCitationDelimiters("[unit:u1、u3]"), session: session()))
        XCTAssertEqual(ReadingAnswerEngine.normalizedCitationDelimiters("[unit:u1-u2]"), "[unit:u1-u2]")
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("[unit:u1-u2]", session: session()))
    }
    func testTortoiseShellBracketsUseTheSameExactEvidenceCheck() throws {
        let exact = ReadingAnswerEngine.normalizedCitationDelimiters("原文引在这里〔unit:u2〕。")
        XCTAssertEqual(exact, "原文引在这里[unit:u2]。")
        XCTAssertEqual(try ReadingAnswerEngine.citations(exact, session: session()).map(\.unitID), ["u2"])
        let guessed = ReadingAnswerEngine.normalizedCitationDelimiters("原文引在这里〔unit:2〕。")
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(guessed, session: session()))
    }
    func testExplicitUnitIDWithCopiedPageLabelStillUsesVerifiedLink() throws {
        let original = "火起。[第1页·行1–22 · unit:u1]"
        let normalized = ReadingAnswerEngine.normalizedCitationDelimiters(original)
        XCTAssertEqual(normalized, "火起。[unit:u1]")
        XCTAssertEqual(try ReadingAnswerEngine.citations(normalized, session: session()).map(\.unitID), ["u1"])
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(ReadingAnswerEngine.normalizedCitationDelimiters("[第3页 · unit:u3]"), session: session()))
        for literal in ["`\(original)`", "[第1页 · unit:u1](https://example.invalid)", "[第1页 · unit:u1 u2]"] {
            XCTAssertEqual(ReadingAnswerEngine.normalizedCitationDelimiters(literal), literal)
        }
    }
    func testNoPrefixGuessingMixedKindsOrArbitraryTextNormalization() throws {
        for value in ["[unit:u1、doc:note]", "[unit:u1、]", "[unit:u1 至 u2]", "[unit:u1、原文]", "普通［说明］"] {
            XCTAssertEqual(ReadingAnswerEngine.normalizedCitationDelimiters(value), value)
        }
        let value = ReadingAnswerEngine.normalizedCitationDelimiters("[unit:u1、2]")
        XCTAssertEqual(value, "[unit:u1][unit:2]")
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(value, session: session()))
    }
    func testRepairGuideNamesMissingIDsWithoutSearchingHiddenBookText() throws {
        let query = try session(), raw = try ReadingAnswerEngine.citationRepairGuide("[unit:u1][unit:u3][doc:private-note]", session: query)
        let guide = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertEqual((guide["invalidCitationMarks"] as? [[String: String]])?.map { $0["id"]! }, ["u3", "private-note"])
        XCTAssertEqual((guide["suppliedCitationIDs"] as? [String: [String]])?["unit"], ["u1", "u2"])
        XCTAssertFalse(raw.contains("后文秘密")); XCTAssertFalse(raw.contains("火起"))
        XCTAssertEqual(query.sourceExcerpts.count, 2)
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("[unit:u3]", session: query))
    }
    func testRepairGuideIsBoundedAndExplicitWhenIDsAreTruncated() throws {
        var query = try session(); query.sourceExcerpts = (0..<100).map { ("unit-\($0)", "实际提供片段") }
        let marks = (0..<100).map { "[unit:missing-\($0)] [quote:unavailable-\($0)]" }.joined(separator: "\n")
        let guide = try ReadingAnswerEngine.citationRepairGuide(marks, session: query)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(guide.utf8)) as? [String: Any])
        XCTAssertEqual((raw["invalidCitationMarks"] as? [[String: String]])?.count, 12)
        XCTAssertEqual((raw["suppliedCitationIDs"] as? [String: [String]])?["unit"]?.count, 64)
        XCTAssertEqual((raw["suppliedIDsTruncated"] as? [String: Bool])?["unit"], true)
        XCTAssertEqual(raw["unavailableQuoteIDs"] as? [String], (0..<8).map { "unavailable-\($0)" })
        XCTAssertLessThan(guide.utf8.count, 9000)
    }
    func testWrongPageWithAValidIDGivesTheLineAndAnActuallySuppliedMatch() throws {
        let query = try session()
        let draft = "先交代背景。\n原文写“火起，曹操退走”。 [unit:u2]"
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(draft, session: query))
        let text = try ReadingAnswerEngine.citationRepairGuide(draft, session: query)
        let guide = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let issues = try XCTUnwrap(guide["quoteIssues"] as? [[String: Any]])
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0]["path"] as? String, "answer.line.2")
        XCTAssertEqual(issues[0]["citedSourceIDs"] as? [String], ["u2"])
        XCTAssertEqual(issues[0]["matchingSuppliedSourceIDs"] as? [String], ["u1"])
        XCTAssertEqual(issues[0]["quote"] as? String, "火起，曹操退走")
        let unseen = try ReadingAnswerEngine.citationRepairGuide("“未提供的后文秘密。”[unit:u2]", session: query)
        let hidden = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(unseen.utf8)) as? [String: Any])
        XCTAssertEqual((hidden["quoteIssues"] as? [[String: Any]])?.first?["matchingSuppliedSourceIDs"] as? [String], [])
        XCTAssertFalse(unseen.contains("u3"))
    }

    func testCrossPageVerbatimPassagesUseSeparateLinksIncludingLocatorLines() throws {
        let query = try session()
        let merged = "> 火起，曹操退走。張遼指向烏林。\n> 第1–2页 [unit:u1][unit:u2]"
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(merged, session: query))
        let split = "> 火起，曹操退走。  \n> 第1页 [unit:u1]\n\n> 張遼指向烏林。\n\n第 2 页 [unit:u2]"
        let proof = try ReadingAnswerEngine.citations(split, session: query)
        XCTAssertEqual(proof, [.init(unitID: "u1", quote: "火起，曹操退走。"), .init(unitID: "u2", quote: "張遼指向烏林。")])
        let inner = "> 这段属于伪造的上下文，「張遼指向烏林。」[unit:u2]"
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(inner, session: query))
    }

    func testDirectQuotesCanIgnoreLineWrapOrOmitWithinOneFragment() throws {
        var query = try session()
        query.sourceExcerpts = [("u1", "夫為君之道\n不可不慎。周瑜夜至江邊。"),
                                ("u2", "The password is not\nable. The message has spaces.")]
        let evidence = try ReadingAnswerEngine.citations("原文「夫為君之道不可不慎」。[unit:u1]", session: query)
        XCTAssertEqual(evidence.first?.quote, "夫為君之道\n不可不慎")
        XCTAssertNoThrow(try ReadingAnswerEngine.citations("「夫為君之道……周瑜夜至江邊。」[unit:u1]", session: query))
        XCTAssertEqual(try ReadingAnswerEngine.citations("「…周瑜夜至江邊…」[unit:u1]", session: query).first?.quote,
            "周瑜夜至江邊")
        XCTAssertEqual(try ReadingAnswerEngine.citations("\"The password is not able…\"[unit:u2]", session: query).first?.quote,
            "The password is not\nable")
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("\"The password is notable.\"[unit:u2]", session: query))
        XCTAssertNoThrow(try ReadingAnswerEngine.citations("\"The password is not able.\"[unit:u2]", session: query))
        query.sourceExcerpts = [("u1", "夫為君之道"), ("u1", "周瑜夜至江邊。")]
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("「夫為君之道……周瑜夜至江邊。」[unit:u1]", session: query))
    }

    func testPDFEndOfLineHyphenPreservesExactSourceWithoutASecondRequest() async throws {
        let original = "We completed another observa-\ntion at the estuary."
        let unit = SourceUnit(id: "page", order: 0, chapter: "Survey", page: 3,
                              text: original + "\nThe channel was not\nopen. This is a co-op.")
        let value = BookProject(id: "survey", title: "Survey", originalName: "survey.pdf", sourceHash: "survey", units: [unit])
        let context = ReadingContext(unitID: unit.id, page: 3)
        let draft = "原文说「We completed another observation at the estuary.」[unit:page]"
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "引用这一页", project: value,
            settings: .init(model: "offline"), documents: [:], context: context, scope: .page, history: [],
            memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 3) { _, _, _, _ in
                requests += 1
                return .init(message: .init(role: "assistant", content: draft, refusal: nil, tool_calls: nil, reasoning_content: nil),
                             finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(result.message.evidence, [.init(unitID: unit.id, quote: original)])
        XCTAssertTrue(result.message.content.contains("observa-%0Ation"))

        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: value, context: context)
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: value)
        _ = try query.initialSource(maximumBytes: 8_000)
        for changed in ["The channel was notopen.", "This is a coop.", "We completed another observation at the harbor."] {
            XCTAssertThrowsError(try ReadingAnswerEngine.citations("「\(changed)」[unit:page]", session: query))
        }
        query.sourceExcerpts = [(unit.id, "We completed another observa-"), (unit.id, "tion at the estuary.")]
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(draft, session: query))
        query.sourceExcerpts = [(unit.id, original + "\n" + original)]
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(draft, session: query))
        var text = value
        text.originalName = "survey.txt"
        let textSnapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: text, context: context)
        var textQuery = ReadingQuerySession(snapshot: textSnapshot, history: [], loader: nil, providedDocuments: [:], project: text)
        _ = try textQuery.initialSource(maximumBytes: 8_000)
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(draft, session: textQuery))
    }

    func testCitationCorrectionKeepsAConfirmedQuoteDeepInAnAlreadySuppliedUnit() throws {
        var query = try session()
        let verified = "The field parties kept their original observations."
        let wronglyCited = "The first sheet was reprinted."
        query.sourceExcerpts = [("u1", String(repeating: "Original observations. ", count: 300) + "\n" + verified),
                                ("u2", wronglyCited)]
        let draft = "“\(verified)”[unit:u1]\n“\(wronglyCited)”[unit:u1]"
        let packet = try XCTUnwrap(query.citationRepairEvidence(for: draft, maximumBytes: 2_200))
        XCTAssertLessThanOrEqual(packet.utf8.count, 2_200)
        XCTAssertTrue(packet.contains(verified) && packet.contains(wronglyCited))
        XCTAssertEqual(query.sourceExcerpts.first?.0, "u1")
        XCTAssertEqual(query.sourceExcerpts.first?.1, verified)
        XCTAssertEqual(try ReadingAnswerEngine.citations("“\(verified)”[unit:u1]\n“\(wronglyCited)”[unit:u2]", session: query).map(\.quote),
            [verified, wronglyCited])
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(draft, session: query))
    }

    func testAdjacentPageLinksCanSupportDifferentClauses() throws {
        let query = try session()
        let sentence = "前一页写败退，后一页说「張遼指向烏林」。"
        let evidence = try ReadingAnswerEngine.citations(sentence + "[unit:u1][unit:u2]", session: query)
        XCTAssertEqual(evidence.map(\.unitID), ["u1", "u2"])
        XCTAssertEqual(evidence.last?.quote, "張遼指向烏林")
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(sentence + "[unit:u1]", session: query))
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(sentence + "[unit:u2][unit:unread]", session: query))
    }

    func testTwoQuotedLinesOnTheSamePageKeepTheirOwnVerbatimEvidence() throws {
        var query = try session()
        let first = "A boat reached the quay."
        let second = "An annotation records a much earlier date."
        query.sourceExcerpts = [("u1", first + "\n\nA separate paragraph.\n\n" + second)]
        let answer = "> “\(first)”\n> “\(second)” [unit:u1]"
        XCTAssertEqual(try ReadingAnswerEngine.citations(answer, session: query),
            [Evidence(unitID: "u1", quote: first), Evidence(unitID: "u1", quote: second)])
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(answer.replacingOccurrences(of: "annotation", with: "account"), session: query))
    }

    func testIssuedQuotesExpandExactlyAndRetainSeparateDestinationsThroughCompaction() throws {
        let first = "On the 6th of\nJanuary we reached the island."
        let second = "Note (added later): the gate was built in 1571."
        let original = first + "\n\n" + second + "\n\nRepeated text. Repeated text."
        let title = BookProject(title: "Travel journal", originalName: "source.txt", sourceHash: "journal", units: [
            .init(id: "p", order: 0, chapter: "Journal", page: 1, text: original)])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: title)
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: title)
        let a = Evidence(unitID: "p", quote: first), b = Evidence(unitID: "p", quote: second)
        let aMark = try XCTUnwrap(query.answerQuoteMarker(for: a)), bMark = try XCTUnwrap(query.answerQuoteMarker(for: b))
        XCTAssertNil(try query.answerQuoteMarker(for: Evidence(unitID: "p", quote: "Repeated text.")))
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(aMark, session: query))
        let rows = [(a, aMark), (b, bMark)].map { proof, marker in
            ["unitID": proof.unitID, "quote": proof.quote, "citation": "[unit:p]", "answerQuote": marker]
        }
        try query.recordWorkbenchDateQuotes(query.json(["savedDateQuotes": rows]))
        let payload = try XCTUnwrap(query.finalEvidence(maximumBytes: 6000))
        let compact = try query.modelSourceText(payload)
        XCTAssertTrue(compact.contains(aMark)); XCTAssertTrue(compact.contains(bMark))
        let draft = aMark + "\n\n" + bMark
        XCTAssertEqual(try ReadingAnswerEngine.citations(draft, session: query), [a, b])
        let published = query.renderAnswerQuotes(draft)
        XCTAssertTrue(published.contains("6th of January"))
        XCTAssertTrue(published.contains("quote=Note%20%28added%20later%29"))
        XCTAssertTrue(published.contains("%0AJanuary"))
        XCTAssertFalse(published.contains("[quote:"))
        let history = QueryBudget.fitHistory([ChatMessage(role: "assistant", content: published)], maximumBytes: 5000)
        let readable = try XCTUnwrap(history.first?["content"] as? String)
        XCTAssertTrue(readable.contains("6th of January"))
        XCTAssertEqual(readable.components(separatedBy: "[unit:p]").count, 3)
        XCTAssertFalse(readable.contains("readingbook://"))
        let checkpoint = try XCTUnwrap(ReadingWorkbenchReply(viewID: "view", question: "原文是什么", context: nil, session: query))
        let response = ProviderClient.Result(message: .init(role: "assistant", content: draft, refusal: nil, tool_calls: nil, reasoning_content: nil),
            finishReason: "stop", tokenCost: 10)
        let resumed = try checkpoint.answer(response, snapshot: snapshot)
        XCTAssertEqual(resumed.evidence, [a, b])
        XCTAssertEqual(resumed.content, published)
        query.sourceExcerpts = [("p", second)]
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(draft, session: query))
        XCTAssertEqual(try ReadingAnswerEngine.citations(bMark, session: query), [b])
    }

    func testAlreadyPrintedQuoteKeepsAUniqueDisplayAndExactPDFDestination() throws {
        let first = "Soon, he comes near enough to reach Frank\nwith a pole, which he extends toward him."
        let second = "\"Emma Dean\" goes in advance; the other boats follow, in obedience to sig-\nnals."
        let source = first + "\n\nThe " + second
        let book = BookProject(id: "journal", title: "Journal", originalName: "source.pdf", sourceHash: "pdf",
            units: [.init(id: "p", order: 0, chapter: "Journal", page: 1, text: source)])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        session.sourceExcerpts = [("p", source)]
        let a = Evidence(unitID: "p", quote: first), b = Evidence(unitID: "p", quote: second)
        try session.retainAnswerQuote(a); try session.retainAnswerQuote(b)
        let aMark = try XCTUnwrap(session.answerQuoteMarker(for: a)), bMark = try XCTUnwrap(session.answerQuoteMarker(for: b))
        let visible = ReadingReviewQuote.display(first)
        let inline = "“\(visible)” 这一句说明动作，\(aMark)"
        let copiedBlock = "> \"The \\\"Emma Dean\\\" goes in advance; the other boats follow, in obedience to signals.\""
        let block = copiedBlock + "\n\n前半句交代领航的一端。 " + bMark
        for draft in [inline, "> " + visible + "\n\n出处 " + aMark, block] {
            let output = session.renderAnswerQuotes(draft)
            XCTAssertEqual(output.components(separatedBy: "?quote=").count, 2)
            XCTAssertFalse(output.contains("「"))
        }
        let answer = session.renderAnswerQuotes(inline + "\n\n" + block)
        XCTAssertTrue(answer.contains("%0Awith"))
        XCTAssertTrue(answer.contains("sig-%0Anals."))
        XCTAssertTrue(answer.contains(copiedBlock))
        XCTAssertEqual(Set(try ReadingAnswerEngine.citations(inline + "\n\n" + block, session: session)), [a, b])
        let code = "```markdown\n> " + visible + "\n```\n\n原文 " + aMark
        XCTAssertTrue(session.renderAnswerQuotes(code).contains("「Soon"))
        let separate = session.renderAnswerQuotes("> " + visible + "\n\n另一段的页码 [unit:p]\n\n" + aMark)
        XCTAssertTrue(separate.contains("「Soon"))
        let withoutStop = String(visible.dropLast())
        let citedFirst = "原文写道“\(withoutStop)” [unit:p]，交代递杆。\n\n> " + aMark
        let collapsed = session.renderAnswerQuotes(citedFirst)
        XCTAssertFalse(collapsed.contains("「Soon"))
        XCTAssertEqual(collapsed.components(separatedBy: "Soon, he comes").count, 2)
        XCTAssertTrue(collapsed.contains("him.)"))
        let secondSource = session.renderAnswerQuotes(citedFirst + "\n\n" + bMark)
        XCTAssertTrue(secondSource.contains("「\"Emma Dean\""))
        let rawBlock = "原文写道“\(withoutStop)”[unit:p]，交代递杆。\n\n> 「\(visible)」[unit:p]"
        let mergedBlock = session.renderAnswerQuotes(rawBlock)
        XCTAssertEqual(mergedBlock.components(separatedBy: "Soon, he comes").count, 2)
        XCTAssertTrue(mergedBlock.contains("him.)"))
        XCTAssertFalse(mergedBlock.contains("> ["))
    }

    func testQuotesUsedAsTermsAndProtectedMarkdownDoNotTriggerVerbatimCheck() throws {
        let query = try session()
        let synthesis = "把这一段叫作“火后局势的新转向”是一种解释。[unit:u1]\n```\n“以下例句用于示意”[unit:u2]\n```\n`“这里也只是一段程序文本”[unit:u2]`"
        XCTAssertNoThrow(try ReadingAnswerEngine.citations(synthesis, session: query))
        XCTAssertNoThrow(try ReadingAnswerEngine.citations("第2页提到『烏林』[unit:u2]", session: query))
    }

    func testEmbeddedAttributedQuoteUsesActualSourceRatherThanExplanatoryText() throws {
        let quote = "We reached the river before dawn."
        let unit = SourceUnit(id: "journal", order: 0, chapter: "Journal", text: quote)
        let book = BookProject(id: "trip", title: "Journal", originalName: "trip.txt", sourceHash: "field", units: [unit])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        query.sourceExcerpts = [(unit.id, unit.text)]
        let claimed = "原文明写“这段没有记录抵达时间”，所以只能推测。[unit:journal]"
        let issues = query.checkQuotedCitations(claimed, guide: true).issues
        XCTAssertEqual(issues.map(\.quote), ["这段没有记录抵达时间"])
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(claimed, session: query))
        for prefix in ["文中写道", "The passage states"] {
            let trueQuote = "\(prefix)“\(quote)”，交代了抵达时段。[unit:journal]"
            XCTAssertEqual(try ReadingAnswerEngine.citations(trueQuote, session: query), [.init(unitID: unit.id, quote: quote)])
            XCTAssertTrue(query.renderAnswerQuotes(trueQuote).contains("/unit/journal?quote="))
        }
        let note = "这常被称为「黎明前的旅途」一段。[unit:journal]"
        XCTAssertNoThrow(try ReadingAnswerEngine.citations(note, session: query))
    }

    func testExactInlineQuoteCanKeepItsGlossAndStillLinkToOriginalWords() throws {
        let quote = "the lowest bridge was under water"
        let b = BookProject(id: "report", title: "Journal", originalName: "report.txt", sourceHash: "report",
            units: [.init(id: "first", order: 0, chapter: "Crossing", text: "They found that \(quote)."),
                    .init(id: "second", order: 1, chapter: "Crossing", text: "They stopped on the eastern bank.")])
        var query = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: b), history: [], loader: nil,
                                        providedDocuments: [:], project: b)
        query.sourceExcerpts = b.units.map { ($0.id, $0.text) }
        let phrase = "提到“\(quote)”（最低的那座桥浸在水里）时，他们正在找过河的办法。"
        for prose in [phrase, "他写道：“\(quote)”，即最低的那座桥已经浸在水里。", "He wrote “\(quote)”, meaning the crossing was blocked.", "他写道：\"\(quote)\""] {
            for locator in [" [unit:first]", "（[unit:first]）", " (lines 1-2 [unit:first])"] {
                let cited = prose + locator
                XCTAssertEqual(try ReadingAnswerEngine.citations(cited, session: query), [Evidence(unitID: "first", quote: quote)])
                let rendered = query.renderAnswerQuotes(cited)
                XCTAssertTrue(rendered.hasPrefix(prose))
                XCTAssertTrue(rendered.contains("/unit/first?quote="))
            }
        }
        let unmatched = phrase + "[unit:second]"
        XCTAssertEqual(query.renderAnswerQuotes(unmatched), unmatched)
        XCTAssertNoThrow(try ReadingAnswerEngine.citations(unmatched, session: query))
        let code = "\u{60}“\(quote)”（翻译）\u{60} 后面的说明。[unit:first]"
        XCTAssertEqual(query.renderAnswerQuotes(code), code)
    }

    func testParagraphFooterCitationsFollowEachExactQuoteAcrossPages() throws {
        let first = "we recorded the water level before dawn"
        let second = "the current had covered the eastern path"
        let one = SourceUnit(id: "one", order: 0, chapter: "Survey", page: 14, text: "First, \(first).")
        let two = SourceUnit(id: "two", order: 1, chapter: "Survey", page: 15, text: "By noon \(second).")
        let b = BookProject(id: "survey", title: "Survey", originalName: "survey.pdf", sourceHash: "survey", units: [one, two])
        var query = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: b), history: [], loader: nil,
                                        providedDocuments: [:], project: b)
        query.sourceExcerpts = [(one.id, one.text), (two.id, two.text)]
        let paragraph = "- 第一次观察写的是“\(first)”（天亮前测量）。\n- 稍后看到“\(second)”，记录了路况。"
        for separator in [" ", "\n\n"] {
            let draft = paragraph + separator + "[unit:two]、[unit:one]"
            XCTAssertEqual(Set(try ReadingAnswerEngine.citations(draft, session: query)), [
                .init(unitID: "one", quote: first), .init(unitID: "two", quote: second)
            ])
            let rendered = query.renderAnswerQuotes(draft)
            let links = MarkdownReferenceLinks.unitLinks(rendered, bookID: b.id)
            XCTAssertEqual(links.map(\.unitID), ["one", "two"])
            XCTAssertEqual(links.compactMap(\.quote), [first, second])
            XCTAssertTrue(rendered.contains("（天亮前测量）"))
            XCTAssertEqual(rendered.components(separatedBy: first).count, 2)
            XCTAssertFalse(rendered.contains("[unit:"))
        }
    }

    func testParagraphFooterLeavesAmbiguousAndProtectedQuotationsAlone() throws {
        let first = "we recorded the water level before dawn"
        let second = "the current had covered the eastern path"
        let both = "\(first)\n\(second)"
        let b = BookProject(id: "survey", title: "Survey", originalName: "survey.pdf", sourceHash: "survey", units: [
            .init(id: "one", order: 0, chapter: "Survey", page: 14, text: both),
            .init(id: "two", order: 1, chapter: "Survey", page: 15, text: both)
        ])
        var query = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: b), history: [], loader: nil,
                                        providedDocuments: [:], project: b)
        query.sourceExcerpts = b.units.map { ($0.id, $0.text) }
        let body = "测量写成“\(first)”，路况写成“\(second)”。这里有两项观察。"
        let ambiguous = body + "\n\n[unit:one][unit:two]"
        XCTAssertEqual(query.renderAnswerQuotes(ambiguous), ambiguous)
        let protected = "这是格式示例：\u{60}\(body)\u{60}。\n\n[unit:one]"
        XCTAssertEqual(query.renderAnswerQuotes(protected), protected)
        let valid = body + "\n\n[unit:one]"
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(query.renderAnswerQuotes(valid), bookID: b.id).compactMap(\.quote), [first, second])
        let explicitWrong = body + "另有直接引文：\"The water was clear throughout the survey.\" [unit:one]"
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(explicitWrong, session: query))
    }

    func testDetachedQuotationsUseTheirOwnPagesUnderASharedFooter() throws {
        let first = "We turned toward the eastern valley after dawn."
        let second = "we heard the first cranes above the shore"
        let book = BookProject(id: "survey", title: "Survey", originalName: "survey.pdf", sourceHash: "survey", units: [
            .init(id: "first", order: 0, chapter: "Walk", page: 14, text: first),
            .init(id: "second", order: 1, chapter: "Walk", page: 15, text: "At noon, \(second).")
        ])
        var query = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: book), history: [], loader: nil,
                                        providedDocuments: [:], project: book)
        query.sourceExcerpts = book.units.map { ($0.id, $0.text) }
        let prose = """
        清晨转向峡谷。

        > “\(first)”

        - 到了正午，作者记下“**\(second)**”（此时已到岸边）。

        两段写的是同一趟行程。
        """
        for footer in [" [unit:second][unit:first]", "\n\n出处： [unit:second]、[unit:first]"] {
            let draft = prose + footer
            let output = query.renderAnswerQuotes(draft)
            let links = MarkdownReferenceLinks.unitLinks(output, bookID: book.id)
            XCTAssertEqual(links.map(\.unitID), ["first", "second"])
            XCTAssertEqual(links.compactMap(\.quote), [first, second])
            XCTAssertTrue(output.contains("> “\(first)” "))
            XCTAssertTrue(output.contains("“**\(second)**” "))
            XCTAssertTrue(output.contains("两段写的是同一趟行程。"))
            XCTAssertFalse(output.contains("[unit:"))
            XCTAssertFalse(output.contains("出处："))
            XCTAssertEqual(Set(try ReadingAnswerEngine.citations(draft, session: query)), [
                .init(unitID: "first", quote: first), .init(unitID: "second", quote: second)])
        }
        let one = "先记下方向。\n\n> “\(first)”\n\n这里谈的是方向。 [unit:first]"
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(query.renderAnswerQuotes(one), bookID: book.id).compactMap(\.quote), [first])
        let protected = "~~~markdown\n> “\(first)”\n~~~\n\n说明文字。 [unit:first]"
        XCTAssertEqual(query.renderAnswerQuotes(protected), protected)
    }

    func testOmittedWordsKeepEachVerifiedSamePageSpanAddressable() throws {
        let first = "The guide crossed the ford"
        let second = "the far bank was covered with pines"
        let page = "\(first) in the early morning; \(second) and moss."
        let book = BookProject(id: "survey", title: "Survey", originalName: "survey.pdf", sourceHash: "survey", units: [
            .init(id: "one", order: 0, chapter: "Walk", page: 14, text: page)])
        var query = ReadingQuerySession(snapshot: try .freeze(scope: .book, in: book), history: [], loader: nil,
                                        providedDocuments: [:], project: book)
        query.sourceExcerpts = [("one", page)]
        let draft = "原句：“\(first)…\(second)”[unit:one]"
        let evidence = try ReadingAnswerEngine.citations(draft, session: query)
        XCTAssertEqual(evidence.map(\.quote), [first, second])
        let output = query.renderAnswerQuotes(draft)
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(output, bookID: book.id).compactMap(\.quote), [first, second])
        XCTAssertTrue(output.contains("“\(first)…\(second)”"))
        query.sourceExcerpts = [("one", first), ("one", second)]
        XCTAssertThrowsError(try ReadingAnswerEngine.citations(draft, session: query))
    }

    func testCitationRepairExplainsHowToReplaceAnUnavailableQuoteMarker() throws {
        let query = try session()
        let content = "原句是：[quote:u2]"
        let response = try ReadingAnswerEngine.citationRepairGuide(content, session: query)
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
        XCTAssertEqual(metadata["unavailableQuoteIDs"] as? [String], ["u2"])
        XCTAssertEqual(metadata["issuedQuoteMarkers"] as? [String], [])
        let remedy = try XCTUnwrap(metadata["replaceUnavailableQuote"] as? String)
        XCTAssertTrue(remedy.contains("逐字摘录"))
        XCTAssertTrue(remedy.contains("[unit:原样ID]"))
    }

    func testCitationRepairKeepsVerifiedPDFLineWrapsWhenItsPageIsAlsoRetained() throws {
        let proof = "The surveyors entered the nar-\nrow valley before dawn."
        let book = BookProject(id: "survey", title: "Survey", originalName: "survey.pdf", sourceHash: "survey", units: [
            .init(id: "first", order: 0, chapter: "Survey", page: 14, text: "Day one.\n\(proof)\nThe river turned east."),
            .init(id: "second", order: 1, chapter: "Survey", page: 15, text: "They waited for the water to fall.")
        ])
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        var query = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        query.sourceExcerpts = book.units.map { ($0.id, $0.text) }
        let draft = "“The surveyors entered the narrow valley before dawn.” [unit:first]\n\n“They hurried down the flooded road.” [unit:second]"
        XCTAssertEqual(query.checkQuotedCitations(draft, guide: true).issues.flatMap(\.citedIDs), ["second"])
        let packet = try XCTUnwrap(query.citationRepairEvidence(for: draft, maximumBytes: 9_000))
        let seal = try XCTUnwrap(query.answerQuoteMarker(for: .init(unitID: "first", quote: proof)))
        XCTAssertTrue(try query.modelSourceText(packet).contains(seal))
        XCTAssertEqual(query.sourceExcerpts.filter { $0.0 == "first" }.count, 2)
        XCTAssertEqual(query.checkQuotedCitations(draft, guide: true).issues.flatMap(\.citedIDs), ["second"])
        let corrected = "\(seal)\n\n“They waited for the water to fall.” [unit:second]"
        XCTAssertEqual(Set(try ReadingAnswerEngine.citations(corrected, session: query)), [
            .init(unitID: "first", quote: proof), .init(unitID: "second", quote: "They waited for the water to fall.")
        ])
    }

    func testEngineRepairsSwappedPagesInOneBoundedRequest() async throws {
        let value = book()
        var context = ReadingContext(unitID: "u1", page: 1)
        context.queryRange = .init(pageStart: 1, pageEnd: 2)
        let wrong = "> 火起，曹操退走。[unit:u2]\n\n> 張遼指向烏林。[unit:u1]"
        let correct = "> 火起，曹操退走。[unit:u1]\n\n> 張遼指向烏林。[unit:u2]"
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "分别引用这两页", project: value,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128000), documents: [:],
            context: context, scope: .range, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 128000, remainingRequests: 4) { messages, tools, _, finalOnly in
                requests += 1
                if requests == 2 {
                    XCTAssertTrue(finalOnly)
                    XCTAssertTrue(tools.isEmpty)
                    let combined = messages.compactMap { $0["content"] as? String }.joined()
                    XCTAssertTrue(combined.contains("quoteIssues"))
                    XCTAssertTrue(combined.contains("answer.line.1"))
                    XCTAssertTrue(combined.contains("answer.line.3"))
                    XCTAssertTrue(combined.contains("分别引用这两页"))
                    XCTAssertFalse(combined.contains("后文秘密"))
                }
                return .init(message: .init(role: "assistant", content: requests == 1 ? wrong : correct, refusal: nil,
                                            tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(result.message.modelReadableContent, correct)
        XCTAssertEqual(result.message.content.components(separatedBy: "?quote=").count - 1, 2)
        XCTAssertEqual(result.message.evidence.map(\.unitID), ["u1", "u2"])
    }
    func testEngineRepairsOnlyWithExactFinalSuppliedIDsAndReadableDraft() async throws {
        let value = book(); var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "这一页讲什么", project: value, settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128000), documents: [:],
            context: .init(unitID: "u1", page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 128000, remainingRequests: 4) { messages, _, _, _ in
                requests += 1
                if requests == 2 {
                    XCTAssertEqual(messages.last?["role"] as? String, "system")
                    XCTAssertTrue((messages.last?["content"] as? String)?.contains("不是读者的新发言") == true)
                    let guide = try XCTUnwrap(messages.first(where: { ($0["content"] as? String)?.hasPrefix("软件核对结果") == true })?["content"] as? String)
                    XCTAssertTrue(guide.contains("u3")); XCTAssertTrue(guide.contains("suppliedCitationIDs")); XCTAssertFalse(guide.contains("后文秘密"))
                    let draft = try XCTUnwrap(messages.first(where: { ($0["content"] as? String)?.hasPrefix("待修正的回答草稿") == true })?["content"] as? String)
                    XCTAssertTrue(draft.contains("先解释\n再引用")); XCTAssertFalse(draft.contains("\\n")); XCTAssertFalse(draft.contains("\"draft\""))
                }
                return .init(message: .init(role: "assistant", content: requests == 1 ? "先解释\n再引用[unit:u1、unit:u3]" : "火起后退走。[unit:u1]", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(requests, 2); XCTAssertEqual(result.message.evidence.map(\.unitID), ["u1"])
        XCTAssertFalse(result.message.content.contains("u3"))
    }
    func testMentorRepairsOnlyOneInlineQuoteAndKeepsTheRestOfTheAnswer() async throws {
        var context = ReadingContext(unitID: "u1", page: 1)
        context.queryRange = .init(pageStart: 1, pageEnd: 2)
        let before = "原先的解释应原样保留。原文写道："
        let after = "。随后有人指出方向，“張遼指向烏林。”[unit:u2]。"
        let draft = before + "“火起，曹操乘船退走。”（[unit:u1]）" + after
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "这一幕的重点是什么？请摘一句原文。", project: book(),
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128000), documents: [:],
            context: context, scope: .range, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 128000, remainingRequests: 4) { messages, tools, _, finalOnly in
                requests += 1
                if requests == 2 {
                    XCTAssertTrue(finalOnly)
                    XCTAssertTrue(tools.isEmpty)
                    XCTAssertEqual(AITaskRequestPurpose.current, .correction)
                    let packet = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                    XCTAssertTrue(packet.contains("火起，曹操退走。"))
                    XCTAssertTrue(packet.contains("火起，曹操乘船退走。"))
                    XCTAssertFalse(packet.contains("原先的解释"))
                    XCTAssertFalse(packet.contains("張遼指向烏林"))
                    XCTAssertFalse(packet.contains("修正后直接回答读者"))
                }
                let repair = #"[{"index":0,"unitID":"u1","quote":"火起，曹操退走。"}]"# + "\n\n另外重写读者答复。"
                return .init(message: .init(role: "assistant", content: requests == 1 ? draft : repair, refusal: nil,
                                            tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(requests, 2)
        XCTAssertTrue(result.message.content.hasPrefix(before + "「火起，曹操退走。」"))
        XCTAssertTrue(result.message.content.contains("。随后有人指出方向，“張遼指向烏林。”"))
        XCTAssertFalse(result.message.content.contains("另外重写读者答复"))
        XCTAssertEqual(Set(result.message.evidence.map(\.quote)), ["火起，曹操退走。", "張遼指向烏林。"])
    }

    func testMentorKeepsIndependentlyCitedParagraphsWhenQuoteStaysInvalid() async throws {
        var context = ReadingContext(unitID: "u1", page: 1)
        context.queryRange = .init(pageStart: 1, pageEnd: 2)
        let supported = "这一段交代了退路。 [unit:u2]"
        let failure = "原文写道：“火起，曹操乘船退走。” [unit:u1]"
        let draft = supported + "\n \n" + failure
        for limit in [1, 2] {
            var requests = 0
            let result = try await ReadingAnswerEngine.run(question: "解释这两页", project: book(),
                settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128000), documents: [:],
                context: context, scope: .range, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
                operationLimit: 128000, remainingRequests: limit) { _, _, _, _ in
                    requests += 1
                    // The quote is real but the repair packet did not include this page.
                    let repair = #"[{"index":0,"unitID":"u2","quote":"張遼指向烏林。"}]"#
                    return .init(message: .init(role: "assistant", content: requests == 1 ? draft : repair, refusal: nil,
                                                tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
                }
            XCTAssertEqual(requests, limit)
            XCTAssertEqual(result.message.modelReadableContent, supported + "\n\n*有引文待补。*")
            XCTAssertEqual(result.message.evidence.map(\.unitID), ["u2"])
        }
    }

    func testMentorCanSelectAnExactScanQuotationByNumber() async throws {
        let literal = "The channel is wide,'but its two banks are steep and rocky, and the long inclines along the banks carry loose gravel and fragments of stone, with a thick layer of fallen shale that makes the descent difficult in wet weather."
        XCTAssertGreaterThan(literal.count, 180)
        let fragment = "the channel is wide, but its two banks are steep and rocky,"
        let lead = String(repeating: "we see a slope, ", count: 12)
        let tail = String(repeating: "and follow the bank, ", count: 10)
        let earlier = "When we reach the valley, " + lead + fragment + " " + tail + "then we return.\n\n"
        let unit = SourceUnit(id: "u1", order: 0, chapter: "Rivers", page: 1, text: earlier + literal)
        let project = BookProject(id: "survey", title: "Survey", originalName: "survey.pdf", sourceHash: "survey", units: [
            unit, .init(id: "later", order: 1, chapter: "Rivers", page: 2, text: "The forbidden second page has different text.")])
        let draft = "两岸的坡度是这段的重点。原句：“\(literal.replacingOccurrences(of: ",'", with: ", "))”[unit:u1]"
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "河沟两岸是什么样的？", project: project,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128000), documents: [:],
            context: .init(unitID: unit.id, page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false,
            documentIDs: nil, loader: nil, operationLimit: 128000, remainingRequests: 3) { messages, tools, _, _ in
                requests += 1
                let answer: String
                if requests == 1 {
                    answer = draft
                } else {
                    XCTAssertEqual(AITaskRequestPurpose.current, .correction)
                    XCTAssertTrue(tools.isEmpty)
                    let text = messages.compactMap { $0["content"] as? String }
                    XCTAssertFalse(text.joined().contains("forbidden second page"))
                    let targets = try XCTUnwrap(text.first { $0.hasPrefix("待替换引文") }?.split(separator: "\n").last)
                    let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(targets.utf8)) as? [[String: Any]])
                    let offered = try XCTUnwrap(decoded.first?["choices"] as? [[String: Any]])
                    XCTAssertEqual(offered.first?["quote"] as? String, literal)
                    let number = try XCTUnwrap(offered.first { $0["quote"] as? String == literal }?["choice"] as? Int)
                    answer = "[{\"index\":0,\"choice\":\(number)}]"
                }
                return .init(message: .init(role: "assistant", content: answer, refusal: nil, tool_calls: nil, reasoning_content: nil),
                             finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(requests, 2)
        XCTAssertTrue(result.message.content.hasPrefix("两岸的坡度是这段的重点。"))
        XCTAssertEqual(result.message.evidence, [.init(unitID: "u1", quote: literal)])
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(result.message.content, bookID: project.id).first?.quote, literal)
    }

    func testMentorReusesSavedScanSpellingAndOriginalLocatorWithoutCorrectionRequest() async throws {
        let layer = "There is a stnne bridge above the valley."
        let reviewed = "There is a stone bridge above the valley."
        let proof = Evidence(unitID: "u1", quote: layer)
        var project = BookProject(id: "survey", title: "Survey", originalName: "survey.pdf", sourceHash: "version-one",
            units: [.init(id: "u1", order: 0, chapter: "Valley", page: 1, text: layer)])
        var components = URLComponents()
        components.scheme = "readingbook"; components.host = "book"; components.path = "/survey/unit/u1"
        components.queryItems = [.init(name: "quote", value: layer)]
        let link = try XCTUnwrap(components.url)
        let source = PDFReviewSource.quote(page: 1, link: link, evidence: proof)
        let record = PDFQuoteReviewRecord(proofID: try source.proofID(), sourceHash: project.sourceHash,
            model: "fixture", lines: [reviewed], createdAt: Date(timeIntervalSince1970: 4), source: source)
        project.pdfQuoteReviews = [record]
        XCTAssertNil(PDFQuoteReview.matchingQuotation(reviewed, in: project, readFragments: { _ in [] }))
        XCTAssertNil(PDFQuoteReview.matchingQuotation("stone bridge above the valley.", in: project, readFragments: { _ in [layer] }))
        var replaced = project
        replaced.sourceHash = "version-two"
        XCTAssertNil(PDFQuoteReview.matchingQuotation(reviewed, in: replaced, readFragments: { _ in [layer] }))

        var calls = 0
        let result = try await ReadingAnswerEngine.run(question: "溪谷上方是什么桥？给一段原句。", project: project,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "u1", page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false,
            documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 3) { _, _, _, _ in
                calls += 1
                XCTAssertEqual(AITaskRequestPurpose.current, .primary)
                let answer = "这里写的是石桥。原句：“\(reviewed)”[unit:u1]"
                return .init(message: .init(role: "assistant", content: answer, refusal: nil, tool_calls: nil, reasoning_content: nil),
                             finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(result.message.evidence, [proof])
        XCTAssertTrue(result.message.content.contains(reviewed.replacingOccurrences(of: ".", with: "\\.")))
        XCTAssertTrue(result.message.content.contains(PDFQuoteReview.reviewedLabel))
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(result.message.content, bookID: project.id).first?.url, link)
        project.chats = [result.message]
        let target = try XCTUnwrap(PDFQuoteReview.target(forSourceLink: link, in: project))
        XCTAssertEqual(PDFQuoteReview.record(for: target, in: project), record)
        XCTAssertTrue(PDFQuoteReview.presentingActions(in: result.message, book: project).contains("查看读图复核"))
    }

    func testLongScanQuotationLinksWholeLiteralAndKeepsTheOriginalCropSeparate() async throws {
        let crop = "there stands the stnne bridge just beyond"
        let visual = "there stands the stone bridge just beyond"
        let layer = "Above the valley, \(crop) the lower trail."
        let expected = "Above the valley, \(visual) the lower trail."
        var project = BookProject(id: "survey", title: "Survey", originalName: "survey.pdf", sourceHash: "one",
            units: [.init(id: "u1", order: 0, chapter: "Valley", page: 1, text: layer)])
        var destination = URLComponents(string: "readingbook://book/survey/unit/u1")
        destination?.queryItems = [.init(name: "quote", value: crop)]
        let proof = Evidence(unitID: "u1", quote: crop)
        let source = PDFReviewSource.quote(page: 1, link: try XCTUnwrap(destination?.url), evidence: proof)
        let id = try source.proofID()
        project.pdfQuoteReviews = [.init(proofID: id, sourceHash: project.sourceHash, model: "fixture",
            lines: [visual], createdAt: Date(timeIntervalSince1970: 4), source: source)]
        XCTAssertNil(PDFQuoteReview.matchingQuotation(expected, in: project, readFragments: { _ in [crop, "Above the valley,", "the lower trail."] }))
        XCTAssertNil(PDFQuoteReview.matchingQuotation(expected.replacingOccurrences(of: "lower", with: "upper"), in: project, readFragments: { _ in [layer] }))
        XCTAssertNil(PDFQuoteReview.matchingQuotation(visual + " " + visual, in: project, readFragments: { _ in [layer] }))

        var calls = 0
        let result = try await ReadingAnswerEngine.run(question: "请给桥的位置原句。", project: project,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: .init(unitID: "u1", page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false,
            documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 3) { _, _, _, _ in
                calls += 1
                return .init(message: .init(role: "assistant", content: "“\(expected)”[unit:u1]", refusal: nil, tool_calls: nil, reasoning_content: nil),
                    finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(result.message.content.contains(expected.replacingOccurrences(of: ".", with: "\\.")))
        XCTAssertTrue(result.message.content.contains(PDFQuoteReview.partialLabel))
        XCTAssertFalse(result.message.content.contains(PDFQuoteReview.reviewedLabel))
        XCTAssertTrue(result.message.content.contains("/scan-review/\(id)"))
        let fullLinks = MarkdownReferenceLinks.unitLinks(result.message.content, bookID: project.id)
        XCTAssertEqual(fullLinks.map(\.quote), [layer])
        project.chats = [result.message]
        XCTAssertEqual(PDFQuoteReview.saved(proofID: id, in: project)?.source, source)
        XCTAssertNil(PDFQuoteReview.target(forSourceLink: try XCTUnwrap(fullLinks.first?.url), in: project))
        let saved = try XCTUnwrap(PDFQuoteReview.saved(proofID: id, in: project))
        XCTAssertEqual(PDFQuoteReview.savedReferences(in: result.message, book: project), [saved])
        let part = SavedAnswerPart(messageID: result.message.id, sourceContent: result.message.content, text: expected, kind: .renderedText)
        let note = try SavedAnswerComposition.build(project: project, parts: [part])
        XCTAssertTrue(note.markdown.contains(expected))
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(note.markdown, bookID: project.id).map(\.url), fullLinks.map(\.url))
        XCTAssertEqual(MarkdownReferenceLinks.bookLinks(note.markdown, bookID: project.id, kind: "scan-review").map(\.url), [saved.url])
        let whole = try SavedAnswerComposition.build(project: project, parts: [.init(answer: result.message)])
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(whole.markdown, bookID: project.id).map(\.url), fullLinks.map(\.url))
        XCTAssertEqual(MarkdownReferenceLinks.bookLinks(whole.markdown, bookID: project.id, kind: "scan-review").map(\.url), [saved.url])
        var unattested = result.message
        unattested.evidence = []
        XCTAssertTrue(PDFQuoteReview.savedReferences(in: unattested, book: project).isEmpty)
    }

    func testCopiedScanTextUsesSavedSpellingOnlyInsideTheVerifiedQuotation() async throws {
        let crop = "the stnne bridge beside the old road"
        let reviewed = "the stone bridge beside the old road"
        let layer = "We found \(crop) still open."
        let corrected = "We found \(reviewed) still open."
        var project = BookProject(id: "survey", title: "Survey", originalName: "survey.pdf", sourceHash: "one",
            units: [.init(id: "u1", order: 0, chapter: "Valley", page: 1, text: layer)])
        var link = URLComponents(string: "readingbook://book/survey/unit/u1")
        link?.queryItems = [.init(name: "quote", value: crop)]
        let source = PDFReviewSource.quote(page: 1, link: try XCTUnwrap(link?.url), evidence: .init(unitID: "u1", quote: crop))
        let proofID = try source.proofID()
        project.pdfQuoteReviews = [.init(proofID: proofID, sourceHash: project.sourceHash, model: "fixture", lines: [reviewed],
            createdAt: Date(timeIntervalSince1970: 4), source: source)]
        let layouts = [
            ("“\(layer.replacingOccurrences(of: "stnne", with: "**stnne**"))” [unit:u1]", "“\(corrected.replacingOccurrences(of: "stone", with: "**stone**"))”", layer, PDFQuoteReview.partialLabel),
            ("> \(layer) [unit:u1]", "> \(corrected)", layer, PDFQuoteReview.partialLabel),
            ("“\(crop)” [unit:u1]", "“\(reviewed)”", crop, PDFQuoteReview.reviewedLabel)
        ]
        for (literal, shown, raw, label) in layouts {
            let outsideQuote = "\n\n检索时仍可输入 stnne。"
            var calls = 0
            let result = try await ReadingAnswerEngine.run(question: "原书里桥怎么写？", project: project,
                settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
                context: .init(unitID: "u1", page: 1), scope: .page, history: [], memory: nil, memoryEnabled: false,
                documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 3) { _, _, _, _ in
                    calls += 1
                    return .init(message: .init(role: "assistant", content: literal + outsideQuote, refusal: nil,
                        tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
                }
            XCTAssertEqual(calls, 1)
            XCTAssertTrue(result.message.content.hasPrefix(shown), result.message.content)
            XCTAssertTrue(result.message.content.hasSuffix(outsideQuote))
            XCTAssertTrue(result.message.content.contains(label))
            XCTAssertEqual(result.message.content.contains("/scan-review/\(proofID)"), raw == layer)
            XCTAssertEqual(MarkdownReferenceLinks.unitLinks(result.message.content, bookID: project.id).map(\.quote), [raw])
            XCTAssertTrue(result.message.evidence.contains(.init(unitID: "u1", quote: raw)))
        }
        XCTAssertNil(ReadingQuotedCitation.copiedSpelling(in: #"提到“stnne”之后还有别的话。 "#, quote: layer, reviewed: corrected))
        XCTAssertNil(PDFQuoteReview.matchingQuotation(layer, in: project, verified: .init(unitID: "u2", quote: layer), readFragments: { _ in [layer] }))
    }

    func testSelectedAnswerKeepsCurrentSourcePermissionAndStartsAtItsCitation() async throws {
        let quotes = ["The first copy was carried to the house.", "The clerk sent an oral message the next morning."]
        var book = BookProject(id: "letter", title: "Letter", originalName: "letter.pdf", sourceHash: "one",
            units: quotes.enumerated().map { .init(id: "u\($0.offset)", order: $0.offset, chapter: "Dispatch", page: $0.offset + 1, text: $0.element) })
        let proofs = zip(book.units.map(\.id), quotes).map { Evidence(unitID: $0.0, quote: $0.1) }
        let links = proofs.map { proof -> String in
            var url = URLComponents(string: "readingbook://book/letter/unit/\(proof.unitID)")!
            url.queryItems = [.init(name: "quote", value: proof.quote)]
            return url.url!.absoluteString
        }
        let initial = try ReadingPreparedAnswer.freeze(project: book, scope: .book)
        var answer = ChatMessage(role: "assistant", content: "先送了抄件。[第一页](\(links[0]))\n\n又寄了一封信。[第二页](\(links[1]))", evidence: proofs)
        answer.readingContext = initial.chatContext
        book.chats = [answer]
        let focus = try XCTUnwrap(ReadingAnswerFocus(text: "又寄了一封信。", citationLinks: [links[1], links[0] + "#changed"], answer: answer, in: book))
        XCTAssertEqual(focus.evidence, [proofs[1]])
        XCTAssertTrue(focus.recordedQuestion("是递信还是捎话？").contains("又寄了一封信。"))
        var footer = answer
        footer.id = UUID().uuidString
        footer.content = "先后有两次传话。\n\n> 原文“\(quotes[1])”[第二页](\(links[1]))\n\n> 原文“\(quotes[0])”[unit:u0]"
        book.chats.append(footer)
        let both = try XCTUnwrap(ReadingAnswerFocus(text: "先后有两次传话。", citationLinks: [links[1], "readingbook://book/letter/unit/u0"], answer: footer, in: book))
        XCTAssertEqual(both.evidence, [proofs[1], proofs[0]])
        let question = "这一次是信还是捎话？"
        for (page, shouldInclude) in [(1, false), (2, true)] {
            let context = ReadingContext(unitID: book.units[page - 1].id, page: page)
            let prepared = try ReadingPreparedAnswer.freeze(project: book, scope: .page, context: context, answerFocus: focus)
            let result = try await ReadingAnswerEngine.run(question: question, project: book,
                settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
                context: context, scope: .page, history: [], memory: nil, memoryEnabled: false, documentIDs: nil,
                loader: nil, operationLimit: 128_000, remainingRequests: 1, prepared: prepared) { messages, _, _, _ in
                    let payload = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                    XCTAssertTrue(payload.contains("又寄了一封信。"))
                    XCTAssertEqual(payload.contains(quotes[1]), shouldInclude)
                    XCTAssertTrue(payload.contains(question))
                    XCTAssertEqual(payload.contains("先送了抄件。"), false)
                    let reply = shouldInclude ? "是捎话。“\(quotes[1])”[unit:u1]" : "这页只说了抄件。"
                    return .init(message: .init(role: "assistant", content: reply, refusal: nil, tool_calls: nil, reasoning_content: nil),
                        finishReason: "stop", tokenCost: 20)
                }
            XCTAssertEqual(result.message.evidence.contains(proofs[1]), shouldInclude)
        }
        book.chats.removeAll()
        XCTAssertThrowsError(try ReadingPreparedAnswer.freeze(project: book, scope: .book, answerFocus: focus))
    }

    func testSelectedAnswerSupplementSharesOnePageForThisQuestionWithoutAdvancingHistory() async throws {
        let lines = ["The clerk received a copy.", "The intervening report is outside the scope.",
            "The courier returned with a receipt.", "The last note disclosed the result."]
        var book = BookProject(id: "letter", title: "Letter", originalName: "letter.pdf", sourceHash: "one",
            units: lines.enumerated().map { .init(id: "u\($0.offset + 1)", order: $0.offset, chapter: "Dispatch", page: $0.offset + 1, text: $0.element) })
        book.units.insert(.init(id: "u3b", order: 2, chapter: "Dispatch", page: 3, text: "The stamp is legible."), at: 3)
        let current = ReadingContext(sourceHash: book.sourceHash, unitID: "u1", page: 1)
        let all = try ReadingPreparedAnswer.freeze(project: book, scope: .book)
        let next = try ReadingPreparedAnswer.freeze(project: book, scope: .page, context: .init(unitID: "u2", page: 2))
        let proofs = [1, 3, 4].map { Evidence(unitID: "u\($0)", quote: lines[$0 - 1]) }
        let locations = proofs.map { proof -> String in
            var link = URLComponents(string: "readingbook://book/letter/unit/\(proof.unitID)")!
            link.queryItems = [.init(name: "quote", value: proof.quote)]
            return link.url!.absoluteString
        }
        let phrase = "书记员收到文件，信使后来带回回执。"
        var question = ChatMessage(role: "user", content: "过渡段里发生什么？")
        var intermediate = ChatMessage(role: "assistant", content: "这一段只在过去的一次谈话中出现。", evidence: [])
        var answer = ChatMessage(role: "assistant", content: phrase + "\n\n" + locations.map { "[出处](\($0))" }.joined(separator: "\n\n"), evidence: proofs)
        question.conversationMode = .reading; question.answerStyle = .mentor; question.readingContext = next.chatContext
        intermediate.conversationMode = .reading; intermediate.answerStyle = .mentor; intermediate.readingContext = next.chatContext
        answer.conversationMode = .reading; answer.answerStyle = .mentor; answer.readingContext = all.chatContext
        book.chats = [question, intermediate, ChatMessage(role: "user", content: "比较两处。"), answer]
        var focus = try XCTUnwrap(ReadingAnswerFocus(text: phrase, citationLinks: locations, answer: answer, in: book))
        let base = try ReadingPreparedAnswer.freeze(project: book, scope: .page, context: current, answerFocus: focus)
        let choices = focus.sourcesOutside(base.snapshot, in: book)
        XCTAssertEqual(choices.map(\.id), ["page:3", "page:4"])
        XCTAssertEqual(base.snapshot.unitIDs, ["u1"])
        let approved = try XCTUnwrap(choices.first)
        focus.toggleSupplement(approved)
        var workspace = BookWorkspaceMemory(bookID: book.id, sourceHash: book.sourceHash)
        workspace.questionDraft = .init(question: "信使带回了什么？", focus: try XCTUnwrap(focus.bookmark), sentQuestionID: question.id)
        let encoded = try JSONEncoder().encode(workspace)
        var reopened = try JSONDecoder().decode(BookWorkspaceMemory.self, from: encoded).sanitized(bookID: book.id, sourceHash: book.sourceHash)
        reopened.resetLayout()
        XCTAssertEqual(reopened.questionDraft, workspace.questionDraft)
        XCTAssertNil(reopened.sanitized(bookID: "other", sourceHash: book.sourceHash).questionDraft)
        XCTAssertNil(reopened.sanitized(bookID: book.id, sourceHash: "replacement").questionDraft)
        let bookmark = try XCTUnwrap(reopened.questionDraft?.focus)
        let restoredFocus = try XCTUnwrap(bookmark.restore(in: book))
        XCTAssertEqual(restoredFocus.text, phrase)
        XCTAssertTrue(restoredFocus.includesSupplement(approved))
        XCTAssertFalse(restoredFocus.includesSupplement(try XCTUnwrap(choices.last)))
        var edited = book
        edited.chats[3].content += "\n新答复"
        XCTAssertNil(bookmark.restore(in: edited))
        var changed = book
        changed.units[2].text = "A different source passage."
        XCTAssertFalse(try XCTUnwrap(bookmark.restore(in: changed)).includesSupplement(approved))
        let prepared = try ReadingPreparedAnswer.freeze(project: book, scope: .page, context: current, answerFocus: restoredFocus)
        XCTAssertEqual(prepared.baseSnapshot.unitIDs, ["u1"])
        XCTAssertEqual(prepared.snapshot.unitIDs, ["u1", "u3", "u3b"])
        XCTAssertEqual(prepared.chatContext.unitIDs, prepared.snapshot.unitIDs)
        XCTAssertFalse(prepared.history.contains { $0.id == intermediate.id })
        XCTAssertFalse(prepared.snapshot.admits(.init(unitID: "u2", quote: lines[1])))
        XCTAssertFalse(prepared.snapshot.admits(proofs[2]))
        XCTAssertTrue(prepared.snapshot.admits(proofs[1]))
        let result = try await ReadingAnswerEngine.run(question: "信使带回了什么？", project: book,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000), documents: [:],
            context: current, scope: .page, history: prepared.history, memory: nil, memoryEnabled: false, documentIDs: nil,
            loader: nil, operationLimit: 128_000, remainingRequests: 1, prepared: prepared) { messages, _, _, _ in
                let wire = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                XCTAssertTrue(wire.contains(lines[0]) && wire.contains(lines[2]))
                XCTAssertFalse(wire.contains(lines[1]) || wire.contains(lines[3]) || wire.contains(intermediate.content))
                return .init(message: .init(role: "assistant", content: "带回的是回执。“\(lines[2])”[unit:u3]", refusal: nil,
                    tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(result.message.evidence, [proofs[1]])
        focus.toggleSupplement(approved)
        let reset = try ReadingPreparedAnswer.freeze(project: book, scope: .page, context: current, answerFocus: focus)
        XCTAssertEqual(reset.snapshot.scopeFingerprint, base.snapshot.scopeFingerprint)
    }

    func testValidCompoundMarksNeedNoExtraModelRequest() async throws {
        let value = book(); var context = ReadingContext(unitID: "u1", page: 1); context.queryRange = .init(pageStart: 1, pageEnd: 2)
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "解释这两页", project: value, settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128000), documents: [:],
            context: context, scope: .range, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 128000, remainingRequests: 4) { _, _, _, _ in
                requests += 1
                return .init(message: .init(role: "assistant", content: "火起后退向烏林。［unit：u1、unit:u2］", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(requests, 1); XCTAssertEqual(result.message.evidence.map(\.unitID), ["u1", "u2"])
        XCTAssertTrue(result.message.content.contains("[unit:u1][unit:u2]"))
    }
    func testFunctionalRangeCanReadAnUnreadCitationWithoutAWorkspaceAction() async throws {
        let value = book(); var context = ReadingContext(unitID: "u1", page: 1); context.queryRange = .init(pageStart: 1, pageEnd: 2)
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "解释所选范围", project: value,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128000), documents: [:], context: context,
            scope: .range, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
            operationLimit: 128000, remainingRequests: 5, preferences: .init(interaction: .functional)) { messages, tools, _, finalOnly in
                requests += 1
                if requests == 1 {
                    XCTAssertFalse(messages.contains { ($0["content"] as? String)?.contains("火起，曹操退走。") == true })
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
                        .init(id: "read", type: "function", function: .init(name: "source_read", arguments: #"{"id":"u1"}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
                }
                if requests == 3 {
                    XCTAssertFalse(finalOnly)
                    XCTAssertTrue(tools.contains { ($0["function"] as? [String: Any])?["name"] as? String == "source_read" })
                    let text = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                    XCTAssertTrue(text.contains("火起，曹操退走。")); XCTAssertFalse(text.contains("后文秘密"))
                    XCTAssertTrue(text.contains("本轮仍可读取但尚未提供的出处ID为u2"))
                    return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
                        .init(id: "read-second", type: "function", function: .init(name: "source_read", arguments: #"{"id":"u2"}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
                }
                return .init(message: .init(role: "assistant", content: "火起后退走。[unit:u1][unit:u2]", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(requests, 4); XCTAssertEqual(result.message.evidence.map(\.unitID), ["u1", "u2"])
    }
    func testToolReadCorrectionStillHonorsTaskRequestLimit() async throws {
        let value = book(); var context = ReadingContext(unitID: "u1", page: 1); context.queryRange = .init(pageStart: 1, pageEnd: 2)
        var requests = 0
        do {
            _ = try await ReadingAnswerEngine.run(question: "解释所选范围", project: value,
                settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128000), documents: [:], context: context,
                scope: .range, history: [], memory: nil, memoryEnabled: false, documentIDs: nil, loader: nil,
                operationLimit: 128000, remainingRequests: 2, preferences: .init(interaction: .functional)) { _, _, _, _ in
                    requests += 1
                    if requests == 1 {
                        return .init(message: .init(role: "assistant", content: nil, refusal: nil, tool_calls: [
                            .init(id: "read", type: "function", function: .init(name: "source_read", arguments: #"{"id":"u1"}"#))], reasoning_content: nil), finishReason: "tool_calls", tokenCost: 20)
                    }
                    return .init(message: .init(role: "assistant", content: "未提供的正文。[unit:u2]", refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)
                }
            XCTFail("Request budget must not be bypassed for a correction")
        } catch { XCTAssertTrue(error.localizedDescription.contains("引用")) }
        XCTAssertEqual(requests, 2)
    }
}
