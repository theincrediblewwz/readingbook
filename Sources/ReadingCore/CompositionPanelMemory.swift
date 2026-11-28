import Foundation

/// Normalized screen positions live in the existing disposable panel store.
/// A view/node pair owns its own entry; source facts and AI layouts are untouched.
public enum CompositionPanelMemory {
    private static func prefix(_ viewID: String) throws -> String {
        "composition." + (try BookImporter.sha256(Data(viewID.utf8))) + "."
    }
    public static func key(viewID: String, nodeID: String) throws -> String {
        try prefix(viewID) + BookImporter.sha256(Data(nodeID.utf8))
    }
    public static func positions(in memory: BookWorkspaceMemory, viewID: String, nodeIDs: Set<String>) -> [String: CGPoint] {
        var result: [String: CGPoint] = [:]
        for id in nodeIDs {
            guard let name = try? key(viewID: viewID, nodeID: id), let point = memory.panels[name]?.origin,
                  point.isValid, (0...1).contains(point.x), (0...1).contains(point.y) else { continue }
            result[id] = CGPoint(x: point.x, y: point.y)
        }
        return result
    }
    public static func sizes(in memory: BookWorkspaceMemory, viewID: String, nodeIDs: Set<String>) -> [String: CGSize] {
        var result: [String: CGSize] = [:]
        for id in nodeIDs {
            guard let name = try? key(viewID: viewID, nodeID: id), let size = memory.panels[name]?.size, size.isValid else { continue }
            result[id] = CGSize(width: size.width, height: size.height)
        }
        return result
    }
    public static func save(_ positions: [String: CGPoint], sizes: [String: CGSize]? = nil,
                            viewID: String, nodeIDs: Set<String>, in memory: inout BookWorkspaceMemory) {
        guard let ownedPrefix = try? prefix(viewID) else { return }
        let admitted = Set(nodeIDs.compactMap { try? key(viewID: viewID, nodeID: $0) })
        memory.panels = memory.panels.filter { !$0.key.hasPrefix(ownedPrefix) || admitted.contains($0.key) }
        for id in nodeIDs {
            guard let name = try? key(viewID: viewID, nodeID: id) else { continue }
            let point = positions[id].flatMap { point in
                point.x.isFinite && point.y.isFinite && (0...1).contains(point.x) && (0...1).contains(point.y)
                    ? WorkspacePoint(x: point.x, y: point.y) : nil
            }
            let size = sizes.map { values in values[id].flatMap { value -> WorkspaceSize? in
                let size = WorkspaceSize(width: value.width, height: value.height)
                return size.isValid ? size : nil
            }} ?? memory.panels[name]?.size
            guard point != nil || size != nil else { memory.panels.removeValue(forKey: name); continue }
            memory.panels[name] = WorkspacePanelMemory(origin: point, size: size)
        }
    }
}
