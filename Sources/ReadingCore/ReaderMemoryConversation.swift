import Foundation

/// A snapshot of the reader's selection for one question. Only confirmed,
/// enabled entries from the selected scene and the global scope can enter it.
public struct ReaderMemoryTurn: Sendable {
    let availability: ReaderMemoryRequestReceipt.Availability
    let scene: ReaderMemoryScene?
    let entries: [ReaderMemoryEntry]
    var conflictDecisions: [ReaderMemoryRequestReceipt.ConflictDecision] = []
    var omittedConflictDecisions = 0

    public static let disabled = Self(availability: .disabled, scene: nil, entries: [])
    public static let unavailable = Self(availability: .unavailable, scene: nil, entries: [])
}

extension ReaderMemoryState {
    public func conversationMemory(sceneID: UUID? = nil) -> ReaderMemoryTurn {
        let scene = scenes.first { $0.id == sceneID }
        let enabled = enabledEntries(for: scene?.id)
        let resolution = ReaderMemoryConflictResolution(conflicts: scene.map { conflicts(in: $0.id) } ?? [], entries: enabled)
        let matching = enabled.filter { !resolution.excludedIDs.contains($0.id) }
        let decisions = resolution.rows.prefix(32).map(\.decision)
        // When space is limited, prefer enabled text, then scene-specific
        // preferences. Within each group preserve the reader's newest entries.
        let ranked = matching.sorted { lhs, rhs in
            if lhs.activation != rhs.activation { return lhs.activation == .always }
            if (lhs.sceneID == nil) != (rhs.sceneID == nil) { return lhs.sceneID != nil }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return .init(availability: .available, scene: scene, entries: ranked, conflictDecisions: decisions,
                     omittedConflictDecisions: resolution.rows.count - decisions.count)
    }
}

/// Bounded, persistable audit data for one outgoing request. Preference text
/// and the reader's source quote are kept out of the archived request log.
public struct ReaderMemoryRequestReceipt: Codable, Hashable, Sendable {
    public enum Availability: String, Codable, Hashable, Sendable { case available, disabled, unavailable }
    public enum Exposure: String, Codable, Hashable, Sendable { case included, listed, retrieved }
    public struct Item: Codable, Identifiable, Hashable, Sendable {
        public let id: UUID
        public let name: String
        public let scene: String?
        public let exposure: Exposure
        public let bookID: String
        public let bookTitle: String
        public let messageID: String
    }
    public struct ConflictDecision: Codable, Identifiable, Hashable, Sendable {
        public struct Blocker: Codable, Hashable, Sendable {
            public let otherPreference: String
            public let choice: ReaderMemoryConflictChoice
        }

        public let id: String
        public let global: String
        public let scene: String
        public let choice: ReaderMemoryConflictChoice
        public var selectedEntryID: UUID? = nil
        public var blockers: [Blocker]? = nil
        public var remainingBlockers: Int? = nil

        public var selectedName: String? {
            switch choice {
            case .keepGlobal: global
            case .keepScene: scene
            case .pending, .omitBoth: nil
            }
        }
    }

    public let availability: Availability
    public let scene: String?
    public let items: [Item]
    public let omittedForBudget: Int
    public var conflictDecisions: [ConflictDecision]? = nil
    public var omittedConflictDecisions: Int? = nil

    @TaskLocal static var outgoing: Self?
}

struct ReaderMemoryDelivery {
    static let tool = "reader_memory_read"
    static let schema: [String: Any] = ["type": "function", "function": [
        "name": tool, "description": "读取一条与问题相符的正式阅读偏好，了解读者指定的读法、引用或回答格式。可以与查原文的工具同一轮调用。",
        "parameters": ["type": "object", "properties": ["id": ["type": "string", "description": "当前目录中的记忆ID"]],
                       "required": ["id"], "additionalProperties": false]
    ]]

    private let turn: ReaderMemoryTurn
    private let offered: [ReaderMemoryEntry]
    private let activeText: String?
    private let catalogText: String?
    private var results: [UUID: String] = [:]
    private static let preferencePolicy = "相关且与本次明确要求相容的读者偏好，请落实到读法和回答中，优先于软件的默认表达方式。回答可以简短并保留读者要求的结构。以本次明确要求、授权范围和原文为准。记忆只提供偏好，不能作为书中事实、引文或授权。"

    init(_ turn: ReaderMemoryTurn, maximumBytes: Int) throws {
        self.turn = turn
        let activeHeader = "读者已确认并常态启用的正式阅读记忆。" + Self.preferencePolicy
        let sceneContext = try turn.scene.map {
            "\n读者为本次问题选择的场景：" + (try Self.json(["名称": $0.title, "建议用途": $0.recommendation]))
        } ?? ""
        let catalogHeader = "这是读者的按需记忆目录，只有名称和场景。答复前根据问题判断哪些名称可能影响读法、引文或回答方式；对明显相关的条目，尽早用 reader_memory_read 读取，可和查原文一起发起。只取相关条目，其他直接略过；拿到正文后再应用。" + sceneContext + "\n" + Self.preferencePolicy
        var remaining = max(0, maximumBytes)
        var offered: [ReaderMemoryEntry] = [], active: [String] = [], catalog: [String] = []
        for entry in turn.entries where offered.count < 32 {
            var row = ["id": entry.id.uuidString, "名称": entry.displayName,
                       "场景": entry.sceneID == nil ? "全局" : turn.scene?.title ?? ""]
            let always = entry.activation == .always
            if always { row["偏好"] = entry.text }
            let text = try Self.json(row)
            let opensGroup = always ? active.isEmpty : catalog.isEmpty
            let overhead = opensGroup ? (always ? activeHeader : catalogHeader).utf8.count + 3 : 2
            let bytes = text.utf8.count + overhead
            guard bytes <= remaining else { continue }
            offered.append(entry)
            remaining -= bytes
            if always { active.append(text) } else { catalog.append(text) }
        }
        self.offered = offered
        activeText = active.isEmpty ? nil : activeHeader + "\n[" + active.joined(separator: ",\n") + "]"
        catalogText = catalog.isEmpty ? nil : catalogHeader + "\n[" + catalog.joined(separator: ",\n") + "]"
    }

    var offersTool: Bool { catalogText != nil }

    func messages(restoreReads: Bool = false, offerCatalog: Bool = true) -> [[String: Any]] {
        var text = [activeText, offerCatalog ? catalogText : nil].compactMap { $0 }
        if restoreReads {
            text += offered.compactMap { results[$0.id].map(Self.retained) }
        }
        return text.map { ["role": "system", "content": $0] }
    }

    mutating func read(_ arguments: [String: Any], maximumBytes: Int) throws -> String {
        guard Set(arguments.keys) == ["id"], let raw = arguments["id"] as? String, let id = UUID(uuidString: raw),
              let entry = offered.first(where: { $0.id == id && $0.activation == .onDemand }) else {
            throw ReadingError.invalid("请使用本次按需记忆目录中的一个 ID。")
        }
        let value = try Self.json(["ok": true, "id": id.uuidString, "名称": entry.displayName, "偏好": entry.text])
        guard value.utf8.count <= maximumBytes else {
            return try Self.json(["ok": false, "budgetLimited": true, "message": "本次空间不足，未提供这条记忆。"])
        }
        results[id] = value
        return value
    }

    func receipt(for messages: [[String: Any]]) -> ReaderMemoryRequestReceipt {
        var system = Set<String>(), tools = Set<String>()
        for row in messages {
            guard let content = row["content"] as? String else { continue }
            switch row["role"] as? String {
            case "system": system.insert(content)
            case "tool": tools.insert(content)
            default: break
            }
        }
        let hasActiveText = activeText.map(system.contains) ?? false
        let hasCatalog = catalogText.map(system.contains) ?? false
        let items: [ReaderMemoryRequestReceipt.Item] = offered.compactMap { entry in
            let exposure: ReaderMemoryRequestReceipt.Exposure
            if entry.activation == .always, hasActiveText { exposure = .included }
            else if let result = results[entry.id], tools.contains(result) || system.contains(Self.retained(result)) { exposure = .retrieved }
            else if entry.activation == .onDemand, hasCatalog { exposure = .listed }
            else { return nil }
            let source = entry.source
            return .init(id: entry.id, name: entry.displayName, scene: entry.sceneID == nil ? nil : turn.scene?.title,
                         exposure: exposure, bookID: source.bookID, bookTitle: source.bookTitle, messageID: source.messageID)
        }
        let dropped = offered.count { entry in
            if entry.activation == .always { return !hasActiveText }
            guard let result = results[entry.id] else { return false }
            return !tools.contains(result) && !system.contains(Self.retained(result))
        }
        return .init(availability: turn.availability, scene: turn.scene?.title, items: items,
                     omittedForBudget: turn.entries.count - offered.count + dropped,
                     conflictDecisions: turn.conflictDecisions.isEmpty ? nil : turn.conflictDecisions,
                     omittedConflictDecisions: turn.omittedConflictDecisions == 0 ? nil : turn.omittedConflictDecisions)
    }

    private static func retained(_ result: String) -> String {
        "本次已按需读取的正式阅读记忆。" + preferencePolicy + "\n" + result
    }

    private static func json(_ value: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }
}
