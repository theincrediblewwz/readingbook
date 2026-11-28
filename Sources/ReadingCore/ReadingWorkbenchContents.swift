import Foundation

/// References supplied by a mounted component after its own filters and
/// selection are applied. The query resolves them against its frozen grants.
public struct ReadingWorkbenchContents: Equatable, Sendable {
    public enum OpenArrow: Equatable, Sendable {
        case relation(partID: String, edgeID: String)
        case mapRoute(partID: String, versionID: String)
    }
    /// Identity of the opened spatial record, including the particular
    /// route version when several versions share a relation.
    public enum OpenMapCard: Hashable, Sendable {
        case route(relationID: String, versionID: String)
        case area(eventID: String)
    }

    public struct TimelineFocus: Equatable, Sendable {
        public struct EventList: Equatable, Sendable {
            public let phaseID: String?
            public let title: String
            public let eventIDs: [String]

            public init(phaseID: String? = nil, title: String, eventIDs: [String]) {
                self.phaseID = phaseID; self.title = title; self.eventIDs = eventIDs
            }
        }

        public let axis: String?
        public let selectedEventIDs: [String]
        public let openList: EventList?
        public let openIntervals: [TimelineRangeAnnotation]?

        public init(axis: String?, selectedEventIDs: [String], openList: EventList?, openIntervals: [TimelineRangeAnnotation]? = nil) {
            self.axis = axis; self.selectedEventIDs = selectedEventIDs; self.openList = openList
            self.openIntervals = openIntervals
        }
    }

    public struct OpenEventCard: Equatable, Sendable {
        public let eventID: String
        public let sources: [ReadingEvidenceDestination]
        public let outsideTimeFilter: Bool

        public init(eventID: String, evidence: [Evidence], outsideTimeFilter: Bool = false) {
            self.init(eventID: eventID, sources: evidence.map(ReadingEvidenceDestination.quotation), outsideTimeFilter: outsideTimeFilter)
        }

        public init(eventID: String, sources: [ReadingEvidenceDestination], outsideTimeFilter: Bool = false) {
            self.eventID = eventID; self.sources = sources; self.outsideTimeFilter = outsideTimeFilter
        }
    }

    public enum Record: Hashable, Sendable {
        case object(String)
        case document(String)
        case source(Evidence)
        case route(String, TemporalMatch, versionID: String? = nil)
        case area(String, TemporalMatch)
        case connection(CompositionEdge)

        var category: String {
            switch self {
            case .object: return "object"
            case .document: return "document"
            case .source: return "source"
            case .route: return "route"
            case .area: return "area"
            case .connection: return "connection"
            }
        }
    }

    public struct Part: Equatable, Sendable {
        public let id: String
        public let title: String
        public let primitive: CompositionPrimitive
        public let records: [Record]
        public let partial: Bool
        public let crossRegionRouteIDs: Set<String>?
        public let visibleAreaOutlineEventIDs: Set<String>?
        public let timeGroup: String?
        public let openMapCard: OpenMapCard?
        public let timelineFocus: TimelineFocus?
        public let openEventCard: OpenEventCard?

        public init(id: String, title: String, primitive: CompositionPrimitive, records: [Record], partial: Bool = false,
                    crossRegionRouteIDs: Set<String>? = nil, visibleAreaOutlineEventIDs: Set<String>? = nil, timeGroup: String? = nil,
                    openMapCard: OpenMapCard? = nil, timelineFocus: TimelineFocus? = nil, openEventCard: OpenEventCard? = nil) {
            self.id = id
            self.title = title
            self.primitive = primitive
            var seen = Set<Record>()
            var unique: [Record] = []
            for record in records where seen.insert(record).inserted {
                unique.append(record)
                if unique.count > 10_000 { break }
            }
            self.records = unique.count > 10_000 ? Array(unique.dropLast()) : unique
            self.partial = partial || unique.count > 10_000
            self.crossRegionRouteIDs = crossRegionRouteIDs
            self.visibleAreaOutlineEventIDs = visibleAreaOutlineEventIDs
            self.timeGroup = timeGroup
            self.openMapCard = openMapCard
            self.timelineFocus = timelineFocus
            self.openEventCard = openEventCard
        }
    }

    public let bookID: String
    public let sourceHash: String
    public let rendererID: String
    public let parts: [Part]
    public let navigableEventIDs: [String]
    public let timelineDateEventIDs: [String]
    public let observesReadingFocus: Bool
    public let rangeSourcePanelIDs: [String]
    public let sourceExcerptTitles: [String: String]
    public let mostRecentArrow: OpenArrow?

    public init(bookID: String, sourceHash: String, rendererID: String, parts: [Part], navigableEventIDs: [String] = [],
                timelineDateEventIDs: [String] = [],
                observesReadingFocus: Bool = false, rangeSourcePanelIDs: [String] = [], sourceExcerptTitles: [String: String] = [:],
                mostRecentArrow: OpenArrow? = nil) {
        self.bookID = bookID
        self.sourceHash = sourceHash
        self.rendererID = rendererID
        self.parts = parts
        self.navigableEventIDs = navigableEventIDs
        self.timelineDateEventIDs = timelineDateEventIDs
        self.observesReadingFocus = observesReadingFocus
        self.rangeSourcePanelIDs = rangeSourcePanelIDs
        self.sourceExcerptTitles = sourceExcerptTitles
        self.mostRecentArrow = mostRecentArrow
    }
}

extension ReadingQuerySession {
    func shortWorkbenchRecordBrief(_ contents: ReadingWorkbenchContents, maximumBytes: Int = 4_500) throws -> String? {
        let parts = contents.parts.filter { part in
            [.objectList, .table, .objectDetail].contains(part.primitive) && part.records.contains { $0.category == "object" }
        }
        guard !parts.isEmpty, let scoped = scopedKnowledgeProject() else { return nil }
        let objects = Dictionary(scoped.entities.map { ($0.id, ($0.name, $0.summary)) }
            + scoped.events.map { ($0.id, ($0.name, $0.summary)) }, uniquingKeysWith: { first, _ in first })
        let header = "这是当前打开的工作台中可复用的已存条目（资料），正文已在本轮完整提供。先用这些条目与正文回答，缺少具体资料时再查。"
        let footer = "这份简报仅列本轮可用的部分条目，其他资料仍可按需读取。"
        var remaining = maximumBytes - header.utf8.count - footer.utf8.count - 2
        var lines = [header], seen = Set<String>(), omitted = parts.count > 4
        for part in parts.prefix(4) {
            try Task.checkCancellation()
            let title = "「\(Self.workbenchLabel(part.title, limit: 50))」"
            var rows: [String] = []
            for record in part.records.prefix(40) {
                guard case .object(let id) = record, let (name, summary) = objects[id], seen.insert(id).inserted else { continue }
                let brief = Self.workbenchLabel(summary, limit: 58)
                let row = "- " + Self.workbenchLabel(name, limit: 74) + (brief.isEmpty ? "" : "｜" + brief)
                let size = row.utf8.count + 1 + (rows.isEmpty ? title.utf8.count + 1 : 0)
                guard size <= remaining else { omitted = true; break }
                rows.append(row); remaining -= size
            }
            if !rows.isEmpty { lines += [title] + rows }
            omitted = omitted || part.partial || part.records.count > 40
        }
        guard lines.count > 1 else { return nil }
        if omitted { lines.append(footer) }
        return lines.joined(separator: "\n")
    }

    func readWorkbench(_ contents: ReadingWorkbenchContents, arguments: [String: Any], maximumBytes: Int,
                       scoped: BookProject, boundary: KnowledgeReadBoundary) throws -> String {
        guard contents.bookID == snapshot.bookID, contents.sourceHash == snapshot.sourceHash,
              contents.parts.count <= 32, Set(contents.parts.map(\.id)).count == contents.parts.count else {
            throw invalid("当前工作台的资料快照无效。")
        }
        if let rendererID = arguments["rendererID"] as? String, rendererID != contents.rendererID {
            return try json(["ok": false, "status": "workspace_changed", "message": "当前工作台已切换，请重新查看当前面板。"])
        }
        let kind = arguments["recordKind"] as? String
        let mapRecords = kind == "route" || kind == "area"
        let requested = arguments["partID"] as? String
        let graphRecords = kind == "connection" && requested == nil
        let parts = mapRecords ? contents.parts.filter { $0.primitive == .map }
            : graphRecords ? contents.parts.filter { $0.primitive == .relations } : contents.parts
        let inferred = (mapRecords || graphRecords) && parts.count == 1 ? parts.first?.id : nil
        guard let id = requested ?? inferred else {
            return try page(parts.map { part in
                ["partID": part.id, "title": String(part.title.prefix(100)), "primitive": part.primitive.rawValue,
                 "rendererID": contents.rendererID, "partial": part.partial]
            }, arguments, maximumBytes)
        }
        guard let part = contents.parts.first(where: { $0.id == id }) else {
            return try json(["ok": false, "status": "part_unavailable", "message": "当前没有展开这个面板，请先读取面板目录。"])
        }

        let records = kind.map { category in part.records.filter { $0.category == category } } ?? part.records
        let viewport = part.primitive == .map ? readyMapViewport(rendererID: contents.rendererID, partID: part.id) : nil
        let needsObjects = records.contains { $0.category == "object" }
        let objects = needsObjects ? Dictionary(try TemporalKnowledgeRuntime.objects(in: scoped, boundary: boundary).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        let hasConnections = records.contains { $0.category == "connection" }
        let connectionNames = hasConnections ? workbenchConnectionNames(in: scoped) : [:]
        let connectionEvidence: (Evidence) -> Bool = hasConnections ? savedKnowledgeEvidenceAdmitter(in: scoped) : { _ in false }
        let documents = Dictionary(readableDocuments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let routeVersions = try workbenchRoutes(records, in: scoped, boundary: boundary)
        let areaEvents = Set(records.compactMap { record -> String? in
            if case .area(let id, _) = record { return id }
            return nil
        })
        let areas = try SpatialKnowledgeRuntime.areas(in: scoped, boundary: boundary, eventIDs: areaEvents)
        let areaByEvent = Dictionary(areas.map { ($0.eventID, $0) }, uniquingKeysWith: { first, _ in first })
        func sourceIDs(_ evidence: [Evidence]) -> [String] {
            Array(Set(evidence.filter(snapshot.admits).map(\.unitID))).sorted().prefix(12).map { $0 }
        }
        let rows: [[String: Any]] = try records.compactMap { record in
            try Task.checkCancellation()
            switch record {
            case .object(let id):
                guard let object = objects[id] else { return nil }
                var row: [String: Any] = ["kind": object.kind.rawValue, "id": id, "name": String(object.name.prefix(100)),
                    "summary": String(object.summary.prefix(220)), "sourceUnitIDs": sourceIDs(object.evidence)]
                if let time = object.temporalExtent, !time.sourceText.isEmpty { row["recordedTime"] = String(time.sourceText.prefix(120)) }
                if let location = object.locationNote { row["locationNote"] = String(location.prefix(120)) }
                return row
            case .document(let id):
                guard let document = documents[id] else { return nil }
                return ["kind": "document", "id": id, "title": String(document.title.prefix(100)), "sourceUnitIDs": sourceIDs(document.evidence)]
            case .source(let evidence):
                guard snapshot.admits(evidence), let source = snapshot.sourceSlice(id: evidence.unitID),
                      let range = source.text.range(of: evidence.quote, options: .literal) else { return nil }
                var row: [String: Any] = ["kind": "source", "unitID": evidence.unitID, "locator": source.locator]
                if let start = range.lowerBound.samePosition(in: source.text), let end = range.upperBound.samePosition(in: source.text) {
                    row["offset"] = source.text.distance(from: source.text.startIndex, to: start)
                    row["length"] = source.text.distance(from: start, to: end)
                }
                return row
            case .route(let id, let match, let versionID):
                let recordedVersion = versionID ?? part.openRouteVersion(relationID: id)
                guard let route = routeVersions.first(where: { $0.relationID == id && (recordedVersion == nil || $0.id == recordedVersion) }) else { return nil }
                var row: [String: Any] = ["kind": "route", "id": id, "name": String(route.title.prefix(100)), "action": String(route.kind.prefix(80)),
                    "actors": route.actorNames.prefix(8).map { String($0.prefix(80)) },
                    "places": route.placeNames.prefix(24).map { String($0.prefix(80)) },
                    "assertion": route.assertion.rawValue, "timeMatch": match.rawValue,
                    "recordedTime": String(route.extent.sourceText.prefix(120)), "sourceUnitIDs": sourceIDs(route.evidence)]
                if let progress = route.progress { row["progress"] = progress.rawValue }
                if part.primitive == .map {
                    let coverage = part.routeCoverage(id, in: viewport)
                    row["screenCoverage"] = coverage.rawValue
                    if versionID != nil, coverage != .notDrawn, workspace?.observationStatus?.permitsVisibility != false,
                       let target = ReadingAnswerRouteTarget.make(partID: part.id, route: route) {
                        row["routeLinkID"] = target.key
                        row["routeVersionID"] = route.id
                    }
                }
                if let regional = part.crossRegionRouteIDs {
                    row["mapLayer"] = regional.contains(id) ? "crossRegion" : "local"
                }
                return row
            case .area(let id, let match):
                guard let area = areaByEvent[id], area.evidence.allSatisfy(snapshot.admits) else { return nil }
                var row: [String: Any] = ["kind": "area", "eventID": id, "name": String(area.title.prefix(140)),
                        "places": area.placeNames.map { String($0.prefix(80)) }, "geometry": "schematic",
                        "renderedAs": "filled_polygon_with_dashed_outline", "timeFilterBasis": "linked_event",
                        "timeMatch": match.rawValue, "explanation": String(area.explanation.prefix(360)),
                        "sourceUnitIDs": sourceIDs(area.evidence)]
                if let visible = part.visibleAreaOutlineEventIDs { row["outlineVisible"] = visible.contains(id) }
                return row
            case .connection(let edge):
                guard admitsWorkbenchConnection(edge, names: connectionNames, admitsEvidence: connectionEvidence) else { return nil }
                return ["kind": "connection", "id": edge.id, "fromID": edge.fromID, "toID": edge.toID, "label": String(edge.label.prefix(100)),
                    "fromName": Self.workbenchLabel(connectionNames[edge.fromID] ?? "", limit: 100),
                    "toName": Self.workbenchLabel(connectionNames[edge.toID] ?? "", limit: 100),
                    "sourceUnitIDs": sourceIDs(edge.evidence)]
            }
        }
        var metadata: [String: Any] = part.primitive == .relations ? ["partID": part.id, "graphRendererID": contents.rendererID,
            "projectionPartial": part.partial || rows.count < records.count,
            "note": "关系图箭头按fromName指向toName。用 [连线名](relation:这里的id) 链接所讲的具体箭头；正文出处另用原文编号。"] : [:]
        if part.primitive == .map, rows.contains(where: { $0["routeLinkID"] != nil }) {
            metadata["partID"] = part.id
            metadata["routeRendererID"] = contents.rendererID
            metadata["note"] = "用 [路线名](route:routeLinkID) 点回地图上这条路线。正文出处另用原文编号。"
        }
        return try page(rows, arguments, maximumBytes, metadata: metadata)
    }

    func workbenchRoutes(_ records: [ReadingWorkbenchContents.Record], in scoped: BookProject,
                         boundary: KnowledgeReadBoundary) throws -> [SpatialRoute] {
        var relations = Set<String>(), versions = Set<String>(), legacy = false
        for record in records {
            guard case .route(let relationID, _, let versionID) = record else { continue }
            relations.insert(relationID)
            if let versionID { versions.insert(versionID) } else { legacy = true }
        }
        guard !relations.isEmpty else { return [] }
        return try SpatialKnowledgeRuntime.routes(in: scoped, boundary: boundary, relationIDs: relations, versionIDs: legacy ? nil : versions)
    }
}

extension ReadingWorkbenchContents.Part {
    func openRouteVersion(relationID: String) -> String? {
        if case .route(let id, let version) = openMapCard, id == relationID { return version }
        return nil
    }

    func routeCoverage(_ relationID: String, in viewport: ReadingMapViewport?) -> ReadingRouteScreenCoverage {
        guard let viewport else { return .unverified }
        let coverage = viewport.routeCoverage(relationID)
        guard coverage != .notDrawn else { return coverage }
        let versions = records.lazy.filter { if case .route(let id, _, _) = $0 { return id == relationID }; return false }
        // The viewport counts action IDs. That count cannot establish which
        // version a reader can see if multiple paths share the same action.
        return versions.prefix(2).count > 1 ? .unverified : coverage
    }
}
