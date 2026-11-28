import Foundation

/// A transaction-local collision check, not a second knowledge store. Equivalent
/// spellings require the caller to reuse or disambiguate an ID; they never merge
/// facts automatically. Keep accents, punctuation and complete names intact.
struct KnowledgeIdentityIndex {
    private struct Key: Hashable { let typeID: String; let name: String }
    struct DraftName {
        let typeID: String
        let objectID: String
        let text: String
        let path: String
    }
    private var names: [Key: Set<String>] = [:]
    private var canonicalizer = LibrarySearchCanonicalizer()

    init(_ entities: [KnowledgeEntity]) throws {
        for entity in entities { try insert(entity) }
    }
    mutating func insert(_ entity: KnowledgeEntity) throws {
        for name in [entity.name] + entity.aliases {
            let value = try Self.fold(name, using: &canonicalizer)
            guard !value.isEmpty else { continue }
            names[Key(typeID: entity.typeID, name: value), default: []].insert(entity.id)
        }
    }
    mutating func conflictingID(for entity: KnowledgeEntity) throws -> String? {
        var collisions = Set<String>()
        for name in [entity.name] + entity.aliases {
            let value = try Self.fold(name, using: &canonicalizer)
            if let ids = names[Key(typeID: entity.typeID, name: value)] { collisions.formUnion(ids) }
        }
        collisions.remove(entity.id)
        return collisions.min()
    }
    static func conflict(in entities: [KnowledgeEntity], checking newIDs: Set<String>) throws -> String? {
        guard !newIDs.isEmpty else { return nil }
        var index = try Self(entities)
        for entity in entities where newIDs.contains(entity.id) {
            if let id = try index.conflictingID(for: entity) { return id }
        }
        return nil
    }
    static func conflictMessage(_ id: String) -> String {
        "同类型中已有名称或别名写法相同的对象（ID：\(id)，含繁简与全半角写法）。请核对并复用该稳定 ID；同名的不同对象请先用可区分的名称和别名消歧，已有资料保留。"
    }

    private static func fold(_ name: String, using canonicalizer: inout LibrarySearchCanonicalizer) throws -> String {
        try canonicalizer.fold(name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Within the current proposal, identify the conflicting input fields
    /// before the write host allocates IDs that do not exist on a rejection.
    static func draftConflicts(_ names: [DraftName]) throws -> [[String: Any]] {
        var canonicalizer = LibrarySearchCanonicalizer(), first: [Key: DraftName] = [:]
        var issues: [[String: Any]] = []
        for name in names {
            let folded = try fold(name.text, using: &canonicalizer)
            guard !folded.isEmpty else { continue }
            let key = Key(typeID: name.typeID, name: folded)
            if let other = first[key] {
                guard other.objectID != name.objectID else { continue }
                issues.append(["path": name.path, "pathBase": "tool_arguments", "conflictingPath": other.path,
                    "value": String(name.text.prefix(120)), "conflictingValue": String(other.text.prefix(120)),
                    "reason": "本批两个新对象使用了同一名称或别名，还没有可查询的保存ID。若是不同对象，请用各自可区分的全名；共用称呼可留在说明或原文。请修正这两处字段，保留其余资料和引文。"])
                if issues.count == 12 { break }
            } else { first[key] = name }
        }
        return issues
    }
}
