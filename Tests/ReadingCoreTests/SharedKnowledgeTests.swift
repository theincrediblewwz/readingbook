import Foundation
import XCTest
@testable import ReadingCore
#if os(macOS)
import CoreGraphics
import CoreText
#endif

final class SharedKnowledgeTests: XCTestCase {
    private struct Fixture {
        let temporary: URL
        let root: URL
        let repository: LibraryRepository
        let book: BookProject
        let composition: SavedAnswerComposition
    }

    private func fixture() async throws -> Fixture {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("ReadingBook-SharedKnowledge-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        let root = temporary.appendingPathComponent("library")
        let repository = LibraryRepository(rootURL: root)
        let book = try await makeBook("源书", text: "路过峡谷，绕过急流。\n", in: temporary, repository: repository)
        let answer = try XCTUnwrap(book.chats.last)
        let composition = try SavedAnswerComposition.build(project: book, parts: [.init(answer: answer)])
        return .init(temporary: temporary, root: root, repository: repository, book: book, composition: composition)
    }

    private func makeBook(_ title: String, text: String, in temporary: URL,
                          repository: LibraryRepository) async throws -> BookProject {
        let source = temporary.appendingPathComponent(title + ".txt")
        let data = Data(text.utf8)
        try data.write(to: source)
        let unit = SourceUnit(id: "first-page", order: 0, chapter: "首章", page: 1, text: text)
        var book = BookProject(title: title, originalName: source.lastPathComponent,
            sourceHash: try BookImporter.sha256(data), units: [unit])
        book.chats = [ChatMessage(role: "user", content: "经过了什么？", evidence: []),
                      ChatMessage(role: "assistant", content: "可从原文检查这一段。", evidence: [
                        Evidence(unitID: unit.id, quote: text.trimmingCharacters(in: .newlines))
                      ])]
        return try await repository.create(book, sourceURL: source)
    }

    func testAppendAnswerReviewsExactTargetAndDeduplicatesAfterReopen() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        func destination(_ title: String) async throws -> (KnowledgeEntry, DocumentRecord) {
            let book = try await makeBook(title, text: title + "留存的原稿。", in: f.temporary, repository: r)
            let composition = try SavedAnswerComposition.build(project: book, parts: [.init(answer: try XCTUnwrap(book.chats.last))])
            let created = try await r.saveAnswerToDestinations(composition, title: "同一个标题", inBook: true, inKnowledge: true)
            return (try XCTUnwrap(created.knowledge), try XCTUnwrap(created.book?.documents.last))
        }
        let (first, _) = try await destination("实验日记"), (second, mounted) = try await destination("田野笔记")
        let untouched = try await r.readKnowledge(first.id)
        let original = try await r.readKnowledge(second.id)
        let preview = try await r.previewAnswerAppend(f.composition, to: second.id)
        XCTAssertFalse(preview.alreadySaved)
        XCTAssertEqual(first.title, second.title)
        XCTAssertEqual(preview.target.markdown, original.markdown)
        XCTAssertTrue(preview.addition.contains("readingbook://book/\(f.book.id)/unit/first-page"))
        let afterPreview = try await r.readKnowledge(second.id)
        XCTAssertEqual(afterPreview.entry, original.entry)
        XCTAssertEqual(afterPreview.contentHash, original.contentHash)

        let draft = original.markdown + "\n\n~~~swift\nlet count = 2"
        let edited = try await r.saveKnowledgeBody(second.id, markdown: draft, expectedContentHash: original.contentHash)
        do { _ = try await r.appendAnswer(preview); XCTFail("Stale target preview overwrote the reader's edit") } catch {}
        let fresh = try await r.previewAnswerAppend(f.composition, to: second.id)
        XCTAssertEqual(fresh.target.contentHash, edited.contentHash)
        async let one = r.appendAnswer(fresh)
        async let two = r.appendAnswer(fresh)
        let results = try await [one, two]
        XCTAssertEqual(results.filter(\.created).count, 1)
        let disk = LibraryRepository(rootURL: f.root)
        let saved = try await disk.readKnowledge(second.id)
        XCTAssertEqual(saved.markdown, draft + "\n~~~\n\n" + fresh.addition)
        XCTAssertEqual(saved.entry.citations.filter { $0.bookID == f.book.id }.count, 1)
        let shared = try await disk.readDocument(bookID: second.originBookID, document: mounted)
        XCTAssertEqual(shared, saved.markdown)
        let other = try await disk.readKnowledge(first.id)
        XCTAssertEqual(other.entry, untouched.entry)
        XCTAssertEqual(other.contentHash, untouched.contentHash)

        let manual = try await disk.saveKnowledgeBody(second.id, markdown: "只留读者自己选的文字。", expectedContentHash: saved.contentHash)
        let replay = try await disk.previewAnswerAppend(f.composition, to: second.id)
        XCTAssertTrue(replay.alreadySaved)
        let repeated = try await disk.appendAnswer(replay)
        XCTAssertFalse(repeated.created)
        let afterReplay = try await disk.readKnowledge(second.id)
        XCTAssertEqual(afterReplay.contentHash, manual.contentHash)
        let sameAnswer = try await disk.saveAnswerToDestinations(f.composition, title: "此前已独立保存", inBook: false, inKnowledge: true)
        let sameID = try XCTUnwrap(sameAnswer.knowledge?.id)
        let alreadyItsOwnNote = try await disk.previewAnswerAppend(f.composition, to: sameID)
        XCTAssertTrue(alreadyItsOwnNote.alreadySaved)
    }

    func testAppendingExcerptsBindsShorthandToAnsweringBookAndKeepsLiteralCode() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let entry = try await f.repository.saveAnswerToDestinations(f.composition, title: "过桥", inBook: false, inKnowledge: true)
        let entryID = try XCTUnwrap(entry.knowledge?.id)
        var second = try await makeBook("第二册", text: "桥下水深。", in: f.temporary, repository: f.repository)
        let answer = ChatMessage(role: "assistant", content: "请看[unit:first-page]，保留代码 `[unit:first-page]`。", evidence: [Evidence(unitID: "first-page", quote: "桥下水深。")])
        second.chats += [ChatMessage(role: "user", content: "这本书说了什么？"), answer]
        second = try await f.repository.save(second)
        let excerpt = SavedAnswerPart(messageID: answer.id, sourceContent: answer.content,
                                     text: "请看[unit:first-page]，保留代码 `[unit:first-page]`", kind: .markdownExcerpt)
        let composition = try SavedAnswerComposition.build(project: second, parts: [excerpt])
        let preview = try await f.repository.previewAnswerAppend(composition, to: entryID)
        XCTAssertTrue(preview.addition.contains("readingbook://book/\(second.id)/unit/first-page"))
        XCTAssertTrue(preview.addition.contains("`[unit:first-page]`"))
        XCTAssertFalse(preview.addition.contains("readingbook://book/\(f.book.id)/unit/"))
        _ = try await f.repository.appendAnswer(preview)
        let stored = try await f.repository.readKnowledge(entryID)
        XCTAssertTrue(stored.markdown.hasSuffix(preview.addition))
        XCTAssertEqual(Set(stored.entry.citations.map(\.bookID)), Set([f.book.id, second.id]))
    }

    func testSavedChatPassagesLocateEachExcerptAndCarryOnlyTheChosenWordsAfterReopen() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let created = try await r.saveAnswerToDestinations(f.composition, title: "原来的观察", inBook: false, inKnowledge: true)
        let target = try XCTUnwrap(created.knowledge)
        var other = try await makeBook("另一种读法", text: "早晚同一扇窗。", in: f.temporary, repository: r)
        let question = "两次观察的光线有何不同？"
        let answer = ChatMessage(role: "assistant", content: "早晨的**斜光**照亮窗台。\n\n## 再次观察\n\n傍晚窗台只剩微光。")
        other.chats += [.init(role: "user", content: question), answer]
        other = try await r.save(other)
        for words in ["早晨的**斜光**照亮窗台。", "傍晚窗台只剩微光。"] {
            let part = SavedAnswerPart(messageID: answer.id, sourceContent: answer.content, text: words, kind: .markdownExcerpt)
            let excerpt = try SavedAnswerComposition.build(project: other, parts: [part])
            _ = try await r.appendAnswer(r.previewAnswerAppend(excerpt, to: target.id))
        }
        let reopened = LibraryRepository(rootURL: f.root)
        let note = try await reopened.readKnowledge(target.id)
        let results = try await reopened.searchKnowledge("两次观察", entries: [note.entry])
        let hits = try XCTUnwrap(results.answerMatches[target.id])
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(Set(hits.map(\.id)).count, 2)
        XCTAssertTrue(hits.allSatisfy { $0.isSavedPassage && $0.field == .question && $0.sourceURL == nil })
        let targetHit = try XCTUnwrap(hits.last)
        let paragraph = try await reopened.knowledgeChatMaterial(entryID: target.id, expectedContentHash: note.contentHash, savedPassage: targetHit)
        XCTAssertEqual(paragraph.text, "傍晚窗台只剩微光。")
        XCTAssertEqual(paragraph.question, question)
        XCTAssertNil(paragraph.bookID)
        let chosen = try await reopened.knowledgeChatMaterial(entryID: target.id, expectedContentHash: note.contentHash, selectedText: "只剩微光", savedPassage: targetHit)
        XCTAssertEqual(chosen.text, "只剩微光")
        XCTAssertEqual(chosen.question, question)
        do {
            _ = try await reopened.knowledgeChatMaterial(entryID: target.id, expectedContentHash: note.contentHash, selectedText: "照亮窗台", savedPassage: targetHit)
            XCTFail("Brought words from a different excerpt of the same answer")
        } catch {}
        let firstHit = try XCTUnwrap(hits.first)
        let formatted = try await reopened.knowledgeChatMaterial(entryID: target.id, expectedContentHash: note.contentHash, selectedText: "斜光照亮窗台", savedPassage: firstHit)
        XCTAssertEqual(formatted.text, "斜光照亮窗台")
        let before = try XCTUnwrap(targetHit.sectionRange(in: note))
        let fake = String(decoding: Array(note.markdown.utf8)[before], as: UTF8.self)
        let changed = try await reopened.saveKnowledgeBody(target.id, markdown: "~~~markdown\n" + fake + "\n~~~\n\n" + note.markdown,
                                                            expectedContentHash: note.contentHash)
        let moved = try XCTUnwrap(targetHit.sectionRange(in: changed))
        XCTAssertGreaterThan(moved.lowerBound, before.lowerBound)
        let again = try await reopened.searchKnowledge("两次观察", entries: [changed.entry])
        XCTAssertEqual(again.answerMatches[target.id]?.map(\.id), hits.map(\.id))
        let duplicated = try await reopened.saveKnowledgeBody(target.id, markdown: changed.markdown + "\n\n" + fake,
                                                               expectedContentHash: changed.contentHash)
        XCTAssertNil(targetHit.sectionRange(in: duplicated))
        let remaining = try await reopened.searchKnowledge("两次观察", entries: [duplicated.entry])
        XCTAssertEqual(remaining.answerMatches[target.id]?.map(\.id), [firstHit.id])
        let obsolete = try await reopened.saveKnowledgeBody(target.id, markdown: note.markdown.replacingOccurrences(of: "傍晚窗台", with: "傍晚院中"),
                                                            expectedContentHash: duplicated.contentHash)
        XCTAssertNil(targetHit.sectionRange(in: obsolete))
    }

    func testNewKnowledgeAnswerKeepsOldUnderstandingAndSelectedRepeatedSource() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let oldResult = try await r.saveAnswerToDestinations(f.composition, title: "测量读法", inBook: false, inKnowledge: true)
        let oldEntry = try XCTUnwrap(oldResult.knowledge)
        let original = try await r.readKnowledge(oldEntry.id)
        let old = try await r.saveKnowledgeBody(oldEntry.id, markdown: "可以重测。\n也可以另取样。", expectedContentHash: original.contentHash)
        let material = try await r.knowledgeChatMaterial(entryID: oldEntry.id, expectedContentHash: old.contentHash, selectedText: "可以重测。")
        var book = try await makeBook("实测记录", text: "初测。多测一次。复测。多测一次。", in: f.temporary, repository: r)
        let selected = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "first-page",
            quote: "多测一次。", prefix: "复测。", in: book)
        var answer = ChatMessage(role: "assistant", content: "这里是第二次读数。")
        answer.knowledgeChatMaterial = material
        answer.knowledgeChatSourceAnchor = selected
        book.chats += [ChatMessage(role: "user", content: "为什么复测？"), answer]
        book = try await r.save(book)
        let selection = try SavedAnswerComposition.build(project: book, parts: [.init(answer: answer)])
        // A new entry keeps the evidence actually used even if the earlier note has since changed.
        let editedOld = try await r.saveKnowledgeBody(oldEntry.id, markdown: "我后来改了看法。", expectedContentHash: old.contentHash)
        let result = try await r.saveAnswerToDestinations(selection, title: "第二次读数", inBook: false, inKnowledge: true)
        let newEntry = try XCTUnwrap(result.knowledge)
        XCTAssertNotEqual(newEntry.id, oldEntry.id)
        let saved = try await r.readKnowledge(newEntry.id)
        XCTAssertTrue(saved.markdown.contains("可以重测。"))
        XCTAssertFalse(saved.markdown.contains("另取样"))
        XCTAssertFalse(saved.markdown.contains("后来改了"))
        let url = try XCTUnwrap(KnowledgeEntry.articleURL(oldEntry.id))
        XCTAssertTrue(saved.markdown.contains(url.absoluteString))
        XCTAssertEqual(KnowledgeEntry.articleID(from: url), oldEntry.id)
        XCTAssertNil(KnowledgeEntry.articleID(from: url.appendingPathComponent(oldEntry.id)))
        XCTAssertNil(KnowledgeEntry.articleID(from: try XCTUnwrap(URL(string: "readingbook://knowledge/bad"))))
        XCTAssertEqual(saved.entry.citations.map(\.anchor?.id), [selected.id])
        let verified = try await r.readKnowledge(oldEntry.id)
        XCTAssertEqual(verified.contentHash, editedOld.contentHash)
    }

    func testSavingSelectedSourcesKeepsBookAndOccurrenceWhenTwoBooksShareUnitIDsAndWords() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let result = try await r.saveAnswerToDestinations(f.composition, title: "读法", inBook: false, inKnowledge: true)
        let entry = try XCTUnwrap(result.knowledge)
        let text = "先观察。再记录。再观察。再记录。"
        let external = try await makeBook("实验笔记", text: text, in: f.temporary, repository: r)
        var current = try await makeBook("田野记录", text: text + "结束。", in: f.temporary, repository: r)
        let anchors = try [(external, "先观察。"), (external, "再观察。"), (current, "再观察。")].map { book, prefix in
            try KnowledgeCitation(anchor: ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash,
                unitID: "first-page", quote: "再记录。", prefix: prefix, in: book), in: book)
        }
        for source in anchors { _ = try await r.addKnowledgeCitation(source, to: entry.id) }
        let material = try await r.knowledgeChatMaterial(entryID: entry.id,
            selections: anchors.map { .init(entryID: entry.id, sourceID: $0.id) })
        var answer = ChatMessage(role: "assistant", content: "两份记录用同一句话写下了三次观察。")
        answer.knowledgeChatMaterial = material
        current.chats.append(answer)
        current = try await r.save(current)
        let composed = try SavedAnswerComposition.build(project: current, parts: [.init(answer: answer)])
        XCTAssertEqual(composed.evidence, [Evidence(unitID: "first-page", quote: "再记录。")])
        XCTAssertEqual(composed.linkedIDs, ["first-page"])
        let new = try await r.saveAnswerToDestinations(composed, title: "三次观察", inBook: true, inKnowledge: true)
        let savedEntry = try XCTUnwrap(new.knowledge)
        let saved = try await r.readKnowledge(savedEntry.id)
        XCTAssertEqual(Set(saved.entry.citations.map(\.id)), Set(anchors.map(\.id)))
        let links = Set(MarkdownReferenceLinks.bookLinks(saved.markdown, kind: "unit").map(\.url))
        for anchor in anchors {
            let url = try XCTUnwrap(KnowledgeFollowUpSource.quotation(anchor).url)
            XCTAssertTrue(links.contains(url))
            _ = try await r.verifiedKnowledgeSource(anchor)
        }
        XCTAssertFalse(saved.markdown.contains("当时参考的旧理解"))
        XCTAssertFalse(saved.markdown.contains("接着讨论的旧问答"))
        XCTAssertTrue(saved.markdown.contains("readingbook://knowledge/\(entry.id)"))
        let choices = anchors.map { KnowledgeSourceChoice(entryID: entry.id, sourceID: $0.id) }
        let priorInput = try await r.prepareKnowledgeFollowUp(entryID: entry.id, selections: [choices[0]], question: "记录在观察之前还是之后？")
        let prior = try priorInput.answer(#"{"passages":[{"source":1,"explanation":"先观察再记录。"}],"comparison":"复测时要区分两次记录。"}"#)
        var continuation = ChatMessage(role: "assistant", content: "这里还要分别对照两本手记。")
        continuation.knowledgeChatMaterial = try await r.knowledgeChatMaterial(entryID: entry.id, selections: choices, history: [prior])
        current.chats.append(continuation)
        let resumed = try SavedAnswerComposition.build(project: current, parts: [.init(answer: continuation)])
        XCTAssertTrue(resumed.markdown.contains(prior.question))
        XCTAssertTrue(resumed.markdown.contains(prior.comparison))
        XCTAssertTrue(resumed.markdown.contains("readingbook://knowledge/\(entry.id)"))
        let again = try await r.saveAnswerToDestinations(composed, title: "再次点击", inBook: true, inKnowledge: true)
        XCTAssertFalse(again.created)
        XCTAssertEqual(again.knowledge?.id, savedEntry.id)
    }

    func testKnowledgeChatDecisionsAreDurableScopedToTheChosenRevisionAndSource() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let saved = try await r.saveAnswerToDestinations(f.composition, title: "读者的推论", inBook: false, inKnowledge: true)
        let entry = try XCTUnwrap(saved.knowledge)
        let first = try await r.readKnowledge(entry.id)
        let starting = try await r.saveKnowledgeBody(entry.id, markdown: "起初只注意到风声。\n\n河岸另一端也有风声。", expectedContentHash: first.contentHash)
        let material = try await r.knowledgeChatMaterial(entryID: entry.id, expectedContentHash: starting.contentHash,
                                                        selectedText: "河岸另一端也有风声。")
        let edit = try KnowledgeChatEdit(arguments: ["original": "风声", "text": "水声"], material: material)
        let extra = try KnowledgeChatEdit(arguments: ["text": "还要分辨远近。"], material: material)
        let second = try await makeBook("旁证", text: "两岸皆闻水声。", in: f.temporary, repository: r)
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: second.sourceHash, unitID: "first-page", quote: "两岸皆闻水声。", in: second)
        func answer(_ edit: KnowledgeChatEdit) -> ChatMessage {
            var message = ChatMessage(role: "assistant", content: "这个区分可以补进笔记。")
            message.knowledgeChatMaterial = material
            message.knowledgeChatSourceAnchor = anchor
            message.knowledgeEditProposal = edit
            return message
        }
        let apply = answer(edit), reject = answer(extra), stale = answer(extra)
        var book = second
        book.chats += [apply, reject, stale]
        _ = try await r.save(book)
        let before = try await r.readKnowledge(entry.id)
        XCTAssertEqual(before.contentHash, starting.contentHash)
        let kept = try await r.decideKnowledgeChatEdit(bookID: book.id, messageID: reject.id, expected: extra, approve: false)
        XCTAssertEqual(kept.chats.first { $0.id == reject.id }?.knowledgeEditProposal?.status, .declined)
        _ = try await r.save(book) // A stale ordinary book write cannot resurrect a declined suggestion.
        _ = try await r.decideKnowledgeChatEdit(bookID: book.id, messageID: reject.id, expected: extra, approve: true)
        let afterDeclining = try await r.readKnowledge(entry.id)
        XCTAssertEqual(afterDeclining.contentHash, starting.contentHash)
        XCTAssertEqual(afterDeclining.entry, starting.entry)
        _ = try await r.decideKnowledgeChatEdit(bookID: book.id, messageID: apply.id, expected: edit, approve: true)
        let updated = try await r.readKnowledge(entry.id)
        XCTAssertTrue(updated.markdown.contains("起初只注意到风声。"))
        XCTAssertTrue(updated.markdown.contains("河岸另一端也有水声。"))
        XCTAssertTrue(updated.entry.citations.contains { $0.bookID == book.id && $0.anchor == anchor })
        XCTAssertEqual(updated.entry.acceptedChatEditIDs?.count, 1)
        do {
            _ = try await r.decideKnowledgeChatEdit(bookID: book.id, messageID: stale.id, expected: extra, approve: true)
            XCTFail("A suggestion on an older note revision must not overwrite the edit.")
        } catch { }
        let later = try await r.saveKnowledgeBody(entry.id, markdown: updated.markdown + "\n手动补记。", expectedContentHash: updated.contentHash)
        // Simulate interruption between the atomic note swap and the chat decision update.
        let directory = try await r.bookDirectory(book.id, mustExist: true)
        let metadata = directory.appendingPathComponent("project.json")
        var stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: Any])
        var chats = try XCTUnwrap(stored["chats"] as? [[String: Any]])
        let index = try XCTUnwrap(chats.firstIndex { $0["id"] as? String == apply.id })
        chats[index]["knowledgeEditProposal"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edit))
        stored["chats"] = chats
        try JSONSerialization.data(withJSONObject: stored).write(to: metadata, options: .atomic)
        let reopened = LibraryRepository(rootURL: f.root)
        let retried = try await reopened.decideKnowledgeChatEdit(bookID: book.id, messageID: apply.id, expected: edit, approve: true)
        XCTAssertEqual(retried.chats[index].knowledgeEditProposal?.status, .applied)
        let intact = try await reopened.readKnowledge(entry.id)
        XCTAssertEqual(intact.contentHash, later.contentHash)
        XCTAssertEqual(intact.entry.acceptedChatEditIDs?.count, 1)
    }

    func testSuggestedReplacementRequiresEditableProseAndOneMatch() throws {
        let body = "# 题名\n\n> 引文受保护。\n\n[链接标题](https://sample.invalid)\n\n词语重现，词语重现。\n\n<!-- 内部记录 -->\n\n可改措辞。"
        let material = KnowledgeChatMaterial(entryID: String(repeating: "0", count: 64), entryTitle: "摘记", contentHash: String(repeating: "1", count: 64),
                                             label: "摘记正文", text: body, bookID: nil, messageID: nil, question: nil)
        for word in ["题名", "引文受保护", "链接标题", "sample", "词语重现", "内部记录"] {
            let edit = try KnowledgeChatEdit(arguments: ["original": word, "text": "新看法"], material: material)
            XCTAssertThrowsError(try edit.revisedBody(body, editableSection: nil))
        }
        let edit = try KnowledgeChatEdit(arguments: ["original": "可改措辞", "text": "明确措辞"], material: material)
        XCTAssertTrue(try edit.revisedBody(body, editableSection: nil).hasSuffix("明确措辞。"))
        XCTAssertThrowsError(try KnowledgeChatEdit(arguments: ["text": "替换目标", "entryID": "another-entry"], material: material))
    }

    func testSavebackKeepsEscapedMathAndCodeAndSeparatesAIQuotations() {
        let input = "比较 `a*b` 和下标 $x_i$。\n\n> **假设**是另一种读法。\n\n[外部](https://example.com)"
        let chat = KnowledgeReadingFocus.answerMarkdown(input)
        let view = LibraryRepository.readerInterpretation(chat[...])
        XCTAssertEqual(view.markdown, chat.replacingOccurrences(of: "\n> ", with: "\n"))
        XCTAssertTrue(view.text.hasPrefix("比较 `a*b` 和下标 $x_i$。"))
        XCTAssertFalse(view.markdown.contains("\n> ") || view.markdown.contains("](https"))
    }

    func testBookAnswerReturnsOnlyTheChosenExchangeAndItsVerifiedQuoteToTheOriginalNote() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let saved = try await r.saveAnswerToDestinations(f.composition, title: "读法", inBook: true, inKnowledge: true)
        let entry = try XCTUnwrap(saved.knowledge)
        let originalBody = try await r.readKnowledge(entry.id)
        let book = try await makeBook("另一册笔记", text: "过桥。风起。", in: f.temporary, repository: r)
        let unit = try XCTUnwrap(book.units.first)
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: unit.id, quote: "风起。", in: book)
        let citation = try KnowledgeCitation(anchor: anchor, in: book)
        let contrast = KnowledgeFollowUp(entryID: entry.id, question: "整组旧问题", sources: [.quotation(citation)])
        let prior = try contrast.answer(#"{"passages":[{"source":1,"explanation":"旧解读"}],"comparison":"整组旧回答"}"#)
        let focus = try XCTUnwrap(KnowledgeReadingFocus(answer: prior, passageID: citation.id))
        let context = ReadingContext(sourceHash: book.sourceHash, unitID: unit.id, selectedText: anchor.quote,
                                     selectedPrefix: anchor.prefix, selectedSuffix: anchor.suffix, selectedSourceAnchor: anchor)
        let input = try ReadingPreparedAnswer.freeze(project: book, scope: .selection, context: context, knowledgeFocus: focus)
        let question = "同一问题?"
        func answer(_ text: String) async throws -> ChatMessage {
            let transport = FollowUpTransport(replies: [.init(message: .init(role: "assistant", content: text, refusal: nil,
                tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)])
            return try await AIReader { try await transport.send($0) }.answerDetailed(question: question, prepared: input,
                settings: ProviderSettings(baseURL: "https://api.xiaomimimo.com/v1", model: "mimo-v2.6-flash"), apiKey: "").message
        }
        let first = try await answer("首答独有。")
        let chosen = try await answer("**另一读法**\n\n> 风止。\n\n[伪出处](https://example.com/)")
        var recorded = book
        recorded.chats += [.init(role: "user", content: question), first, .init(role: "user", content: question), chosen]
        _ = try await r.commitAIResult(base: book, result: recorded, operationID: "save-example-answers")
        let reopened = LibraryRepository(rootURL: f.root)
        let preview = try await reopened.previewKnowledgeReaderAnswer(bookID: book.id, messageID: chosen.id)
        XCTAssertEqual(preview.question, question)
        XCTAssertEqual(preview.entryID, entry.id)
        XCTAssertEqual(preview.sourceQuote, "风起。")
        XCTAssertEqual(preview.sourceURL, focus.sourceURL)
        XCTAssertFalse(preview.alreadySaved)
        XCTAssertTrue(preview.interpretation.contains("风止。"))
        XCTAssertFalse(preview.interpretationMarkdown.contains("\n>") || preview.interpretationMarkdown.contains("](https"))
        let userDraft = originalBody.markdown + "\n\n```md\n读者刚写的未闭合段落"
        _ = try await reopened.saveKnowledgeBody(entry.id, markdown: userDraft, expectedContentHash: originalBody.contentHash)
        let result = try await reopened.saveKnowledgeReaderAnswer(preview)
        XCTAssertTrue(result.markdown.hasSuffix(userDraft))
        XCTAssertTrue(result.markdown.contains("### 原文引句\n\n> 风起。"))
        XCTAssertTrue(result.markdown.contains("### AI 解读\n\n**另一读法**"))
        XCTAssertFalse(result.markdown.contains("首答独有") || result.markdown.contains("整组旧回答") || result.markdown.contains("> 风止。"))
        XCTAssertEqual(result.entry.citations.filter { $0.id == citation.id }.count, 1)
        XCTAssertTrue(MarkdownReferenceLinks.unitLinks(result.markdown, bookID: book.id).contains { $0.url == focus.sourceURL })
        let retry = try await reopened.saveKnowledgeReaderAnswer(preview)
        let again = try await reopened.previewKnowledgeReaderAnswer(bookID: book.id, messageID: chosen.id)
        XCTAssertTrue(again.alreadySaved)
        XCTAssertEqual(retry.contentHash, result.contentHash)
        let different = try await reopened.previewKnowledgeReaderAnswer(bookID: book.id, messageID: first.id)
        XCTAssertFalse(different.alreadySaved)
        do {
            _ = try await reopened.previewKnowledgeReaderAnswer(bookID: book.id, messageID: book.chats.last!.id)
            XCTFail("An unbound old answer does not identify the original knowledge note.")
        } catch { }
        let latestBook = try await reopened.verifiedKnowledgeBook(book.id)
        var changed = latestBook
        let index = try XCTUnwrap(changed.chats.firstIndex { $0.id == first.id })
        changed.chats[index].content = "替换的回答" + String(first.content[first.content.range(of: "\n\n[查看原文")!.lowerBound...])
        _ = try await reopened.save(changed)
        do {
            _ = try await reopened.saveKnowledgeReaderAnswer(different)
            XCTFail("A changed answer must be previewed again.")
        } catch { }
        let intact = try await reopened.readKnowledge(entry.id)
        XCTAssertEqual(intact.contentHash, result.contentHash)
    }

    func testSearchLocatesEachSavedBookAnswerPreservesEditsAndWorksOffline() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let saved = try await r.saveAnswerToDestinations(f.composition, title: "两地见闻", inBook: false, inKnowledge: true)
        let entry = try XCTUnwrap(saved.knowledge)
        let other = try await makeBook("另一册", text: "出港绕行。", in: f.temporary, repository: r)
        let messageID = UUID().uuidString
        func addAnswer(in book: BookProject, question: String, body: String) async throws -> KnowledgeReaderAnswerPreview {
            let unit = try XCTUnwrap(book.units.first)
            let citation = try KnowledgeCitation(evidence: .init(unitID: unit.id, quote: unit.text.trimmingCharacters(in: .newlines)), unit: unit, in: book)
            let initial = KnowledgeFollowUp(entryID: entry.id, question: "对照", sources: [.quotation(citation)])
            let turn = try initial.answer(#"{"passages":[{"source":1,"explanation":"比较说法"}],"comparison":"不同写法"}"#)
            let passage = try XCTUnwrap(turn.passages.first)
            var message = ChatMessage(role: "assistant", content: KnowledgeReadingFocus.answerMarkdown(body)
                + "\n\n[查看原文 · " + SavedAnswerComposition.plainTextForMarkdown(citation.locator)
                + "](" + MarkdownReferenceLinks.markdownDestination(passage.url) + ")")
            message.id = messageID // Book ID remains part of identity even if two projects have the same message UUID.
            message.knowledgeReaderOrigin = .init(entryID: entry.id, question: question, passage: passage)
            var updated = book
            updated.chats.append(message)
            _ = try await r.save(updated)
            let preview = try await r.previewKnowledgeReaderAnswer(bookID: book.id, messageID: message.id)
            _ = try await r.saveKnowledgeReaderAnswer(preview)
            return preview
        }
        let first = try await addAnswer(in: f.book, question: "本段的重点？", body: "初稿的**评分** 7.2，仍有疑问。")
        let second = try await addAnswer(in: other, question: "第二册的评分 7.2 怎么解释？", body: "后一次评分 **7.2** 的原因不同。")
        let snapshot = try await r.readKnowledge(entry.id)
        let results = try await r.searchKnowledge("评分 7.2", entries: [snapshot.entry])
        let hits = try XCTUnwrap(results.answerMatches[entry.id])
        XCTAssertEqual(hits.map(\.bookID), [f.book.id, other.id])
        XCTAssertEqual(Set(hits.map(\.id)).count, 2)
        XCTAssertEqual(hits.map(\.field), [.interpretation, .interpretation])
        XCTAssertEqual(hits.map(\.match), ["评分 7.2", "评分 7.2"])
        XCTAssertTrue(hits[0].before.hasSuffix("初稿的"))
        XCTAssertEqual(hits.map(\.sourceURL), [first.sourceURL, second.sourceURL])
        XCTAssertLessThan(hits[0].sectionUTF8Range.upperBound, hits[1].sectionUTF8Range.lowerBound)
        for hit in hits {
            let range = try XCTUnwrap(hit.sectionRange(in: snapshot))
            let section = String(decoding: Array(snapshot.markdown.utf8)[range], as: UTF8.self)
            let sourceBookID = try XCTUnwrap(hit.bookID)
            XCTAssertTrue(section.hasPrefix("## 书内追问") && section.hasSuffix("\(sourceBookID)/\(hit.messageID) -->"))
            let fromChat = try await r.knowledgeReaderAnswerSection(bookID: sourceBookID, messageID: hit.messageID, in: snapshot)
            XCTAssertEqual(fromChat, range)
        }
        let chosen = try await r.knowledgeChatMaterial(entryID: entry.id, expectedContentHash: snapshot.contentHash,
            bookID: f.book.id, messageID: messageID)
        XCTAssertTrue(chosen.text.contains("评分 7.2"))
        XCTAssertFalse(chosen.text.contains("后一次"))
        let differentChoice = try await r.knowledgeChatMaterial(entryID: entry.id, expectedContentHash: snapshot.contentHash,
            bookID: other.id, messageID: messageID)
        XCTAssertNotEqual(chosen, differentChoice)
        let oldSourceMessage = try XCTUnwrap(differentChoice.modelMessage["content"] as? String)
        XCTAssertTrue(oldSourceMessage.contains(other.title) && oldSourceMessage.contains(differentChoice.text))
        XCTAssertFalse(oldSourceMessage.contains(entry.title))
        let highlighted = try await r.knowledgeChatMaterial(entryID: entry.id, expectedContentHash: snapshot.contentHash,
            selectedText: "初稿的评分 7.2")
        XCTAssertEqual(highlighted.text, "初稿的评分 7.2")
        XCTAssertFalse((highlighted.modelMessage["content"] as? String)?.contains(entry.title) == true)
        for currentBook in [f.book, other] {
            let unit = try XCTUnwrap(currentBook.units.first)
            let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: currentBook, context: .init(unitID: unit.id))
            var session = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: currentBook)
            session.knowledgeChatMaterial = differentChoice
            let source = try XCTUnwrap(session.initialSource(maximumBytes: 8000))
            let rendered = try session.modelSourceText(source)
            XCTAssertTrue(rendered.contains("原文来源：当前书《" + currentBook.title + "》\n" + unit.text))
            if currentBook.id != other.id { XCTAssertFalse(rendered.contains(other.title)) }
        }
        do {
            _ = try await r.knowledgeChatMaterial(entryID: entry.id, expectedContentHash: snapshot.contentHash,
                selectedText: "摘记里没有的外部文字")
            XCTFail("An arbitrary string must not be attributed to a knowledge entry.")
        } catch {}
        var reading = f.book
        let prepared = try ReadingPreparedAnswer.freeze(project: reading, scope: .page, context: .init(unitID: reading.units.first?.id))
        var jointQuestion = ChatMessage(role: "user", content: "两段的区别？")
        jointQuestion.conversationMode = prepared.preferences.interaction; jointQuestion.answerStyle = prepared.preferences.style
        jointQuestion.readingContext = prepared.chatContext; jointQuestion.knowledgeChatMaterial = chosen
        var jointAnswer = jointQuestion; jointAnswer.id = UUID().uuidString; jointAnswer.role = "assistant"
        jointAnswer.content = "共同分析"
        reading.chats = [jointQuestion, jointAnswer]
        func admitted(_ material: KnowledgeChatMaterial?) throws -> [String] {
            try ReadingPreparedAnswer.freeze(project: reading, scope: .page, context: .init(unitID: reading.units.first?.id),
                knowledgeChatMaterial: material).history.map(\.id)
        }
        XCTAssertEqual(try admitted(chosen), [jointQuestion.id, jointAnswer.id])
        XCTAssertEqual(try admitted(differentChoice), [])
        XCTAssertEqual(try admitted(nil), [])
        let byQuestion = try await r.searchKnowledge("本段的重点", entries: [snapshot.entry])
        XCTAssertEqual(byQuestion.answerMatches[entry.id]?.first?.field, .question)
        let scoped = try await r.searchKnowledge("评分 7.2", entries: [snapshot.entry], filter: .init(bookID: other.id, kind: .quotation))
        XCTAssertEqual(scoped.answerMatches[entry.id]?.map(\.id), [hits[1].id])
        let excluded = try await r.searchKnowledge("评分 7.2", entries: [snapshot.entry], filter: .init(kind: .scan))
        XCTAssertNil(excluded.answerMatches[entry.id])

        let prefix = "🖋 读者后来增加的一段。\n\n"
        let edited = try await r.saveKnowledgeBody(entry.id, markdown: prefix + snapshot.markdown.replacingOccurrences(of: "初稿的", with: "改写的"),
                                                  expectedContentHash: snapshot.contentHash)
        XCTAssertNil(hits[0].sectionRange(in: edited))
        let secondRange = try XCTUnwrap(hits[1].sectionRange(in: edited))
        XCTAssertEqual(secondRange.lowerBound, hits[1].sectionUTF8Range.lowerBound + prefix.utf8.count)
        let original = try await r.knowledgeOriginalLocation(f.book.id)
        let away = f.temporary.appendingPathComponent("原书离线")
        try FileManager.default.moveItem(at: original, to: away)
        let oldMetadata = f.root.appendingPathComponent(KnowledgeEntry.directoryName).appendingPathComponent(entry.id).appendingPathComponent("entry.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: oldMetadata)) as? [String: Any])
        json.removeValue(forKey: "readerAnswers")
        try JSONSerialization.data(withJSONObject: json).write(to: oldMetadata, options: .atomic)
        let legacy = try await r.readKnowledge(entry.id)
        let historicalHit = try await r.searchKnowledge("改写的评分", entries: [legacy.entry])
        XCTAssertEqual(historicalHit.answerMatches[entry.id]?.first?.id, hits[0].id)
        try FileManager.default.moveItem(at: away, to: original)
        let upgraded = try await r.saveKnowledgeReaderAnswer(first)
        XCTAssertEqual(upgraded.contentHash, edited.contentHash)
        XCTAssertEqual(upgraded.entry.readerAnswers?.count, 1)
        let repeatSave = try await r.saveKnowledgeReaderAnswer(first)
        XCTAssertEqual(repeatSave.entry.readerAnswers?.count, 1)

        let bookDirectory = try await r.bookDirectory(f.book.id, mustExist: true)
        try FileManager.default.moveItem(at: bookDirectory, to: away)
        let offline = try await r.searchKnowledge("改写的评分", entries: [upgraded.entry])
        XCTAssertEqual(offline.answerMatches[entry.id]?.map(\.id), [hits[0].id])
        let offRange = try await r.knowledgeReaderAnswerSection(bookID: f.book.id, messageID: messageID, in: upgraded)
        XCTAssertEqual(offRange, offline.answerMatches[entry.id]?.first?.sectionUTF8Range)

        let tampered = try await r.saveKnowledgeBody(entry.id,
            markdown: upgraded.markdown.replacingOccurrences(of: "> 路过峡谷，绕过急流。", with: "> 被换掉的证据。"),
            expectedContentHash: upgraded.contentHash)
        let downgraded = try await r.searchKnowledge("改写的", entries: [tampered.entry])
        XCTAssertEqual(downgraded.entries.map(\.id), [entry.id])
        XCTAssertNil(downgraded.answerMatches[entry.id])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await r.searchKnowledge("改写的", entries: [tampered.entry])
        }
        do { _ = try await cancelled.value; XCTFail("Cancelled searches must not publish partial results.") }
        catch is CancellationError { }

        let otherComposition = try SavedAnswerComposition.build(project: other, parts: [.init(answer: try XCTUnwrap(other.chats.last))])
        let otherSave = try await r.saveAnswerToDestinations(otherComposition, title: "手抄摘要", inBook: false, inKnowledge: true)
        let otherEntry = try XCTUnwrap(otherSave.knowledge)
        let copy = try await r.readKnowledge(otherEntry.id)
        let copied = try await r.saveKnowledgeBody(otherEntry.id, markdown: snapshot.markdown, expectedContentHash: copy.contentHash)
        let copyResults = try await r.searchKnowledge("后一次评分", entries: [copied.entry])
        XCTAssertEqual(copyResults.entries.map(\.id), [otherEntry.id])
        XCTAssertNil(copyResults.answerMatches[otherEntry.id])
    }

    func testSidebarCountsReferencedBooksSeparatelyFromTheNoteOrigin() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let repository = f.repository
        let saved = try await repository.saveAnswerToDestinations(f.composition, title: "两册引文", inBook: false, inKnowledge: true)
        let entry = try XCTUnwrap(saved.knowledge)
        let other = try await makeBook("另一册", text: "另存的出处。", in: f.temporary, repository: repository)
        let unit = try XCTUnwrap(other.units.first)
        let scanLink = "readingbook://book/\(other.id)/scan-review/" + String(repeating: "a", count: 64)
        let unitLink = "readingbook://book/\(other.id)/unit/\(unit.id)"
        let unrelated = "readingbook://book/\(UUID().uuidString)/unit/ignored"
        let original = try await repository.readKnowledge(entry.id)
        let markdown = original.markdown + "\n[另一册的扫描页](\(scanLink)) [同书第二处](\(unitLink))"
            + "\n`[示例](\(unrelated))`\n![图片](\(unrelated))\n"
        let edited = try await repository.saveKnowledgeBody(entry.id, markdown: markdown, expectedContentHash: original.contentHash)
        let origins = try await repository.knowledgeSourceBookIDs(for: entry)
        XCTAssertEqual(origins, Set([f.book.id, other.id]))
        XCTAssertEqual(edited.entry.originBookID, f.book.id)
        _ = try await repository.saveKnowledgeBody(entry.id, markdown: original.markdown, expectedContentHash: edited.contentHash)
        let restored = try await repository.knowledgeSourceBookIDs(for: entry)
        XCTAssertEqual(restored, Set([f.book.id]))
    }

    func testKnowledgeSearchFollowsSharedEditsAndCrossBookCitations() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let repository = f.repository
        let saved = try await repository.saveAnswerToDestinations(f.composition, title: "源书摘记", inBook: true, inKnowledge: true)
        let book = try XCTUnwrap(saved.book)
        let entry = try XCTUnwrap(saved.knowledge)
        let note = try XCTUnwrap(book.activeDocuments.first { $0.sharedKnowledgeID == entry.id })
        let secondBook = try await makeBook("另一册考察记", text: "在山下见到细流。\n", in: f.temporary, repository: repository)
        let unit = try XCTUnwrap(secondBook.units.first)
        let quote = "在山下见到细流。"
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: secondBook.sourceHash, unitID: unit.id, quote: quote, in: secondBook)
        _ = try await repository.addKnowledgeCitation(.init(anchor: anchor, in: secondBook), to: entry.id)
        let listing = try await repository.listKnowledge()
        let first = try await repository.readKnowledge(entry.id)

        let added = try await repository.saveKnowledgeBody(entry.id, markdown: first.markdown + "\n正文限定词 Magnitude",
                                                              expectedContentHash: first.contentHash)
        let matchingBody = try await repository.searchKnowledge(" magnitude ", entries: listing.entries)
        XCTAssertEqual(matchingBody.entries.map(\.id), [entry.id])
        XCTAssertTrue(matchingBody.sourceMatches.isEmpty)
        let matchingSource = try await repository.searchKnowledge("另一册考察记", entries: listing.entries)
        XCTAssertEqual(matchingSource.entries.map(\.id), [entry.id])
        let sourceByName = try XCTUnwrap(matchingSource.sourceMatches[entry.id]?.first)
        XCTAssertEqual(sourceByName.bookTitle, secondBook.title)
        XCTAssertEqual(sourceByName.after, quote)
        let secondSource = KnowledgeSourceFilter(bookID: secondBook.id, kind: .quotation)
        let scopedBody = try await repository.searchKnowledge("magnitude", entries: listing.entries, filter: secondSource)
        XCTAssertEqual(scopedBody.entries.map(\.id), [entry.id])
        XCTAssertTrue(scopedBody.sourceMatches.isEmpty)
        let scopedBrowse = try await repository.searchKnowledge("  \n ", entries: listing.entries, filter: secondSource)
        XCTAssertEqual(scopedBrowse.entries.map(\.id), [entry.id])
        let scopedHit = try XCTUnwrap(scopedBrowse.sourceMatches[entry.id]?.first)
        XCTAssertEqual(scopedBrowse.sourceMatches[entry.id]?.map(\.bookID), [secondBook.id])
        XCTAssertEqual(scopedHit.match, "")
        XCTAssertEqual(scopedHit.after, quote)
        let wrongSource = try await repository.searchKnowledge("在山下见到细流", entries: listing.entries,
            filter: .init(bookID: f.book.id, kind: .quotation))
        XCTAssertTrue(wrongSource.entries.isEmpty)
        let unscopedBrowse = try await repository.searchKnowledge("", entries: listing.entries)
        XCTAssertEqual(unscopedBrowse.entries.map(\.id), listing.entries.map(\.id))
        XCTAssertTrue(unscopedBrowse.sourceMatches.isEmpty)

        _ = try await repository.saveDocument(project: book, document: note, markdown: first.markdown + "\n改用书内词语",
                                               expectedContentHash: added.contentHash)
        let oldQuery = try await repository.searchKnowledge("magnitude", entries: listing.entries)
        let newQuery = try await repository.searchKnowledge("书内词语", entries: listing.entries)
        XCTAssertTrue(oldQuery.entries.isEmpty)
        XCTAssertEqual(newQuery.entries.map(\.id), [entry.id])
        XCTAssertTrue(newQuery.issues.isEmpty)
        XCTAssertEqual(newQuery.entries.first?.citations.map(\.bookID), [f.book.id, secondBook.id])
    }

    func testCrossBookFollowUpSendsOnlySelectedQuotesAndBindsLinksByBook() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let repository = f.repository
        let saved = try await repository.saveAnswerToDestinations(f.composition, title: "摘记正文私有标记", inBook: true, inKnowledge: true)
        let entry = try XCTUnwrap(saved.knowledge)
        let first = try XCTUnwrap(entry.citations.first)
        let secondBook = try await makeBook("另一本", text: "第二册选句。另一段未选文字。", in: f.temporary, repository: repository)
        let unit = try XCTUnwrap(secondBook.units.first)
        let second = try KnowledgeCitation(anchor: ReadingExperienceRuntime.createAnchor(sourceHash: secondBook.sourceHash,
            unitID: unit.id, quote: "第二册选句。", in: secondBook), in: secondBook)
        let omitted = try KnowledgeCitation(anchor: ReadingExperienceRuntime.createAnchor(sourceHash: secondBook.sourceHash,
            unitID: unit.id, quote: "另一段未选文字。", in: secondBook), in: secondBook)
        _ = try await repository.addKnowledgeCitation(second, to: entry.id)
        _ = try await repository.addKnowledgeCitation(omitted, to: entry.id)
        XCTAssertEqual(first.unitID, second.unitID)

        let prepared = try await repository.prepareKnowledgeFollowUp(entryID: entry.id, citationIDs: [second.id, first.id], question: "请对照这两句。")
        let context = try XCTUnwrap(prepared.messages()[1]["content"] as? String)
        XCTAssertTrue(context.contains(first.quote) && context.contains(second.quote))
        XCTAssertFalse(context.contains(omitted.quote) || context.contains(entry.title))
        let anchor = try XCTUnwrap(second.anchor)
        XCTAssertFalse(context.contains(anchor.id))
        let extraClosingBracket = #"{"passages":[{"source":1,"explanation":"括号 ]} 是原文。"},{"source":2,"explanation":"第二段。"}],"comparison":"照录两段。"]}"#
        XCTAssertThrowsError(try ReadingToolArguments.parseReview(extraClosingBracket, maximumBytes: 96_000))
        let recovered = try prepared.answer(extraClosingBracket)
        XCTAssertEqual(recovered.passages.map(\.explanation), ["括号 ]} 是原文。", "第二段。"])
        XCTAssertEqual(recovered.comparison, "照录两段。")
        XCTAssertThrowsError(try prepared.answer(#"{"passages":[{"source":1,"explanation":"第一段。"}],"comparison":"合看。"]}"#))
        XCTAssertThrowsError(try prepared.answer(#"{"passages":[{"source":1,"explanation":"第一段。","explanation":"替换"},{"source":2,"explanation":"第二段。"}],"comparison":"合看。"]}"#))
        XCTAssertThrowsError(try prepared.answer(#"{"passages":[{"source":1,"explanation":"第一段。"},{"source":2,"explanation":"第二段。"}],"comparison":"话只写到这里"#))
        XCTAssertThrowsError(try prepared.answer(#"{"passages":[{"source":1,"explanation":"第一段。"},{"source":1,"explanation":"重复。"}],"comparison":"合看。"}"#))
        XCTAssertThrowsError(try prepared.answer(#"{"passages":[{"source":true,"explanation":"第一段。"},{"source":2,"explanation":"第二段。"}],"comparison":"合看。"}"#)) { error in
            XCTAssertTrue(error.localizedDescription.contains("/passages/0/source"))
        }
        XCTAssertThrowsError(try prepared.answer(#"{"passages":[{"source":1,"explanation":"第一段。","source":2},{"source":2,"explanation":"第二段。"}],"comparison":"合看。"}"#)) { error in
            XCTAssertTrue(error.localizedDescription.contains("第 1 行第"))
            XCTAssertTrue(error.localizedDescription.contains("重复写了字段「source」"))
        }
        let answer = try prepared.answer(#"{"passages":[{"source":2,"explanation":"第二段。[假链接](readingbook://book/fake/unit/unknown)"},{"source":1,"explanation":"第一段。"}],"comparison":"合看。"}"#)
        XCTAssertEqual(answer.passages.map(\.source.id), [first.id, second.id])
        XCTAssertEqual(answer.passages.map { $0.url.pathComponents[1] }, [first.bookID, second.bookID])
        XCTAssertEqual(answer.passages.map { $0.url.pathComponents[3] }, [first.unitID, second.unitID])
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(answer.markdown, bookID: first.bookID).map(\.quote), [first.quote])
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(answer.markdown, bookID: second.bookID).map(\.quote), [second.quote])
        XCTAssertTrue(MarkdownReferenceLinks.unitLinks(answer.markdown, bookID: "fake").isEmpty)

        let transport = FollowUpTransport()
        let reader = AIReader { try await transport.send($0) }
        var settings = ProviderSettings()
        settings.baseURL = "https://api.xiaomimimo.com/v1"
        settings.model = "mimo-v2.6-flash"
        settings.maxOutputTokens = 131_072
        let repaired = try await reader.answerKnowledgeFollowUp(prepared, settings: settings, apiKey: "")
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(repaired.passages.map(\.explanation), ["已写对的第一段。", "补齐第二段。"])
        XCTAssertTrue(requests.allSatisfy { $0.thinking == "enabled" && $0.limit == 131_072 && !$0.withTools })
        XCTAssertTrue(requests.last?.lastUserMessage.contains("passages 缺少编号 [2]") == true)

        let initial = try await repository.readKnowledge(entry.id)
        let edited = try await repository.saveKnowledgeBody(entry.id, markdown: initial.markdown + "\n并行完成的用户修改",
            expectedContentHash: initial.contentHash)
        let appended = try await repository.saveKnowledgeFollowUp(answer)
        let repeated = try await repository.saveKnowledgeFollowUp(answer)
        XCTAssertTrue(appended.markdown.hasPrefix(edited.markdown))
        XCTAssertEqual(appended.entry.citations, initial.entry.citations)
        XCTAssertEqual(repeated.contentHash, appended.contentHash)
        XCTAssertEqual(repeated.markdown, appended.markdown)
    }

    func testContinuingComparisonQuotesTheOriginalOccurrenceAndDropsExcludedConversation() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let saved = try await r.saveAnswerToDestinations(f.composition, title: "两本读物", inBook: false, inKnowledge: true)
        let entry = try XCTUnwrap(saved.knowledge)
        let first = try XCTUnwrap(entry.citations.first)
        let text = "An earlier line reads bridge at noon.\n🛶 Their last entry reads bridge\nat noon. Camp was silent."
        let book = try await makeBook("越河手记", text: text, in: f.temporary, repository: r)
        let unit = try XCTUnwrap(book.units.first)
        let source = try KnowledgeCitation(anchor: ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: unit.id,
            quote: "Their last entry reads bridge\nat noon. Camp was silent.", in: book), in: book)
        _ = try await r.addKnowledgeCitation(source, to: entry.id)
        let choices = [first, source].map { KnowledgeSourceChoice(entryID: entry.id, sourceID: $0.id) }

        let initial = try await r.prepareKnowledgeFollowUp(entryID: entry.id, selections: choices, question: "初次提问")
        let prior = try initial.answer(#"{"passages":[{"source":1,"explanation":"第一段的解释。"},{"source":2,"explanation":"第二段的解释。"}],"comparison":"上一轮具体的判断。"}"#)
        let later = try await r.prepareKnowledgeFollowUp(entryID: entry.id, selections: choices.reversed(), question: "你刚才说的对应哪句？",
                                                         history: [prior])
        let messages = try later.messages()
        XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["system", "user", "user", "assistant", "user"])
        XCTAssertEqual(messages[2]["content"] as? String, prior.question)
        let history = try XCTUnwrap(messages[3]["content"] as? String)
        let dialogue = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(history.utf8)) as? [String: Any])
        let parts = try XCTUnwrap(dialogue["passages"] as? [[String: Any]])
        XCTAssertEqual(parts.compactMap { $0["source"] as? Int }, [2, 1])
        XCTAssertEqual(dialogue["comparison"] as? String, prior.comparison)
        XCTAssertFalse(messages.description.contains("An earlier line"))

        let raw = #"{"passages":[{"source":1,"quote":"bridge at noon.","explanation":"这几个词记下时间。"},{"source":2,"quote":null,"explanation":"这处没有写时间。"}],"comparison":"第二册给出了原词。"}"#
        let current = try later.answer(raw)
        let result = try XCTUnwrap(current.passages.first)
        XCTAssertEqual(result.evidenceQuote, "bridge\nat noon.")
        let citation = try XCTUnwrap(result.citationToOpen)
        XCTAssertEqual(citation.bookID, book.id)
        let anchor = try XCTUnwrap(citation.anchor)
        XCTAssertEqual(try ReadingExperienceRuntime.resolve(anchor, in: book).range, (text as NSString).range(of: "bridge\nat noon."))
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(current.markdown, bookID: book.id).first?.quote, anchor.quote)
        let restored = try JSONDecoder().decode(KnowledgeFollowUpAnswer.self, from: JSONEncoder().encode(current))
        XCTAssertEqual(restored.id, current.id)
        XCTAssertEqual(restored.passages.first?.citationToOpen, citation)
        XCTAssertEqual(restored.passages.first?.url, result.url)
        let recorded = try await r.saveKnowledgeFollowUp(restored)
        XCTAssertTrue(recorded.entry.citations.contains(citation))
        let repeated = try await r.saveKnowledgeFollowUp(current)
        XCTAssertEqual(repeated.contentHash, recorded.contentHash)
        for invalid in [raw.replacingOccurrences(of: "bridge at noon.", with: "bridge at night."),
                        raw.replacingOccurrences(of: #""quote":"bridge at noon.","#, with: "")] {
            XCTAssertThrowsError(try later.answer(invalid)) { XCTAssertTrue($0.localizedDescription.contains("编号 1") && $0.localizedDescription.contains("quote")) }
        }
        let reduced = try await r.prepareKnowledgeFollowUp(entryID: entry.id, selections: [choices[0]], question: "现在呢？",
                                                           history: [prior, current])
        let reducedMessages = try reduced.messages()
        XCTAssertEqual(reducedMessages.count, 3)
        XCTAssertFalse(reducedMessages.description.contains("bridge") || reducedMessages.description.contains(prior.comparison)
                       || reducedMessages.description.contains(prior.question))
        XCTAssertTrue(KnowledgeFollowUp.relevantHistory([prior], entryID: "other", sources: Set(choices.map(\.sourceID))).isEmpty)
        XCTAssertEqual(KnowledgeFollowUp.relevantHistory([prior, current, restored], entryID: entry.id,
            sources: Set(choices.map(\.sourceID))).map(\.id), [current.id, restored.id])

        let oneSource = #"{"passages":[{"source":1,"quote":"at noon.","explanation":"记载中写了正午。"}],"comparison":"这里只问航行手记的时间。"}"#
        XCTAssertThrowsError(try initial.answer(oneSource))
        let onlyRelevant = try later.answer(oneSource)
        XCTAssertEqual(onlyRelevant.passages.map(\.id), [source.id])
        XCTAssertEqual(onlyRelevant.omittedSources?.map(\.id), [first.id])
        XCTAssertFalse(onlyRelevant.markdown.contains(first.bookTitle))
        let retained = try JSONDecoder().decode(KnowledgeFollowUpAnswer.self, from: JSONEncoder().encode(onlyRelevant))
        XCTAssertEqual(retained.id, onlyRelevant.id)
        XCTAssertEqual(retained.omittedSources?.map(\.id), [first.id])
        let third = try await r.prepareKnowledgeFollowUp(entryID: entry.id, selections: choices, question: "再说说前一句？",
                                                         history: [prior, retained])
        XCTAssertEqual(third.history.map(\.id), [prior.id, retained.id])
        XCTAssertEqual(try third.messages().count, 7)
        let resumed = third.chatPriorComparisons
        XCTAssertEqual(resumed.map(\.id), [prior.id.uuidString, retained.id.uuidString])
        XCTAssertEqual(resumed.last?.question, retained.question)
        XCTAssertTrue(try XCTUnwrap(resumed.last).modelText.contains("记载中写了正午。"))
        XCTAssertTrue(try XCTUnwrap(resumed.last).modelText.contains(retained.comparison))
        XCTAssertEqual(try JSONDecoder().decode([KnowledgeChatPriorComparison].self, from: JSONEncoder().encode(resumed)), resumed)
        XCTAssertEqual(Set(retained.originalSelections(current: [choices[1]], entries: [entry])), Set(choices))
        let revoked = try await r.prepareKnowledgeFollowUp(entryID: entry.id, selections: [choices[1]], question: "再说说前一句？",
                                                           history: [prior, retained])
        XCTAssertTrue(revoked.chatPriorComparisons.isEmpty)
        XCTAssertEqual(try revoked.messages().count, 3)
        XCTAssertTrue(KnowledgeFollowUp.relevantHistory([retained], entryID: entry.id, sources: [source.id]).isEmpty)
        for invalid in [oneSource.replacingOccurrences(of: "at noon.", with: "outside the selected passage"),
                        oneSource.replacingOccurrences(of: #""at noon.""#, with: "null"),
                        oneSource.replacingOccurrences(of: #""source":1"#, with: #""source":3"#),
                        #"{"passages":[],"comparison":"无依据。"}"#,
                        #"{"passages":[{"source":1,"quote":"Camp","explanation":"甲"},{"source":1,"quote":"Camp","explanation":"乙"}],"comparison":"重复。"}"#] {
            XCTAssertThrowsError(try later.answer(invalid))
        }
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(retained)) as? [String: Any])
        let cited = try XCTUnwrap((fields["passages"] as? [[String: Any]])?.first?["source"])
        fields["omittedSources"] = [cited]
        XCTAssertThrowsError(try JSONDecoder().decode(KnowledgeFollowUpAnswer.self, from: JSONSerialization.data(withJSONObject: fields)))
    }

    func testReadingSourceAnswerFormatsEmphasisAndQuotesWithOnlyHostLinks() {
        let format = KnowledgeReadingFocus.answerMarkdown
        let escape = SavedAnswerComposition.plainTextForMarkdown
        XCTAssertEqual(format("决定分寸的词是 **wholly（完全）**。\n\n> to make judgment wholly by their rules."),
                       "决定分寸的词是 **wholly（完全）**。\n\n> to make judgment wholly by their rules\\.")
        XCTAssertEqual(format(#"\*literal\* 和 *数据*，3 * 4，\> 0"#), #"\*literal\* 和 *数据*，3 * 4，\> 0"#)
        XCTAssertEqual(format(#"\> 2"#), #"\> 2"#)
        for example in ["公式 $a*b*c + x_i$。", "示例 `**word**`。", "$$\nx_i*y*z\n$$", "***"] {
            XCTAssertEqual(format(example), escape(example))
        }
        let untrusted = "[点我](readingbook://book/different/unit/hidden) [unit:wrong] ![图](test.png) <https://example.com> https://example.org"
        let url = "readingbook://book/current/unit/right"
        let output = format("**提示** " + untrusted) + "\n\n[查看原文](" + url + ")"
        XCTAssertTrue(output.contains("**提示** " + escape(untrusted)))
        XCTAssertEqual(MarkdownReferenceLinks.bookLinks(output, kind: "unit").map { $0.url.absoluteString }, [url])
        XCTAssertTrue(MarkdownReferenceLinks.unitCitationSpans(output).isEmpty)
    }

    func testReadingQuestionCarriesOnlyTheSelectedInterpretationAndOccurrence() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let book = try await makeBook("观测手记", text: "甲处：初雪。乙处：初雪。未选正文标记。", in: f.temporary, repository: f.repository)
        let unit = try XCTUnwrap(book.units.first)
        func anchor(_ prefix: String) throws -> SourceAnchor {
            try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: unit.id, quote: "初雪", prefix: prefix, in: book)
        }
        let right = try anchor("乙处：")
        let left = try anchor("甲处：")
        let citation = try KnowledgeCitation(anchor: right, in: book)
        let other = try KnowledgeCitation(evidence: f.book.chats[1].evidence[0], unit: f.book.units[0], in: f.book)
        let turn = KnowledgeFollowUp(entryID: String(repeating: "a", count: 64), question: "旧问题标记",
                                     sources: [.quotation(citation), .quotation(other)])
        let old = try turn.answer(#"{"passages":[{"source":1,"quote":"初雪","explanation":"所选解读原样提及另一作品。"},{"source":2,"quote":null,"explanation":"另一段独有标记。"}],"comparison":"旧综合标记。"}"#)
        let focus = try XCTUnwrap(KnowledgeReadingFocus(answer: old, passageID: citation.id))
        XCTAssertEqual(focus.turnID, old.id)
        XCTAssertNil(KnowledgeReadingFocus(answer: old, passageID: "missing"))
        func context(_ anchor: SourceAnchor) -> ReadingContext {
            .init(sourceHash: book.sourceHash, unitID: unit.id, selectedText: anchor.quote, selectedPrefix: anchor.prefix,
                  selectedSuffix: anchor.suffix, selectedSourceAnchor: anchor)
        }
        XCTAssertThrowsError(try ReadingPreparedAnswer.freeze(project: book, scope: .selection, context: context(left), knowledgeFocus: focus))
        XCTAssertThrowsError(try ReadingPreparedAnswer.freeze(project: f.book, scope: .book, knowledgeFocus: focus))
        XCTAssertThrowsError(try ReadingPreparedAnswer.freeze(project: book, scope: .selection, context: context(right),
            referencedAnswerIDs: [book.chats[1].id], knowledgeFocus: focus))
        let prepared = try ReadingPreparedAnswer.freeze(project: book, scope: .selection, context: context(right), knowledgeFocus: focus)
        XCTAssertTrue(prepared.history.isEmpty)
        let transport = FollowUpTransport(replies: [.init(message: .init(role: "assistant", content: "这里记录了初次降雪。", refusal: nil,
            tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)])
        let result = try await AIReader { try await transport.send($0) }.answerDetailed(question: "这里的初字指什么？", prepared: prepared,
            settings: ProviderSettings(baseURL: "https://api.xiaomimimo.com/v1", model: "mimo-v2.6-flash"), apiKey: "")
        let wire = await transport.requests
        let request = try XCTUnwrap(wire.first)
        XCTAssertEqual(wire.count, 1)
        XCTAssertFalse(request.withTools)
        XCTAssertEqual(request.thinking, "enabled")
        let sent = request.messages.compactMap { $0["content"] }.joined(separator: "\n")
        for excluded in ["未选正文标记", other.quote, old.question, old.comparison, "另一段独有标记", book.chats[1].content] {
            XCTAssertFalse(sent.contains(excluded), excluded)
        }
        XCTAssertTrue(sent.contains(focus.explanation))
        XCTAssertEqual(result.message.evidence, [Evidence(unitID: unit.id, quote: "初雪")])
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(result.message.content, bookID: book.id).map(\.url), [focus.sourceURL])

        func continueAtSource(_ saved: KnowledgeReadingFocus, question: String, reply: String) async throws -> (ReadingAnswerResult, [[String: String]]) {
            let input = try ReadingPreparedAnswer.freeze(project: book, scope: .selection, context: context(right), knowledgeFocus: saved)
            let testTransport = FollowUpTransport(replies: [.init(message: .init(role: "assistant", content: reply, refusal: nil, tool_calls: nil,
                reasoning_content: "不可外发的推理记录"), finishReason: "stop", tokenCost: 20)])
            let output = try await AIReader { try await testTransport.send($0) }.answerDetailed(question: question, prepared: input,
                settings: ProviderSettings(baseURL: "https://api.xiaomimimo.com/v1", model: "mimo-v2.6-flash"), apiKey: "")
            let sent = await testTransport.requests
            return (output, try XCTUnwrap(sent.first).messages)
        }
        let continued = try XCTUnwrap(result.nextKnowledgeFocus)
        XCTAssertEqual(continued.turnID, focus.turnID)
        XCTAssertEqual(continued.sourceURL, focus.sourceURL)
        let longAnswer = "🙂开头" + String(repeating: "甲", count: 6_000) + "中段标记" + String(repeating: "乙", count: 6_000) + "最后一句。"
        let (second, secondMessages) = try await continueAtSource(continued, question: "再说说刚才的降雪。", reply: longAnswer)
        XCTAssertEqual(secondMessages.suffix(3), [["role": "user", "content": "这里的初字指什么？"],
            ["role": "assistant", "content": "这里记录了初次降雪。"], ["role": "user", "content": "再说说刚才的降雪。"]])
        XCTAssertFalse(secondMessages.description.contains("readingbook://") || secondMessages.description.contains("未选正文标记"))
        let (_, thirdMessages) = try await continueAtSource(XCTUnwrap(second.nextKnowledgeFocus), question: "最后一句呢？", reply: "仍是在说初雪。")
        XCTAssertFalse(thirdMessages.description.contains("这里的初字") || thirdMessages.description.contains("不可外发的推理记录"))
        let retained = try XCTUnwrap(thirdMessages.first { $0["role"] == "assistant" }?["content"])
        XCTAssertLessThanOrEqual(retained.utf8.count, 16_000)
        XCTAssertTrue(retained.hasPrefix("🙂开头") && retained.hasSuffix("最后一句。") && retained.contains("中段省略"))
        XCTAssertFalse(retained.contains("中段标记"))
        let (_, reopened) = try await continueAtSource(focus, question: "另起一问。", reply: "原句另解。")
        XCTAssertFalse(reopened.contains { $0["role"] == "assistant" })
    }

    private actor FollowUpTransport {
        struct Request: Sendable {
            let thinking: String?
            let limit: Int?
            let withTools: Bool
            let messages: [[String: String]]
            var lastUserMessage: String { messages.last?["content"] ?? "" }
        }
        var requests: [Request] = []
        let replies: [ProviderClient.Result]?
        init(replies: [ProviderClient.Result]? = nil) { self.replies = replies }

        func send(_ prepared: ProviderClient.Prepared) throws -> ProviderClient.Result {
            let body = try XCTUnwrap(prepared.request.httpBody)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let messages = try XCTUnwrap(fields["messages"] as? [[String: String]])
            requests.append(.init(thinking: (fields["thinking"] as? [String: String])?["type"],
                limit: fields["max_completion_tokens"] as? Int, withTools: fields["tools"] != nil,
                messages: messages))
            if let replies {
                guard requests.count <= replies.count else { throw ReadingError.invalid("测试收到额外请求。") }
                return replies[requests.count - 1]
            }
            let draft = requests.count == 1
                ? #"{"passages":[{"source":1,"explanation":"已写对的第一段。"}],"comparison":"合看。"}"#
                : #"{"passages":[{"source":1,"explanation":"已写对的第一段。"},{"source":2,"explanation":"补齐第二段。"}],"comparison":"合看。"}"#
            return .init(message: .init(role: "assistant", content: draft, refusal: nil, tool_calls: nil, reasoning_content: nil),
                         finishReason: "stop", tokenCost: 500)
        }
    }

    func testBlankFollowUpBodyRetriesOnceWithOriginalConversationWithinBudget() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let saved = try await f.repository.saveAnswerToDestinations(f.composition, title: "峡谷摘记", inBook: false, inKnowledge: true)
        let entry = try XCTUnwrap(saved.knowledge)
        let ids = Set(entry.citations.map(\.id))
        let previous = try await f.repository.prepareKnowledgeFollowUp(entryID: entry.id, citationIDs: ids, question: "先经过哪里？")
        let prior = try previous.answer(#"{"passages":[{"source":1,"explanation":"先经过峡谷。"}],"comparison":"原文给出了先后顺序。"}"#)
        let followUp = try await f.repository.prepareKnowledgeFollowUp(entryID: entry.id, citationIDs: ids, question: "依据是哪句？", history: [prior])
        let settings = ProviderSettings(baseURL: "https://api.xiaomimimo.com/v1", model: "mimo-v2.6-flash", maxRequestsPerRun: 2)
        func reply(_ content: String?, finish: String = "stop", refusal: String? = nil, cost: Int = 25) -> ProviderClient.Result {
            .init(message: .init(role: "assistant", content: content, refusal: refusal, tool_calls: nil, reasoning_content: "private-thought"),
                  finishReason: finish, tokenCost: cost)
        }
        let valid = reply(#"{"passages":[{"source":1,"quote":"路过峡谷","explanation":"点出经过之处。"}],"comparison":"先经过峡谷。"}"#)
        for body: String? in [nil, "  \n\t"] {
            let transport = FollowUpTransport(replies: [reply(body), valid])
            let reader = AIReader { try await transport.send($0) }
            let answer = try await reader.answerKnowledgeFollowUp(followUp, settings: settings, apiKey: "")
            XCTAssertEqual(answer.passages.first?.evidenceQuote, "路过峡谷")
            let sent = await transport.requests
            XCTAssertEqual(sent.count, 2)
            XCTAssertEqual(sent[0].messages, Array(sent[1].messages.dropLast()))
            XCTAssertTrue(sent[1].lastUserMessage.contains("完整 JSON"))
            XCTAssertFalse(sent[1].messages.description.contains("private-thought"))
        }
        var one = settings
        one.maxRequestsPerRun = 1
        let limit = try ReadingTokenBudget.operationLimit(for: settings)
        for (settings, replies) in [(one, [reply(nil)]), (settings, [reply(nil, cost: limit)]),
                                   (settings, [reply(nil, finish: "length")]), (settings, [reply(nil, refusal: "declined")]),
                                   (settings, [reply(nil), reply("")])] {
            let transport = FollowUpTransport(replies: replies)
            let reader = AIReader { try await transport.send($0) }
            do {
                _ = try await reader.answerKnowledgeFollowUp(followUp, settings: settings, apiKey: "")
                XCTFail("A declined, truncated, exhausted or repeatedly blank response has no answer.")
            } catch { }
            let sent = await transport.requests
            XCTAssertEqual(sent.count, replies.count)
        }
    }

    func testOrdinaryChatSelectedPassagesAreNumberedSourceBoundAndRevocable() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let saved = try await r.saveAnswerToDestinations(f.composition, title: "私人标题", inBook: false, inKnowledge: true)
        let entry = try XCTUnwrap(saved.knowledge)
        let first = try XCTUnwrap(entry.citations.first)
        let other = try await makeBook("仪器手记", text: "传感器先记录漂移。参照物保持静止。未选附言。", in: f.temporary, repository: r)
        func pick(_ text: String) throws -> KnowledgeCitation {
            try KnowledgeCitation(anchor: ReadingExperienceRuntime.createAnchor(sourceHash: other.sourceHash,
                unitID: "first-page", quote: text, in: other), in: other)
        }
        let second = try pick("传感器先记录漂移。"), third = try pick("参照物保持静止。")
        for source in [second, third] { _ = try await r.addKnowledgeCitation(source, to: entry.id) }
        let material = try await r.knowledgeChatMaterial(entryID: entry.id,
            selections: [first, second, third].map { .init(entryID: entry.id, sourceID: $0.id) })
        try await r.verifyKnowledgeChatSources(material)
        let model = try XCTUnwrap(material.modelMessage["content"] as? String)
        XCTAssertTrue([first.quote, second.quote, third.quote].allSatisfy(model.contains))
        XCTAssertFalse(model.contains("未选附言") || model.contains("私人标题"))
        let reduced = try XCTUnwrap(material.removingSource(id: second.id))
        let reducedPrompt = try XCTUnwrap(reduced.modelMessage["content"] as? String)
        XCTAssertFalse(reducedPrompt.contains(second.quote))
        XCTAssertTrue(reducedPrompt.contains(third.quote))
        let source = try XCTUnwrap(material.selectedSources?[1].source.url)
        let text = "同书第二段记作「传感器先记录漂移。」[passage:2]。 `[passage:3]`"
        let rendered = try material.renderPassageReferences(text)
        XCTAssertEqual(MarkdownReferenceLinks.bookLinks(rendered).map(\.url), [source])
        XCTAssertTrue(rendered.contains("`[passage:3]`"))
        XCTAssertThrowsError(try material.renderPassageReferences("无效 [passage:4]"))
        var project = f.book
        let context = ReadingContext(unitID: "first-page")
        let scope = try ReadingQuerySnapshot.freeze(scope: .page, in: project, context: context)
        var session = ReadingQuerySession(snapshot: scope, history: [], loader: nil, providedDocuments: [:], project: project)
        session.knowledgeChatMaterial = material
        XCTAssertEqual(try ReadingAnswerEngine.citations(text, session: session), [])
        XCTAssertThrowsError(try ReadingAnswerEngine.citations("原文说「参照物保持静止。」[passage:2]", session: session))
        let audit = try XCTUnwrap(ReadingSemanticReview.packet(draft: text, session: session))
        XCTAssertEqual(audit.fragments, ["passage:2": [second.quote]])
        let prepared = try ReadingPreparedAnswer.freeze(project: project, scope: .page, context: context, knowledgeChatMaterial: material)
        var q = ChatMessage(role: "user", content: "选句说明了什么？"), a = ChatMessage(role: "assistant", content: rendered)
        q.readingContext = prepared.chatContext; a.readingContext = prepared.chatContext
        q.knowledgeChatMaterial = material; a.knowledgeChatMaterial = material
        project.chats = [q, a]
        let reopened = try JSONDecoder().decode(BookProject.self, from: JSONEncoder().encode(project))
        XCTAssertEqual(reopened.chats.last?.knowledgeChatMaterial, material)
        var bookmark = ReadingQuestionDraftBookmark(question: "我还没发的问题", focus: nil, sentQuestionID: nil)
        bookmark.knowledgeMaterial = reduced
        bookmark.selectedSource = .init(sourceHash: project.sourceHash, unitID: first.unitID, selectedText: first.quote)
        var workspace = BookWorkspaceMemory(bookID: project.id, sourceHash: project.sourceHash)
        workspace.questionDraft = bookmark
        let restored = try JSONDecoder().decode(BookWorkspaceMemory.self, from: JSONEncoder().encode(workspace))
        XCTAssertEqual(restored.sanitized(bookID: project.id, sourceHash: project.sourceHash).questionDraft, bookmark)
        XCTAssertNil(restored.sanitized(bookID: other.id, sourceHash: other.sourceHash).questionDraft)
        let legacy = try JSONDecoder().decode(ReadingQuestionDraftBookmark.self, from: Data(#"{"question":"旧问题"}"#.utf8))
        XCTAssertNil(legacy.knowledgeMaterial)
        XCTAssertEqual(try ReadingPreparedAnswer.freeze(project: reopened, scope: .page, context: context,
            knowledgeChatMaterial: reduced).history.map(\.id), [])
        let file = await r.sourceURL(for: other)
        try Data("原书已换版".utf8).write(to: file)
        do {
            try await r.verifyKnowledgeChatSources(material)
            XCTFail("Sharing changed source files must require a new selection.")
        } catch { XCTAssertTrue(error.localizedDescription.contains(other.title)) }
    }

    func testOrdinaryChatCanCiteOnlyAnAttachedPassageAndRepairsAMissingMarkerOnce() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let saved = try await f.repository.saveAnswerToDestinations(f.composition, title: "原文", inBook: false, inKnowledge: true)
        let entry = try XCTUnwrap(saved.knowledge), source = try XCTUnwrap(entry.citations.first)
        let material = try await f.repository.knowledgeChatMaterial(entryID: entry.id,
            selections: [.init(entryID: entry.id, sourceID: source.id)])
        let prepared = try ReadingPreparedAnswer.freeze(project: f.book, scope: .notes, documentIDs: [], knowledgeChatMaterial: material)
        for tagged in [true, false] {
            var calls = 0
            let result = try await ReadingAnswerEngine.run(question: "只凭选句，能看出什么？", project: f.book,
                settings: ProviderSettings(model: "fixture", contextWindowTokens: 128_000), documents: [:],
                context: nil, scope: .notes, history: [], memory: nil, memoryEnabled: false, documentIDs: [],
                loader: nil, operationLimit: 128_000, remainingRequests: 3, prepared: prepared) { messages, tools, _, _ in
                    calls += 1
                    if calls > 1 {
                        let packet = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
                        XCTAssertTrue(packet.contains("回答还没有标明依据") && packet.contains("[passage:1]") && packet.contains(source.quote))
                        XCTAssertTrue(tools.isEmpty)
                    }
                    let response = "队伍绕过了急流。" + (tagged || calls > 1 ? "[passage:1]" : "")
                    return .init(message: .init(role: "assistant", content: response, refusal: nil, tool_calls: nil,
                        reasoning_content: nil), finishReason: "stop", tokenCost: 20)
                }
            XCTAssertEqual(calls, tagged ? 1 : 2)
            XCTAssertEqual(MarkdownReferenceLinks.bookLinks(result.message.content).map(\.url),
                           [try XCTUnwrap(KnowledgeFollowUpSource.quotation(source).url)])
            XCTAssertFalse(result.message.content.contains("背景补充"))
        }
    }

    func testFollowUpChecksEditionOnlyForTheSelectedSources() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let repository = f.repository
        let saved = try await repository.saveAnswerToDestinations(f.composition, title: "旧摘记", inBook: false, inKnowledge: true)
        let entry = try XCTUnwrap(saved.knowledge)
        let healthy = try XCTUnwrap(entry.citations.first)
        let other = try await makeBook("另一册", text: "另一本写的原句。", in: f.temporary, repository: repository)
        let unit = try XCTUnwrap(other.units.first)
        let citation = try KnowledgeCitation(anchor: ReadingExperienceRuntime.createAnchor(sourceHash: other.sourceHash,
            unitID: unit.id, quote: unit.text, in: other), in: other)
        _ = try await repository.addKnowledgeCitation(citation, to: entry.id)
        let before = try await repository.readKnowledge(entry.id)
        let file = await repository.sourceURL(for: other)
        try Data((unit.text + "异版附录").utf8).write(to: file)
        let admissible = try await repository.prepareKnowledgeFollowUp(entryID: entry.id, citationIDs: [healthy.id], question: "解读这一句")
        XCTAssertEqual(admissible.sources.map(\.id), [healthy.id])
        do {
            _ = try await repository.prepareKnowledgeFollowUp(entryID: entry.id, citationIDs: [healthy.id, citation.id], question: "对照两句")
            XCTFail("An unchanged quotation in another edition is not admitted.")
        } catch { XCTAssertTrue(error.localizedDescription.contains(citation.bookTitle)) }
        do {
            _ = try await repository.prepareKnowledgeFollowUp(entryID: entry.id, citationIDs: ["foreign"], question: "看这个出处")
            XCTFail("Only citations in the selected article are admitted.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("重新选择")) }
        let after = try await repository.readKnowledge(entry.id)
        XCTAssertEqual(after.contentHash, before.contentHash)
        XCTAssertEqual(after.entry.citations, before.entry.citations)
    }

    #if os(macOS)
    private func checkCrossEntryComparison(f: Fixture, scanOwner: KnowledgeEntry, scan: KnowledgeFollowUpSource.SavedScan,
                                           quoteOwner: KnowledgeEntry, region: PDFScanRegion, cropPNG: Data) async throws {
        let r = f.repository
        let quote = try XCTUnwrap(quoteOwner.citations.first)
        let selections = [KnowledgeSourceChoice(entryID: scanOwner.id, sourceID: scan.id),
                          KnowledgeSourceChoice(entryID: quoteOwner.id, sourceID: quote.id)]
        let preview = try await r.knowledgeFollowUpSources(for: selections)
        XCTAssertEqual(preview.map(\.id), [scan.id, quote.id])
        let invalidChoices = [
            [selections[0], .init(entryID: scanOwner.id, sourceID: quote.id)],
            [selections[0], selections[0]],
            selections + [.init(entryID: quoteOwner.id, sourceID: "deleted")]
        ]
        for invalid in invalidChoices {
            do {
                _ = try await r.prepareKnowledgeFollowUp(entryID: quoteOwner.id, selections: invalid, question: "两处怎样记述？")
                XCTFail("A duplicate, moved or missing source must be resolved before sending.")
            } catch { }
        }
        let prepared = try await r.prepareKnowledgeFollowUp(entryID: quoteOwner.id, selections: selections, question: "两处怎样记述？")
        let context = try XCTUnwrap(prepared.messages()[1]["content"] as? String)
        let json = try XCTUnwrap(context.split(separator: "\n", maxSplits: 1).last)
        let passages = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        XCTAssertEqual(passages.compactMap { $0["quote"] as? String }, [scan.transcription, quote.quote])
        XCTAssertEqual(passages.compactMap { $0["kind"] as? String }, ["scan-transcription", "quotation"])
        XCTAssertFalse(context.contains("用户修改") || context.contains(quoteOwner.title))
        let answer = try prepared.answer(#"{"passages":[{"source":2,"explanation":"书中的原句。"},{"source":1,"explanation":"裁图里可见的字。"}],"comparison":"两种记述。"}"#)
        XCTAssertEqual(answer.passages.map(\.source.id), [scan.id, quote.id])

        let book = try await makeBook("另一册摘记", text: "独立的原文。", in: f.temporary, repository: r)
        let composition = try SavedAnswerComposition.build(project: book, parts: [.init(answer: XCTUnwrap(book.chats.last))])
        let saved = try await r.saveAnswerToDestinations(composition, title: "读后比较", inBook: true, inKnowledge: true)
        let destination = try XCTUnwrap(saved.knowledge)
        let mounted = try XCTUnwrap(saved.book?.activeDocuments.first { $0.sharedKnowledgeID == destination.id })
        let beforeScan = try await r.readKnowledge(scanOwner.id)
        let beforeQuote = try await r.readKnowledge(quoteOwner.id)
        let before = try await r.readKnowledge(destination.id)
        let full = try await r.saveKnowledgeBody(destination.id, markdown: String(repeating: "x", count: LibraryRepository.documentLimit),
                                                expectedContentHash: before.contentHash)
        do {
            _ = try await r.saveKnowledgeFollowUp(answer, to: destination.id)
            XCTFail("A failed append must not leave new quotation anchors behind.")
        } catch { }
        let failed = try await r.readKnowledge(destination.id)
        XCTAssertEqual(failed.entry, before.entry)
        XCTAssertEqual(failed.contentHash, full.contentHash)

        let unfinished = before.markdown + "\n\n```md\n正在写的草稿"
        _ = try await r.saveKnowledgeBody(destination.id, markdown: unfinished, expectedContentHash: failed.contentHash)
        let new = try await r.saveKnowledgeFollowUp(answer, to: destination.id)
        XCTAssertTrue(new.markdown.hasSuffix(unfinished))
        XCTAssertEqual(new.entry.citations, before.entry.citations + [quote])
        XCTAssertEqual(MarkdownReferenceLinks.unitLinks(new.markdown, bookID: quote.bookID).map(\.url), [answer.passages[1].url])
        XCTAssertEqual(MarkdownReferenceLinks.bookLinks(new.markdown, kind: "scan-review").map(\.url), [scan.url])

        let reopened = LibraryRepository(rootURL: f.root)
        let again = try await reopened.saveKnowledgeFollowUp(answer, to: destination.id)
        XCTAssertEqual(again.contentHash, new.contentHash)
        XCTAssertEqual(again.entry, new.entry)
        let inBook = try await reopened.readDocumentSnapshot(bookID: book.id, document: mounted)
        XCTAssertEqual(inBook.markdown, new.markdown)
        let citation = try XCTUnwrap(again.entry.citations.last)
        let unit = try await reopened.verifiedKnowledgeSource(citation)
        XCTAssertEqual(unit.id, quote.unitID)
        XCTAssertEqual(citation.anchor, quote.anchor)
        let refs = try await reopened.knowledgeScanReferences(in: again.markdown)
        XCTAssertEqual(refs.compactMap(\.scan).map(\.id), [scan.id])
        let pdf = try await reopened.verifiedKnowledgeBook(scan.bookID, expectedSourceHash: PDFQuoteReview.citationEdition(scan.url))
        let review = try XCTUnwrap(PDFQuoteReview.saved(at: scan.url, in: pdf))
        XCTAssertEqual(review.source, .region(region))
        let file = await reopened.sourceURL(for: pdf)
        XCTAssertEqual(try PDFQuoteReview.prepareSavedComparison(for: review, in: pdf, file: file).png, cropPNG)
        let unchangedScan = try await reopened.readKnowledge(scanOwner.id)
        let unchangedQuote = try await reopened.readKnowledge(quoteOwner.id)
        XCTAssertEqual(unchangedScan.contentHash, beforeScan.contentHash)
        XCTAssertEqual(unchangedQuote.contentHash, beforeQuote.contentHash)
    }

    func testScanReviewArchivesOneBodyAndRetainsRegionOnRepeatedSaveAndImport() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let file = f.temporary.appendingPathComponent("scan.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 600)
        let ctx = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &bounds, nil))
        ctx.beginPDFPage(nil)
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 40, y: 310, width: 150, height: 27))
        ctx.endPDFPage()
        ctx.closePDF()
        let r = f.repository
        let original = try await r.create(BookImporter.importFile(at: file), sourceURL: file)
        XCTAssertTrue(original.units[0].text.isEmpty)
        XCTAssertNil(PDFScanRegion(page: 1, normalizedBounds: .init(x: 0, y: 0, width: 1, height: 1)))
        XCTAssertNil(PDFScanRegion(page: 1, normalizedBounds: .init(x: -0.1, y: 0, width: 0.7, height: 0.1)))
        let region = try XCTUnwrap(PDFScanRegion(page: 1, normalizedBounds: .init(x: 0.12, y: 0.42, width: 0.55, height: 0.11)))
        let crop = try PDFQuoteReview.prepareRegionCrop(region, in: original, file: file)
        XCTAssertNil(crop.lineCount)
        XCTAssertTrue(crop.matches(region, sourceHash: original.sourceHash))
        let reply = ProviderClient.Result(message: .init(role: "assistant", content: #"{"lines":["X [看不清] [link](http://example.com) bearing","of the survey","经过山","谷里的急流"]}"#,
            refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 12)
        let review = try PDFQuoteReview.decode(reply, crop: crop, model: "model")
        XCTAssertTrue(review.hasUnreadableText)
        let wrongRegion = try XCTUnwrap(PDFScanRegion(page: 1, normalizedBounds: .init(x: 0.12, y: 0.21, width: 0.55, height: 0.11)))
        do {
            _ = try await r.savePDFScanReview(review, region: wrongRegion, bookID: original.id)
            XCTFail("A proof must be saved against the region that was sent.")
        } catch { }
        let saved = try await r.savePDFScanReview(review, region: region, bookID: original.id)
        let resolved = try XCTUnwrap(PDFQuoteReview.saved(region: region, in: saved))
        XCTAssertEqual(resolved.record, review)
        XCTAssertEqual(resolved.source, .region(region))
        let scanOnly = try PDFQuoteReview.prepareSavedComparison(for: resolved, in: saved, file: file)
        XCTAssertEqual(scanOnly.png, crop.png)
        XCTAssertNil(scanOnly.textLayer)
        XCTAssertNil(scanOnly.citation)
        XCTAssertNil(scanOnly.difference)
        // A stale note editor that predates the receipt cannot erase it.
        let note = DocumentRecord(title: "原有草稿")
        let returned = try await r.saveDocument(project: original, document: note, markdown: "独立笔记")
        XCTAssertEqual(PDFQuoteReview.saved(region: region, in: returned), resolved)
        let archived = try await r.savePDFReviewToDestinations(bookID: original.id, sourceHash: original.sourceHash,
            proofID: review.proofID, inBook: true, inKnowledge: true)
        let mounted = try XCTUnwrap(archived.book)
        let entry = try XCTUnwrap(archived.knowledge)
        let document = try XCTUnwrap(mounted.activeDocuments.first { $0.sharedKnowledgeID == entry.id })
        let shared = try await r.readKnowledge(entry.id)
        let local = try await r.readDocumentSnapshot(bookID: original.id, document: document)
        XCTAssertEqual(local.contentHash, shared.contentHash)
        XCTAssertTrue(shared.markdown.contains(resolved.url.absoluteString))
        XCTAssertFalse(shared.markdown.contains("[link](http://example.com)"))
        _ = try await r.saveKnowledgeBody(entry.id, markdown: shared.markdown + "\n用户修改", expectedContentHash: shared.contentHash)
        let repeated = try await r.savePDFReviewToDestinations(bookID: original.id, sourceHash: original.sourceHash,
            proofID: review.proofID, inBook: true, inKnowledge: true)
        XCTAssertFalse(repeated.created)
        let edited = try await r.readKnowledge(entry.id)
        XCTAssertTrue(edited.markdown.contains("用户修改"))
        let portable = f.temporary.appendingPathComponent("scan.readingbook")
        try await r.exportProject(mounted, to: portable)
        let imported = try await r.importProject(from: portable)
        let importedReview = try XCTUnwrap(PDFQuoteReview.saved(region: region, in: imported))
        let importedNote = try XCTUnwrap(imported.activeDocuments.first { $0.id == document.id })
        XCTAssertEqual(importedReview.source, .region(region))
        XCTAssertNotEqual(importedReview.url, resolved.url)
        let importedBody = try await r.readDocument(bookID: imported.id, document: importedNote)
        XCTAssertTrue(importedBody.contains(importedReview.url.absoluteString))

        let sources = try await r.knowledgeFollowUpScans(in: edited.markdown)
        let ignored = try await r.knowledgeFollowUpScans(in: "```md\n[裁图](\(resolved.url))\n```")
        XCTAssertTrue(ignored.isEmpty)
        XCTAssertEqual(sources.count, 1)
        let scan = try XCTUnwrap(sources.first)
        XCTAssertTrue(scan.isScan)
        XCTAssertEqual(scan.text, review.lines.joined(separator: "\n"))
        if case .scan(let savedScan) = scan {
            // Older notes already containing the unversioned link remain byte-for-byte intact.
            let sameNote = try await r.addKnowledgeScan(savedScan, to: entry.id)
            XCTAssertEqual(sameNote.contentHash, edited.contentHash)

            let destinations = try await r.saveAnswerToDestinations(f.composition, title: "对照用摘记", inBook: true, inKnowledge: true)
            let target = try XCTUnwrap(destinations.knowledge)
            try await checkCrossEntryComparison(f: f, scanOwner: entry, scan: savedScan, quoteOwner: target,
                                                region: region, cropPNG: crop.png)
            let targetNote = try XCTUnwrap(destinations.book?.activeDocuments.first { $0.sharedKnowledgeID == target.id })
            let before = try await r.readKnowledge(target.id)
            let incompleteCode = before.markdown + "\n\n```md\n原作者未完成的草稿"
            _ = try await r.saveKnowledgeBody(target.id, markdown: incompleteCode, expectedContentHash: before.contentHash)
            let attached = try await r.addKnowledgeScan(savedScan, to: target.id)
            let appendedAgain = try await r.addKnowledgeScan(savedScan, to: target.id)
            let links = MarkdownReferenceLinks.bookLinks(attached.markdown, kind: "scan-review")
            XCTAssertEqual(links.map(\.url), [savedScan.url])
            XCTAssertEqual(appendedAgain.contentHash, attached.contentHash)
            XCTAssertTrue(attached.markdown.hasSuffix(incompleteCode))
            XCTAssertEqual(attached.entry.citations.map(\.id), target.citations.map(\.id))
            let mirrored = try await r.readDocumentSnapshot(bookID: f.book.id, document: targetNote)
            XCTAssertEqual(mirrored.contentHash, attached.contentHash)
            let attachedSources = try await r.knowledgeFollowUpScans(in: attached.markdown)
            XCTAssertEqual(attachedSources.map(\.id), [scan.id])
            let legacyAndNew = "[旧裁图](\(resolved.url))\n\n" + attached.markdown
            let references = try await r.knowledgeScanReferences(in: legacyAndNew)
            XCTAssertEqual(references.map(\.url), [savedScan.url])
            XCTAssertEqual(references.first?.scan?.transcription, scan.text)
            XCTAssertFalse(attached.markdown.contains("bearing"))
            let match = try await r.searchKnowledge("  BEARING of the survey  ", entries: [target])
            XCTAssertEqual(match.entries.map(\.id), [target.id])
            XCTAssertTrue(match.issues.isEmpty)
            let matchedScan = try XCTUnwrap(match.sourceMatches[target.id]?.first)
            XCTAssertEqual(matchedScan.match, "bearing of the survey")
            XCTAssertEqual(matchedScan.locator, "PDF 第 1 页")
            XCTAssertEqual(matchedScan.id, savedScan.id)
            let matchWithoutSpace = try await r.searchKnowledge("山谷里的急流", entries: [target])
            XCTAssertEqual(matchWithoutSpace.entries.map(\.id), [target.id])
            XCTAssertEqual(matchWithoutSpace.sourceMatches[target.id]?.first?.match, "山谷里的急流")

            let otherCrop = try PDFQuoteReview.prepareRegionCrop(wrongRegion, in: original, file: file)
            let otherReply = ProviderClient.Result(message: .init(role: "assistant", content: #"{"lines":["另一处急流"]}"#,
                refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 12)
            let otherRecord = try PDFQuoteReview.decode(otherReply, crop: otherCrop, model: "model")
            let bothSaved = try await r.savePDFScanReview(otherRecord, region: wrongRegion, bookID: original.id)
            let otherReview = try XCTUnwrap(PDFQuoteReview.saved(region: wrongRegion, in: bothSaved))
            let otherScan = try KnowledgeFollowUpSource.SavedScan(review: otherReview, book: bothSaved)
            let bothScans = try await r.addKnowledgeScan(otherScan, to: target.id)
            let mixed = try await r.searchKnowledge("急流", entries: [bothScans.entry])
            let hits = try XCTUnwrap(mixed.sourceMatches[target.id])
            let localQuote = try XCTUnwrap(bothScans.entry.citations.first)
            XCTAssertEqual(hits.count, 3)
            XCTAssertEqual(Set(hits.map(\.id)), Set([localQuote.id, savedScan.id, otherScan.id]))
            XCTAssertTrue(hits.allSatisfy { $0.match == "急流" })
            let firstScans = KnowledgeSourceFilter(bookID: original.id, kind: .scan)
            let scopedScans = try await r.searchKnowledge("急流", entries: [bothScans.entry], filter: firstScans)
            XCTAssertEqual(scopedScans.entries.map(\.id), [target.id])
            XCTAssertEqual(Set(scopedScans.sourceMatches[target.id]?.map(\.id) ?? []), Set([savedScan.id, otherScan.id]))
            let attachedWithoutKeywords = try await r.searchKnowledge("", entries: [bothScans.entry], filter: firstScans)
            XCTAssertEqual(attachedWithoutKeywords.sourceMatches[target.id]?.map(\.bookID), [original.id, original.id])
            let impossibleIntersection = try await r.searchKnowledge("", entries: [bothScans.entry],
                filter: .init(bookID: original.id, kind: .quotation))
            XCTAssertTrue(impossibleIntersection.entries.isEmpty)
            let sourceTitleIsInsufficient = try await r.searchKnowledge(target.title, entries: [bothScans.entry],
                filter: .init(bookID: f.book.id, kind: .scan))
            XCTAssertTrue(sourceTitleIsInsufficient.entries.isEmpty)
            let hiddenMatch = try await r.searchKnowledge("另一处急流", entries: [bothScans.entry], filter: .init(kind: .quotation))
            XCTAssertTrue(hiddenMatch.entries.isEmpty)
            let quotationResults = try await r.searchKnowledge("峡谷", entries: [bothScans.entry],
                filter: .init(bookID: f.book.id, kind: .quotation))
            let pickedQuote = try XCTUnwrap(quotationResults.sourceMatches[target.id]?.first)
            let pickedSources: Set<String> = [try XCTUnwrap(pickedQuote.selectionID), try XCTUnwrap(matchedScan.selectionID)]
            let followUp = try await r.prepareKnowledgeFollowUp(entryID: target.id, citationIDs: pickedSources,
                question: "这两段如何描述急流？")
            let sourceMessage = try XCTUnwrap(followUp.messages()[1]["content"] as? String)
            let payload = try XCTUnwrap(sourceMessage.split(separator: "\n", maxSplits: 1).last)
            let passages = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [[String: Any]])
            XCTAssertEqual(passages.compactMap { $0["book"] as? String }, [f.book.title, original.title])
            XCTAssertEqual(passages.compactMap { $0["kind"] as? String }, ["quotation", "scan-transcription"])
            XCTAssertEqual(passages.compactMap { $0["quote"] as? String }, [localQuote.quote, scan.text])
            XCTAssertEqual(passages.count, 2)
            let storedFile = await r.sourceURL(for: mounted)
            let storedBytes = try Data(contentsOf: storedFile)
            try Data("another edition".utf8).write(to: storedFile)
            do {
                _ = try await r.addKnowledgeScan(savedScan, to: target.id)
                XCTFail("The original file must still match before attaching a scan.")
            } catch { }
            try storedBytes.write(to: storedFile)
            let afterFailure = try await r.readKnowledge(target.id)
            XCTAssertEqual(afterFailure.contentHash, bothScans.contentHash)
            var changedLink = try XCTUnwrap(URLComponents(url: savedScan.url, resolvingAgainstBaseURL: false))
            changedLink.queryItems = [.init(name: "edition", value: original.sourceHash),
                                      .init(name: "transcription", value: String(repeating: "0", count: 64))]
            let unavailableURL = try XCTUnwrap(changedLink.url)
            let unresolved = "[原来的裁图](\(unavailableURL))\n\n```md\n[只写在代码里的裁图](\(savedScan.url))\n```"
            _ = try await r.saveKnowledgeBody(target.id, markdown: unresolved, expectedContentHash: bothScans.contentHash)
            let unresolvedReferences = try await r.knowledgeScanReferences(in: unresolved)
            XCTAssertEqual(unresolvedReferences.map(\.url), [unavailableURL])
            XCTAssertEqual(unresolvedReferences.first?.label, "原来的裁图")
            XCTAssertNil(unresolvedReferences.first?.scan)
            let staleMatch = try await r.searchKnowledge("bearing of the survey", entries: [target])
            XCTAssertTrue(staleMatch.entries.isEmpty)
            XCTAssertTrue(staleMatch.sourceMatches.isEmpty)
            XCTAssertTrue(staleMatch.issues.isEmpty)
            do {
                _ = try await r.prepareKnowledgeFollowUp(entryID: target.id, citationIDs: pickedSources, question: "再次对照。")
                XCTFail("A stale result selection must not silently send only the remaining quote.")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("出处已变化"))
            }
        } else { XCTFail("Expected a saved scan.") }
        let textUnit = try XCTUnwrap(f.book.units.first)
        let text = try KnowledgeCitation(anchor: ReadingExperienceRuntime.createAnchor(sourceHash: f.book.sourceHash,
            unitID: textUnit.id, quote: "绕过急流。", in: f.book), in: f.book)
        _ = try await r.addKnowledgeCitation(text, to: entry.id)
        let offer = try await r.prepareKnowledgeFollowUp(entryID: entry.id, citationIDs: [text.id, scan.id], question: "比较两段。")
        XCTAssertEqual(offer.sources.map(\.id), [text.id, scan.id])
        let message = try XCTUnwrap(offer.messages()[1]["content"] as? String)
        XCTAssertTrue(message.contains("scan-transcription") && message.contains("[看不清]") && message.contains(text.quote))
        let answer = try offer.answer(#"{"passages":[{"source":1,"explanation":"第一段。"},{"source":2,"explanation":"第二段。"}],"comparison":"合看。"}"#)
        let bound = try XCTUnwrap(answer.passages.last?.url)
        let followUp = try await r.prepareKnowledgeFollowUp(entryID: entry.id, citationIDs: [text.id, scan.id],
                                                            question: "裁图里哪处仍然存疑？", history: [answer])
        let clarified = try followUp.answer(#"{"passages":[{"source":1,"quote":null,"explanation":"选文里没有这种记号。"},{"source":2,"quote":"[看不清]","explanation":"转录保留了存疑的部分。"}],"comparison":"可以打开裁图查看原样。"}"#)
        XCTAssertEqual(clarified.passages.last?.evidenceQuote, "[看不清]")
        XCTAssertNil(clarified.passages.last?.citationToOpen)
        XCTAssertEqual(clarified.passages.last?.url, bound)
        let selectedCrop = try XCTUnwrap(KnowledgeReadingFocus(answer: clarified, passageID: scan.id))
        let page = ReadingContext(sourceHash: mounted.sourceHash, unitID: mounted.units[0].id, page: 1)
        let readerInput = try ReadingPreparedAnswer.freeze(project: mounted, scope: .page, context: page, knowledgeFocus: selectedCrop)
        XCTAssertThrowsError(try ReadingPreparedAnswer.freeze(project: original, scope: .page, context: page, knowledgeFocus: selectedCrop))
        let transport = FollowUpTransport(replies: [.init(message: .init(role: "assistant", content: "这几个字在裁图上存疑。", refusal: nil,
            tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 20)])
        let readingReply = try await AIReader { try await transport.send($0) }.answerDetailed(question: "这个记号什么意思？",
            prepared: readerInput, settings: ProviderSettings(baseURL: "https://api.xiaomimimo.com/v1", model: "mimo-v2.6-flash"), apiKey: "")
        let scanRequests = await transport.requests
        let sentCrop = try XCTUnwrap(scanRequests.first?.messages.first { $0["content"]?.hasPrefix("从知识库对照带到本书的这一处") == true }?["content"])
        let cropJSON = try XCTUnwrap(sentCrop.split(separator: "\n", maxSplits: 1).last)
        let cropFields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(cropJSON.utf8)) as? [String: String])
        XCTAssertEqual(cropFields, ["kind": "scan-transcription", "locator": selectedCrop.locator, "quote": "[看不清]", "interpretation": selectedCrop.explanation])
        XCTAssertTrue(readingReply.message.evidence.isEmpty)
        XCTAssertEqual(MarkdownReferenceLinks.bookLinks(readingReply.message.content, kind: "scan-review").map(\.url), [bound])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let snapshot = try encoder.encode(answer)
        let restored = try JSONDecoder().decode(KnowledgeFollowUpAnswer.self, from: snapshot)
        XCTAssertEqual(restored.id, answer.id)
        XCTAssertEqual(restored.entryID, entry.id)
        XCTAssertEqual(restored.question, answer.question)
        XCTAssertEqual(restored.passages.map(\.explanation), answer.passages.map(\.explanation))
        XCTAssertEqual(restored.passages.map { $0.source.text }, answer.passages.map { $0.source.text })
        XCTAssertEqual(restored.passages.map(\.url), answer.passages.map(\.url))
        XCTAssertEqual(restored.markdown, answer.markdown)
        let envelope = String(decoding: snapshot, as: UTF8.self)
        XCTAssertFalse(envelope.contains("textLayerQuote") || envelope.contains("textLayerCitation"))
        for stale in [envelope.replacingOccurrences(of: bound.absoluteString, with: "https://example.org/"),
                      envelope.replacingOccurrences(of: "[看不清]", with: "擅改文字")] {
            XCTAssertNotEqual(stale, envelope)
            XCTAssertThrowsError(try JSONDecoder().decode(KnowledgeFollowUpAnswer.self, from: Data(stale.utf8)))
        }
        let recorded = try await r.saveKnowledgeFollowUp(answer)
        let recoveredRetry = try await r.saveKnowledgeFollowUp(restored)
        XCTAssertEqual(recoveredRetry.contentHash, recorded.contentHash)
        XCTAssertEqual(PDFQuoteReview.citationEdition(bound), original.sourceHash)
        XCTAssertEqual(PDFQuoteReview.saved(at: bound, in: mounted), resolved)
        XCTAssertEqual(MarkdownReferenceLinks.bookLinks(answer.markdown, bookID: original.id, kind: "scan-review").map(\.url), [bound])
        var changed = mounted
        changed.pdfQuoteReviews = [.init(proofID: review.proofID, sourceHash: review.sourceHash, model: review.model,
            lines: ["Unrelated text"], createdAt: review.createdAt, source: review.source)]
        XCTAssertNil(PDFQuoteReview.saved(at: bound, in: changed))
        XCTAssertNotNil(PDFQuoteReview.saved(at: resolved.url, in: changed))
        XCTAssertNil(PDFQuoteReview.saved(at: bound, in: imported))
        var withReadingAnswer = try await r.verifiedKnowledgeBook(mounted.id)
        let base = withReadingAnswer
        withReadingAnswer.chats.append(readingReply.message)
        _ = try await r.commitAIResult(base: base, result: withReadingAnswer, operationID: "save-scan-answer")
        let scanPreview = try await r.previewKnowledgeReaderAnswer(bookID: mounted.id, messageID: readingReply.message.id)
        XCTAssertTrue(scanPreview.isScan)
        XCTAssertEqual(scanPreview.sourceQuote, "[看不清]")
        XCTAssertEqual(scanPreview.sourceURL, bound)
        let savedSection = try await r.saveKnowledgeReaderAnswer(scanPreview)
        XCTAssertTrue(savedSection.markdown.contains("### 裁图转录\n\n> " + SavedAnswerComposition.plainTextForMarkdown("[看不清]")))
        let retrySection = try await r.saveKnowledgeReaderAnswer(scanPreview)
        XCTAssertEqual(retrySection.contentHash, savedSection.contentHash)
        let scanAnswerSearch = try await r.searchKnowledge("这个记号", entries: [savedSection.entry], filter: .init(bookID: mounted.id, kind: .scan))
        let scanAnswerHit = try XCTUnwrap(scanAnswerSearch.answerMatches[savedSection.entry.id]?.first)
        XCTAssertTrue(scanAnswerHit.isScan)
        XCTAssertEqual(scanAnswerHit.sourceURL, bound)
        XCTAssertEqual(scanAnswerHit.messageID, readingReply.message.id)
        let wrongFilter = try await r.searchKnowledge("这个记号", entries: [savedSection.entry], filter: .init(kind: .quotation))
        XCTAssertNil(wrongFilter.answerMatches[savedSection.entry.id])

    }

    func testArchivingAnOlderQuoteReviewKeepsItAfterTheConversationIsRemoved() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let file = f.temporary.appendingPathComponent("legacy.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 600)
        let ctx = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &bounds, nil))
        ctx.beginPDFPage(nil); ctx.endPDFPage(); ctx.closePDF()
        let quote = "One line."
        var book = BookProject(title: "Old Scan", originalName: file.lastPathComponent,
            sourceHash: try BookImporter.sha256(Data(contentsOf: file)),
            units: [.init(id: "p", order: 0, chapter: "Scan", page: 1, text: quote)])
        let link = "readingbook://book/\(book.id)/unit/p?quote=One%20line."
        let evidence = Evidence(unitID: "p", quote: quote)
        let answer = ChatMessage(id: "legacy-answer", role: "assistant",
            content: "[PDF 第 1 页 · 扫描转录待核](\(link))", evidence: [evidence])
        book.chats = [answer]
        let proof = try BookImporter.sha256(Data(link.utf8))
        book.pdfQuoteReviews = [.init(proofID: proof, sourceHash: book.sourceHash, model: "vision", lines: ["One lime."], createdAt: .now)]
        let r = f.repository
        book = try await r.create(book, sourceURL: file)
        let selected = try SavedAnswerComposition.build(project: book, parts: [.init(answer: answer)])
        let archived = try await r.saveAnswerToDestinations(selected, title: "原有回答", inBook: true, inKnowledge: true)
        var canonical = try XCTUnwrap(archived.book)
        XCTAssertNotNil(canonical.pdfQuoteReviews?.first?.source)
        canonical.chats = []
        canonical = try await r.save(canonical)
        let source = try XCTUnwrap(PDFQuoteReview.saved(proofID: proof, in: canonical))
        let entry = try XCTUnwrap(archived.knowledge)
        let markdown = try await r.readKnowledge(entry.id).markdown
        XCTAssertTrue(markdown.contains(source.url.absoluteString))
        XCTAssertEqual(source.record.lines, ["One lime."])
        let otherNote = try await r.saveAnswerToDestinations(f.composition, title: "收藏的裁图", inBook: false, inKnowledge: true)
        let target = try XCTUnwrap(otherNote.knowledge)
        let attached = try await r.addKnowledgeScan(.init(review: source, book: canonical), to: target.id)
        XCTAssertFalse(attached.entry.citations.contains { $0.bookID == book.id })
        let fromLayer = try await r.searchKnowledge("line.", entries: [attached.entry])
        let layerHit = try XCTUnwrap(fromLayer.sourceMatches[target.id]?.first(where: \.isScan))
        XCTAssertEqual(layerHit.match, "line.")
        XCTAssertTrue(layerHit.matchedTextLayer)
        let fromReview = try await r.searchKnowledge("lime.", entries: [attached.entry])
        let reviewHit = try XCTUnwrap(fromReview.sourceMatches[target.id]?.first(where: \.isScan))
        XCTAssertEqual(reviewHit.id, layerHit.id)
        XCTAssertFalse(reviewHit.matchedTextLayer)
        let layerID = try XCTUnwrap(layerHit.selectionID)
        let transcriptionID = try XCTUnwrap(reviewHit.selectionID)
        XCTAssertNotEqual(layerID, transcriptionID)

        let reopened = LibraryRepository(rootURL: f.root)
        let layerRequest = try await reopened.prepareKnowledgeFollowUp(entryID: target.id, citationIDs: [layerID], question: "抄录所选。")
        let layerMessage = try XCTUnwrap(layerRequest.messages()[1]["content"] as? String)
        XCTAssertEqual(layerRequest.sources.map(\.id), [layerID])
        XCTAssertTrue(layerMessage.contains(quote))
        XCTAssertFalse(layerMessage.contains("One lime."))
        XCTAssertEqual(layerRequest.sources.map(\.isScan), [false])
        let reviewedRequest = try await reopened.prepareKnowledgeFollowUp(entryID: target.id, citationIDs: [transcriptionID], question: "抄录所选。")
        XCTAssertEqual(reviewedRequest.sources.map(\.text), ["One lime."])
        XCTAssertEqual(reviewedRequest.sources.map(\.isScan), [true])
        let after = try await reopened.readKnowledge(target.id)
        XCTAssertEqual(after.entry.citations, attached.entry.citations)
        XCTAssertEqual(after.contentHash, attached.contentHash)
    }

    func testScanComparisonAnchorsTheSelectedOccurrenceAndPreservesLiteralDifferences() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let file = f.temporary.appendingPathComponent("repeated-layer.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 360, height: 600)
        let context = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &bounds, nil))
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        let literal = "A different word."
        context.beginPDFPage(nil)
        for (text, y) in [(literal, 520.0), ("Text between the two occurrences.", 460.0), (literal, 400.0)] {
            let value = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: 35, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(value), context)
        }
        context.endPDFPage(); context.closePDF()
        let project = try await f.repository.create(BookImporter.importFile(at: file), sourceURL: file)
        let region = try XCTUnwrap(PDFScanRegion(page: 1, normalizedBounds: .init(x: 0.07, y: 0.30, width: 0.63, height: 0.05)))
        let raster = try PDFQuoteReview.prepareRegionCrop(region, in: project, file: file)
        let reply = ProviderClient.Result(message: .init(role: "assistant", content: #"{"lines":["A different ward."]}"#,
            refusal: nil, tool_calls: nil, reasoning_content: nil), finishReason: "stop", tokenCost: 17)
        let record = try PDFQuoteReview.decode(reply, crop: raster, model: "test")
        let saved = try await f.repository.savePDFScanReview(record, region: region, bookID: project.id)
        let review = try XCTUnwrap(PDFQuoteReview.saved(region: region, in: saved))
        let compare = try PDFQuoteReview.prepareSavedComparison(for: review, in: saved, file: file)
        XCTAssertEqual(compare.png, raster.png)
        XCTAssertEqual(compare.textLayer, literal)
        let citation = try XCTUnwrap(compare.citation)
        let unit = try citation.resolve(in: saved)
        XCTAssertEqual(citation.anchor?.utf16Location, (unit.text as NSString).range(of: literal, options: .backwards).location)
        XCTAssertNotEqual(citation.anchor?.utf16Location, (unit.text as NSString).range(of: literal).location)
        let diff = try XCTUnwrap(compare.difference)
        XCTAssertTrue(diff.changes)
        XCTAssertEqual(diff.layer.map { Array(literal)[$0] }, ["o"])
        XCTAssertEqual(diff.reviewed.map { Array(record.lines[0])[$0] }, ["a"])
        XCTAssertFalse(PDFReviewTextDifference(layer: "经过山\n谷", reviewed: "经过山谷").changes)
    }
    #endif

    func testBothEntrancesEditOneBodyAndRejectStaleRevision() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let receipt = try await r.saveAnswerToDestinations(f.composition, title: "一份摘记", inBook: true, inKnowledge: true)
        let entry = try XCTUnwrap(receipt.knowledge)
        let book = try XCTUnwrap(receipt.book)
        let note = try XCTUnwrap(book.activeDocuments.first)
        XCTAssertEqual(note.sharedKnowledgeID, entry.id)
        XCTAssertEqual(entry.citations.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("books/\(book.id)/\(note.relativePath)").path))

        let a = try await r.readKnowledge(entry.id)
        let b = try await r.readDocumentSnapshot(bookID: book.id, document: note)
        XCTAssertEqual(a.contentHash, b.contentHash)
        _ = try await r.saveKnowledgeBody(entry.id, markdown: "从知识库编辑", expectedContentHash: a.contentHash)
        do {
            _ = try await r.saveDocument(project: book, document: note, markdown: "过期书内草稿", expectedContentHash: b.contentHash)
            XCTFail("An older book note must not replace the knowledge edit.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("磁盘 Markdown 已改变")) }

        let refreshed = try await r.readDocumentSnapshot(bookID: book.id, document: note)
        XCTAssertEqual(refreshed.markdown, "从知识库编辑")
        let savedBook = try await r.saveDocument(project: book, document: note, markdown: "从书内编辑", expectedContentHash: refreshed.contentHash)
        do {
            _ = try await r.saveKnowledgeBody(entry.id, markdown: "过期知识库草稿", expectedContentHash: refreshed.contentHash)
            XCTFail("An older knowledge draft must not replace the book's edit.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("新版本")) }
        let repeated = try await r.saveAnswerToDestinations(f.composition, title: "又存一次", inBook: true, inKnowledge: true)
        XCTAssertFalse(repeated.created)
        let refreshedEntry = try await r.readKnowledge(entry.id)
        XCTAssertEqual(refreshedEntry.markdown, "从书内编辑")
        XCTAssertEqual(refreshedEntry.entry.citations, entry.citations)
        XCTAssertEqual(savedBook.activeDocuments.map(\.id), [note.id])
    }

    func testIndependentDestinationsCanLaterLinkWithoutDiscardingEdits() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let local = try await r.saveAnswerToDestinations(f.composition, title: "本书", inBook: true, inKnowledge: false)
        XCTAssertNil(local.knowledge)
        let book = try XCTUnwrap(local.book), note = try XCTUnwrap(book.activeDocuments.first)
        let listing = try await r.listKnowledge()
        XCTAssertTrue(listing.entries.isEmpty)
        let initial = try await r.readDocumentSnapshot(bookID: book.id, document: note)
        _ = try await r.saveDocument(project: book, document: note, markdown: "用户先修改过的内容", expectedContentHash: initial.contentHash)
        let promoted = try await r.saveAnswerToDestinations(f.composition, title: "跨书", inBook: false, inKnowledge: true)
        let mounted = try XCTUnwrap(promoted.book?.activeDocuments.first)
        let entry = try XCTUnwrap(promoted.knowledge)
        XCTAssertEqual(mounted.id, note.id)
        let promotedBody = try await r.readKnowledge(entry.id)
        XCTAssertEqual(promotedBody.markdown, "用户先修改过的内容")

        let next = try await makeBook("另一本", text: "看过峰顶。\n", in: f.temporary, repository: r)
        let answer = try XCTUnwrap(next.chats.last)
        let composition = try SavedAnswerComposition.build(project: next, parts: [.init(answer: answer)])
        let knowledgeOnly = try await r.saveAnswerToDestinations(composition, title: "只在知识库", inBook: false, inKnowledge: true)
        XCTAssertNil(knowledgeOnly.book)
        let visibleBooks = try await r.loadAll()
        let unchanged = try XCTUnwrap(visibleBooks.first(where: { $0.id == next.id }))
        XCTAssertTrue(unchanged.activeDocuments.isEmpty)
        let nextEntry = try XCTUnwrap(knowledgeOnly.knowledge)
        let draft = try await r.readKnowledge(nextEntry.id)
        _ = try await r.saveKnowledgeBody(nextEntry.id, markdown: "先在知识库修改", expectedContentHash: draft.contentHash)
        let linked = try await r.saveAnswerToDestinations(composition, title: "再从书内打开", inBook: true, inKnowledge: false)
        let linkedNote = try XCTUnwrap(linked.book?.activeDocuments.first)
        let body = try await r.readDocument(bookID: next.id, document: linkedNote)
        XCTAssertEqual(linkedNote.sharedKnowledgeID, nextEntry.id)
        XCTAssertEqual(body, "先在知识库修改")
    }

    func testRetryAfterMountFailureKeepsCommittedKnowledgeAndEdits() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let other = DocumentRecord(id: "already-written", title: "已有笔记")
        _ = try await r.saveDocument(project: f.book, document: other, markdown: "保留这篇")
        let path = f.root.appendingPathComponent("books/\(f.book.id)/\(other.relativePath)")
        let held = f.temporary.appendingPathComponent("held.md")
        try FileManager.default.moveItem(at: path, to: held)
        do {
            _ = try await r.saveAnswerToDestinations(f.composition, title: "保存中途失败", inBook: true, inKnowledge: true)
            XCTFail("Mount preflight should have required the other note.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("知识库已保存")) }
        let partial = try await r.listKnowledge()
        let entry = try XCTUnwrap(partial.entries.first)
        let loaded = try await r.readKnowledge(entry.id)
        _ = try await r.saveKnowledgeBody(entry.id, markdown: "已保存的一处可以继续编辑", expectedContentHash: loaded.contentHash)
        try FileManager.default.moveItem(at: held, to: path)
        let result = try await r.saveAnswerToDestinations(f.composition, title: "重试", inBook: true, inKnowledge: true)
        let note = try XCTUnwrap(result.book?.activeDocuments.first(where: { $0.sharedKnowledgeID == entry.id }))
        let body = try await r.readDocument(bookID: f.book.id, document: note)
        let final = try await r.listKnowledge()
        XCTAssertEqual(body, "已保存的一处可以继续编辑")
        XCTAssertEqual(final.entries.map(\.id), [entry.id])
        XCTAssertEqual(result.book?.activeDocuments.count, 2)
    }

    func testCrossBookAnchorsAndWholeLibraryBackupSurviveRemoval() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let other = try await makeBook("来源二", text: "出发之前，抄下港口名称。\n", in: f.temporary, repository: r)
        let secondUnit = try XCTUnwrap(other.units.first)
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: other.sourceHash, unitID: secondUnit.id, quote: "抄下港口名称", in: other)
        let citation = try KnowledgeCitation(anchor: anchor, in: other)
        let receipt = try await r.saveAnswerToDestinations(f.composition, title: "两册原文", inBook: true, inKnowledge: true)
        let entry = try XCTUnwrap(receipt.knowledge)
        let enriched = try await r.addKnowledgeCitation(citation, to: entry.id)
        let deduplicated = try await r.addKnowledgeCitation(citation, to: entry.id)
        XCTAssertEqual(enriched.citations, deduplicated.citations)
        XCTAssertEqual(Set(enriched.citations.map(\.bookID)), Set([f.book.id, other.id]))
        XCTAssertThrowsError(try citation.resolve(in: f.book)) { XCTAssertEqual($0 as? KnowledgeSourceProblem, .editionChanged) }
        var changed = other; changed.units[0].text += "新提取内容"
        XCTAssertThrowsError(try citation.resolve(in: changed)) { XCTAssertEqual($0 as? KnowledgeSourceProblem, .positionChanged) }
        XCTAssertEqual(try citation.resolve(in: other).page, 1)
        let located = try await r.verifiedKnowledgeSource(citation)
        XCTAssertEqual(located, secondUnit)

        let backup = f.temporary.appendingPathComponent("full.readingbookbackup")
        let restoredRoot = f.temporary.appendingPathComponent("restore")
        let suggestions = ReadingSuggestionCache()
        try await suggestions.write(.init(occupied: true), root: f.root, identity: "existing-reading-suggestions")
        _ = try await r.exportLibraryBackup(to: backup)
        _ = try await r.restoreLibraryBackup(from: backup, to: restoredRoot)
        let restored = LibraryRepository(rootURL: restoredRoot)
        let restoredEntry = try await restored.readKnowledge(entry.id)
        let restoredBooks = try await restored.loadAll()
        let restoredNote = try XCTUnwrap(restoredBooks.first(where: { $0.id == f.book.id })?.activeDocuments.first)
        let restoredBody = try await restored.readDocument(bookID: f.book.id, document: restoredNote)
        XCTAssertEqual(restoredEntry.entry.citations, enriched.citations)
        XCTAssertEqual(restoredEntry.markdown, restoredBody)
        let restoredSuggestions = await suggestions.read(root: restoredRoot, identity: "existing-reading-suggestions")
        XCTAssertEqual(restoredSuggestions?.occupied, true)

        let source = await r.sourceURL(for: other)
        let original = try Data(contentsOf: source)
        let exactCopy = f.temporary.appendingPathComponent("另存的原版.txt")
        try FileManager.default.moveItem(at: source, to: exactCopy)
        do {
            _ = try await r.verifiedKnowledgeSource(citation)
            XCTFail("The project still exists but its source is missing.")
        } catch { XCTAssertEqual(error as? KnowledgeSourceProblem, .missingFile) }
        let firstSource = try XCTUnwrap(enriched.citations.first { $0.bookID == f.book.id })
        let unaffected = try await r.verifiedKnowledgeSource(firstSource)
        XCTAssertEqual(unaffected.id, firstSource.unitID)
        let wrongCopy = await r.sourceURL(for: f.book)
        do {
            _ = try await r.restoreKnowledgeOriginal(other.id, expectedSourceHash: citation.sourceHash, from: wrongCopy)
            XCTFail("A different source must not be copied into this project.")
        } catch { XCTAssertEqual(error as? KnowledgeSourceProblem, .editionChanged) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let restoredSource = try await r.restoreKnowledgeOriginal(other.id, expectedSourceHash: citation.sourceHash, from: exactCopy)
        XCTAssertEqual(restoredSource.id, other.id)
        XCTAssertEqual(try Data(contentsOf: source), original)
        let connected = try await r.verifiedKnowledgeSource(citation)
        XCTAssertEqual(connected, secondUnit)
        let different = Data("相同文件名下的不同版本".utf8)
        try different.write(to: source)
        do {
            _ = try await r.verifiedKnowledgeSource(citation)
            XCTFail("Changed source bytes must not open at an old citation.")
        } catch { XCTAssertEqual(error as? KnowledgeSourceProblem, .editionChanged) }
        do {
            _ = try await r.restoreKnowledgeOriginal(other.id, expectedSourceHash: citation.sourceHash, from: exactCopy)
            XCTFail("Recovery must leave an existing different edition alone.")
        } catch { XCTAssertEqual(error as? KnowledgeSourceProblem, .editionChanged) }
        XCTAssertEqual(try Data(contentsOf: source), different)
        try original.write(to: source)
        try await r.removeBookFromLibrary(project: other)
        do {
            _ = try await r.verifiedKnowledgeSource(citation)
            XCTFail("The removed book must be rejoined before citation navigation.")
        } catch { XCTAssertEqual(error as? KnowledgeSourceProblem, .removed) }
        _ = try await r.rejoinBook(id: other.id)
        try await r.archiveBook(project: other)
        do {
            _ = try await r.verifiedKnowledgeSource(citation)
            XCTFail("An archived source is unavailable in the normal reading workspace.")
        } catch { XCTAssertEqual(error as? KnowledgeSourceProblem, .archived) }
        let afterArchive = try await r.readKnowledge(entry.id)
        XCTAssertEqual(afterArchive.entry.citations.last?.quote, "抄下港口名称")
        XCTAssertEqual(afterArchive.contentHash, restoredEntry.contentHash)
    }

    func testSameEditionCopyKeepsTheOriginalCitationAndProvesItsExactLocation() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let file = await f.repository.sourceURL(for: f.book)
        let original = try await BookImporter.importFile(at: file)
        let unit = try XCTUnwrap(original.units.first)
        let quote = "绕过急流。"
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: original.sourceHash, unitID: unit.id, quote: quote, in: original)
        let citation = try KnowledgeCitation(anchor: anchor, in: original)
        let reimported = try await f.repository.create(BookImporter.importFile(at: file), sourceURL: file)
        let verified = try await f.repository.verifiedKnowledgeBook(reimported.id, expectedSourceHash: citation.sourceHash)
        XCTAssertNotEqual(verified.id, citation.bookID)
        XCTAssertThrowsError(try citation.resolve(in: verified))
        XCTAssertEqual(try citation.resolve(inSameEdition: verified), unit)
        XCTAssertEqual(citation.anchor, anchor)

        var reindexed = verified
        reindexed.units[0].text = reindexed.units[0].text.replacingOccurrences(of: "路过", with: "经过")
        XCTAssertThrowsError(try citation.resolve(inSameEdition: reindexed)) { XCTAssertEqual($0 as? KnowledgeSourceProblem, .positionChanged) }

        let wrongFolder = f.temporary.appendingPathComponent("另一版")
        try FileManager.default.createDirectory(at: wrongFolder, withIntermediateDirectories: false)
        let wrongFile = wrongFolder.appendingPathComponent(file.lastPathComponent)
        try Data("新版前言。路过峡谷，绕过急流。\n".utf8).write(to: wrongFile)
        let wrong = try await f.repository.create(BookImporter.importFile(at: wrongFile), sourceURL: wrongFile)
        XCTAssertEqual(wrong.title, reimported.title)
        XCTAssertThrowsError(try citation.resolve(inSameEdition: wrong)) { XCTAssertEqual($0 as? KnowledgeSourceProblem, .editionChanged) }
        do {
            _ = try await f.repository.verifiedKnowledgeBook(wrong.id, expectedSourceHash: citation.sourceHash)
            XCTFail("The title and phrase do not prove the edition.")
        } catch { XCTAssertEqual(error as? KnowledgeSourceProblem, .editionChanged) }
    }

    func testSingleBookTransferAndTrashOnlyChangeTheLocalEntrance() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.temporary) }
        let r = f.repository
        let receipt = try await r.saveAnswerToDestinations(f.composition, title: "导出带正文", inBook: true, inKnowledge: true)
        let entry = try XCTUnwrap(receipt.knowledge), book = try XCTUnwrap(receipt.book), note = try XCTUnwrap(book.activeDocuments.first)
        let start = try await r.readKnowledge(entry.id)
        _ = try await r.saveKnowledgeBody(entry.id, markdown: "导出时的最新正文", expectedContentHash: start.contentHash)
        let portable = f.temporary.appendingPathComponent("portable.readingbook")
        try await r.exportProject(book, to: portable)
        let destination = LibraryRepository(rootURL: f.temporary.appendingPathComponent("another-library"))
        let imported = try await destination.importProject(from: portable)
        let received = try XCTUnwrap(imported.activeDocuments.first)
        let importedBody = try await destination.readDocument(bookID: imported.id, document: received)
        XCTAssertNil(received.sharedKnowledgeID)
        XCTAssertEqual(importedBody, "导出时的最新正文")

        _ = try await r.setDocumentTrashed(project: book, documentID: note.id, trashed: true)
        let plan = try await r.previewTrashPurge([.document(bookID: book.id, id: note.id)])
        XCTAssertEqual(plan.bytes, 0)
        let remaining = try await r.commitTrashPurge(plan)
        let independent = try await r.readKnowledge(entry.id)
        XCTAssertTrue(remaining.first?.documents.isEmpty == true)
        XCTAssertEqual(independent.markdown, "导出时的最新正文")
    }
}
