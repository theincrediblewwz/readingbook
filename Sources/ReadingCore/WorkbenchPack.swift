import Foundation

public struct WorkbenchPackType: Codable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let fields: [String]

    public init(id: String, name: String, fields: [String]) {
        self.id = id; self.name = name; self.fields = fields
    }
}

/// A display-only plugin exported from a saved composition. All references
/// address the exported declaration or a type to resolve in the receiving book.
public struct WorkbenchPackExport: Sendable {
    public let name: String
    public let components: [String]
    public let typeNames: [String]
    public let localSettings: [String]
    fileprivate let manifest: PluginManifest

    public func data(named name: String) throws -> Data {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 400 else { throw ReadingError.invalid("请填写读法名称，最多 400 字节。") }
        var pack = manifest
        pack.name = name; pack.views[0].title = name
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(pack)
    }
}

public enum WorkbenchPack {
    private static let builtInTypes: Set<String> = ["event", "document"]

    public static func canExport(_ view: ViewDefinition) -> Bool {
        view.rendererID == "reading.composition" && view.composition != nil && view.configuration?["presentation"] != "inline"
    }

    public static func prepareExport(viewID: String, in book: BookProject) throws -> WorkbenchPackExport {
        guard let original = book.views.first(where: { $0.id == viewID }), canExport(original), let definition = original.composition else {
            throw ReadingError.invalid("请先保存一个组合工作台，再导出读法。")
        }
        try CompositionRuntime.validate(definition, in: book)
        let sourceIDs = identifiers(definition.sources.map(\.id), prefix: "source")
        let partIDs = identifiers(definition.parts.map(\.id), prefix: "card")
        let frameIDs = identifiers(definition.layout.map(\.id), prefix: "frame")
        let selectionIDs = identifiers(definition.sources.map(\.selectionGroup), prefix: "pick")
        let timeIDs = identifiers(definition.sources.map(\.timeGroup), prefix: "time")
        let typeIDs = identifiers((original.typeIDs + definition.sources.flatMap(\.typeIDs)).filter { !builtInTypes.contains($0) }, prefix: "type")
        guard typeIDs.count <= 64 else { throw ReadingError.invalid("此工作台引用的类型太多，请精简后导出。") }
        var required = [String: Set<String>]()
        var localFilters = 0, relationLabels = 0, eventGroups = 0, specificMarkers = 0
        var portable = definition
        for index in definition.sources.indices {
            let source = definition.sources[index]
            let filters = source.filters.filter { portableFilter($0, collection: source.collection) }
            localFilters += source.filters.count - filters.count
            var traversal = source.traversal
            relationLabels += traversal?.labels.count ?? 0
            traversal?.labels = []
            let columns = definition.parts.lazy.filter { $0.sourceID == source.id }.compactMap(\.columns).flatMap { $0 }
            for id in source.typeIDs where typeIDs[id] != nil {
                for column in columns where column.field.hasPrefix("properties.") {
                    let key = String(column.field.dropFirst(11))
                    if source.collection == .events, ["kind", "dateText", "phaseOrder"].contains(key) { continue }
                    required[id, default: []].insert(key)
                }
            }
            portable.sources[index] = CompositionDataSource(id: sourceIDs[source.id]!, collection: source.collection, scope: source.scope,
                typeIDs: source.typeIDs.map { typeIDs[$0] ?? $0 }, selectionGroup: selectionIDs[source.selectionGroup]!, timeGroup: timeIDs[source.timeGroup]!,
                relation: source.relation, filters: filters, sort: source.sort, limit: source.limit, traversal: traversal, includeSelected: source.includeSelected)
        }
        for index in portable.parts.indices {
            var part = portable.parts[index]
            eventGroups += part.progressGroups?.count ?? 0
            specificMarkers += (part.markerOverrides?.objects.count ?? 0) + (part.markerOverrides?.actions.count ?? 0)
            part.id = partIDs[part.id]!
            part.sourceID = sourceIDs[part.sourceID]!
            part.routeSourceID = part.routeSourceID.flatMap { sourceIDs[$0] }
            part.selectionGroup = selectionIDs[part.selectionGroup]!
            part.timeGroup = timeIDs[part.timeGroup]!
            part.progressGroups = nil; part.markerOverrides = nil
            part.timelineTracks = part.timelineTracks?.enumerated().map { index, track in
                .init(id: "track-\(index + 1)", sourceID: sourceIDs[track.sourceID]!, title: track.title,
                      style: track.style, tint: track.tint, rangeMode: track.rangeMode)
            }
            portable.parts[index] = part
        }
        for index in portable.layout.indices {
            var node = portable.layout[index]
            node.id = frameIDs[node.id]!
            node.children = node.children.map { frameIDs[$0]! }
            node.partID = node.partID.flatMap { partIDs[$0] }
            portable.layout[index] = node
        }
        portable.rootID = frameIDs[definition.rootID]!
        let types = try typeIDs.sorted { $0.value < $1.value }.map { id, alias -> WorkbenchPackType in
            guard let type = book.types.first(where: { $0.id == id }) else { throw ReadingError.invalid("有一个布局类型在原书中找不到。") }
            return .init(id: alias, name: type.name, fields: (required[id] ?? []).sorted())
        }
        let packID = "workbench-" + UUID().uuidString.lowercased()
        let view = ViewDefinition(id: packID + ".view", title: original.title, kind: .knowledge,
            typeIDs: original.typeIDs.map { typeIDs[$0] ?? $0 }, rendererID: "reading.composition", scope: "current", composition: portable)
        var manifest = PluginManifest(id: packID, name: original.title, description: "由 ReadingBook 工作台导出的读法。", views: [view])
        manifest.workbenchTypes = types
        let localSettings = [(localFilters, "条原书筛选"), (relationLabels, "个关系名称筛选"),
            (eventGroups, "组已选事件"), (specificMarkers, "处单独设置的地图标记")]
            .compactMap { count, title in count > 0 ? "\(count) \(title)" : nil }
        return .init(name: original.title, components: definition.parts.map { CompositionLabels.title(for: $0, in: definition, types: book.types) },
                     typeNames: types.map(\.name), localSettings: localSettings, manifest: manifest)
    }

    public struct Binding: Identifiable, Sendable {
        public let requirement: WorkbenchPackType
        public let compatible: [EntityType]
        public let suggestedID: String?
        public var id: String { requirement.id }
    }

    public static func bindings(for manifest: PluginManifest, in book: BookProject) throws -> [Binding] {
        guard let requirements = manifest.workbenchTypes else { return [] }
        guard try JSONEncoder().encode(manifest).count <= 256 * 1024,
              manifest.isDisplayOnly, manifest.views.count == 1, let view = manifest.views.first,
              canExport(view), view.configuration == nil, view.previousLayout == nil, let definition = view.composition,
              requirements.count <= 64, Set(requirements.map(\.id)).count == requirements.count,
              requirements.allSatisfy({ CompositionRuntime.validIdentifier($0.id) && !builtInTypes.contains($0.id)
                  && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.name.utf8.count <= 400
                  && $0.fields.count <= 64 && Set($0.fields).count == $0.fields.count && $0.fields.allSatisfy(CompositionRuntime.validIdentifier) }),
              Set(view.typeIDs + definition.sources.flatMap(\.typeIDs)).subtracting(builtInTypes) == Set(requirements.map(\.id)),
              definition.sources.allSatisfy({ source in (source.traversal?.labels ?? []).isEmpty
                  && source.filters.allSatisfy({ portableFilter($0, collection: source.collection) }) }),
              definition.parts.allSatisfy({ $0.markerOverrides == nil && ($0.progressGroups ?? []).isEmpty }) else {
            throw ReadingError.invalid("该工作台读法含有无效的类型绑定或原书专用设置。请从工作台重新导出。")
        }
        return requirements.map { requirement in
            let compatible = book.types.filter { type in
                !PluginEngine.isDisabledType(type.id, in: book) && Set(requirement.fields).isSubset(of: type.fields.map(\.key))
            }
            let named = compatible.filter { key($0.name) == key(requirement.name) }
            return .init(requirement: requirement, compatible: compatible, suggestedID: named.count == 1 ? named[0].id : nil)
        }
    }

    static func resolve(_ manifest: PluginManifest, in book: BookProject, choices: [String: String]) throws -> (pack: PluginManifest, notes: [String]) {
        guard manifest.workbenchTypes != nil else { return (manifest, []) }
        let bindings = try bindings(for: manifest, in: book)
        guard Set(choices.keys).isSubset(of: bindings.map(\.id)) else { throw ReadingError.invalid("读法匹配引用了不存在的类型。") }
        var ids = [String: String](), names = [String](), used = Set<String>()
        for binding in bindings {
            guard let id = choices[binding.id] ?? binding.suggestedID,
                  let type = binding.compatible.first(where: { $0.id == id }) else {
                throw ReadingError.invalid("请在本书选择与「\(binding.requirement.name)」对应的类型。")
            }
            guard used.insert(id).inserted else { throw ReadingError.invalid("不同的读法类型需对应本书的不同类型。") }
            ids[binding.id] = id
            names.append("\(binding.requirement.name) → \(type.name)")
        }
        var pack = manifest
        pack.workbenchTypes = nil
        for index in pack.views.indices {
            pack.views[index].typeIDs = pack.views[index].typeIDs.map { ids[$0] ?? $0 }
            if var definition = pack.views[index].composition {
                for index in definition.sources.indices {
                    definition.sources[index].typeIDs = definition.sources[index].typeIDs.map { ids[$0] ?? $0 }
                }
                pack.views[index].composition = definition
            }
        }
        var notes = ["使用本书的资料和原文，导入一套可在本书范围内使用的工作台布局。"]
        if !names.isEmpty { notes.append("本书类型匹配：" + names.joined(separator: "、")) }
        return (pack, notes)
    }

    private static func identifiers(_ values: [String], prefix: String) -> [String: String] {
        var valuesByID = [String: String]()
        for id in values where valuesByID[id] == nil { valuesByID[id] = "\(prefix)-\(valuesByID.count + 1)" }
        return valuesByID
    }

    private static func key(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    private static func portableFilter(_ filter: CompositionFilter, collection: CompositionCollection) -> Bool {
        if filter.operation == .exists {
            return ["name", "summary", "kind", "typeID", "origin"].contains(filter.field)
                || collection == .events && ["properties.dateText", "properties.kind", "properties.phaseOrder"].contains(filter.field)
        }
        guard filter.operation == .equals || filter.operation == .oneOf else { return false }
        let values = filter.values ?? filter.value.map { [$0] } ?? []
        if filter.field == "kind" { return Set(values).isSubset(of: ["entity", "event", "document", "evidence"]) }
        if filter.field == "origin", collection == .documents { return Set(values).isSubset(of: ["user", "ai", "saved-answer", "import"]) }
        return false
    }
}
