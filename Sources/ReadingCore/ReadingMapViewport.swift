import Foundation

public enum ReadingMapFraming: String, Codable, Hashable, Sendable {
    case overview, local
}

enum ReadingRouteScreenCoverage: String {
    case complete, segment, notVisible = "not_visible", notDrawn = "not_drawn", visible, unverified

    var label: String {
        switch self {
        case .complete: "中心线完整可见"
        case .segment: "只露出一段"
        case .notVisible: "已绘，当前画面看不到"
        case .notDrawn: "本面板未绘"
        case .visible: "有线段可见，完整性未核实"
        case .unverified: "未取得屏幕核对"
        }
    }
}

public struct ReadingMapMarkerGroup: Codable, Hashable, Sendable {
    public var id: String
    public var objectIDs: [String]
    public var routeIDs: [String]
    public init(id: String, objectIDs: [String], routeIDs: [String]) { self.id = id; self.objectIDs = objectIDs; self.routeIDs = routeIDs }
    public var isValid: Bool { !id.isEmpty && id.utf8.count <= 1024 && objectIDs.count <= 10_000 && routeIDs.count <= 1024 }
}

/// One rendered placement. Repeated placements retain the badge's count.
public struct ReadingMapGroupMarker: Codable, Hashable, Sendable {
    public let targetID: String
    public let category: SpatialMarkerCategory

    public init(targetID: String, category: SpatialMarkerCategory) {
        self.targetID = targetID
        self.category = category
    }
}

public struct ReadingMapVisibility: Codable, Hashable, Sendable {
    public let objectIDs: [String]
    public let visibleRouteIDs: [String]
    public let fullyVisibleRouteIDs: [String]
    public let markerGroups: [ReadingMapMarkerGroup]

    public init(objectIDs: [String], visibleRouteIDs: [String], fullyVisibleRouteIDs: [String], markerGroups: [ReadingMapMarkerGroup]) {
        self.objectIDs = objectIDs
        self.visibleRouteIDs = visibleRouteIDs
        self.fullyVisibleRouteIDs = fullyVisibleRouteIDs
        self.markerGroups = markerGroups
    }

    fileprivate func isValid(projected: Set<String>) -> Bool {
        objectIDs.count <= 10_000 && visibleRouteIDs.count <= 1024 && fullyVisibleRouteIDs.count <= 1024
            && Set(visibleRouteIDs).isSubset(of: projected)
            && Set(fullyVisibleRouteIDs).isSubset(of: Set(visibleRouteIDs))
            && markerGroups.count <= 512 && markerGroups.allSatisfy(\.isValid)
            && markerGroups.reduce(0, { $0 + $1.objectIDs.count + $1.routeIDs.count }) <= 10_000
    }
}

struct ReadingMapRouteVisibility {
    let projected: Set<String>
    let visible: Set<String>
    let fullyVisible: Set<String>?
    let measuredCount: Int?

    var summary: String {
        let complete = fullyVisible.map { "其中中心线完整可见 \($0.count) 条，部分可见 \(visible.count - $0.count) 条。" }
            ?? "中心线完整可见数未测。"
        var text = "当前画面确认有线段可见 \(visible.count) 条（含完整可见）。\(complete)本轮可读的已绘路线 \(projected.count) 条。"
        if let measuredCount {
            text += "已确认整条无可见线段 \(measuredCount - visible.count) 条。"
            if measuredCount < projected.count {
                text += "有 \(projected.count - measuredCount) 条已绘路线的画面可见程度未测。"
            }
        } else if projected.count > visible.count {
            text += "其余已绘路线的画面可见程度未核实。"
        }
        return text
    }
}

/// Ephemeral renderer observations, not saved geography or analysis. The host
/// reports settled cameras only; model-facing tools reapply the query boundary.
public struct ReadingMapViewport: Codable, Hashable, Sendable {
    public var partID: String
    public var latitude: Double
    public var longitude: Double
    public var latitudeDelta: Double
    public var longitudeDelta: Double
    public var objectIDs: [String]
    public var visibleRouteIDs: [String]
    public var projectedRouteIDs: [String]
    public var markerGroups: [ReadingMapMarkerGroup]?
    /// nil is an older/unmeasured observation; it must not imply zero or all.
    /// These route centerlines were projected wholly inside the viewport and
    /// outside known occlusions, with a renderer safety margin.
    public var fullyVisibleRouteIDs: [String]?
    /// Routes whose entire centerline could be tested against the current
    /// viewport. A route missing from this set has unknown screen coverage.
    public var measuredRouteIDs: [String]?
    /// The same screen projection with only the companion and progress panels
    /// removed from clipping. Nil when those panels do not change visibility.
    public var withoutReadingPanels: ReadingMapVisibility?
    public var framing: ReadingMapFraming?
    /// Display-layer membership among the currently plotted routes.
    public var crossRegionRouteIDs: [String]?
    public var openGroupEventIDs: [String]?
    public var openGroupMarkers: [ReadingMapGroupMarker]?
    public var basemap: ModernMapBasemap?
    public var modernMapLabelDetail: ModernMapLabelDetail?
    public var modernPlaceCount: Int?
    public var plottedAreaEventIDs: [String]?
    /// A settled screen-space observation of the polygon outline. Nil means
    /// it was not measured; the fill may extend beyond a visible outline.
    public var visibleAreaOutlineEventIDs: [String]?
    public init(partID: String, latitude: Double, longitude: Double, latitudeDelta: Double, longitudeDelta: Double,
                objectIDs: [String], visibleRouteIDs: [String], projectedRouteIDs: [String], markerGroups: [ReadingMapMarkerGroup]? = nil,
                fullyVisibleRouteIDs: [String]? = nil, withoutReadingPanels: ReadingMapVisibility? = nil,
                framing: ReadingMapFraming? = nil, crossRegionRouteIDs: [String]? = nil, openGroupEventIDs: [String]? = nil,
                basemap: ModernMapBasemap? = nil, modernMapLabelDetail: ModernMapLabelDetail? = nil, modernPlaceCount: Int? = nil,
                plottedAreaEventIDs: [String]? = nil, visibleAreaOutlineEventIDs: [String]? = nil,
                measuredRouteIDs: [String]? = nil, openGroupMarkers: [ReadingMapGroupMarker]? = nil) {
        self.partID = partID; self.latitude = latitude; self.longitude = longitude
        self.latitudeDelta = latitudeDelta; self.longitudeDelta = longitudeDelta; self.objectIDs = objectIDs
        self.visibleRouteIDs = visibleRouteIDs; self.projectedRouteIDs = projectedRouteIDs
        self.markerGroups = markerGroups; self.fullyVisibleRouteIDs = fullyVisibleRouteIDs
        self.withoutReadingPanels = withoutReadingPanels
        self.framing = framing; self.crossRegionRouteIDs = crossRegionRouteIDs; self.openGroupEventIDs = openGroupEventIDs
        self.basemap = basemap; self.modernMapLabelDetail = modernMapLabelDetail; self.modernPlaceCount = modernPlaceCount
        self.plottedAreaEventIDs = plottedAreaEventIDs
        self.visibleAreaOutlineEventIDs = visibleAreaOutlineEventIDs
        self.measuredRouteIDs = measuredRouteIDs
        self.openGroupMarkers = openGroupMarkers
    }

    func openMarkerGroupSummary(objects: Set<String>, routes: Set<String>) -> String? {
        // Describe the screen total only if the whole group is in query scope.
        guard let openGroupMarkers, !openGroupMarkers.isEmpty,
              openGroupMarkers.allSatisfy({ marker in
                  (marker.category == .route ? routes : objects).contains(marker.targetID)
              }) else { return nil }
        let counts = Dictionary(grouping: openGroupMarkers, by: \.category)
        let parts = SpatialMarkerCategory.allCases.compactMap { category in
            counts[category].map { "\(category.title) \($0.count)" }
        }
        return "当前展开的这组在地图上的数字和卡片总数都是 \(openGroupMarkers.count) 个标记。分类为\(parts.joined(separator: "、"))。"
    }

    func routeVisibility(admitting relationIDs: Set<String>) -> ReadingMapRouteVisibility {
        let projected = Set(projectedRouteIDs).intersection(relationIDs)
        let visible = projected.intersection(visibleRouteIDs)
        return .init(projected: projected, visible: visible,
                     fullyVisible: fullyVisibleRouteIDs.map { visible.intersection($0) },
                     measuredCount: measuredRouteIDs.map { projected.intersection($0).count })
    }

    func routesWithoutReadingPanels(among projected: Set<String>) -> (visible: Set<String>, fullyVisible: Set<String>)? {
        guard let withoutReadingPanels else { return nil }
        let visible = projected.intersection(withoutReadingPanels.visibleRouteIDs)
        return (visible, visible.intersection(withoutReadingPanels.fullyVisibleRouteIDs))
    }

    func routeCoverage(_ id: String) -> ReadingRouteScreenCoverage {
        guard projectedRouteIDs.contains(id) else { return .notDrawn }
        if visibleRouteIDs.contains(id) {
            guard let fullyVisibleRouteIDs else { return .visible }
            return fullyVisibleRouteIDs.contains(id) ? .complete : .segment
        }
        return measuredRouteIDs?.contains(id) == true ? .notVisible : .unverified
    }

    public var isValid: Bool {
        let projected = Set(projectedRouteIDs)
        let groupIsValid = openGroupMarkers.map { markers in
            markers.count <= SpatialMarkerPacking.maximumMarkers
                && markers.allSatisfy { !$0.targetID.isEmpty && $0.targetID.utf8.count <= 256 }
        } ?? true
        return !partID.isEmpty && partID.utf8.count <= 256 && latitude.isFinite && abs(latitude) <= 90
        && longitude.isFinite && abs(longitude) <= 180 && latitudeDelta.isFinite && (0...180).contains(latitudeDelta)
        && longitudeDelta.isFinite && (0...360).contains(longitudeDelta)
        && objectIDs.count <= 10_000 && visibleRouteIDs.count <= 1024 && projectedRouteIDs.count <= 1024
        && (fullyVisibleRouteIDs?.count ?? 0) <= 1024
        && Set(fullyVisibleRouteIDs ?? []).isSubset(of: Set(visibleRouteIDs).intersection(projected))
        && (measuredRouteIDs.map { ids in
            ids.count <= 1024 && Set(ids).isSubset(of: projected) && Set(visibleRouteIDs).isSubset(of: Set(ids))
        } ?? true)
        && (crossRegionRouteIDs?.count ?? 0) <= 1024 && Set(crossRegionRouteIDs ?? []).isSubset(of: projected)
        && (openGroupEventIDs?.count ?? 0) <= 10_000
        && groupIsValid
        && (plottedAreaEventIDs?.count ?? 0) <= 32 && (visibleAreaOutlineEventIDs?.count ?? 0) <= 32
        && Set(visibleAreaOutlineEventIDs ?? []).isSubset(of: Set(plottedAreaEventIDs ?? []))
        && (modernPlaceCount.map { count in
            (modernMapLabelDetail == .minimal && count == 0) || (modernMapLabelDetail == .majorPlaces && (0...32).contains(count))
        } ?? true)
        && (markerGroups?.count ?? 0) <= 512 && (markerGroups ?? []).allSatisfy(\.isValid)
        && (markerGroups ?? []).reduce(0, { $0 + $1.objectIDs.count + $1.routeIDs.count }) <= 10_000
        && (withoutReadingPanels.map { visible in
            visible.isValid(projected: projected)
                && Set(objectIDs).isSubset(of: Set(visible.objectIDs))
                && Set(visibleRouteIDs).isSubset(of: Set(visible.visibleRouteIDs))
                && Set(fullyVisibleRouteIDs ?? []).isSubset(of: Set(visible.fullyVisibleRouteIDs))
                && Set(markerGroups ?? []).isSubset(of: Set(visible.markerGroups))
        } ?? true)
    }
}

public struct ReadingViewTimeWindow: Codable, Hashable, Sendable {
    public var groupID: String
    public var axis: String
    public var from: Double
    public var to: Double
    public var current: Double
    public init(groupID: String, axis: String, from: Double, to: Double, current: Double) {
        self.groupID = groupID; self.axis = axis; self.from = from; self.to = to; self.current = current
    }
    public var isValid: Bool {
        !groupID.isEmpty && groupID.utf8.count <= 256 && !axis.isEmpty && axis.utf8.count <= 256
        && [from, to, current].allSatisfy { $0.isFinite && abs($0) <= 1_000_000_000_000 }
        && from <= current && current <= to
    }

    func rangeLabel(units: [SourceUnit]) -> String {
        TemporalAxis(axis).rangeLabel(from: from, to: to, units: units)
    }
}

/// Screen-space clipping after the map has projected its coordinates. Cut out
/// floating cards before declaring a point or any portion of a route visible.
public enum SpatialViewportVisibility {
    /// Largest unobscured rectangle, used only when explicitly fitting a map.
    /// Sweep horizontal edges and merge vertical blockers instead of sampling
    /// pixels or rebuilding knowledge as the camera moves.
    public static func availableRect(in viewport: CGRect, excluding occlusions: [CGRect], padding: CGFloat = 20, contentAspectRatio: CGFloat? = nil) -> CGRect? {
        guard !viewport.isNull, !viewport.isInfinite, viewport.width > 0, viewport.height > 0,
              [viewport.minX, viewport.minY, viewport.maxX, viewport.maxY].allSatisfy(\.isFinite),
              padding.isFinite, padding >= 0, contentAspectRatio.map({ $0.isFinite && $0 > 0 }) ?? true, occlusions.count <= 64,
              occlusions.allSatisfy({ !$0.isNull && !$0.isInfinite && [$0.minX, $0.minY, $0.maxX, $0.maxY].allSatisfy(\.isFinite) }) else { return nil }
        let bounds = viewport.insetBy(dx: padding, dy: padding)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let blocks = occlusions.filter { !$0.isEmpty }.map { $0.insetBy(dx: -padding, dy: -padding).intersection(bounds) }.filter { !$0.isNull && !$0.isEmpty }
        let xs = Array(Set([bounds.minX, bounds.maxX] + blocks.flatMap { [$0.minX, $0.maxX] })).sorted()
        var best: CGRect?
        func consider(_ rect: CGRect) {
            guard rect.width > 0, rect.height > 0 else { return }
            let area = rect.width * rect.height, oldArea = best.map { $0.width * $0.height } ?? -1
            let distance = abs(rect.midX - bounds.midX) + abs(rect.midY - bounds.midY)
            let oldDistance = best.map { abs($0.midX - bounds.midX) + abs($0.midY - bounds.midY) } ?? .infinity
            // Fit the actual target, not just the largest pixel area: a wide,
            // shallow strip can otherwise force an unnecessarily distant zoom.
            let score = contentAspectRatio.map { min(rect.width / $0, rect.height) } ?? area
            let oldScore = best.map { old in contentAspectRatio.map { min(old.width / $0, old.height) } ?? oldArea } ?? -1
            if score > oldScore || score == oldScore && (area > oldArea || area == oldArea && distance < oldDistance) { best = rect }
        }
        for (index, left) in xs.enumerated() {
            for right in xs.dropFirst(index + 1) where right > left {
                let covered = blocks.filter { $0.minX < right && $0.maxX > left }.sorted { $0.minY < $1.minY }
                var top = bounds.minY
                for block in covered {
                    if block.minY > top { consider(CGRect(x: left, y: top, width: right - left, height: block.minY - top)) }
                    top = max(top, block.maxY)
                }
                if top < bounds.maxY { consider(CGRect(x: left, y: top, width: right - left, height: bounds.maxY - top)) }
            }
        }
        return best
    }
    public static func contains(_ point: CGPoint, in viewport: CGRect, excluding occlusions: [CGRect]) -> Bool {
        point.x.isFinite && point.y.isFinite && viewport.contains(point) && !occlusions.contains { $0.contains(point) }
    }
    public static func intersects(_ path: [CGPoint], viewport: CGRect, excluding occlusions: [CGRect]) -> Bool {
        guard path.count > 1, viewport.width > 0, viewport.height > 0 else { return false }
        for (a, b) in zip(path, path.dropFirst()) {
            guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite,
                  let interval = clip(a, b, rect: viewport) else { continue }
            var visible = [interval]
            for rect in occlusions {
                guard let covered = clip(a, b, rect: rect) else { continue }
                visible = visible.flatMap { range -> [ClosedRange<Double>] in
                    if covered.upperBound < range.lowerBound || covered.lowerBound > range.upperBound { return [range] }
                    var remainder: [ClosedRange<Double>] = []
                    if covered.lowerBound > range.lowerBound { remainder.append(range.lowerBound...min(range.upperBound, covered.lowerBound)) }
                    if covered.upperBound < range.upperBound { remainder.append(max(range.lowerBound, covered.upperBound)...range.upperBound) }
                    return remainder
                }
                if visible.isEmpty { break }
            }
            if visible.contains(where: { $0.upperBound - $0.lowerBound > 0.000001 }) { return true }
        }
        return false
    }
    /// A full-path proof is stronger than intersection. Two exposed endpoints
    /// do not prove that the middle avoids a card; a clipped or missing path
    /// cannot be declared complete. Work is bounded by path segments/cards.
    public static func fullyContains(_ path: [CGPoint], viewport: CGRect, excluding occlusions: [CGRect], clearance: CGFloat = 0) -> Bool {
        guard path.count > 1, path.count <= 4096, occlusions.count <= 64,
              !viewport.isNull, !viewport.isInfinite,
              [viewport.minX, viewport.minY, viewport.width, viewport.height, clearance].allSatisfy(\.isFinite), clearance >= 0,
              occlusions.allSatisfy({ !$0.isNull && !$0.isInfinite && [$0.minX, $0.minY, $0.width, $0.height].allSatisfy(\.isFinite) }) else { return false }
        let bounds = viewport.insetBy(dx: clearance, dy: clearance)
        guard bounds.width > 0, bounds.height > 0,
              path.allSatisfy({ $0.x.isFinite && $0.y.isFinite && bounds.contains($0) }),
              zip(path, path.dropFirst()).contains(where: { hypot($0.x - $1.x, $0.y - $1.y) > 0.000001 }) else { return false }
        let blocks = occlusions.filter { !$0.isEmpty }.map { $0.insetBy(dx: -clearance, dy: -clearance) }
        return zip(path, path.dropFirst()).allSatisfy { a, b in blocks.allSatisfy { clip(a, b, rect: $0) == nil } }
    }
    private static func clip(_ a: CGPoint, _ b: CGPoint, rect: CGRect) -> ClosedRange<Double>? {
        guard !rect.isNull, !rect.isInfinite, rect.width > 0, rect.height > 0 else { return nil }
        let dx = b.x - a.x, dy = b.y - a.y
        var lower = 0.0, upper = 1.0
        for (p, q) in [(-dx, a.x - rect.minX), (dx, rect.maxX - a.x), (-dy, a.y - rect.minY), (dy, rect.maxY - a.y)] {
            if p == 0 { if q < 0 { return nil }; continue }
            let t = q / p
            if p < 0 { lower = max(lower, t) } else { upper = min(upper, t) }
            if lower > upper { return nil }
        }
        return lower...upper
    }
}
