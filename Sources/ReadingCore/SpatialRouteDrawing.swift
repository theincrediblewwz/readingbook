import Foundation

/// Disposable Mercator viewport, normalized to one world. No route facts or
/// persisted settings live here; drawing widths are expressed in screen points.
public struct SpatialRouteViewport: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var screenWidth: Double
    public init?(x: Double, y: Double, width: Double, height: Double, screenWidth: Double) {
        guard [x, y, width, height, screenWidth].allSatisfy(\.isFinite),
              width > 0, width <= 64, height > 0, height <= 64, screenWidth > 0 else { return nil }
        self.x = x; self.y = y; self.width = width; self.height = height; self.screenWidth = screenWidth
    }
    public var unitsPerPoint: Double { width / screenWidth }
}

/// A smooth, tapered direction band and screen-sized arrowheads. The original
/// waypoints are never changed. Uncertain routes retain a dashed center line.
public struct SpatialRouteDrawing: Sendable {
    public var centerline: [SpatialCoordinate]
    public var outerGlow: [SpatialCoordinate]
    public var innerGlow: [SpatialCoordinate]
    public var ribbon: [SpatialCoordinate]
    public var arrows: [[SpatialCoordinate]]

    fileprivate struct Point: Sendable {
        var x: Double
        var y: Double
        static func + (a: Self, b: Self) -> Self { .init(x: a.x + b.x, y: a.y + b.y) }
        static func - (a: Self, b: Self) -> Self { .init(x: a.x - b.x, y: a.y - b.y) }
        static func * (a: Self, b: Double) -> Self { .init(x: a.x * b, y: a.y * b) }
        var length: Double { hypot(x, y) }
    }
    private static func projected(_ p: SpatialCoordinate) -> Point {
        let lat = min(85.05112878, max(-85.05112878, p.latitude)) * .pi / 180
        return .init(x: (p.longitude + 180) / 360, y: (1 - log(tan(.pi / 4 + lat / 2)) / .pi) / 2)
    }
    private static func coordinate(_ p: Point) -> SpatialCoordinate {
        let x = p.x - floor(p.x)
        let latitude = atan(sinh(.pi * (1 - 2 * min(1, max(0, p.y))))) * 180 / .pi
        return .init(latitude: latitude, longitude: x * 360 - 180)
    }

    /// Camera-independent data shared by all drawings of one route.
    public struct Centerline: Sendable {
        public let coordinates: [SpatialCoordinate]
        fileprivate let points: [Point]
        fileprivate let distances: [Double]

        public init?(_ waypoints: [SpatialCoordinate]) {
            let curve = SpatialRouteGeometry.displayCurve(waypoints)
            guard curve.count > 1, let end = curve.last else { return nil }
            // Each eighth sample is an original waypoint. Bound the drawing
            // without losing those waypoints.
            let step = [1, 2, 4, 8].first { (curve.count - 1) / $0 + 2 <= 520 } ?? 8
            coordinates = stride(from: 0, to: curve.count - 1, by: step).map { curve[$0] } + [end]
            var points: [Point] = [], distances = [0.0]
            for coordinate in coordinates {
                var point = SpatialRouteDrawing.projected(coordinate)
                if let last = points.last {
                    point.x += (last.x - point.x).rounded()
                    let length = (point - last).length
                    if length < 1e-14 { continue }
                    distances.append(distances[distances.count - 1] + length)
                }
                points.append(point)
            }
            guard points.count > 1 else { return nil }
            self.points = points
            self.distances = distances
        }
    }

    public static func make(_ waypoints: [SpatialCoordinate], viewport: SpatialRouteViewport, widthScale: Double = 1) -> Self? {
        Centerline(waypoints).flatMap { make($0, viewport: viewport, widthScale: widthScale) }
    }

    public static func make(_ line: Centerline, viewport: SpatialRouteViewport, widthScale: Double = 1) -> Self? {
        guard (0.4...1.2).contains(widthScale), let total = line.distances.last, total > 1e-14 else { return nil }
        let shift = (viewport.x + viewport.width / 2 - line.points[line.points.count / 2].x).rounded()
        let points = line.points.map { Point(x: $0.x + shift, y: $0.y) }
        let distances = line.distances
        let scale = viewport.unitsPerPoint
        let startWidth = min(8, max(1.5, total / scale * 0.15)) * widthScale, endWidth = startWidth * 0.44
        func band(extra: Double) -> [SpatialCoordinate] {
            var left: [SpatialCoordinate] = [], right: [SpatialCoordinate] = []
            for index in points.indices {
                let before = points[max(0, index - 1)], after = points[min(points.count - 1, index + 1)]
                var tangent = after - before
                if tangent.length < 1e-14 {
                    tangent = index > 0 ? points[index] - before : after - points[index]
                }
                let length = tangent.length
                guard length > 1e-14 else { continue }
                let width = startWidth + (endWidth - startWidth) * distances[index] / total + extra
                let normal = Point(x: -tangent.y / length, y: tangent.x / length) * (width * scale / 2)
                left.append(coordinate(points[index] + normal)); right.append(coordinate(points[index] - normal))
            }
            return left.count > 1 ? left + right.reversed() : []
        }
        func at(_ distance: Double) -> (Point, Point)? {
            let d = min(total, max(0, distance))
            for index in 1..<points.count where distances[index] >= d {
                let delta = points[index] - points[index - 1], length = delta.length
                if length > 1e-14 { return (points[index - 1] + delta * ((d - distances[index - 1]) / length), delta * (1 / length)) }
            }
            return nil
        }
        func head(_ distance: Double, length: Double, width: Double) -> [SpatialCoordinate]? {
            guard let (tip, direction) = at(distance) else { return nil }
            let base = tip - direction * (length * scale)
            let wing = Point(x: -direction.y, y: direction.x) * (width * scale / 2)
            return [tip, base + wing, base + direction * (length * scale * 0.28), base - wing].map(coordinate)
        }
        func inside(_ p: Point) -> Bool {
            p.x >= viewport.x && p.x <= viewport.x + viewport.width && p.y >= viewport.y && p.y <= viewport.y + viewport.height
        }
        // Clip segments before scheduling repeated directions: a close-up must
        // work even when both endpoints and the terminal arrow are offscreen.
        func clipped(_ a: Point, _ b: Point) -> ClosedRange<Double>? {
            let d = b - a, pad = 16 * scale
            var lower = 0.0, upper = 1.0
            for (p, q) in [(-d.x, a.x - viewport.x + pad), (d.x, viewport.x + viewport.width + pad - a.x),
                           (-d.y, a.y - viewport.y + pad), (d.y, viewport.y + viewport.height + pad - a.y)] {
                if abs(p) < 1e-15 { if q < 0 { return nil }; continue }
                let t = q / p
                if p < 0 { lower = max(lower, t) } else { upper = min(upper, t) }
                if lower > upper { return nil }
            }
            return lower...upper
        }
        var ranges: [ClosedRange<Double>] = []
        for index in 1..<points.count {
            if let segment = clipped(points[index - 1], points[index]) {
                let length = distances[index] - distances[index - 1]
                ranges.append((distances[index - 1] + length * segment.lowerBound)...(distances[index - 1] + length * segment.upperBound))
            }
        }
        let terminalWidth = max(15, startWidth * 2.9)
        let middleWidth = max(11.5, startWidth * 2.05)
        let terminal = total - min(terminalWidth * 1.3 * scale, total * 0.12)
        let spacing = (widthScale < 1 ? 210 : 160) * scale
        let separation = (terminalWidth * 1.12 + middleWidth) * scale
        var positions: [Double] = []
        if let (tip, _) = at(terminal), inside(tip) { positions.append(terminal) }
        for range in ranges where positions.count < 8 {
            var distance = ceil(range.lowerBound / spacing) * spacing
            while distance <= range.upperBound, positions.count < 8 {
                if distance > 24 * scale, distance < total - 32 * scale,
                   positions.allSatisfy({ abs($0 - distance) > separation }) { positions.append(distance) }
                distance += spacing
            }
        }
        if positions.isEmpty, let range = ranges.max(by: { $0.upperBound - $0.lowerBound < $1.upperBound - $1.lowerBound }),
           range.upperBound - range.lowerBound > 40 * scale { positions.append((range.lowerBound + range.upperBound) / 2) }
        let arrows = positions.compactMap { d -> [SpatialCoordinate]? in
            let isTerminal = d == terminal
            let width = min(isTerminal ? terminalWidth : middleWidth, d / scale * 0.68)
            guard width >= 2 else { return nil }
            return head(d, length: width * (isTerminal ? 1.12 : 1.06), width: width)
        }
        return .init(centerline: line.coordinates, outerGlow: band(extra: 10 * widthScale), innerGlow: band(extra: 4 * widthScale), ribbon: band(extra: 0), arrows: arrows)
    }
}
