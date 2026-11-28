import Foundation

/// Resolve a programmatic selection against the same currently displayed
/// projections as a click. Never widen a source/time filter to find a target.
public enum CompositionFocusTarget {
    public static func resolve(objectID: String, partID: String? = nil, definition: CompositionDefinition,
                               projections: [String: CompositionProjection], contextSources: [String: String] = [:]) throws -> CompositionPart {
        let selectors: Set<CompositionPrimitive> = [.objectList, .table, .map, .relations, .timeline]
        if let partID {
            if let part = definition.parts.first(where: { $0.id == partID }), !selectors.contains(part.primitive) {
                throw ReadingError.invalid("元件\(partID)（\(part.primitive.rawValue)）用于展示，不接收对象选择。先在清单、地图或时间轴用view_focus选择对象，再用panel_present(panelID:\(partID),state:open)打开该页签或面板；不会改变范围。")
            }
            if definition.parts.contains(where: { $0.id == partID }) == false,
               definition.layout.contains(where: { $0.id == partID }) {
                throw ReadingError.invalid("\(partID)是布局ID，不是对象选择元件。展示页签用panel_present(panelID:\(partID),state:open)；view_focus的partID须为可选择的元件ID。")
            }
        }
        let sources = Dictionary(definition.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = definition.parts.filter { part in
            selectors.contains(part.primitive) && (partID == nil || part.id == partID)
                && projections[part.sourceID]?.items.contains(where: { ($0.objectID ?? $0.id) == objectID }) == true
        }
        guard !candidates.isEmpty else {
            throw ReadingError.invalid("当前元件投影没有这个可选对象；未扩大原文或时间范围。请先查看当前组件及筛选。")
        }
        guard Set(candidates.map(\.selectionGroup)).count == 1 else {
            throw ReadingError.invalid("对象同时属于多个独立选择组；请用partID明确要点选的元件，不自动改变其他组。")
        }
        func rank(_ part: CompositionPart) -> Int {
            if contextSources[part.selectionGroup] == part.sourceID { return -1 }
            if let source = sources[part.sourceID], source.relation != .none { return 0 }
            switch part.primitive { case .objectList, .table: return 1; case .timeline: return 2; case .map: return 3; default: return 4 }
        }
        return candidates.sorted { (rank($0), $0.id) < (rank($1), $1.id) }[0]
    }
}
