import Foundation

/// A finite, read-only query language over canonical book records. A declaration
/// cannot change the caller's source boundary or run scripts, requests or writers.
public enum CompositionRuntime {
    /// A validated, immutable input for one publication. Callers cannot pair an
    /// already validated declaration with a different book or source boundary.
    public struct PreparedCompositionInput: Sendable {
        fileprivate let definition: CompositionDefinition
        fileprivate let bases: [CompositionScope: ScopeBase]
        fileprivate let mapSourceIDs: Set<String>
    }

    public static func prepare(_ definition: CompositionDefinition, in project: BookProject, context: ReadingContext? = nil,
                               currentScope: CompositionCurrentScope = .automatic,
                               boundary: KnowledgeReadBoundary = .all,
                               sourceSnapshot: ReadingQuerySnapshot? = nil) throws -> PreparedCompositionInput {
        try Task.checkCancellation()
        try validate(definition, in: project)
        let timelineSources = Set(definition.parts.filter { $0.primitive == .timeline }.flatMap {
            [$0.sourceID] + ($0.timelineTracks ?? []).map(\.sourceID)
        })
        let timelineScopes = Set(definition.sources.filter { timelineSources.contains($0.id) }.map(\.scope))
        let orderedScopes = Set(definition.sources.filter { $0.sort == .sourceOrder && ($0.collection != .evidence || $0.relation != .none) }.map(\.scope))
        let sourceLinkParts = timelineSources.union(definition.parts.filter { $0.primitive == .objectDetail }.map(\.sourceID))
        let sourceLinkScopes = Set(definition.sources.filter { sourceLinkParts.contains($0.id) }.map(\.scope))
        let frozen = try sourceSnapshot.map { try ReadingComponentProjection.prepare($0, in: project) }
        var bases: [CompositionScope: ScopeBase] = [:]
        for source in definition.sources where bases[source.scope] == nil {
            try Task.checkCancellation()
            bases[source.scope] = try scoped(source.scope, project: project, context: context, currentScope: currentScope,
                boundary: boundary, frozen: frozen, locateEvents: timelineScopes.contains(source.scope),
                locateOrderTies: orderedScopes.contains(source.scope),
                includeEventDestinations: sourceLinkScopes.contains(source.scope))
        }
        return PreparedCompositionInput(definition: definition, bases: bases,
            mapSourceIDs: Set(definition.parts.filter { $0.primitive == .map }.flatMap { [$0.sourceID] + [$0.routeSourceID].compactMap { $0 } }))
    }

    public static func validate(_ definition: CompositionDefinition, in project: BookProject) throws {
        guard definition.version == 1 else { throw invalid("尚不支持这个组合组件版本。") }
        guard (1...12).contains(definition.sources.count), (1...24).contains(definition.parts.count),
              try JSONEncoder().encode(definition).count <= 65_536 else { throw invalid("组合组件超过数据源、元件、布局或64KB上限。") }
        try unique(definition.sources.map(\.id)); try unique(definition.parts.map(\.id))
        let repair = repairIssues(definition, types: project.types)
        if !repair.isEmpty { throw ReadingCompositionError(issues: repair) }
        let sources = Dictionary(uniqueKeysWithValues: definition.sources.map { ($0.id, $0) })
        let declaredFields = Set(project.types.flatMap { $0.fields.map(\.key) })
        for source in definition.sources {
            try identifier(source.selectionGroup); try identifier(source.timeGroup)
            if let traversal = source.traversal {
                guard source.relation == .neighbors, (1...4).contains(traversal.depth), (1...200).contains(traversal.maxNodes),
                      (1...800).contains(traversal.maxEdges), traversal.labels.count <= 16,
                      Set(traversal.labels).count == traversal.labels.count,
                      traversal.labels.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 400 }) else {
                    throw invalid("关系展开仅用于neighbors，最多4层、200个对象、800条关系和16个不同名称。")
                }
            }
            for filter in source.filters {
                let builtin = ["name", "summary", "typeID", "kind", "origin", "label", "parentEventID"]
                let eventFields: Set<String> = source.collection == .events ? ["dateText", "kind", "phaseOrder"] : []
                let custom = filter.field.hasPrefix("properties.") && declaredFields.union(eventFields).contains(String(filter.field.dropFirst(11)))
                guard builtin.contains(filter.field) || custom else { throw invalid("组合筛选只能引用已有的声明字段。") }
                guard filter.field != "label" || [.relations, .participations].contains(source.collection) else { throw invalid("label筛选只适用于关系或参与记录数据源。") }
                guard (filter.value?.utf8.count ?? 0) <= 1000, (filter.values?.count ?? 0) <= 16,
                      filter.values?.allSatisfy({ $0.utf8.count <= 1000 }) ?? true else { throw invalid("组合筛选文本超过上限。") }
                switch filter.operation {
                case .exists: guard filter.value == nil, filter.values == nil else { throw invalid("exists筛选不接收额外值。") }
                case .oneOf: guard filter.value == nil, let values = filter.values, !values.isEmpty else { throw invalid("oneOf筛选需要有限的值列表。") }
                case .equals, .contains: guard let value = filter.value, !value.isEmpty, filter.values == nil else { throw invalid("组合文本筛选需要一个值。") }
                }
            }
        }
        guard Set(definition.sources.map(\.selectionGroup)).count <= 8, Set(definition.sources.map(\.timeGroup)).count <= 8 else { throw invalid("组合联动组过多。") }
        var usedSources = Set<String>()
        for part in definition.parts {
            try identifier(part.selectionGroup); try identifier(part.timeGroup)
            guard part.title.utf8.count <= 400, let source = sources[part.sourceID],
                  part.selectionGroup == source.selectionGroup, part.timeGroup == source.timeGroup else { throw invalid("组合元件必须引用同一联动组中的真实数据源。") }
            usedSources.insert(part.sourceID)
            if let id = part.routeSourceID { usedSources.insert(id) }
            for track in part.timelineTracks ?? [] { usedSources.insert(track.sourceID) }
            if let mappings = part.markerAssets {
                guard part.primitive == .map else { throw invalid("只有geo.map元件可以声明markerAssets。") }
                try SpatialMarkerAssets.validate(mappings)
            }
        }
        guard usedSources.count == sources.count else { throw invalid("组合布局含有未使用的数据源。") }
    }

    public static func tableFields(for source: CompositionDataSource, types: [EntityType]) -> [String]? {
        guard !source.typeIDs.isEmpty || [.events, .documents].contains(source.collection) else { return nil }
        // An explicitly mixed table can show the fields shared by its types.
        // An unknown or built-in type contributes no custom fields.
        let declared = source.typeIDs.map { id in Set(types.first { $0.id == id }?.fields.map(\.key) ?? []) }
        let shared = declared.dropFirst().reduce(declared.first ?? []) { $0.intersection($1) }
        let eventFields = source.collection == .events ? ["dateText", "kind", "phaseOrder"] : []
        let custom = shared.union(eventFields).map { "properties." + $0 }.filter { $0.utf8.count <= 140 }
        return ["name", "summary", "kind", "typeID", "origin"] + custom.sorted()
    }

    static func accepts(_ collection: CompositionCollection, for primitive: CompositionPrimitive) -> Bool {
        switch primitive {
        case .objectList, .objectDetail, .table: [.objects, .events, .documents].contains(collection)
        case .sourceExcerpt: true
        case .markdown, .documentGraph: collection == .documents
        case .map: [.objects, .events, .relations].contains(collection)
        case .timeline: [.objects, .events].contains(collection)
        case .relations: [.relations, .participations].contains(collection)
        }
    }

    public static func project(_ definition: CompositionDefinition, in project: BookProject, context: ReadingContext? = nil,
                               selections: [String: Set<String>] = [:], selectionContexts: [String: Set<String>] = [:], times: [String: TemporalQueryPoint] = [:],
                               boundary: KnowledgeReadBoundary = .all,
                               currentScope: CompositionCurrentScope = .automatic,
                               windows: [String: TemporalQueryWindow] = [:],
                               mapModes: [String: CompositionMapTimeMode] = [:]) throws -> [String: CompositionProjection] {
        try self.project(prepare(definition, in: project, context: context, currentScope: currentScope, boundary: boundary),
                         selections: selections, selectionContexts: selectionContexts, times: times, windows: windows, mapModes: mapModes)
    }

    public static func project(_ prepared: PreparedCompositionInput, selections: [String: Set<String>] = [:], selectionContexts: [String: Set<String>] = [:],
                               times: [String: TemporalQueryPoint] = [:], windows: [String: TemporalQueryWindow] = [:],
                               mapModes: [String: CompositionMapTimeMode] = [:]) throws -> [String: CompositionProjection] {
        var result: [String: CompositionProjection] = [:]
        var queries = TemporalQueryCache()
        var relatedCache: [RelatedQueryKey: Set<String>] = [:]
        var traversalCache: [TraversalQueryKey: TraversalResult] = [:]
        for source in prepared.definition.sources {
            try Task.checkCancellation()
            guard let base = prepared.bases[source.scope] else { throw invalid("组合输入缺少已校验的数据范围。") }
            let point = times[source.timeGroup]
            let window = windows[source.timeGroup]
            let eventResult = try queries.events(scope: source.scope, base: base, point: point, window: window)
            let events = eventResult.events
            let connections = source.collection == .participations ? CompositionCollection.participations : .relations
            let relations = try queries.relations(collection: connections, scope: source.scope, base: base, events: events, point: point, window: window)
            // Host selection is a hint, never authority to cross a source boundary.
            let focus = selections[source.selectionGroup] ?? []
            let seeds = source.relation == .selected ? focus : selectionContexts[source.selectionGroup] ?? focus
            let selected = seeds.intersection(base.objectIDs)
            let queryKey = TemporalQueryKey(scope: source.scope, time: QueryTime(point: point, window: window))
            var related: Set<String>
            let expanded: TraversalResult?
            if let traversal = source.traversal {
                let key = TraversalQueryKey(query: queryKey, connections: connections, traversal: traversal, selected: selected,
                    labelFilters: source.filters.filter { $0.field == "label" })
                let value: TraversalResult
                if let cached = traversalCache[key] { value = cached }
                else {
                    let graph = try queries.graph(key: ConnectionQueryKey(query: queryKey, collection: connections), base: base, events: eventResult, relations: relations)
                    value = try traverse(graph, selected: selected, policy: traversal, labelFilters: key.labelFilters)
                    traversalCache[key] = value
                }
                expanded = value; related = value.ids
            } else {
                expanded = nil
                let key = RelatedQueryKey(query: queryKey, connections: connections, relation: source.relation.rawValue, selected: selected)
                if let cached = relatedCache[key] { related = cached }
                else {
                    related = try relatedIDs(source.relation, selected: selected, base: base, events: events, relations: relations, point: point, window: window, scope: source.scope, queries: &queries)
                    relatedCache[key] = related
                }
            }
            // Union only admitted focus IDs, after the shared related cache.
            // Collection, time, type, field filters and limits still apply.
            if source.includeSelected == true { related.formUnion(focus.intersection(base.objectIDs)) }
            var items: [CompositionItem]
            var edges: [CompositionEdge] = []
            switch source.collection {
            case .evidence:
                if source.relation == .none {
                    items = base.snapshot.sources.filter { !$0.text.isEmpty }.map { slice in
                        CompositionItem(id: "source." + slice.unitID, objectID: nil, documentID: nil, unitID: slice.unitID, anchorID: nil,
                            title: slice.locator, summary: "", kind: "evidence", typeID: nil, fields: [:],
                            evidence: [Evidence(unitID: slice.unitID, quote: slice.text)], references: [:], latitude: nil, longitude: nil, extent: nil,
                            sourceOrder: base.order[slice.unitID])
                    }
                } else { items = base.objects.filter { related.contains($0.id) }.map { item($0, in: base) } }
            case .objects:
                items = base.objects.filter { $0.kind != .document && ($0.kind != .event || eventResult.byID[$0.id] != nil) }.map { object in
                    var row = item(object, in: base)
                    row.sourceExtent = eventResult.byID[object.id]?.sourceExtent
                    return row
                }
            case .events: items = events.map { value in var row = item(value.object, in: base); row.fields["temporalMatch"] = value.match.rawValue; row.extent = value.extent; row.sourceExtent = value.sourceExtent; return row }
            case .documents: items = base.objects.filter { $0.kind == .document }.map { item($0, in: base) }
            case .relations, .participations:
                let endpointIDs = Set(relations.flatMap { [$0.relation.fromID, $0.relation.toID] })
                let candidateIDs = expanded?.ids ?? endpointIDs
                items = base.objects.filter { candidateIDs.contains($0.id) }.map { item($0, in: base) }
                var seen = Set<String>()
                edges = try relations.compactMap { value in
                    try Task.checkCancellation()
                    let relation = value.relation
                    guard seen.insert(relation.id).inserted else { return nil }
                    if let expanded {
                        guard expanded.edgeIDs.contains(relation.id) else { return nil }
                    } else if source.relation != .none, !selected.isEmpty, !selected.contains(relation.fromID), !selected.contains(relation.toID) { return nil }
                    if source.filters.contains(where: { $0.field == "label" && !matches(relation.label, filter: $0) }) { return nil }
                    return CompositionEdge(id: relation.id, fromID: relation.fromID, toID: relation.toID, label: relation.label,
                        kind: source.collection == .participations ? "participation" : "knowledge", temporalMatch: value.match)
                }
                let linked = Set(edges.flatMap { [$0.fromID, $0.toID] }).union(expanded?.ids ?? []), edgeIDs = Set(edges.map(\.id))
                let proofs = try relationEvidence(relations, edgeIDs: edgeIDs, anchorsByID: base.anchorsByID)
                edges = edges.map { original in var edge = original; edge.evidence = proofs.byEdge[edge.id] ?? []; return edge }
                items = try items.filter { linked.contains($0.id) }.map { original in
                    try Task.checkCancellation()
                    var row = original, seen = Set(original.evidence)
                    row.evidence += (proofs.byEndpoint[row.id] ?? []).filter { seen.insert($0).inserted }
                    return row
                }
            }
            if expanded != nil {
                items = items.map { original in
                    var row = original
                    if let event = eventResult.byID[row.id] { row.fields["temporalMatch"] = event.match.rawValue }
                    return row
                }
            }
            if source.relation != .none { items = items.filter { related.contains($0.objectID ?? $0.documentID ?? $0.id) } }
            if !source.typeIDs.isEmpty { items = items.filter { $0.typeID.map(source.typeIDs.contains) ?? false } }
            items = try items.filter { row in
                try Task.checkCancellation()
                return source.filters.filter { $0.field != "label" }.allSatisfy { matches(field($0.field, in: row), filter: $0) }
            }
            try items.sort { lhs, rhs in
                try Task.checkCancellation()
                switch source.sort {
                case .name: return lhs.title == rhs.title ? lhs.id < rhs.id : lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                case .sourceOrder:
                    func key(_ item: CompositionItem) -> (Int, Int, String) {
                        let order = item.sourceOrder ?? Int.max
                        let offset = base.sourcePositions[item.id].flatMap { $0.unitOrder == order ? $0.offsetUTF16 : nil }
                        return (order, offset ?? Int.max, item.id)
                    }
                    return key(lhs) < key(rhs)
                case .time:
                    func key(_ item: CompositionItem) -> (String, Double, String) {
                        guard let extent = item.extent else { return ("~", .greatestFiniteMagnitude, item.id) }
                        let axis = extent.calendar.map { "calendar-day:" + $0 } ?? extent.narrativeDomain.map { "narrative-domain:" + $0 } ?? "narrative"
                        return (axis, TemporalAxis(axis).value(extent) ?? .greatestFiniteMagnitude, item.id)
                    }
                    return key(lhs) < key(rhs)
                }
            }
            let total = items.count
            items = Array(items.prefix(source.limit))
            if let point { items = try items.map { try timedItem($0, base: base, at: point, scope: source.scope, queries: &queries) } }
            let itemIDs = Set(items.map(\.id))
            var diagnostics = base.diagnostics
            if let expanded {
                if expanded.partial { diagnostics.append("关系展开已达到对象或关系数量上限，仅显示部分关联；可减少层数或缩小范围。") }
                if selected.isEmpty { diagnostics.append("先在同组选择当前范围内的对象，再展开关联。") }
                else if expanded.ids.isEmpty { diagnostics.append("所选对象不在当前可比较时间与获准来源范围内。") }
                if (point != nil || window != nil) && expanded.hasUncertainTime {
                    diagnostics.append("展开中含时间待考或未明的对象、关系；关联路径不代表已确认同时成立，也不代表推论已经证明。")
                }
            }
            if source.collection == .documents {
                let layout = try documentEdges(in: base.project, documentIDs: itemIDs)
                edges = layout.edges
                if layout.usesMounts { diagnostics.append("这里的连线沿用原画布节点关联；同节点挂载的文档共享该布局关系，不代表额外的书中事实。") }
            }
            let beforeVisibleEdges = edges.count
            edges = edges.filter { itemIDs.contains($0.fromID) && itemIDs.contains($0.toID) }
            let hiddenTraversalEdges = expanded != nil && beforeVisibleEdges > edges.count
            if hiddenTraversalEdges { diagnostics.append("部分展开关系的端点被结果筛选隐藏；这里只显示两端均可见的关系。") }
            let edgeTruncated = edges.count > 800
            edges = Array(edges.prefix(800))
            let allPoints: [CompositionMapPoint]
            if prepared.mapSourceIDs.contains(source.id) {
                let footprintWindow = mapModes[source.timeGroup] == .windowFootprints ? window : nil
                let mapEvents: EventProjection
                if window != nil, footprintWindow == nil {
                    mapEvents = try queries.events(scope: source.scope, base: base, point: point, window: nil)
                } else { mapEvents = eventResult }
                allPoints = try points(for: items, base: base, events: mapEvents.byID, at: point, within: footprintWindow, scope: source.scope, queries: &queries)
            }
            else { allPoints = [] }
            let pointTruncated = allPoints.count > 400
            let mapPoints = Array(allPoints.prefix(400))
            if pointTruncated { diagnostics.append("地图先显示400个有依据的地点；请缩小类型、时间或当前阅读范围。") }
            if edgeTruncated { diagnostics.append("关系先显示800条连线；请缩小类型或当前选择。") }
            if window != nil && (items.contains(where: { $0.fields["temporalMatch"] == "unknown" || $0.fields["temporalMatch"] == "possible" }) ||
                edges.contains(where: { $0.temporalMatch == .unknown || $0.temporalMatch == .possible })) {
                diagnostics.append("标为时间待考的记录仍保留供核对；时间未明、推测或历法不同不代表已确认落在这个区间。")
            }
            let routes = prepared.mapSourceIDs.contains(source.id) ? try SpatialKnowledgeRuntime.routes(in: base.project,
                at: point, within: window, relevantObjectIDs: itemIDs,
                relationIDs: source.collection == .relations ? Set(edges.map(\.id)) : nil) : []
            let areas: [SpatialArea]
            if prepared.mapSourceIDs.contains(source.id), base.project.temporalKnowledge?.eventMetadata.contains(where: { $0.area != nil }) == true {
                let direct = items.compactMap { eventResult.byID[$0.id] }
                // A geography-first map can use the actual named vertices as
                // its source. Only a complete ring qualifies in this case;
                // a single shared town must not draw every nearby area.
                let byPlaces = events.filter { event in
                    guard !itemIDs.contains(event.object.id), let area = event.metadata?.area, area.placeIDs.count >= 3 else { return false }
                    return area.placeIDs.allSatisfy(itemIDs.contains)
                }
                areas = SpatialKnowledgeRuntime.areas(direct + byPlaces, in: base.project, objects: base.objectsByID)
            } else { areas = [] }
            if routes.count == 128 { diagnostics.append("地图先显示128条行动方向；可缩小时间或对象范围。") }
            if areas.count == 32 { diagnostics.append("地图先显示32处范围示意，可缩小时间或对象范围。") }
            result[source.id] = CompositionProjection(items: items, edges: edges, mapPoints: mapPoints, total: total,
                partial: total > source.limit || edgeTruncated || pointTruncated || expanded?.partial == true || hiddenTraversalEdges || routes.count == 128 || areas.count == 32,
                diagnostics: diagnostics, mapRoutes: routes, mapAreas: areas)
        }
        return result
    }

    fileprivate struct ScopeBase: Sendable {
        var project: BookProject
        var snapshot: ReadingQuerySnapshot
        var objects: [TypedObject]
        var objectsByID: [String: TypedObject]
        var names: [String: String]
        var objectIDs: Set<String>
        var anchorsByID: [String: SourceAnchor]
        var order: [String: Int]
        var eventDestinations: [String: [ReadingEvidenceDestination]]
        var dateInferenceDestinations: [String: [ReadingEvidenceDestination]]
        var sourcePositions: [String: CompositionItem.SourcePosition]
        var diagnostics: [String]
    }

    private enum QueryTime: Hashable {
        case point(TemporalQueryPoint?)
        case window(TemporalQueryWindow)
        init(point: TemporalQueryPoint?, window: TemporalQueryWindow?) {
            if let window { self = .window(window) } else { self = .point(point) }
        }
    }
    private struct TemporalQueryKey: Hashable { var scope: CompositionScope; var time: QueryTime }
    private struct ConnectionQueryKey: Hashable { var query: TemporalQueryKey; var collection: CompositionCollection }
    private struct RelatedQueryKey: Hashable { var query: TemporalQueryKey; var connections: CompositionCollection; var relation: String; var selected: Set<String> }
    private struct TraversalQueryKey: Hashable {
        var query: TemporalQueryKey; var connections: CompositionCollection; var traversal: CompositionTraversal; var selected: Set<String>; var labelFilters: [CompositionFilter]
    }
    private struct TraversalGraph {
        var relations: [TemporalRelationSnapshot] = []
        var eligibleIDs: Set<String>
        var uncertainIDs: Set<String>
        var outgoing: [String: [Int]] = [:]
        var incoming: [String: [Int]] = [:]
        var both: [String: [Int]] = [:]
    }
    private struct TraversalResult {
        var ids: Set<String>
        var edgeIDs = Set<String>()
        var partial = false
        var hasUncertainTime = false
    }
    private struct EntitySnapshotQueryKey: Hashable {
        var query: TemporalQueryKey
        var entityID: String
    }
    private struct EventProjection {
        var events: [TemporalEventSnapshot]
        var byID: [String: TemporalEventSnapshot]
    }
    /// Local to a single project() call. No cache can cross the prepared input's
    /// immutable source slicing, scope or read boundary.
    private struct TemporalQueryCache {
        var eventResults: [TemporalQueryKey: EventProjection] = [:]
        var relationResults: [ConnectionQueryKey: [TemporalRelationSnapshot]] = [:]
        var graphResults: [ConnectionQueryKey: TraversalGraph] = [:]
        // Bounded to one immutable project() call. Scope and the actual point
        // versus window operation are part of identity, never UI hints alone.
        var entityResults: [EntitySnapshotQueryKey: EntityTimeSnapshot] = [:]
        mutating func entity(id: String, scope: CompositionScope, base: ScopeBase,
                             point: TemporalQueryPoint?, window: TemporalQueryWindow?) throws -> EntityTimeSnapshot {
            try Task.checkCancellation()
            let key = EntitySnapshotQueryKey(query: TemporalQueryKey(scope: scope, time: QueryTime(point: point, window: window)), entityID: id)
            if let cached = entityResults[key] { return cached }
            let value: EntityTimeSnapshot
            if let window { value = try TemporalKnowledgeRuntime.entitySnapshot(entityID: id, in: base.project, within: window, boundary: .all) }
            else { value = try TemporalKnowledgeRuntime.entitySnapshot(entityID: id, in: base.project, at: point, boundary: .all) }
            try Task.checkCancellation()
            // Each source already has a 200-row ceiling; do not retain an
            // unbounded cross-source set of potentially large snapshots.
            if entityResults.count < 200 { entityResults[key] = value }
            return value
        }
        mutating func events(scope: CompositionScope, base: ScopeBase, point: TemporalQueryPoint?, window: TemporalQueryWindow?) throws -> EventProjection {
            try Task.checkCancellation()
            let key = TemporalQueryKey(scope: scope, time: QueryTime(point: point, window: window))
            if let cached = eventResults[key] { return cached }
            let values: [TemporalEventSnapshot]
            if let window { values = try TemporalKnowledgeRuntime.events(in: base.project, within: window, boundary: .all) }
            else { values = try TemporalKnowledgeRuntime.events(in: base.project, at: point, boundary: .all) }
            try Task.checkCancellation()
            let result = EventProjection(events: values, byID: Dictionary(values.map { ($0.object.id, $0) }, uniquingKeysWith: { first, _ in first }))
            eventResults[key] = result
            return result
        }
        mutating func relations(collection: CompositionCollection, scope: CompositionScope, base: ScopeBase, events: [TemporalEventSnapshot],
                                point: TemporalQueryPoint?, window: TemporalQueryWindow?) throws -> [TemporalRelationSnapshot] {
            try Task.checkCancellation()
            let key = ConnectionQueryKey(query: TemporalQueryKey(scope: scope, time: QueryTime(point: point, window: window)), collection: collection)
            if let cached = relationResults[key] { return cached }
            let values: [TemporalRelationSnapshot]
            if collection == .participations { values = try participationLinks(base: base, events: events, point: point, window: window) }
            else if let window { values = try TemporalKnowledgeRuntime.relations(in: base.project, within: window, boundary: .all) }
            else { values = try TemporalKnowledgeRuntime.relations(in: base.project, at: point, boundary: .all) }
            try Task.checkCancellation()
            relationResults[key] = values
            return values
        }
        mutating func graph(key: ConnectionQueryKey, base: ScopeBase, events: EventProjection, relations: [TemporalRelationSnapshot]) throws -> TraversalGraph {
            if let cached = graphResults[key] { return cached }
            let eligible = Set(base.objects.filter { $0.kind != .event || events.byID[$0.id] != nil }.map(\.id))
            let uncertain = Set(events.events.filter { $0.match == .possible || $0.match == .unknown }.map { $0.object.id })
            var graph = TraversalGraph(eligibleIDs: eligible, uncertainIDs: uncertain), seen = Set<String>()
            for value in relations {
                try Task.checkCancellation()
                let relation = value.relation
                guard eligible.contains(relation.fromID), eligible.contains(relation.toID), seen.insert(relation.id).inserted else { continue }
                let index = graph.relations.count
                graph.relations.append(value)
                graph.outgoing[relation.fromID, default: []].append(index)
                graph.incoming[relation.toID, default: []].append(index)
                graph.both[relation.fromID, default: []].append(index)
                if relation.fromID != relation.toID { graph.both[relation.toID, default: []].append(index) }
            }
            graphResults[key] = graph
            return graph
        }
    }

    private static func traverse(_ graph: TraversalGraph, selected: Set<String>, policy: CompositionTraversal,
                                 labelFilters: [CompositionFilter]) throws -> TraversalResult {
        let seeds = selected.intersection(graph.eligibleIDs).sorted()
        var result = TraversalResult(ids: Set(seeds.prefix(policy.maxNodes)))
        result.partial = seeds.count > policy.maxNodes
        result.hasUncertainTime = !result.ids.isDisjoint(with: graph.uncertainIDs)
        var queue = seeds.prefix(policy.maxNodes).map { (id: $0, depth: 0) }, head = 0
        let labels = Set(policy.labels)
        while head < queue.count {
            try Task.checkCancellation()
            let node = queue[head]; head += 1
            guard node.depth < policy.depth else { continue }
            let candidates: [Int]
            switch policy.direction {
            case .outgoing: candidates = graph.outgoing[node.id] ?? []
            case .incoming: candidates = graph.incoming[node.id] ?? []
            case .both: candidates = graph.both[node.id] ?? []
            }
            for index in candidates {
                try Task.checkCancellation()
                let value = graph.relations[index], edge = value.relation
                guard labels.isEmpty || labels.contains(edge.label), labelFilters.allSatisfy({ matches(edge.label, filter: $0) }),
                      !result.edgeIDs.contains(edge.id) else { continue }
                let next = edge.fromID == node.id ? edge.toID : edge.fromID
                if !result.ids.contains(next), result.ids.count >= policy.maxNodes { result.partial = true; continue }
                guard result.edgeIDs.count < policy.maxEdges else { result.partial = true; return result }
                result.edgeIDs.insert(edge.id)
                if value.match == .possible || value.match == .unknown || graph.uncertainIDs.contains(next) { result.hasUncertainTime = true }
                if result.ids.insert(next).inserted { queue.append((next, node.depth + 1)) }
            }
        }
        return result
    }

    /// Project existing entity–event membership, never persist invented graph
    /// relations. ScopeBase has already redacted hidden identities and anchors.
    /// Index once per immutable scope/time query instead of rescanning the book
    /// separately for every person and every card.
    private static func participationLinks(base: ScopeBase, events: [TemporalEventSnapshot], point: TemporalQueryPoint?,
                                           window: TemporalQueryWindow?) throws -> [TemporalRelationSnapshot] {
        struct Member { var record: Participation; var origin: String }
        var byEvent: [String: [Member]] = [:]
        for record in base.project.temporalKnowledge?.participations ?? [] {
            try Task.checkCancellation()
            byEvent[record.eventID, default: []].append(Member(record: record, origin: "record"))
        }
        for presence in base.project.temporalKnowledge?.presences ?? [] {
            try Task.checkCancellation()
            guard let eventID = presence.eventID else { continue }
            let record = Participation(id: presence.id, entityID: presence.entityID, eventID: eventID,
                role: presence.action.isEmpty ? "在场" : presence.action, extent: presence.extent,
                sourceAnchorIDs: presence.sourceAnchorIDs, assertion: presence.assertion, explanation: presence.explanation)
            byEvent[eventID, default: []].append(Member(record: record, origin: "presence"))
        }
        var result: [TemporalRelationSnapshot] = [], seen = Set<String>()
        for event in events {
            try Task.checkCancellation()
            var independentlySourced = Set<String>()
            for member in byEvent[event.object.id] ?? [] {
                let record = member.record
                guard base.objectsByID[record.entityID]?.kind == .entity, !record.sourceAnchorIDs.isEmpty else { continue }
                let anchors = record.sourceAnchorIDs.compactMap { base.anchorsByID[$0] }
                guard anchors.count == record.sourceAnchorIDs.count else { continue }
                // Even an out-of-time record suppresses the broad legacy
                // participant array for this pair; it cannot resurrect a link.
                independentlySourced.insert(record.entityID)
                let evidence = anchors.map { Evidence(unitID: $0.unitID, quote: $0.quote) }
                let source = TemporalSourceOrder.extent(record.extent, evidence: evidence, orders: base.order)
                let state = TemporalKnowledgeRuntime.participationMatch(record, event: event, sourceExtent: source, at: point, within: window)
                guard state != .outside else { continue }
                let id = "participation." + member.origin + "." + record.id
                guard seen.insert(id).inserted else { continue }
                let relation = KnowledgeRelation(id: id, fromID: record.entityID, toID: event.object.id,
                    label: record.role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "参与" : record.role, evidence: evidence)
                result.append(TemporalRelationSnapshot(relation: relation, metadata: nil, match: state, sourceExtent: source))
            }
            for entityID in event.object.references["participants"] ?? [] {
                try Task.checkCancellation()
                guard !independentlySourced.contains(entityID), base.objectsByID[entityID]?.kind == .entity else { continue }
                let id = "participation.legacy." + (try BookImporter.sha256(Data((entityID + "\0" + event.object.id).utf8)))
                guard seen.insert(id).inserted else { continue }
                result.append(TemporalRelationSnapshot(relation: KnowledgeRelation(id: id, fromID: entityID, toID: event.object.id,
                    label: "参与", evidence: event.object.evidence), metadata: nil,
                    match: (window.map(TemporalSourceOrder.isSource) ?? TemporalSourceOrder.isSource(point)) ? event.match : .unknown,
                    sourceExtent: event.sourceExtent))
            }
        }
        return result
    }

    private static func relationEvidence(_ relations: [TemporalRelationSnapshot], edgeIDs: Set<String>, anchorsByID: [String: SourceAnchor]) throws -> (byEndpoint: [String: [Evidence]], byEdge: [String: [Evidence]]) {
        var result: [String: [Evidence]] = [:], seen: [String: Set<Evidence>] = [:]
        var byEdge: [String: [Evidence]] = [:], seenByEdge: [String: Set<Evidence>] = [:]
        for value in relations {
            try Task.checkCancellation()
            let relation = value.relation
            guard edgeIDs.contains(relation.id) else { continue }
            let endpoints = relation.fromID == relation.toID ? [relation.fromID] : [relation.fromID, relation.toID]
            for endpoint in endpoints {
                for evidence in relation.evidence {
                    try Task.checkCancellation()
                    if seen[endpoint, default: []].insert(evidence).inserted { result[endpoint, default: []].append(evidence) }
                }
            }
            let metadataProofs = (value.metadata?.sourceAnchorIDs ?? []).compactMap { id in
                anchorsByID[id].map { Evidence(unitID: $0.unitID, quote: $0.quote) }
            }
            for evidence in relation.evidence + metadataProofs {
                try Task.checkCancellation()
                if seenByEdge[relation.id, default: []].insert(evidence).inserted { byEdge[relation.id, default: []].append(evidence) }
            }
        }
        return (result, byEdge)
    }
    private static func scoped(_ scope: CompositionScope, project original: BookProject, context: ReadingContext?,
                               currentScope: CompositionCurrentScope, boundary: KnowledgeReadBoundary,
                               frozen: ReadingComponentProjection.Prepared?, locateEvents: Bool, locateOrderTies: Bool,
                               includeEventDestinations: Bool) throws -> ScopeBase {
        var project = original
        if frozen == nil, let allowed = boundary.allowedUnitIDs { project.units = project.units.filter { allowed.contains($0.id) } }
        var diagnostics: [String] = []
        let snapshot: ReadingQuerySnapshot
        if let frozen {
            snapshot = frozen.snapshot
        } else if scope == .current, context?.unitID == nil && context?.selectedText == nil {
            project.units = []; diagnostics.append("打开原文页后，这里会显示与当前阅读位置有关的内容。")
            snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: project)
        } else if scope == .current, let id = context?.unitID, !project.units.contains(where: { $0.id == id }) {
            project.units = []; diagnostics.append("当前原文不在读者允许的阅读范围中。")
            snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: project)
        } else {
            let queryScope: ReadingQueryScope
            if scope == .book { queryScope = .book }
            else {
                switch currentScope {
                case .automatic: queryScope = context?.selectedText?.isEmpty == false ? .selection : .page
                case .page: queryScope = .page
                case .selection: queryScope = .selection
                }
            }
            snapshot = try ReadingQuerySnapshot.freeze(scope: queryScope, in: project, context: scope == .current ? context : nil)
        }
        let finalSnapshot: ReadingQuerySnapshot
        var safe: BookProject
        if let frozen {
            finalSnapshot = snapshot
            safe = frozen.project
        } else {
            // A source-bound note needs complete local provenance. Linking it
            // to an object alone cannot admit material from later in the book.
            let documents = original.activeDocuments.filter { document in
                if !document.evidence.isEmpty { return document.evidence.allSatisfy(snapshot.admits) }
                return scope == .book && boundary.allowedUnitIDs == nil
            }
            finalSnapshot = try ReadingQuerySnapshot.freeze(scope: snapshot.scope, in: project,
                context: snapshot.scope == .book ? nil : context, appendedDocumentIDs: documents.map(\.id))
            let session = ReadingQuerySession(snapshot: finalSnapshot, history: [], loader: nil, providedDocuments: [:], project: project)
            safe = session.scopedKnowledgeProject() ?? project
            safe.units = project.units.filter { finalSnapshot.sourceSlice(id: $0.id) != nil }
        }
        var objects = try TemporalKnowledgeRuntime.objects(in: safe, boundary: .all)
        let visible = Set(objects.map(\.id))
        objects = objects.map { original in
            var object = original
            object.references = object.references.mapValues { $0.filter { visible.contains($0) || finalSnapshot.sourceSlice(id: $0) != nil } }
            return object
        }
        // Legacy relations have no independent endpoint adapter; both endpoints
        // must survive exact evidence slicing before they become graph lines.
        safe.relations = safe.relations.filter { visible.contains($0.fromID) && visible.contains($0.toID) }
        let objectsByID = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let anchors = Dictionary(((safe.temporalKnowledge?.anchors ?? []) + (safe.readingExperience?.anchors ?? []))
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let order = Dictionary(original.units.map { ($0.id, $0.order) }, uniquingKeysWith: { first, _ in first })
        var destinations: [String: [ReadingEvidenceDestination]] = [:]
        var inferenceDestinations: [String: [ReadingEvidenceDestination]] = [:]
        if includeEventDestinations {
            // Explicit whole-book component projections can return the saved
            // book unchanged. Narrower projections already validate anchors.
            let admitsAnchor: (SourceAnchor) -> Bool = finalSnapshot.scope == .book
                ? frozen?.sources.anchorAdmitter(bookID: original.id, sourceHash: original.sourceHash) ?? { _ in true }
                : { _ in true }
            let dateAnchors = Dictionary((safe.temporalKnowledge?.eventMetadata ?? []).map { ($0.eventID, $0.dateSourceAnchorIDs) },
                uniquingKeysWith: { first, _ in first })
            for object in objects where object.kind == .event {
                try Task.checkCancellation()
                let exact = object.sourceAnchorIDs.compactMap { anchors[$0] }.filter(admitsAnchor)
                destinations[object.id] = ReadingEvidenceDestination.ordered(
                    evidence: object.evidence.filter(finalSnapshot.admits), anchors: exact, unitOrder: order)
                if object.temporalExtent?.isInferredDate == true || object.temporalExtent?.precision == .monthDay {
                    let premises = dateAnchors[object.id]?.compactMap { anchors[$0] }.filter(admitsAnchor) ?? exact
                    inferenceDestinations[object.id] = ReadingEvidenceDestination.ordered(
                        evidence: [], anchors: premises, unitOrder: order)
                }
            }
        }
        var tiedOrders = Set<Int>()
        if locateOrderTies {
            var seen = Set<Int>()
            for object in objects {
                if let first = object.evidence.compactMap({ order[$0.unitID] }).min(), !seen.insert(first).inserted {
                    tiedOrders.insert(first)
                }
            }
        }
        let located = objects.filter { object in
            (locateEvents && object.kind == .event)
                || (!tiedOrders.isEmpty && object.evidence.compactMap { order[$0.unitID] }.min().map(tiedOrders.contains) == true)
        }
        let positions = located.isEmpty ? [:] : try locateSourcePositions(located, anchors: anchors, snapshot: finalSnapshot, in: original)
        return ScopeBase(project: safe, snapshot: finalSnapshot, objects: objects, objectsByID: objectsByID,
            names: objectsByID.mapValues(\.name), objectIDs: Set(objectsByID.keys),
            anchorsByID: anchors, order: order, eventDestinations: destinations, dateInferenceDestinations: inferenceDestinations,
            sourcePositions: positions, diagnostics: diagnostics)
    }

    private static func locateSourcePositions(_ objects: [TypedObject], anchors: [String: SourceAnchor],
                                              snapshot: ReadingQuerySnapshot, in project: BookProject) throws -> [String: CompositionItem.SourcePosition] {
        let units = Dictionary(project.units.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var canonicalText: [String: NSString] = [:]
        var anchorResolvers: [String: (SourceAnchor) throws -> ResolvedSourceAnchor] = [:]
        var result: [String: CompositionItem.SourcePosition] = [:]
        for object in objects {
            try Task.checkCancellation()
            let proofs = object.sourceAnchorIDs.compactMap { anchors[$0] }
            let directUnitIDs = object.evidence.map(\.unitID)
            let sourceUnits = object.temporalExtent?.hasCalendarDate == true && !directUnitIDs.isEmpty
                ? directUnitIDs : directUnitIDs + proofs.map(\.unitID)
            let admittedUnitIDs = Set(sourceUnits.filter {
                snapshot.sourceSlice(id: $0) != nil
            })
            guard let firstOrder = admittedUnitIDs.compactMap({ units[$0]?.order }).min() else { continue }
            var offsets: [Int] = []
            for unitID in admittedUnitIDs {
                guard let unit = units[unitID], unit.order == firstOrder,
                      let slice = snapshot.sourceSlice(id: unitID) else { continue }
                let text = canonicalText[unitID] ?? (unit.text as NSString)
                canonicalText[unitID] = text
                let allowed = slice.sourceRange.map { $0.startUTF16..<$0.endUTF16 } ?? (0..<text.length)
                func admits(_ range: NSRange) -> Bool {
                    range.length < text.length && range.location >= allowed.lowerBound && NSMaxRange(range) <= allowed.upperBound
                }
                for anchor in proofs where anchor.unitID == unitID && anchor.quote.utf16.count < text.length {
                    if anchorResolvers[unitID] == nil {
                        let singleUnit = BookProject(id: project.id, title: project.title, originalName: project.originalName,
                            sourceHash: project.sourceHash, units: [unit])
                        anchorResolvers[unitID] = try? ReadingExperienceRuntime.anchorResolver(sourceHash: project.sourceHash, unitID: unitID, in: singleUnit)
                    }
                    if let resolved = try? anchorResolvers[unitID]?(anchor), admits(resolved.range) {
                        offsets.append(resolved.utf16Location)
                    }
                }
                // Page-wide evidence gives no position within the page. A
                // bare quote must be unique in the original unit, even when
                // the active reading range admits only one of its occurrences.
                for evidence in object.evidence where evidence.unitID == unitID && evidence.quote.utf16.count < text.length {
                    if let range = NativeQuoteRangeMatcher.range(of: evidence.quote, in: text), admits(range) {
                        offsets.append(range.location)
                    }
                }
            }
            if let offset = offsets.min() { result[object.id] = .init(unitOrder: firstOrder, offsetUTF16: offset) }
        }
        return result
    }

    private static func item(_ object: TypedObject, in base: ScopeBase) -> CompositionItem {
        CompositionItem(id: object.id, objectID: object.id, documentID: object.kind == .document ? object.id : nil,
            unitID: object.evidence.first?.unitID, anchorID: object.sourceAnchorIDs.first, title: object.name, summary: object.summary,
            kind: object.kind.rawValue, typeID: object.typeID, fields: object.fields, evidence: object.evidence, references: object.references,
            latitude: object.latitude, longitude: object.longitude, extent: object.temporalExtent,
            sourceOrder: object.evidence.compactMap { base.order[$0.unitID] }.min(),
            sourceDestinations: base.eventDestinations[object.id] ?? [],
            dateInferenceDestinations: base.dateInferenceDestinations[object.id] ?? [],
            eventSourcePosition: object.kind == .event ? base.sourcePositions[object.id] : nil)
    }
    private static func timedItem(_ original: CompositionItem, base: ScopeBase, at point: TemporalQueryPoint, scope: CompositionScope, queries: inout TemporalQueryCache) throws -> CompositionItem {
        try Task.checkCancellation()
        guard original.kind == TypedObjectKind.entity.rawValue, let id = original.objectID else { return original }
        let snapshot = try queries.entity(id: id, scope: scope, base: base, point: point, window: nil)
        var row = original
        func description(_ values: [EntityPresence]) -> String {
            values.prefix(8).map { value in
                let place = value.placeID.flatMap { base.names[$0] }.map { " · " + $0 } ?? ""
                return value.action + place + (value.extent.sourceText.isEmpty ? "" : " · " + value.extent.sourceText)
            }.joined(separator: "\n")
        }
        // Time-specific actions come from independent anchored records. A card
        // cannot carry its last known action forward into an unrecorded period.
        row.fields["此时行动"] = snapshot.presences.isEmpty ? "没有已核实的行动记录" : description(snapshot.presences)
        if !snapshot.uncertainPresences.isEmpty { row.fields["时间待考的记录"] = description(snapshot.uncertainPresences) }
        row.references["currentEvents"] = snapshot.events.filter { $0.match != .outside }.map { $0.object.id }
        let ids = Set((snapshot.presences + snapshot.uncertainPresences).flatMap(\.sourceAnchorIDs))
        let anchors = (base.project.temporalKnowledge?.anchors ?? []) + (base.project.readingExperience?.anchors ?? [])
        var seen = Set(row.evidence)
        row.evidence += anchors.filter { ids.contains($0.id) }.map { Evidence(unitID: $0.unitID, quote: $0.quote) }.filter { seen.insert($0).inserted }
        return row
    }
    private static func relatedIDs(_ relation: CompositionSelectionRelation, selected: Set<String>, base: ScopeBase,
                                   events: [TemporalEventSnapshot], relations: [TemporalRelationSnapshot], point: TemporalQueryPoint?,
                                   window: TemporalQueryWindow?, scope: CompositionScope, queries: inout TemporalQueryCache) throws -> Set<String> {
        if relation == .none { return base.objectIDs }
        guard !selected.isEmpty else { return [] }
        var result = Set<String>()
        switch relation {
        case .none: break
        case .selected: result = selected
        case .neighbors:
            result = selected
            for value in relations where selected.contains(value.relation.fromID) || selected.contains(value.relation.toID) {
                try Task.checkCancellation(); result.formUnion([value.relation.fromID, value.relation.toID])
            }
        case .participants:
            let links = try queries.relations(collection: .participations, scope: scope, base: base, events: events, point: point, window: window)
            for value in links where selected.contains(value.relation.toID) { result.insert(value.relation.fromID) }
        case .places:
            for event in events where selected.contains(event.object.id) { result.formUnion(event.object.references["places"] ?? []) }
            for id in selected where base.objectsByID[id]?.kind == .entity {
                try Task.checkCancellation()
                let snapshot = try queries.entity(id: id, scope: scope, base: base, point: point, window: window)
                result.formUnion(snapshot.footprints.compactMap(\.placeID))
            }
        case .events:
            let links = try queries.relations(collection: .participations, scope: scope, base: base, events: events, point: point, window: window)
            for value in links where selected.contains(value.relation.fromID) { result.insert(value.relation.toID) }
            for event in events where !selected.isDisjoint(with: event.object.references["places"] ?? []) { result.insert(event.object.id) }
        case .documents:
            for document in base.project.activeDocuments where !Set(document.linkedIDs).isDisjoint(with: selected) { result.insert(document.id) }
        }
        return result.intersection(base.objectIDs)
    }
    private static func points(for items: [CompositionItem], base: ScopeBase, events: [String: TemporalEventSnapshot], at point: TemporalQueryPoint?,
                               within window: TemporalQueryWindow?, scope: CompositionScope, queries: inout TemporalQueryCache) throws -> [CompositionMapPoint] {
        var result: [CompositionMapPoint] = []
        var seen = Set<String>()
        let locations = TemporalKnowledgeRuntime.locationEntityIDs(in: base.project)
        let families = SpatialMarkerSeeds.familyRoots(objects: base.objects)
        func append(id: String, target: String, place: TypedObject, title: String, subtitle: String, evidence: [Evidence], kind: String,
                    markerKind: String? = nil) {
            guard let latitude = place.latitude, let longitude = place.longitude, latitude.isFinite, longitude.isFinite,
                  (-90...90).contains(latitude), (-180...180).contains(longitude), result.count <= 400, seen.insert(id).inserted else { return }
            result.append(CompositionMapPoint(id: id, targetID: target, title: title, subtitle: subtitle,
                latitude: latitude, longitude: longitude, evidence: evidence, kind: kind, markerKind: markerKind,
                affinityID: families[target], affinityTitle: families[target].flatMap { base.objectsByID[$0]?.name }))
        }
        for row in items {
            try Task.checkCancellation()
            guard let id = row.objectID, let object = base.objectsByID[id] else { continue }
            if object.kind == .entity {
                // A person's unqualified stored coordinate is not a dated
                // presence. Fixed geographic objects may remain on the map.
                if locations.contains(object.id) {
                    append(id: "entity." + id, target: id, place: object, title: object.name, subtitle: object.locationNote ?? "", evidence: object.evidence, kind: "entityLocation")
                }
                let snapshot = try queries.entity(id: id, scope: scope, base: base, point: point, window: window)
                for presence in snapshot.footprints {
                    try Task.checkCancellation()
                    guard let placeID = presence.placeID, let place = base.objectsByID[placeID] else { continue }
                    let anchors = (base.project.temporalKnowledge?.anchors ?? []) + (base.project.readingExperience?.anchors ?? [])
                    let evidence = anchors.filter { presence.sourceAnchorIDs.contains($0.id) }.map { Evidence(unitID: $0.unitID, quote: $0.quote) }
                    append(id: "presence." + presence.id, target: id, place: place, title: object.name, subtitle: presence.action + " · " + presence.extent.sourceText, evidence: evidence, kind: "presence")
                    if result.count > 400 { return result }
                }
            } else if let event = events[id] {
                for placeID in event.object.references["places"] ?? [] {
                    guard let place = base.objectsByID[placeID] else { continue }
                    let timeStatus = event.match == .unknown ? "时间未明" : event.match == .possible ? "时间待考" : ""
                    let subtitle = [place.name, event.extent.sourceText, timeStatus].filter { !$0.isEmpty }.joined(separator: " · ")
                    append(id: CompositionMapPoint.eventLocationID(eventID: id, placeID: placeID), target: id, place: place, title: object.name,
                        subtitle: subtitle, evidence: event.object.evidence, kind: "eventLocation",
                        markerKind: event.metadata?.kind)
                    if result.count > 400 { return result }
                }
            }
        }
        return result
    }
    private static func documentEdges(in project: BookProject, documentIDs: Set<String>) throws -> (edges: [CompositionEdge], usesMounts: Bool) {
        var mounted = Set<String>()
        let nodeTargets = Dictionary(project.nodes.compactMap { node -> (String, [String])? in
            let ids = Set([node.targetID] + (node.documentIDs ?? [])).intersection(documentIDs).sorted()
            guard !ids.isEmpty else { return nil }
            if ids.count != 1 || ids.first != node.targetID { mounted.insert(node.id) }
            return (node.id, ids)
        }, uniquingKeysWith: { first, _ in first })
        var result: [CompositionEdge] = [], seen = Set<String>(), usesMounts = false
        for edge in project.edges {
            try Task.checkCancellation()
            guard let fromIDs = nodeTargets[edge.fromID], let toIDs = nodeTargets[edge.toID] else { continue }
            let expanded = mounted.contains(edge.fromID) || mounted.contains(edge.toID)
            for from in fromIDs {
                for to in toIDs where from != to {
                    try Task.checkCancellation()
                    let id = expanded ? edge.id + "." + from + "." + to : edge.id
                    guard seen.insert(id).inserted else { continue }
                    if expanded { usesMounts = true }
                    result.append(CompositionEdge(id: id, fromID: from, toID: to, label: expanded ? "节点关联 · " + edge.label : edge.label, kind: "layout"))
                    // One extra edge communicates truncation without expanding
                    // an unbounded Cartesian product of mounted documents.
                    if result.count > 800 { return (result, usesMounts) }
                }
            }
        }
        return (result, usesMounts)
    }
    private static func field(_ field: String, in item: CompositionItem) -> String {
        switch field { case "name": return item.title; case "summary": return item.summary; case "kind": return item.kind
        case "typeID": return item.typeID ?? ""; case "origin": return item.fields["origin"] ?? ""
        case "parentEventID": return item.references["parentEvent"]?.first ?? ""
        default: return field.hasPrefix("properties.") ? item.fields[String(field.dropFirst(11))] ?? "" : "" }
    }
    /// Read-only, already scoped object values. Missing is distinct from a claim
    /// that the original book does not contain this information.
    public static func tableValue(_ field: String, in item: CompositionItem) -> String? {
        let value = self.field(field, in: item)
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
    }

    public static func tableDisplayValue(_ field: String, in item: CompositionItem, typeName: String? = nil) -> String? {
        if field == "properties.dateText", item.kind == "event", let extent = item.extent {
            return TemporalDatePresentation.summary(extent)
        }
        guard let value = tableValue(field, in: item) else { return nil }
        switch field {
        case "kind": return ["entity": "要素", "event": "事件", "document": "笔记"][value] ?? "要素"
        case "typeID": return typeName ?? ["event": "事件", "document": "笔记"][value] ?? "要素"
        case "origin": return ["user": "我的笔记", "saved-answer": "保存的 AI 回答", "ai": "保存的 AI 回答", "import": "导入笔记"][value] ?? value
        default: return value
        }
    }

    /// Keep the declaration intact. A limited projection cannot prove a column
    /// is empty. Selection within a table does not enter this calculation.
    public static func emptyTableFields(_ columns: [CompositionTableColumn], items: [CompositionItem], partial: Bool) -> Set<String> {
        guard !items.isEmpty, !partial else { return [] }
        return Set(columns.lazy.map(\.field).filter { field in
            field != "name" && !items.contains { tableDisplayValue(field, in: $0) != nil }
        })
    }
    private static func matches(_ value: String, filter: CompositionFilter) -> Bool {
        switch filter.operation { case .exists: return !value.isEmpty; case .equals: return value == filter.value
        case .contains: return filter.value.map { value.localizedCaseInsensitiveContains($0) } ?? false
        case .oneOf: return filter.values?.contains(value) ?? false }
    }
    private static func unique(_ ids: [String]) throws {
        guard Set(ids).count == ids.count else { throw invalid("组合声明含重复ID。") }; for id in ids { try identifier(id) }
    }
    static func validIdentifier(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "_.-".unicodeScalars.contains(scalar))
        }
    }
    private static func identifier(_ id: String) throws {
        guard validIdentifier(id) else { throw invalid("组合ID必须是1至128位ASCII字母、数字、点、下划线或短横线。") }
    }
    private static func invalid(_ message: String) -> ReadingError { .invalid(message) }
}
