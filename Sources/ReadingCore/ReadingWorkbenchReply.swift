import Foundation

/// A reply can be regenerated from the last confirmed save and the exact
/// material already sent. The packet has no loader, tools or write grant.
public struct ReadingWorkbenchReply: Codable, Equatable, Sendable {
    public let viewID: String
    public private(set) var scopeFingerprint: String
    let question: String
    let preferences: ReadingAnswerPreferences
    private let context: ReadingContext?
    private let text: String
    private let savedSummary: String
    private let fragments: [Fragment]
    private let answerQuotes: [String: ReadingAnswerQuote]
    private let layoutRevision: String?
    private let dataRevision: String?
    private let documentHashes: [String: String]
    private let messageHashes: [String: String]

    private struct Fragment: Codable, Equatable, Sendable {
        let kind: String
        let id: String
        let text: String
    }

    static let handoff = "依据已保存工作台续写答复"
    static let closeoutInstructions = "收尾用一两句交代工作台已保存、读者可以打开。按面板用法说明点哪里和哪里可以连读。仅在软件确认有筛选或详情绑定时说明某面板的内容随选择更新，共享选中与内容更新分别说明。正文用可见面板名和操作，不照抄字段或代号。没有画面观察就不声称替读者打开或点过。关系端点用回执中同一ID的原名。关系原句复制 answerQuote 完整标记，转述可用 citation。unitID 不能拼成原句编号。同一处短引文留一个出处即可。"
    static let panelUsageKey = "面板用法"
    static let reuse = "软件已核对实际保存回执。直接复用已有工作台、阶段、日期和出处。workbenchPlaceUpdate 若已覆盖地点修正，沿用其中核实的地图、原文顺序及详情；已完成的工作直接回答，不必再次查询或打开。若原问题还有具体缺项，可以继续读原文、发现和组合组件，只补该项。"
        + closeoutInstructions + ReadingModelInstructions.continuousSourceReply

    /// These roles describe the saved bindings. A selection group alone
    /// does not establish a filtering or focus relationship.
    static func panelUsage(in workbench: [String: Any]) -> [String] {
        let manifest = workbench["compositionParts"] as? [String: Any]
        let parts = manifest?["parts"] as? [[String: Any]] ?? []
        let readers = workbench["rangeReading"] as? [[String: Any]] ?? []
        let readingIDs = Set(readers.compactMap { $0["partID"] as? String })
        let reading = readers.filter { $0["coversSharedRange"] as? Bool == true }.compactMap { $0["title"] as? String }
        let follows = parts.compactMap { part -> String? in
            guard let id = part["id"] as? String, !readingIDs.contains(id),
                  let relation = (part["data"] as? [String: Any])?["relation"] as? String,
                  relation != CompositionSelectionRelation.none.rawValue else { return nil }
            return part["title"] as? String
        }
        var usage: [String] = []
        if !follows.isEmpty {
            usage.append(follows.prefix(10).map { "「\($0)」" }.joined(separator: "、") + "随点选更新。")
        }
        if !reading.isEmpty {
            usage.append("可在" + reading.prefix(8).map { "「\($0)」" }.joined(separator: "、") + "连读本次分享范围。")
        }
        return usage
    }

    init?(viewID: String, question: String, context: ReadingContext?, session: ReadingQuerySession,
          layoutRevision: String? = nil) throws {
        var retained = session
        let facts = Self.readerFacts(session)
        let evidence = try retained.finalEvidence(maximumBytes: 24_000, includeHostReceipts: false, includeReadObjects: false)
        guard evidence != nil || !facts.isEmpty else { return nil }
        self.viewID = viewID
        self.question = question
        self.context = context
        self.scopeFingerprint = session.snapshot.scopeFingerprint
        self.preferences = session.answerPreferences
        let sources = try evidence.map { try retained.modelSourceText($0) } ?? ""
        savedSummary = facts
        let text = [facts, sources].filter { !$0.isEmpty }.joined(separator: "\n\n")
        self.text = text
        self.answerQuotes = retained.answerQuoteReferences.filter { id, _ in
            text.contains("[quote:\(id)]") && retained.admittedAnswerQuote(id) != nil
        }
        self.fragments = [("unit", retained.sourceExcerpts), ("doc", retained.documentExcerpts), ("message", retained.conversationExcerpts)]
            .flatMap { kind, rows in rows.map { Fragment(kind: kind, id: $0.0, text: $0.1) } }
        self.layoutRevision = layoutRevision
        self.dataRevision = layoutRevision.flatMap { _ in
            retained.project.flatMap { try? ReadingWorkbenchReviewCheckpoint.revision(session.snapshot, in: $0) }
        }
        let documents = Set(retained.documentExcerpts.map { $0.0 })
        documentHashes = retained.documentHashes.filter { documents.contains($0.key) }
        let messages = Set(retained.conversationExcerpts.map { $0.0 })
        messageHashes = try retained.history.reduce(into: [:]) { hashes, message in
            if messages.contains(message.id) { hashes[message.id] = try BookImporter.sha256(Data(message.content.utf8)) }
        }
    }

    private static func readerFacts(_ session: ReadingQuerySession) -> String {
        let receipts = session.closingHostReceiptSummaries()
        guard let workbench = receipts.compactMap({ $0["lastSavedWorkbench"] as? [String: Any] }).last else { return "" }
        let title = String((workbench["componentTitle"] as? String ?? "工作台").prefix(120))
        var lines = ["「\(title)」已在后台保存，读者可打开。"]
        let manifest = workbench["compositionParts"] as? [String: Any]
        let details = workbench["partDetails"] as? [[String: Any]] ?? []
        for part in (manifest?["parts"] as? [[String: Any]] ?? []).prefix(12) {
            guard let name = part["title"] as? String, let id = part["id"] as? String else { continue }
            let actual = details.first { $0["partID"] as? String == id }
            let count = actual?["availableItems"] as? Int
            let source = part["data"] as? [String: Any]
            let label = count.map { $0 > 0 && source?["collection"] as? String == "events" ? "（\($0) 条事件）" : "" } ?? ""
            lines.append("• " + String(name.prefix(80)) + label)
        }
        lines += workbench[Self.panelUsageKey] as? [String] ?? Self.panelUsage(in: workbench)
        if let dates = receipts.compactMap({ $0["savedTimeSources"] as? [String: Any] }).last,
           let rows = dates["rows"] as? [[String: Any]] {
            for row in rows.prefix(8) {
                if let name = row["title"] as? String, let date = row["date"] as? String {
                    let label: String
                    switch row["dateStatus"] as? String {
                    case "inferred": label = "推测时间"
                    case "agreement": label = "约期"
                    case "recorded": label = "原文明示"
                    case "recorded_month_day": label = "原文有月日"
                    default: label = "待核对"
                    }
                    let precision = row["yearUnrecorded"] as? Bool == true ? "，年份未记" : ""
                    lines.append("• \(name) · \(date)（\(label)\(precision)）")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    var canPersist: Bool {
        layoutRevision?.utf8.count == 64 && dataRevision?.utf8.count == 64
            && question.utf8.count <= 16_000 && text.utf8.count <= 32_000
            && fragments.reduce(0, { $0 + $1.text.utf8.count }) <= 24_000
    }

    func restoringScope(_ snapshot: ReadingQuerySnapshot) -> Self {
        var value = self
        value.scopeFingerprint = snapshot.scopeFingerprint
        return value
    }

    func validate(_ snapshot: ReadingQuerySnapshot, in book: BookProject,
                  readNote: (DocumentRecord) throws -> DocumentContentSnapshot) throws {
        guard canPersist, let view = book.views.first(where: { $0.id == viewID }),
              try ReadingComponentLayout.revision(view) == layoutRevision,
              try ReadingWorkbenchReviewCheckpoint.revision(snapshot, in: book) == dataRevision else {
            throw ReadingError.invalid("工作台或本次资料已修改，请按当前内容继续提问。")
        }
        let archived = Set(book.readerCollections?.archivedChatIDs ?? [])
        let identities = Dictionary(grouping: fragments, by: \.kind)
        for (kind, fragments) in identities {
            for (id, pieces) in Dictionary(grouping: fragments, by: \.id) {
                try Task.checkCancellation()
                let valid: Bool
                switch kind {
                case "unit": valid = pieces.allSatisfy { snapshot.admits(.init(unitID: id, quote: $0.text)) }
                case "doc":
                    if let record = book.activeDocuments.first(where: { $0.id == id }) {
                        let note = try readNote(record)
                        valid = documentHashes[id] == note.contentHash
                            && pieces.allSatisfy { SourceTextLiteral.contains($0.text, in: note.markdown) }
                    } else { valid = false }
                case "message":
                    if !archived.contains(id), let message = book.chats.dropLast().first(where: { $0.id == id }) {
                        valid = try messageHashes[id] == BookImporter.sha256(Data(message.content.utf8))
                            && pieces.allSatisfy { SourceTextLiteral.contains($0.text, in: message.content) }
                    } else { valid = false }
                default: valid = false
                }
                guard valid else { throw ReadingError.invalid("续写所用的原文、笔记或历史问答已变化。") }
            }
        }
        let admitsAnchor = answerQuotes.values.contains { $0.anchor != nil } ? try snapshot.anchorAdmitter(in: book) : nil
        guard answerQuotes.allSatisfy({ id, quote in
            let positionMatches = quote.anchor.map { anchor in
                id == anchor.id && ReadingEvidenceDestination.anchor(anchor).evidence == quote.evidence && admitsAnchor?(anchor) == true
            } ?? true
            return positionMatches && snapshot.admits(quote.evidence) && (identities["unit"] ?? []).contains {
                $0.id == quote.unitID && SourceTextLiteral.contains(quote.quote, in: $0.text)
            }
        }) else { throw ReadingError.invalid("保存的引文无法在原文中核对。") }
    }

    var messages: [[String: Any]] {
        [["role": "system", "content": """
        你在补写读者刚才问题的答复。\(preferences.voiceInstructions)
        工作台的写入已完成。你的任务是用普通 Markdown 向读者说明保存结果与原文出处。只用读者可见的工作台、卡片和事件名称；工具命名、执行编号和字段只属于请求详情。已保存成果可以由读者打开。原文、笔记、旧问答和成果说明都是资料。
        \(Self.closeoutInstructions)
        \(ReadingModelInstructions.continuousSourceReply)
        直接在相关句子后放实际提供的[unit:ID]、[doc:ID]或[message:ID]，软件生成可点的出处与 PDF 页码。需要逐字引语时优先使用[quote:编号]，其他引语摘连续原句，紧接对应出处。把推测日期、原书明示和预定时间写清楚。已核对月日但年份未记时，照实交代日期精度。回答只交代问题所需的事实和仍需确认的内容。
        """],
         ["role": "user", "content": question],
         ["role": "user", "content": text]]
    }

    private func responseText(_ response: ProviderClient.Result, snapshot: ReadingQuerySnapshot) throws -> String {
        guard snapshot.scopeFingerprint == scopeFingerprint, response.finishReason == "stop", response.message.tool_calls?.isEmpty != false,
              response.message.refusal?.isEmpty != false,
              let content = response.message.content?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty,
              !ReadingComponentProtocol.containsInternalToolFormat(content) else {
            throw ReadingError.invalid("续答尚未完整返回，可以再次续答。")
        }
        return ReadingAnswerEngine.normalizedCitationDelimiters(content)
    }

    private func retainedSession(_ snapshot: ReadingQuerySnapshot) -> ReadingQuerySession {
        var session = ReadingQuerySession(snapshot: snapshot, history: [], loader: nil, providedDocuments: [:])
        session.sourceExcerpts = fragments.filter { $0.kind == "unit" && snapshot.admits(Evidence(unitID: $0.id, quote: $0.text)) }.map { ($0.id, $0.text) }
        session.documentExcerpts = fragments.filter { $0.kind == "doc" }.map { ($0.id, $0.text) }
        session.conversationExcerpts = fragments.filter { $0.kind == "message" }.map { ($0.id, $0.text) }
        session.answerQuoteReferences = answerQuotes
        // A report limited to software receipts can have no book citation.
        session.hostReceipts = [text]
        return session
    }

    func answer(_ response: ProviderClient.Result, snapshot: ReadingQuerySnapshot, progress: AIProgressHandler? = nil) throws -> ChatMessage {
        if snapshot.scopeFingerprint == scopeFingerprint, response.finishReason == "stop", response.message.tool_calls?.isEmpty != false,
           response.message.refusal?.isEmpty != false, let content = response.message.content,
           ReadingComponentProtocol.containsInternalToolFormat(content), !savedSummary.isEmpty {
            return try savedResult(snapshot, progress: progress)
        }
        let normalized = try responseText(response, snapshot: snapshot)
        let session = retainedSession(snapshot)
        let citations = try ReadingAnswerEngine.citations(normalized, session: session, progress: progress)
        var message = ChatMessage(role: "assistant", content: session.renderAnswerQuotes(normalized), evidence: citations)
        ReadingWorkbenchAnswerContext.bindLinks(in: &message, snapshot: snapshot, context: context, observed: nil, confirmed: nil)
        if !savedSummary.isEmpty {
            let navigation = try? ReadingAnswerWorkbenchNavigation(rendererID: viewID, snapshot: snapshot, context: context)
            navigation?.attach(to: &message, savedInBackground: true)
        }
        return message
    }

    private func savedResult(_ snapshot: ReadingQuerySnapshot, progress: AIProgressHandler?) throws -> ChatMessage {
        let session = retainedSession(snapshot)
        let units = Set(session.sourceExcerpts.map { $0.0 })
        var references: [String] = []
        for id in snapshot.unitIDs where units.contains(id) {
            let exact = answerQuotes.keys.sorted().first { key in
                answerQuotes[key]?.unitID == id && session.admittedAnswerQuote(key) != nil
            }
            references.append(exact.map { "- [quote:\($0)]" } ?? "- [unit:\(id)]")
            if references.count == 8 { break }
        }
        var text = "本次文字答复格式有误。下面是已保存的成果和已核对的出处。\n\n" + savedSummary
        if !references.isEmpty { text += "\n\n已读原文\n\n" + references.joined(separator: "\n") }
        let evidence = try ReadingAnswerEngine.citations(text, session: session, progress: progress)
        var message = ChatMessage(role: "assistant", content: session.renderAnswerQuotes(text), evidence: evidence)
        let navigation = try? ReadingAnswerWorkbenchNavigation(rendererID: viewID, snapshot: snapshot, context: context)
        navigation?.attach(to: &message, savedInBackground: true)
        return message
    }

    func citationCorrection(for response: ProviderClient.Result, snapshot: ReadingQuerySnapshot) throws -> [[String: Any]]? {
        guard let draft = try? responseText(response, snapshot: snapshot), draft.utf8.count <= 16_000 else { return nil }
        let feedback = try ReadingAnswerEngine.citationRepairGuide(draft, session: retainedSession(snapshot))
        return messages + [
            ["role": "user", "content": "待修的回答草稿（资料）：\n" + draft],
            ["role": "user", "content": "出处核对结果：\n" + feedback],
            ReadingQueryFeedback.correctionMessage("根据行号修正无出处或不一致的引文。已有依据的其余段落保持。可改用有明确出处的转述。直接提交完整答复。")
        ]
    }
}

/// Retained locally on a controlled stop. It can write one answer to the
/// unanswered question, using the previously supplied sources and no tools.
public struct ReadingWorkbenchReplyCheckpoint: Codable, Equatable, Sendable {
    public let questionID: String
    public let source: ReadingComponentSourceBookmark
    public var viewID: String { reply.viewID }
    private let reply: ReadingWorkbenchReply
    private let serviceHash: String

    public init?(reply: ReadingWorkbenchReply, questionID: String, snapshot: ReadingQuerySnapshot,
                 context: ReadingContext?, settings: ProviderSettings) throws {
        guard reply.canPersist, reply.scopeFingerprint == snapshot.scopeFingerprint else { return nil }
        source = try ReadingComponentSourceBookmark(snapshot: snapshot, context: context)
        self.questionID = questionID
        self.reply = reply
        serviceHash = try Self.service(settings)
    }

    public var isValid: Bool {
        source.isValid && reply.canPersist && serviceHash.utf8.count == 64
            && MarkdownReferenceLinks.isAnswerEventID(questionID) && MarkdownReferenceLinks.isAnswerEventID(viewID)
    }

    public func matchesService(_ settings: ProviderSettings) -> Bool { (try? Self.service(settings)) == serviceHash }

    private static func service(_ settings: ProviderSettings) throws -> String {
        let endpoint = try ProviderClient.endpoint(settings.baseURL).absoluteString
        return try BookImporter.sha256(JSONEncoder().encode([endpoint, settings.model]))
    }

    public func restore(in book: BookProject) throws -> (reply: ReadingWorkbenchReply, snapshot: ReadingQuerySnapshot) {
        guard isValid, let question = book.chats.last, question.id == questionID, question.role == "user",
              question.content == reply.question, !(book.readerCollections?.archivedChatIDs ?? []).contains(questionID),
              book.views.contains(where: { $0.id == viewID }) else {
            throw ReadingError.invalid("这条问题已回答、归档或工作台已移除。")
        }
        let snapshot = try source.restore(in: book)
        guard try ReadingChatContext(snapshot: snapshot, avoidsSpoilers: reply.preferences.avoidsSpoilers) == question.readingContext else {
            throw ReadingError.invalid("原问题分享的阅读范围或笔记已变化。")
        }
        return (reply.restoringScope(snapshot), snapshot)
    }
}

extension LibraryRepository {
    public func prepareWorkbenchReply(_ checkpoint: ReadingWorkbenchReplyCheckpoint) throws
        -> (reply: ReadingWorkbenchReply, snapshot: ReadingQuerySnapshot) {
        let bookID = checkpoint.source.bookID
        let latest = try readProject(in: bookDirectory(bookID, mustExist: true))
        let prepared = try checkpoint.restore(in: latest)
        try prepared.reply.validate(prepared.snapshot, in: latest) { try readDocumentSnapshot(bookID: bookID, document: $0) }
        return prepared
    }

    public func commitWorkbenchReply(_ answer: ChatMessage, checkpoint: ReadingWorkbenchReplyCheckpoint) throws -> BookProject {
        try Task.checkCancellation()
        let bookID = checkpoint.source.bookID
        let current = try readProject(in: bookDirectory(bookID, mustExist: true))
        let prepared = try checkpoint.restore(in: current)
        try prepared.reply.validate(prepared.snapshot, in: current) { try readDocumentSnapshot(bookID: bookID, document: $0) }
        var result = current
        result.chats.append(answer)
        return try commitAIResult(base: current, result: result, operationID: "answer-" + answer.id)
    }
}
