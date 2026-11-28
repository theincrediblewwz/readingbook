import Foundation

/// A schematic outline for one shared event. Vertices reference existing
/// places in ring order, and the outline has its own original-text evidence.
public struct SpatialAreaSource: Codable, Hashable, Sendable {
    public var title: String
    public var placeIDs: [String]
    public var sourceAnchorIDs: [String]
    public var explanation: String

    public init(title: String, placeIDs: [String], sourceAnchorIDs: [String], explanation: String) {
        self.title = title; self.placeIDs = placeIDs; self.sourceAnchorIDs = sourceAnchorIDs; self.explanation = explanation
    }

    /// A sentence mentioning these sites is the minimal support for placing
    /// them around the same area. The shape still remains a schematic outline.
    func citesPlace(name: String, aliases: [String], in quotes: [String]) -> Bool {
        func normalize(_ text: String) -> String {
            let compact = text.filter { !$0.isWhitespace }
            return (compact.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? compact).lowercased()
        }
        let names = ([name] + aliases).map(normalize).filter { $0.count >= 2 || $0 == normalize(name) && !$0.isEmpty }
        return quotes.lazy.map(normalize).contains { quote in names.contains(where: quote.contains) }
    }
}

public struct SpatialArea: Identifiable, Hashable, Sendable {
    public var id: String { eventID }
    public let eventID: String
    public let title: String
    public let placeNames: [String]
    public let coordinates: [SpatialCoordinate]
    public let labelCoordinate: SpatialCoordinate
    public let timeMatch: TemporalMatch
    public let explanation: String
    public let evidence: [Evidence]
    public let sourceDestinations: [ReadingEvidenceDestination]
}

enum SpatialAreaGeometry {
    /// Validate a simple ring using unwrapped longitude so local outlines
    /// near the date line have the same checks as other outlines.
    static func labelCoordinate(_ ring: [SpatialCoordinate]) -> SpatialCoordinate? {
        guard (3...16).contains(ring.count), let origin = ring.first,
              ring.allSatisfy({ abs($0.latitude) <= 85 && abs($0.longitude) <= 180 }) else { return nil }
        let points = ring.map { coordinate -> CGPoint in
            let delta = coordinate.longitude - origin.longitude
            return CGPoint(x: delta - (delta / 360).rounded() * 360, y: coordinate.latitude - origin.latitude)
        }
        guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(), maxX - minX < 180 else { return nil }
        func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        func intersects(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
            guard max(min(a.x, b.x), min(c.x, d.x)) <= min(max(a.x, b.x), max(c.x, d.x)),
                  max(min(a.y, b.y), min(c.y, d.y)) <= min(max(a.y, b.y), max(c.y, d.y)) else { return false }
            return cross(a, b, c) * cross(a, b, d) <= 0 && cross(c, d, a) * cross(c, d, b) <= 0
        }
        var twiceArea = 0.0, centroidX = 0.0, centroidY = 0.0
        for index in points.indices {
            let next = (index + 1) % points.count, a = points[index], b = points[next]
            guard hypot(a.x - b.x, a.y - b.y) > 0.000_000_01 else { return nil }
            for other in points.indices.dropFirst(index + 2) where (other + 1) % points.count != index {
                if intersects(a, b, points[other], points[(other + 1) % points.count]) { return nil }
            }
            let product = a.x * b.y - b.x * a.y
            twiceArea += product
            centroidX += (a.x + b.x) * product; centroidY += (a.y + b.y) * product
        }
        guard abs(twiceArea) > 0.000_000_000_1 else { return nil }
        let longitude = origin.longitude + centroidX / (3 * twiceArea)
        return .init(latitude: origin.latitude + centroidY / (3 * twiceArea),
                     longitude: longitude - (longitude / 360).rounded() * 360)
    }
}

extension SpatialKnowledgeRuntime {
    public static func areas(in project: BookProject, boundary: KnowledgeReadBoundary = .all,
                             eventIDs: Set<String>, at point: TemporalQueryPoint? = nil,
                             within window: TemporalQueryWindow? = nil) throws -> [SpatialArea] {
        guard !eventIDs.isEmpty, project.temporalKnowledge?.eventMetadata.contains(where: { $0.area != nil }) == true else { return [] }
        let events = try window.map { try TemporalKnowledgeRuntime.events(in: project, within: $0, boundary: boundary) }
            ?? TemporalKnowledgeRuntime.events(in: project, at: point, boundary: boundary)
        let candidates = events.filter { eventIDs.contains($0.object.id) && $0.metadata?.area != nil }
        guard !candidates.isEmpty else { return [] }
        let objects = try TemporalKnowledgeRuntime.objects(in: project, boundary: boundary)
        return areas(candidates, in: project, objects: Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }))
    }

    static func areas(_ candidates: [TemporalEventSnapshot], in project: BookProject, objects: [String: TypedObject]) -> [SpatialArea] {
        guard candidates.contains(where: { $0.metadata?.area != nil }) else { return [] }
        let anchors = Dictionary(((project.readingExperience?.anchors ?? []) + (project.temporalKnowledge?.anchors ?? []))
            .map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let unitOrder = Dictionary(project.units.map { ($0.id, $0.order) }, uniquingKeysWith: { first, _ in first })
        var result: [SpatialArea] = []
        for candidate in candidates {
            guard let area = candidate.metadata?.area, candidate.match != .outside, !area.sourceAnchorIDs.isEmpty else { continue }
            let places = area.placeIDs.compactMap { objects[$0] }
            guard places.count == area.placeIDs.count else { continue }
            let ring = places.compactMap { place -> SpatialCoordinate? in
                guard let lat = place.latitude, let lon = place.longitude else { return nil }
                return .init(latitude: lat, longitude: lon)
            }
            let proofs = area.sourceAnchorIDs.compactMap { anchors[$0] }
            guard ring.count == places.count, let center = SpatialAreaGeometry.labelCoordinate(ring),
                  proofs.count == area.sourceAnchorIDs.count else { continue }
            let evidence = proofs.map { Evidence(unitID: $0.unitID, quote: $0.quote) }
            result.append(.init(eventID: candidate.object.id, title: area.title, placeNames: places.map(\.name), coordinates: ring,
                                labelCoordinate: center, timeMatch: candidate.match, explanation: area.explanation, evidence: evidence,
                                sourceDestinations: ReadingEvidenceDestination.ordered(evidence: [], anchors: proofs, unitOrder: unitOrder)))
            if result.count == 32 { break }
        }
        return result
    }
}
