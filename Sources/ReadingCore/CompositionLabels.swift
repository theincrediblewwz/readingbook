import Foundation

/// Presentation labels shared by native cards/tabs and model receipts. No
/// records are read or changed to invent a title, and supplied names win.
public enum CompositionLabels {
    public static func title(for column: CompositionTableColumn, type: EntityType?) -> String {
        if let title = column.title { return title }
        let key = column.field.hasPrefix("properties.") ? String(column.field.dropFirst(11)) : column.field
        return type?.fields.first { $0.key == key }?.label
            ?? ["name": "对象", "summary": "说明", "kind": "类别", "typeID": "类型", "origin": "笔记来源",
                "dateText": "原书时间", "phaseOrder": "阶段"][key] ?? key
    }

    public static func title(for part: CompositionPart, in definition: CompositionDefinition, types: [EntityType] = []) -> String {
        let explicit = part.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty { return explicit }
        let source = definition.sources.first { $0.id == part.sourceID }
        let typeName: String? = source.flatMap { source in
            guard source.typeIDs.count == 1, let id = source.typeIDs.first else { return nil }
            let name = types.first { $0.id == id }?.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return name?.isEmpty == false ? name : nil
        }
        switch part.primitive {
        case .objectList:
            switch source?.relation {
            case .events: return "相关事件"
            case .participants: return "参与者"
            case .places: return "相关地点"
            case .documents: return "相关笔记"
            case .selected: return source?.collection == .events ? "所选事件" : "所选内容"
            case .neighbors: return "相关内容"
            default:
                if source?.collection == .events { return "事件清单" }
                if source?.collection == .documents { return "笔记" }
                return typeName ?? "书中要素"
            }
        case .objectDetail: return "所选详情"
        case .sourceExcerpt:
            return definition.canvasRangeExcerptPanels.contains { $0.partID == part.id } ? "范围原文" : "原文依据"
        case .markdown: return source?.relation == .documents ? "相关笔记" : "笔记"
        case .timeline: return "时间"
        case .map: return "地图"
        case .relations: return source?.collection == .participations ? "参与关系" : "关系"
        case .documentGraph: return "笔记导图"
        case .table:
            return (typeName ?? (source?.collection == .events ? "事件" : source?.collection == .documents ? "笔记" : "对象")) + "对照"
        }
    }
}
