import Foundation

/// Shared by the plugin tool and the controlled book-scheme proposal. This is
/// deliberately a closed vocabulary, not a general purpose UI/program schema.
public enum CompositionSchema {
    static let listAndTableGuide = "object.list省略columns。object.table填1至8项columns。用tableFieldKeysBySource中的已有来源，或从tableSourceOptions选类型和字段。需要合并多种类型且只用共用列时，选sharedColumnsCandidate。候选有sourceDefinition时，把它放进compositionEdits.sources，新表使用候选sourceID。出处列自动生成。"
    static let excerptBindingGuide = #"原文元件用source.excerpt。其数据源填collection:"evidence"；relation:"selected"跟随同组所选对象，relation:"none"浏览本次获准范围。"#
    public static var definition: [String: Any] {
        let id: [String: Any] = ["type": "string", "minLength": 1, "maxLength": 128, "pattern": "^[A-Za-z0-9_.-]+$"]
        let text: [String: Any] = ["type": "string", "maxLength": 400]
        let filter = object(["field": ["type": "string", "maxLength": 140, "description": "name/summary/typeID/origin/label；kind仅entity/event/document/evidence；parentEventID筛父事件的阶段；properties.声明字段，events还可用properties.dateText/kind/phaseOrder。"],
            "operation": enumeration(["equals", "contains", "oneOf", "exists"]), "value": ["type": "string", "maxLength": 1000],
            "values": array(["type": "string", "maxLength": 1000], maximum: 16)], required: ["field", "operation"])
        let traversal = object(["labels": array(["type": "string", "minLength": 1, "maxLength": 400], maximum: 16),
            "direction": enumeration(CompositionTraversalDirection.allCases.map(\.rawValue)),
            "depth": ["type": "integer", "minimum": 1, "maximum": 4], "maxNodes": ["type": "integer", "minimum": 1, "maximum": 200],
            "maxEdges": ["type": "integer", "minimum": 1, "maximum": 800]], required: [])
        let column = object(["field": ["type": "string", "minLength": 1, "maxLength": 140,
            "description": "name/summary/kind/typeID/origin，或当前类型共用的properties.key。优先复制tableFieldKeysByType或tableFieldKeysBySource的字段，列名另填title。事件可读取properties.dateText/kind/phaseOrder。name覆盖固定对象列标题。"],
            "title": ["type": "string", "minLength": 1, "maxLength": 400]], required: ["field"])
        let source = object(["id": id, "collection": enumeration(CompositionCollection.allCases.map(\.rawValue))
                .merging(["description": "relations读取已存关系；participations供relation.graph连接已有实体与事件，复用参与角色、有事件关联的出现记录及原文依据，无需另建关系。详情用objects/events源并共用联动组。"], uniquingKeysWith: { _, new in new }),
            "scope": enumeration(["current", "book"]), "typeIDs": array(id, maximum: 32), "selectionGroup": id, "timeGroup": id,
            "relation": enumeration(["none", "selected", "neighbors", "participants", "places", "events", "documents"])
                .merging(["description": "collection先限定候选集合，relation再筛相关ID，两者取交集。events从人物/地点找事件，participants从事件找参与实体，places找实体，documents找文档。主题→相关条目可用同一selectionGroup，主题源用none，条目源用neighbors沿已保存的归属关系筛选，详情用selected跟随所点条目；缺少关系时按原文有依据地补充。对象字段里的主题名不会自动建立关系。" + excerptBindingGuide], uniquingKeysWith: { _, new in new }),
            "includeSelected": ["type": "boolean", "description": "关联筛选可同时包含同组当前选中的对象；仍与集合、类型、筛选、时间及授权取交集。例如同一卡既看人物相关事件，也可直接看所选事件。省略沿用原行为。"],
            "filters": array(filter, maximum: 8), "sort": enumeration(["name", "sourceOrder", "time"]),
            "limit": ["type": "integer", "minimum": 1, "maximum": 200],
            "traversal": traversal.merging(["description": "仅relation=neighbors可用。按已保存关系名称和方向展开，先遵守来源与时间范围；省略沿用旧一跳。类型和属性筛选只限制结果，隐藏中间对象不生成跨节点直连。"], uniquingKeysWith: { _, new in new })], required: ["id", "collection"])
        let part = object(["id": id, "primitive": enumeration(CompositionPrimitive.allCases.map(\.rawValue)).merging(["description": listAndTableGuide + "object.detail显示单个所选对象及其原文，source.excerpt展示原文，时间筛选联动共用timeGroup。"], uniquingKeysWith: { _, new in new }), "sourceID": id,
            "title": text.merging(["description": "读者看到的卡片/页签名称，建议简短易区分；可省略，软件按数据源命名。操作指引使用component_show回执的title，不另起标签。"], uniquingKeysWith: { _, new in new }), "selectionGroup": id, "timeGroup": id,
            "columns": array(column, minimum: 1, maximum: 8).merging(["description": "选择object.table时填写。普通object.list沿用默认字段，省略此属性。"], uniquingKeysWith: { _, new in new }),
            "timelineTracks": array(object(["id": id, "sourceID": id, "title": text,
                "style": enumeration(TimelineTrackStyle.allCases.map(\.rawValue)), "tint": enumeration(TimelineTrackTint.allCases.map(\.rawValue)), "rangeMode": enumeration(["records", "envelope"])], required: ["id", "sourceID"]), maximum: 8)
                .merging(["description": "仅time.axis：引用共享objects/events源，可组合bracket括号、band高亮、milestones端点；records逐条，envelope汇总此源已有可比较时间的最早至最晚（如已筛选的出生/去世记录），不是新增事实。sourceID与轴同联动组；不另填日期。"], uniquingKeysWith: { _, new in new }),
            "progressGroups": progressGroups.merging(["description": "可选，仅time.axis。按原文转折为进程组取短标题，沿用已保存的事件，每条只放一组。点组展开，再点事件定位。"], uniquingKeysWith: { _, new in new }),
            "markerAssets": markerAssets, "markerOverrides": markerOverrides,
            "routeSourceID": id.merging(["description": "geo.map可另绑定collection=relations的行动数据源，与地图共用selectionGroup/timeGroup；事件标记和行动路线独立取数，没有eventID的行动也可显示，不替它编造事件关联。省略只画主数据源相关路线。"], uniquingKeysWith: { _, next in next })], required: ["id", "primitive", "sourceID"])
        let node = layoutNode
        return object(["version": ["type": "integer", "enum": [1]], "sources": array(source, minimum: 1, maximum: 12),
            "parts": array(part, minimum: 1, maximum: 24), "layout": array(node, minimum: 1, maximum: 48), "rootID": id],
            required: ["sources", "parts", "layout", "rootID"])
            .merging(["description": "省略的selectionGroup/timeGroup沿用相连数据源与元件唯一明确的组。地图铺底配单条浮动时间轴时，省略的一侧也可沿用唯一命名组。均未指定时用main，显式不同的组保持独立。"], uniquingKeysWith: { _, new in new })
    }
    static var progressGroups: [String: Any] {
        let id: [String: Any] = ["type": "string", "minLength": 1, "maxLength": 128, "pattern": "^[A-Za-z0-9_.-]+$"]
        let title: [String: Any] = ["type": "string", "minLength": 1, "maxLength": 160]
        // Event IDs are host references, not group IDs. The host checks them
        // against the frozen query before accepting the layout.
        let reference: [String: Any] = ["type": "string", "minLength": 1, "maxLength": 200]
        return array(object(["id": id, "title": title, "eventIDs": array(reference, minimum: 1, maximum: 200)],
            required: ["id", "title", "eventIDs"]), maximum: 8)
    }
    static var markerAssets: [String: Any] {
        ["type": "object", "maxProperties": 32,
         "additionalProperties": enumeration(SpatialMarkerAssets.selectable.map(\.id)),
         "description": "仅geo.map：自由kind名称→内置素材ID，用于事件和行动。显式映射优先，未映射的未知kind用中性图标，不按标题猜；不改事实类别。空映射关闭标题猜测，省略兼容旧图。"]
    }
    static var markerOverrides: [String: Any] {
        let choices: [String: Any] = ["type": "object", "maxProperties": 128, "additionalProperties": enumeration(SpatialMarkerAssets.selectable.map(\.id))]
        return object(["objects": choices, "actions": choices], required: [])
            .merging(["description": "仅geo.map：objects按真实对象/事件ID，actions按真实关系ID选择素材；单对象优先于kind映射，合计最多128项。只存身份引用，不复制资料。"], uniquingKeysWith: { _, new in new })
    }
    static var layoutNode: [String: Any] {
        let id: [String: Any] = ["type": "string", "minLength": 1, "maxLength": 128, "pattern": "^[A-Za-z0-9_.-]+$"]
        return object(["id": id, "kind": enumeration(["row", "column", "tabs", "overlay", "part"]).merging(["description": "overlay按children顺序叠放：首项为主画布，其后为浮动卡片；首项是geo.map时地图铺满可用空间。row、column与overlay至少要有两个不同子项；只有一个顶层布局时把它的layout.id填入rootID。每个元件各有kind=part的布局节点，children引用layout.id，partID引用parts.id。"], uniquingKeysWith: { _, new in new }), "children": array(id, maximum: 8),
            "preferredHeight": ["type": "number", "minimum": 120, "maximum": 640, "description": "仅overlay浮卡的屏幕高度偏好；内容可滚动，省略按元件紧凑显示。"],
            "partID": id, "fraction": ["type": "number", "minimum": 0.1, "maximum": 1,
                "description": "可省略。只在row子项中作为横向相对权重（默认1），或在overlay浮卡中设宽度比例（0.1至0.9，默认0.4）。纵向排列、页签和铺底主画布自然占满宽度。"],
            "dock": enumeration(FloatingPanelDock.allCases.map(\.rawValue)),
            "presentation": enumeration(["docked", "contextual"]).merging(["description": "仅overlay浮层：docked常驻停靠，contextual在本层联动组选中对象时就近出现，点击画布空白收起；省略沿用常驻。"], uniquingKeysWith: { _, new in new })], required: ["id", "kind"])

    }
    /// Omit unknown keys only from the copy used for further diagnostics.
    /// The caller must still reject the draft and keep its original bytes.
    static func inspect(_ value: Any, schema: [String: Any], path: String) -> (knownFields: Any, issues: [[String: Any]]) {
        var issues = [[String: Any]]()
        func walk(_ value: Any, _ schema: [String: Any], _ path: String, _ depth: Int) -> Any {
            guard depth < 24, issues.count < 32 else { return value }
            if let object = value as? [String: Any] {
                let properties = schema["properties"] as? [String: [String: Any]] ?? [:]
                var known = object
                for key in object.keys.sorted() {
                    guard issues.count < 32 else { break }
                    let child = path + "/" + key.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
                    if let declared = properties[key] ?? (schema["additionalProperties"] as? [String: Any]) {
                        known[key] = walk(object[key]!, declared, child, depth + 1)
                    }
                    else if schema["additionalProperties"] as? Bool == false {
                        known[key] = nil
                        issues.append(["kind": "unknown_field", "pathBase": "tool_arguments", "path": child,
                            "reason": child == "/composition/title" ? "组合内没有title字段；组件标题放请求顶层/title，再移除此嵌套字段。其他已声明字段保留。" : "此位置未声明这个字段；只修正此字段，不删除其他合法的显示设置。",
                            "allowedFields": properties.keys.sorted()])
                    }
                }
                return known
            } else if let array = value as? [Any], let item = schema["items"] as? [String: Any] {
                return array.enumerated().map { index, value in walk(value, item, path + "/" + String(index), depth + 1) }
            }
            return value
        }
        return (walk(value, schema, path, 0), issues)
    }
    private static func object(_ properties: [String: Any], required: [String]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }
    private static func array(_ items: [String: Any], minimum: Int = 0, maximum: Int) -> [String: Any] {
        ["type": "array", "items": items, "minItems": minimum, "maxItems": maximum]
    }
    private static func enumeration(_ values: [String]) -> [String: Any] { ["type": "string", "enum": values] }
}
