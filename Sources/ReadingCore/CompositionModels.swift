import Foundation

public enum CompositionCollection: String, Codable, CaseIterable, Sendable {
    case objects, events, relations, documents, evidence
    /// Read-only entity–event links from shared participation records. Rendering
    /// these links must never create a second set of knowledge relations.
    case participations
}
public enum CompositionScope: String, Codable, Hashable, Sendable { case current, book }
/// Host query policy only. A word used to locate an inline card need not narrow
/// its automatic component to that word; explicit selection queries stay exact.
public enum CompositionCurrentScope: Equatable, Sendable { case automatic, page, selection }
public enum CompositionMapTimeMode: String, CaseIterable, Hashable, Sendable { case instant, windowFootprints }
public enum CompositionSelectionRelation: String, Codable, Sendable { case none, selected, neighbors, participants, places, events, documents }
public enum CompositionSort: String, Codable, Sendable { case name, sourceOrder, time }
public enum CompositionFilterOperation: String, Codable, Sendable { case equals, contains, oneOf, exists }
public enum CompositionTraversalDirection: String, Codable, CaseIterable, Hashable, Sendable { case outgoing, incoming, both }
public enum CompositionPrimitive: String, Codable, CaseIterable, Sendable {
    case objectList = "object.list", objectDetail = "object.detail", sourceExcerpt = "source.excerpt", markdown = "document.markdown"
    case map = "geo.map", timeline = "time.axis", relations = "relation.graph", documentGraph = "document.graph"
    case table = "object.table"
}
public enum CompositionLayoutKind: String, Codable, Sendable { case row, column, tabs, overlay, part }
/// Layout-only behavior; shared facts stay in the same canonical collections.
public enum CompositionLayoutPresentation: String, Codable, Sendable { case docked, contextual }

public struct CompositionFilter: Codable, Hashable, Sendable {
    public var field: String
    public var operation: CompositionFilterOperation
    public var value: String?
    public var values: [String]?
    public init(field: String, operation: CompositionFilterOperation, value: String? = nil, values: [String]? = nil) {
        self.field = field; self.operation = operation; self.value = value; self.values = values
    }
    private enum CodingKeys: String, CodingKey, CaseIterable { case field, operation, value, values }
    public init(from decoder: Decoder) throws {
        try compositionKeys(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        field = try c.decode(String.self, forKey: .field); operation = try c.decode(CompositionFilterOperation.self, forKey: .operation)
        value = try c.decodeIfPresent(String.self, forKey: .value); values = try c.decodeIfPresent([String].self, forKey: .values)
    }
}

/// Refines the existing neighbors query. Absent means the original one-hop
/// behavior; no declarations execute code or invent transitive book facts.
public struct CompositionTraversal: Codable, Hashable, Sendable {
    public var labels: [String]
    public var direction: CompositionTraversalDirection
    public var depth: Int
    public var maxNodes: Int
    public var maxEdges: Int
    public init(labels: [String] = [], direction: CompositionTraversalDirection = .both, depth: Int = 1, maxNodes: Int = 100, maxEdges: Int = 400) {
        self.labels = labels; self.direction = direction; self.depth = depth; self.maxNodes = maxNodes; self.maxEdges = maxEdges
    }
    private enum CodingKeys: String, CodingKey, CaseIterable { case labels, direction, depth, maxNodes, maxEdges }
    public init(from decoder: Decoder) throws {
        try compositionKeys(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        labels = try c.decodeIfPresent([String].self, forKey: .labels) ?? []
        direction = try c.decodeIfPresent(CompositionTraversalDirection.self, forKey: .direction) ?? .both
        depth = try c.decodeIfPresent(Int.self, forKey: .depth) ?? 1
        maxNodes = try c.decodeIfPresent(Int.self, forKey: .maxNodes) ?? 100
        maxEdges = try c.decodeIfPresent(Int.self, forKey: .maxEdges) ?? 400
    }
}

public struct CompositionTableColumn: Codable, Hashable, Sendable {
    public var field: String
    public var title: String?
    public init(field: String, title: String? = nil) { self.field = field; self.title = title }
    private enum CodingKeys: String, CodingKey, CaseIterable { case field, title }
    public init(from decoder: Decoder) throws {
        try compositionKeys(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        field = try c.decode(String.self, forKey: .field); title = try c.decodeIfPresent(String.self, forKey: .title)
    }
}

public struct CompositionDataSource: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var collection: CompositionCollection
    public var scope: CompositionScope
    public var typeIDs: [String]
    public var selectionGroup: String
    public var timeGroup: String
    public var relation: CompositionSelectionRelation
    public var filters: [CompositionFilter]
    public var sort: CompositionSort
    public var limit: Int
    public var traversal: CompositionTraversal?
    public var includeSelected: Bool?
    public init(id: String, collection: CompositionCollection, scope: CompositionScope = .current, typeIDs: [String] = [], selectionGroup: String = "main", timeGroup: String = "main", relation: CompositionSelectionRelation = .none, filters: [CompositionFilter] = [], sort: CompositionSort = .sourceOrder, limit: Int = 100, traversal: CompositionTraversal? = nil, includeSelected: Bool? = nil) {
        self.id = id; self.collection = collection; self.scope = scope; self.typeIDs = typeIDs; self.selectionGroup = selectionGroup; self.timeGroup = timeGroup
        self.relation = relation; self.filters = filters; self.sort = sort; self.limit = limit
        self.traversal = traversal; self.includeSelected = includeSelected
    }
    private enum CodingKeys: String, CodingKey, CaseIterable { case id, collection, scope, typeIDs, selectionGroup, timeGroup, relation, filters, sort, limit, traversal, includeSelected }
    public init(from decoder: Decoder) throws {
        try compositionKeys(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); collection = try c.decode(CompositionCollection.self, forKey: .collection)
        scope = try c.decodeIfPresent(CompositionScope.self, forKey: .scope) ?? .current; typeIDs = try c.decodeIfPresent([String].self, forKey: .typeIDs) ?? []
        selectionGroup = try c.decodeIfPresent(String.self, forKey: .selectionGroup) ?? "main"; timeGroup = try c.decodeIfPresent(String.self, forKey: .timeGroup) ?? "main"
        relation = try c.decodeIfPresent(CompositionSelectionRelation.self, forKey: .relation) ?? .none; filters = try c.decodeIfPresent([CompositionFilter].self, forKey: .filters) ?? []
        sort = try c.decodeIfPresent(CompositionSort.self, forKey: .sort) ?? .sourceOrder; limit = try c.decodeIfPresent(Int.self, forKey: .limit) ?? 100
        traversal = try c.decodeIfPresent(CompositionTraversal.self, forKey: .traversal)
        includeSelected = try c.decodeIfPresent(Bool.self, forKey: .includeSelected)
    }
}

/// Optional headings over shared events in this timeline's own scoped source.
public struct TimelineProgressGroup: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var eventIDs: [String]

    public init(id: String, title: String, eventIDs: [String]) {
        self.id = id
        self.title = title
        self.eventIDs = eventIDs
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case id, title, eventIDs }
    public init(from decoder: Decoder) throws {
        try compositionKeys(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)))
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        eventIDs = try container.decode([String].self, forKey: .eventIDs)
    }
}

public struct CompositionPart: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var primitive: CompositionPrimitive
    public var sourceID: String
    public var title: String
    public var selectionGroup: String
    public var timeGroup: String
    public var columns: [CompositionTableColumn]?
    /// A map may draw shared actions independently of its event/place markers.
    public var routeSourceID: String?
    /// Visual material choices only; kind names remain free shared knowledge.
    public var markerAssets: [String: String]?
    public var markerOverrides: SpatialMarkerOverrides?
    public var timelineTracks: [CompositionTimelineTrack]?
    public var progressGroups: [TimelineProgressGroup]?
    public init(id: String, primitive: CompositionPrimitive, sourceID: String, title: String = "", selectionGroup: String = "main", timeGroup: String = "main", columns: [CompositionTableColumn]? = nil, routeSourceID: String? = nil, markerAssets: [String: String]? = nil, markerOverrides: SpatialMarkerOverrides? = nil, timelineTracks: [CompositionTimelineTrack]? = nil, progressGroups: [TimelineProgressGroup]? = nil) {
        self.id = id; self.primitive = primitive; self.sourceID = sourceID; self.title = title; self.selectionGroup = selectionGroup; self.timeGroup = timeGroup
        self.columns = columns; self.routeSourceID = routeSourceID; self.markerAssets = markerAssets; self.markerOverrides = markerOverrides; self.timelineTracks = timelineTracks
        self.progressGroups = progressGroups
    }
    private enum CodingKeys: String, CodingKey, CaseIterable { case id, primitive, sourceID, title, selectionGroup, timeGroup, columns, routeSourceID, markerAssets, markerOverrides, timelineTracks, progressGroups }
    public init(from decoder: Decoder) throws {
        try compositionKeys(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); primitive = try c.decode(CompositionPrimitive.self, forKey: .primitive); sourceID = try c.decode(String.self, forKey: .sourceID)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""; selectionGroup = try c.decodeIfPresent(String.self, forKey: .selectionGroup) ?? "main"
        timeGroup = try c.decodeIfPresent(String.self, forKey: .timeGroup) ?? "main"
        columns = try c.decodeIfPresent([CompositionTableColumn].self, forKey: .columns)
        routeSourceID = try c.decodeIfPresent(String.self, forKey: .routeSourceID)
        markerAssets = try c.decodeIfPresent([String: String].self, forKey: .markerAssets)
        markerOverrides = try c.decodeIfPresent(SpatialMarkerOverrides.self, forKey: .markerOverrides)
        timelineTracks = try c.decodeIfPresent([CompositionTimelineTrack].self, forKey: .timelineTracks)
        progressGroups = try c.decodeIfPresent([TimelineProgressGroup].self, forKey: .progressGroups)
    }
}

public struct CompositionLayoutNode: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: CompositionLayoutKind
    public var children: [String]
    public var partID: String?
    public var fraction: Double?
    public var dock: FloatingPanelDock?
    public var presentation: CompositionLayoutPresentation?
    /// Preferred screen height for an overlay card; content remains scrollable.
    public var preferredHeight: Double?
    public init(id: String, kind: CompositionLayoutKind, children: [String] = [], partID: String? = nil, fraction: Double? = nil, dock: FloatingPanelDock? = nil, presentation: CompositionLayoutPresentation? = nil, preferredHeight: Double? = nil) {
        self.id = id; self.kind = kind; self.children = children; self.partID = partID; self.fraction = fraction; self.dock = dock; self.presentation = presentation; self.preferredHeight = preferredHeight
    }
    private enum CodingKeys: String, CodingKey, CaseIterable { case id, kind, children, partID, fraction, dock, presentation, preferredHeight }
    public init(from decoder: Decoder) throws {
        try compositionKeys(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); kind = try c.decode(CompositionLayoutKind.self, forKey: .kind); children = try c.decodeIfPresent([String].self, forKey: .children) ?? []
        partID = try c.decodeIfPresent(String.self, forKey: .partID); fraction = try c.decodeIfPresent(Double.self, forKey: .fraction)
        preferredHeight = try c.decodeIfPresent(Double.self, forKey: .preferredHeight)
        presentation = try c.decodeIfPresent(CompositionLayoutPresentation.self, forKey: .presentation)
        if let raw = try c.decodeIfPresent(String.self, forKey: .dock) {
            guard let value = FloatingPanelDock(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(forKey: .dock, in: c, debugDescription: "未知组合面板停靠位置。")
            }
            dock = value
        } else { dock = nil }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(kind, forKey: .kind); try c.encode(children, forKey: .children)
        try c.encodeIfPresent(partID, forKey: .partID); try c.encodeIfPresent(fraction, forKey: .fraction); try c.encodeIfPresent(dock?.rawValue, forKey: .dock)
        try c.encodeIfPresent(presentation, forKey: .presentation)
        try c.encodeIfPresent(preferredHeight, forKey: .preferredHeight)
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.children == rhs.children && lhs.partID == rhs.partID && lhs.fraction == rhs.fraction && lhs.dock?.rawValue == rhs.dock?.rawValue && lhs.presentation == rhs.presentation && lhs.preferredHeight == rhs.preferredHeight
    }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id); hasher.combine(kind); hasher.combine(children); hasher.combine(partID); hasher.combine(fraction); hasher.combine(dock?.rawValue)
        hasher.combine(presentation); hasher.combine(preferredHeight)
    }
}

/// Only references and presentation rules; no book facts, Markdown bodies or code.
public struct CompositionDefinition: Codable, Hashable, Sendable {
    public var version: Int
    public var sources: [CompositionDataSource]
    public var parts: [CompositionPart]
    public var layout: [CompositionLayoutNode]
    public var rootID: String
    public init(version: Int = 1, sources: [CompositionDataSource], parts: [CompositionPart], layout: [CompositionLayoutNode], rootID: String) {
        self.version = version; self.sources = sources; self.parts = parts; self.layout = layout; self.rootID = rootID
    }
    private enum CodingKeys: String, CodingKey, CaseIterable { case version, sources, parts, layout, rootID }
    public init(from decoder: Decoder) throws {
        try compositionKeys(decoder, allowed: Set(CodingKeys.allCases.map(\.rawValue)))
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1; sources = try c.decode([CompositionDataSource].self, forKey: .sources)
        parts = try c.decode([CompositionPart].self, forKey: .parts); layout = try c.decode([CompositionLayoutNode].self, forKey: .layout); rootID = try c.decode(String.self, forKey: .rootID)
        // Only omitted fields inherit a connected group's unique name. Existing
        // encoded layouts always contain explicit names and remain unchanged.
        resolveGroupDefaults(sourceGroups: try c.decode([CompositionGroupDeclaration].self, forKey: .sources),
                             partGroups: try c.decode([CompositionGroupDeclaration].self, forKey: .parts))
    }
}

public struct CompositionItem: Identifiable, Hashable, Sendable {
    struct SourcePosition: Hashable, Sendable {
        let unitOrder: Int
        let offsetUTF16: Int
    }
    public var id: String
    public var objectID: String?
    public var documentID: String?
    public var unitID: String?
    public var anchorID: String?
    public var title: String
    public var summary: String
    public var kind: String
    public var typeID: String?
    public var fields: [String: String]
    public var evidence: [Evidence]
    public var references: [String: [String]]
    public var latitude: Double?
    public var longitude: Double?
    public var extent: TemporalExtent?
    public var sourceOrder: Int?
    public var sourceExtent: TemporalExtent? = nil
    public var sourceDestinations: [ReadingEvidenceDestination] = []
    public var dateInferenceDestinations: [ReadingEvidenceDestination] = []
    var eventSourcePosition: SourcePosition? = nil
}
public struct CompositionEdge: Identifiable, Hashable, Sendable {
    public var id: String; public var fromID: String; public var toID: String; public var label: String; public var kind: String
    public var temporalMatch: TemporalMatch? = nil
    public var evidence: [Evidence] = []
}
public struct CompositionMapPoint: Identifiable, Hashable, Sendable {
    public var id: String; public var targetID: String; public var title: String; public var subtitle: String
    public var latitude: Double; public var longitude: Double; public var evidence: [Evidence]; public var kind: String
    public var markerKind: String? = nil
    public var affinityID: String? = nil
    public var affinityTitle: String? = nil
    static func eventLocationID(eventID: String, placeID: String) -> String { "event." + eventID + "." + placeID }
    public init(id: String, targetID: String, title: String, subtitle: String, latitude: Double, longitude: Double,
                evidence: [Evidence], kind: String, markerKind: String? = nil, affinityID: String? = nil, affinityTitle: String? = nil) {
        self.id = id; self.targetID = targetID; self.title = title; self.subtitle = subtitle
        self.latitude = latitude; self.longitude = longitude; self.evidence = evidence; self.kind = kind
        self.markerKind = markerKind; self.affinityID = affinityID; self.affinityTitle = affinityTitle
    }
}
public struct CompositionProjection: Sendable {
    public var items: [CompositionItem]; public var edges: [CompositionEdge]; public var mapPoints: [CompositionMapPoint]
    public var total: Int; public var partial: Bool; public var diagnostics: [String]
    public var mapRoutes: [SpatialRoute] = []
    public var mapAreas: [SpatialArea] = []
}

extension CompositionPart {
    public func mapRouteProjection(in projections: [String: CompositionProjection]) -> CompositionProjection? {
        routeSourceID.flatMap { projections[$0] } ?? projections[sourceID]
    }
}

private struct CompositionKey: CodingKey {
    let stringValue: String; var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }; init?(intValue: Int) { return nil }
}
private func compositionKeys(_ decoder: Decoder, allowed: Set<String>) throws {
    let c = try decoder.container(keyedBy: CompositionKey.self)
    guard Set(c.allKeys.map(\.stringValue)).isSubset(of: allowed) else { throw ReadingError.invalid("组合组件包含未实现的字段；不执行代码、路径或任意请求。") }
}
