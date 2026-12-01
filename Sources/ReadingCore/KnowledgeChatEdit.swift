import Foundation

/// A suggestion belongs to one answer. Its target and revision come from the reader's attachment.
public struct KnowledgeChatEdit: Codable, Equatable, Sendable {
    static let tool = "knowledge_entry_suggest_edit"
    static var schema: [String: Any] {
        ReadingQueryToolCatalog.function(tool,
            "读者希望更新选中的跨书摘记时，向读者提出修改。只生成待确认草稿，条目和书内数据均不写入。一般讨论直接回答。追加时只给text，明确要更正原句时另给一小段现有措辞original。目标由读者选定，不接收条目ID。",
            ["text": ["type": "string", "minLength": 1, "maxLength": 4000,
                      "description": "拟写入的纯文本。并用两份材料时，让每句引用或转述保留各自的来源书名或摘记归属；只给出书名时不推断作者。只填正文，不含操作说明、占位符或链接。"],
             "original": ["type": "string", "minLength": 1, "maxLength": 2000,
                          "description": "仅替换时填写已读旧理解中的唯一一段原措辞，逐字照录。"]],
            required: ["text"])
    }
    static let instructions = "\n读者要求更新随本轮附上的知识库摘记时，用knowledge_entry_suggest_edit给出待确认的具体正文，并在回答中解释本轮问题。只有读者稍后确认才会写入。普通提问直接作答。"

    public enum Status: String, Codable, Sendable { case pending, applied, declined }
    public let original: String?
    public let text: String
    let entryID: String
    let contentHash: String
    public fileprivate(set) var status: Status = .pending

    init(arguments: [String: Any], material: KnowledgeChatMaterial) throws {
        entryID = material.entryID
        contentHash = material.contentHash
        guard Set(arguments.keys).isSubset(of: ["text", "original"]),
              let supplied = arguments["text"] as? String else { throw ReadingError.invalid("请用 text 填写建议加入摘记的正文。") }
        text = supplied.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...4_000).contains(text.count) else { throw ReadingError.invalid("建议正文需要 1–4000 字。") }
        if arguments["original"] != nil {
            guard let value = arguments["original"] as? String,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.count <= 2_000, !value.contains("\n"), value != text,
                  !value.contains("readingbook://"), !value.contains("<!--"),
                  material.text.range(of: value, options: .literal) != nil else {
                throw ReadingError.invalid("替换时请逐字给出旧理解中需要更正的一段措辞。追加新想法时请省略 original。")
            }
            original = value
        } else { original = nil }
    }

    func revisedBody(_ body: String, editableSection: Range<String.Index>?) throws -> String {
        let replacement = SavedAnswerComposition.plainTextForMarkdown(text)
        guard let original else {
            if body.isEmpty { return replacement + "\n" }
            let separator = body.hasSuffix("\n\n") ? "" : (body.hasSuffix("\n") ? "\n" : "\n\n")
            return body + separator + replacement + "\n"
        }
        let section = body[editableSection ?? body.startIndex..<body.endIndex]
        let spellings = Set([original, SavedAnswerComposition.plainTextForMarkdown(original)])
        var found = Set<Range<String.Index>>()
        for spelling in spellings {
            if let first = section.range(of: spelling, options: .literal) {
                found.insert(first)
                if let another = section[first.upperBound...].range(of: spelling, options: .literal) { found.insert(another) }
            }
        }
        guard found.count == 1, let range = found.first else {
            throw ReadingError.invalid("在目标摘记中无法唯一定位这段措辞。请从当前摘记重新选择，或改为追加一段。")
        }
        // A unique substring can still be a URL, a quote, a heading, or part of a save marker.
        // Require a real span of editable prose in the original Markdown before replacing bytes.
        var options = AttributedString.MarkdownParsingOptions()
        options.appliesSourcePositionAttributes = true
        let parsed = try AttributedString(markdown: body, options: options)
        let targetLine = body[..<range.lowerBound].utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
        let prose = parsed.runs.contains { run in
            guard run.link == nil, let position = run.markdownSourcePosition,
                  position.startLine <= targetLine, position.endLine >= targetLine,
                  let intent = run.presentationIntent,
                  intent.components.allSatisfy({ item in
                      switch item.kind { case .paragraph, .listItem, .orderedList, .unorderedList: true; default: false }
                  }),
                  (run.inlinePresentationIntent ?? []).intersection([.code, .inlineHTML, .blockHTML]).isEmpty,
                  let span = Range(position, in: body), span.lowerBound <= range.lowerBound,
                  span.upperBound >= range.upperBound else { return false }
            return String(parsed.characters[run.range]).range(of: original, options: .literal) != nil
        }
        guard prose else { throw ReadingError.invalid("选中的措辞属于引句、链接或排版结构。请保留这一处，可将新的理解单独追加到摘记。") }
        return body.replacingCharacters(in: range, with: replacement)
    }
}

extension LibraryRepository {
    /// Always reload the proposal from the answer; a row, tool result, or another answer cannot choose the write target.
    public func decideKnowledgeChatEdit(bookID: String, messageID: String, expected: KnowledgeChatEdit,
                                        approve: Bool) throws -> BookProject {
        let directory = try bookDirectory(bookID, mustExist: true)
        var book = try readProject(in: directory)
        guard let index = book.chats.firstIndex(where: { $0.id == messageID && $0.role == "assistant" }),
              let material = book.chats[index].knowledgeChatMaterial,
              var edit = book.chats[index].knowledgeEditProposal,
              edit.entryID == material.entryID, edit.contentHash == material.contentHash,
              edit.entryID == expected.entryID, edit.contentHash == expected.contentHash,
              edit.original == expected.original, edit.text == expected.text else {
            throw ReadingError.invalid("这条建议已变化，请从原回答重新打开。")
        }
        guard edit.status == .pending else { return stampForPublication(book) }
        let receipt = try BookImporter.sha256(Data((bookID + "/" + messageID + "/" + material.contentHash).utf8))
        // A cancelled suggestion also works when the reader has removed its destination.
        let current = approve ? try readKnowledge(material.entryID) : try? readKnowledge(material.entryID)
        if current?.entry.acceptedChatEditIDs?.contains(receipt) == true {
            edit.status = .applied
        } else if approve, let current {
            guard current.contentHash == material.contentHash else {
                throw ReadingError.invalid("这篇摘记在提问后有了新版本。请查看当前条目，再用新版本提问。")
            }
            var section: Range<String.Index>?
            if edit.original != nil, let sourceBook = material.bookID, let answer = material.messageID {
                section = try knowledgeReaderInterpretationRange(bookID: sourceBook, messageID: answer, in: current)
                guard section != nil else { throw ReadingError.invalid("旧理解已无法在目标摘记内定位。请重新选取。") }
            } else if edit.original != nil, material.text != current.markdown {
                guard let selected = current.markdown.range(of: material.text, options: .literal),
                      current.markdown[selected.upperBound...].range(of: material.text, options: .literal) == nil else {
                    throw ReadingError.invalid("无法唯一定位原来选中的整段文字。请重新选择，或改为追加。")
                }
                section = selected
            }
            var revised = try edit.revisedBody(current.markdown, editableSection: section)
            var entry = current.entry
            if let anchor = book.chats[index].knowledgeChatSourceAnchor {
                let citation = try KnowledgeCitation(anchor: anchor, in: book)
                if !entry.citations.contains(citation) { entry.citations.append(citation) }
                guard let url = KnowledgeFollowUpSource.quotation(citation).url else { throw KnowledgeSourceProblem.positionChanged }
                if !MarkdownReferenceLinks.bookLinks(revised, bookID: bookID, kind: "unit").contains(where: { $0.url == url }) {
                    let label = SavedAnswerComposition.plainTextForMarkdown(citation.bookTitle + " · " + citation.locator)
                    let link = "[\(label)](\(MarkdownReferenceLinks.markdownDestination(url)))"
                    let suffix = revised.hasSuffix("\n") ? "\n" : "\n\n"
                    let linked = revised + suffix + link + "\n"
                    // Keep a pre-existing unfinished code fence from hiding the new source link.
                    revised = MarkdownReferenceLinks.bookLinks(linked, bookID: bookID, kind: "unit").contains(where: { $0.url == url })
                        ? linked : link + "\n\n" + revised
                }
            }
            if entry.acceptedChatEditIDs == nil { entry.acceptedChatEditIDs = [] }
            entry.acceptedChatEditIDs?.insert(receipt)
            _ = try commitKnowledgeBody(revised, entry: entry, previous: current)
            edit.status = .applied
        } else {
            edit.status = .declined
        }
        book.chats[index].knowledgeEditProposal = edit
        return try saveCanonicalProject(book)
    }
}
