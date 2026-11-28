import Foundation

/// Presence matters only while decoding, not in the persisted model.
struct CompositionGroupDeclaration: Decodable, Sendable {
    var selectionGroup: String?
    var timeGroup: String?
}

extension CompositionDefinition {
    mutating func resolveGroupDefaults(sourceGroups: [CompositionGroupDeclaration], partGroups: [CompositionGroupDeclaration]) {
        // Oversized declarations are rejected by the validator; do not build an
        // unbounded graph before it gets a chance to report them.
        guard sources.count <= 12, parts.count <= 24 else { return }
        let count = sources.count + parts.count
        var neighbors = [[Int]](repeating: [], count: count)
        var sourceIndices = [String: Int]()
        for index in sources.indices where sourceIndices[sources[index].id] == nil { sourceIndices[sources[index].id] = index }
        for index in parts.indices {
            let partIndex = sources.count + index
            var ids = [parts[index].sourceID]
            if parts[index].primitive == .timeline { ids += (parts[index].timelineTracks ?? []).map(\.sourceID) }
            if parts[index].primitive == .map, let routeID = parts[index].routeSourceID,
               let routeIndex = sourceIndices[routeID], sources[routeIndex].collection == .relations { ids.append(routeID) }
            for id in ids {
                guard let sourceIndex = sourceIndices[id] else { continue }
                neighbors[partIndex].append(sourceIndex); neighbors[sourceIndex].append(partIndex)
            }
        }
        let declarations = sourceGroups + partGroups
        // A single direct floating timeline is the usual companion to a
        // full-canvas map, even when their event and route sources differ.
        let canvasPair: Set<Int>
        let timelines = parts.indices.filter { parts[$0].primitive == .timeline }
        if let map = canvasMapPart, parts.filter({ $0.primitive == .map }).count == 1,
           timelines.count == 1, let timeline = timelines.first, let mapIndex = parts.firstIndex(where: { $0.id == map.id }),
           let root = layout.first(where: { $0.id == rootID }),
           layout.contains(where: { $0.kind == .part && $0.partID == parts[timeline].id && root.children.dropFirst().contains($0.id) }) {
            canvasPair = [sources.count + mapIndex, sources.count + timeline]
        } else { canvasPair = [] }
        func defaults(_ key: KeyPath<CompositionGroupDeclaration, String?>) -> [Int: String] {
            var visited = Set<Int>(), result = [Int: String]()
            var canvasComponents: [(indices: [Int], names: Set<String>)] = []
            for start in 0..<count where !visited.contains(start) {
                var queue = [start], component = [Int](), names = Set<String>()
                visited.insert(start)
                while let next = queue.popLast() {
                    component.append(next)
                    if let name = declarations[next][keyPath: key] { names.insert(name) }
                    for neighbor in neighbors[next] where visited.insert(neighbor).inserted { queue.append(neighbor) }
                }
                if component.contains(where: canvasPair.contains) { canvasComponents.append((component, names)) }
                // Conflicting explicit names are left to validation. Completing
                // one uniquely determined value is not a guess about the layout.
                guard names.count == 1, let name = names.first else { continue }
                for index in component where declarations[index][keyPath: key] == nil { result[index] = name }
            }
            // Complete an unnamed side from its uniquely named companion.
            // Explicit different groups (including "main") stay independent.
            if canvasComponents.count == 2,
               let unnamed = canvasComponents.first(where: { $0.names.isEmpty }),
               let named = canvasComponents.first(where: { $0.names.count == 1 }), let name = named.names.first {
                for index in unnamed.indices { result[index] = name }
            }
            return result
        }
        for (index, group) in defaults(\.selectionGroup) {
            if index < sources.count { sources[index].selectionGroup = group }
            else { parts[index - sources.count].selectionGroup = group }
        }
        for (index, group) in defaults(\.timeGroup) {
            if index < sources.count { sources[index].timeGroup = group }
            else { parts[index - sources.count].timeGroup = group }
        }
    }
}
