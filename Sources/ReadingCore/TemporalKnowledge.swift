import Foundation

public enum BookGenre: String, Codable, CaseIterable, Hashable, Sendable { case history, warfare, fiction, argument, textbook }

/// Reader-editable classification. It does not assert that a novel is history.
public struct BookProfile: Codable, Hashable, Sendable {
    public var genres: [BookGenre]
    public var customGenres: [String]
    public var entityTypeIDs: [String]
    public var locationTypeIDs: [String]
    public var methodIDs: [String]
    public var rendererIDs: [String]
    public var timeSystem: String?
    public var avoidsSpoilers: Bool
    public init(genres: [BookGenre] = [], customGenres: [String] = [], entityTypeIDs: [String] = [], locationTypeIDs: [String] = [], methodIDs: [String] = [], rendererIDs: [String] = [], timeSystem: String? = nil, avoidsSpoilers: Bool = true) {
        self.genres = genres; self.customGenres = customGenres; self.entityTypeIDs = entityTypeIDs; self.locationTypeIDs = locationTypeIDs
        self.methodIDs = methodIDs; self.rendererIDs = rendererIDs; self.timeSystem = timeSystem; self.avoidsSpoilers = avoidsSpoilers
    }
}

public enum KnowledgeAssertion: String, Codable, Hashable, Sendable { case explicit, inferred, unknown }
public enum TemporalPrecision: String, Codable, Hashable, Sendable { case unknown, year, month, day, narrative, monthDay }
public enum TemporalUncertainty: String, Codable, Hashable, Sendable { case exact, approximate, disputed, unknown }
public enum TemporalExtentKind: String, Codable, Hashable, Sendable { case point, interval, uncertainRange }

/// Numeric dates are comparable only inside the same explicitly named calendar.
/// Source labels such as a reign year remain in sourceText; no conversion is inferred.
public struct TemporalDate: Codable, Hashable, Sendable {
    public var year: Int
    public var month: Int?
    public var day: Int?
    public init(year: Int, month: Int? = nil, day: Int? = nil) { self.year = year; self.month = month; self.day = day }
}

public struct TemporalExtent: Codable, Hashable, Sendable {
    public var sourceText: String
    public var calendar: String?
    /// Only a supplemental inference may carry bounds in two source calendars.
    /// Each bound keeps its own precision. The numbers are never subtracted.
    public var endCalendar: String? = nil
    public var start: TemporalDate?
    public var end: TemporalDate?
    public var precision: TemporalPrecision
    public var uncertainty: TemporalUncertainty
    public var kind: TemporalExtentKind
    public var narrativeStart: Int?
    public var narrativeEnd: Int?
    /// Comparable narrative numbers must name the same scale. Nil retains the
    /// legacy payload; source-order uses actual SourceUnit.order, not chapters.
    public var narrativeDomain: String? = nil
    /// Evidence for the time itself; nil preserves older records without migration.
    public var assertion: KnowledgeAssertion?
    public var explanation: String?
    /// Set on the read projection of a separately anchored month and day.
    public var recordedRole: RecordedEventDay.Role? = nil
    public var hasCalendarDate: Bool {
        [.year, .month, .day].contains(precision) && calendar?.isEmpty == false && (start != nil || end != nil)
    }
    public var isInferredDate: Bool { assertion == .inferred && hasCalendarDate }
    var hasInferredDateAssociation: Bool {
        isInferredDate || (precision == .monthDay && recordedRole == .occurrence && assertion == .inferred)
    }
    public var isCrossEraRange: Bool { endCalendar != nil }
    public init(sourceText: String = "", calendar: String? = nil, start: TemporalDate? = nil, end: TemporalDate? = nil, precision: TemporalPrecision = .unknown, uncertainty: TemporalUncertainty = .unknown, kind: TemporalExtentKind = .point, narrativeStart: Int? = nil, narrativeEnd: Int? = nil, assertion: KnowledgeAssertion? = nil, explanation: String? = nil, narrativeDomain: String? = nil, endCalendar: String? = nil) {
        self.sourceText = sourceText; self.calendar = calendar; self.start = start; self.end = end
        self.precision = precision; self.uncertainty = uncertainty; self.kind = kind
        self.narrativeStart = narrativeStart; self.narrativeEnd = narrativeEnd
        self.assertion = assertion; self.explanation = explanation
        self.narrativeDomain = narrativeDomain
        self.endCalendar = endCalendar
    }
}

public enum TemporalQueryPoint: Hashable, Sendable {
    case date(TemporalDate, calendar: String)
    case narrative(Int)
    case ordered(Int, domain: String)
}
/// A transient inclusive filter. Nil endpoints are open bounds; at least one
/// endpoint is required. It does not change any persisted temporal assertion.
public enum TemporalQueryWindow: Hashable, Sendable {
    case date(from: TemporalDate?, to: TemporalDate?, calendar: String)
    case narrative(from: Int?, to: Int?)
    case ordered(from: Int?, to: Int?, domain: String)
}
public enum TemporalMatch: String, Codable, Hashable, Sendable { case matches, possible, unknown, outside }

/// Participation alone never grants a location. Only an independently anchored
/// explicit presence can become a footprint; no event participant × place join.
public struct EntityPresence: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var entityID: String
    public var placeID: String?
    public var eventID: String?
    public var extent: TemporalExtent
    public var action: String
    public var sourceAnchorIDs: [String]
    public var assertion: KnowledgeAssertion
    public var explanation: String
    public init(id: String, entityID: String, placeID: String? = nil, eventID: String? = nil, extent: TemporalExtent = TemporalExtent(), action: String, sourceAnchorIDs: [String], assertion: KnowledgeAssertion = .unknown, explanation: String = "") {
        self.id = id; self.entityID = entityID; self.placeID = placeID; self.eventID = eventID; self.extent = extent; self.action = action
        self.sourceAnchorIDs = sourceAnchorIDs; self.assertion = assertion; self.explanation = explanation
    }
}

public struct Participation: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var entityID: String
    public var eventID: String
    public var role: String
    public var extent: TemporalExtent?
    public var sourceAnchorIDs: [String]
    public var assertion: KnowledgeAssertion
    public var explanation: String
    public init(id: String, entityID: String, eventID: String, role: String, extent: TemporalExtent? = nil, sourceAnchorIDs: [String], assertion: KnowledgeAssertion = .unknown, explanation: String = "") {
        self.id = id; self.entityID = entityID; self.eventID = eventID; self.role = role; self.extent = extent
        self.sourceAnchorIDs = sourceAnchorIDs; self.assertion = assertion; self.explanation = explanation
    }
}

public struct TemporalDateInference: Codable, Hashable, Sendable {
    public var extent: TemporalExtent
    public var sourceAnchorIDs: [String]
    public init(extent: TemporalExtent, sourceAnchorIDs: [String]) {
        self.extent = extent; self.sourceAnchorIDs = sourceAnchorIDs
    }
}

/// An original-text month and day with no supported year. It can label the
/// source-order axis without becoming a coordinate on a calendar axis.
public struct RecordedEventDay: Codable, Hashable, Sendable {
    public enum Role: String, Codable, Hashable, Sendable { case occurrence, agreement }
    public var text: String
    public var sourceAnchorID: String
    public var role: Role

    public init(text: String, sourceAnchorID: String, role: Role) {
        self.text = text; self.sourceAnchorID = sourceAnchorID; self.role = role
    }

    var extent: TemporalExtent {
        var value = TemporalExtent(sourceText: text, precision: .monthDay, uncertainty: .exact, assertion: .explicit)
        value.recordedRole = role
        return value
    }
}

public struct EventTemporalMetadata: Codable, Identifiable, Hashable, Sendable {
    public var id: String { eventID }
    public var eventID: String
    public var typeID: String?
    public var kind: String
    public var parentEventID: String?
    public var phaseOrder: Int?
    public var extent: TemporalExtent?
    /// The event and its narrative position survive withholding date premises.
    public var inferredDate: TemporalDateInference?
    public var recordedDay: RecordedEventDay?
    public var sourceAnchorIDs: [String]
    public var assertion: KnowledgeAssertion
    public var explanation: String
    public var area: SpatialAreaSource?
    var referencedSourceAnchorIDs: [String] {
        sourceAnchorIDs + (area?.sourceAnchorIDs ?? []) + (inferredDate?.sourceAnchorIDs ?? []) + [recordedDay?.sourceAnchorID].compactMap { $0 }
    }
    var calendarOrRecordedExtent: TemporalExtent? {
        extent?.hasCalendarDate == true ? extent : inferredDate?.extent ?? recordedDay?.extent ?? extent
    }
    var readableExtent: TemporalExtent? {
        guard var value = calendarOrRecordedExtent else { return nil }
        // The literal day can be written down even when linking the event
        // itself to that day requires an inference.
        if value.recordedRole == .occurrence, assertion != .explicit {
            value.assertion = assertion
            value.explanation = explanation
        }
        return value
    }
    public var dateSourceAnchorIDs: [String] {
        if extent?.hasCalendarDate == true { return sourceAnchorIDs }
        if let inferredDate { return inferredDate.sourceAnchorIDs }
        if let recordedDay { return [recordedDay.sourceAnchorID] }
        return sourceAnchorIDs
    }
    public init(eventID: String, typeID: String? = nil, kind: String = "event", parentEventID: String? = nil, phaseOrder: Int? = nil, extent: TemporalExtent? = nil, sourceAnchorIDs: [String], assertion: KnowledgeAssertion = .unknown, explanation: String = "", area: SpatialAreaSource? = nil, inferredDate: TemporalDateInference? = nil, recordedDay: RecordedEventDay? = nil) {
        self.eventID = eventID; self.typeID = typeID; self.kind = kind; self.parentEventID = parentEventID; self.phaseOrder = phaseOrder; self.extent = extent
        self.sourceAnchorIDs = sourceAnchorIDs; self.assertion = assertion; self.explanation = explanation
        self.inferredDate = inferredDate
        self.recordedDay = recordedDay
        self.area = area
    }
}

/// Multiple disjoint validity intervals may name the same knowledge relation.
public struct RelationTemporalMetadata: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var relationID: String
    public var validity: TemporalExtent
    public var sourceAnchorIDs: [String]
    public var assertion: KnowledgeAssertion
    public var explanation: String
    public var spatial: SpatialRelation?
    public init(id: String, relationID: String, validity: TemporalExtent, sourceAnchorIDs: [String], assertion: KnowledgeAssertion = .unknown, explanation: String = "", spatial: SpatialRelation? = nil) {
        self.id = id; self.relationID = relationID; self.validity = validity; self.sourceAnchorIDs = sourceAnchorIDs; self.assertion = assertion; self.explanation = explanation
        self.spatial = spatial
    }
}

/// Optional sidecar metadata. Legacy entities/events/relations and their IDs stay
/// canonical; simply opening an old book never synthesizes these records.
public struct TemporalKnowledgeState: Codable, Hashable, Sendable {
    public var schemaVersion: Int = 1
    public var profile: BookProfile?
    public var anchors: [SourceAnchor]
    public var presences: [EntityPresence]
    public var participations: [Participation]
    public var eventMetadata: [EventTemporalMetadata]
    public var relationMetadata: [RelationTemporalMetadata]
    public init(profile: BookProfile? = nil, anchors: [SourceAnchor] = [], presences: [EntityPresence] = [], participations: [Participation] = [], eventMetadata: [EventTemporalMetadata] = [], relationMetadata: [RelationTemporalMetadata] = []) {
        self.profile = profile; self.anchors = anchors; self.presences = presences; self.participations = participations
        self.eventMetadata = eventMetadata; self.relationMetadata = relationMetadata
    }
}

public enum TypedObjectKind: String, Codable, Hashable, Sendable { case entity, event, document }
public struct TypedObject: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var typeID: String
    public var kind: TypedObjectKind
    public var name: String
    public var summary: String
    public var aliases: [String]
    public var fields: [String: String]
    public var latitude: Double?
    public var longitude: Double?
    public var locationNote: String?
    public var references: [String: [String]]
    public var withheldReferenceCount: Int
    public var evidence: [Evidence]
    public var sourceAnchorIDs: [String]
    public var temporalExtent: TemporalExtent?
    public var assertion: KnowledgeAssertion?
    /// Content hash of the complete read adapter, not an invented persisted revision.
    public var version: String
}

/// A spoiler boundary is explicit caller policy, not inferred from processed
/// coverage. All provenance of a returned summary must lie inside the whitelist.
public struct KnowledgeReadBoundary: Hashable, Sendable {
    public var allowedUnitIDs: Set<String>?
    public init(allowedUnitIDs: Set<String>) { self.allowedUnitIDs = allowedUnitIDs }
    private init() { allowedUnitIDs = nil }
    public static var all: KnowledgeReadBoundary { KnowledgeReadBoundary() }
    public static func processed(in project: BookProject) -> KnowledgeReadBoundary {
        KnowledgeReadBoundary(allowedUnitIDs: Set(project.units.filter { project.coverage[$0.id]?.status == .completed }.map(\.id)))
    }
    /// This is a reader-selected source-order cutoff, not proof all earlier pages were read.
    public static func throughSourceUnit(_ unitID: String, in project: BookProject) throws -> KnowledgeReadBoundary {
        guard let unit = project.units.first(where: { $0.id == unitID }) else { throw ReadingError.invalid("剧透边界引用了不存在的原文单元。") }
        return KnowledgeReadBoundary(allowedUnitIDs: Set(project.units.filter { $0.order <= unit.order }.map(\.id)))
    }
}

public struct TemporalEventSnapshot: Codable, Hashable, Sendable {
    public var object: TypedObject
    public var metadata: EventTemporalMetadata?
    public var extent: TemporalExtent
    public var match: TemporalMatch
    public var participations: [Participation]
    public var presences: [EntityPresence]
    public var participantMatch: TemporalMatch?
    public var sourceExtent: TemporalExtent? = nil
}
public struct TemporalRelationSnapshot: Codable, Hashable, Sendable {
    public var relation: KnowledgeRelation
    public var metadata: RelationTemporalMetadata?
    public var match: TemporalMatch
    public var sourceExtent: TemporalExtent? = nil
}
public struct EntityTimeSnapshot: Codable, Sendable {
    public var object: TypedObject?
    public var presences: [EntityPresence]
    public var uncertainPresences: [EntityPresence]
    public var footprints: [EntityPresence]
    public var participations: [Participation]
    public var uncertainParticipations: [Participation]
    public var events: [TemporalEventSnapshot]
    public var relations: [TemporalRelationSnapshot]
}

public enum TemporalKnowledgeRuntime {
    public static func objects(in project: BookProject, boundary: KnowledgeReadBoundary) throws -> [TypedObject] {
        let anchors = anchorIndex(in: project)
        let referenceIDs = visibleReferenceIDs(in: project, boundary: boundary)
        let metadata = Dictionary((project.temporalKnowledge?.eventMetadata ?? []).map { ($0.eventID, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [TypedObject] = []
        for entity in project.entities where admits(entity.evidence, boundary: boundary) {
            result.append(try adapt(entity))
        }
        for event in project.events where admits(event.evidence, boundary: boundary) {
            result.append(try adapt(event, metadata: metadata[event.id], anchors: anchors, boundary: boundary, referenceIDs: referenceIDs))
        }
        for document in project.activeDocuments where admits(document.evidence, boundary: boundary) {
            result.append(try adapt(document, referenceIDs: referenceIDs))
        }
        return result
    }

    /// Identity-only reads share the full adapter's evidence boundary, without
    /// constructing summaries, references or content-version hashes. No result
    /// is retained across reads, project edits, source changes or boundaries.
    public static func entityIDs(in project: BookProject, boundary: KnowledgeReadBoundary) throws -> Set<String> {
        var ids = Set<String>()
        for entity in project.entities where admits(entity.evidence, boundary: boundary) {
            // Latitude/longitude are the current TypedObject adapter's only
            // floating values. Keep JSONEncoder's original error and coding
            // path, rather than allowing invalid visible data through this read.
            if entity.latitude.map({ !$0.isFinite }) == true || entity.longitude.map({ !$0.isFinite }) == true {
                return Set(try objects(in: project, boundary: boundary).filter { $0.kind == .entity }.map(\.id))
            }
            ids.insert(entity.id)
        }
        return ids
    }

    /// Catalogue membership only. Call `objects`/`object` when content or a
    /// version is required; this does not grant visibility or editing rights.
    public static func objectIDs(in project: BookProject, boundary: KnowledgeReadBoundary) throws -> Set<String> {
        var ids = try entityIDs(in: project, boundary: boundary)
        for event in project.events where admits(event.evidence, boundary: boundary) { ids.insert(event.id) }
        for document in project.activeDocuments where admits(document.evidence, boundary: boundary) { ids.insert(document.id) }
        return ids
    }

    public static func object(id: String, in project: BookProject, boundary: KnowledgeReadBoundary) throws -> TypedObject? {
        if let entity = project.entities.first(where: { $0.id == id }), admits(entity.evidence, boundary: boundary) { return try adapt(entity) }
        if let event = project.events.first(where: { $0.id == id }), admits(event.evidence, boundary: boundary) {
            return try adapt(event, metadata: project.temporalKnowledge?.eventMetadata.first { $0.eventID == id }, anchors: anchorIndex(in: project), boundary: boundary, referenceIDs: visibleReferenceIDs(in: project, boundary: boundary))
        }
        if let document = project.activeDocuments.first(where: { $0.id == id }), admits(document.evidence, boundary: boundary) { return try adapt(document, referenceIDs: visibleReferenceIDs(in: project, boundary: boundary)) }
        return nil
    }

    public static func events(in project: BookProject, entityID: String? = nil, placeID: String? = nil, at point: TemporalQueryPoint? = nil, boundary: KnowledgeReadBoundary) throws -> [TemporalEventSnapshot] {
        try validate(point: point)
        return try eventSnapshots(in: project, entityID: entityID, placeID: placeID, at: point, boundary: boundary,
                                  anchors: anchorIndex(in: project), referenceIDs: visibleReferenceIDs(in: project, boundary: boundary))
    }

    /// Axis discovery needs only admitted source coordinates, not full object
    /// adapters, summaries or version hashes for every event.
    public static func eventSourceExtents(in project: BookProject, boundary: KnowledgeReadBoundary) -> [TemporalExtent] {
        let orders = TemporalSourceOrder.orders(in: project, boundary: boundary), anchors = anchorIndex(in: project)
        let metadata = Dictionary((project.temporalKnowledge?.eventMetadata ?? [])
            .filter { admits($0.sourceAnchorIDs, anchors: anchors, boundary: boundary) }
            .map { ($0.eventID, $0) }, uniquingKeysWith: { first, _ in first })
        return project.events.compactMap { event in
            guard admits(event.evidence, boundary: boundary) else { return nil }
            return TemporalSourceOrder.eventExtent(metadata[event.id], evidence: event.evidence, anchors: anchors, orders: orders)
        }
    }

    private static func eventSnapshots(in project: BookProject, entityID: String?, placeID: String? = nil,
                                       at point: TemporalQueryPoint?, boundary: KnowledgeReadBoundary,
                                       anchors: [String: SourceAnchor], referenceIDs: Set<String>?) throws -> [TemporalEventSnapshot] {
        if let entityID, let referenceIDs, !referenceIDs.contains(entityID) { return [] }
        if let placeID, let referenceIDs, !referenceIDs.contains(placeID) { return [] }
        let allMetadata = Dictionary((project.temporalKnowledge?.eventMetadata ?? []).map { ($0.eventID, $0) }, uniquingKeysWith: { first, _ in first })
        let sourceOrders = TemporalSourceOrder.orders(in: project, boundary: boundary)
        let participationByEvent = Dictionary(grouping: (project.temporalKnowledge?.participations ?? []).filter { $0.entityID == entityID && admits($0.sourceAnchorIDs, anchors: anchors, boundary: boundary) }, by: \.eventID)
        let presenceByEvent = Dictionary(grouping: (project.temporalKnowledge?.presences ?? []).filter { $0.entityID == entityID && $0.eventID != nil && ($0.placeID.map { referenceIDs?.contains($0) ?? true } ?? true) && admits($0.sourceAnchorIDs, anchors: anchors, boundary: boundary) }, by: { $0.eventID ?? "" })
        return try project.events.compactMap { event in
            guard admits(event.evidence, boundary: boundary), placeID.map({ event.placeIDs.contains($0) }) ?? true else { return nil }
            var participations: [Participation] = [], presences: [EntityPresence] = [], participantMatch: TemporalMatch?
            if let entityID {
                let participation = participationByEvent[event.id] ?? [], presence = presenceByEvent[event.id] ?? []
                if !participation.isEmpty || !presence.isEmpty {
                    participations = participation.filter { $0.extent.map { match($0, at: point) } != .outside }
                    presences = presence.filter { match($0.extent, at: point) != .outside }
                    // A broad campaign date cannot override a person's narrower
                    // participation interval, including legacy participant arrays.
                    guard !participations.isEmpty || !presences.isEmpty else { return nil }
                    let states = participations.map { value in value.extent.map { assertedMatch($0, assertion: value.assertion, at: point) } ?? .unknown }
                        + presences.map { assertedMatch($0.extent, assertion: $0.assertion, at: point) }
                    participantMatch = states.contains(.matches) ? .matches : (states.contains(.possible) ? .possible : .unknown)
                } else {
                    guard event.participantIDs.contains(entityID) else { return nil }
                    participantMatch = .unknown
                }
            }
            let metadata = visibleMetadata(allMetadata[event.id], anchors: anchors, boundary: boundary, referenceIDs: referenceIDs)
            let extent = metadata?.readableExtent ?? legacyExtent(event)
            let source = TemporalSourceOrder.eventExtent(metadata, evidence: event.evidence, anchors: anchors, orders: sourceOrders)
            let queryExtent = TemporalSourceOrder.isSource(point) ? source ?? extent : extent
            var state = assertedMatch(queryExtent, assertion: TemporalSourceOrder.isSource(point) ? queryExtent.assertion : metadata?.assertion, at: point)
            guard state != .outside else { return nil }
            if point != nil, let participantMatch {
                if participantMatch == .unknown { state = .unknown }
                else if participantMatch == .possible, state == .matches { state = .possible }
            }
            let object = try adapt(event, metadata: metadata, anchors: anchors, boundary: boundary, referenceIDs: referenceIDs)
            return TemporalEventSnapshot(object: object, metadata: metadata, extent: extent, match: state, participations: participations, presences: presences, participantMatch: participantMatch, sourceExtent: source)
        }
    }

    public static func relations(objectID: String, in project: BookProject, at point: TemporalQueryPoint? = nil, boundary: KnowledgeReadBoundary) throws -> [TemporalRelationSnapshot] {
        try relationSnapshots(objectID: objectID, in: project, at: point, boundary: boundary)
    }

    public static func relations(in project: BookProject, at point: TemporalQueryPoint? = nil, boundary: KnowledgeReadBoundary) throws -> [TemporalRelationSnapshot] {
        try relationSnapshots(objectID: nil, in: project, at: point, boundary: boundary)
    }

    private static func relationSnapshots(objectID: String?, in project: BookProject, at point: TemporalQueryPoint?, boundary: KnowledgeReadBoundary,
                                          preparedAnchors: [String: SourceAnchor]? = nil, preparedVisibleIDs: Set<String>? = nil) throws -> [TemporalRelationSnapshot] {
        try validate(point: point)
        let anchors = preparedAnchors ?? anchorIndex(in: project)
        let visibleIDs = preparedVisibleIDs ?? visibleObjectIDs(in: project, boundary: boundary)
        let metadata = Dictionary(grouping: project.temporalKnowledge?.relationMetadata ?? [], by: \.relationID)
        let sourceOrders = TemporalSourceOrder.orders(in: project, boundary: boundary)
        return project.relations.filter { relation in (objectID.map { relation.fromID == $0 || relation.toID == $0 } ?? true) && visibleIDs.contains(relation.fromID) && visibleIDs.contains(relation.toID) && admits(relation.evidence, boundary: boundary) }.flatMap { relation -> [TemporalRelationSnapshot] in
            let all = metadata[relation.id] ?? []
            let visible = all.filter { admits($0.sourceAnchorIDs, anchors: anchors, boundary: boundary) }
            if visible.isEmpty {
                // Do not expose a future validity assertion as a timeless known relation.
                return all.isEmpty ? [TemporalRelationSnapshot(relation: relation, metadata: nil, match: .unknown)] : []
            }
            return visible.compactMap { metadata in
                let source = TemporalSourceOrder.extent(metadata.validity, evidence: relation.evidence, orders: sourceOrders)
                let extent = TemporalSourceOrder.isSource(point) ? source ?? metadata.validity : metadata.validity
                let state = assertedMatch(extent, assertion: TemporalSourceOrder.isSource(point) ? extent.assertion : metadata.assertion, at: point)
                var admitted = metadata
                if !(metadata.spatial?.referenceIDs.allSatisfy(visibleIDs.contains) ?? true) { admitted.spatial = nil }
                return state == .outside ? nil : TemporalRelationSnapshot(relation: relation, metadata: admitted, match: state, sourceExtent: source)
            }
        }
    }

    public static func entitySnapshot(entityID: String, in project: BookProject, at point: TemporalQueryPoint? = nil, boundary: KnowledgeReadBoundary) throws -> EntityTimeSnapshot {
        try validate(point: point)
        let anchors = anchorIndex(in: project)
        let visibleIDs = visibleObjectIDs(in: project, boundary: boundary)
        let adaptedObject = try object(id: entityID, in: project, boundary: boundary)
        let entity = adaptedObject?.kind == .entity ? adaptedObject : nil
        guard entity != nil else { return EntityTimeSnapshot(object: nil, presences: [], uncertainPresences: [], footprints: [], participations: [], uncertainParticipations: [], events: [], relations: []) }
        let presences = (project.temporalKnowledge?.presences ?? []).filter {
            $0.entityID == entityID && ($0.placeID.map(visibleIDs.contains) ?? true) && ($0.eventID.map(visibleIDs.contains) ?? true) && admits($0.sourceAnchorIDs, anchors: anchors, boundary: boundary)
        }
        let exact = presences.filter { assertedMatch($0.extent, assertion: $0.assertion, at: point) == .matches && $0.assertion == .explicit }
        let exactIDs = Set(exact.map(\.id))
        let uncertain = presences.filter { match($0.extent, at: point) != .outside && !exactIDs.contains($0.id) }
        let participants = (project.temporalKnowledge?.participations ?? []).filter { $0.entityID == entityID && visibleIDs.contains($0.eventID) && admits($0.sourceAnchorIDs, anchors: anchors, boundary: boundary) }
        let exactParticipants = participants.filter { value in value.extent.map { assertedMatch($0, assertion: value.assertion, at: point) } == .matches && value.assertion == .explicit }
        let exactParticipantIDs = Set(exactParticipants.map(\.id))
        let uncertainParticipants = participants.filter { $0.extent.map { match($0, at: point) } != .outside && !exactParticipantIDs.contains($0.id) }
        return EntityTimeSnapshot(object: entity, presences: exact, uncertainPresences: uncertain,
            footprints: (point == nil ? presences : exact).filter { $0.assertion == .explicit && $0.placeID != nil }, participations: exactParticipants, uncertainParticipations: uncertainParticipants,
            events: try eventSnapshots(in: project, entityID: entityID, at: point, boundary: boundary, anchors: anchors,
                                       referenceIDs: visibleReferenceIDs(in: project, boundary: boundary, preparedVisibleIDs: visibleIDs)),
            relations: try relationSnapshots(objectID: entityID, in: project, at: point, boundary: boundary,
                                             preparedAnchors: anchors, preparedVisibleIDs: visibleIDs))
    }

    public static func match(_ extent: TemporalExtent, at point: TemporalQueryPoint?) -> TemporalMatch {
        guard let point else { return extent.precision == .unknown ? .unknown : (extent.uncertainty == .exact ? .matches : .possible) }
        switch point {
        case .ordered(let value, let domain):
            guard domain == extent.narrativeDomain else { return .unknown }
            var comparable = extent; comparable.narrativeDomain = nil
            return match(comparable, at: .narrative(value))
        case .narrative(let value):
            guard extent.narrativeDomain == nil, let start = extent.narrativeStart else { return .unknown }
            if value < start { return .outside }
            if let end = extent.narrativeEnd {
                if value > end { return .outside }
            } else if extent.kind != .interval, value > start { return .outside }
            if extent.kind == .uncertainRange { return .possible }
            return extent.uncertainty == .exact ? .matches : .possible
        case .date(let date, let calendar):
            if extent.isCrossEraRange { return crossEraMatch(extent, from: date, to: date, calendar: calendar) }
            guard TemporalAxis.sameCalendar(extent.calendar, calendar), extent.precision != .unknown, extent.precision != .narrative else { return .unknown }
            guard extent.start != nil || extent.end != nil else { return .unknown }
            let lower = extent.start.map { dateKey($0, upper: false) }
            let upper = (extent.end ?? (extent.kind == .interval ? nil : extent.start)).map { dateKey($0, upper: true) }
            let queryLower = dateKey(date, upper: false), queryUpper = dateKey(date, upper: true)
            if let lower, queryUpper < lower { return .outside }
            if let upper, queryLower > upper { return .outside }
            let fineQuery = date.day != nil ? 3 : (date.month != nil ? 2 : 1)
            let precision = extent.precision == .day ? 3 : (extent.precision == .month ? 2 : 1)
            if extent.kind == .uncertainRange || extent.uncertainty != .exact || fineQuery > precision { return .possible }
            return .matches
        }
    }

    private struct DateKey: Comparable {
        var year: Int; var month: Int; var day: Int
        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.year != rhs.year { return lhs.year < rhs.year }
            if lhs.month != rhs.month { return lhs.month < rhs.month }
            return lhs.day < rhs.day
        }
    }
    private static func dateKey(_ date: TemporalDate, upper: Bool) -> DateKey {
        // Coarse bounds cover supported ordinal values in custom calendars;
        // they are comparison sentinels, never fabricated display dates.
        DateKey(year: date.year, month: date.month ?? (upper ? 64 : 1), day: date.day ?? (upper ? 128 : 1))
    }
    private static func legacyExtent(_ event: KnowledgeEvent) -> TemporalExtent {
        // Old years have no named calendar or precision contract. Preserve them
        // for display without claiming they match a newly named calendar.
        TemporalExtent(sourceText: event.dateText, start: event.startYear.map { TemporalDate(year: $0) }, end: event.endYear.map { TemporalDate(year: $0) }, precision: event.startYear == nil && event.endYear == nil ? .unknown : .year, uncertainty: .unknown, kind: .interval)
    }
    private static func versioned(_ object: TypedObject) throws -> TypedObject {
        var object = object; object.version = ""; let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        object.version = try BookImporter.sha256(encoder.encode(object)); return object
    }
    private static func adapt(_ entity: KnowledgeEntity) throws -> TypedObject {
        return try versioned(TypedObject(id: entity.id, typeID: entity.typeID, kind: .entity, name: entity.name, summary: entity.summary, aliases: entity.aliases, fields: entity.properties,
            latitude: entity.latitude, longitude: entity.longitude, locationNote: entity.locationNote,
            references: [:], withheldReferenceCount: 0, evidence: entity.evidence, sourceAnchorIDs: [], temporalExtent: nil, assertion: nil, version: ""))
    }
    private static func adapt(_ event: KnowledgeEvent, metadata: EventTemporalMetadata?, anchors: [String: SourceAnchor], boundary: KnowledgeReadBoundary, referenceIDs: Set<String>?) throws -> TypedObject {
        // A hidden extension must not leak parent/phase/type information.
        let visible = visibleMetadata(metadata, anchors: anchors, boundary: boundary, referenceIDs: referenceIDs)
        var references = ["places": event.placeIDs, "participants": event.participantIDs]
        if let parent = visible?.parentEventID { references["parentEvent"] = [parent] }
        let total = references.values.reduce(0) { $0 + $1.count }
        if let referenceIDs { references = references.mapValues { $0.filter(referenceIDs.contains) } }
        var fields = ["dateText": event.dateText]
        if let kind = visible?.kind { fields["kind"] = kind }
        if let order = visible?.phaseOrder { fields["phaseOrder"] = String(order) }
        var object = try versioned(TypedObject(id: event.id, typeID: visible?.typeID ?? "event", kind: .event, name: event.name, summary: event.summary, aliases: [], fields: fields,
            latitude: nil, longitude: nil, locationNote: nil,
            references: references, withheldReferenceCount: total - references.values.reduce(0) { $0 + $1.count }, evidence: event.evidence, sourceAnchorIDs: visible?.sourceAnchorIDs ?? [], temporalExtent: visible?.calendarOrRecordedExtent ?? legacyExtent(event), assertion: visible?.assertion, version: ""))
        // Keep the saved-record identity independent of this display projection.
        if object.temporalExtent?.precision == .monthDay { object.temporalExtent = visible?.readableExtent }
        return object
    }
    private static func adapt(_ document: DocumentRecord, referenceIDs: Set<String>?) throws -> TypedObject {
        // A catalogue only: this never reads or copies the Markdown body.
        let links = document.linkedIDs.filter { referenceIDs?.contains($0) ?? true }
        return try versioned(TypedObject(id: document.id, typeID: "document", kind: .document, name: document.title, summary: "", aliases: [], fields: ["origin": document.origin],
            latitude: nil, longitude: nil, locationNote: nil,
            references: ["linkedObjects": links], withheldReferenceCount: document.linkedIDs.count - links.count, evidence: document.evidence, sourceAnchorIDs: [], temporalExtent: nil, assertion: nil, version: ""))
    }
    private static func visibleObjectIDs(in project: BookProject, boundary: KnowledgeReadBoundary) -> Set<String> {
        Set(project.entities.filter { admits($0.evidence, boundary: boundary) }.map(\.id)
            + project.events.filter { admits($0.evidence, boundary: boundary) }.map(\.id)
            + project.activeDocuments.filter { admits($0.evidence, boundary: boundary) }.map(\.id))
    }
    private static func visibleReferenceIDs(in project: BookProject, boundary: KnowledgeReadBoundary, preparedVisibleIDs: Set<String>? = nil) -> Set<String>? {
        guard let allowed = boundary.allowedUnitIDs else { return nil }
        let insights = project.insights.filter { !$0.unitIDs.isEmpty && Set($0.unitIDs).isSubset(of: allowed) }.map(\.id)
        return (preparedVisibleIDs ?? visibleObjectIDs(in: project, boundary: boundary)).union(allowed).union(insights)
    }
    private static func visibleMetadata(_ metadata: EventTemporalMetadata?, anchors: [String: SourceAnchor], boundary: KnowledgeReadBoundary, referenceIDs: Set<String>?) -> EventTemporalMetadata? {
        guard let metadata, admits(metadata.sourceAnchorIDs, anchors: anchors, boundary: boundary) else { return nil }
        return redactingHiddenSupportingEvidence(redactingHiddenParent(metadata, visibleIDs: referenceIDs), visibleIDs: referenceIDs) {
            admits($0, anchors: anchors, boundary: boundary)
        }
    }
    static func redactingHiddenSupportingEvidence(_ metadata: EventTemporalMetadata, visibleIDs: Set<String>?, permits: ([String]) -> Bool) -> EventTemporalMetadata {
        var admitted = metadata
        if let area = metadata.area,
           !permits(area.sourceAnchorIDs) || visibleIDs.map({ !Set(area.placeIDs).isSubset(of: $0) }) == true { admitted.area = nil }
        if let inference = metadata.inferredDate, !permits(inference.sourceAnchorIDs) { admitted.inferredDate = nil }
        if let recordedDay = metadata.recordedDay, !permits([recordedDay.sourceAnchorID]) { admitted.recordedDay = nil }
        return admitted
    }
    /// A parent's broader provenance does not revoke a child's independently
    /// admitted date/category. Redact only the unavailable relationship and
    /// its local phase number; never inherit the parent's time or description.
    static func redactingHiddenParent(_ metadata: EventTemporalMetadata, visibleIDs: Set<String>?) -> EventTemporalMetadata {
        guard let parent = metadata.parentEventID, let visibleIDs, !visibleIDs.contains(parent) else { return metadata }
        var admitted = metadata
        admitted.parentEventID = nil; admitted.phaseOrder = nil
        return admitted
    }
    private static func assertedMatch(_ extent: TemporalExtent, assertion: KnowledgeAssertion?, at point: TemporalQueryPoint?) -> TemporalMatch {
        let result = match(extent, at: point)
        guard result != .outside else { return result }
        if extent.assertion == .unknown || assertion == .unknown { return .unknown }
        return (extent.assertion == .inferred || assertion == .inferred) && result == .matches ? .possible : result
    }
    private static func anchorIndex(in project: BookProject) -> [String: SourceAnchor] {
        Dictionary(((project.readingExperience?.anchors ?? []) + (project.temporalKnowledge?.anchors ?? [])).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    private static func admits(_ evidence: [Evidence], boundary: KnowledgeReadBoundary) -> Bool {
        guard let allowed = boundary.allowedUnitIDs else { return true }
        return !evidence.isEmpty && evidence.allSatisfy { allowed.contains($0.unitID) }
    }
    private static func admits(_ ids: [String], anchors: [String: SourceAnchor], boundary: KnowledgeReadBoundary) -> Bool {
        guard !ids.isEmpty else { return false }
        return ids.allSatisfy { id in anchors[id].map { admits([Evidence(unitID: $0.unitID, quote: $0.quote)], boundary: boundary) } ?? false }
    }
    private static func validate(point: TemporalQueryPoint?) throws {
        switch point {
        case .date(let date, let calendar): try validateDate(date, calendar: calendar); try text(calendar, maximum: 80)
        case .narrative(let order): guard (0...1_000_000_000).contains(order) else { throw invalid("叙事位置超出范围。") }
        case .ordered(let order, let domain):
            try text(domain, maximum: 80)
            guard (0...1_000_000_000).contains(order) else { throw invalid("叙事位置超出范围。") }
        case nil: break
        }
    }
}

public extension TemporalKnowledgeRuntime {
    internal static func declaredLocationTypeIDs(in project: BookProject, adding proposed: [EntityType] = []) -> Set<String> {
        let standard = PluginEngine.standardLocationType
        let equivalents = (project.types + proposed).filter { $0.icon == standard.icon && $0.name == standard.name && $0.fields == standard.fields }
        return Set(project.temporalKnowledge?.profile?.locationTypeIDs ?? []).union(equivalents.map(\.id)).union([standard.id, "location"])
    }

    /// Place roles already declared in shared events survive generated type
    /// IDs. A separate, adopted book template is not required to use those
    /// same locations on a map. Participants alone do not acquire this role.
    static func locationEntityIDs(in project: BookProject, boundary: KnowledgeReadBoundary = .all) -> Set<String> {
        let locationTypes = declaredLocationTypeIDs(in: project)
        let events = project.events.filter { admits($0.evidence, boundary: boundary) }
        var places = Set(project.entities.filter { locationTypes.contains($0.typeID) }.map(\.id)).union(events.flatMap(\.placeIDs))
        if let metadata = project.temporalKnowledge?.eventMetadata.filter({ $0.area != nil }), !metadata.isEmpty {
            let ids = Set(events.map(\.id)), anchors = anchorIndex(in: project)
            for event in metadata where ids.contains(event.eventID) && admits(event.sourceAnchorIDs, anchors: anchors, boundary: boundary) {
                guard let area = event.area, admits(area.sourceAnchorIDs, anchors: anchors, boundary: boundary) else { continue }
                places.formUnion(area.placeIDs)
            }
        }
        return places
    }

    /// Called by the package writer/loader. No state means no migration and no
    /// new restrictions on old records that predate the temporal contract.
    static func validateStoredState(in project: BookProject) throws {
        guard let state = project.temporalKnowledge else { return }
        guard state.schemaVersion == 1 else { throw invalid("不支持的时态知识版本。") }
        let entities = Dictionary(project.entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let locationIDs = locationEntityIDs(in: project)
        let events = Set(project.events.map(\.id)), relations = Set(project.relations.map(\.id))
        let types = Set(project.types.map(\.id)), methods = Set(project.methods.map(\.id))
        try ids(state.anchors.map(\.id), maximum: 100_000)
        try ids(state.presences.map(\.id), maximum: 100_000)
        try ids(state.participations.map(\.id), maximum: 100_000)
        try ids(state.eventMetadata.map(\.id), maximum: 100_000)
        try ids(state.relationMetadata.map(\.id), maximum: 200_000)
        if let profile = state.profile { try validateProfile(profile, typeIDs: types, methodIDs: methods) }
        var anchors = Dictionary((project.readingExperience?.anchors ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let units = Dictionary(project.units.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var resolvedAnchorIDs = Set<String>()
        for anchor in state.anchors {
            if let old = anchors[anchor.id], old != anchor { throw invalid("同一原文锚点 ID 对应不同内容。") }
            guard let unit = units[anchor.unitID] else { throw invalid("出现记录的原文单元不存在。") }
            // Resolve in a one-unit view to avoid a full-book linear lookup for
            // every anchor. This preserves the real book ID/source fingerprint.
            var scoped = project; scoped.units = [unit]
            _ = try ReadingExperienceRuntime.resolve(anchor, in: scoped)
            anchors[anchor.id] = anchor
            resolvedAnchorIDs.insert(anchor.id)
        }
        func provenance(_ ids: [String], _ assertion: KnowledgeAssertion, _ explanation: String, extent: TemporalExtent? = nil) throws {
            try Self.ids(ids, maximum: 64)
            guard !ids.isEmpty, ids.allSatisfy({ anchors[$0] != nil }) else { throw invalid("时态事实须引用本书可解析的原文锚点。") }
            for id in ids where !resolvedAnchorIDs.contains(id) {
                guard let anchor = anchors[id], let unit = units[anchor.unitID] else { throw invalid("时态事实的原文锚点无法解析。") }
                var scoped = project; scoped.units = [unit]
                _ = try ReadingExperienceRuntime.resolve(anchor, in: scoped)
                resolvedAnchorIDs.insert(id)
            }
            try text(explanation, maximum: 4000, allowEmpty: assertion == .explicit)
            if let extent, extent.narrativeDomain == "source-order" {
                let orders = Set(ids.compactMap { anchors[$0].flatMap { units[$0.unitID]?.order } })
                guard extent.narrativeStart.map(orders.contains) == true,
                      extent.narrativeEnd.map(orders.contains) ?? true else {
                    throw invalid("原文顺序必须使用sourceAnchorIDs对应原文的order；不能填写章回数或自拟阶段号。当前可用order：\(orders.sorted().map(String.init).joined(separator: "、"))。")
                }
            }
            if let label = extent?.sourceText, !label.isEmpty {
                guard ids.contains(where: { anchors[$0]?.quote.range(of: label, options: .literal) != nil }) else {
                    let sources = Set(ids.compactMap { anchors[$0]?.unitID }).sorted().joined(separator: "、")
                    throw invalid("原文时间表述必须确实出现在所引用的原文锚点中。未匹配：『\(label.prefix(160))』；当前原文单元：\(sources)。请核对sourceAnchorIDs，或使用这些锚点里的逐字时间短语；不要改写原句。")
                }
            }
        }
        for presence in state.presences {
            guard entities[presence.entityID] != nil,
                  presence.eventID.map(events.contains) ?? true else { throw invalid("出现记录引用了不存在的实体或事件。") }
            if let placeID = presence.placeID {
                guard let place = entities[placeID], placeID != presence.entityID,
                      locationIDs.contains(place.id) else { throw invalid("出现地点须引用已声明的地点实体，不能把任意参与者当地点。") }
            }
            try text(presence.action, maximum: 4000)
            try validateExtent(presence.extent)
            try provenance(presence.sourceAnchorIDs, presence.assertion, presence.explanation, extent: presence.extent)
        }
        for participation in state.participations {
            guard entities[participation.entityID] != nil, events.contains(participation.eventID) else { throw invalid("参与记录引用了不存在的实体或事件。") }
            try text(participation.role, maximum: 400)
            if let extent = participation.extent { try validateExtent(extent) }
            try provenance(participation.sourceAnchorIDs, participation.assertion, participation.explanation, extent: participation.extent)
        }
        var parents: [String: String] = [:]
        let eventNames = state.eventMetadata.contains { $0.recordedDay != nil }
            ? Dictionary(project.events.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }) : [:]
        for event in state.eventMetadata {
            guard events.contains(event.eventID), event.typeID.map(types.contains) ?? true else { throw invalid("事件扩展引用了不存在的事件或类型。") }
            try text(event.kind, maximum: 80)
            if let parent = event.parentEventID {
                guard events.contains(parent), parent != event.eventID else { throw invalid("阶段须指向另一个已存在的父事件。") }
                parents[event.eventID] = parent
            }
            if let order = event.phaseOrder {
                guard event.parentEventID != nil, (0...1_000_000).contains(order) else { throw invalid("阶段顺序须属于父事件且在合法范围内。") }
            }
            if let extent = event.extent { try validateExtent(extent) }
            try provenance(event.sourceAnchorIDs, event.assertion, event.explanation, extent: event.extent)
            if let inference = event.inferredDate {
                try validateInferredDate(inference.extent)
                try provenance(inference.sourceAnchorIDs, .inferred, inference.extent.explanation ?? "", extent: inference.extent)
            }
            if let day = event.recordedDay {
                try provenance([day.sourceAnchorID], .explicit, "")
                guard let proof = anchors[day.sourceAnchorID], let title = eventNames[event.eventID],
                      ReadingCalendarWriteReview.acceptsRecordedDay(day.text, role: day.role, title: title, quote: proof.quote) else {
                    throw invalid("原文月日须引用含该月日的逐字短句，并区分约期与实际发生。")
                }
            }
            if let area = event.area {
                try text(area.title, maximum: 140); try ids(area.placeIDs, maximum: 16)
                guard area.placeIDs.count >= 3, area.placeIDs.allSatisfy({ entities[$0] != nil }), area.sourceAnchorIDs.count <= 8 else {
                    throw invalid("地图范围须引用3–16个不同的地点和至多8处原文锚点。")
                }
                try provenance(area.sourceAnchorIDs, .inferred, area.explanation)
            }
        }
        // Iterative cycle detection remains bounded for very deep event trees.
        var completed = Set<String>()
        for id in parents.keys where !completed.contains(id) {
            var chain = Set<String>(), current = id
            while !completed.contains(current), let next = parents[current] {
                guard chain.insert(current).inserted else { throw invalid("父事件之间出现循环，请检查阶段归属。") }
                current = next
            }
            completed.formUnion(chain)
        }
        let spatialRelations = state.relationMetadata.contains { $0.spatial != nil }
            ? Dictionary(project.relations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        for relation in state.relationMetadata {
            guard relations.contains(relation.relationID) else { throw invalid("关系有效期引用了不存在的关系。") }
            try validateExtent(relation.validity)
            if let spatial = relation.spatial {
                try text(spatial.kind, maximum: 80)
                try ids(spatial.actorIDs, maximum: 32); try ids(spatial.viaPlaceIDs, maximum: 16)
                guard spatial.actorIDs.allSatisfy({ entities[$0] != nil }), spatial.eventID.map(events.contains) ?? true,
                      let shared = spatialRelations[relation.relationID], shared.fromID != shared.toID else {
                    throw invalid("地图行动须引用已有参与者、事件和不同的起止地点。")
                }
                let places = [shared.fromID] + spatial.viaPlaceIDs + [shared.toID]
                guard places.count == Set(places).count, places.allSatisfy({ id in
                    entities[id] != nil && locationIDs.contains(id)
                }) else { throw invalid("地图行动的起点、途经点和终点须为不同的地点实体。") }
            }
            try provenance(relation.sourceAnchorIDs, relation.assertion, relation.explanation, extent: relation.validity)
        }
    }

    static func validateInferredDate(_ extent: TemporalExtent) throws {
        guard extent.isInferredDate, extent.start != nil, extent.kind == .point || extent.end != nil,
              extent.uncertainty != .unknown, extent.narrativeStart == nil, extent.narrativeEnd == nil else {
            throw invalid("推测日期须有同一历法下可定位的时间点或两端，标为inferred，并注明确定性和推测理由。只有先后线索时可保留原文顺序。")
        }
        try validateExtent(extent, allowsCrossEra: true)
    }

    static func validateExtent(_ extent: TemporalExtent, allowsCrossEra: Bool = false) throws {
        guard extent.recordedRole == nil else { throw invalid("只有月日的原文日期请使用事件的recordedDay。") }
        try text(extent.sourceText, maximum: 4000, allowEmpty: true)
        if let explanation = extent.explanation { try text(explanation, maximum: 4000, allowEmpty: extent.assertion != .inferred) }
        if extent.assertion == .inferred { try text(extent.explanation ?? "", maximum: 4000) }
        if let calendar = extent.calendar { try text(calendar, maximum: 80) }
        if let ending = extent.endCalendar {
            guard allowsCrossEra, extent.isInferredDate, extent.kind == .uncertainRange,
                  extent.uncertainty != .exact, extent.start != nil, extent.end != nil,
                  extent.narrativeDomain == nil, let calendar = extent.calendar,
                  calendar.caseInsensitiveCompare(ending) != .orderedSame, !TemporalAxis.sameCalendar(calendar, ending) else {
                throw invalid("跨纪年推测须在inferredDate.extent中用uncertainRange，给出不同的calendar和endCalendar及起止边界。")
            }
            try text(ending, maximum: 80)
        }
        if let domain = extent.narrativeDomain {
            try text(domain, maximum: 80)
            guard extent.precision == .narrative else { throw invalid("叙事基准仅用于叙事顺序，不替代日期历法。") }
        }
        // A source position is verified through its cited anchors and real
        // unit orders; it need not pretend to be a quoted time expression.
        if extent.precision != .unknown && !(extent.precision == .narrative && extent.narrativeDomain == "source-order") {
            try text(extent.sourceText, maximum: 4000)
        }
        if let start = extent.start { try validateDate(start, calendar: extent.calendar) }
        if let end = extent.end { try validateDate(end, calendar: extent.endCalendar ?? extent.calendar) }
        if !extent.isCrossEraRange, let start = extent.start, let end = extent.end,
           dateKey(start, upper: false) > dateKey(end, upper: true) { throw invalid("时间范围的结束早于开始。") }
        for order in [extent.narrativeStart, extent.narrativeEnd].compactMap({ $0 }) {
            guard (0...1_000_000_000).contains(order) else { throw invalid("叙事次序超出范围。") }
        }
        if let end = extent.narrativeEnd {
            guard let start = extent.narrativeStart, end >= start else { throw invalid("叙事范围的结束早于开始或缺少起点。") }
        }
        switch extent.precision {
        case .monthDay: throw invalid("只有月日的原文日期请使用事件的recordedDay。")
        case .unknown:
            guard extent.start == nil, extent.end == nil, extent.narrativeStart == nil, extent.narrativeEnd == nil,
                  extent.uncertainty == .unknown else { throw invalid("未知时间不能附带伪造的数字时间或精确性。") }
        case .narrative:
            guard extent.start == nil, extent.end == nil, extent.narrativeStart != nil else { throw invalid("叙事时间须有叙事位置，不能伪装成历法日期。") }
            if extent.kind == .uncertainRange {
                guard extent.narrativeEnd != nil, extent.uncertainty != .exact else { throw invalid("叙事不确定范围须有两端，且不能标成精确位置。") }
            }
        case .year, .month, .day:
            guard extent.calendar != nil, extent.start != nil || extent.end != nil else { throw invalid("数字时间须明确历法与至少一个边界。") }
            let dates = extent.isCrossEraRange ? [extent.start] : [extent.start, extent.end]
            for date in dates.compactMap({ $0 }) {
                switch extent.precision {
                case .year: guard date.month == nil, date.day == nil else { throw invalid("年份精度不能保存月日。") }
                case .month: guard date.month != nil, date.day == nil else { throw invalid("月份精度须有月份且不能保存具体日。") }
                case .day: guard date.month != nil, date.day != nil else { throw invalid("日期精度须保留完整月日。") }
                default: break
                }
            }
            if extent.kind == .point {
                guard let start = extent.start, extent.end == nil || extent.end == start else { throw invalid("时间点不能包含不同的起止日期；请显式声明区间或不确定范围。") }
            }
            if extent.kind == .uncertainRange {
                guard extent.start != nil, extent.end != nil, extent.uncertainty != .exact else { throw invalid("不确定范围须有两端，且不能标成精确时间。") }
            }
        }
        if extent.kind == .point, let end = extent.narrativeEnd, end != extent.narrativeStart { throw invalid("叙事时间点不能包含一个区间。") }
    }

    private static func validateDate(_ date: TemporalDate, calendar: String? = nil) throws {
        guard (-1_000_000_000_000...1_000_000_000_000).contains(date.year),
              date.month.map({ (1...64).contains($0) }) ?? true,
              date.day.map({ (1...128).contains($0) }) ?? true,
              date.day == nil || date.month != nil else { throw invalid("日期数字或精度无效。") }
        if ["gregorian", "proleptic-gregorian"].contains(calendar ?? ""), let month = date.month, let day = date.day {
            guard month <= 12 else { throw invalid("公历月份不存在。") }
            let leap = date.year % 4 == 0 && (date.year % 100 != 0 || date.year % 400 == 0)
            let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            guard day <= lengths[month - 1] else { throw invalid("公历日期不存在。") }
        }
        if ["gregorian", "proleptic-gregorian"].contains(calendar ?? ""), let month = date.month, month > 12 { throw invalid("公历月份不存在。") }
    }
    static func validateProfile(_ profile: BookProfile, typeIDs: Set<String>, methodIDs: Set<String>) throws {
        guard profile.genres.count <= BookGenre.allCases.count, Set(profile.genres).count == profile.genres.count,
              profile.customGenres.count <= 16, Set(profile.customGenres.map { $0.lowercased() }).count == profile.customGenres.count else { throw invalid("书籍分类重复或过多。") }
        for genre in profile.customGenres { try text(genre, maximum: 80) }
        try ids(profile.entityTypeIDs, maximum: 128); try ids(profile.locationTypeIDs, maximum: 128)
        try ids(profile.methodIDs, maximum: 32); try ids(profile.rendererIDs, maximum: 32)
        guard Set(profile.entityTypeIDs + profile.locationTypeIDs).isSubset(of: typeIDs), Set(profile.methodIDs).isSubset(of: methodIDs) else { throw invalid("书籍分类引用了不存在的类型或读书法。") }
        if let calendar = profile.timeSystem { try text(calendar, maximum: 80) }
    }
    private static func ids(_ values: [String], maximum: Int) throws {
        guard values.count <= maximum, Set(values).count == values.count,
              values.allSatisfy({ $0.range(of: "^[A-Za-z0-9_.-]{1,128}$", options: .regularExpression) != nil }) else { throw invalid("记录标识重复、过多或格式错误。") }
    }
    private static func text(_ value: String, maximum: Int, allowEmpty: Bool = false) throws {
        guard value.count <= maximum, !value.contains("\0"), allowEmpty || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid("文本为空、含空字符或超过长度限制。") }
    }
    private static func invalid(_ message: String) -> ReadingError { .invalid("时态知识：" + message) }
}

extension TemporalKnowledgeRuntime {
    public static func validate(window: TemporalQueryWindow) throws {
        switch window {
        case .ordered(let from, let to, let domain):
            try text(domain, maximum: 80)
            try validate(window: .narrative(from: from, to: to))
        case .date(let from, let to, let calendar):
            try text(calendar, maximum: 80)
            guard from != nil || to != nil else { throw invalid("查询时期至少需要一个日期边界。") }
            for value in [from, to].compactMap({ $0 }) { try validateDate(value, calendar: calendar) }
            if let from, let to, dateKey(from, upper: false) > dateKey(to, upper: true) { throw invalid("查询时期的结束早于开始。") }
        case .narrative(let from, let to):
            guard from != nil || to != nil else { throw invalid("查询时期至少需要一个叙事边界。") }
            for value in [from, to].compactMap({ $0 }) {
                guard (0...1_000_000_000).contains(value) else { throw invalid("查询叙事次序超出范围。") }
            }
            if let from, let to, from > to { throw invalid("查询叙事时期的结束早于开始。") }
        }
    }

    public static func match(_ extent: TemporalExtent, within window: TemporalQueryWindow) -> TemporalMatch {
        do { try validate(window: window) } catch { return .unknown }
        return windowMatch(extent, within: window)
    }

    /// Match the same source/date choice and record assertion used by event
    /// window projections. A numeric date alone cannot upgrade an inference.
    public static func match(_ event: TemporalEventSnapshot, within window: TemporalQueryWindow) -> TemporalMatch {
        do { try validate(window: window) } catch { return .unknown }
        let source = TemporalSourceOrder.isSource(window)
        let extent = source ? event.sourceExtent ?? event.extent : event.extent
        return assertedMatch(extent, assertion: source ? extent.assertion : event.metadata?.assertion, within: window)
    }

    /// Time classification only; use entitySnapshot to also enforce source and
    /// object visibility. Inferred presences never become known footprints.
    public static func match(_ presence: EntityPresence, within window: TemporalQueryWindow) -> TemporalMatch {
        do { try validate(window: window) } catch { return .unknown }
        return assertedMatch(presence.extent, assertion: presence.assertion, within: window)
    }

    private static func windowMatch(_ extent: TemporalExtent, within window: TemporalQueryWindow) -> TemporalMatch {
        switch window {
        case .ordered(let from, let to, let domain):
            guard domain == extent.narrativeDomain else { return .unknown }
            var comparable = extent; comparable.narrativeDomain = nil
            return windowMatch(comparable, within: .narrative(from: from, to: to))
        case .narrative(let from, let to):
            guard extent.narrativeDomain == nil, extent.precision == .narrative, let lower = extent.narrativeStart else { return .unknown }
            let upper = extent.narrativeEnd ?? (extent.kind == .interval ? nil : lower)
            if let to, to < lower { return .outside }
            if let from, let upper, from > upper { return .outside }
        case .date(let from, let to, let calendar):
            if extent.isCrossEraRange { return crossEraMatch(extent, from: from, to: to, calendar: calendar) }
            guard TemporalAxis.sameCalendar(extent.calendar, calendar), [.year, .month, .day].contains(extent.precision),
                  extent.start != nil || extent.end != nil else { return .unknown }
            let lower = extent.start.map { dateKey($0, upper: false) }
            let upper = (extent.end ?? (extent.kind == .interval ? nil : extent.start)).map { dateKey($0, upper: true) }
            if let to, let lower, dateKey(to, upper: true) < lower { return .outside }
            if let from, let upper, dateKey(from, upper: false) > upper { return .outside }
            let queryPrecision = [from, to].compactMap { $0 }.map { $0.day != nil ? 3 : ($0.month != nil ? 2 : 1) }.max() ?? 1
            let precision = extent.precision == .day ? 3 : (extent.precision == .month ? 2 : 1)
            if queryPrecision > precision { return .possible }
        }
        return extent.kind == .uncertainRange || extent.uncertainty != .exact ? .possible : .matches
    }

    private static func crossEraMatch(_ extent: TemporalExtent, from: TemporalDate?, to: TemporalDate?, calendar: String) -> TemporalMatch {
        if TemporalAxis.sameCalendar(calendar, extent.calendar), let earliest = extent.start {
            return to.map { dateKey($0, upper: true) < dateKey(earliest, upper: false) } == true ? .outside : .possible
        }
        if TemporalAxis.sameCalendar(calendar, extent.endCalendar), let latest = extent.end {
            return from.map { dateKey($0, upper: false) > dateKey(latest, upper: true) } == true ? .outside : .possible
        }
        return .unknown
    }

    private static func assertedMatch(_ extent: TemporalExtent, assertion: KnowledgeAssertion?, within window: TemporalQueryWindow) -> TemporalMatch {
        let result = windowMatch(extent, within: window)
        guard result != .outside else { return result }
        if extent.assertion == .unknown || assertion == .unknown { return .unknown }
        return (extent.assertion == .inferred || assertion == .inferred) && result == .matches ? .possible : result
    }

    /// Shared by read-only participation graphs. A graph must apply the same
    /// event/participant intersection as the temporal directory, including
    /// source-order axes and uncertainty, rather than borrow a campaign date.
    static func participationMatch(_ record: Participation, event: TemporalEventSnapshot, sourceExtent: TemporalExtent?,
                                   at point: TemporalQueryPoint?, within window: TemporalQueryWindow?) -> TemporalMatch {
        let source = window.map(TemporalSourceOrder.isSource) ?? TemporalSourceOrder.isSource(point)
        guard let extent = source ? sourceExtent : record.extent else { return .unknown }
        let state: TemporalMatch
        if let window {
            state = jointWindowMatch(source ? event.sourceExtent ?? event.extent : event.extent,
                extent, assertion: record.assertion, within: window)
        } else { state = assertedMatch(extent, assertion: record.assertion, at: point) }
        if state == .outside || event.match == .outside { return .outside }
        if state == .unknown || event.match == .unknown { return .unknown }
        return state == .possible || event.match == .possible ? .possible : .matches
    }

    /// A wide window must not join an event at one time to a participant at a
    /// different time. Only a common event ∩ participant ∩ window is simultaneous.
    private static func jointWindowMatch(_ event: TemporalExtent, _ participant: TemporalExtent,
                                         assertion: KnowledgeAssertion, within window: TemporalQueryWindow) -> TemporalMatch {
        let eventMatch = windowMatch(event, within: window)
        let participantMatch = assertedMatch(participant, assertion: assertion, within: window)
        if eventMatch == .outside || participantMatch == .outside { return .outside }
        switch window {
        case .ordered(let from, let to, let domain):
            guard event.narrativeDomain == domain, participant.narrativeDomain == domain else { return .unknown }
            var a = event, b = participant; a.narrativeDomain = nil; b.narrativeDomain = nil
            return jointWindowMatch(a, b, assertion: assertion, within: .narrative(from: from, to: to))
        case .narrative(let from, let to):
            guard event.narrativeDomain == nil, participant.narrativeDomain == nil, event.precision == .narrative, participant.precision == .narrative,
                  let eventStart = event.narrativeStart, let participantStart = participant.narrativeStart else { return .unknown }
            let starts: [Int?] = [eventStart, participantStart, from]
            let ends = [event.narrativeEnd ?? (event.kind == .interval ? nil : eventStart),
                        participant.narrativeEnd ?? (participant.kind == .interval ? nil : participantStart), to]
            if let lower = starts.compactMap({ $0 }).max(), let upper = ends.compactMap({ $0 }).min(), lower > upper { return .outside }
        case .date(let from, let to, let calendar):
            if event.isCrossEraRange {
                return crossEraMatch(event, from: from, to: to, calendar: calendar)
            }
            guard TemporalAxis.sameCalendar(event.calendar, calendar), TemporalAxis.sameCalendar(participant.calendar, calendar),
                  [.year, .month, .day].contains(event.precision), [.year, .month, .day].contains(participant.precision),
                  event.start != nil || event.end != nil, participant.start != nil || participant.end != nil else { return .unknown }
            let starts = [event.start, participant.start, from].compactMap { $0 }.map { dateKey($0, upper: false) }
            let ends = [event.end ?? (event.kind == .interval ? nil : event.start),
                        participant.end ?? (participant.kind == .interval ? nil : participant.start), to].compactMap { $0 }.map { dateKey($0, upper: true) }
            if let lower = starts.max(), let upper = ends.min(), lower > upper { return .outside }
        }
        if eventMatch == .unknown || participantMatch == .unknown { return .unknown }
        return eventMatch == .possible || participantMatch == .possible ? .possible : .matches
    }

    private struct WindowReadIndex {
        let anchors: [String: SourceAnchor]
        let visibleIDs: Set<String>
        let referenceIDs: Set<String>?
    }
    private static func windowReadIndex(in project: BookProject, boundary: KnowledgeReadBoundary) throws -> WindowReadIndex {
        var anchors: [String: SourceAnchor] = [:], visible = Set<String>()
        for values in [project.readingExperience?.anchors ?? [], project.temporalKnowledge?.anchors ?? []] {
            for anchor in values {
                try Task.checkCancellation()
                if anchors[anchor.id] == nil { anchors[anchor.id] = anchor }
            }
        }
        for entity in project.entities { try Task.checkCancellation(); if admits(entity.evidence, boundary: boundary) { visible.insert(entity.id) } }
        for event in project.events { try Task.checkCancellation(); if admits(event.evidence, boundary: boundary) { visible.insert(event.id) } }
        for document in project.activeDocuments { try Task.checkCancellation(); if admits(document.evidence, boundary: boundary) { visible.insert(document.id) } }
        var references: Set<String>?
        if let allowed = boundary.allowedUnitIDs {
            var ids = visible.union(allowed)
            for insight in project.insights {
                try Task.checkCancellation()
                if !insight.unitIDs.isEmpty, Set(insight.unitIDs).isSubset(of: allowed) { ids.insert(insight.id) }
            }
            references = ids
        }
        try Task.checkCancellation()
        return WindowReadIndex(anchors: anchors, visibleIDs: visible, referenceIDs: references)
    }

    public static func events(in project: BookProject, entityID: String? = nil, placeID: String? = nil,
                              within window: TemporalQueryWindow, boundary: KnowledgeReadBoundary) throws -> [TemporalEventSnapshot] {
        try validate(window: window)
        return try eventSnapshots(in: project, entityID: entityID, placeID: placeID, within: window, boundary: boundary,
                                  index: windowReadIndex(in: project, boundary: boundary))
    }

    private static func eventSnapshots(in project: BookProject, entityID: String?, placeID: String? = nil,
                                       within window: TemporalQueryWindow, boundary: KnowledgeReadBoundary,
                                       index: WindowReadIndex) throws -> [TemporalEventSnapshot] {
        try Task.checkCancellation()
        let sourceOrders = TemporalSourceOrder.orders(in: project, boundary: boundary)
        if let entityID, let ids = index.referenceIDs, !ids.contains(entityID) { return [] }
        if let placeID, let ids = index.referenceIDs, !ids.contains(placeID) { return [] }
        var metadata: [String: EventTemporalMetadata] = [:], participationByEvent: [String: [Participation]] = [:], presenceByEvent: [String: [EntityPresence]] = [:]
        for value in project.temporalKnowledge?.eventMetadata ?? [] { try Task.checkCancellation(); if metadata[value.eventID] == nil { metadata[value.eventID] = value } }
        if let entityID {
            for value in project.temporalKnowledge?.participations ?? [] {
                try Task.checkCancellation()
                if value.entityID == entityID, admits(value.sourceAnchorIDs, anchors: index.anchors, boundary: boundary) { participationByEvent[value.eventID, default: []].append(value) }
            }
            for value in project.temporalKnowledge?.presences ?? [] {
                try Task.checkCancellation()
                if value.entityID == entityID, let eventID = value.eventID,
                   value.placeID.map({ index.referenceIDs?.contains($0) ?? true }) ?? true,
                   admits(value.sourceAnchorIDs, anchors: index.anchors, boundary: boundary) { presenceByEvent[eventID, default: []].append(value) }
            }
        }
        var result: [TemporalEventSnapshot] = []
        for event in project.events {
            try Task.checkCancellation()
            guard admits(event.evidence, boundary: boundary), placeID.map({ event.placeIDs.contains($0) }) ?? true else { continue }
            let visible = visibleMetadata(metadata[event.id], anchors: index.anchors, boundary: boundary, referenceIDs: index.referenceIDs)
            let extent = visible?.readableExtent ?? legacyExtent(event)
            let source = TemporalSourceOrder.eventExtent(visible, evidence: event.evidence, anchors: index.anchors, orders: sourceOrders)
            let queryExtent = TemporalSourceOrder.isSource(window) ? source ?? extent : extent
            var state = assertedMatch(queryExtent, assertion: TemporalSourceOrder.isSource(window) ? queryExtent.assertion : visible?.assertion, within: window)
            guard state != .outside else { continue }
            var participations: [Participation] = [], presences: [EntityPresence] = [], states: [TemporalMatch] = [], participantMatch: TemporalMatch?
            if let entityID {
                let participation = participationByEvent[event.id] ?? [], presence = presenceByEvent[event.id] ?? []
                if !participation.isEmpty || !presence.isEmpty {
                    for value in participation {
                        try Task.checkCancellation()
                        let state = value.extent.map { jointWindowMatch(extent, $0, assertion: value.assertion, within: window) } ?? .unknown
                        if state != .outside { participations.append(value); states.append(state) }
                    }
                    for value in presence {
                        try Task.checkCancellation()
                        let state = jointWindowMatch(extent, value.extent, assertion: value.assertion, within: window)
                        if state != .outside { presences.append(value); states.append(state) }
                    }
                    guard !states.isEmpty else { continue }
                    participantMatch = states.contains(.matches) ? .matches : (states.contains(.possible) ? .possible : .unknown)
                } else {
                    guard event.participantIDs.contains(entityID) else { continue }
                    participantMatch = .unknown
                }
            }
            if participantMatch == .unknown { state = .unknown }
            else if participantMatch == .possible, state == .matches { state = .possible }
            let object = try adapt(event, metadata: visible, anchors: index.anchors, boundary: boundary, referenceIDs: index.referenceIDs)
            result.append(TemporalEventSnapshot(object: object, metadata: visible, extent: extent, match: state,
                participations: participations, presences: presences, participantMatch: participantMatch, sourceExtent: source))
        }
        try Task.checkCancellation()
        return result
    }

    public static func relations(in project: BookProject, within window: TemporalQueryWindow, boundary: KnowledgeReadBoundary) throws -> [TemporalRelationSnapshot] {
        try relationSnapshots(objectID: nil, in: project, within: window, boundary: boundary)
    }
    public static func relations(objectID: String, in project: BookProject, within window: TemporalQueryWindow, boundary: KnowledgeReadBoundary) throws -> [TemporalRelationSnapshot] {
        try relationSnapshots(objectID: objectID, in: project, within: window, boundary: boundary)
    }
    private static func relationSnapshots(objectID: String?, in project: BookProject, within window: TemporalQueryWindow, boundary: KnowledgeReadBoundary,
                                          preparedIndex: WindowReadIndex? = nil) throws -> [TemporalRelationSnapshot] {
        try validate(window: window)
        try Task.checkCancellation()
        let index = try preparedIndex ?? windowReadIndex(in: project, boundary: boundary)
        let sourceOrders = TemporalSourceOrder.orders(in: project, boundary: boundary)
        var metadata: [String: [RelationTemporalMetadata]] = [:], result: [TemporalRelationSnapshot] = []
        for value in project.temporalKnowledge?.relationMetadata ?? [] { try Task.checkCancellation(); metadata[value.relationID, default: []].append(value) }
        for relation in project.relations {
            try Task.checkCancellation()
            guard objectID.map({ relation.fromID == $0 || relation.toID == $0 }) ?? true,
                  index.visibleIDs.contains(relation.fromID), index.visibleIDs.contains(relation.toID), admits(relation.evidence, boundary: boundary) else { continue }
            let all = metadata[relation.id] ?? []
            var visible = false
            for value in all {
                try Task.checkCancellation()
                guard admits(value.sourceAnchorIDs, anchors: index.anchors, boundary: boundary) else { continue }
                visible = true
                let source = TemporalSourceOrder.extent(value.validity, evidence: relation.evidence, orders: sourceOrders)
                let extent = TemporalSourceOrder.isSource(window) ? source ?? value.validity : value.validity
                let state = assertedMatch(extent, assertion: TemporalSourceOrder.isSource(window) ? extent.assertion : value.assertion, within: window)
                var admitted = value
                if !(value.spatial?.referenceIDs.allSatisfy(index.visibleIDs.contains) ?? true) { admitted.spatial = nil }
                if state != .outside { result.append(TemporalRelationSnapshot(relation: relation, metadata: admitted, match: state, sourceExtent: source)) }
            }
            if !visible, all.isEmpty { result.append(TemporalRelationSnapshot(relation: relation, metadata: nil, match: .unknown)) }
        }
        try Task.checkCancellation()
        return result
    }

    public static func entitySnapshot(entityID: String, in project: BookProject, within window: TemporalQueryWindow,
                                      boundary: KnowledgeReadBoundary) throws -> EntityTimeSnapshot {
        try validate(window: window)
        let index = try windowReadIndex(in: project, boundary: boundary)
        var entity: TypedObject?
        for value in project.entities {
            try Task.checkCancellation()
            guard value.id == entityID else { continue }
            if admits(value.evidence, boundary: boundary) { entity = try adapt(value) }
            break
        }
        guard entity != nil else { return EntityTimeSnapshot(object: nil, presences: [], uncertainPresences: [], footprints: [], participations: [], uncertainParticipations: [], events: [], relations: []) }
        var exact: [EntityPresence] = [], uncertain: [EntityPresence] = [], participants: [Participation] = [], uncertainParticipants: [Participation] = []
        for value in project.temporalKnowledge?.presences ?? [] {
            try Task.checkCancellation()
            guard value.entityID == entityID, value.placeID.map(index.visibleIDs.contains) ?? true, value.eventID.map(index.visibleIDs.contains) ?? true,
                  admits(value.sourceAnchorIDs, anchors: index.anchors, boundary: boundary) else { continue }
            let state = assertedMatch(value.extent, assertion: value.assertion, within: window)
            if state == .matches, value.assertion == .explicit { exact.append(value) }
            else if state != .outside { uncertain.append(value) }
        }
        for value in project.temporalKnowledge?.participations ?? [] {
            try Task.checkCancellation()
            guard value.entityID == entityID, index.visibleIDs.contains(value.eventID), admits(value.sourceAnchorIDs, anchors: index.anchors, boundary: boundary) else { continue }
            let state = value.extent.map { assertedMatch($0, assertion: value.assertion, within: window) } ?? .unknown
            if state == .matches, value.assertion == .explicit { participants.append(value) }
            else if state != .outside { uncertainParticipants.append(value) }
        }
        return EntityTimeSnapshot(object: entity, presences: exact, uncertainPresences: uncertain,
            footprints: exact.filter { $0.placeID != nil }, participations: participants, uncertainParticipations: uncertainParticipants,
            events: try eventSnapshots(in: project, entityID: entityID, within: window, boundary: boundary, index: index),
            relations: try relationSnapshots(objectID: entityID, in: project, within: window, boundary: boundary, preparedIndex: index))
    }
}
