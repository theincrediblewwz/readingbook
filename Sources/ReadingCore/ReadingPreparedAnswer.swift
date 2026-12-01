import Foundation

/// A reader-selected claim and the citation links around it in the answer.
/// A citation is a place to look under the current scope, never a new grant.
public struct ReadingAnswerFocus: Sendable {
    public struct SourceChoice: Hashable, Identifiable, Sendable {
        public let id: String
        public let locator: String
        public let url: URL
        fileprivate let unitID: String
    }

    public struct Bookmark: Codable, Equatable, Sendable {
        fileprivate let answerID: String
        fileprivate let answerHash: String
        fileprivate let text: String
        fileprivate let citationLinks: [String]
        fileprivate let supplementalSources: Set<String>

        var isValid: Bool {
            (1...256).contains(answerID.utf8.count) && answerHash.count == 64 &&
                (1...ReadingAnswerFocus.maximumCharacters).contains(text.count) && text.utf8.count <= 16_384 &&
                citationLinks.count <= 4 && citationLinks.allSatisfy { $0.utf8.count <= 16_384 } &&
                supplementalSources.count <= 4 && supplementalSources.allSatisfy { $0.utf8.count <= 261 }
        }

        public func restore(in book: BookProject) -> ReadingAnswerFocus? {
            guard isValid, let answer = book.chats.first(where: { $0.id == answerID && $0.role == "assistant" }),
                  (try? BookImporter.sha256(Data(answer.content.utf8))) == answerHash,
                  var focus = ReadingAnswerFocus(text: text, citationLinks: citationLinks, answer: answer, in: book) else { return nil }
            let available = Set(focus.sourceChoices(in: book).map(\.id))
            focus.supplementalSources = supplementalSources.intersection(available)
            return focus
        }
    }

    public static let maximumCharacters = 1_000
    public let id = UUID()
    public let text: String
    let evidence: [Evidence]
    private let sourceURLs: [Evidence: URL]
    private var supplementalSources: Set<String> = []
    public var citationCount: Int { evidence.count }
    private let answerID: String
    private let answerContent: String
    private let bookID: String
    private let sourceHash: String

    public init?(text: String, citationLinks: [String], answer: ChatMessage, in book: BookProject) {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty, text.count <= Self.maximumCharacters, answer.role == "assistant",
              let stored = book.chats.first(where: { $0.id == answer.id && $0.role == "assistant" && $0.content == answer.content }) else { return nil }
        self.text = text; answerID = answer.id; answerContent = answer.content
        bookID = book.id; sourceHash = book.sourceHash
        guard let context = stored.readingContext, context.sourceHash == book.sourceHash, !citationLinks.isEmpty else {
            evidence = []; sourceURLs = [:]; return
        }
        let links = citationLinks.prefix(8).compactMap { URLComponents(string: $0)?.url }
        let units = Set(context.unitIDs)
        let saved = Set(stored.evidence)
        let explicit = MarkdownReferenceLinks.unitLinks(stored.content, bookID: book.id)
        let markers = Set(MarkdownReferenceLinks.unitCitationSpans(stored.content).map(\.id))
        var passages: [Evidence] = []
        var urls: [Evidence: URL] = [:]
        for url in links {
            let path = url.pathComponents
            guard url.scheme == "readingbook", url.host == "book", path.count == 4,
                  path[1] == book.id, path[2] == "unit", units.contains(path[3]) else { continue }
            let unitID = path[3]
            let exact = explicit.first { $0.url == url }
            if let quote = exact?.quote {
                let proof = Evidence(unitID: unitID, quote: quote)
                if saved.contains(proof), urls[proof] == nil { passages.append(proof); urls[proof] = url }
            } else if exact != nil || (url.query == nil && url.fragment == nil && markers.contains(unitID)) {
                let matching = stored.evidence.filter { $0.unitID == unitID }
                if matching.count == 1, let proof = matching.first, urls[proof] == nil { passages.append(proof); urls[proof] = url }
            }
            if passages.count == 4 { break }
        }
        evidence = passages; sourceURLs = urls
    }

    func matches(_ project: BookProject) -> Bool {
        bookID == project.id && sourceHash == project.sourceHash && project.chats.contains {
            $0.id == answerID && $0.role == "assistant" && $0.content == answerContent
        }
    }

    private func sourceChoices(in project: BookProject, outside snapshot: ReadingQuerySnapshot? = nil) -> [SourceChoice] {
        guard matches(project), snapshot.map({ $0.bookID == bookID && $0.sourceHash == sourceHash }) != false else { return [] }
        let ids = Set(evidence.map(\.unitID))
        let byID = Dictionary(grouping: project.units.filter { ids.contains($0.id) }, by: \.id)
        var seen = Set<String>()
        return evidence.compactMap { item in
            guard snapshot?.admits(item) != true, let matches = byID[item.unitID], matches.count == 1, let unit = matches.first,
                  SourceTextLiteral.contains(item.quote, in: unit.text), let url = sourceURLs[item] else { return nil }
            let page = unit.page.flatMap { $0 > 0 ? $0 : nil }
            let id = page.map { "page:\($0)" } ?? "unit:" + unit.id
            guard seen.insert(id).inserted else { return nil }
            return .init(id: id, locator: page.map { "第 \($0) 页" } ?? unit.locator, url: url, unitID: unit.id)
        }
    }

    public func sourcesOutside(_ snapshot: ReadingQuerySnapshot, in project: BookProject) -> [SourceChoice] {
        sourceChoices(in: project, outside: snapshot)
    }

    public func includesSupplement(_ choice: SourceChoice) -> Bool { supplementalSources.contains(choice.id) }

    public mutating func toggleSupplement(_ choice: SourceChoice) {
        if !supplementalSources.insert(choice.id).inserted { supplementalSources.remove(choice.id) }
    }

    public var bookmark: Bookmark? {
        guard let hash = try? BookImporter.sha256(Data(answerContent.utf8)) else { return nil }
        let bookmark = Bookmark(answerID: answerID, answerHash: hash, text: text,
            citationLinks: evidence.compactMap { sourceURLs[$0]?.absoluteString }, supplementalSources: supplementalSources)
        return bookmark.isValid ? bookmark : nil
    }

    fileprivate func applyingSupplements(to base: ReadingQuerySnapshot, in project: BookProject) throws -> ReadingQuerySnapshot {
        guard !supplementalSources.isEmpty else { return base }
        let available = sourceChoices(in: project)
        guard supplementalSources.isSubset(of: Set(available.map(\.id))) else {
            throw ReadingError.invalid("补读出处已变化，请重新选择。")
        }
        let chosen = sourcesOutside(base, in: project).filter(includesSupplement)
        guard !chosen.isEmpty else { return base }
        let pages = try chosen.map { choice in
            try ReadingQuerySnapshot.freeze(scope: .page, in: project,
                context: .init(sourceHash: project.sourceHash, unitID: choice.unitID))
        }
        return try base.includingAnswerFocusSources(from: pages, labels: chosen.map(\.locator), in: project)
    }

    public func recordedQuestion(_ question: String) -> String {
        let escaped = text.map { "\\`*_{}[]()#+-.!<>|$~&".contains($0) ? "\\" + String($0) : String($0) }.joined()
        return question + "\n\n> 待核答复摘录 · " + escaped
    }
}

public struct ReadingQuestionDraftBookmark: Codable, Equatable, Sendable {
    public let question: String
    public let focus: ReadingAnswerFocus.Bookmark?
    public let sentQuestionID: String?
    public var knowledgeMaterial: KnowledgeChatMaterial?
    public var selectedSource: ReadingContext?

    public init(question: String, focus: ReadingAnswerFocus.Bookmark?, sentQuestionID: String?) {
        self.question = question; self.focus = focus; self.sentQuestionID = sentQuestionID
    }

    var isValid: Bool {
        (!question.isEmpty || focus != nil) && question.utf8.count <= 65_536 && focus?.isValid != false &&
            (sentQuestionID == nil || (focus != nil && (1...256).contains(sentQuestionID?.utf8.count ?? 0)))
    }
}

/// Constructed only beside the fresh snapshot below. History can consume this
/// read-only proof within this synchronous freeze, but an old public snapshot
/// cannot opt into it. It is not a grant for a later request or a writer.
struct FreshReadingAnswerInput {
    let project: BookProject
    let preferences: ReadingAnswerPreferences
    let snapshot: ReadingQuerySnapshot
    let chatContext: ReadingChatContext

    fileprivate init(project: BookProject, preferences: ReadingAnswerPreferences,
                     snapshot: ReadingQuerySnapshot, chatContext: ReadingChatContext) {
        self.project = project; self.preferences = preferences
        self.snapshot = snapshot; self.chatContext = chatContext
    }
}

/// One request's immutable project, source permissions and automatic history.
/// Keeping them together avoids freezing the entire book a second time after
/// the UI has already prepared its context. This is not a reusable writer grant.
public struct ReadingPreparedAnswer: Sendable {
    let project: BookProject
    let context: ReadingContext?
    let scope: ReadingQueryScope
    public let preferences: ReadingAnswerPreferences
    public let snapshot: ReadingQuerySnapshot
    /// Supplements can be read for this answer; organization keeps the original range.
    public let baseSnapshot: ReadingQuerySnapshot
    public let chatContext: ReadingChatContext
    public let history: [ChatMessage]
    public let referencedAnswers: [ReadingAnswerReference]
    let answerFocus: ReadingAnswerFocus?
    let knowledgeChatMaterial: KnowledgeChatMaterial?
    let knowledgeFocus: KnowledgeReadingFocus?
    let explicitNoteSelection: Bool

    private init(project: BookProject, context: ReadingContext?, scope: ReadingQueryScope,
                 preferences: ReadingAnswerPreferences, snapshot: ReadingQuerySnapshot, baseSnapshot: ReadingQuerySnapshot,
                 chatContext: ReadingChatContext, history: [ChatMessage], referencedAnswers: [ReadingAnswerReference],
                 answerFocus: ReadingAnswerFocus?, knowledgeFocus: KnowledgeReadingFocus?, knowledgeChatMaterial: KnowledgeChatMaterial?, explicitNoteSelection: Bool) {
        self.project = project; self.context = context; self.scope = scope
        self.preferences = preferences; self.snapshot = snapshot; self.baseSnapshot = baseSnapshot
        self.chatContext = chatContext; self.history = history
        self.referencedAnswers = referencedAnswers
        self.answerFocus = answerFocus
        self.knowledgeFocus = knowledgeFocus
        self.knowledgeChatMaterial = knowledgeChatMaterial
        self.explicitNoteSelection = explicitNoteSelection
    }

    public static func freeze(project: BookProject, scope: ReadingQueryScope, context: ReadingContext? = nil,
                              documentIDs: [String]? = nil, appendedDocumentIDs: [String] = [],
                              authorizedNodeIDs: [String] = [], preferences: ReadingAnswerPreferences = .init(),
                              referencedAnswerIDs: [String] = [], answerFocus: ReadingAnswerFocus? = nil,
                              knowledgeFocus: KnowledgeReadingFocus? = nil, knowledgeChatMaterial: KnowledgeChatMaterial? = nil) throws -> Self {
        try Task.checkCancellation()
        guard answerFocus?.matches(project) != false else { throw ReadingError.invalid("所选答复已变化，请重新选一句再发送。") }
        if knowledgeFocus != nil {
            guard preferences.interaction == .reading, knowledgeChatMaterial == nil, answerFocus == nil, referencedAnswerIDs.isEmpty,
                  (documentIDs ?? []).isEmpty, appendedDocumentIDs.isEmpty, authorizedNodeIDs.isEmpty else {
                throw ReadingError.invalid("此问题只带入所选出处与该条解读。要讨论更多材料，请先移除这条解读。")
            }
        }
        let references = try ReaderCollectionRuntime.explicitReferences(referencedAnswerIDs, in: project)
        let base = try ReadingQuerySnapshot.freeze(scope: scope, in: project, context: context,
            documentIDs: documentIDs, appendedDocumentIDs: appendedDocumentIDs,
            authorizedNodeIDs: preferences.interaction == .functional ? authorizedNodeIDs : [])
            .withContextIdentity(try ReaderCollectionRuntime.contextIdentity(preferences: preferences, references: references))
        try knowledgeFocus?.validate(in: project, snapshot: base)
        let snapshot = try answerFocus?.applyingSupplements(to: base, in: project) ?? base
        // Reading one later page must leave the history cursor where the
        // reader set it, before any intervening parts of the book.
        let historyContext = try ReadingChatContext(snapshot: base, avoidsSpoilers: preferences.avoidsSpoilers)
        let chatContext = snapshot.scopeFingerprint == base.scopeFingerprint ? historyContext
            : try ReadingChatContext(snapshot: snapshot, avoidsSpoilers: preferences.avoidsSpoilers)
        let history = knowledgeFocus == nil ? ReadingChatHistory.automaticHistory(in: FreshReadingAnswerInput(project: project,
            preferences: preferences, snapshot: base, chatContext: historyContext), knowledgeChatMaterial: knowledgeChatMaterial) : []
        try Task.checkCancellation()
        return Self(project: project, context: context, scope: scope, preferences: preferences,
                    snapshot: snapshot, baseSnapshot: base, chatContext: chatContext, history: history, referencedAnswers: references,
                    answerFocus: answerFocus, knowledgeFocus: knowledgeFocus, knowledgeChatMaterial: knowledgeChatMaterial, explicitNoteSelection: documentIDs != nil)
    }
}
