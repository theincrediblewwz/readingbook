import Foundation

/// Saved with a book's answer so selecting the same quotation from two different notes never changes its destination.
public struct KnowledgeReaderAnswerOrigin: Codable, Sendable {
    enum Source: Codable, Sendable {
        case quotation(KnowledgeCitation)
        case scan(URL)
    }

    public let entryID: String
    let question: String
    let source: Source
    let excerpt: String?

    init(entryID: String, question: String, passage: KnowledgeFollowUpAnswer.Passage) {
        self.entryID = entryID
        self.question = question
        if let citation = passage.citationToOpen {
            source = .quotation(citation)
            excerpt = passage.evidenceQuote.flatMap { $0.utf8.elementsEqual(citation.quote.utf8) ? nil : $0 }
        } else {
            source = .scan(passage.url)
            excerpt = passage.evidenceQuote
        }
    }
}

public struct KnowledgeReaderAnswerPreview: Sendable {
    public let entryID: String
    public let entryTitle: String
    public let bookID: String
    public let messageID: String
    public let bookTitle: String
    public let locator: String
    public let sourceURL: URL
    public let sourceQuote: String
    public let isScan: Bool
    public let question: String
    public let interpretation: String
    public let alreadySaved: Bool
    fileprivate let libraryRoot: URL
    fileprivate let citation: KnowledgeCitation?

    public let interpretationMarkdown: String

    fileprivate var saveMarker: String { Self.marker(bookID: bookID, messageID: messageID) }

    static func marker(bookID: String, messageID: String) -> String {
        "<!-- readingbook-reader-answer: \(bookID)/\(messageID) -->"
    }

    static func quotedMarkdown(_ quote: String) -> String {
        quote.components(separatedBy: "\n").map { "> " + SavedAnswerComposition.plainTextForMarkdown($0) }.joined(separator: "\n")
    }

    var markdown: String {
        let escape = SavedAnswerComposition.plainTextForMarkdown
        let label = (bookTitle + " · " + locator).split(whereSeparator: \.isNewline).joined(separator: " ")
        let link = "[\(escape(label))](\(MarkdownReferenceLinks.markdownDestination(sourceURL)))"
        let quoted = Self.quotedMarkdown(sourceQuote)
        return ["## 书内追问", isScan ? "### 裁图转录" : "### 原文引句", quoted, link,
                "### 读者提问", escape(question), "### AI 解读", interpretationMarkdown, saveMarker].joined(separator: "\n\n")
    }
}

extension LibraryRepository {
    public func previewKnowledgeReaderAnswer(bookID: String, messageID: String) throws -> KnowledgeReaderAnswerPreview {
        try savedKnowledgeReaderAnswer(bookID: bookID, messageID: messageID).0
    }

    public func saveKnowledgeReaderAnswer(_ preview: KnowledgeReaderAnswerPreview, atEnd: Bool = false) throws -> KnowledgeEntrySnapshot {
        guard rootURL == preview.libraryRoot else { throw ReadingError.invalid("请在原书库打开这条回答。") }
        let (current, latest) = try savedKnowledgeReaderAnswer(bookID: preview.bookID, messageID: preview.messageID)
        guard current.entryID == preview.entryID, current.sourceURL == preview.sourceURL,
              current.question.utf8.elementsEqual(preview.question.utf8),
              current.sourceQuote.utf8.elementsEqual(preview.sourceQuote.utf8),
              current.interpretationMarkdown.utf8.elementsEqual(preview.interpretationMarkdown.utf8) else {
            throw ReadingError.invalid("这条回答或出处已变化，请重新查看后再保存。")
        }
        let reference = try KnowledgeReaderAnswerReference(current)
        if current.alreadySaved {
            if latest.entry.readerAnswers?.contains(reference) == true { return latest }
            // An older save has a marker but no per-note index. Bind it only to its actual, intact source.
            guard try reference.find(in: latest.markdown) != nil else { throw ReadingError.invalid("摘记里的追问出处已变化。") }
        }
        return try appendKnowledgeSection(current.markdown, marker: current.saveMarker,
            links: [(current.isScan ? "scan-review" : "unit", current.sourceURL)], citations: [current.citation].compactMap { $0 },
            readerAnswer: reference, atEnd: atEnd, to: latest)
    }

    private func savedKnowledgeReaderAnswer(bookID: String, messageID: String) throws -> (KnowledgeReaderAnswerPreview, KnowledgeEntrySnapshot) {
        try Task.checkCancellation()
        let book = try verifiedKnowledgeBook(bookID)
        guard let message = book.chats.first(where: { $0.id == messageID }), let origin = message.knowledgeReaderOrigin else {
            throw ReadingError.invalid("找不到已保存且附有原摘记的这条回答。")
        }
        let note = try readKnowledge(origin.entryID)
        let marker = KnowledgeReaderAnswerPreview.marker(bookID: bookID, messageID: messageID)
        let saved = note.markdown.components(separatedBy: "\n").contains(marker)
        return (try readerAnswerPreview(book: book, message: message, entry: note.entry, alreadySaved: saved), note)
    }

    func readerAnswerPreview(book: BookProject, message: ChatMessage, entry: KnowledgeEntry,
                             alreadySaved: Bool) throws -> KnowledgeReaderAnswerPreview {
        guard UUID(uuidString: message.id) != nil, message.role == "assistant",
              let origin = message.knowledgeReaderOrigin, origin.entryID == entry.id,
              KnowledgeEntry.isIdentifier(origin.entryID), (1...4_000).contains(origin.question.count) else {
            throw ReadingError.invalid("找不到已保存且附有原摘记的这条回答。")
        }

        let citation: KnowledgeCitation?
        let url: URL
        let locator: String
        let source: String
        switch origin.source {
        case .quotation(let text):
            try text.validate()
            _ = try text.resolve(in: book)
            guard let link = KnowledgeFollowUpSource.quotation(text).url else { throw KnowledgeSourceProblem.positionChanged }
            citation = text
            url = link
            locator = text.locator
            source = text.quote
        case .scan(let link):
            guard let review = PDFQuoteReview.saved(at: link, in: book), try review.verifiedCitationURL() == link else {
                throw KnowledgeSourceProblem.positionChanged
            }
            citation = nil
            url = link
            locator = "PDF 第 \(review.source.page) 页"
            source = review.transcription
        }
        let quote = origin.excerpt ?? source
        guard !quote.isEmpty, origin.excerpt == nil || source.range(of: quote, options: .literal) != nil else {
            throw KnowledgeSourceProblem.positionChanged
        }
        // Read the one stored answer body. Its final link was supplied by the host and goes in the source section.
        let label = (citation == nil ? "查看裁图 · " : "查看原文 · ") + locator
        let footer = "\n\n[\(SavedAnswerComposition.plainTextForMarkdown(label))](\(MarkdownReferenceLinks.markdownDestination(url)))"
        guard message.content.hasSuffix(footer), message.content.utf8.count > footer.utf8.count else {
            throw ReadingError.invalid("这条回答的出处已变化，请回到原文核对。")
        }
        let interpretation = Self.readerInterpretation(message.content.dropLast(footer.count))
        return .init(entryID: origin.entryID, entryTitle: entry.title, bookID: book.id, messageID: message.id,
                      bookTitle: book.title, locator: locator, sourceURL: url, sourceQuote: quote, isScan: citation == nil,
                      question: origin.question, interpretation: interpretation.text,
                      alreadySaved: alreadySaved,
                      libraryRoot: rootURL, citation: citation, interpretationMarkdown: interpretation.markdown)
    }

    static func readerInterpretation(_ markdown: Substring) -> (text: String, markdown: String) {
        // Keep existing escapes intact, including literal operators in code or math. Only a host-supplied
        // quotation belongs in a blockquote; a model's indented rewrite stays within its interpretation.
        var paragraphs = [String](), renderedParagraphs = [String]()
        let punctuation = SavedAnswerComposition.markdownPunctuation
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = line.hasPrefix("> ") ? line.dropFirst(2) : line
            var text = "", rendered = ""
            while let character = rest.popFirst() {
                if character == "\\", let literal = rest.first, punctuation.contains(literal) {
                    text.append(literal)
                    rendered.append("\\")
                    rendered.append(literal)
                    rest = rest.dropFirst()
                } else {
                    text.append(character)
                    if punctuation.contains(character), character != "*", character != "_" { rendered.append("\\") }
                    rendered.append(character)
                }
            }
            paragraphs.append(text)
            renderedParagraphs.append(rendered)
        }
        return (paragraphs.joined(separator: "\n"), renderedParagraphs.joined(separator: "\n"))
    }
}
