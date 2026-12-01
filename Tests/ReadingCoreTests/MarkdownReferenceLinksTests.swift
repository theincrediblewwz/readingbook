import Foundation
import XCTest
@testable import ReadingCore

final class MarkdownReferenceLinksTests: XCTestCase {
    func testEditedListReplyUsesVisibleNamesAndOnlyLinksEventsWithScopedEvidence() async throws {
        let quotation = "翌日，考察队到达渡口。"
        let page = String(repeating: "前文记载其他经过。", count: 24) + quotation + "他们随后找来一条船。"
        let units: [SourceUnit] = [.init(id: "inside", order: 0, chapter: "启程", page: 7, text: page),
                                   .init(id: "outside", order: 1, chapter: "返回", page: 8, text: "抵达山脚。")]
        var book = BookProject(title: "考察记", originalName: "book.txt", sourceHash: "fixture", units: units)
        book.events = [.init(id: "crossing", name: "到达渡口", evidence: [.init(unitID: "inside", quote: quotation)]),
                       .init(id: "boundary", name: "抵达山脚", evidence: [.init(unitID: "outside", quote: "抵达山脚。")]),
                       .init(id: "transport", name: "找到渡船", evidence: [.init(unitID: "inside", quote: page)])]
        let context = ReadingContext(unitID: "inside")
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .page, in: book, context: context)
        let composition = CompositionDefinition(sources: [.init(id: "s_hidden", collection: .events)],
            parts: [.init(id: "list-hidden", primitive: .objectList, sourceID: "s_hidden", title: "沿途记录")],
            layout: [.init(id: "frame-hidden", kind: .part, partID: "list-hidden")], rootID: "frame-hidden")
        book.views = [.init(id: "workbench", title: "行程", kind: .cards, composition: composition)]
        let host = ReadingHostToolAccess(viewActions: [], performViewAction: { _, _ in Data() },
            initialWorkbenchContents: .init(bookID: book.id, sourceHash: book.sourceHash, rendererID: "workbench", parts: []))
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:],
                                          project: book, hostTools: host)
        let receipt: [String: Any] = [
            "viewID": "workbench",
            "opened": true,
            "ok": true,
            "layoutAdjusted": true,
            "compositionParts": ["parts": [["id": "list-hidden", "title": "沿途记录"]]],
            "savedDisplayFields": ["basis": "canonical_display_settings",
                "layout": [["nodeID": "frame-hidden", "partID": "list-hidden", "dock": "topTrailing", "panels": ["沿途记录"]]],
                "bindings": [["partID": "list-hidden", "title": "沿途记录", "sourceID": "s_hidden", "sameSourcePanels": ["行程"]]]],
            "boundContent": ["parts": [["partID": "list-hidden", "filteredEvents": [
                ["eventID": "crossing", "title": "到达渡口"], ["eventID": "boundary", "title": "抵达山脚"],
                ["eventID": "transport", "title": "找到渡船"]]]]]
        ]
        let reply = try XCTUnwrap(ReadingEditedWorkbenchReply(receipt: receipt, session: session))
        let conflict: [String: Any] = ["viewID": "workbench", "kind": "component_reader_conflict", "targetID": "frame-hidden",
            "targetName": "沿途记录", "field": "fraction", "status": "reader_value_kept",
            "readerChangeTiming": "after_question_started", "currentValue": 0.47, "requestedValue": 0.4]
        var foreign = conflict
        foreign["viewID"] = "another-workbench"
        foreign["currentValue"] = 0.52
        try session.recordHostReceipt(session.json(["ok": false, "viewID": "workbench", "argumentIssues": [foreign, conflict]]), tool: "component_show")
        try session.recordHostReceipt(session.json(receipt), tool: "component_show")
        XCTAssertTrue(session.focusesCompletionOnLayout())
        let recorded = try await session.taskCompletionFacts(focused: true)
        let facts = try XCTUnwrap(recorded)
        let review = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(facts.utf8)) as? [String: Any])
        let reviewedView = try XCTUnwrap(review["lastOpenedView"] as? [String: Any])
        let links = try XCTUnwrap(reviewedView["hostEventLinks"] as? [[String: String]])
        XCTAssertEqual(links, reply.originalLinkFacts)
        XCTAssertEqual(links.compactMap { $0["eventID"] }, ["crossing", "transport"])
        XCTAssertEqual(links.compactMap { $0["precision"] }, ["quotation", "unit"])
        let conflicts = try XCTUnwrap(reviewedView["readerConflicts"] as? [[String: Any]])
        XCTAssertEqual(conflicts.count, 1)
        XCTAssertEqual(conflicts.first?["currentValue"] as? Double, 0.47)
        XCTAssertEqual(conflicts.first?["requestedValue"] as? Double, 0.4)
        XCTAssertEqual(conflicts.first?["status"] as? String, "reader_value_kept")
        XCTAssertEqual(conflicts.first?["readerChangeTiming"] as? String, "after_question_started")
        let reviewMessages = ReadingTaskCompletionReview.messages(question: "把沿途记录设为 40%。", facts: facts, focused: true)
        XCTAssertTrue((reviewMessages[0]["content"] as? String)?.contains("本次验收必须应用较晚的读者保存") == true)
        XCTAssertTrue((reviewMessages[1]["content"] as? String)?.contains("受保护字段以readerConflicts为准") == true)
        let tick = String(UnicodeScalar(96)!)
        var answer = ChatMessage(id: "answer", role: "assistant",
            content: "> 到达渡口，保留原样。\n\n\(tick)frame-hidden\(tick)挪到topTrailing，改用s_hidden。到达渡口、找到渡船，然后[抵达山脚](event:boundary)。")
        ReadingWorkbenchAnswerContext.bindLinks(in: &answer, snapshot: snapshot, context: context, observed: nil, confirmed: nil, edited: reply)
        XCTAssertTrue(answer.content.hasPrefix("> 到达渡口，保留原样。\n\n「沿途记录」挪到右上，改用「行程」所用资料。"))
        XCTAssertTrue(answer.content.contains("[到达渡口](readingbook://book/\(book.id)/event/crossing?answer=answer)"))
        XCTAssertTrue(answer.content.contains("(readingbook://book/\(book.id)/unit/inside?quote="))
        XCTAssertTrue(answer.content.contains("(readingbook://book/\(book.id)/event/transport?answer=answer) · [第 7 页](readingbook://book/\(book.id)/unit/inside)"))
        XCTAssertTrue(answer.content.hasSuffix("，然后抵达山脚。"))
        XCTAssertEqual(answer.eventNavigation?.eventPanels, ["crossing": "list-hidden", "transport": "list-hidden"])
        XCTAssertEqual(answer.eventNavigation?.eventIDs, ["crossing", "transport"])
    }

    func testAnswerDateLinksKeepTrustedLabelAndMarkdownBoundaries() {
        let raw = "可看推测 · [草稿写的日期](date:burial)，[无出处](date:outside)及`[样例](date:burial)`。"
        let result = MarkdownReferenceLinks.bindAnswerEventLinks(raw, dateDestination: { id in
            id == "burial" ? ("推测 · 甘露5年4月—6月", "readingbook://book/work/date/burial?answer=one") : nil
        }) { _ in nil }
        XCTAssertEqual(result, "可看[推测 · 甘露5年4月—6月](readingbook://book/work/date/burial?answer=one)，无出处及`[样例](date:burial)`。")
    }

    func testCitationURLAliasesRenderAndKeepSharedCompactNumbering() {
        let source = "[甲](doc:a) [乙](doc:b) [再看甲](doc:a) [前页](unit:u) [旧回答](message:m)"
        let normalized = MarkdownReferenceLinks.normalizedCitationURLs(source)
        XCTAssertEqual(normalized, "甲 [doc:a] 乙 [doc:b] 再看甲 [doc:a] 前页 [unit:u] 旧回答 [message:m]")
        let result = MarkdownReferenceLinks.render(source, bookID: "b", compact: true)
        XCTAssertEqual(result.components(separatedBy: "[1](readingbook://book/b/document/a ").count - 1, 2)
        XCTAssertTrue(result.contains("[2](readingbook://book/b/document/b "))
        XCTAssertTrue(result.contains("[3](readingbook://book/b/message/m "))
        XCTAssertTrue(result.contains("readingbook://book/b/unit/u"))
    }
    func testCitationURLAliasesPreserveCodeMathImagesExternalLinksAndExactIDs() {
        let source = "`[x](doc:a)`\n```text\n[x](doc:a)\n```\n$[x](doc:a)$\n![x](doc:a)\n[x](https://example.test/doc:a)\n[x](doc:a/b)\n[x](doc:a?x=y)"
        XCTAssertEqual(MarkdownReferenceLinks.normalizedCitationURLs(source), source)
        XCTAssertEqual(MarkdownReferenceLinks.render(source, bookID: "b"), source)
        XCTAssertEqual(MarkdownReferenceLinks.normalizedCitationURLs("[x](doc:Exact-ID_7.2)"), "x [doc:Exact-ID_7.2]")
    }

    func testConfirmedTitleUsesAnOrdinaryOccurrenceAfterReview() {
        let title = "沔阳进位汉中王"
        let destination = "readingbook://book/b/event/e?answer=a"
        let untouched = "> \(title)\n\n" + String(UnicodeScalar(96)!) + title + String(UnicodeScalar(96)!) + "\n\n"
        let prose = "\(title)，然后续看\(title)。"
        XCTAssertEqual(MarkdownReferenceLinks.bindFirstEventTitle(untouched + prose, title: title, destination: destination),
                       untouched + "[\(title)](\(destination))，然后续看\(title)。")
    }
    func testCompactReferencesReuseNumbersWithoutReplacingReadablePageOrAuthoredLinks() {
        let source = "甲[doc:a]，乙[doc:b]，又见[doc:a]与[message:a]、[unit:u]。保留[自己的名字](readingbook://book/b/document/a)。"
        let value = MarkdownReferenceLinks.render(source, bookID: "b", compact: true, labelForReference: { kind,id in kind == "unit" ? "第 104 页" : "完整标题 " + id })
        XCTAssertEqual(value.components(separatedBy: "[1](readingbook://book/b/document/a ").count - 1, 2)
        XCTAssertTrue(value.contains("[2](readingbook://book/b/document/b "))
        XCTAssertTrue(value.contains("[3](readingbook://book/b/message/a "))
        XCTAssertTrue(value.contains("[第 104 页](readingbook://book/b/unit/u)"))
        XCTAssertTrue(value.contains("[自己的名字](readingbook://book/b/document/a)"))
        XCTAssertTrue(value.contains("readingbook-citation:笔记：完整标题 a"))
    }
    func testCompactReferenceNumberingIgnoresCodeMathDefinitionsAndEscapedText() {
        let source = "`[doc:a]` $[doc:b]$ \\[doc:c]\n\n[doc:d]\n\n[doc:d]: https://example.test\n\n[doc:e] [doc:e]"
        let value = MarkdownReferenceLinks.render(source, bookID: "b", compact: true)
        XCTAssertTrue(value.contains("`[doc:a]` $[doc:b]$ \\[doc:c]"))
        XCTAssertTrue(value.contains("[doc:d]\n\n[doc:d]: https://example.test"))
        XCTAssertEqual(value.components(separatedBy: "[1](readingbook://book/b/document/e ").count - 1, 2)
        XCTAssertFalse(value.contains("[2]("))
    }
    func testCompactTitlesEscapeQuotesBackslashesAndNewlinesWithoutNewDestinations() {
        let title = "\" \\ [别的](https://evil.test)\n🙂e\u{301}"
        let value = MarkdownReferenceLinks.render("[doc:a]", bookID: "b", compact: true, labelForReference: { _,_ in title })
        XCTAssertTrue(value.hasPrefix("[1](readingbook://book/b/document/a \"readingbook-citation:笔记：\\\" \\\\ "))
        XCTAssertFalse(value.contains("\n"))
        XCTAssertTrue(value.hasSuffix("🙂e\u{301}\")"))
        XCTAssertEqual(MarkdownReferenceLinks.render("[doc:a]", bookID: "", compact: true), "[doc:a]")
    }
    func testCompactProjectReferencesKeepFirstTitleAndRawSavedAnswerBytes() throws {
        var project = BookProject(title: "引用", originalName: "book.txt", sourceHash: "fixture", units: [])
        project.documents = [.init(id: "note", title: "首个完整标题"), .init(id: "note", title: "重复身份的第二标题")]
        project.chats = [.init(id: "reply", role: "assistant", content: "正文[doc:note]和[doc:note]。")]
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(project)
        let value = MarkdownReferenceLinks.render(project.chats[0].content, bookID: project.id, project: project, compact: true)
        XCTAssertTrue(value.contains("首个完整标题")); XCTAssertFalse(value.contains("重复身份的第二标题"))
        XCTAssertEqual(try encoder.encode(project), before)
        XCTAssertTrue(MarkdownReferenceLinks.render(project.chats[0].content, bookID: project.id, project: project).contains("[首个完整标题]"), "Readable mode remains available to exports and plain note previews")
    }
    func testIndexedBacktickClosersMatchLegacySearchAtReachableBoundaries() {
        func legacy(_ bytes: [UInt8], from start: Int, count: Int) -> Int? {
            var cursor = start
            while cursor < bytes.count {
                if bytes[cursor] == 96 {
                    let first = cursor
                    while cursor < bytes.count, bytes[cursor] == 96 { cursor += 1 }
                    if cursor - first == count { return cursor }
                } else { cursor += 1 }
            }
            return nil
        }
        var seed: UInt64 = 0x9b27_6f41_a35c_082d
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 32) % UInt64(bound))
        }
        let literal: [UInt8] = [92, 10, 13, 32, 36, 126, 91, 93, 40, 41, 120]
        for sample in 0..<24 {
            var bytes: [UInt8] = []
            for _ in 0..<40 {
                if next(3) == 0 { bytes += Array(repeating: 96, count: next(8) + 1) }
                else { bytes.append(literal[next(literal.count)]) }
            }
            let index = MarkdownReferenceLinks.BacktickCloserIndex(bytes)
            for start in 0...bytes.count {
                // The actual callers have consumed the whole opener suffix,
                // so their query can never begin inside a maximal tick run.
                if start > 0, start < bytes.count, bytes[start - 1] == 96, bytes[start] == 96 { continue }
                for count in 1...10 {
                    XCTAssertEqual(index.end(from: start, count: count), legacy(bytes, from: start, count: count),
                        "sample=\(sample), start=\(start), width=\(count)")
                }
            }
        }
    }
    func testManyDistinctUnclosedBacktickWidthsKeepTheFinalReference() {
        let source = (1...384).map { "text " + String(repeating: "`", count: $0) + " " }.joined() + "[doc:yes]"
        XCTAssertEqual(MarkdownReferenceLinks.render(source, bookID: "b"),
            source.replacingOccurrences(of: "[doc:yes]", with: "[笔记](readingbook://book/b/document/yes)"))
    }
    func testBacktickIndexKeepsEscapedOpenersAndLiteralBackslashClosers() {
        for source in ["\\``[doc:inside]` [doc:yes]", "`[doc:inside]\\` [doc:yes]",
                       "text ```[doc:inside]\n\\``` [doc:yes]"] {
            XCTAssertEqual(MarkdownReferenceLinks.render(source, bookID: "b"),
                source.replacingOccurrences(of: "[doc:yes]", with: "[笔记](readingbook://book/b/document/yes)"))
        }
    }
    func testOnlyActualShorthandBecomesNavigation() {
        let result = MarkdownReferenceLinks.render("中文 [unit:page-1] 与 [doc:my.note]。", bookID: "book-a")
        XCTAssertEqual(result, "中文 [原文](readingbook://book/book-a/unit/page-1) 与 [笔记](readingbook://book/book-a/document/my.note)。")
        XCTAssertEqual(MarkdownReferenceLinks.render("[doc:x]", bookID: ""), "[doc:x]")
    }
    func testCodeFencesInlineCodeAndEscapedMarkersStayLiteral() {
        let source = "`[doc:a]` 与 ``代码 `[unit:b]` ``\n```markdown\n[doc:c]\n```\n> ~~~\n> [unit:d]\n> ~~~\n    [doc:e]\n\\[doc:f]\n[unit:real]"
        let result = MarkdownReferenceLinks.render(source, bookID: "b")
        XCTAssertEqual(result, source.replacingOccurrences(of: "[unit:real]", with: "[原文](readingbook://book/b/unit/real)"))
    }
    func testExistingLinksImagesDestinationsAndDefinitionsDoNotBecomeNestedLinks() {
        let source = "[doc:label](https://example.test/[doc:destination])\n![unit:alt](images/[doc:filename].png)\n[label][doc:reference]\n[ref]: https://example.test/[unit:path]\n<https://example.test/[doc:literal]>"
        XCTAssertEqual(MarkdownReferenceLinks.render(source, bookID: "b"), source)
    }
    func testMathDelimitersAndUnicodeRemainByteFaithful() {
        let source = "$\\text{[doc:a]}$\n$$\n[unit:b] + x\n$$\n\\([doc:c]\\) 与 \\[[unit:d]\\]\n中文🙂 [doc:yes]"
        XCTAssertEqual(MarkdownReferenceLinks.render(source, bookID: "b"), source.replacingOccurrences(of: "[doc:yes]", with: "[笔记](readingbook://book/b/document/yes)"))
    }
    func testManyUnclosedMathOpenersLeaveTextAndFollowingReferencesIntact() {
        for opener in [#"\(x "#, #"\[x "#] {
            let source = String(repeating: opener, count: 20_000) + "中文🙂 [doc:yes]"
            let expected = source.replacingOccurrences(of: "[doc:yes]", with: "[笔记](readingbook://book/b/document/yes)")
            XCTAssertEqual(MarkdownReferenceLinks.render(source, bookID: "b"), expected)
        }
    }
    func testIndexedMathClosersKeepBackslashPairAndCodeSemantics() {
        let mathSources = [
            #"\([doc:inside]\\) [doc:also-inside] \) [doc:yes]"#,
            #"\[[doc:inside]\\] [doc:also-inside] \] [doc:yes]"#,
            #"\([doc:inside]\\\) [doc:yes]"#,
            #"\[[doc:inside]\\\] [doc:yes]"#,
            "`\\([doc:code]\\)` 与 \\([doc:math]\\) [doc:yes]",
            "```\n\\([doc:code]\\)\n```\n\\[[doc:math]\\]\n[doc:yes]"
        ]
        for source in mathSources {
            XCTAssertEqual(MarkdownReferenceLinks.render(source, bookID: "b"),
                source.replacingOccurrences(of: "[doc:yes]", with: "[笔记](readingbook://book/b/document/yes)"))
        }
        for source in [#"\\([doc:open] \) [doc:yes]"#, #"\([doc:open]\\) [doc:yes]"#] {
            let expected = source.replacingOccurrences(of: "[doc:open]", with: "[笔记](readingbook://book/b/document/open)")
                .replacingOccurrences(of: "[doc:yes]", with: "[笔记](readingbook://book/b/document/yes)")
            XCTAssertEqual(MarkdownReferenceLinks.render(source, bookID: "b"), expected)
        }
    }
    func testShortcutLinksCodeInLabelsAndListFencesMatchTheRealMarkdownParser() {
        let sources = [
            "[doc:x]\n\n[doc:x]: https://example.test/a",
            "[see `[`](https://example.test/[doc:x])",
            "- ~~~\n  [doc:x]\n  ~~~",
            "`[doc:x]\\`",
            "[doc:x]\n\n[DOC\\:X]: https://example.test/a"
        ]
        for source in sources { XCTAssertEqual(MarkdownReferenceLinks.render(source, bookID: "b"), source) }
    }
    func testReadableLabelDoesNotLeakIDOrChangeStableDestination() {
        let result = MarkdownReferenceLinks.render("见[unit:unit-000002]。", bookID: "book", labelForReference: { _, _ in "第 2 页" })
        XCTAssertEqual(result, "见[第 2 页](readingbook://book/book/unit/unit-000002)。")
        let unsafe = MarkdownReferenceLinks.render("[doc:note]", bookID: "book", labelForReference: { _, _ in "]\n[x](https://evil.test)" })
        XCTAssertTrue(unsafe.contains("\\] \\[x\\]\\("))
        XCTAssertTrue(unsafe.hasSuffix("](readingbook://book/book/document/note)"))
    }
    func testLabelledHostCitationUsesKnownPageAndKeepsMarkdownDefinitions() {
        let project = BookProject(title: "出处", originalName: "book.pdf", sourceHash: "fixture", units: [
            SourceUnit(id: "page-a", order: 1, chapter: "第一章", page: 383, text: "甲"),
            SourceUnit(id: "page-b", order: 2, chapter: "第一章", page: 384, text: "乙")
        ])
        func render(_ source: String) -> String {
            MarkdownReferenceLinks.render(source, bookID: "b", project: project)
        }
        let page = "[PDF 第 383 页](readingbook://book/b/unit/page-a)"
        XCTAssertEqual(render("见[第383页][unit:page-a]。"), "见\(page)。")
        XCTAssertEqual(render("[unit:page-a][unit:page-b]"), "\(page)[PDF 第 384 页](readingbook://book/b/unit/page-b)")
        for literal in ["[标签][unit:missing]", "`[第383页][unit:page-a]`", "![图像][unit:page-a]",
                        "[标签][unit:page-a](https://example.test/source)",
                        "[外部参考][unit:page-a]\n\n[unit:page-a]: https://example.test/source"] {
            XCTAssertEqual(render(literal), literal)
        }
    }
    func testMessageCitationUsesReadableChatLabelAndStableMessageRoute() {
        var project = BookProject(title: "对话", originalName: "book.txt", sourceHash: "fixture", units: [])
        project.chats = [ChatMessage(id: "old-answer", role: "assistant", content: "之前的回答")]
        XCTAssertEqual(MarkdownReferenceLinks.render("参考[message:old-answer]。", bookID: project.id, project: project),
            "参考[先前的回答](readingbook://book/\(project.id)/message/old-answer)。")
        XCTAssertEqual(MarkdownReferenceLinks.render("[message:missing]", bookID: "b"), "[历史对话](readingbook://book/b/message/missing)")
        let literal = "`[message:old-answer]` 与 [message:old-answer](https://example.test)"
        XCTAssertEqual(MarkdownReferenceLinks.render(literal, bookID: "b"), literal, "代码和已有链接不能被重写。")
    }
    func testProjectLabelIndicesPreserveFirstMatchAndMissingReferenceFallbacks() {
        var project = BookProject(title: "引用索引", originalName: "book.txt", sourceHash: "fixture", units: [
            SourceUnit(id: "page", order: 0, chapter: "第一章", page: 2, text: "甲"),
            SourceUnit(id: "page", order: 1, chapter: "第二章", page: 9, text: "乙"),
            SourceUnit(id: "chapter", order: 2, chapter: "第三章", text: "丙")
        ])
        project.documents = [DocumentRecord(id: "note", title: "最初标题"), DocumentRecord(id: "note", title: "后来标题")]
        project.chats = [ChatMessage(id: "old", role: "user", content: "问题"), ChatMessage(id: "old", role: "assistant", content: "回答")]
        let source = "[unit:page] [unit:page] [unit:chapter] [doc:note] [message:old] [unit:missing] [doc:missing] [message:missing]"
        let result = MarkdownReferenceLinks.render(source, bookID: "b", project: project)
        XCTAssertEqual(result, "[第 2 页](readingbook://book/b/unit/page) [第 2 页](readingbook://book/b/unit/page) [第三章](readingbook://book/b/unit/chapter) [最初标题](readingbook://book/b/document/note) [先前的问题](readingbook://book/b/message/old) [原文](readingbook://book/b/unit/missing) [笔记](readingbook://book/b/document/missing) [历史对话](readingbook://book/b/message/missing)")
        XCTAssertEqual(MarkdownReferenceLinks.render(source, bookID: "b", project: nil), MarkdownReferenceLinks.render(source, bookID: "b"))
    }
}
