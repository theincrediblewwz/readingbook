import Foundation

/// Presentation references to canonical identities. Objects (including events)
/// and actions have separate namespaces; titles, dates and coordinates stay in
/// the shared knowledge collections.
public struct SpatialMarkerOverrides: Codable, Hashable, Sendable {
    public var objects: [String: String]
    public var actions: [String: String]
    public var isEmpty: Bool { objects.isEmpty && actions.isEmpty }
    public init(objects: [String: String] = [:], actions: [String: String] = [:]) {
        self.objects = objects; self.actions = actions
    }
    private enum CodingKeys: String, CodingKey, CaseIterable { case objects, actions }
    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: OverrideKey.self)
        guard Set(keys.allKeys.map(\.stringValue)).isSubset(of: Set(CodingKeys.allCases.map(\.rawValue))) else { throw ReadingError.invalid("markerOverrides仅支持objects和actions。") }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        objects = try c.decodeIfPresent([String: String].self, forKey: .objects) ?? [:]
        actions = try c.decodeIfPresent([String: String].self, forKey: .actions) ?? [:]
    }
    public func validate() throws {
        let selectable = Set(SpatialMarkerAssets.selectable.map(\.id))
        guard objects.count + actions.count <= 128, (objects.merging(actions) { a, _ in a }).allSatisfy({ id, value in
            !id.isEmpty && id == id.trimmingCharacters(in: .whitespacesAndNewlines) && id.utf8.count <= 128 && selectable.contains(value)
        }), actions.values.allSatisfy(selectable.contains) else {
            throw ReadingError.invalid("markerOverrides最多128项；objects键为对象/事件ID，actions键为关系ID，值为素材目录ID。")
        }
    }
    public func merging(_ patch: Self) -> Self {
        patch.isEmpty ? .init() : .init(objects: objects.merging(patch.objects) { _, new in new }, actions: actions.merging(patch.actions) { _, new in new })
    }
    /// Check only the proposed references, not old preferences outside a newly
    /// narrowed reading scope. An empty map clears preferences without a read.
    public func validateReferences(in scoped: BookProject) throws {
        guard !isEmpty else { return }
        let allowed = try Self.referenceIDs(in: scoped)
        guard Set(objects.keys).isSubset(of: allowed.objects), Set(actions.keys).isSubset(of: allowed.actions) else {
            throw ReadingError.invalid("单对象素材仅可引用本次获准资料中的对象/事件或关系ID；未保存这次修改。可从事件、关系查询取得真实ID。")
        }
    }
    public static func referenceIDs(in scoped: BookProject) throws -> (objects: Set<String>, actions: Set<String>) {
        (Set(try TemporalKnowledgeRuntime.objects(in: scoped, boundary: .all).map(\.id)),
         Set(try TemporalKnowledgeRuntime.relations(in: scoped, boundary: .all).map { $0.relation.id }))
    }
    public func restricted(to allowed: (objects: Set<String>, actions: Set<String>)) -> Self {
        .init(objects: objects.filter { allowed.objects.contains($0.key) }, actions: actions.filter { allowed.actions.contains($0.key) })
    }
    private struct OverrideKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

}
