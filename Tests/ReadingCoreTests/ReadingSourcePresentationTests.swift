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

    func testMentorGuidesInterpretationWithoutRepeatingThePassageOrReadingBeyondTheSelection() async throws {
        let first = "The signal tower stands half a league below the bridge;"
        let next = "the survey traces the bank downstream from the bridge pier."
        let passage = first + "\n" + next
        let padding = String(repeating: "A familiar description of the valley precedes the survey. ", count: 7)
        let text = padding + passage + "\nHundreds of private records were prepared outside the selection."
        let value = book(text)
        var requests = 0
        let result = try await ReadingAnswerEngine.run(question: "信号塔在桥的什么方位？", project: value,
            settings: .init(model: "offline", maxOutputTokens: 512, contextWindowTokens: 128_000),
            documents: [:], context: .init(unitID: value.units[0].id, selectedText: padding + passage, page: 104),
            scope: .selection, history: [], memory: nil, memoryEnabled: false,
            documentIDs: nil, loader: nil, operationLimit: 128_000, remainingRequests: 3) { messages, _, _, _ in
                requests += 1
                let contents = messages.compactMap { $0["content"] as? String }
                XCTAssertEqual(contents.filter { $0.contains(passage) }.count, 1)
                XCTAssertTrue(contents.first?.contains(ReadingModelInstructions.interpretingSource) == true)
                XCTAssertFalse(contents.joined().contains("private records"))
                XCTAssertFalse(contents.joined().contains("后文秘密"))
                let answer = "信号塔在桥的下游半里格。原句：“\(first)”[unit:unit-000001]"
                return .init(message: .init(role: "assistant", content: answer, refusal: nil, tool_calls: nil, reasoning_content: nil),
                             finishReason: "stop", tokenCost: 20)
            }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(result.message.evidence, [.init(unitID: value.units[0].id, quote: first)])
    }

    func testPDFCitationShowsObservedPrintNumberAndKeepsPhysicalNavigation() async throws {
        let text = "The second page describes a narrow valley."
        let units = [
            SourceUnit(id: "first", order: 0, chapter: "Notes", page: 23, lineEnd: 2, text: "6 JOURNAL OF THE EXPEDITION\nThe party entered the foothills."),
            SourceUnit(id: "second", order: 1, chapter: "Notes", page: 24, lineEnd: 2, text: "NARROW VALLEY. 7\n" + text),
            SourceUnit(id: "third", order: 2, chapter: "Notes", page: 25, lineEnd: 2, text: "8 JOURNAL OF THE EXPEDITION\nPrivate neighboring passage."),
            SourceUnit(id: "plate", order: 3, chapter: "Notes", page: 26, text: "Figure 12. Sketch of a bridge."),
            SourceUnit(id: "restart", order: 4, chapter: "Appendix", page: 27, lineEnd: 2, text: "Data source\n1"),
            SourceUnit(id: "restart-next", order: 5, chapter: "Appendix", page: 28, lineEnd: 2, text: "Data source\n2"),
            SourceUnit(id: "restart-last", order: 6, chapter: "Appendix", page: 29, lineEnd: 2, text: "Data source\n3")
        ]
        let project = BookProject(id: "pdf-locators", title: "Notes", originalName: "notes.pdf", sourceHash: "original", units: units)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: project, context: .init(unitID: "second", page: 24))
        let label = "PDF 第 24 页（印刷第 7 页）"
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: project)
        XCTAssertEqual(snapshot.sourceSlice(id: "second")?.pdfPageLabel, label)
        let payload = try XCTUnwrap(session.initialSource(maximumBytes: 3_000))
        let wire = try session.modelSourceText(payload)
        XCTAssertTrue(wire.contains("[unit:second]｜" + label)); XCTAssertFalse(wire.contains("Private neighboring passage"))
        let located = try await session.execute(name: "source_locate", arguments: ["ids": ["second"]], maximumBytes: 700)
        XCTAssertTrue(located.contains(label))
        let read = try await session.execute(name: "source_read", arguments: ["id": "PDF 第 24 页"], maximumBytes: 900)
        XCTAssertTrue(try session.modelSourceReadText(read).contains(label))
        do {
            _ = try await session.execute(name: "source_read", arguments: ["id": "印刷第 7 页"], maximumBytes: 900)
            XCTFail("A printed folio is not a source identity")
        } catch { XCTAssertTrue(error.localizedDescription.contains("冻结范围")) }

        let rendered = MarkdownReferenceLinks.render("[unit:second] [unit:plate] [unit:restart]", bookID: project.id, project: project)
        XCTAssertEqual(rendered, "[\(label)](readingbook://book/pdf-locators/unit/second) [PDF 第 26 页](readingbook://book/pdf-locators/unit/plate) [PDF 第 27 页（印刷第 1 页）](readingbook://book/pdf-locators/unit/restart)")
        let quote = Evidence(unitID: "second", quote: text)
        try session.retainAnswerQuote(quote)
        let mark = try XCTUnwrap(session.answerQuoteMarker(for: quote))
        let exact = session.renderAnswerQuotes(mark)
        XCTAssertTrue(exact.contains(label + " · 行 2"))
        XCTAssertTrue(exact.contains("readingbook://book/pdf-locators/unit/second?quote="))
        XCTAssertEqual(session.renderAnswerQuotes(mark + "（" + label + " · 行 2）"), exact)
        XCTAssertTrue(session.renderAnswerQuotes(mark + "（印刷第7页）").hasSuffix("（印刷第7页）"))
        let legacy = "[第 24 页 · 行 2](readingbook://book/pdf-locators/unit/second?quote=narrow)"
        let custom = "[摘引见纸本](readingbook://book/pdf-locators/unit/second?quote=narrow)"
        let otherBook = "[第 24 页](readingbook://book/unknown/unit/second)"
        XCTAssertEqual(MarkdownReferenceLinks.render(legacy + " " + custom + " " + otherBook, bookID: project.id, project: project),
            "[\(label) · 行 2](readingbook://book/pdf-locators/unit/second?quote=narrow) " + custom + " " + otherBook)
        XCTAssertEqual(MarkdownReferenceLinks.render("\u{60}" + legacy + "\u{60}", bookID: project.id, project: project),
            "\u{60}" + legacy + "\u{60}")
    }

    func testPDFAnswerCoalescesMatchingPageHeadingsWithTheSameLinesSourceLink() throws {
        let project = BookProject(id: "scan", title: "Journal", originalName: "journal.pdf", sourceHash: "scan", units:
            (29...31).map { page in
                .init(id: "page-\(page)", order: page, chapter: "Journey", page: page, lineEnd: 2,
                      text: "\(page - 16) JOURNAL OF THE EXPEDITION\nThe boat reached the next narrow passage.")
            })
        var context = ReadingContext(unitID: "page-30", page: 30)
        context.queryRange = .init(pageStart: 29, pageEnd: 31)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .range, in: project, context: context)
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: project)
        _ = try session.initialSource(maximumBytes: 4_000)
        let proof = Evidence(unitID: "page-30", quote: "The boat reached the next narrow passage.")
        try session.retainAnswerQuote(proof)
        let mark = try XCTUnwrap(session.answerQuoteMarker(for: proof))
        let prefix = "- **第 30 页（PDF 第 30 页 / 印刷第 14 页）**："
        let answer = session.renderAnswerQuotes(prefix + "船抵达下一处窄道 " + mark)
        XCTAssertTrue(answer.hasPrefix("- 船抵达下一处窄道 "))
        XCTAssertTrue(answer.contains("[PDF 第 30 页（印刷第 14 页） · 行 2]("))
        XCTAssertTrue(answer.contains("/unit/page-30?quote="))
        XCTAssertTrue(session.renderAnswerQuotes("1. PDF第30頁：路线见 [unit:page-30]").hasPrefix("1. 路线见 "))
        XCTAssertTrue(session.renderAnswerQuotes(prefix + "比较两页 [unit:page-30] [unit:page-31]").hasPrefix(prefix))
        XCTAssertTrue(session.renderAnswerQuotes("- **第30页（印刷第25页）**：路线见 [unit:page-30]").contains("印刷第25页"))
        XCTAssertTrue(session.renderAnswerQuotes(prefix + " [unit:page-30]").hasPrefix(prefix))
        let code = "```md\n" + prefix + "路线见 [unit:page-30]\n```"
        XCTAssertEqual(session.renderAnswerQuotes(code), code)
        let separate = "PDF 第 30 页对应印刷第 14 页。\n\n第 29 页：仍在第一处 [unit:page-30]"
        XCTAssertEqual(session.renderAnswerQuotes(separate), separate)
    }

    #if os(macOS)
    func testPDFVisualWordComparisonNeedsContextAndAnEntireQuotedWord() throws {
        let text = "We saw a narow passage through hills."
        let read = "We saw a narrow passage through hills."
        func match(_ fragment: String, visual: String = read) -> [String]? {
            PDFQuoteVisualReview.alignedWords(from: visual, with: text, quoted: (text as NSString).range(of: fragment))
        }
        XCTAssertEqual(match("a narow passage"), ["a", "narrow", "passage"])
        XCTAssertNil(match("row passage"))
        XCTAssertNil(match("narow passage", visual: "We passed a winding gully through hills."))
        XCTAssertNil(match("narow passage", visual: "We saw a narrow passage through the hills."))
        let han = "寻其故道而东行"
        let segment = (han as NSString).range(of: "故道而东")
        XCTAssertEqual(PDFQuoteVisualReview.alignedWords(from: "寻其古道而东行", with: han, quoted: segment),
                       ["古", "道", "而", "东"])
        XCTAssertEqual(PDFQuoteVisualReview.alignedWords(from: text, with: text, quoted: (text as NSString).range(of: "narow")), ["narow"])
    }
    #endif

    func testPDFPrintLabelWithholdsConflictingMarginsAndNonFolioNumbers() {
        let ambiguous = (21...23).map { page in
            SourceUnit(id: "a-\(page)", order: page, chapter: "Reports", page: page, lineEnd: 3,
                       text: "\(page - 10)\nCollected by the team.\n\(page + 5)")
        }
        let body = (24...26).map { page in
            SourceUnit(id: "b-\(page)", order: page, chapter: "Reports", page: page, lineEnd: 3,
                       text: "Figure \(page - 10)\n\(page + 3)\nThe measurement is provisional.")
        }
        let isolated = SourceUnit(id: "c", order: 27, chapter: "Reports", page: 27, lineEnd: 2, text: "9\nAnother chapter.")
        var pages = PDFCitationPages(units: ambiguous + body + [isolated])
        for page in 21...27 { XCTAssertEqual(pages.label(for: page), "PDF 第 \(page) 页") }
    }

    func testPDFReadImageActionRequiresAPendingExactCitationInAnExistingAnswer() throws {
        let quote = "The source reads here."
        let proof = Evidence(unitID: "p", quote: quote)
        let link = "readingbook://book/scan/unit/p?quote=The%20source%20reads%20here."
        let citation = "[PDF 第 1 页 · 扫描转录待核](\(link))"
        let answer = ChatMessage(id: "saved", role: "assistant", content: citation + "\n\n```md\n" + citation + "\n```", evidence: [proof])
        var book = BookProject(id: "scan", title: "Scan", originalName: "notes.pdf", sourceHash: "source",
                               units: [.init(id: "p", order: 0, chapter: "Notes", page: 1, text: quote)])
        book.chats = [answer]
        let displayed = PDFQuoteReview.presentingActions(in: answer, book: book)
        XCTAssertEqual(displayed.components(separatedBy: "[读图复核]").count, 2)
        let raw = try XCTUnwrap(displayed.range(of: "readingbook://book/scan/quote-review/saved?proof="))
        let action = try XCTUnwrap(URL(string: String(displayed[raw.lowerBound...].prefix { $0 != ")" })))
        let target = try XCTUnwrap(PDFQuoteReview.resolve(action, in: book))
        XCTAssertEqual(target.evidence, proof)
        XCTAssertEqual(target.sourceLink.absoluteString, link)
        XCTAssertEqual(PDFQuoteReview.target(forSourceLink: target.sourceLink, in: book), target)
        XCTAssertNil(PDFQuoteReview.target(forSourceLink: try XCTUnwrap(URL(string: "readingbook://book/scan/unit/p")), in: book))
        var user = answer; user.role = "user"
        XCTAssertEqual(PDFQuoteReview.presentingActions(in: user, book: book), user.content)
        var uncited = answer; uncited.evidence = []
        XCTAssertEqual(PDFQuoteReview.presentingActions(in: uncited, book: book), uncited.content)
        book.pdfQuoteReviews = [.init(proofID: target.proofID, sourceHash: target.sourceHash, model: "vision", lines: ["The source reads here."], createdAt: .now)]
        XCTAssertTrue(PDFQuoteReview.presentingActions(in: answer, book: book).contains("[查看读图复核]"))
        XCTAssertEqual(book.chats[0].content, answer.content)
        book.chats = []
        XCTAssertNil(PDFQuoteReview.resolve(action, in: book))
        XCTAssertNil(PDFQuoteReview.target(forSourceLink: target.sourceLink, in: book))
    }

    func testPDFQuoteReviewRejectsExtraLinesAndKeepsUnreadableText() throws {
        let sourceLink = try XCTUnwrap(URL(string: "readingbook://book/scan/unit/p"))
        let target = PDFQuoteReviewTarget(messageID: "q", bookID: "scan", sourceHash: "source", page: 2,
            proofID: try BookImporter.sha256(Data(sourceLink.absoluteString.utf8)), evidence: .init(unitID: "p", quote: "The original OCR text."),
            sourceLink: sourceLink)
        let crop = PDFQuoteReviewCrop(png: Data([1]), target: target, lineCount: 2)
        func provider(_ content: String, finish: String = "stop") -> ProviderClient.Result {
            .init(message: .init(role: "assistant", content: content, refusal: nil, tool_calls: nil, reasoning_content: nil),
                  finishReason: finish, tokenCost: 20)
        }
        let result = try PDFQuoteReview.decode(provider(#"{"lines":["文字","[看不清]"]}"#), crop: crop, model: "vision")
        XCTAssertTrue(result.hasUnreadableText)
        XCTAssertEqual(result.proofID, target.proofID)
        XCTAssertEqual(result.lines, ["文字", "[看不清]"])
        XCTAssertThrowsError(try PDFQuoteReview.decode(provider(#"{"lines":["多出来的一整行"]}"#), crop: crop, model: "vision"))
        XCTAssertThrowsError(try PDFQuoteReview.decode(provider(#"{"lines":["A","B"]}"#, finish: "length"), crop: crop, model: "vision"))
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: crop.messages()), as: UTF8.self)
        XCTAssertTrue(encoded.contains("image_url"))
        XCTAssertFalse(encoded.contains(target.evidence.quote))
    }

    func testSavedQuoteCanOpenAfterItsConversationIsRemovedAndAfterImport() throws {
        let quote = "One unchanged line."
        var project = BookProject(title: "Scan", originalName: "source.pdf", sourceHash: "source",
            units: [.init(id: "p", order: 0, chapter: "Scan", page: 8, text: quote)])
        let url = try XCTUnwrap(URL(string: "readingbook://book/\(project.id)/unit/p?quote=One%20unchanged%20line."))
        let evidence = Evidence(unitID: "p", quote: quote)
        let source = PDFReviewSource.quote(page: 8, link: url, evidence: evidence)
        let proofID = try source.proofID()
        let answer = ChatMessage(id: "receipt", role: "assistant",
            content: "[PDF 第 8 页 · 扫描转录待核](\(url))", evidence: [evidence])
        project.chats = [answer]
        project.pdfQuoteReviews = [.init(proofID: proofID, sourceHash: project.sourceHash,
            model: "vision", lines: [quote], createdAt: .now, source: source)]
        let archive = try SavedAnswerComposition.build(project: project, parts: [.init(answer: answer)])
        XCTAssertTrue(archive.markdown.contains("/scan-review/\(proofID)"))
        project.chats = []
        project.id = UUID().uuidString
        let archiveReview = try XCTUnwrap(PDFQuoteReview.saved(proofID: proofID, in: project))
        guard case .quote(_, let rebased, _) = archiveReview.source else { return XCTFail("Missing the reply-independent quote location.") }
        XCTAssertEqual(rebased.pathComponents[1], project.id)
        XCTAssertEqual(rebased.query, url.query)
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
