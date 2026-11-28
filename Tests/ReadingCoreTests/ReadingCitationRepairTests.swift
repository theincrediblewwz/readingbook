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
        XCTAssertTrue(rendered.contains("[第 14 页 · 行 7–8](readingbook:"))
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
