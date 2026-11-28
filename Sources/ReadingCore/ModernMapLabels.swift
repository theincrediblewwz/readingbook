import Foundation

public enum ModernMapBasemap: String, CaseIterable, Codable, Sendable {
    case street, satellite

    public static let preferenceKey = "readingbook.map.basemap"

    public var title: String {
        switch self {
        case .street: return "普通地图"
        case .satellite: return "卫星影像"
        }
    }

    // Preserve the actual appearance from before the two preferences were split.
    public static func migratePreference(in defaults: UserDefaults) {
        guard defaults.object(forKey: preferenceKey) == nil else { return }
        let previousDetail = (defaults.object(forKey: ModernMapLabelDetail.preferenceKey) as? Int)
            .flatMap(ModernMapLabelDetail.init(rawValue:))
        let basemap: Self = previousDetail == .minimal || previousDetail == .majorPlaces ? .satellite : .street
        defaults.set(basemap.rawValue, forKey: preferenceKey)
    }
}

public enum ModernMapLabelDetail: Int, CaseIterable, Codable, Sendable {
    case minimal, majorPlaces, standard

    public static let preferenceKey = "readingbook.map.modernLabels"

    public var title: String {
        switch self {
        case .minimal: return "最简"
        case .majorPlaces: return "省市"
        case .standard: return "正常"
        }
    }

    public var identifier: String {
        switch self {
        case .minimal: return "minimal"
        case .majorPlaces: return "majorPlaces"
        case .standard: return "standard"
        }
    }
}

public struct ModernMapPlace: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case region, city }
    public let id: Int
    public let name: String
    public let type: Kind
    public let latitude: Double
    public let longitude: Double
    public let rank: Int
    public let minimumZoom: Double

    public init(id: Int, name: String, type: Kind, latitude: Double, longitude: Double, rank: Int, minimumZoom: Double) {
        self.id = id; self.name = name; self.type = type; self.latitude = latitude; self.longitude = longitude
        self.rank = rank; self.minimumZoom = minimumZoom
    }

    public var coordinate: SpatialCoordinate { .init(latitude: latitude, longitude: longitude) }
}

public struct ModernMapLabelPlacement: Identifiable, Equatable, Sendable {
    public var id: Int { place.id }
    public let place: ModernMapPlace
    public let point: CGPoint
    public let frame: CGRect

    /// The catalog is ordered by reference importance. Native projection and
    /// the view's real labels and panels decide what is on screen.
    public static func visible(_ catalog: [ModernMapPlace], in size: CGSize, center: SpatialCoordinate,
                               latitudeSpan: Double, longitudeSpan: Double, avoiding obstacles: [CGRect],
                               project: (SpatialCoordinate) -> CGPoint?) -> [Self] {
        guard size.width.isFinite, size.height.isFinite, size.width >= 80, size.height >= 40,
              size.width <= 10_000, size.height <= 10_000,
              abs(center.latitude) <= 90, abs(center.longitude) <= 180,
              latitudeSpan > 0, latitudeSpan <= 180, longitudeSpan > 0, longitudeSpan <= 360 else { return [] }
        let viewport = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8)
        let zoom = log2(360 * size.width / (256 * longitudeSpan))
        let limit = min(32, max(4, Int(size.width * size.height / 24_000)))
        let latitudeRadius = latitudeSpan * 0.70, longitudeRadius = longitudeSpan * 0.70
        var occupied = obstacles.filter { !$0.isEmpty && $0.intersects(viewport) }
        var placements: [Self] = []
        var projectedCount = 0
        for place in catalog where place.minimumZoom <= zoom && abs(place.latitude - center.latitude) <= latitudeRadius {
            let delta = abs(place.longitude - center.longitude)
            guard min(delta, 360 - delta) <= longitudeRadius else { continue }
            projectedCount += 1
            if projectedCount > 160 { break }
            guard let point = project(place.coordinate), point.x.isFinite, point.y.isFinite else { continue }
            let textWidth = place.name.unicodeScalars.reduce(0.0) { width, scalar in width + (scalar.value > 255 ? 12 : 6.4) }
            let width = min(196, max(32, textWidth + 14))
            let xs = place.type == .city ? [point.x + 7, point.x - width - 7] : [point.x - width / 2]
            let anchor = CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)
            let frames = xs.map { CGRect(x: $0, y: point.y - 10, width: width, height: 20) }
            guard let frame = frames.first(where: { candidate in
                let footprint = candidate.union(anchor)
                return viewport.contains(footprint) && !occupied.contains(where: { $0.intersects(footprint) })
            }) else { continue }
            placements.append(.init(place: place, point: point, frame: frame))
            occupied.append(frame.union(anchor).insetBy(dx: -9, dy: -7))
            if placements.count == limit { break }
        }
        return placements
    }
}
