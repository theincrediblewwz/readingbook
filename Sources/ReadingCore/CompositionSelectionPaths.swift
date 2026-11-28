import Foundation

extension ReadingComponentManifest {
    /// Separate direct entries from a related-result entry that retains its
    /// subject. These bounded, read-only checks use the renderer's eligibility
    /// rule; they never claim that a window was clicked or is unobscured.
    static func selectionPaths(_ definition: CompositionDefinition,
                               prepared: CompositionRuntime.PreparedCompositionInput,
                               projections: [String: CompositionProjection]) throws -> [[String: Any]] {
        let sources = Dictionary(definition.sources.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let selectors: Set<CompositionPrimitive> = [.objectList, .table, .relations, .map, .timeline]
        let panels = definition.layout.filter { $0.presentation == .contextual }
        guard !panels.isEmpty else { return [] }
        var sampled = Set<String>(), paths: [[String: Any]] = []
        func row(from part: CompositionPart, item: CompositionItem, via: CompositionPart? = nil,
                 projected: [String: CompositionProjection], focus: [String: Set<String>]) -> [String: Any] {
            let group = part.selectionGroup
            let results: [[String: Any]] = panels.filter { node in
                definition.visibleParts(inLayout: node.id).contains { $0.selectionGroup == group }
            }.prefix(4).map { node in
                let parts = definition.visibleParts(inLayout: node.id).filter { $0.selectionGroup == group }
                return ["layoutID": node.id,
                        "wouldAppear": CompositionContextualVisibility.isVisible(node, in: definition, projections: projected, selections: focus),
                        "partIDs": parts.prefix(4).map(\.id),
                        "matchingItems": parts.reduce(0) { $0 + (projected[$1.sourceID]?.items.count ?? 0) }]
            }
            var result: [String: Any] = ["entry": via == nil ? "direct" : "related_result_retaining_subject",
                "fromPartID": part.id, "selectedKind": item.kind, "selectedTypeID": item.typeID ?? "", "panels": results]
            if let via { result["viaPartID"] = via.id }
            return result
        }
        for part in definition.parts where selectors.contains(part.primitive) && sampled.count < 4 {
            guard let source = sources[part.sourceID], source.relation == .none,
                  let projection = projections[source.id] else { continue }
            for item in projection.items where sampled.count < 4 {
                let key = part.selectionGroup + ":" + item.kind
                guard let id = item.objectID ?? item.documentID, sampled.insert(key).inserted else { continue }
                let focus: [String: Set<String>] = [part.selectionGroup: [id]]
                let projected = try CompositionRuntime.project(prepared, selections: focus, selectionContexts: focus)
                paths.append(row(from: part, item: item, projected: projected, focus: focus))
                guard item.kind == "entity", paths.count < 6 else { continue }
                if let receiver = definition.parts.first(where: { candidate in
                    candidate.selectionGroup == part.selectionGroup && selectors.contains(candidate.primitive)
                        && sources[candidate.sourceID]?.relation == .events
                        && projected[candidate.sourceID]?.items.contains(where: { $0.kind == "event" }) == true
                }), let event = projected[receiver.sourceID]?.items.first(where: { $0.kind == "event" }), let eventID = event.objectID {
                    let nextFocus: [String: Set<String>] = [part.selectionGroup: [eventID]]
                    let next = try CompositionRuntime.project(prepared, selections: nextFocus, selectionContexts: focus)
                    paths.append(row(from: part, item: event, via: receiver, projected: next, focus: nextFocus))
                }
            }
        }
        return paths
    }
}
