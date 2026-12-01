import Foundation

public struct KnowledgeAnswerAppendPreview: Sendable {
    public let target: KnowledgeEntrySnapshot
    public let addition: String
    public let alreadySaved: Bool
    fileprivate let composition: SavedAnswerComposition
    fileprivate let root: URL
    fileprivate let original: KnowledgeReaderAnswerPreview?
}

extension LibraryRepository {
    public func previewAnswerAppend(_ composition: SavedAnswerComposition, to entryID: String) throws -> KnowledgeAnswerAppendPreview {
        let (book, current) = try savedAnswer(composition, title: composition.suggestedTitle)
        let target = try readKnowledge(entryID)
        return try answerAppendPreview(current, book: book, target: target)
    }

    public func appendAnswer(_ preview: KnowledgeAnswerAppendPreview) throws -> SavedAnswerDestinations {
        guard rootURL == preview.root else { throw ReadingError.invalid("请在选择摘记时的书库里保存。") }
        let (book, current) = try savedAnswer(preview.composition, title: preview.composition.suggestedTitle)
        let target = try readKnowledge(preview.target.entry.id)
        let next = try answerAppendPreview(current, book: book, target: target)
        if next.alreadySaved { return .init(book: nil, knowledge: target.entry, created: false) }
        guard target.contentHash == preview.target.contentHash, target.entry == preview.target.entry,
              next.addition.utf8.elementsEqual(preview.addition.utf8) else {
            throw ReadingError.invalid("这篇摘记或所选回答已改动。请查看最新预览后再追加。")
        }
        if let original = next.original {
            let saved = try saveKnowledgeReaderAnswer(original, atEnd: true)
            return .init(book: nil, knowledge: saved.entry, created: true)
        }

        var entry = target.entry
        var known = Set(entry.citations.map(\.id))
        for citation in try knowledgeCitations(current.evidence, selected: current.selectedCitations, in: book)
            where known.insert(citation.id).inserted {
            entry.citations.append(citation)
        }
        let identity = try KnowledgeEntry.identifier(bookID: book.id, documentID: current.documentID)
        if entry.appendedAnswerIDs == nil { entry.appendedAnswerIDs = [] }
        entry.appendedAnswerIDs?.insert(identity)

        let markdown = target.markdown + MarkdownReferenceLinks.appendSeparator(after: target.markdown) + next.addition
        guard markdown.utf8.count <= Self.documentLimit else { throw ReadingError.invalid("追加后超过单篇摘记的 16 MiB 上限。可以另存为新摘记。") }
        try entry.validate()
        let messages = Set(current.messageIDs)
        let reviews = book.chats.filter { messages.contains($0.id) }.flatMap { PDFQuoteReview.savedReferences(in: $0, book: book) }
        let updated = try preservePDFReviewSources(reviews, in: book)
        let saved = try commitKnowledgeBody(markdown, entry: entry, previous: target)
        return .init(book: reviews.isEmpty ? nil : updated, knowledge: saved.entry, created: true)
    }

    private func answerAppendPreview(_ current: SavedAnswerComposition, book: BookProject,
                                     target: KnowledgeEntrySnapshot) throws -> KnowledgeAnswerAppendPreview {
        let identity = try KnowledgeEntry.identifier(bookID: book.id, documentID: current.documentID)
        let saved = target.entry.id == identity || target.entry.appendedAnswerIDs?.contains(identity) == true
        if let original = try originalReaderAnswer(for: current, book: book, target: target) {
            return .init(target: target, addition: original.markdown, alreadySaved: saved || original.alreadySaved,
                         composition: current, root: rootURL, original: original)
        }
        // Bind shorthand to the answering book while it is known. The destination note may have been created in a different book.
        let sections = current.markdown.drop(while: { !$0.isNewline }).drop(while: \.isNewline)
        let addition = MarkdownReferenceLinks.render(String(sections), bookID: book.id, project: book)
        return .init(target: target, addition: addition, alreadySaved: saved, composition: current, root: rootURL, original: nil)
    }

    private func originalReaderAnswer(for composition: SavedAnswerComposition, book: BookProject,
                                      target: KnowledgeEntrySnapshot) throws -> KnowledgeReaderAnswerPreview? {
        guard composition.parts.count == 1, let part = composition.parts.first, part.kind == .fullAnswer,
              let message = book.chats.first(where: { $0.id == part.messageID }), message.knowledgeReaderOrigin?.entryID == target.entry.id else { return nil }
        let marker = KnowledgeReaderAnswerPreview.marker(bookID: book.id, messageID: message.id)
        let saved = target.entry.readerAnswers?.contains(where: { $0.bookID == book.id && $0.messageID == message.id }) == true
            || target.markdown.components(separatedBy: "\n").contains(marker)
        return try readerAnswerPreview(book: book, message: message, entry: target.entry, alreadySaved: saved)
    }
}
