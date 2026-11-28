import Foundation

/// Local to one question. Reading a newer directory page does not turn a
/// reader's intervening edit into permission to overwrite it.
public struct ReadingComponentEditProtection: Sendable {
    private struct Field: Hashable, Sendable {
        let section: String
        let id: String
        let name: String

        init(_ section: String, _ id: String, _ name: String) {
            self.section = section
            self.id = id
            self.name = name
        }
    }

    private enum Value: Equatable, Sendable {
        case absent, text(String), number(Double)

        init(_ text: String?) { self = text.map(Self.text) ?? .absent }
        init(_ number: Double?) { self = number.map(Self.number) ?? .absent }

        var wire: Any {
            switch self {
            case .absent: NSNull()
            case .text(let text): text
            case .number(let number): number
            }
        }
    }

    private var seen: [Field: Value]
    private var protected: [Field: Value] = [:]
    private var protectedReorders: Set<String> = []
    private var observations: [ViewDefinition] = []
    private let viewID: String
    private let initial: ViewDefinition

    public init(_ view: ViewDefinition) {
        viewID = view.id
        var baseline = view
        baseline.previousLayout = nil
        initial = baseline
        seen = Self.fields(view)
    }

    /// Keep recent canonical directory observations for this question. They
    /// identify a revision the model could use without resetting protection.
    public mutating func observeDirectory(_ view: ViewDefinition) {
        guard view.id == viewID, view.composition != nil else { return }
        var observation = view
        observation.previousLayout = nil
        guard observation != initial else { return }
        observations.removeAll { $0 == observation }
        observations.append(observation)
        if observations.count > 4 { observations.removeFirst() }
    }

    func observedBase(_ revision: String) throws -> ViewDefinition? {
        try ([initial] + observations).first { try ReadingComponentLayout.revision($0) == revision }
    }

    private static func fields(_ view: ViewDefinition) -> [Field: Value] {
        guard let definition = view.composition else { return [:] }
        var values: [Field: Value] = [:]
        let parents = Dictionary(definition.layout.flatMap { parent in parent.children.enumerated().map { index, child in
            let role = parent.kind == .overlay && index == 0 ? "background" : parent.kind.rawValue
            return (child, (parent.id, role))
        } }, uniquingKeysWith: { first, _ in first })
        let nodes = Dictionary(definition.layout.compactMap { node in node.partID.map { ($0, node.id) } },
                               uniquingKeysWith: { first, _ in first })
        func position(_ id: String) -> String {
            var current = id, path: [String] = []
            while path.count < 7, let (parent, role) = parents[current] {
                path.append("\(parent)/\(role)")
                current = parent
            }
            return path.joined(separator: "/")
        }
        for node in definition.layout {
            let role = node.presentation?.rawValue ?? ""
            values[.init("layout", node.id, "position")] = .text(node.kind.rawValue + "/" + (node.partID ?? "") + "/" + role + "/" + position(node.id))
            values[.init("layout", node.id, "fraction")] = .init(node.fraction)
            values[.init("layout", node.id, "preferredHeight")] = .init(node.preferredHeight)
            values[.init("layout", node.id, "dock")] = .init(node.dock?.rawValue)
            if node.kind != .part {
                values[.init("layout", node.id, "children")] = .text(node.children.joined(separator: "/"))
            }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        for part in definition.parts {
            let node = nodes[part.id] ?? ""
            values[.init("parts", part.id, "position")] = .text(part.primitive.rawValue + "/" + node + "/" + position(node))
            values[.init("parts", part.id, "title")] = .text(part.title)
            values[.init("parts", part.id, "sourceID")] = .text(part.sourceID)
            values[.init("parts", part.id, "routeSourceID")] = .init(part.routeSourceID)
            values[.init("parts", part.id, "selectionGroup")] = .text(part.selectionGroup)
            values[.init("parts", part.id, "timeGroup")] = .text(part.timeGroup)
            var appearance = part
            appearance.title = ""
            appearance.sourceID = ""; appearance.routeSourceID = nil
            appearance.selectionGroup = ""; appearance.timeGroup = ""
            if let data = try? encoder.encode(appearance), let digest = try? BookImporter.sha256(data) {
                values[.init("parts", part.id, "displayDefinition")] = .text(digest)
            }
        }
        for source in definition.sources {
            if let data = try? encoder.encode(source), let digest = try? BookImporter.sha256(data) {
                values[.init("sources", source.id, "definition")] = .text(digest)
            }
        }
        return values
    }

    private func prior(_ field: Field, now: [Field: Value]) -> Value? {
        if let value = protected[field] { return value }
        guard let old = seen[field] else { return nil }
        return old == (now[field] ?? .absent) ? nil : old
    }

    private func title(for field: Field, in view: ViewDefinition, types: [EntityType]) -> String {
        for definition in [view.composition, initial.composition].compactMap({ $0 }) {
            let part = field.section == "parts" ? definition.parts.first { $0.id == field.id }
                : (field.section == "layout" ? definition.parts(inLayout: field.id).first : nil)
            if let part { return String(CompositionLabels.title(for: part, in: definition, types: types).prefix(60)) }
        }
        return view.title
    }

    private func issue(path: String, field: Field, now: [Field: Value], proposed: Value,
                       view: ViewDefinition, types: [EntityType], reordered: Bool = false) -> [String: Any]? {
        guard let before = prior(field, now: now) ?? (reordered ? seen[field] : nil),
              reordered || (now[field] ?? .absent) != proposed else { return nil }
        let name = title(for: field, in: view, types: types)
        let labels = ["fraction": "比例", "preferredHeight": "高度", "dock": "停靠位置", "children": "卡片排列", "sourceID": "数据源", "title": "名称",
                      "routeSourceID": "路线资料", "selectionGroup": "选择联动", "timeGroup": "时间联动"]
        let target = ["layout", "parts"].contains(field.section) && field.name == "position"
        let missing = now[field] == nil
        let topic = "在本次问题提交后" + (target ? (missing ? "已移除或重新编号" : "已移到另一布局位置")
            : (labels[field.name] ?? "资料定义") + "有新的保存值")
        var result: [String: Any] = ["kind": "component_reader_conflict", "pathBase": "tool_arguments", "path": path,
            "viewID": view.id,
            "targetID": field.id, "targetName": name, "field": field.name, "readerMessage": "「\(name)」\(topic)，已保留。",
            "readerChangeTiming": "after_question_started",
            "status": target ? (missing ? "target_missing" : "target_moved") : "reader_value_kept",
            "reason": "「\(name)」\(topic)。读者的保存结果优先，当前草稿尚未执行。可保留草稿中其余不冲突的字段继续；如要改这个值，请由读者另提明确要求。"]
        if !target, field.section != "sources", field.name != "displayDefinition" {
            result["originalValue"] = before.wire
            result["currentValue"] = (now[field] ?? .absent).wire
            result["requestedValue"] = proposed.wire
        }
        return result
    }

    private static func reordered(_ id: String, in parent: CompositionLayoutNode, since fields: [Field: Value]) -> Bool {
        guard case let .text(value) = fields[.init("layout", parent.id, "children")],
              let currentIndex = parent.children.firstIndex(of: id) else { return false }
        let siblings = value.split(separator: "/").map(String.init)
        guard let previousIndex = siblings.firstIndex(of: id) else { return false }
        let oldSide = Set(siblings.prefix(previousIndex)).intersection(parent.children)
        let newSide = Set(parent.children.prefix(currentIndex)).intersection(siblings)
        return oldSide != newSide
    }

    func issues(for edits: ReadingCompositionEdits, current view: ViewDefinition, types: [EntityType]) -> [[String: Any]] {
        guard view.id == viewID, let definition = view.composition else { return [] }
        let now = Self.fields(view)
        var output: [[String: Any]] = []
        func check(_ field: Field, at path: String, proposed: Value, reordered: Bool = false) {
            guard var row = issue(path: "/compositionEdits/" + path, field: field, now: now, proposed: proposed,
                                  view: view, types: types, reordered: reordered) else { return }
            if field.name == "position" {
                row["readerPosition"] = ReadingCompositionEdits.cardPosition(field.id, in: definition, types: types)
            }
            output.append(row)
        }
        func checkMove(_ id: String, at path: String, node: CompositionLayoutNode?, parent: CompositionLayoutNode?, alreadyPlaced: Bool) {
            guard !alreadyPlaced else { return }
            let position = Field("parts", id, "position")
            let reordered = protectedReorders.contains(id) || (node.flatMap { node in
                parent.map { Self.reordered(node.id, in: $0, since: seen) }
            } == true)
            if let old = prior(position, now: now) ?? seen[position] {
                check(position, at: path, proposed: old, reordered: reordered)
            }
        }
        for (index, edit) in (edits.partEdits ?? []).enumerated() {
            let path = "partEdits/\(index)"
            let position = Field("parts", edit.partID, "position")
            if now[position] == nil, let old = seen[position] ?? protected[position] {
                check(position, at: path + "/partID", proposed: old)
                continue
            }
            if let title = edit.title { check(.init("parts", edit.partID, "title"), at: path + "/title", proposed: .text(title)) }
            guard let anchor = edit.anchorPartID else { continue }
            let leaf = definition.layout.first { $0.partID == edit.partID }
            let parent = leaf.flatMap { node in definition.layout.first { $0.children.contains(node.id) } }
            let neighbor = definition.layout.first { $0.partID == anchor }
            var alreadyPlaced = false
            if let leaf, let parent, let neighbor, let index = parent.children.firstIndex(of: leaf.id) {
                let adjacent = index + (edit.beforePartID == nil ? -1 : 1)
                alreadyPlaced = parent.children.indices.contains(adjacent) && parent.children[adjacent] == neighbor.id
            }
            checkMove(edit.partID, at: path + "/" + edit.anchorField, node: leaf, parent: parent, alreadyPlaced: alreadyPlaced)
        }
        for (index, placement) in (edits.placements ?? []).enumerated() {
            let leaf = definition.layout.first { $0.partID == placement.partID }
            let parent = leaf.flatMap { node in definition.layout.first { $0.children.contains(node.id) } }
            let alreadyPlaced = if let leaf, let parent, parent.id == placement.parentID,
                                    let index = parent.children.firstIndex(of: leaf.id) {
                if let after = placement.afterNodeID { index > 0 && parent.children[index - 1] == after }
                else { index == parent.children.count - 1 }
            } else { false }
            checkMove(placement.partID, at: "placements/\(index)", node: leaf, parent: parent, alreadyPlaced: alreadyPlaced)
        }
        return output
    }

    /// A position names an existing card, container and optionally an anchor.
    /// Width, bindings and unrelated children can change without invalidating it.
    func staleCardReads(_ edits: ReadingCompositionEdits, base: ViewDefinition, current view: ViewDefinition) -> [[String: Any]] {
        guard let before = base.composition, let after = view.composition else { return [] }
        let old = Self.fields(base), now = Self.fields(view)
        var parts = Set<String>(), layout = Set<String>()
        func changed(_ section: String, _ id: String, field: String = "position") -> Bool {
            let key = Field(section, id, field)
            return old[key] != now[key]
        }
        func readAnchor(_ id: String) {
            layout.insert(id)
            for definition in [before, after] {
                if let parent = definition.layout.first(where: { $0.children.contains(id) }) { layout.insert(parent.id) }
            }
        }
        for edit in edits.partEdits ?? [] {
            if let title = edit.title {
                let key = Field("parts", edit.partID, "title")
                let originalKind = before.parts.first { $0.id == edit.partID }?.primitive
                let currentKind = after.parts.first { $0.id == edit.partID }?.primitive
                if originalKind != currentKind || (old[key] != now[key] && now[key] != .text(title)) { parts.insert(edit.partID) }
            }
            guard let anchor = edit.anchorPartID else { continue }
            for id in [edit.partID, anchor] where changed("parts", id) {
                parts.insert(id)
                for definition in [before, after] {
                    if let leaf = definition.layout.first(where: { $0.partID == id }) { readAnchor(leaf.id) }
                }
            }
        }
        for placement in edits.placements ?? [] {
            if changed("parts", placement.partID) { parts.insert(placement.partID) }
            if changed("layout", placement.parentID) { layout.insert(placement.parentID) }
            if let anchor = placement.afterNodeID, changed("layout", anchor) {
                readAnchor(anchor)
                layout.insert(placement.parentID)
            }
        }
        let limit = ReadingComponentDirectoryRequest.maximumPageSize
        let targets = [("parts", parts.sorted()), ("layout", layout.sorted())].flatMap { section, ids in
            stride(from: 0, to: ids.count, by: limit).map { (section, Array(ids[$0..<min($0 + limit, ids.count)])) }
        }
        return ReadingComponentPatch.refreshReads(viewID: view.id, targets: targets)
    }

    func issues(for patch: ReadingComponentPatch, current view: ViewDefinition, types: [EntityType]) -> [[String: Any]] {
        guard viewID == view.id else { return [] }
        let now = Self.fields(view)
        var output: [[String: Any]] = []
        func checkPosition(_ section: String, _ id: String, _ path: String) -> Bool {
            let location = Field(section, id, "position")
            if let old = prior(location, now: now), old != .absent,
               let row = issue(path: path, field: location, now: now, proposed: old, view: view, types: types) {
                output.append(row); return false
            }
            return true
        }
        func check(_ key: Field, _ value: Value, _ path: String) {
            if let row = issue(path: path, field: key, now: now, proposed: value, view: view, types: types) { output.append(row) }
        }
        for (index, edit) in (patch.layout ?? []).enumerated() {
            let path = "/layoutEdits/\(index)"
            guard checkPosition("layout", edit.nodeID, path + "/nodeID") else { continue }
            if let field = edit.fraction { check(.init("layout", edit.nodeID, "fraction"), .init(field.value), path + "/fraction") }
            if let field = edit.preferredHeight { check(.init("layout", edit.nodeID, "preferredHeight"), .init(field.value), path + "/preferredHeight") }
            if let field = edit.dock { check(.init("layout", edit.nodeID, "dock"), .init(field.value), path + "/dock") }
        }
        for (index, edit) in (patch.bindings ?? []).enumerated() {
            let path = "/bindingEdits/\(index)"
            guard checkPosition("parts", edit.partID, path + "/partID") else { continue }
            if let id = edit.sourceID {
                check(.init("parts", edit.partID, "sourceID"), .text(id), path + "/sourceID")
                if let source = view.composition?.sources.first(where: { $0.id == id }) {
                    check(.init("parts", edit.partID, "selectionGroup"), .text(source.selectionGroup), path + "/sourceID")
                    check(.init("parts", edit.partID, "timeGroup"), .text(source.timeGroup), path + "/sourceID")
                }
            }
            if let setting = edit.routeSourceID {
                check(.init("parts", edit.partID, "routeSourceID"), .init(setting.value), path + "/routeSourceID")
            }
        }
        var seenPaths = Set<String>()
        return output.filter { seenPaths.insert($0["path"] as? String ?? "").inserted }
    }

    /// Reuse only the identities and dependencies of the surviving fields.
    /// An omitted setting can change independently, while a moved target, a
    /// replaced branch or a changed destination source needs new information.
    func stalePatchReads(_ patch: ReadingComponentPatch, base: ViewDefinition, current view: ViewDefinition) -> [[String: Any]] {
        guard let before = base.composition, let after = view.composition else { return patch.refreshReads(viewID: view.id) }
        let old = Self.fields(base), current = Self.fields(view)
        func changed(_ key: Field, to desired: Value? = nil) -> Bool {
            old[key] != current[key] && (desired == nil || current[key] != desired)
        }
        let layouts = (patch.layout ?? []).compactMap { edit -> String? in
            let id = edit.nodeID, position = Field("layout", id, "position")
            let target = before.parts(inLayout: id).map { [$0.id, $0.primitive.rawValue] }
            let latestTarget = after.parts(inLayout: id).map { [$0.id, $0.primitive.rawValue] }
            let moved = old[position] == nil || changed(position) || changed(.init("layout", id, "children")) || target != latestTarget
            let sizeChanged = edit.fraction.map { changed(.init("layout", id, "fraction"), to: .init($0.value)) } == true
                || edit.preferredHeight.map { changed(.init("layout", id, "preferredHeight"), to: .init($0.value)) } == true
                || edit.dock.map { changed(.init("layout", id, "dock"), to: .init($0.value)) } == true
            return moved || sizeChanged ? id : nil
        }
        var parts: [String] = [], sources = Set<String>()
        for edit in patch.bindings ?? [] {
            let id = edit.partID, position = Field("parts", id, "position")
            if old[position] == nil || changed(position)
                || changed(.init("parts", id, "sourceID"), to: edit.sourceID.map(Value.text))
                || changed(.init("parts", id, "selectionGroup")) || changed(.init("parts", id, "timeGroup"))
                || edit.routeSourceID.map({ changed(.init("parts", id, "routeSourceID"), to: .init($0.value)) }) == true {
                parts.append(id)
            }
            for source in [edit.sourceID, edit.routeSourceID?.value].compactMap({ $0 }) {
                let definition = Field("sources", source, "definition")
                if old[definition] == nil || changed(definition) { sources.insert(source) }
            }
        }
        return ReadingComponentPatch.refreshReads(viewID: view.id,
            targets: [("layout", layouts), ("parts", parts), ("sources", sources.sorted())])
    }

    /// A full declaration and restore must not bypass a protected field.
    func issues(replacing current: ViewDefinition, with proposed: ViewDefinition, argument: String,
                types: [EntityType]) -> [[String: Any]] {
        guard viewID == current.id, let definition = proposed.composition else { return [] }
        let now = Self.fields(current), next = Self.fields(proposed)
        let ids = ["layout": definition.layout.map(\.id), "parts": definition.parts.map(\.id), "sources": definition.sources.map(\.id)]
        func path(_ field: Field) -> String {
            if argument == "restoreLayout" || argument == "progressGroups" { return "/" + argument }
            let root = argument == "layout" ? "/layout" : "/composition/" + field.section
            guard let index = ids[field.section]?.firstIndex(of: field.id) else { return root }
            return root + "/\(index)" + (["position", "definition", "displayDefinition"].contains(field.name) ? "" : "/" + field.name)
        }
        let changes = Set(now.keys).union(next.keys).filter { (now[$0] ?? .absent) != (next[$0] ?? .absent) }
        var result: [[String: Any]] = [], seenPaths = Set<String>()
        for field in changes.sorted(by: { ($0.section, $0.id, $0.name) < ($1.section, $1.id, $1.name) }) {
            let location = Field(field.section, field.id, "position")
            let moved = prior(location, now: now).flatMap { value in
                value == .absent ? nil : issue(path: path(location), field: location, now: now, proposed: value, view: current, types: types)
            }
            if let row = moved ?? issue(path: path(field), field: field, now: now, proposed: next[field] ?? .absent, view: current, types: types),
               seenPaths.insert(row["path"] as? String ?? "").inserted {
                result.append(row)
                if result.count == 24 { break }
            }
        }
        return result
    }

    func accepting(prior current: ViewDefinition, saved: ViewDefinition) -> Self {
        var value = self
        let latest = Self.fields(current)
        if let layout = current.composition?.layout {
            let parts = Dictionary(layout.compactMap { node in node.partID.map { (node.id, $0) } }, uniquingKeysWith: { first, _ in first })
            for parent in layout {
                for child in parent.children where Self.reordered(child, in: parent, since: seen) {
                    if let partID = parts[child] { value.protectedReorders.insert(partID) }
                }
            }
        }
        for key in Set(seen.keys).union(latest.keys) {
            if let original = prior(key, now: latest) { value.protected[key] = original }
        }
        value.seen = Self.fields(saved)
        value.observeDirectory(saved)
        return value
    }
}
