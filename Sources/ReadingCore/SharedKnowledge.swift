import Darwin
import Foundation

public enum KnowledgeSourceProblem: LocalizedError, Equatable, Sendable {
    case notInLibrary, removed, archived, missingFile, editionChanged, positionChanged, unreadable

    public var errorDescription: String? {
        switch self {
        case .notInLibrary: return "原书当前不在书库。"
        case .removed: return "原书已从书库列表移除，书籍文件还在。"
        case .archived: return "原书在回收站，不在书库。"
        case .missingFile: return "书籍记录还在，原书文件找不到了。"
        case .editionChanged: return "原书文件与摘记记下的版本不同（SHA-256 不一致）。"
        case .positionChanged: return "原书仍在，这段引文的位置已无法确认。"
        case .unreadable: return "原书文件暂时无法读取。"
        }
    }
}

public struct KnowledgeCitation: Codable, Hashable, Identifiable, Sendable {
    public var id: String { bookID + "/" + unitID + "/" + (anchor?.id ?? quote) }
    public let bookID: String
    public let bookTitle: String
    public let locator: String
    public let quote: String
    public let sourceHash: String
    public let unitID: String
    public let unitTextHash: String
    public let anchor: SourceAnchor?

    public init(anchor: SourceAnchor, in book: BookProject) throws {
        let resolved = try ReadingExperienceRuntime.resolve(anchor, in: book)
        try self.init(quote: anchor.quote, unit: resolved.unit, anchor: resolved.anchor, book: book)
    }

    init(evidence: Evidence, unit: SourceUnit, in book: BookProject) throws {
        let anchor = try? ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: unit.id,
            quote: evidence.quote, in: book)
        try self.init(quote: evidence.quote, unit: unit, anchor: anchor, book: book)
    }

    private init(quote: String, unit: SourceUnit, anchor: SourceAnchor?, book: BookProject) throws {
        bookID = book.id
        bookTitle = book.title
        locator = anchor.map { unit.locator(for: $0) } ?? unit.locator
        self.quote = quote
        sourceHash = book.sourceHash
        unitID = unit.id
        unitTextHash = try BookImporter.sha256(Data(unit.text.utf8))
        self.anchor = anchor
        try validate()
    }

    init?(excerpt: String, within citation: Self, unit: SourceUnit) {
        guard let parent = citation.anchor,
              let part = ReadingExperienceRuntime.excerptAnchor(excerpt, within: parent, unit: unit) else { return nil }
        bookID = citation.bookID
        bookTitle = citation.bookTitle
        locator = unit.locator(for: part)
        quote = part.quote
        sourceHash = part.sourceHash
        unitID = part.unitID
        unitTextHash = part.unitTextHash
        anchor = part
    }

    func validate() throws {
        guard UUID(uuidString: bookID) != nil, !bookTitle.isEmpty, bookTitle.utf8.count <= 8_192,
              !locator.isEmpty, locator.utf8.count <= 8_192, !unitID.isEmpty, unitID.utf8.count <= 512,
              !quote.isEmpty, quote.utf8.count <= 256 * 1_024,
              KnowledgeEntry.isIdentifier(sourceHash), KnowledgeEntry.isIdentifier(unitTextHash) else {
            throw ReadingError.invalid("知识库出处的书籍、原文版本或引文无效。")
        }
        if let anchor {
            guard anchor.sourceHash == sourceHash, anchor.unitID == unitID, anchor.unitTextHash == unitTextHash,
                  anchor.quote.utf8.elementsEqual(quote.utf8), let start = anchor.utf16Location, start >= 0,
                  anchor.utf16Length == quote.utf16.count else {
                throw ReadingError.invalid("知识库出处的精确位置无效。")
            }
        }
    }

    public func resolve(in book: BookProject) throws -> SourceUnit {
        guard book.id == bookID else { throw KnowledgeSourceProblem.editionChanged }
        return try resolve(inSameEdition: book)
    }

    /// A separately imported copy needs the same edition and the same saved
    /// location. Callers still verify the actual source bytes before opening it.
    public func resolve(inSameEdition book: BookProject) throws -> SourceUnit {
        try validate()
        guard book.sourceHash == sourceHash else { throw KnowledgeSourceProblem.editionChanged }
        guard let unit = book.units.first(where: { $0.id == unitID }),
              try BookImporter.sha256(Data(unit.text.utf8)) == unitTextHash,
              unit.text.range(of: quote, options: .literal) != nil else {
            throw KnowledgeSourceProblem.positionChanged
        }
        if let anchor, (try? ReadingExperienceRuntime.resolve(anchor, in: book)) == nil {
            throw KnowledgeSourceProblem.positionChanged
        }
        return unit
    }
}

public struct KnowledgeEntry: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let originBookID: String
    public let originDocumentID: String
    public let title: String
    public let createdAt: Date
    let initialBodyHash: String
    public internal(set) var citations: [KnowledgeCitation]
    var acceptedChatEditIDs: Set<String>?
    var appendedAnswerIDs: Set<String>?
    var readerAnswers: [KnowledgeReaderAnswerReference]?

    static let directoryName = "Knowledge"

    static func identifier(bookID: String, documentID: String) throws -> String {
        try BookImporter.sha256(Data((bookID + "/" + documentID).utf8))
    }

    static func articleURL(_ id: String) -> URL? {
        guard isIdentifier(id) else { return nil }
        return URL(string: "readingbook://knowledge/" + id)
    }

    public static func articleID(from url: URL) -> String? {
        let id = url.lastPathComponent
        guard let canonical = articleURL(id), canonical.absoluteString == url.absoluteString else { return nil }
        return id
    }

    static func isIdentifier(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func validate() throws {
        guard UUID(uuidString: originBookID) != nil, !originDocumentID.isEmpty,
              originDocumentID.utf8.count <= 512, isValidTitle, createdAt.timeIntervalSince1970.isFinite,
              Self.isIdentifier(initialBodyHash), try Self.identifier(bookID: originBookID, documentID: originDocumentID) == id,
              citations.count <= 512, Set(citations.map(\.id)).count == citations.count else {
            throw ReadingError.invalid("知识库记录的身份或出处清单无效。")
        }
        if let acceptedChatEditIDs, !acceptedChatEditIDs.allSatisfy(Self.isIdentifier) { throw ReadingError.invalid("摘记的修改记录无效。") }
        if let appendedAnswerIDs, !appendedAnswerIDs.allSatisfy(Self.isIdentifier) { throw ReadingError.invalid("摘记的回答保存记录无效。") }
        for citation in citations { try citation.validate() }
        if let readerAnswers {
            guard Set(readerAnswers.map(\.id)).count == readerAnswers.count,
                  readerAnswers.allSatisfy(\.isValid) else { throw ReadingError.invalid("书内追问的出处记录无效。") }
        }
    }

    private var isValidTitle: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.utf8.count <= 8_192 && !title.contains("\0")
    }
}

public struct KnowledgeLibraryListing: Sendable {
    public let entries: [KnowledgeEntry]
    public let issues: [LibraryLoadIssue]
    public let sourceMatches: [String: [KnowledgeSearchHit]]

    public let answerMatches: [String: [KnowledgeReaderAnswerHit]]

    init(entries: [KnowledgeEntry], issues: [LibraryLoadIssue], sourceMatches: [String: [KnowledgeSearchHit]] = [:],
         answerMatches: [String: [KnowledgeReaderAnswerHit]] = [:]) {
        self.entries = entries
        self.issues = issues
        self.sourceMatches = sourceMatches
        self.answerMatches = answerMatches
    }
}

public struct KnowledgeSourceFilter: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case all, quotation, scan }

    public var bookID: String?
    public var kind: Kind
    public var isActive: Bool { bookID != nil || kind != .all }

    public init(bookID: String? = nil, kind: Kind = .all) {
        self.bookID = bookID
        self.kind = kind
    }
}

public struct KnowledgeSearchHit: Identifiable, Sendable {
    public enum Target: Sendable { case quotation(KnowledgeCitation), scan(URL) }

    public let target: Target
    public let bookID: String
    public let bookTitle: String
    public let locator: String
    public let before: String
    public let match: String
    public let after: String
    public let matchedTextLayer: Bool
    public let selectionID: String?

    public var id: String {
        switch target { case .quotation(let citation): citation.id; case .scan(let url): url.absoluteString }
    }
    public var isScan: Bool { if case .scan = target { true } else { false } }

    fileprivate init?(source: KnowledgeFollowUpSource, term: String) {
        var (preview, range) = Self.searchText(source.text, term: term)
        var layerMatch = false
        if range == nil, case .scan(let scan) = source, let original = scan.textLayerQuote {
            let (layer, found) = Self.searchText(original, term: term)
            if let found { preview = layer; range = found; layerMatch = true }
        }
        matchedTextLayer = layerMatch
        guard term.isEmpty || range != nil || source.bookTitle.localizedStandardContains(term) || source.locator.localizedStandardContains(term) else { return nil }
        switch source {
        case .quotation(let citation):
            target = .quotation(citation)
            bookID = citation.bookID
            selectionID = citation.id
        case .scan(let scan):
            target = .scan(scan.url)
            bookID = scan.bookID
            selectionID = layerMatch ? scan.textLayerCitation?.id : scan.id
        }
        bookTitle = source.bookTitle
        locator = source.locator
        if let range {
            (before, match, after) = Self.snippet(in: preview, range: range)
        } else {
            before = ""
            match = ""
            let start = preview.prefix(70)
            after = String(start) + (start.endIndex == preview.endIndex ? "" : "…")
        }
    }

    static func snippet(in preview: String, range: Range<String.Index>) -> (String, String, String) {
        let start = preview.index(range.lowerBound, offsetBy: -12, limitedBy: preview.startIndex) ?? preview.startIndex
        let end = preview.index(range.upperBound, offsetBy: 44, limitedBy: preview.endIndex) ?? preview.endIndex
        let found = preview[range].prefix(90)
        let before = (start == preview.startIndex ? "" : "…") + String(preview[start..<range.lowerBound])
        let after = found.endIndex < range.upperBound ? "…" : String(preview[range.upperBound..<end]) + (end == preview.endIndex ? "" : "…")
        return (before, String(found), after)
    }

    static func searchText(_ text: String, term: String) -> (String, Range<String.Index>?) {
        let sample = term.isEmpty ? text.drop(while: \.isWhitespace).prefix(160) : text[...]
        let lines = sample.split(whereSeparator: \.isNewline).map {
            $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let spaced = lines.joined(separator: " ")
        guard !term.isEmpty else { return (spaced, nil) }
        if let range = spaced.localizedStandardRange(of: term) { return (spaced, range) }
        if lines.count > 1 {
            let joined = lines.joined()
            if let range = joined.localizedStandardRange(of: term) { return (joined, range) }
        }
        return (spaced, nil)
    }
}

public struct KnowledgeEntrySnapshot: Sendable {
    public let entry: KnowledgeEntry
    public let markdown: String
    public let contentHash: String
}

public struct KnowledgeScanReference: Identifiable, Sendable {
    public let url: URL
    public let label: String
    public let scan: KnowledgeFollowUpSource.SavedScan?
    public var id: URL { url }
}

public struct SavedAnswerDestinations: Sendable {
    public let book: BookProject?
    public let knowledge: KnowledgeEntry?
    public let created: Bool
}

extension LibraryRepository {
    private static var knowledgeMetadataLimit: Int { 16 * 1_024 * 1_024 }

    public func saveAnswerToDestinations(_ composition: SavedAnswerComposition, title: String, inBook: Bool,
                                         inKnowledge: Bool) throws -> SavedAnswerDestinations {
        guard inBook || inKnowledge else { throw ReadingError.invalid("请选择至少一个保存位置。") }
        let (book, current) = try savedAnswer(composition, title: title)
        let draft = DocumentRecord(id: current.documentID, title: current.suggestedTitle, origin: "saved-answer",
                                   linkedIDs: current.linkedIDs, evidence: current.evidence)
        let messages = Set(current.messageIDs)
        let reviews = book.chats.filter { messages.contains($0.id) }.flatMap { PDFQuoteReview.savedReferences(in: $0, book: book) }
        let updated = try preservePDFReviewSources(reviews, in: book)
        return try saveStudyDocument(draft, markdown: current.markdown, in: updated, inBook: inBook, inKnowledge: inKnowledge,
                                     selectedCitations: current.selectedCitations)
    }

    func savedAnswer(_ composition: SavedAnswerComposition, title: String) throws -> (BookProject, SavedAnswerComposition) {
        let directory = try bookDirectory(composition.bookID, mustExist: true)
        try recoverDocument(in: directory)
        let book = try readProject(in: directory)
        guard book.id == composition.bookID else { throw ReadingError.invalid("回答所属书籍与磁盘记录不符。") }
        let current = try SavedAnswerComposition.build(project: book, parts: composition.parts, title: title)
        guard current.documentID == composition.documentID else { throw ReadingError.invalid("回答内容已变化，请重新预览。") }
        return (book, current)
    }

    public func savePDFReviewToDestinations(bookID: String, sourceHash: String, proofID: String, inBook: Bool,
                                            inKnowledge: Bool) throws -> SavedAnswerDestinations {
        guard inBook || inKnowledge else { throw ReadingError.invalid("请选择至少一个保存位置。") }
        let book = try loadPDFReviewBook(bookID)
        guard book.sourceHash == sourceHash, let review = PDFQuoteReview.saved(proofID: proofID, in: book) else {
            throw ReadingError.invalid("这份读图复核无法从当前原书确认。")
        }
        let evidence: [Evidence]
        switch review.source {
        case .quote(_, _, let item): evidence = [item]
        case .region: evidence = []
        }
        let draft = DocumentRecord(id: "scan-review-\(proofID)", title: review.title, origin: "saved-scan-review",
                                   linkedIDs: evidence.map(\.unitID), evidence: evidence)
        let transcription = review.record.lines.map { "> " + SavedAnswerComposition.plainTextForMarkdown($0) }.joined(separator: "\n>\n")
        let body = "# \(review.title)\n\n[查看裁图与原页](\(review.url.absoluteString))\n\n"
            + "AI 读图 · \(SavedAnswerComposition.plainTextForMarkdown(review.record.model))\n\n" + transcription + "\n"
        let updated = try preservePDFReviewSources([review], in: book)
        return try saveStudyDocument(draft, markdown: body, in: updated, inBook: inBook, inKnowledge: inKnowledge)
    }

    private func saveStudyDocument(_ draft: DocumentRecord, markdown: String, in project: BookProject,
                                   inBook: Bool, inKnowledge: Bool, selectedCitations: [KnowledgeCitation] = []) throws -> SavedAnswerDestinations {
        var book = project
        let previous = book.documents.first { $0.id == draft.id }
        if inBook, previous?.trashedAt != nil {
            throw ReadingError.invalid("这份笔记在回收站。请先恢复书内笔记，或单独选中知识库保存。")
        }
        var document = previous ?? draft
        let id = try KnowledgeEntry.identifier(bookID: book.id, documentID: document.id)
        var entry = try knowledgeEntryIfPresent(id, at: rootURL)
        let createsEntry = inKnowledge && entry == nil
        if createsEntry {
            let markdown = try previous.map { try readDocument(bookID: book.id, document: $0) } ?? markdown
            let citations = try knowledgeCitations(document.evidence, selected: selectedCitations, in: book)
            let data = Data(markdown.utf8)
            let created = KnowledgeEntry(id: id, originBookID: book.id, originDocumentID: document.id, title: document.title,
                createdAt: Date(), initialBodyHash: try BookImporter.sha256(data), citations: citations)
            try createKnowledgeEntry(created, body: data)
            entry = created
        }

        guard inBook || previous != nil else { return .init(book: nil, knowledge: entry, created: createsEntry) }
        if previous == nil {
            let index = book.nodes.count
            book.nodes.append(CanvasNode(targetID: document.id, x: Double(index % 3) * 270 + 60, y: Double(index / 3) * 150 + 60))
        }
        if let entry, document.sharedKnowledgeID == nil {
            do {
                document.sharedKnowledgeID = entry.id
                let updated = try commitKnowledgeMount(document, in: book, replacing: previous, entry: entry)
                return .init(book: updated, knowledge: entry, created: true)
            } catch {
                throw ReadingError.invalid("知识库已保存，书内入口未能更新。原笔记与知识库正文都已保留。\n\(error.localizedDescription)")
            }
        }
        if previous != nil { return .init(book: nil, knowledge: entry, created: false) }
        let updated = try saveDocument(project: book, document: document, markdown: markdown)
        return .init(book: updated, knowledge: nil, created: true)
    }

    func knowledgeCitations(_ evidenceList: [Evidence], selected selectedCitations: [KnowledgeCitation], in book: BookProject) throws -> [KnowledgeCitation] {
        let units = Dictionary(uniqueKeysWithValues: book.units.map { ($0.id, $0) })
        // Unit IDs (and even identical sentences) can recur in different books.
        let exact = Dictionary(grouping: selectedCitations.filter { $0.bookID == book.id }) {
            Evidence(unitID: $0.unitID, quote: $0.quote)
        }
        var citations: [KnowledgeCitation] = []
        var seen = Set<String>()
        for evidence in evidenceList {
            guard let unit = units[evidence.unitID], unit.text.range(of: evidence.quote, options: .literal) != nil else {
                throw ReadingError.invalid("摘记有无法在原书核对的出处，原笔记和草稿都已保留。")
            }
            let matches = try exact[evidence] ?? [KnowledgeCitation(evidence: evidence, unit: unit, in: book)]
            for citation in matches where seen.insert(citation.id).inserted { citations.append(citation) }
        }
        for citation in selectedCitations where citation.bookID != book.id && seen.insert(citation.id).inserted {
            citations.append(citation)
        }
        return citations
    }

    public func listKnowledge() throws -> KnowledgeLibraryListing {
        let folder = try child(rootURL, KnowledgeEntry.directoryName)
        guard files.fileExists(atPath: folder.path) else { return .init(entries: [], issues: []) }
        try requireDirectory(folder)
        var entries: [KnowledgeEntry] = [], issues: [LibraryLoadIssue] = []
        for name in try files.contentsOfDirectory(atPath: folder.path) where name != ".DS_Store" {
            do {
                let entry = try readKnowledgeEntry(name, at: rootURL)
                _ = try regularFileSize(knowledgeBodyURL(name, at: rootURL), limit: Self.documentLimit)
                entries.append(entry)
            } catch { issues.append(.init(folder: name, message: error.localizedDescription)) }
        }
        return .init(entries: entries.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }, issues: issues)
    }

    public func searchKnowledge(_ query: String, entries: [KnowledgeEntry],
                                filter: KnowledgeSourceFilter = .init()) async throws -> KnowledgeLibraryListing {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty || filter.isActive else { return .init(entries: entries, issues: []) }
        let sourceTerm = term.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var scanBooks: [String: BookProject?] = [:]
        var matches: [KnowledgeEntry] = [], issues: [LibraryLoadIssue] = []
        var sourceMatches: [String: [KnowledgeSearchHit]] = [:]
        var answerMatches: [String: [KnowledgeReaderAnswerHit]] = [:]
        for entry in entries {
            try Task.checkCancellation()
            let citations = filter.kind == .scan ? [] : entry.citations.filter { filter.bookID == nil || $0.bookID == filter.bookID }
            var hasSourceInScope = !citations.isEmpty
            if filter.kind == .quotation, !hasSourceInScope { continue }
            var sources = try citations.compactMap { citation in
                try Task.checkCancellation()
                return KnowledgeSearchHit(source: .quotation(citation), term: sourceTerm)
            }
            var noteMatches = !term.isEmpty && entry.title.localizedStandardContains(term)
            // Keep at most one Markdown body alive. Let saves and newer
            // searches run between files, and discard cancelled searches.
            await Task.yield()
            try Task.checkCancellation()
            let needsBodyMatch = !term.isEmpty && !noteMatches && sources.isEmpty
            if !term.isEmpty || filter.kind != .quotation {
                do {
                    try recoverKnowledgeOwnerTransactions(entry)
                    let body = try readKnowledgeMarkdown(entry.id)
                    if needsBodyMatch { noteMatches = body.text.localizedStandardContains(term) }
                    let answers = try knowledgeReaderAnswerHits(in: body.text, entry: entry, term: sourceTerm, filter: filter, books: &scanBooks)
                    if !answers.isEmpty { answerMatches[entry.id] = answers }
                    if filter.kind != .quotation {
                        let references = try knowledgeScanReferences(in: body.text, books: &scanBooks, sourceBookID: filter.bookID) { layer in
                            !sourceTerm.isEmpty && KnowledgeSearchHit.searchText(layer, term: sourceTerm).1 != nil
                        }
                        for reference in references {
                            try Task.checkCancellation()
                            guard let scan = reference.scan else { continue }
                            hasSourceInScope = true
                            if let hit = KnowledgeSearchHit(source: .scan(scan), term: sourceTerm) { sources.append(hit) }
                        }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { issues.append(.init(folder: entry.id, message: error.localizedDescription)) }
            }
            if answerMatches[entry.id] != nil || !sources.isEmpty || (noteMatches && (!filter.isActive || hasSourceInScope)) { matches.append(entry) }
            if !sources.isEmpty { sourceMatches[entry.id] = sources }
        }
        return .init(entries: matches, issues: issues, sourceMatches: sourceMatches, answerMatches: answerMatches)
    }

    public func readKnowledge(_ id: String) throws -> KnowledgeEntrySnapshot {
        let entry = try readKnowledgeEntry(id, at: rootURL)
        try recoverKnowledgeOwnerTransactions(entry)
        let body = try readKnowledgeMarkdown(id)
        return .init(entry: entry, markdown: body.text, contentHash: try BookImporter.sha256(body.bytes))
    }

    /// The citation list and the reader's Markdown can each add a source to a note.
    public func knowledgeSourceBookIDs(for entry: KnowledgeEntry) throws -> Set<String> {
        try Task.checkCancellation()
        try recoverKnowledgeOwnerTransactions(entry)
        let markdown = try readKnowledgeMarkdown(entry.id).text
        var ids = Set(entry.citations.map(\.bookID))
        for link in MarkdownReferenceLinks.bookLinks(markdown) {
            try Task.checkCancellation()
            let path = link.url.pathComponents
            guard path.count == 4, UUID(uuidString: path[1]) != nil else { continue }
            switch path[2] {
            case "unit", "quote-review":
                ids.insert(path[1])
            case "scan-review" where KnowledgeEntry.isIdentifier(link.id):
                ids.insert(path[1])
            default: continue
            }
        }
        return ids
    }

    private func readKnowledgeMarkdown(_ id: String) throws -> (text: String, bytes: Data) {
        let body = try readLimited(knowledgeBodyURL(id, at: rootURL), limit: Self.documentLimit)
        guard let markdown = String(data: body, encoding: .utf8) else { throw ReadingError.invalid("知识库 Markdown 不是有效 UTF-8。") }
        return (markdown, body)
    }

    public func saveKnowledgeBody(_ id: String, markdown: String, expectedContentHash: String) throws -> KnowledgeEntrySnapshot {
        let current = try readKnowledge(id)
        guard current.contentHash == expectedContentHash else {
            throw ReadingError.invalid("另一处已保存新版本。请保留草稿，再打开当前版本对照。")
        }
        let body = Data(markdown.utf8)
        guard body.count <= Self.documentLimit else { throw ReadingError.invalid("单篇 Markdown 超过 16 MiB。") }
        try atomicWrite(body, to: knowledgeBodyURL(id, at: rootURL))
        return .init(entry: current.entry, markdown: markdown, contentHash: try BookImporter.sha256(body))
    }

    public func addKnowledgeCitation(_ citation: KnowledgeCitation, to id: String) throws -> KnowledgeEntry {
        _ = try verifiedKnowledgeSource(citation)
        var entry = try readKnowledgeEntry(id, at: rootURL)
        if !entry.citations.contains(where: { $0.id == citation.id }) {
            entry.citations.append(citation)
            try writeKnowledgeMetadata(entry, in: knowledgeDirectory(id, at: rootURL))
        }
        return entry
    }

    public func addKnowledgeScan(_ scan: KnowledgeFollowUpSource.SavedScan, to id: String) throws -> KnowledgeEntrySnapshot {
        let latest = try readKnowledge(id)
        let book = try verifiedKnowledgeBook(scan.bookID, expectedSourceHash: PDFQuoteReview.citationEdition(scan.url))
        guard let review = PDFQuoteReview.saved(at: scan.url, in: book) else {
            throw ReadingError.invalid("这份读图复核已变化，请重新打开后再加入摘记。")
        }
        let existing = MarkdownReferenceLinks.bookLinks(latest.markdown, bookID: book.id, kind: "scan-review")
        _ = try preservePDFReviewSources([review], in: book)
        if existing.contains(where: { $0.url == scan.url || $0.url == review.url }) { return latest }

        let title = SavedAnswerComposition.plainTextForMarkdown(book.title.split(whereSeparator: \.isNewline).joined(separator: " "))
        let reference = "[裁图 · \(title) · PDF 第 \(review.source.page) 页](\(scan.url.absoluteString))\n"
        let separator = latest.markdown.hasSuffix("\n") ? "\n" : "\n\n"
        let appended = latest.markdown.isEmpty ? reference : latest.markdown + separator + reference
        let linkIsVisible = MarkdownReferenceLinks.bookLinks(appended, bookID: book.id, kind: "scan-review")
            .contains { $0.url == scan.url }
        // Keep an unfinished Markdown code block verbatim while placing the link outside it.
        return try saveKnowledgeBody(id, markdown: linkIsVisible ? appended : reference + "\n" + latest.markdown,
                                     expectedContentHash: latest.contentHash)
    }

    public func verifiedKnowledgeSource(_ citation: KnowledgeCitation) throws -> SourceUnit {
        let book = try verifiedKnowledgeBook(citation.bookID, expectedSourceHash: citation.sourceHash)
        return try citation.resolve(in: book)
    }

    public func knowledgeCitations(in entryID: String, from bookID: String) throws -> [KnowledgeCitation] {
        try readKnowledgeEntry(entryID, at: rootURL).citations.filter { $0.bookID == bookID }
    }

    public func knowledgeFollowUpScans(in markdown: String) throws -> [KnowledgeFollowUpSource] {
        try knowledgeScanReferences(in: markdown).compactMap(\.scan).map(KnowledgeFollowUpSource.scan)
    }

    public func knowledgeScanReferences(in markdown: String, includingTextLayers: Bool = false) throws -> [KnowledgeScanReference] {
        var books: [String: BookProject?] = [:]
        return try knowledgeScanReferences(in: markdown, books: &books) { _ in includingTextLayers }
    }

    private func knowledgeScanReferences(in markdown: String, books: inout [String: BookProject?],
                                         sourceBookID: String? = nil, resolveTextLayer: (String) -> Bool) throws -> [KnowledgeScanReference] {
        guard markdown.contains("/scan-review/") else { return [] }
        let bytes = markdown.utf8
        var seen: Set<URL> = []
        var references: [KnowledgeScanReference] = []
        for link in MarkdownReferenceLinks.bookLinks(markdown, kind: "scan-review").prefix(512) {
            try Task.checkCancellation()
            let path = link.url.pathComponents
            guard path.count == 4, UUID(uuidString: path[1]) != nil, KnowledgeEntry.isIdentifier(link.id),
                  sourceBookID == nil || path[1] == sourceBookID,
                  link.url.fragment == nil, link.url.query == nil || PDFQuoteReview.citationEdition(link.url) != nil else { continue }
            let bookID = path[1]
            let book: BookProject?
            if let cached = books[bookID] { book = cached }
            else {
                book = try? loadPDFReviewBook(bookID)
                // Keep a few active projects during a search, with no persistent index or cached book text.
                if books.count >= 3 { books.removeAll(keepingCapacity: true) }
                books[bookID] = .some(book)
            }
            let scan = book.flatMap { project in
                PDFQuoteReview.saved(at: link.url, in: project).flatMap { try? KnowledgeFollowUpSource.SavedScan(review: $0, book: project, resolveTextLayer: resolveTextLayer) }
            }
            let url = scan?.url ?? link.url
            guard seen.insert(url).inserted else { continue }
            let label = String(decoding: bytes.dropFirst(link.label.lowerBound).prefix(min(480, link.label.count)), as: UTF8.self)
            references.append(.init(url: url, label: String(label.prefix(120)), scan: scan))
        }
        return references
    }

    public func prepareKnowledgeFollowUp(entryID: String, citationIDs: Set<String>, question raw: String,
                                         history: [KnowledgeFollowUpAnswer] = []) throws -> KnowledgeFollowUp {
        let question = try validatedFollowUpQuestion(raw)
        guard (1...KnowledgeFollowUp.maximumSources).contains(citationIDs.count) else {
            throw ReadingError.invalid("请选择 1–\(KnowledgeFollowUp.maximumSources) 处原文。")
        }
        var books: [String: BookProject?] = [:]
        let sources = try attachedFollowUpSources(in: entryID, ids: citationIDs, books: &books)
        return try prepareKnowledgeFollowUp(entryID: entryID, sources: sources, question: question, history: history)
    }

    public func prepareKnowledgeFollowUp(entryID: String, selections: [KnowledgeSourceChoice], question raw: String,
                                         history: [KnowledgeFollowUpAnswer] = []) throws -> KnowledgeFollowUp {
        let question = try validatedFollowUpQuestion(raw)
        let sources = try knowledgeFollowUpSources(for: selections)
        return try prepareKnowledgeFollowUp(entryID: entryID, sources: sources, question: question, history: history)
    }

    public func knowledgeChatMaterial(entryID: String, selections: [KnowledgeSourceChoice],
                                      history: [KnowledgeFollowUpAnswer] = []) throws -> KnowledgeChatMaterial {
        let snapshot = try readKnowledge(entryID)
        let selected = try knowledgeFollowUpSources(for: selections)
        let prepared = try prepareKnowledgeFollowUp(entryID: entryID, sources: selected, question: "", history: history)
        guard history.last?.id == prepared.history.last?.id else {
            throw ReadingError.invalid("所选旧回答依赖的出处已变化，请重新选择要接着讨论的回答。")
        }
        let sources = zip(selections, prepared.sources).map { KnowledgeChatSource(choice: $0, source: $1) }
        return KnowledgeChatMaterial(entryID: entryID, entryTitle: snapshot.entry.title,
            contentHash: snapshot.contentHash, label: "所选出处", text: "", bookID: nil, messageID: nil, question: nil)
            .attaching(sources, comparisons: prepared.chatPriorComparisons)
    }

    public func verifyKnowledgeChatSources(_ material: KnowledgeChatMaterial) throws {
        guard let attachments = material.selectedSources else { return }
        let choices = attachments.map(\.choice)
        let current = try knowledgeFollowUpSources(for: choices)
        let verified = try prepareKnowledgeFollowUp(entryID: material.entryID, sources: current, question: "", history: [])
        guard zip(choices, verified.sources).map({ KnowledgeChatSource(choice: $0, source: $1) }) == attachments else {
            throw ReadingError.invalid("带入对话的出处已变化，请从知识库重新选择。")
        }
    }

    /// Read the current attached passages in the order the reader chose. An unavailable
    /// selection invalidates the whole list; it can never silently shrink the model input.
    public func knowledgeFollowUpSources(for choices: [KnowledgeSourceChoice]) throws -> [KnowledgeFollowUpSource] {
        guard (1...KnowledgeFollowUp.maximumSources).contains(choices.count),
              Set(choices.map(\.sourceID)).count == choices.count else {
            throw ReadingError.invalid("请选择 1–\(KnowledgeFollowUp.maximumSources) 处不同的原文。")
        }
        var found: [String: KnowledgeFollowUpSource] = [:]
        var books: [String: BookProject?] = [:]
        for (owner, group) in Dictionary(grouping: choices, by: \.entryID) {
            try Task.checkCancellation()
            for source in try attachedFollowUpSources(in: owner, ids: Set(group.map(\.sourceID)), books: &books) {
                found[source.id] = source
            }
        }
        return try choices.map { choice in
            guard let source = found[choice.sourceID] else { throw ReadingError.invalid("摘记出处已变化，请重新选择。") }
            return source
        }
    }

    private func attachedFollowUpSources(in entryID: String, ids citationIDs: Set<String>,
                                         books: inout [String: BookProject?]) throws -> [KnowledgeFollowUpSource] {
        let entry = try readKnowledgeEntry(entryID, at: rootURL)
        var sources = entry.citations.filter { citationIDs.contains($0.id) }.map(KnowledgeFollowUpSource.quotation)
        if sources.count < citationIDs.count {
            try recoverKnowledgeOwnerTransactions(entry)
            let body = try readKnowledgeMarkdown(entryID)
            let remaining = citationIDs.subtracting(sources.map(\.id))
            let needsTextLayers = remaining.contains { !$0.hasPrefix("readingbook://book/") }
            let scans = try knowledgeScanReferences(in: body.text, books: &books) { _ in needsTextLayers }.compactMap(\.scan)
            sources += scans.map(KnowledgeFollowUpSource.scan)
            sources = KnowledgeFollowUpSource.includingSelectedTextLayers(in: sources, selectedIDs: citationIDs)
                .filter { citationIDs.contains($0.id) }
        }
        guard sources.count == citationIDs.count else { throw ReadingError.invalid("摘记出处已变化，请重新选择。") }
        return sources
    }

    private func validatedFollowUpQuestion(_ raw: String) throws -> String {
        let question = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...4_000).contains(question.count), question.utf8.count <= 16_000, !question.contains("\0") else {
            throw ReadingError.invalid("请输入不超过 4,000 字的问题。")
        }
        return question
    }

    private func prepareKnowledgeFollowUp(entryID: String, sources: [KnowledgeFollowUpSource], question: String,
                                          history: [KnowledgeFollowUpAnswer]) throws -> KnowledgeFollowUp {
        var verifiedBooks: [String: BookProject] = [:]
        var units: [String: SourceUnit] = [:]
        let verified = try sources.map { source -> KnowledgeFollowUpSource in
            try Task.checkCancellation()
            do {
                switch source {
                case .quotation(let citation):
                    let book = try verifiedBooks[citation.bookID] ?? verifiedKnowledgeBook(citation.bookID, expectedSourceHash: citation.sourceHash)
                    verifiedBooks[citation.bookID] = book
                    let unit = try citation.resolve(in: book)
                    let verified: KnowledgeCitation
                    if citation.anchor != nil { verified = citation }
                    else {
                        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: citation.sourceHash, unitID: citation.unitID,
                            quote: citation.quote, in: book)
                        verified = try KnowledgeCitation(anchor: anchor, in: book)
                    }
                    units[verified.id] = unit
                    return .quotation(verified)
                case .scan(let scan):
                    let book = try verifiedBooks[scan.bookID] ?? verifiedKnowledgeBook(scan.bookID, expectedSourceHash: PDFQuoteReview.citationEdition(scan.url))
                    verifiedBooks[scan.bookID] = book
                    guard PDFQuoteReview.saved(at: scan.url, in: book) != nil else { throw KnowledgeSourceProblem.positionChanged }
                    return source
                }
            } catch {
                try Task.checkCancellation()
                throw ReadingError.invalid("「\(source.bookTitle)」的这处\(source.isScan ? "裁图" : "引文")无法确认。请核对出处后再试。\n\(error.localizedDescription)")
            }
        }
        guard Set(verified.map(\.id)).count == verified.count else {
            throw ReadingError.invalid("两处选择指向同一段原文，保留其中一处即可。")
        }
        return .init(entryID: entryID, question: question, sources: verified, history: history, units: units)
    }

    public func saveKnowledgeFollowUp(_ answer: KnowledgeFollowUpAnswer) throws -> KnowledgeEntrySnapshot {
        try saveKnowledgeFollowUp(answer, to: answer.entryID)
    }

    public func saveKnowledgeFollowUp(_ answer: KnowledgeFollowUpAnswer, to entryID: String) throws -> KnowledgeEntrySnapshot {
        let latest = try readKnowledge(entryID)
        return try appendKnowledgeSection(answer.markdown, marker: answer.saveMarker,
            links: answer.passages.map { ($0.source.isScan ? "scan-review" : "unit", $0.url) },
            citations: answer.passages.compactMap(\.citationToOpen), to: latest)
    }

    func appendKnowledgeSection(_ sectionMarkdown: String, marker: String, links: [(kind: String, url: URL)],
                                citations: [KnowledgeCitation], readerAnswer: KnowledgeReaderAnswerReference? = nil,
                                atEnd: Bool = false, to latest: KnowledgeEntrySnapshot) throws -> KnowledgeEntrySnapshot {
        let alreadySaved = latest.markdown.components(separatedBy: "\n").contains(marker)
        if alreadySaved && readerAnswer == nil { return latest }
        var markdown = latest.markdown
        if !alreadySaved {
            let separator = atEnd ? MarkdownReferenceLinks.appendSeparator(after: latest.markdown)
                : (latest.markdown.hasSuffix("\n") ? "\n" : "\n\n")
            let prefix = latest.markdown.isEmpty ? "" : latest.markdown + separator
            let section = sectionMarkdown + "\n"
            markdown = prefix + section
            let start = prefix.utf8.count
            // An unfinished Markdown fence in the user's note can hide the entire appended answer.
            for (kind, targets) in Dictionary(grouping: links, by: { $0.kind }) {
                let visible = Set(MarkdownReferenceLinks.bookLinks(markdown, kind: kind)
                    .filter { $0.range.lowerBound >= start }.map { $0.url.absoluteString })
                if !targets.allSatisfy({ visible.contains(MarkdownReferenceLinks.markdownDestination($0.url)) }) {
                    markdown = section + "\n" + latest.markdown
                    break
                }
            }
        }
        guard markdown.utf8.count <= Self.documentLimit else { throw ReadingError.invalid("单篇 Markdown 超过 16 MiB。") }
        var entry = latest.entry
        var known = Set(entry.citations.map(\.id))
        for citation in citations where known.insert(citation.id).inserted { entry.citations.append(citation) }
        if let readerAnswer, entry.readerAnswers?.contains(readerAnswer) != true {
            if entry.readerAnswers?.contains(where: { $0.id == readerAnswer.id }) == true {
                throw ReadingError.invalid("这条追问的出处已变化。")
            }
            if entry.readerAnswers == nil { entry.readerAnswers = [] }
            entry.readerAnswers?.append(readerAnswer)
        }
        return try commitKnowledgeBody(markdown, entry: entry, previous: latest)
    }

    /// Swap the body and its associated metadata as one recoverable change.
    func commitKnowledgeBody(_ markdown: String, entry: KnowledgeEntry, previous latest: KnowledgeEntrySnapshot) throws -> KnowledgeEntrySnapshot {
        let entryID = latest.entry.id
        guard entry.id == entryID, markdown.utf8.count <= Self.documentLimit else { throw ReadingError.invalid("无法保存这篇摘记。") }
        guard entry != latest.entry else {
            if markdown.utf8.elementsEqual(latest.markdown.utf8) { return latest }
            return try saveKnowledgeBody(entryID, markdown: markdown, expectedContentHash: latest.contentHash)
        }
        // The note body and its new exact-quotation anchors must appear together, including after a retry.
        let body = Data(markdown.utf8)
        let contentHash = try BookImporter.sha256(body)
        let directory = try knowledgeDirectory(entryID, at: rootURL)
        let staging = try temporaryDirectory(near: rootURL, prefix: ".readingbook-knowledge-")
        defer { removeOwnTemporary(staging) }
        let replacement = try child(staging, "entry")
        try files.copyItem(at: directory, to: replacement)
        try writeKnowledgeMetadata(entry, in: replacement)
        try atomicWrite(body, to: child(replacement, "body.md"))
        let current = try readKnowledge(entryID)
        guard current.contentHash == latest.contentHash, current.entry == latest.entry else {
            throw ReadingError.invalid("这条摘记刚刚有了改动，请重新保存。")
        }
        guard renamex_np(replacement.path, directory.path, UInt32(RENAME_SWAP)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return .init(entry: entry, markdown: markdown, contentHash: contentHash)
    }

    public func verifiedKnowledgeBook(_ bookID: String, expectedSourceHash: String? = nil) throws -> BookProject {
        let (book, source) = try knowledgeBookAndFile(bookID)
        guard expectedSourceHash == nil || expectedSourceHash == book.sourceHash else { throw KnowledgeSourceProblem.editionChanged }
        guard files.fileExists(atPath: source.path) else { throw KnowledgeSourceProblem.missingFile }
        try requireKnowledgeEdition(at: source, hash: book.sourceHash)
        return stampForPublication(book)
    }

    public func knowledgeOriginalLocation(_ bookID: String) throws -> URL { try knowledgeBookAndFile(bookID).1 }

    /// Reconnect an exact copy to its existing project. Existing files, even a
    /// conflicting edition, are never replaced by this operation.
    public func restoreKnowledgeOriginal(_ bookID: String, expectedSourceHash: String?, from original: URL) throws -> BookProject {
        let (book, destination) = try knowledgeBookAndFile(bookID)
        guard expectedSourceHash == nil || expectedSourceHash == book.sourceHash else { throw KnowledgeSourceProblem.editionChanged }
        if files.fileExists(atPath: destination.path) { return try verifiedKnowledgeBook(bookID, expectedSourceHash: expectedSourceHash) }
        try validate(book)
        try requireKnowledgeEdition(at: original, hash: book.sourceHash)
        let parent = try ensureDirectory(destination.deletingLastPathComponent())
        let staging = try temporaryDirectory(near: parent, prefix: ".readingbook-restore-original-")
        defer { removeOwnTemporary(staging) }
        let copy = try child(staging, book.originalName)
        try files.copyItem(at: original, to: copy)
        try requireKnowledgeEdition(at: copy, hash: book.sourceHash)
        try requireVacant(destination)
        try files.moveItem(at: copy, to: destination)
        return stampForPublication(book)
    }

    private func knowledgeBookAndFile(_ bookID: String) throws -> (BookProject, URL) {
        let directory = try bookDirectory(bookID, mustExist: false)
        guard files.fileExists(atPath: directory.path) else {
            let archived = try archivedBookDirectory(bookID, mustExist: false)
            throw files.fileExists(atPath: archived.path) ? KnowledgeSourceProblem.archived : .notInLibrary
        }
        guard !(try libraryMembership()).removed.keys.contains(bookID) else { throw KnowledgeSourceProblem.removed }
        let book = try readProject(in: directory)
        guard book.id == bookID else { throw KnowledgeSourceProblem.unreadable }
        let source = try child(child(directory, "source"), book.originalName)
        return (book, source)
    }

    private func requireKnowledgeEdition(at url: URL, hash: String) throws {
        guard url.isFileURL, let matches = try? originalMatches(at: url, expectedHash: hash) else { throw KnowledgeSourceProblem.unreadable }
        guard matches else { throw KnowledgeSourceProblem.editionChanged }
    }

    func validateKnowledgeLibrary(at root: URL) throws {
        let folder = try child(root, KnowledgeEntry.directoryName)
        guard files.fileExists(atPath: folder.path) else { return }
        try requireDirectory(folder)
        for id in try files.contentsOfDirectory(atPath: folder.path) where id != ".DS_Store" {
            _ = try readKnowledgeEntry(id, at: root)
            let directory = try knowledgeDirectory(id, at: root)
            let names = Set(try files.contentsOfDirectory(atPath: directory.path).filter { $0 != ".DS_Store" })
            let body = try readLimited(knowledgeBodyURL(id, at: root), limit: Self.documentLimit)
            guard names == ["entry.json", "body.md"], String(data: body, encoding: .utf8) != nil else {
                throw ReadingError.invalid("知识库记录存在未登记文件或无法读取的正文，保留现场。")
            }
        }
    }

    func knowledgeBodyURL(_ id: String, at root: URL) throws -> URL {
        try child(knowledgeDirectory(id, at: root), "body.md")
    }

    private func knowledgeDirectory(_ id: String, at root: URL) throws -> URL {
        guard KnowledgeEntry.isIdentifier(id) else { throw ReadingError.invalid("知识库记录 ID 无效。") }
        return try child(child(root, KnowledgeEntry.directoryName), id)
    }

    private func knowledgeEntryIfPresent(_ id: String, at root: URL) throws -> KnowledgeEntry? {
        let directory = try knowledgeDirectory(id, at: root)
        return files.fileExists(atPath: directory.path) ? try readKnowledgeEntry(id, at: root) : nil
    }

    private func readKnowledgeEntry(_ id: String, at root: URL) throws -> KnowledgeEntry {
        let directory = try knowledgeDirectory(id, at: root)
        let data = try readLimited(child(directory, "entry.json"), limit: Self.knowledgeMetadataLimit)
        let entry = try JSONDecoder().decode(KnowledgeEntry.self, from: data)
        guard entry.id == id else { throw ReadingError.invalid("知识库记录 ID 与目录不符。") }
        try entry.validate()
        return entry
    }

    private func writeKnowledgeMetadata(_ entry: KnowledgeEntry, in directory: URL) throws {
        try entry.validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(entry)
        guard data.count <= Self.knowledgeMetadataLimit else { throw ReadingError.invalid("此条知识的出处清单过大。") }
        try atomicWrite(data, to: child(directory, "entry.json"))
    }

    private func createKnowledgeEntry(_ entry: KnowledgeEntry, body: Data) throws {
        guard body.count <= Self.documentLimit else { throw ReadingError.invalid("单篇 Markdown 超过 16 MiB。") }
        let directory = try knowledgeDirectory(entry.id, at: rootURL)
        _ = try ensureDirectory(directory.deletingLastPathComponent())
        // Commit the body and metadata together with one same-volume rename.
        let staging = try temporaryDirectory(near: rootURL, prefix: ".readingbook-knowledge-")
        defer { removeOwnTemporary(staging) }
        try atomicWrite(body, to: child(staging, "body.md"))
        try writeKnowledgeMetadata(entry, in: staging)
        try files.moveItem(at: staging, to: directory)
    }

    private func recoverKnowledgeOwnerTransactions(_ entry: KnowledgeEntry) throws {
        for namespace in ["books", "trash"] {
            let directory = try child(child(rootURL, namespace), entry.originBookID)
            if files.fileExists(atPath: directory.path) { try recoverDocument(in: directory) }
        }
    }
}
