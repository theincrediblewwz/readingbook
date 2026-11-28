import Foundation

/// The movement described by the source, independent of time and map precision.
public enum SpatialRouteProgress: String, Codable, CaseIterable, Hashable, Sendable {
    case arrived, underway, planned, dispatched

    public var title: String {
        switch self {
        case .arrived: "已抵达"
        case .underway: "在途"
        case .planned: "计划前往"
        case .dispatched: "派人前往"
        }
    }
}

/// A directional shared relation between existing places. This is knowledge,
/// not a second map database or a saved copy of its participants.
public struct SpatialRelation: Codable, Hashable, Sendable {
    public var kind: String
    public var actorIDs: [String]
    public var viaPlaceIDs: [String]
    public var eventID: String?
    public var progress: SpatialRouteProgress?
    public init(kind: String = "movement", actorIDs: [String] = [], viaPlaceIDs: [String] = [], eventID: String? = nil,
                progress: SpatialRouteProgress? = nil) {
        self.kind = kind; self.actorIDs = actorIDs; self.viaPlaceIDs = viaPlaceIDs; self.eventID = eventID
        self.progress = progress
    }
    public var referenceIDs: [String] { actorIDs + viaPlaceIDs + [eventID].compactMap { $0 } }
}

public struct SpatialCoordinate: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public init(latitude: Double, longitude: Double) { self.latitude = latitude; self.longitude = longitude }
}

public struct SpatialRoute: Identifiable, Hashable, Sendable {
    public var id: String
    public var relationID: String
    public var eventID: String?
    public var title: String
    public var kind: String
    public var actorIDs: [String]
    public var actorNames: [String]
    public var placeIDs: [String]
    public var placeNames: [String]
    public var coordinates: [SpatialCoordinate]
    public var assertion: KnowledgeAssertion
    public var timeMatch: TemporalMatch
    public var extent: TemporalExtent
    public var explanation: String
    public var evidence: [Evidence]
    public var locationNotes: [String]
    /// Transient display grouping derived from admitted event metadata.
    public var affinityID: String? = nil
    public var affinityTitle: String? = nil
    public var sourceDestinations: [ReadingEvidenceDestination] = []
    public var progress: SpatialRouteProgress? = nil
    public var isUncertain: Bool { assertion != .explicit || timeMatch == .possible || timeMatch == .unknown }

    /// The first line on the detail card and subsequent AI reads use the
    /// same source clips. The saved source destinations stay available in full.
    public func cardSources(in project: BookProject) -> [ReadingEvidenceDestination] {
        let ranked = ReadingWorkbenchExcerpts.rankedPassages(from: sourceDestinations.map(\.evidence), matching: title)
        let matched = ranked.filter { $0.score > 0 }
        guard !matched.isEmpty else { return sourceDestinations }
        let picked = Set(matched.map(\.index))
        let clips = matched.map { entry -> ReadingEvidenceDestination in
            let original = sourceDestinations[entry.index]
            guard entry.proof != original.evidence,
                  let anchor = ReadingExperienceRuntime.excerptAnchor(entry.proof.quote, within: original, in: project) else { return original }
            return .anchor(anchor)
        }
        return clips + sourceDestinations.enumerated().filter { !picked.contains($0.offset) }.map(\.element)
    }
}

public enum SpatialRouteOverview {
    /// Separate long cross-region lines only when the workbench has a clear
    /// shorter set for comparison. This applies to drawing, not event meaning.
    public static func crossRegionIDs(in routes: [SpatialRoute]) -> Set<String> {
        let spans = routes.compactMap { route -> (id: String, kilometers: Double)? in
            guard let first = route.coordinates.first, let last = route.coordinates.last, route.coordinates.count >= 2,
                  route.coordinates.allSatisfy({ (-90...90).contains($0.latitude) && (-180...180).contains($0.longitude) }) else { return nil }
            let span = route.coordinates.reduce(0.0) { maximum, point in
                max(maximum, distance(first, point), distance(last, point))
            }
            return span >= 1 ? (route.relationID, span) : nil
        }.sorted { $0.kilometers < $1.kilometers }
        guard spans.count >= 3 else { return [] }
        let split = (max(2, (spans.count + 1) / 2)..<spans.count).filter { index in
            spans[index].kilometers >= 250 && spans[index].kilometers >= spans[index - 1].kilometers * 3
        }.max { lhs, rhs in
            spans[lhs].kilometers / spans[lhs - 1].kilometers < spans[rhs].kilometers / spans[rhs - 1].kilometers
        }
        return split.map { Set(spans[$0...].map(\.id)) } ?? []
    }

    private static func distance(_ a: SpatialCoordinate, _ b: SpatialCoordinate) -> Double {
        let radians = Double.pi / 180
        let latitude = sin((a.latitude - b.latitude) * radians / 2)
        let longitude = sin((a.longitude - b.longitude) * radians / 2)
        let haversine = latitude * latitude + cos(a.latitude * radians) * cos(b.latitude * radians) * longitude * longitude
        return 12_742 * asin(sqrt(min(1, max(0, haversine))))
    }
}

public enum SpatialKnowledgeRuntime {
    /// Respects the same source/object boundary as every other component.
    /// No participant-by-place inference, geocoding or interpolation is hidden here.
    public static func routes(in project: BookProject, boundary: KnowledgeReadBoundary = .all,
                              at point: TemporalQueryPoint? = nil, within window: TemporalQueryWindow? = nil,
                              actorID: String? = nil, eventIDs: Set<String>? = nil,
                              relevantObjectIDs: Set<String>? = nil, relationIDs: Set<String>? = nil,
                              versionIDs: Set<String>? = nil, limit: Int = 128) throws -> [SpatialRoute] {
        guard (1...128).contains(limit) else { throw ReadingError.invalid("地图路线数量应在1–128之间。") }
        try Task.checkCancellation()
        guard project.temporalKnowledge?.relationMetadata.contains(where: { $0.spatial != nil }) == true else { return [] }
        let objects = try TemporalKnowledgeRuntime.objects(in: project, boundary: boundary)
        let byID = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let anchors = Dictionary(((project.readingExperience?.anchors ?? []) + (project.temporalKnowledge?.anchors ?? [])).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let unitOrder = Dictionary(project.units.map { ($0.id, $0.order) }, uniquingKeysWith: { first, _ in first })
        let records = try window.map { try TemporalKnowledgeRuntime.relations(in: project, within: $0, boundary: boundary) }
            ?? TemporalKnowledgeRuntime.relations(in: project, at: point, boundary: boundary)
        let locations = TemporalKnowledgeRuntime.locationEntityIDs(in: project, boundary: boundary)
        // objects already contains admitted, parent-redacted adapters. Reuse
        // them instead of rebuilding every event snapshot/version a second time.
        let families = SpatialMarkerSeeds.familyRoots(objects: objects)
        let filteringTime = point != nil || window != nil
        var result: [SpatialRoute] = [], undated: [SpatialRoute] = []
        for record in records {
            try Task.checkCancellation()
            guard let metadata = record.metadata, let spatial = metadata.spatial,
                  relationIDs.map({ $0.contains(record.relation.id) }) ?? true,
                  versionIDs.map({ $0.contains(metadata.id) }) ?? true,
                  actorID.map({ spatial.actorIDs.contains($0) }) ?? true,
                  eventIDs.map({ allowed in spatial.eventID.map { allowed.contains($0) } ?? false }) ?? true else { continue }
            // Incomparable/unknown dates are not outside the chosen period.
            // Keep them visibly uncertain, consistently with timeline events.
            // An associated event is not permission to borrow its date.
            let unresolved = filteringTime && record.match == .unknown
            if unresolved && undated.count == limit { continue }
            let ids = [record.relation.fromID] + spatial.viaPlaceIDs + [record.relation.toID]
            guard spatial.referenceIDs.allSatisfy({ byID[$0] != nil }),
                  relevantObjectIDs.map({ !$0.isDisjoint(with: ids + spatial.actorIDs + [spatial.eventID].compactMap { $0 }) }) ?? true else { continue }
            let places = ids.compactMap { byID[$0] }
            guard places.count == ids.count, places.allSatisfy({ locations.contains($0.id) && $0.latitude != nil && $0.longitude != nil }) else { continue }
            let coordinates = places.compactMap { p -> SpatialCoordinate? in
                guard let lat = p.latitude, let lon = p.longitude, lat.isFinite, lon.isFinite,
                      (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
                return .init(latitude: lat, longitude: lon)
            }
            guard coordinates.count == places.count else { continue }
            var evidence = record.relation.evidence
            let proofs = metadata.sourceAnchorIDs.compactMap { anchors[$0] }
            for anchor in proofs {
                let item = Evidence(unitID: anchor.unitID, quote: anchor.quote)
                if !evidence.contains(item) { evidence.append(item) }
            }
            let route = SpatialRoute(id: metadata.id, relationID: record.relation.id, eventID: spatial.eventID,
                title: record.relation.label, kind: spatial.kind, actorIDs: spatial.actorIDs,
                actorNames: spatial.actorIDs.compactMap { byID[$0]?.name }, placeIDs: ids, placeNames: places.map(\.name),
                coordinates: coordinates, assertion: metadata.assertion, timeMatch: record.match,
                extent: metadata.validity, explanation: metadata.explanation, evidence: evidence,
                locationNotes: places.map { $0.locationNote ?? "现代地理参考位置" },
                affinityID: spatial.eventID.flatMap { families[$0] },
                affinityTitle: spatial.eventID.flatMap { families[$0] }.flatMap { byID[$0]?.name },
                sourceDestinations: ReadingEvidenceDestination.ordered(evidence: record.relation.evidence, anchors: proofs, unitOrder: unitOrder),
                progress: spatial.progress)
            if unresolved { undated.append(route) } else { result.append(route) }
            if result.count == limit { break }
        }
        // Unresolved routes cannot crowd known matching routes out of the cap.
        return result + undated.prefix(limit - result.count)
    }
}

/// Geographic geometry stays attached to the route as the map pans/rotates.
public enum SpatialRouteGeometry {
    /// Drawing-only interpolation through admitted waypoints; not new route facts.
    public static func displayCurve(_ path: [SpatialCoordinate]) -> [SpatialCoordinate] {
        guard path.count > 1, path.count <= 258, path.allSatisfy({ $0.latitude.isFinite && $0.longitude.isFinite && abs($0.latitude) <= 90 && abs($0.longitude) <= 180 }) else { return [] }
        var points = [SpatialCoordinate]()
        for point in path {
            var p = point
            if let previous = points.last {
                while p.longitude - previous.longitude > 180 { p.longitude -= 360 }
                while p.longitude - previous.longitude < -180 { p.longitude += 360 }
                if previous == p { continue }
            }
            points.append(p)
        }
        guard points.count > 2 else { return path }
        var result = [SpatialCoordinate]()
        for index in 0..<(points.count - 1) {
            let p0 = points[max(0, index - 1)], p1 = points[index], p2 = points[index + 1], p3 = points[min(points.count - 1, index + 2)]
            for step in 0..<8 {
                let t = Double(step) / 8, t2 = t * t, t3 = t2 * t
                func blend(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double { 0.5 * (2*b + (c-a)*t + (2*a-5*b+4*c-d)*t2 + (-a+3*b-3*c+d)*t3) }
                let lat = min(90, max(-90, blend(p0.latitude, p1.latitude, p2.latitude, p3.latitude)))
                let lon = blend(p0.longitude, p1.longitude, p2.longitude, p3.longitude)
                result.append(.init(latitude: lat, longitude: (lon + 540).truncatingRemainder(dividingBy: 360) - 180))
            }
        }
        result.append(path.last!); return result
    }
    /// Taper is visual weight, never troop strength or an occupied territory.
    public static func ribbon(_ path: [SpatialCoordinate]) -> [SpatialCoordinate] {
        guard path.count > 1, path.count <= 4096, path.allSatisfy({ $0.latitude.isFinite && $0.longitude.isFinite && abs($0.latitude) <= 90 && abs($0.longitude) <= 180 }) else { return [] }
        let scale = max(0.01, cos((path.map(\.latitude).reduce(0, +) / Double(path.count)) * .pi / 180))
        func dx(_ a: SpatialCoordinate, _ b: SpatialCoordinate) -> Double {
            var delta = b.longitude - a.longitude
            if delta > 180 { delta -= 360 }; if delta < -180 { delta += 360 }; return delta * scale
        }
        let length = zip(path, path.dropFirst()).reduce(0.0) { $0 + hypot(dx($1.0, $1.1), $1.1.latitude - $1.0.latitude) }
        guard length > 0 else { return [] }
        let width = min(0.008, max(0.00002, length * 0.003))
        var left = [SpatialCoordinate](), right = [SpatialCoordinate]()
        for index in path.indices {
            let before = path[max(0, index - 1)], after = path[min(path.count - 1, index + 1)]
            let x = dx(before, after), y = after.latitude - before.latitude, distance = hypot(x, y)
            guard distance > 0 else { continue }
            let half = width * (0.3 + 0.7 * Double(index) / Double(path.count - 1))
            func side(_ sign: Double) -> SpatialCoordinate {
                let lon = path[index].longitude - sign * y / distance * half / scale
                return .init(latitude: min(90, max(-90, path[index].latitude + sign * x / distance * half)), longitude: (lon + 540).truncatingRemainder(dividingBy: 360) - 180)
            }
            left.append(side(1)); right.append(side(-1))
        }
        return left.count > 1 ? left + right.reversed() : []
    }
    public static func arrowhead(_ path: [SpatialCoordinate]) -> [SpatialCoordinate] {
        guard let end = path.last, path.count > 1 else { return [] }
        let radians = Double.pi / 180, radius = 6_371_000.0
        for start in path.dropLast().reversed() {
            let a = start.latitude * radians, b = end.latitude * radians, delta = (end.longitude - start.longitude) * radians
            let h = pow(sin((b-a)/2), 2) + cos(a) * cos(b) * pow(sin(delta/2), 2)
            let distance = radius * 2 * asin(sqrt(min(1, max(0, h))))
            guard distance.isFinite else { return [] }
            if distance < 1 { continue }
            let heading = atan2(sin(delta)*cos(b), cos(a)*sin(b)-sin(a)*cos(b)*cos(delta))
            func move(_ origin: SpatialCoordinate, bearing: Double, meters: Double) -> SpatialCoordinate {
                let lat = origin.latitude*radians, lon = origin.longitude*radians, arc = meters/radius
                let next = asin(sin(lat)*cos(arc)+cos(lat)*sin(arc)*cos(bearing))
                let lng = lon + atan2(sin(bearing)*sin(arc)*cos(lat), cos(arc)-sin(lat)*sin(next))
                let normalized = (lng/radians + 540).truncatingRemainder(dividingBy: 360) - 180
                return .init(latitude: next/radians, longitude: normalized)
            }
            let tip = move(start, bearing: heading, meters: distance*0.82)
            let length = min(distance*0.15, max(30, min(5000, distance*0.07)))
            let base = move(tip, bearing: heading + .pi, meters: length)
            return [tip, move(base, bearing: heading + .pi/2, meters: length*0.55), move(base, bearing: heading - .pi/2, meters: length*0.55)]
        }
        return []
    }
}
