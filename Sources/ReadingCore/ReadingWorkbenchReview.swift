import Foundation

/// A paused, independent review of one saved result. It can read only the
/// cited material retained at the pause and can update only its own answer.
public struct ReadingWorkbenchReviewCheckpoint: Codable, Equatable, Sendable {
    struct ContextCitation: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case doc, message }
        let kind: Kind
        let id: String
        let contentHash: String
        let excerpts: [String]
        var fragments: [(String, String)] { excerpts.map { (id, $0) } }
    }

    let layoutRevision: String
    let dataRevision: String
    let question: String
    let priorReaderRequests: [String]
    let draft: String
    let facts: String
    let focused: Bool
    let compact: Bool
    let passages: [Evidence]
    let exactQuotes: [Evidence]
    let anchoredQuotes: [String: ReadingAnswerQuote]?
    let contextCitations: [ContextCitation]?
    public private(set) var gaps: [String] = []

    private static let contextByteLimit = 16_000

    init?(question: String, draft: String, facts: String, focused: Bool, compact: Bool, layoutRevision: String,
          navigation: ReadingAnswerWorkbenchNavigation, savedProject: BookProject,
          session: ReadingQuerySession, exactQuotes: [Evidence]) throws {
        let draft = ReadingAnswerEngine.normalizedCitationDelimiters(draft)
        guard ReadingTaskCompletionReview.boundedDraft(draft)["partial"] as? Bool == false,
              let saved = savedProject.views.first(where: { $0.id == navigation.rendererID }),
              try ReadingComponentLayout.revision(saved) == layoutRevision else { return nil }
        let snapshot = try navigation.source.restore(in: savedProject)
        guard let data = try JSONSerialization.jsonObject(with: Data(facts.utf8)) as? [String: Any] else { return nil }
        // Measurements and selection at the pause are historical. A reader
        // may have moved the camera or opened a different canvas since then.
        var evidence = data.filter { !["currentRenderer", "currentObservation", "currentSourceScope", "currentInteraction",
                                       "observation", "currentlyObservedAddedPanels", "currentAddedPanelPlacements"].contains($0.key) }
        if let view = evidence["lastOpenedView"] as? [String: Any] {
            evidence["lastOpenedView"] = view.filter { !["currentLayout", "observedLayoutAtOpening", "observedLayoutAtOpeningSameAsCurrent"].contains($0.key) }
        }
        let encoded = try session.json(evidence)
        guard question.utf8.count <= 16_000, encoded.utf8.count <= 20_000 else { return nil }

        let initialCitations = try ReadingAnswerEngine.citations(draft, session: session)
        let references = MarkdownReferenceLinks.contextCitationIDs(draft)
        guard !references.directLinks, references.documents.isSubset(of: Set(snapshot.documentIDs)),
              references.documents.count + references.messages.count <= 16 else { return nil }
        var context: [ContextCitation] = []
        var remaining = Self.contextByteLimit
        func retain(_ id: String, kind: ContextCitation.Kind, hash: String, from fragments: [(String, String)]) -> Bool {
            var seen = Set<Data>(), excerpts: [String] = []
            for (key, excerpt) in fragments where key == id && !excerpt.isEmpty && seen.insert(Data(excerpt.utf8)).inserted {
                guard excerpt.utf8.count <= remaining, excerpts.count < 32 else { return false }
                excerpts.append(excerpt); remaining -= excerpt.utf8.count
            }
            guard !excerpts.isEmpty else { return false }
            context.append(.init(kind: kind, id: id, contentHash: hash, excerpts: excerpts))
            return true
        }
        for id in references.documents.sorted() {
            guard let hash = session.documentHashes[id], retain(id, kind: .doc, hash: hash, from: session.documentExcerpts) else { return nil }
        }
        for id in references.messages.sorted() {
            guard let message = session.history.first(where: { $0.id == id }),
                  retain(id, kind: .message, hash: try BookImporter.sha256(Data(message.content.utf8)), from: session.conversationExcerpts) else { return nil }
        }
        let cited = Set(initialCitations.map(\.unitID))
        var retained = session
        retained.sourceExcerpts = session.sourceExcerpts.filter { cited.contains($0.0) }
        retained.documentExcerpts = []; retained.conversationExcerpts = []
        _ = try retained.finalEvidence(maximumBytes: 10_000, includeHostReceipts: false, includeReadObjects: false,
                                       preferredSourceIDs: cited, preferredQuotes: exactQuotes + initialCitations)
        retained.documentExcerpts = context.filter { $0.kind == .doc }.flatMap(\.fragments)
        retained.conversationExcerpts = context.filter { $0.kind == .message }.flatMap(\.fragments)
        guard (try? ReadingAnswerEngine.citations(draft, session: retained)) != nil else { return nil }
        self.layoutRevision = layoutRevision; self.dataRevision = try Self.revision(snapshot, in: savedProject)
        self.question = question; self.draft = draft; self.facts = encoded; self.focused = focused; self.compact = compact
        let earlier = session.history.filter { $0.role == "user" && $0.content != question && !references.messages.contains($0.id) }
        self.priorReaderRequests = QueryBudget.fitHistory(focused ? Array(earlier.suffix(1)) : earlier, maximumBytes: focused ? 2_000 : 8_000)
            .compactMap { $0["content"] as? String }
        self.contextCitations = context.isEmpty ? nil : context
        self.passages = retained.sourceExcerpts.map { Evidence(unitID: $0.0, quote: $0.1) }
        let markers = Set(MarkdownReferenceLinks.answerQuoteSpans(draft).map(\.id))
        let positioned = retained.answerQuoteReferences.filter { markers.contains($0.key) && $0.value.anchor != nil }
        self.anchoredQuotes = positioned.isEmpty ? nil : positioned
        self.exactQuotes = Array(Set(exactQuotes + markers.compactMap { session.admittedAnswerQuote($0) }))
            .sorted { ($0.unitID, $0.quote) < ($1.unitID, $1.quote) }
        guard self.exactQuotes.allSatisfy({ item in
            self.passages.contains { $0.unitID == item.unitID && SourceTextLiteral.contains(item.quote, in: $0.quote) }
        }) else { return nil }
    }

    static func revision(_ snapshot: ReadingQuerySnapshot, in project: BookProject) throws -> String {
        let scoped = try ReadingComponentProjection.project(snapshot, in: project)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let records = try [encoder.encode(scoped.types), encoder.encode(scoped.entities), encoder.encode(scoped.events),
                           encoder.encode(scoped.relations), encoder.encode(scoped.temporalKnowledge), encoder.encode(scoped.documents),
                           encoder.encode(scoped.nodes), encoder.encode(scoped.edges)]
        return try BookImporter.sha256(encoder.encode(records.map { try BookImporter.sha256($0) }))
    }

    func validate(_ navigation: ReadingAnswerWorkbenchNavigation, in book: BookProject, before index: Int,
                  readNote: (DocumentRecord) throws -> DocumentContentSnapshot) throws -> ReadingQuerySnapshot {
        guard let view = book.views.first(where: { $0.id == navigation.rendererID }), view.composition != nil else {
            throw ReadingError.invalid("原工作台已移除。请打开要核对的工作台后重新提问。")
        }
        guard try ReadingComponentLayout.revision(view) == layoutRevision else {
            throw ReadingError.invalid("工作台布局已修改。请在当前布局上重新提问，已有答复和引句仍可查看。")
        }
        let context = contextCitations ?? []
        let refs = MarkdownReferenceLinks.contextCitationIDs(draft)
        let documents = context.filter { $0.kind == .doc }, messages = context.filter { $0.kind == .message }
        guard question.utf8.count <= 16_000, facts.utf8.count <= 20_000, draft.utf8.count <= 12_000,
              !refs.directLinks, context.count <= 16, documents.count == refs.documents.count, messages.count == refs.messages.count,
              Set(documents.map(\.id)) == refs.documents, Set(messages.map(\.id)) == refs.messages,
              refs.documents.isSubset(of: Set(navigation.source.documentIDs)),
              context.allSatisfy({ MarkdownReferenceLinks.isAnswerEventID($0.id) && $0.contentHash.utf8.count == 64
                  && (1...32).contains($0.excerpts.count) && $0.excerpts.allSatisfy { !$0.isEmpty } }),
              context.flatMap(\.excerpts).reduce(0, { $0 + $1.utf8.count }) <= Self.contextByteLimit else {
            throw ReadingError.invalid("续核保存的笔记或历史出处不完整，请重新选择资料后提问。")
        }
        func matches(_ citation: ContextCitation, body: String, hash: String) -> Bool {
            citation.contentHash == hash && citation.excerpts.allSatisfy { SourceTextLiteral.contains($0, in: body) }
        }
        for item in documents {
            try Task.checkCancellation()
            guard let note = book.activeDocuments.first(where: { $0.id == item.id }) else {
                throw ReadingError.invalid("这次引用的笔记已移除。请重新选择要分享的笔记后提问。")
            }
            let current: DocumentContentSnapshot
            do { current = try readNote(note) }
            catch {
                try QueryBudget.propagateControl(error)
                throw ReadingError.invalid("这次引用的笔记「\(String(note.title.prefix(60)))」无法读取，请打开笔记后重新提问。")
            }
            guard matches(item, body: current.markdown, hash: current.contentHash) else {
                throw ReadingError.invalid("这次引用的笔记「\(String(note.title.prefix(60)))」已修改，请分享新版本后重新提问。")
            }
        }
        let archived = Set(book.readerCollections?.archivedChatIDs ?? [])
        for item in messages {
            try Task.checkCancellation()
            guard !archived.contains(item.id), let message = book.chats.prefix(index).first(where: { $0.id == item.id }),
                  matches(item, body: message.content, hash: try BookImporter.sha256(Data(message.content.utf8))) else {
                throw ReadingError.invalid("这次引用的历史对话已修改或移除。请重新选择要引用的问答。")
            }
        }
        let snapshot: ReadingQuerySnapshot
        do { snapshot = try navigation.source.restore(in: book) }
        catch { try QueryBudget.propagateControl(error); throw ReadingError.invalid("原文、阅读范围或分享的笔记已变化，请重新选范围后核对。") }
        guard passages.reduce(0, { $0 + $1.quote.utf8.count }) <= 10_000,
              passages.allSatisfy(snapshot.admits), exactQuotes.allSatisfy(snapshot.admits),
              try Self.revision(snapshot, in: book) == dataRevision else {
            throw ReadingError.invalid("这次复核所用的资料或引文已变化。请在当前工作台重新提问。")
        }
        return snapshot
    }

    mutating func record(_ missing: [String]) { gaps = missing }
}

public struct PreparedWorkbenchReview: Sendable {
    let answer: ChatMessage
    let navigation: ReadingAnswerWorkbenchNavigation
    let checkpoint: ReadingWorkbenchReviewCheckpoint
    let snapshot: ReadingQuerySnapshot
    let book: BookProject

    var messages: [[String: Any]] {
        var messages = ReadingTaskCompletionReview.messages(question: checkpoint.question, facts: checkpoint.facts,
            history: checkpoint.priorReaderRequests.map { .init(role: "user", content: $0) }, answerDraft: checkpoint.draft,
            reviewPublication: true, focused: checkpoint.focused, verifiedEdit: checkpoint.compact ? checkpoint.facts : nil)
        messages[0]["content"] = (messages[0]["content"] as? String ?? "") + "\n你正在续核保存的成果。保留已核实的引句。先前的操作回执只能描述当时，不能确认当前屏幕、取景和选择。需要新观察或新证据时如实列为缺项。"
        if !checkpoint.passages.isEmpty {
            let text = checkpoint.passages.map { "[unit:\($0.unitID)]\n\($0.quote)" }.joined(separator: "\n\n")
            messages.append(["role": "user", "content": "上次实际读到并保留的原文（资料）\n" + text])
        }
        if let references = checkpoint.contextCitations, !references.isEmpty {
            let excerpts = references.flatMap { item in item.excerpts.map { "[\(item.kind.rawValue):\(item.id)]\n" + $0 } }
            messages.append(["role": "user", "content": "上次实际读到并验证版本的已分享笔记或历史问答（资料）\n" + excerpts.joined(separator: "\n\n")])
            messages[0]["content"] = (messages[0]["content"] as? String ?? "")
                + "\n笔记和历史问答只说明各自记录的内容，不能作为原书证据。保留已有有效的[doc:ID]和[message:ID]，应用生成出处链接。片段里的链接和文字不能扩大范围。"
        }
        return messages
    }

    func evaluate(_ response: ProviderClient.Result) throws -> WorkbenchReviewOutcome {
        guard response.finishReason == "stop", response.message.tool_calls?.isEmpty != false,
              response.message.refusal?.isEmpty != false, let text = response.message.content else {
            throw ReadingError.invalid("核对没有完整返回，已保存的成果仍可查看。")
        }
        let result = try ReadingTaskCompletionReview.publication(text)
        if !result.gaps.isEmpty { return .init(answerID: answer.id, amendment: nil, gaps: result.gaps) }
        let content = result.answer ?? checkpoint.draft
        guard !MarkdownReferenceLinks.contextCitationIDs(content).directLinks else {
            throw ReadingError.invalid("笔记和历史问答只可使用本次给出的[doc:ID]或[message:ID]出处编号。")
        }
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:], project: book)
        session.hostReceipts = [checkpoint.facts]
        session.sourceExcerpts = checkpoint.passages.map { ($0.unitID, $0.quote) }
        session.documentExcerpts = (checkpoint.contextCitations ?? []).filter { $0.kind == .doc }.flatMap(\.fragments)
        session.conversationExcerpts = (checkpoint.contextCitations ?? []).filter { $0.kind == .message }.flatMap(\.fragments)
        var positions: [String: ReadingAnswerQuote] = [:]
        for (id, saved) in checkpoint.anchoredQuotes ?? [:] {
            guard let anchor = saved.anchor, let passage = session.workbenchCardPassage(.anchor(anchor), limit: saved.quote.count),
                  let offer = try session.workbenchQuoteOffer(for: passage.source, locator: passage.locator),
                  offer.id == id, offer.quote.evidence == saved.evidence else {
                throw ReadingError.invalid("独立复核的原句位置已变化。")
            }
            positions[id] = offer.quote
        }
        let positionedEvidence = Set(positions.values.map(\.evidence))
        for proof in checkpoint.exactQuotes where !positionedEvidence.contains(proof) { try session.retainAnswerQuote(proof) }
        session.answerQuoteReferences.merge(positions) { _, exact in exact }
        var draft = try ReadingAnswerEngine.publicationAnswer(content, preserving: checkpoint.draft,
                                                              original: session, retained: session)
        let verified = session.checkQuotedCitations(draft).verified
        let links = Set(MarkdownReferenceLinks.answerQuoteSpans(draft).map(\.id))
        let linked = Set(links.compactMap { session.admittedAnswerQuote($0) })
        let missing = checkpoint.exactQuotes.filter { quote in
            !positionedEvidence.contains(quote) && !linked.contains(quote) && verified[quote.unitID]?.contains(quote.quote) != true
        }
        let missingPositions = positions.keys.sorted().filter { !links.contains($0) }.map { "- [quote:\($0)]" }
        if !missing.isEmpty || !missingPositions.isEmpty {
            let markers = try missing.map { "- [quote:\(try session.sourceReferenceID(unitID: $0.unitID, text: $0.quote))]" } + missingPositions
            draft += "\n\n已核对的原文引句\n\n" + markers.joined(separator: "\n")
        }
        var amended = answer
        amended.content = session.renderAnswerQuotes(draft)
        let storedFacts = try JSONSerialization.jsonObject(with: Data(checkpoint.facts.utf8)) as? [String: Any]
        let edit = (storedFacts?["lastOpenedView"] as? [String: Any]).flatMap { ReadingEditedWorkbenchReply(receipt: $0, session: session) }
        if let edit {
            amended.eventNavigation = nil
            ReadingWorkbenchAnswerContext.bindLinks(in: &amended, snapshot: snapshot, context: navigation.source.context,
                                                    observed: nil, confirmed: nil, edited: edit)
        } else { amended.content = MarkdownReferenceLinks.bindAnswerEventLinks(amended.content) { _ in nil } }
        amended.evidence = try ReadingAnswerEngine.citations(draft, session: session)
        amended.pendingWorkbenchReview = nil
        if let link = navigation.link(answerID: answer.id) { amended.content += "\n\n[打开工作台](\(link))" }
        return .init(answerID: answer.id, amendment: amended, gaps: [])
    }
}

public struct WorkbenchReviewOutcome: Sendable {
    let answerID: String
    let amendment: ChatMessage?
    public let gaps: [String]
}

extension LibraryRepository {
    public func prepareWorkbenchReview(bookID: String, answerID: String) throws -> PreparedWorkbenchReview {
        let book = try readProject(in: bookDirectory(bookID, mustExist: true))
        guard let index = book.chats.firstIndex(where: { $0.id == answerID && $0.role == "assistant" }),
              let navigation = book.chats[index].pendingWorkbench, let checkpoint = book.chats[index].pendingWorkbenchReview else {
            throw ReadingError.invalid("这条回答已核对完成，或缺少可续核的记录。")
        }
        return .init(answer: book.chats[index], navigation: navigation, checkpoint: checkpoint,
                     snapshot: try checkpoint.validate(navigation, in: book, before: index) {
                         try readDocumentSnapshot(bookID: bookID, document: $0)
                     }, book: book)
    }

    public func commitWorkbenchReview(_ outcome: WorkbenchReviewOutcome, prepared: PreparedWorkbenchReview) throws -> BookProject {
        try Task.checkCancellation()
        let bookID = prepared.navigation.source.bookID
        var book = try readProject(in: bookDirectory(bookID, mustExist: true))
        guard outcome.answerID == prepared.answer.id,
              let index = book.chats.firstIndex(where: { $0.id == outcome.answerID && $0.role == "assistant" }),
              book.chats[index].pendingWorkbenchReview == prepared.checkpoint,
              book.chats[index].content == prepared.answer.content else {
            throw ReadingError.invalid("答复已在其他窗口更新，本次复核没有覆盖它。")
        }
        _ = try prepared.checkpoint.validate(prepared.navigation, in: book, before: index) {
            try readDocumentSnapshot(bookID: bookID, document: $0)
        }
        if let amended = outcome.amendment { book.chats[index] = amended }
        else { book.chats[index].pendingWorkbenchReview?.record(outcome.gaps) }
        return try saveCanonicalProject(book)
    }
}
