import Foundation

/// A change to named definitions in one already saved workbench. It uses the
/// same primitives, sources, layout and validation as a complete composition.
public struct ReadingCompositionEdits: Codable, Sendable {
    struct Placement: Codable, Equatable, Sendable {
        let partID: String
        let parentID: String
        let nodeID: String?
        let afterNodeID: String?
    }

    struct PartEdit: Codable, Equatable, Sendable {
        let partID: String
        let title: String?
        let beforePartID: String?
        let afterPartID: String?

        var anchorPartID: String? { beforePartID ?? afterPartID }
        var anchorField: String { beforePartID == nil ? "afterPartID" : "beforePartID" }
    }

    let partEdits: [PartEdit]?
    let parts: [CompositionPart]?
    let sources: [CompositionDataSource]?
    let layout: [CompositionLayoutNode]?
    let placements: [Placement]?
    let removePartIDs: [String]?
    let removeSourceIDs: [String]?
    let removeNodeIDs: [String]?
    let rootID: String?
    private let declaredPartGroups: [CompositionGroupDeclaration]

    private enum CodingKeys: String, CodingKey {
        case partEdits, parts, sources, layout, placements, removePartIDs, removeSourceIDs, removeNodeIDs, rootID
    }

    public init(from decoder: Decoder) throws {
        let input = try decoder.container(keyedBy: CodingKeys.self)
        partEdits = try input.decodeIfPresent([PartEdit].self, forKey: .partEdits)
        parts = try input.decodeIfPresent([CompositionPart].self, forKey: .parts)
        declaredPartGroups = try input.decodeIfPresent([CompositionGroupDeclaration].self, forKey: .parts) ?? []
        sources = try input.decodeIfPresent([CompositionDataSource].self, forKey: .sources)
        layout = try input.decodeIfPresent([CompositionLayoutNode].self, forKey: .layout)
        placements = try input.decodeIfPresent([Placement].self, forKey: .placements)
        removePartIDs = try input.decodeIfPresent([String].self, forKey: .removePartIDs)
        removeSourceIDs = try input.decodeIfPresent([String].self, forKey: .removeSourceIDs)
        removeNodeIDs = try input.decodeIfPresent([String].self, forKey: .removeNodeIDs)
        rootID = try input.decodeIfPresent(String.self, forKey: .rootID)
    }

    public var targetPartIDs: Set<String> {
        Set((partEdits ?? []).map(\.partID) + (parts ?? []).map(\.id) + (placements ?? []).map(\.partID))
    }

    public func savedCardPositions(in definition: CompositionDefinition, types: [EntityType]) -> [[String: String]] {
        targetCardPositionIDs.sorted().prefix(8).compactMap { Self.cardPosition($0, in: definition, types: types) }
    }

    public var targetCardPositionIDs: Set<String> {
        Set((placements ?? []).map(\.partID) + (partEdits ?? []).map(\.partID))
    }

    /// A request can order a whole container without listing part edits.
    /// Report its final children, including implicit removals from old groups.
    public func savedContainerOrders(in definition: CompositionDefinition, previous: CompositionDefinition?,
                                     types: [EntityType]) throws -> (orders: [[String: Any]], partial: Bool) {
        let prior = Dictionary((previous?.layout ?? []).map { ($0.id, $0.children) }, uniquingKeysWith: { first, _ in first })
        let submitted = Set((layout ?? []).map(\.id) + (placements ?? []).map(\.parentID))
        let groups = definition.layout.filter { $0.kind != .part && (submitted.contains($0.id) || prior[$0.id] != $0.children) }
        var orders: [[String: Any]] = []
        for group in groups.prefix(6) {
            var children = group.children.prefix(12).map { id -> [String: String] in
                var row = ["nodeID": id]
                if let partID = definition.layout.first(where: { $0.id == id })?.partID,
                   let part = definition.parts.first(where: { $0.id == partID }) {
                    row["partID"] = partID
                    row["title"] = String(CompositionLabels.title(for: part, in: definition, types: types).prefix(80))
                }
                return row
            }
            while !children.isEmpty {
                let row: [String: Any] = ["parentID": group.id, "containerKind": group.kind.rawValue, "children": children,
                    "childCount": group.children.count, "partial": group.children.count > children.count]
                let expanded = orders + [row]
                if try JSONSerialization.data(withJSONObject: expanded).count <= 3_500 {
                    orders = expanded
                    break
                }
                children.removeLast()
            }
        }
        return (orders, orders.count < groups.count)
    }

    static func cardPosition(_ id: String, in definition: CompositionDefinition, types: [EntityType]) -> [String: String]? {
        guard let leaf = definition.layout.first(where: { $0.partID == id }),
              let parent = definition.layout.first(where: { $0.children.contains(leaf.id) }),
              let index = parent.children.firstIndex(of: leaf.id) else { return nil }
        func title(_ nodeID: String) -> String? {
            guard let id = definition.layout.first(where: { $0.id == nodeID })?.partID,
                  let part = definition.parts.first(where: { $0.id == id }) else { return nil }
            return String(CompositionLabels.title(for: part, in: definition, types: types).prefix(80))
        }
        var row = ["partID": id, "nodeID": leaf.id, "parentID": parent.id, "containerKind": parent.kind.rawValue]
        row["title"] = title(leaf.id)
        if index > 0 { row["previousCardTitle"] = title(parent.children[index - 1]) }
        if index < parent.children.count - 1 { row["nextCardTitle"] = title(parent.children[index + 1]) }
        return row
    }

    var isCardEdit: Bool {
        rootID == nil && parts == nil && sources == nil && layout == nil
            && removePartIDs == nil && removeSourceIDs == nil && removeNodeIDs == nil
    }

    init(partEdits: [PartEdit]?, placements: [Placement]?) {
        self.partEdits = partEdits; self.placements = placements
        parts = nil; sources = nil; layout = nil
        removePartIDs = nil; removeSourceIDs = nil; removeNodeIDs = nil; rootID = nil
        declaredPartGroups = []
    }

    func removingCardConflicts(_ conflicts: [[String: Any]]) -> (remaining: Self?, edits: [[String: String]], fieldCount: Int) {
        let blocked = Set(conflicts.compactMap { $0["path"] as? String })
        let prefix = "/compositionEdits/"
        var paths: [String] = [], fields: [String] = [], removed: [String] = []
        let keptParts = (partEdits ?? []).enumerated().compactMap { index, edit -> PartEdit? in
            let path = prefix + "partEdits/\(index)"
            let titlePath = path + "/title", anchorPath = path + "/" + edit.anchorField
            let title = blocked.contains(titlePath) ? nil : edit.title
            let anchor = blocked.contains(anchorPath) ? nil : edit.anchorPartID
            guard !blocked.contains(path + "/partID"), title != nil || anchor != nil else {
                removed.append(path); return nil
            }
            if edit.title != nil && title == nil { fields.append(titlePath) }
            if edit.anchorPartID != nil && anchor == nil { fields.append(anchorPath) }
            return PartEdit(partID: edit.partID, title: title, beforePartID: edit.beforePartID == nil ? nil : anchor,
                            afterPartID: edit.afterPartID == nil ? nil : anchor)
        }
        if partEdits != nil {
            paths += keptParts.isEmpty ? [prefix + "partEdits"] : fields + Array(removed.reversed())
        }
        removed = []
        let keptPlacements = (placements ?? []).enumerated().compactMap { index, placement -> Placement? in
            let path = prefix + "placements/\(index)"
            if blocked.contains(path) { removed.append(path); return nil }
            return placement
        }
        if placements != nil {
            paths += keptPlacements.isEmpty ? [prefix + "placements"] : Array(removed.reversed())
        }
        let count = keptPlacements.count + keptParts.reduce(0) { $0 + ($1.title == nil ? 0 : 1) + ($1.anchorPartID == nil ? 0 : 1) }
        let remaining = count == 0 ? nil : Self(partEdits: keptParts.isEmpty ? nil : keptParts,
                                                placements: keptPlacements.isEmpty ? nil : keptPlacements)
        return (remaining, paths.map { ["operation": "remove", "path": $0] }, count)
    }

    static var partEditsSchema: [String: Any] {
        let id = ReadingProposalSchemas.id
        return ReadingProposalSchemas.array(ReadingProposalSchemas.object([
            "partID": id,
            "title": ["type": "string", "maxLength": 400, "description": "改后的卡片名。"],
            "beforePartID": id.merging(["description": "移到同一容器中这张卡之前。"]) { _, new in new },
            "afterPartID": id.merging(["description": "移到同一容器中这张卡之后。"]) { _, new in new }
        ], required: ["partID"]), maximum: 24).merging([
            "minItems": 1, "description": "已有卡片改名或换位。只填partID和要改的字段，beforePartID与afterPartID任选其一。"
        ]) { _, new in new }
    }

    static var placementsSchema: [String: Any] {
        let id = ReadingProposalSchemas.id
        return ReadingProposalSchemas.array(ReadingProposalSchemas.object([
            "partID": id,
            "parentID": id.merging(["description": "元件放入的容器ID。可沿用现有根容器。"]) { _, new in new },
            "nodeID": id.merging(["description": "可省略，软件会沿用原元件节点或用新元件ID。显式填写时须是元件自己的节点ID。"]) { _, new in new },
            "afterNodeID": id.merging(["description": "在该父容器的这个子节点后插入。省略则放在末尾。"]) { _, new in new }
        ], required: ["partID", "parentID"]), maximum: 24)
    }

    static func schema(compact: Bool = false) -> [String: Any] {
        let fields = CompositionSchema.definition["properties"] as? [String: [String: Any]] ?? [:]
        let id = ReadingProposalSchemas.id
        func rows(_ key: String, _ note: String, briefFields: Set<String>) -> [String: Any] {
            guard var section = fields[key] else { return [:] }
            if compact, var items = section["items"] as? [String: Any],
               let properties = items["properties"] as? [String: [String: Any]] {
                items["properties"] = properties.filter { briefFields.contains($0.key) }
                items["additionalProperties"] = true
                section["items"] = items
            }
            section["description"] = note
            return section
        }
        return ReadingProposalSchemas.object([
            "partEdits": partEditsSchema,
            "parts": rows("parts", "只填写新增或需替换定义的元件。沿用原id则原位更新；选择组和时间组可省略，随主数据源。显式填写时必须与主源一致。没有布局位置的新元件用placements放入。", briefFields: ["id", "primitive", "sourceID", "title", "columns", "routeSourceID"]),
            "sources": rows("sources", "只填写新增或需替换的资料定义。不重复填写已有且可直接引用的sourceID。改选择组或时间组时，引用它为主源的元件会沿用新组；其他独立数据源仍按自己的定义。", briefFields: ["id", "collection", "scope", "selectionGroup", "timeGroup", "relation", "sort", "typeIDs", "includeSelected", "traversal"]),
            "layout": rows("layout", "只填写新增或需调整的节点。用于改变容器、底图、浮层或根；单纯加入一个元件用placements即可。", briefFields: ["id", "kind", "children", "partID", "presentation", "dock"]),
            "placements": placementsSchema,
            "removePartIDs": ReadingProposalSchemas.array(id, maximum: 24),
            "removeSourceIDs": ReadingProposalSchemas.array(id, maximum: 12),
            "removeNodeIDs": ReadingProposalSchemas.array(id, maximum: 48),
            "rootID": id
        ]).merging(["description": "修改同一工作台，只填本次改动。移除元件会同时取下它的布局位置；资料仍可从其他界面读取。多项一起核对后保存。"]) { _, new in new }
    }

    var argumentIssues: [[String: Any]] {
        var issues = [[String: Any]]()
        let sections = [("partEdits", partEdits?.map(\.partID), 24), ("parts", parts?.map(\.id), 24), ("sources", sources?.map(\.id), 12), ("layout", layout?.map(\.id), 48),
            ("placements", placements?.map(\.partID), 24), ("removePartIDs", removePartIDs, 24),
            ("removeSourceIDs", removeSourceIDs, 12), ("removeNodeIDs", removeNodeIDs, 48)]
        if rootID == nil, sections.allSatisfy({ $0.1?.isEmpty != false }) {
            issues.append(Self.issue("", "至少填写一项实际显示改动。"))
        }
        for (section, ids, limit) in sections {
            guard let ids else { continue }
            if ids.count > limit {
                issues.append(Self.issue("/" + section, "此区段一次最多填写\(limit)项。"))
            }
            var seen = Set<String>()
            for (index, id) in ids.prefix(limit).enumerated() where !CompositionRuntime.validIdentifier(id) || !seen.insert(id).inserted {
                let key = ["partEdits", "placements"].contains(section) ? "/partID" : section.hasPrefix("remove") ? "" : "/id"
                issues.append(Self.issue("/\(section)/\(index)" + key, "填写有效且互不重复的ID。"))
            }
        }
        for (index, edit) in (partEdits ?? []).prefix(24).enumerated() {
            let path = "/partEdits/\(index)"
            if edit.title == nil && edit.anchorPartID == nil {
                issues.append(Self.issue(path, "填写新标题或相邻元件ID。"))
            }
            if let title = edit.title, title.utf8.count > 400 {
                issues.append(Self.issue(path + "/title", "标题最多400字节。"))
            }
            if edit.beforePartID != nil && edit.afterPartID != nil {
                issues.append(Self.issue(path + "/afterPartID", "选择之前或之后，只填写一个位置。"))
            } else if let anchor = edit.anchorPartID, anchor == edit.partID || !CompositionRuntime.validIdentifier(anchor) {
                issues.append(Self.issue(path + "/" + edit.anchorField, "填写同一容器中另一张卡的实际元件ID。"))
            }
        }
        for (index, placement) in (placements ?? []).prefix(24).enumerated() {
            for (field, id) in [("parentID", placement.parentID), ("nodeID", placement.nodeID), ("afterNodeID", placement.afterNodeID)] {
                if let id, !CompositionRuntime.validIdentifier(id) {
                    issues.append(Self.issue("/placements/\(index)/\(field)", "填写实际布局节点ID。"))
                }
            }
        }
        if let rootID, !CompositionRuntime.validIdentifier(rootID) { issues.append(Self.issue("/rootID", "填写实际根节点ID。")) }
        return issues
    }

    func applying(to original: CompositionDefinition) throws -> CompositionDefinition {
        var issues = argumentIssues
        guard issues.isEmpty else { throw ReadingToolArgumentError(issues: Array(issues.prefix(32)), rawArguments: nil) }
        func updating<Row: Identifiable>(_ rows: [Row], with edits: [Row]?, removes: [String]?, key: String) -> [Row] where Row.ID == String {
            let old = Set(rows.map(\.id)), dropped = Set(removes ?? [])
            let updates = Dictionary((edits ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for (index, id) in (removes ?? []).enumerated() where !old.contains(id) || updates[id] != nil {
                issues.append(Self.issue("/\(key)/\(index)", "只能移除当前定义中的条目，同一批不要同时替换该条目。"))
            }
            return rows.filter { !dropped.contains($0.id) }.map { updates[$0.id] ?? $0 }
                + (edits ?? []).filter { !old.contains($0.id) }
        }
        var value = original
        value.sources = updating(original.sources, with: sources, removes: removeSourceIDs, key: "removeSourceIDs")
        value.parts = updating(original.parts, with: parts, removes: removePartIDs, key: "removePartIDs")
        value.layout = updating(original.layout, with: layout, removes: removeNodeIDs, key: "removeNodeIDs")
        value.rootID = rootID ?? original.rootID
        let droppedParts = Set(removePartIDs ?? [])
        let detachedNodes = Set((removeNodeIDs ?? []) + value.layout.compactMap { node in
            node.partID.map(droppedParts.contains) == true ? node.id : nil
        })
        value.layout.removeAll { detachedNodes.contains($0.id) }
        for index in value.layout.indices { value.layout[index].children.removeAll { detachedNodes.contains($0) } }
        let writtenParts = Set((parts ?? []).map(\.id))
        let writtenSources = Set((sources ?? []).map(\.id))
        let sourcesByID = Dictionary(value.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (index, part) in (parts ?? []).enumerated() {
            guard let source = sourcesByID[part.sourceID] else { continue }
            let explicit = declaredPartGroups[index]
            for (field, entered, expected) in [("selectionGroup", explicit.selectionGroup, source.selectionGroup),
                                               ("timeGroup", explicit.timeGroup, source.timeGroup)] {
                guard let entered, entered != expected else { continue }
                var issue = Self.issue("/parts/\(index)/" + field,
                    "元件和主源\(source.id)须使用同组。可移除此字段以继承主源，或按需要调整有关数据源的联动组。点相关清单中的一项可保留上游筛选，所选详情与原文也用同一选择组。")
                issue["currentValue"] = entered
                issue["expectedValue"] = expected
                issues.append(issue)
            }
        }
        for index in value.parts.indices {
            let part = value.parts[index]
            guard writtenParts.contains(part.id) || writtenSources.contains(part.sourceID),
                  let source = sourcesByID[part.sourceID] else { continue }
            value.parts[index].selectionGroup = source.selectionGroup
            value.parts[index].timeGroup = source.timeGroup
        }
        for (index, placement) in (placements ?? []).enumerated() {
            let path = "/placements/\(index)"
            guard value.parts.contains(where: { $0.id == placement.partID }) else {
                issues.append(Self.issue(path + "/partID", "这个元件尚未存在。沿用已知元件ID，或在本批parts中新增。")); continue
            }
            guard let parent = value.layout.firstIndex(where: { $0.id == placement.parentID && $0.kind != .part }) else {
                issues.append(Self.issue(path + "/parentID", "请选择实际容器（行、列、页签或浮层）；也可在本批layout中声明容器。")); continue
            }
            let previousNode = value.layout.first(where: { $0.partID == placement.partID })
            let nodeID = placement.nodeID ?? previousNode?.id ?? placement.partID
            guard nodeID != value.rootID, previousNode?.id == nodeID || previousNode == nil && !value.layout.contains(where: { $0.id == nodeID }),
                  !detachedNodes.contains(nodeID) else {
                let fallback = previousNode?.id ?? placement.partID
                let defaultAvailable = fallback != value.rootID && !detachedNodes.contains(fallback)
                    && (previousNode != nil || !value.layout.contains(where: { $0.id == fallback }))
                let reason = placement.nodeID != nil && defaultAvailable
                    ? "节点 \(nodeID) 已被占用或属于别处。删除这个可选字段可沿用元件节点 \(fallback)。"
                    : "节点 \(nodeID) 不可用于这个元件。已有元件沿用原节点，新元件请填写未占用的节点ID。"
                issues.append(Self.issue(path + "/nodeID", reason)); continue
            }
            if let after = placement.afterNodeID, after == nodeID || !value.layout[parent].children.contains(after) {
                issues.append(Self.issue(path + "/afterNodeID", "填写目标容器下的另一个子节点ID，或省略以追加。")); continue
            }
            if value.layout.contains(where: { $0.kind == .overlay && $0.children.first == nodeID }) {
                issues.append(Self.issue(path + "/partID", "这是浮层的底层画布。需同时指定新底层时，请明确修改layout的容器定义。"))
                continue
            }
            for row in value.layout.indices { value.layout[row].children.removeAll { $0 == nodeID } }
            let offset = placement.afterNodeID.flatMap { value.layout[parent].children.firstIndex(of: $0) }.map { $0 + 1 }
                ?? value.layout[parent].children.count
            value.layout[parent].children.insert(nodeID, at: offset)
            if previousNode == nil { value.layout.append(.init(id: nodeID, kind: .part, partID: placement.partID)) }
        }
        let originalIDs = Set(original.parts.map(\.id))
        for (index, edit) in (partEdits ?? []).enumerated() {
            let path = "/partEdits/\(index)"
            guard originalIDs.contains(edit.partID), let part = value.parts.firstIndex(where: { $0.id == edit.partID }) else {
                issues.append(Self.issue(path + "/partID", "请选择这份工作台当前已有的元件。")); continue
            }
            if let title = edit.title { value.parts[part].title = title }
            guard let anchor = edit.anchorPartID else { continue }
            guard let node = value.layout.first(where: { $0.partID == edit.partID }),
                  let sibling = value.layout.first(where: { $0.partID == anchor }),
                  let parent = value.layout.firstIndex(where: { $0.children.contains(node.id) && $0.children.contains(sibling.id) }),
                  value.layout[parent].kind != .overlay || ![node.id, sibling.id].contains(value.layout[parent].children.first ?? "") else {
                issues.append(Self.issue(path + "/" + edit.anchorField, "请选择同一容器里的另一张卡。跨容器用placements，调整底层画布用layout。"))
                continue
            }
            var children = value.layout[parent].children.filter { $0 != node.id }
            if let offset = children.firstIndex(of: sibling.id) {
                children.insert(node.id, at: offset + (edit.beforePartID == nil ? 1 : 0))
                value.layout[parent].children = children
            }
        }
        if !issues.isEmpty { throw ReadingToolArgumentError(issues: Array(issues.prefix(32)), rawArguments: nil) }
        return value
    }

    func refreshReads(viewID: String, in saved: CompositionDefinition) -> [[String: Any]] {
        let sources = (self.sources ?? []).map(\.id) + (self.parts ?? []).map(\.sourceID)
            + (self.parts ?? []).compactMap(\.routeSourceID) + (self.parts ?? []).flatMap { ($0.timelineTracks ?? []).map(\.sourceID) } + (removeSourceIDs ?? [])
        let quickParts = Set((partEdits ?? []).flatMap { [$0.partID, $0.anchorPartID].compactMap { $0 } })
        let leaves = saved.layout.filter { $0.partID.map(quickParts.contains) == true }.map(\.id)
        let quickNodes = leaves + saved.layout.filter { !$0.children.allSatisfy { !leaves.contains($0) } }.map(\.id)
        let parts = (self.parts ?? []).map(\.id) + (placements ?? []).map(\.partID) + (removePartIDs ?? []) + quickParts.sorted()
        let nodes = (layout ?? []).map(\.id) + (layout ?? []).flatMap(\.children) + (placements ?? []).map(\.parentID)
            + (placements ?? []).compactMap(\.afterNodeID) + (removeNodeIDs ?? []) + [rootID].compactMap { $0 } + quickNodes
        let targets = [("sources", sources, Set(saved.sources.map(\.id))), ("parts", parts, Set(saved.parts.map(\.id))),
                       ("layout", nodes, Set(saved.layout.map(\.id)))]
        let reads = ReadingComponentPatch.refreshReads(viewID: viewID, targets: targets.map { ($0.0, Set($0.1).intersection($0.2).sorted()) })
        return reads.isEmpty ? [["viewID": viewID, "section": "layout", "ids": [saved.rootID]]] : reads
    }

    private static func issue(_ path: String, _ reason: String) -> [String: Any] {
        ReadingComponentPatch.issue("/compositionEdits" + path, reason)
    }

    func argumentPath(section: String, id: String, field: String = "", in definition: CompositionDefinition) -> String? {
        let ids = ["sources": (sources ?? []).map(\.id), "parts": (parts ?? []).map(\.id), "layout": (layout ?? []).map(\.id)]
        if let index = ids[section]?.firstIndex(of: id) { return "/compositionEdits/\(section)/\(index)" + field }
        if let index = (partEdits ?? []).firstIndex(where: { edit in
            if section == "parts" { return edit.partID == id }
            guard section == "layout", edit.anchorPartID != nil,
                  let leaf = definition.layout.first(where: { $0.partID == edit.partID }) else { return false }
            return leaf.id == id || definition.layout.contains { $0.id == id && $0.children.contains(leaf.id) }
        }) {
            return "/compositionEdits/partEdits/\(index)" + (section == "parts" && field == "/title" ? field : "")
        }
        let removed: [String: (String, [String])] = ["sources": ("removeSourceIDs", removeSourceIDs ?? []),
            "parts": ("removePartIDs", removePartIDs ?? []), "layout": ("removeNodeIDs", removeNodeIDs ?? [])]
        if let (key, keys) = removed[section], let index = keys.firstIndex(of: id) { return "/compositionEdits/\(key)/\(index)" }
        if let index = (placements ?? []).firstIndex(where: { placement in
            if section == "parts" { return placement.partID == id }
            guard section == "layout" else { return false }
            if placement.parentID == id { return true }
            guard let leaf = definition.layout.first(where: { $0.partID == placement.partID }) else { return false }
            return leaf.id == id || (field.hasPrefix("/children") &&
                definition.layout.contains { $0.id == id && $0.children.contains(leaf.id) })
        }) { return "/compositionEdits/placements/\(index)" }
        return nil
    }

    func remap(_ error: ReadingCompositionError, definition: CompositionDefinition, prior: CompositionDefinition? = nil,
               types: [EntityType] = []) -> ReadingToolArgumentError {
        let ids = ["sources": definition.sources.map(\.id), "parts": definition.parts.map(\.id), "layout": definition.layout.map(\.id)]
        let issues = error.issues.map { issue -> [String: Any] in
            let tokens = issue.path.split(whereSeparator: { "[] .".contains($0) }).map(String.init)
            var row: [String: Any] = ["kind": "component_constraint", "pathBase": "saved_composition", "path": issue.path, "reason": issue.reason]
            var target: String?
            if tokens == ["rootID"], rootID != nil { target = "/compositionEdits/rootID" }
            if tokens.count >= 2, let list = ids[tokens[0]], let index = Int(tokens[1]), list.indices.contains(index) {
                let field = tokens.dropFirst(2).reduce("") { $0 + "/" + $1 }
                target = argumentPath(section: tokens[0], id: list[index], field: field, in: definition)
                if target == nil, tokens[0] == "layout", field.hasPrefix("/children"), let prior {
                    target = argumentPath(section: "layout", id: list[index], field: field, in: prior)
                }
            }
            if target == nil, let id = issue.tablePartID, let index = parts?.firstIndex(where: { $0.id == id }),
               let part = parts?[index], let source = definition.sources.first(where: { $0.id == part.sourceID }) {
                let path = "/compositionEdits/parts/\(index)/sourceID"
                target = path
                row["kind"] = "component_table_binding"
                row["definitionPath"] = issue.path
                row["sourceID"] = source.id
                row["reason"] = "这张表的sourceID指向未限定类型的来源。表格可用一个类型，或列出多个类型且仅用共用列。原清单可继续使用原来源。"
                let fields = Set((part.columns ?? []).map(\.field))
                let matching = types.filter { type in
                    guard source.collection == .objects, source.typeIDs.isEmpty || source.typeIDs.contains(type.id) else { return false }
                    var typed = source; typed.typeIDs = [type.id]
                    return CompositionRuntime.tableFields(for: typed, types: [type]).map { fields.isSubset(of: $0) } == true
                }
                row["compatibleTypeIDs"] = matching.prefix(8).map(\.id)
                if matching.count == 1, let type = matching.first,
                   let variant = ReadingComponentDeclaration.typedTableSource(source, typeIDs: [type.id], in: definition) {
                    var edits: [[String: Any]] = [["operation": "set", "path": path, "value": variant.source.id]]
                    if !variant.exists, let encoded = try? JSONEncoder().encode(variant.source),
                       let value = try? JSONSerialization.jsonObject(with: encoded) {
                        if sources == nil { edits.append(["operation": "set", "path": "/compositionEdits/sources", "value": [value]]) }
                        else { edits.append(["operation": "set", "path": "/compositionEdits/sources/-", "value": value]) }
                    }
                    if variant.exists || edits.count == 2 { row["suggestedEdits"] = edits }
                }
            }
            if let target { row["path"] = target; row["pathBase"] = "tool_arguments" }
            row["currentValue"] = issue.currentValue; row["expectedValue"] = issue.expectedValue
            return row
        }
        return ReadingToolArgumentError(issues: issues, rawArguments: nil)
    }
}
