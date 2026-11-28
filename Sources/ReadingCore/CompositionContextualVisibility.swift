import Foundation

/// The renderer and read-only interaction checks share the same data rule.
/// This predicts content eligibility, not pixels, occlusion or a user click.
public enum CompositionContextualVisibility {
    public static func isVisible(_ node: CompositionLayoutNode, in definition: CompositionDefinition,
                                 projections: [String: CompositionProjection], selections: [String: Set<String>],
                                 selectedTabs: [String: String] = [:]) -> Bool {
        guard node.presentation == .contextual else { return true }
        return definition.visibleParts(inLayout: node.id, selectedTabs: selectedTabs).contains { part in
            let ids = selections[part.selectionGroup] ?? []
            guard !ids.isEmpty, let items = projections[part.sourceID]?.items, !items.isEmpty else { return false }
            if items.contains(where: { ids.contains($0.objectID ?? $0.documentID ?? $0.id) }) { return true }
            guard let source = definition.sources.first(where: { $0.id == part.sourceID }),
                  source.relation != .none, source.relation != .selected else { return false }
            return items.count == 1 || ![.objectDetail, .markdown].contains(part.primitive)
        }
    }
}

extension CompositionDefinition {
    /// Only follow selection in ordinary rows and columns. A deliberate tab,
    /// floating card, or independent text reader keeps its own presentation.
    public var selectionReadingPanels: [CompositionLayoutNode] {
        let selectors = parts.filter { [.objectList, .table, .relations].contains($0.primitive) }
        guard !selectors.isEmpty else { return [] }
        var visited = Set<String>()
        func ordinaryParts(_ id: String) -> [CompositionLayoutNode] {
            guard visited.insert(id).inserted, let node = layout.first(where: { $0.id == id }) else { return [] }
            if node.kind == .row || node.kind == .column { return node.children.flatMap(ordinaryParts) }
            guard node.kind == .part else { return [] }
            return [node]
        }
        let linked = ordinaryParts(rootID).compactMap { node -> (CompositionLayoutNode, CompositionPart)? in
            guard let part = parts.first(where: { $0.id == node.partID }),
                  let source = sources.first(where: { $0.id == part.sourceID }) else { return nil }
            let peers = selectors.filter { $0.selectionGroup == part.selectionGroup && $0.timeGroup == part.timeGroup }
            guard !peers.isEmpty else { return nil }
            let follows: Bool
            switch part.primitive {
            case .objectDetail: follows = source.relation == .selected || peers.contains { $0.sourceID == source.id }
            case .sourceExcerpt: follows = source.collection == .evidence && source.relation == .selected
            default: follows = false
            }
            return follows ? (node, part) : nil
        }
        return linked.compactMap { node, part in
            let matching = linked.filter { _, other in
                other.primitive == part.primitive && other.selectionGroup == part.selectionGroup && other.timeGroup == part.timeGroup
            }
            return matching.count == 1 ? node : nil
        }
    }

    /// Prune empty containers so a hidden detail does not reserve its column.
    public func layoutOmissions(hiding hidden: Set<String>) -> Set<String> {
        var omitted = hidden, visited = Set<String>()
        func visit(_ id: String) {
            guard !omitted.contains(id), visited.insert(id).inserted,
                  let node = layout.first(where: { $0.id == id }) else { return }
            node.children.forEach(visit)
            if (node.kind == .row || node.kind == .column), node.children.allSatisfy(omitted.contains) {
                omitted.insert(id)
            }
        }
        visit(rootID)
        return omitted
    }
}
