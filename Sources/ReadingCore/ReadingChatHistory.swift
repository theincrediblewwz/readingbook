import Foundation

/// Frozen source scope for a user question and its answer. Older messages keep
/// nil metadata and remain readable in history; no legacy context is guessed.
public struct ReadingChatContext: Codable, Hashable, Sendable {
    public let scope: ReadingQueryScope
    public let sourceHash: String
    public let scopeFingerprint: String
    public let unitIDs: [String]
    public let documentIDs: [String]
    public let avoidsSpoilers: Bool

    private enum CodingKeys: String, CodingKey { case scope, rangePolicy, sourceHash, scopeFingerprint, unitIDs, documentIDs, avoidsSpoilers }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let saved = try values.decode(ReadingQueryScope.self, forKey: .scope)
        let policy = try values.decodeIfPresent(String.self, forKey: .rangePolicy)
        scope = saved == .book && policy == "throughCurrentPage" ? .readSoFar
            : saved == .selection && policy == "explicitSourceRange" ? .range : saved
        sourceHash = try values.decode(String.self, forKey: .sourceHash)
        scopeFingerprint = try values.decode(String.self, forKey: .scopeFingerprint)
        unitIDs = try values.decode([String].self, forKey: .unitIDs)
        documentIDs = try values.decode([String].self, forKey: .documentIDs)
        avoidsSpoilers = try values.decode(Bool.self, forKey: .avoidsSpoilers)
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        // Older installed versions can still open the library after rollback.
        // The exact frozen unit IDs/hashes remain the authority, never this
        // label. New clients recover the finer policy from an additive field.
        try values.encode(scope == .readSoFar ? ReadingQueryScope.book : scope == .range ? .selection : scope, forKey: .scope)
        if scope == .readSoFar { try values.encode("throughCurrentPage", forKey: .rangePolicy) }
        if scope == .range { try values.encode("explicitSourceRange", forKey: .rangePolicy) }
        try values.encode(sourceHash, forKey: .sourceHash)
        try values.encode(scopeFingerprint, forKey: .scopeFingerprint)
        try values.encode(unitIDs, forKey: .unitIDs)
        try values.encode(documentIDs, forKey: .documentIDs)
        try values.encode(avoidsSpoilers, forKey: .avoidsSpoilers)
    }

    public init(snapshot: ReadingQuerySnapshot, avoidsSpoilers: Bool) throws {
        scope = snapshot.scope; sourceHash = snapshot.sourceHash
        unitIDs = snapshot.unitIDs; documentIDs = snapshot.documentIDs
        self.avoidsSpoilers = avoidsSpoilers
        // Only source/slice identity and explicit document membership enter this
        // fingerprint. A new question/request never invalidates its own history.
        scopeFingerprint = try Self.fingerprint(scope: snapshot.scope, sourceHash: snapshot.sourceHash,
            sources: snapshot.sources.map { ($0.unitID, $0.textHash) }, documents: snapshot.documents,
            ranges: [.selection, .chapter, .range].contains(snapshot.scope) ? snapshot.sources.compactMap(\.sourceRange) : nil)
    }

    fileprivate static func fingerprint(scope: ReadingQueryScope, sourceHash: String,
                                        sources: [(String, String)], documents: [DocumentRecord], ranges: [ReadingSourceRange]? = nil) throws -> String {
        var value: [String: Any] = ["scope": (scope == .readSoFar ? ReadingQueryScope.book : scope).rawValue, "sourceHash": sourceHash,
            "sources": sources.map { ["id": $0.0, "hash": $0.1] },
            "documents": documents.map { ["id": $0.id, "updatedAt": $0.updatedAt.timeIntervalSince1970] as [String: Any] }]
        if let ranges { value["sourceRanges"] = ranges.map { ["id": $0.unitID, "start": $0.startUTF16, "end": $0.endUTF16] as [String: Any] } }
        return try BookImporter.sha256(JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]))
    }
}

public enum ReadingChatHistory {
    /// A cheap request-local hash. Equality still compares every frozen field,
    /// including the full ID lists; equal fingerprints alone grant no access.
    private struct ContextKey: Hashable {
        let context: ReadingChatContext
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.context == rhs.context }
        func hash(into hasher: inout Hasher) {
            hasher.combine(context.scope); hasher.combine(context.sourceHash)
            hasher.combine(context.scopeFingerprint); hasher.combine(context.avoidsSpoilers)
            hasher.combine(context.unitIDs.count); hasher.combine(context.documentIDs.count)
        }
    }
    public static func automaticHistory(in project: BookProject, preferences: ReadingAnswerPreferences,
                                        snapshot: ReadingQuerySnapshot, knowledgeChatMaterial: KnowledgeChatMaterial? = nil) -> [ChatMessage] {
        let matching = matchingMessages(in: project, preferences: preferences)
        guard !matching.isEmpty else { return [] }
        guard let current = try? ReadingChatContext(snapshot: snapshot, avoidsSpoilers: preferences.avoidsSpoilers) else { return [] }
        return automaticHistory(in: project, preferences: preferences, matching: matching, current: current,
            snapshot: snapshot, freshBookContext: nil, knowledgeChatMaterial: knowledgeChatMaterial)
    }

    static func automaticHistory(in input: FreshReadingAnswerInput, knowledgeChatMaterial: KnowledgeChatMaterial? = nil) -> [ChatMessage] {
        let matching = matchingMessages(in: input.project, preferences: input.preferences)
        guard !matching.isEmpty else { return [] }
        return automaticHistory(in: input.project, preferences: input.preferences, matching: matching,
            current: input.chatContext, snapshot: input.snapshot, freshBookContext: input.snapshot.scope == .book ? input.chatContext : nil,
            knowledgeChatMaterial: knowledgeChatMaterial)
    }

    private static func matchingMessages(in project: BookProject, preferences: ReadingAnswerPreferences) -> [ChatMessage] {
        let archived = Set(project.readerCollections?.archivedChatIDs ?? [])
        return project.chats.filter {
            !archived.contains($0.id) && ($0.conversationMode ?? .functional) == preferences.interaction && ($0.answerStyle ?? .research) == preferences.style
        }
    }

    private static func automaticHistory(in project: BookProject, preferences: ReadingAnswerPreferences,
                                         matching: [ChatMessage], current: ReadingChatContext,
                                         snapshot: ReadingQuerySnapshot, freshBookContext: ReadingChatContext?, knowledgeChatMaterial: KnowledgeChatMaterial?) -> [ChatMessage] {
        let orders = Dictionary(project.units.map { ($0.id, $0.order) }, uniquingKeysWith: { first, _ in first })
        let cursor = current.unitIDs.compactMap { orders[$0] }.max()
        let documents = Set(current.documentIDs)
        let unitsByID = Dictionary(grouping: project.units, by: \.id)
        let documentsByID = Dictionary(project.activeDocuments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var sourceHashes: [String: String] = [:], currentVersions: [ReadingChatContext: Bool] = [:]
        func sameVersion(_ context: ReadingChatContext) -> Bool {
            if let saved = currentVersions[context] { return saved }
            if let fresh = freshBookContext, context.scope == .book,
               context.scopeFingerprint == fresh.scopeFingerprint,
               sameLiteralIDs(context.unitIDs, fresh.unitIDs), sameLiteralIDs(context.documentIDs, fresh.documentIDs) {
                // Fresh .book sources contain each whole canonical unit. Their
                // hashes and note versions were just computed from this exact
                // immutable project. A slice or different historical range
                // still needs the original reconstruction below.
                currentVersions[context] = true; return true
            }
            // A historic slice cannot be reconstructed from unit IDs alone.
            // Exact same-slice context is checked separately below.
            guard context.scope != .selection, context.scope != .range else { currentVersions[context] = false; return false }
            var sources: [(String, String)] = []
            for id in context.unitIDs {
                guard !Task.isCancelled, let matches = unitsByID[id], matches.count == 1, let unit = matches.first else { return false }
                let hash: String
                if let saved = sourceHashes[id] { hash = saved }
                else {
                    guard let value = try? BookImporter.sha256(Data(unit.text.utf8)) else { return false }
                    sourceHashes[id] = value; hash = value
                }
                sources.append((id, hash))
            }
            let notes = context.documentIDs.compactMap { documentsByID[$0] }
            let valid = notes.count == context.documentIDs.count &&
                (try? ReadingChatContext.fingerprint(scope: context.scope, sourceHash: project.sourceHash,
                    sources: sources, documents: notes)) == context.scopeFingerprint
            currentVersions[context] = valid; return valid
        }
        var admissions: [ContextKey: Bool] = [:]
        var currentSourcesValid: Bool?
        func sameScopeWithAddedNotes(_ context: ReadingChatContext) -> Bool {
            guard context.scope == current.scope,
                  sameLiteralIDs(context.unitIDs, current.unitIDs),
                  context.documentIDs.count < current.documentIDs.count else { return false }
            // Reconstruct the *old* fingerprint from this exact current slice
            // and the old explicitly shared note set. Adding a note must not
            // erase the conversation, but removing/changing one cannot grant it.
            if currentSourcesValid == nil { currentSourcesValid = (try? snapshot.sourceRanges(in: project)) != nil }
            guard currentSourcesValid == true else { return false }
            let notes = context.documentIDs.compactMap { documentsByID[$0] }
            guard notes.count == context.documentIDs.count else { return false }
            let fingerprint = try? ReadingChatContext.fingerprint(scope: context.scope, sourceHash: project.sourceHash,
                sources: snapshot.sources.map { ($0.unitID, $0.textHash) }, documents: notes,
                ranges: [.selection, .chapter, .range].contains(context.scope) ? snapshot.sources.compactMap(\.sourceRange) : nil)
            return fingerprint == context.scopeFingerprint
        }
        func validate(_ context: ReadingChatContext) -> Bool {
            guard (!preferences.avoidsSpoilers || context.avoidsSpoilers), context.sourceHash == project.sourceHash,
                  context.scopeFingerprint.count == 64, context.unitIDs.count <= BookImporter.maximumUnits,
                  Set(context.unitIDs).count == context.unitIDs.count, context.documentIDs.count <= 1024,
                  Set(context.documentIDs).count == context.documentIDs.count,
                  Set(context.documentIDs).isSubset(of: documents) else { return false }
            if current.scope == .selection || current.scope == .chapter || current.scope == .range || current.scope == .notes {
                return context.scopeFingerprint == current.scopeFingerprint || sameScopeWithAddedNotes(context)
            }
            guard sameVersion(context) else { return false }
            guard !context.unitIDs.isEmpty else { return false }
            if !preferences.avoidsSpoilers { return context.unitIDs.allSatisfy { orders[$0] != nil } }
            guard let cursor else { return false }
            return context.unitIDs.allSatisfy { orders[$0].map { $0 <= cursor } == true }
        }
        func admitted(_ message: ChatMessage) -> Bool {
            // Removing or replacing an attachment also withdraws the earlier turn derived from it.
            if let prior = message.knowledgeChatMaterial, prior != knowledgeChatMaterial { return false }
            guard let context = message.readingContext else { return false }
            let key = ContextKey(context: context)
            if let value = admissions[key] { return value }
            let value = validate(context)
            admissions[key] = value
            return value
        }
        // Keep question/answer groups together; a safe-looking answer cannot
        // smuggle in an unscoped user question (or the other way around).
        var output: [ChatMessage] = [], group: [ChatMessage] = []
        func appendGroup() {
            if !group.isEmpty && group.allSatisfy(admitted) { output.append(contentsOf: group) }
        }
        for message in matching {
            if message.role == "user", !group.isEmpty { appendGroup(); group = [] }
            group.append(message)
        }
        appendGroup()
        return output
    }

    private static func sameLiteralIDs(_ lhs: [String], _ rhs: [String]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
    }
}
