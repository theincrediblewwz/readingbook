import Foundation

public struct CompositionRepairIssue: Codable, Sendable {
    public var path: String
    public var reason: String
    public var currentValue: String? = nil
    public var expectedValue: String? = nil
    var tablePartID: String? = nil
}

/// A failed declaration remains a declaration: no layout is silently guessed,
/// no shared facts are changed, and independent errors can be fixed together.
public struct ReadingCompositionError: Error, LocalizedError, Sendable {
    public var issues: [CompositionRepairIssue]
    public var errorDescription: String? { "组合布局有字段需要修正；没有新建、覆盖或打开这个组件。" }
}

extension CompositionRuntime {
    static func repairIssues(_ value: CompositionDefinition, types: [EntityType]? = nil) -> [CompositionRepairIssue] {
        var result: [CompositionRepairIssue] = []
        func issue(_ path: String, _ reason: String, current: String? = nil, expected: String? = nil, tablePartID: String? = nil) {
            if result.count < 32 { result.append(.init(path: path, reason: reason, currentValue: current, expectedValue: expected, tablePartID: tablePartID)) }
        }
        guard (1...48).contains(value.layout.count) else {
            issue("layout", "布局需包含1至48个节点。", current: String(value.layout.count), expected: "1...48")
            return result
        }
        var layoutIDs = Set<String>()
        for (index, node) in value.layout.enumerated() {
            if !validIdentifier(node.id) {
                issue("layout[\(index)].id", "布局id须为1至128字节的ASCII字母、数字、点、下划线或短横线。同步修改引用它的children或rootID。", current: node.id)
            } else if !layoutIDs.insert(node.id).inserted {
                issue("layout[\(index)].id", "布局id已被前一个节点使用。为此节点选择新id，并核对指向它的children。", current: node.id)
            }
        }
        let layoutIDsAreValid = result.isEmpty
        let sources = Dictionary(uniqueKeysWithValues: value.sources.map { ($0.id, $0) })
        let layouts = Dictionary(value.layout.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let partIDs = Set(value.parts.map(\.id))
        let typeIDs = types.map { Set($0.map(\.id)).union(["event", "document"]) }
        var availableTypes: String {
            guard let types, !types.isEmpty else { return "" }
            return "本书已声明的类型包括\(types.prefix(12).map(\.id).joined(separator: "、"))。"
        }
        var visiblePartIDs = Set<String>(), visited = Set<String>()
        func visible(_ id: String) {
            guard visited.insert(id).inserted, let node = layouts[id], node.presentation != .contextual else { return }
            if node.kind == .part { if let id = node.partID { visiblePartIDs.insert(id) } }
            else { node.children.forEach(visible) }
        }
        visible(value.rootID)
        let selectors: Set<CompositionPrimitive> = [.map, .timeline, .objectList, .table, .relations, .documentGraph]
        let selectableGroups = Set(value.parts.filter { visiblePartIDs.contains($0.id) && selectors.contains($0.primitive) }.map(\.selectionGroup))
        for (index, part) in value.parts.enumerated() {
            guard let source = sources[part.sourceID] else { issue("parts[\(index)].sourceID", "必须引用sources中的id：\(part.sourceID)不存在。"); continue }
            if !accepts(source.collection, for: part.primitive) {
                let collections = CompositionCollection.allCases.filter { accepts($0, for: part.primitive) }.map(\.rawValue)
                issue("parts[\(index)].sourceID", "元件\(part.id)需要collection为\(collections.joined(separator: "、"))的数据源。可修正它所引用的sourceID，或修正数据源的collection。", current: source.id)
            }
            if part.selectionGroup != source.selectionGroup { issue("parts[\(index)].selectionGroup", "元件\(part.id)须与数据源\(source.id)共用选择组。修改此字段即可，不必重建资料。", current: part.selectionGroup, expected: source.selectionGroup); }
            if part.timeGroup != source.timeGroup { issue("parts[\(index)].timeGroup", "元件\(part.id)须与数据源\(source.id)共用时间组。修改此字段即可，不必重建资料。", current: part.timeGroup, expected: source.timeGroup); }
            if let id = part.routeSourceID {
                if part.primitive != .map { issue("parts[\(index)].routeSourceID", "只有geo.map可另选行动关系数据源。"); }
                else if let routes = sources[id], routes.collection == .relations {
                    let routeIndex = value.sources.firstIndex { $0.id == id }!
                    if routes.selectionGroup != part.selectionGroup { issue("sources[\(routeIndex)].selectionGroup", "行动数据源\(id)须与地图元件\(part.id)共用选择组。", current: routes.selectionGroup, expected: part.selectionGroup); }
                    if routes.timeGroup != part.timeGroup { issue("sources[\(routeIndex)].timeGroup", "行动数据源\(id)须与地图元件\(part.id)共用时间组，才能同步筛选。", current: routes.timeGroup, expected: part.timeGroup); }
                } else { issue("parts[\(index)].routeSourceID", "须引用sources中collection=relations的数据源；它只投影已有行动，不创建事件归属。"); }
            }
            if part.primitive == .table {
                let columnsPath = "parts[\(index)].columns"
                if let fields = tableFields(for: source, types: types ?? []) {
                    for (position, column) in (part.columns ?? []).prefix(8).enumerated() {
                        if types != nil, !fields.contains(column.field) {
                            issue(columnsPath + "[\(position)].field", "此列必须使用当前数据源已有的字段。", current: column.field)
                        }
                        if let title = column.title, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.utf8.count > 400 {
                            issue(columnsPath + "[\(position)].title", "列标题须非空且不超过400字节，也可省略。")
                        }
                    }
                } else if let sourceIndex = value.sources.firstIndex(where: { $0.id == source.id }) {
                    issue("sources[\(sourceIndex)].typeIDs", "对照表\(part.id)需列出所需的对象类型，或使用事件、文档集合。混排时只使用各类型共用的列。" + availableTypes, tablePartID: part.id)
                }
                let columns = part.columns ?? []
                if !(1...8).contains(columns.count) || Set(columns.map(\.field)).count != columns.count {
                    issue(columnsPath, "对照表需要1至8个不同的列字段。")
                }
            } else if part.columns != nil {
                issue("parts[\(index)].columns", "columns仅适用于object.table。需要这些列则选object.table；需要普通列表则移除columns。", current: part.primitive.rawValue)
            }
            if let groups = part.progressGroups {
                let path = "parts[\(index)].progressGroups"
                if part.primitive != .timeline { issue(path, "进程分组仅用于time.axis。") }
                if groups.count > 8 || Set(groups.map(\.id)).count != groups.count { issue(path, "最多8个不同id的进程组。") }
                var placed = Set<String>()
                for (offset, group) in groups.prefix(8).enumerated() {
                    let groupPath = path + "[\(offset)]"
                    let validID = !group.id.isEmpty && group.id.utf8.count <= 128 && group.id.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }
                    if !validID { issue(groupPath + ".id", "组id须为1至128字节的字母、数字、点、横线或下划线。") }
                    if group.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || group.title.utf8.count > 160 {
                        issue(groupPath + ".title", "请给这个进程填一个短标题，最多160字节。")
                    }
                    if group.eventIDs.isEmpty || group.eventIDs.count > 200 || group.eventIDs.contains(where: { $0.isEmpty || $0.utf8.count > 200 }) {
                        issue(groupPath + ".eventIDs", "填写本轴已有的1至200个事件id。")
                    } else {
                        for (row, id) in group.eventIDs.enumerated() where !placed.insert(id).inserted {
                            issue(groupPath + ".eventIDs[\(row)]", "同一事件只放在一个进程组。", current: id)
                        }
                    }
                }
            }
            if let tracks = part.timelineTracks {
                if part.primitive != .timeline { issue("parts[\(index)].timelineTracks", "区间轨道仅用于time.axis。") }
                if tracks.count > 8 || Set(tracks.map(\.id)).count != tracks.count { issue("parts[\(index)].timelineTracks", "最多8个不同id的展示轨道。") }
                for (offset, track) in tracks.prefix(9).enumerated() {
                    let path = "parts[\(index)].timelineTracks[\(offset)]"
                    let validID = !track.id.isEmpty && track.id.utf8.count <= 128 && track.id.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }
                    if !validID { issue(path + ".id", "轨道id须为1至128字节的字母、数字、点、横线或下划线。") }
                    if let title = track.title, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.utf8.count > 400 { issue(path + ".title", "标题应为非空文字，最多400字节。") }
                    guard let extra = sources[track.sourceID], [.objects, .events].contains(extra.collection) else { issue(path + ".sourceID", "引用sources中objects或events数据源；不能在展示轨道内填写日期。请先在共享资料保存有出处的时间。"); continue }
                    let sourceIndex = value.sources.firstIndex { $0.id == track.sourceID }!
                    if extra.selectionGroup != part.selectionGroup { issue("sources[\(sourceIndex)].selectionGroup", "轨道数据源须与时间轴共用selectionGroup。", current: extra.selectionGroup, expected: part.selectionGroup) }
                    if extra.timeGroup != part.timeGroup { issue("sources[\(sourceIndex)].timeGroup", "轨道数据源须与时间轴共用timeGroup。", current: extra.timeGroup, expected: part.timeGroup) }
                }
            }
            if let mappings = part.markerAssets {
                if part.primitive != .map { issue("parts[\(index)].markerAssets", "markerAssets仅适用于geo.map，不改变书中类别。") }
                else { do { try SpatialMarkerAssets.validate(mappings) } catch { issue("parts[\(index)].markerAssets", error.localizedDescription) } }
            }
            if let overrides = part.markerOverrides {
                if part.primitive != .map { issue("parts[\(index)].markerOverrides", "markerOverrides仅适用于geo.map。") }
                else { do { try overrides.validate() } catch { issue("parts[\(index)].markerOverrides", error.localizedDescription) } }
            }
            if !value.layout.contains(where: { $0.kind == .part && $0.partID == part.id }) { issue("parts[\(index)].id", "元件\(part.id)缺少布局位置。请添加kind=part、partID=\(part.id)的layout节点，并在父容器children引用该节点id。"); }
        }
        for (index, source) in value.sources.enumerated() where !value.parts.contains(where: { $0.sourceID == source.id || $0.routeSourceID == source.id || ($0.timelineTracks ?? []).contains(where: { $0.sourceID == source.id }) }) {
            issue("sources[\(index)]", "数据源\(source.id)没有元件使用；移除此数据源或为它添加元件。");
        }
        for (sourceIndex, source) in value.sources.enumerated() {
            let path = "sources[\(sourceIndex)]"
            if !(1...200).contains(source.limit) {
                issue(path + ".limit", "数据源的条数须为1至200。", current: String(source.limit), expected: "1...200")
            }
            if source.typeIDs.count > 32 || Set(source.typeIDs).count != source.typeIDs.count {
                issue(path + ".typeIDs", "最多填写32个不同的类型ID。")
            }
            if let typeIDs {
                for (index, id) in source.typeIDs.prefix(32).enumerated() where !typeIDs.contains(id) {
                    issue(path + ".typeIDs[\(index)]", "本书没有这个类型ID。" + availableTypes + "请用实际保存的类型ID，或在数据源允许时移除该限制。可用book_schema_get核对。", current: id)
                }
            }
            if source.filters.count > 8 { issue(path + ".filters", "每个数据源最多8个筛选条件。") }
            for (filterIndex, filter) in source.filters.enumerated() where filter.field == "kind" && [.equals, .oneOf].contains(filter.operation) {
                let names = filter.values ?? filter.value.map { [$0] } ?? []
                if !Set(names).isSubset(of: ["entity", "event", "document", "evidence"]) {
                    issue("sources[\(sourceIndex)].filters[\(filterIndex)]", "kind只区分entity/event/document/evidence，不是阶段名称。人物或地点用typeID，事件类别用properties.kind；父事件的阶段用parentEventID筛选，文字名称用name。")
                }
            }
        }
        guard layoutIDsAreValid else { return result }
        if layouts[value.rootID] == nil { issue("rootID", "必须指向layout中的根节点id。", current: value.rootID) }
        var parents: [String: CompositionLayoutNode] = [:], placedParts = Set<String>()
        var edgesValid = layouts[value.rootID] != nil
        for (index, node) in value.layout.enumerated() {
            let path = "layout[\(index)]"
            if node.kind == .part {
                if let id = node.partID, partIDs.contains(id) {
                    if !placedParts.insert(id).inserted { issue(path + ".partID", "同一个元件只能放在一个布局节点。保留正确的放置位置，移除另一节点或引用尚未放置的元件。", current: id) }
                } else { issue(path + ".partID", "kind=part必须用partID引用parts.id。", current: node.partID) }
                if !node.children.isEmpty { issue(path + ".children", "kind=part不能包含子布局；移除children或改为容器。", current: node.children.joined(separator: ", "), expected: "[]"); edgesValid = false }
            } else {
                if node.partID != nil { issue(path + ".partID", "容器通过children引用布局，不接受partID。请移除此字段，或将节点改为kind=part。", current: node.partID) }
                let minimum = node.kind == .tabs ? 1 : 2
                if !(minimum...8).contains(node.children.count) || Set(node.children).count != node.children.count {
                    issue(path + ".children", "容器\(node.id)当前有\(node.children.count)个子项、\(Set(node.children).count)个不同子项；需要\(minimum)至8个不同layout.id。可补齐或移除多余/重复子项；若只需一个元件，可直接引用该元件的part布局。不要重建书籍资料。", current: node.children.joined(separator: ", "), expected: "\(minimum)...8 distinct layout IDs")
                    edgesValid = false
                }
            }
            for (offset, child) in node.children.enumerated() {
                let childPath = path + ".children[\(offset)]"
                if layouts[child] == nil {
                    issue(childPath, "children引用layout.id；请引用已有布局节点或添加包含partID的布局节点。", current: child)
                } else if child == value.rootID || child == node.id {
                    issue(childPath, "子项不能指向根节点或当前节点。", current: child)
                } else if let parent = parents[child] {
                    if parent.id != node.id { issue(childPath, "子项已被容器\(parent.id)引用。请仅保留一个父容器。", current: child) }
                } else { parents[child] = node; continue }
                edgesValid = false
            }
        }
        for (index, node) in value.layout.enumerated() {
            let path = "layout[\(index)]"
            let parent = parents[node.id]
            let floating = parent?.kind == .overlay && parent?.children.first != node.id
            if let fraction = node.fraction, !(0.1...1).contains(fraction) || (floating && fraction > 0.9) {
                let expected = floating ? "0.1...0.9" : "0.1...1"
                let reason = floating ? "浮卡宽度比例须为0.1至0.9；移除此字段可使用默认宽度。"
                    : "横排节点的相对权重须为0.1至1，默认1；其他位置可直接移除此字段。"
                issue(path + ".fraction", reason, current: String(fraction), expected: expected)
            }
            if let height = node.preferredHeight {
                if !floating && edgesValid {
                    issue(path + ".preferredHeight", "浮卡高度只用于overlay内主画布之后的卡片；可移除此字段。", current: String(height))
                } else if !(120...640).contains(height) {
                    issue(path + ".preferredHeight", "浮卡高度须为120至640的数值；也可只移除此字段来按内容定高。", current: String(height), expected: "120...640")
                }
            }
            if let presentation = node.presentation {
                if !floating && edgesValid {
                    issue(path + ".presentation", "浮卡显示方式只用于overlay内主画布之后的卡片；可移除此字段。", current: presentation.rawValue)
                } else if floating && presentation == .contextual {
                    let groups = Set(value.parts(inLayout: node.id).map(\.selectionGroup))
                    for group in groups.sorted() where !selectableGroups.contains(group) {
                        issue(path + ".presentation", "情境卡片依赖选择组\(group)，但没有常驻的地图、时间轴、列表或图表能向该组发送选择。请与要联动的元件共用selectionGroup（现有选择组：\(selectableGroups.sorted().joined(separator: "、"))），或改为docked常驻。")
                    }
                }
            }
        }
        if edgesValid {
            let indices = Dictionary(uniqueKeysWithValues: value.layout.enumerated().map { ($1.id, $0) })
            var reachable = Set<String>()
            func walk(_ id: String, depth: Int) {
                guard reachable.insert(id).inserted, let index = indices[id] else { return }
                for (offset, child) in value.layout[index].children.enumerated() {
                    if depth == 6 { issue("layout[\(index)].children[\(offset)]", "从根节点起最多6层。请将这个子布局上移。", current: child) }
                    walk(child, depth: depth + 1)
                }
            }
            walk(value.rootID, depth: 1)
            for (index, node) in value.layout.enumerated() where !reachable.contains(node.id) {
                issue("layout[\(index)]", "根节点无法到达此节点。请在根布局下引用它，或移除多余节点；孤立的循环需先断开。", current: node.id)
            }
        }
        return result
    }
}
