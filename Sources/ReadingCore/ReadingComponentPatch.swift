import Foundation

/// Partial display edits are merged with the current stored definition. An
/// omitted field is untouched and a null setting returns a card to its default.
public struct ReadingComponentPatch: Sendable {
    struct Setting<Value: Codable & Sendable>: Codable, Sendable {
        let value: Value?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            value = container.decodeNil() ? nil : try container.decode(Value.self)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            if let value { try container.encode(value) }
            else { try container.encodeNil() }
        }
    }

    public struct LayoutEdit: Codable, Sendable {
        let nodeID: String
        let fraction: Setting<Double>?
        let preferredHeight: Setting<Double>?
        let dock: Setting<String>?

        private enum CodingKeys: CodingKey { case nodeID, fraction, preferredHeight, dock }

        fileprivate init(nodeID: String, fraction: Setting<Double>?, preferredHeight: Setting<Double>?, dock: Setting<String>?) {
            self.nodeID = nodeID
            self.fraction = fraction
            self.preferredHeight = preferredHeight
            self.dock = dock
        }

        var fieldNames: [String] {
            [fraction == nil ? nil : "fraction", preferredHeight == nil ? nil : "preferredHeight", dock == nil ? nil : "dock"]
                .compactMap { $0 }
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            nodeID = try c.decode(String.self, forKey: .nodeID)
            fraction = c.contains(.fraction) ? try c.decode(Setting<Double>.self, forKey: .fraction) : nil
            preferredHeight = c.contains(.preferredHeight) ? try c.decode(Setting<Double>.self, forKey: .preferredHeight) : nil
            dock = c.contains(.dock) ? try c.decode(Setting<String>.self, forKey: .dock) : nil
        }
    }

    public struct BindingEdit: Codable, Sendable {
        let partID: String
        let sourceID: String?
        let routeSourceID: Setting<String>?

        private enum CodingKeys: CodingKey { case partID, sourceID, routeSourceID }

        fileprivate init(partID: String, sourceID: String?, routeSourceID: Setting<String>?) {
            self.partID = partID
            self.sourceID = sourceID
            self.routeSourceID = routeSourceID
        }

        var fieldNames: [String] {
            [sourceID == nil ? nil : "sourceID", routeSourceID == nil ? nil : "routeSourceID"].compactMap { $0 }
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            partID = try c.decode(String.self, forKey: .partID)
            sourceID = c.contains(.sourceID) ? try c.decode(String.self, forKey: .sourceID) : nil
            routeSourceID = c.contains(.routeSourceID) ? try c.decode(Setting<String>.self, forKey: .routeSourceID) : nil
        }
    }

    let layout: [LayoutEdit]?
    let bindings: [BindingEdit]?

    /// A rejected write stays atomic. These removals describe a possible
    /// retry against the original draft and are never executed on rejection.
    func removingConflicts(_ conflicts: [[String: Any]]) -> (patch: Self?, edits: [[String: String]], fieldCount: Int) {
        let blocked = Set(conflicts.compactMap { $0["path"] as? String })
        var edits: [[String: String]] = []
        func remove(_ path: String) { edits.append(["operation": "remove", "path": path]) }
        func remaining<Row>(_ rows: [Row]?, section: String, idField: String, fields: KeyPath<Row, [String]>,
                            retaining: (Row, Set<String>) -> Row) -> [Row]? {
            guard let rows else { return nil }
            var kept: [Row] = [], emptyRows: [String] = []
            var fieldsToRemove: [String] = []
            for (index, row) in rows.enumerated() {
                let path = "/\(section)/\(index)"
                let names = row[keyPath: fields]
                let included = Set(names.filter { !blocked.contains(path + "/" + $0) })
                if blocked.contains(path + "/" + idField) || included.isEmpty { emptyRows.append(path) }
                else {
                    kept.append(retaining(row, included))
                    fieldsToRemove += names.filter { !included.contains($0) }.map { path + "/" + $0 }
                }
            }
            if kept.isEmpty { remove("/" + section); return nil }
            fieldsToRemove.forEach(remove)
            emptyRows.reversed().forEach(remove)
            return kept
        }
        let sizes = remaining(layout, section: "layoutEdits", idField: "nodeID", fields: \.fieldNames) { row, fields in
            LayoutEdit(nodeID: row.nodeID, fraction: fields.contains("fraction") ? row.fraction : nil,
                       preferredHeight: fields.contains("preferredHeight") ? row.preferredHeight : nil,
                       dock: fields.contains("dock") ? row.dock : nil)
        }
        let sources = remaining(bindings, section: "bindingEdits", idField: "partID", fields: \.fieldNames) { row, fields in
            BindingEdit(partID: row.partID, sourceID: fields.contains("sourceID") ? row.sourceID : nil,
                        routeSourceID: fields.contains("routeSourceID") ? row.routeSourceID : nil)
        }
        let count = (sizes ?? []).reduce(0) { $0 + $1.fieldNames.count } + (sources ?? []).reduce(0) { $0 + $1.fieldNames.count }
        return (count > 0 ? Self(layout: sizes, bindings: sources) : nil, edits, count)
    }

    static var layoutSchema: [String: Any] {
        let properties = CompositionSchema.layoutNode["properties"] as? [String: [String: Any]] ?? [:]
        let settings: [String: Any] = properties.filter { ["fraction", "preferredHeight", "dock"].contains($0.key) }
            .mapValues { ["anyOf": [$0, ["type": "null"]]] }
        return ReadingProposalSchemas.array(ReadingProposalSchemas.object(
            settings.merging(["nodeID": ReadingProposalSchemas.id]) { _, id in id }, required: ["nodeID"]),
            maximum: 48).merging(["minItems": 1, "description": "只填已有layout.id及需改的字段。fraction为布局比例，浮卡用它设宽度，preferredHeight为浮卡点数，dock为默认停靠。null恢复该字段默认值，省略则保留。"]) { _, note in note }
    }

    static var bindingSchema: [String: Any] {
        ReadingProposalSchemas.array(ReadingProposalSchemas.object([
            "partID": ReadingProposalSchemas.id,
            "sourceID": ReadingProposalSchemas.id,
            "routeSourceID": ["anyOf": [ReadingProposalSchemas.id, ["type": "null"]], "description": "仅地图的独立路线源。null恢复随主源取路线。"]
        ], required: ["partID"]), maximum: 24).merging(
            ["minItems": 1, "description": "让已有元件引用已有兼容数据源。主源的选择组与时间组会一同继承。新增数据源、改树或增删元件时用完整composition。"]) { _, note in note }
    }

    static func issue(_ path: String, _ reason: String) -> [String: Any] {
        ["kind": "component_patch", "pathBase": "tool_arguments", "path": path, "reason": reason]
    }

    var argumentIssues: [[String: Any]] {
        var issues: [[String: Any]] = []
        func check(_ id: String, path: String, seen: inout Set<String>) {
            if !CompositionRuntime.validIdentifier(id) { issues.append(Self.issue(path, "请用回执里的完整已有ID。")) }
            else if !seen.insert(id).inserted { issues.append(Self.issue(path, "同一目标只填写一次，可把它的字段合并到同一项。")) }
        }
        if let layout {
            if !(1...48).contains(layout.count) { issues.append(Self.issue("/layoutEdits", "填写1至48项要改的布局节点。")) }
            var seen = Set<String>()
            for (index, edit) in layout.prefix(48).enumerated() {
                let path = "/layoutEdits/\(index)"
                check(edit.nodeID, path: path + "/nodeID", seen: &seen)
                if edit.fraction == nil && edit.preferredHeight == nil && edit.dock == nil {
                    issues.append(Self.issue(path, "填写至少一个要改的宽度、高度或停靠字段。"))
                }
                if let value = edit.fraction?.value, !(0.1...1).contains(value) {
                    issues.append(Self.issue(path + "/fraction", "横排权重须为0.1至1，浮卡宽度须为0.1至0.9；65%写作0.65。"))
                }
                if let value = edit.preferredHeight?.value, !(120...640).contains(value) {
                    issues.append(Self.issue(path + "/preferredHeight", "浮卡高度须为120至640点，null表示按内容定高。"))
                }
                if let value = edit.dock?.value, FloatingPanelDock(rawValue: value) == nil {
                    issues.append(Self.issue(path + "/dock", "沿用已声明的停靠位置：" + FloatingPanelDock.allCases.map(\.rawValue).joined(separator: "、") + "。"))
                }
            }
        }
        if let bindings {
            if !(1...24).contains(bindings.count) { issues.append(Self.issue("/bindingEdits", "填写1至24项要改的元件绑定。")) }
            var seen = Set<String>()
            for (index, edit) in bindings.prefix(24).enumerated() {
                let path = "/bindingEdits/\(index)"
                check(edit.partID, path: path + "/partID", seen: &seen)
                if edit.sourceID == nil && edit.routeSourceID == nil {
                    issues.append(Self.issue(path, "填写要改的主数据源或地图路线源。"))
                }
                for (key, id) in [("sourceID", edit.sourceID), ("routeSourceID", edit.routeSourceID?.value)] {
                    if let id, !CompositionRuntime.validIdentifier(id) {
                        issues.append(Self.issue(path + "/" + key, "请用回执中的已有数据源ID。"))
                    }
                }
            }
        }
        return issues
    }

    func applying(to original: CompositionDefinition) throws -> CompositionDefinition {
        var value = original
        var issues = argumentIssues
        if !issues.isEmpty { throw ReadingToolArgumentError(issues: Array(issues.prefix(32)), rawArguments: nil) }
        let sources = Dictionary(value.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (position, edit) in (layout ?? []).enumerated() {
            let path = "/layoutEdits/\(position)"
            guard let index = value.layout.firstIndex(where: { $0.id == edit.nodeID }) else {
                issues.append(Self.issue(path + "/nodeID", "这个节点在当前布局中找不到，请读取同一工作台的layout区段。"))
                continue
            }
            if let setting = edit.fraction {
                let floating = value.layout.contains { $0.kind == .overlay && $0.children.dropFirst().contains(edit.nodeID) }
                if floating, let fraction = setting.value, fraction > 0.9 {
                    issues.append(Self.issue(path + "/fraction", "浮卡宽度比例须为0.1至0.9；填null可恢复默认宽度。"))
                } else { value.layout[index].fraction = setting.value }
            }
            if let setting = edit.preferredHeight { value.layout[index].preferredHeight = setting.value }
            if let setting = edit.dock { value.layout[index].dock = setting.value.flatMap(FloatingPanelDock.init(rawValue:)) }
        }
        for (position, edit) in (bindings ?? []).enumerated() {
            let path = "/bindingEdits/\(position)"
            guard let index = value.parts.firstIndex(where: { $0.id == edit.partID }) else {
                issues.append(Self.issue(path + "/partID", "这个元件在当前工作台中找不到，请读取parts区段。"))
                continue
            }
            if let id = edit.sourceID {
                if let source = sources[id] {
                    value.parts[index].sourceID = id
                    value.parts[index].selectionGroup = source.selectionGroup
                    value.parts[index].timeGroup = source.timeGroup
                } else { issues.append(Self.issue(path + "/sourceID", "当前工作台没有此数据源。先读取sources，新增数据源用完整composition。")) }
            }
            if let setting = edit.routeSourceID {
                if value.parts[index].primitive != .map || (setting.value != nil && setting.value.flatMap { sources[$0]?.collection } != .relations) {
                    issues.append(Self.issue(path + "/routeSourceID", "路线源仅用于地图，请使用本工作台已有的relations数据源，或填null恢复默认。"))
                } else { value.parts[index].routeSourceID = setting.value }
            }
        }
        if !issues.isEmpty { throw ReadingToolArgumentError(issues: Array(issues.prefix(32)), rawArguments: nil) }
        return value
    }

    func refreshReads(viewID: String) -> [[String: Any]] {
        let edits = bindings ?? []
        let ids = [("layout", (layout ?? []).map(\.nodeID)), ("parts", edits.map(\.partID)),
                   ("sources", Array(Set(edits.compactMap(\.sourceID) + edits.compactMap { $0.routeSourceID?.value })).sorted())]
        return Self.refreshReads(viewID: viewID, targets: ids)
    }

    static func refreshReads(viewID: String, targets: [(String, [String])]) -> [[String: Any]] {
        targets.filter { !$0.1.isEmpty }.map { section, targets in
            var read: [String: Any] = ["viewID": viewID, "section": section]
            if targets.count <= ReadingComponentDirectoryRequest.maximumPageSize { read["ids"] = targets }
            return read
        }
    }

    public func targetPartIDs(in definition: CompositionDefinition) -> Set<String> {
        Set((bindings ?? []).map(\.partID) + (layout ?? []).flatMap { definition.parts(inLayout: $0.nodeID).map(\.id) })
    }

    public func savedFields(in definition: CompositionDefinition, previous: CompositionDefinition? = nil,
                            types: [EntityType] = []) throws -> [String: Any] {
        func settings(_ node: CompositionLayoutNode) -> [String: Any] {
            ["fraction": node.fraction as Any? ?? NSNull(), "preferredHeight": node.preferredHeight as Any? ?? NSNull(),
             "dock": node.dock?.rawValue as Any? ?? NSNull()]
        }
        func title(_ part: CompositionPart) -> String {
            String(CompositionLabels.title(for: part, in: definition, types: types).prefix(60))
        }
        let nodes = (layout ?? []).compactMap { edit -> [String: Any]? in
            guard let node = definition.layout.first(where: { $0.id == edit.nodeID }) else { return nil }
            var row = settings(node)
            row["nodeID"] = node.id; row["partID"] = node.partID
            row["panels"] = definition.parts(inLayout: node.id).prefix(6).map(title)
            if let old = previous?.layout.first(where: { $0.id == node.id }) { row["before"] = settings(old) }
            return row
        }
        let parts = (bindings ?? []).compactMap { edit -> [String: Any]? in
            guard let part = definition.parts.first(where: { $0.id == edit.partID }) else { return nil }
            let peers = definition.parts.filter { $0.id != part.id && $0.sourceID == part.sourceID }.sorted {
                if ($0.primitive == .timeline) != ($1.primitive == .timeline) { return $0.primitive == .timeline }
                return $0.id < $1.id
            }
            var row: [String: Any] = ["partID": part.id, "title": title(part), "sourceID": part.sourceID,
                "routeSourceID": part.routeSourceID as Any? ?? NSNull(), "selectionGroup": part.selectionGroup, "timeGroup": part.timeGroup,
                "sameSourcePanels": peers.prefix(6).map(title), "sameSourcePanelsPartial": peers.count > 6]
            if let source = definition.sources.first(where: { $0.id == part.sourceID }) {
                row["collection"] = source.collection.rawValue; row["relation"] = source.relation.rawValue
            }
            if let old = previous?.parts.first(where: { $0.id == part.id }) { row["previousSourceID"] = old.sourceID }
            return row
        }
        var result: [String: Any] = ["layout": Array(nodes.prefix(8)), "bindings": Array(parts.prefix(8)),
            "layoutCount": nodes.count, "bindingCount": parts.count, "partial": nodes.count > 8 || parts.count > 8,
            "basis": "canonical_display_settings"]
        for key in ["bindings", "layout"] {
            while try JSONSerialization.data(withJSONObject: result).count > 3_000, var rows = result[key] as? [[String: Any]], !rows.isEmpty {
                rows.removeLast(); result[key] = rows; result["partial"] = true
            }
        }
        return result
    }

    func remap(_ error: ReadingCompositionError, prior: CompositionDefinition) -> ReadingToolArgumentError {
        let issues = error.issues.map { issue -> [String: Any] in
            let path = issue.path
            if let (row, _) = (layout ?? []).enumerated().first(where: { _, edit in
                guard let index = prior.layout.firstIndex(where: { $0.id == edit.nodeID }) else { return false }
                return path.hasPrefix("layout[\(index)].")
            }) {
                let field = String(path.split(separator: ".").last ?? "")
                if ["fraction", "preferredHeight", "dock"].contains(field) {
                    return Self.issue("/layoutEdits/\(row)/" + field, issue.reason)
                }
            }
            if let (row, edit) = (bindings ?? []).enumerated().first(where: { _, edit in
                guard let index = prior.parts.firstIndex(where: { $0.id == edit.partID }) else { return false }
                return path.hasPrefix("parts[\(index)].")
            }) {
                let field = edit.routeSourceID != nil && (path.hasSuffix(".routeSourceID") || edit.sourceID == nil)
                    ? "routeSourceID" : "sourceID"
                return Self.issue("/bindingEdits/\(row)/" + field, issue.reason)
            }
            if let source = prior.sources.enumerated().first(where: { index, _ in path == "sources[\(index)]" })?.element,
               let (row, edit) = (bindings ?? []).enumerated().first(where: { _, edit in
                   guard let part = prior.parts.first(where: { $0.id == edit.partID }) else { return false }
                   return (edit.sourceID != nil && part.sourceID == source.id) || (edit.routeSourceID != nil && part.routeSourceID == source.id)
               }) {
                let part = prior.parts.first { $0.id == edit.partID }
                let field = edit.sourceID != nil && part?.sourceID == source.id ? "sourceID" : "routeSourceID"
                return Self.issue("/bindingEdits/\(row)/" + field,
                                  "改绑后旧数据源没有元件使用。可用完整composition明确移除旧数据源，或保留仍使用它的元件。")
            }
            return ["kind": "component_constraint", "pathBase": "saved_composition", "path": path, "reason": issue.reason]
        }
        return ReadingToolArgumentError(issues: Array(issues.prefix(32)), rawArguments: nil)
    }
}
