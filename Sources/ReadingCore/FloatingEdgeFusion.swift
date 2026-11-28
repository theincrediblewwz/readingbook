import Foundation

/// A local, constant-size Bézier neck. Coordinates are measured inward from
/// the chosen workspace edge, then mirrored; it never scans other windows.
public enum FloatingEdgeFusion {
    public struct Neck: Equatable, Sendable {
        public var edgeStart: CGPoint
        public var edgeEnd: CGPoint
        public var joinStart: CGPoint
        public var joinEnd: CGPoint
        public var control1: CGPoint
        public var control2: CGPoint
        public var control3: CGPoint
        public var control4: CGPoint
        public var bounds: CGRect {
            let points = [edgeStart, edgeEnd, joinStart, joinEnd, control1, control2, control3, control4]
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
    }
    public static func neck(surface: CGRect, strip: CGRect, edge: FloatingWindowEdge,
                            viewport: CGSize, strength: Double, approachGap: CGFloat? = nil) -> Neck? {
        guard [surface.minX, surface.minY, surface.width, surface.height, strip.minX, strip.minY,
               strip.width, strip.height, viewport.width, viewport.height, strength].allSatisfy(\.isFinite),
              surface.width > 0, surface.height > 0, strip.width > 0, strip.height > 0,
              viewport.width > 0, viewport.height > 0 else { return nil }
        let t = CGFloat(min(1, max(0, strength)))
        let vertical = edge.isVertical, along = vertical ? viewport.height : viewport.width
        let depth = vertical ? viewport.width : viewport.height
        let stripCenter = min(along, max(0, vertical ? strip.midY : strip.midX))
        let surfaceCenter = min(along, max(0, vertical ? surface.midY : surface.midX))
        let gap: CGFloat
        switch edge { case .left: gap = surface.minX; case .right: gap = depth - surface.maxX
        case .top: gap = surface.minY; case .bottom: gap = depth - surface.maxY }
        // Proximity, rather than just the animation clock, controls adhesion.
        // A distant neck stays narrow; near contact it spreads over the flat
        // side including its corners. Smoothstep keeps both ends gentle.
        let proximity = min(1, max(0, 1 - max(0, approachGap.flatMap { $0.isFinite ? $0 : nil } ?? gap) / 28))
        let spread = proximity * proximity * (3 - 2 * proximity)
        let surfaceSpan = vertical ? surface.height : surface.width
        let fullHalf = surfaceSpan / 2
        let initialBase = min(along / 2, 3 + 7*t)
        let initialJoin = min(surfaceSpan * 0.1, 4 + 10*t)
        let center = stripCenter + (surfaceCenter - stripCenter) * spread
        let halfBase = initialBase + (fullHalf - initialBase) * spread
        let halfJoin = initialJoin + (fullHalf - initialJoin) * spread
        let curveWidth = 0.12 + 0.88 * spread
        // The neck and panel are unioned before material sampling. A small
        // overlap closes the contour; a separately tinted patch is not needed.
        // At full attachment the neck also consumes the original rounded
        // corner, otherwise its old contour survives as a notch at the join.
        let overlap = min(4 + 20 * spread, (vertical ? surface.width : surface.height) / 2)
        let joinDepth = min(depth, max(1, gap + overlap))
        func point(_ inward: CGFloat, _ coordinate: CGFloat) -> CGPoint {
            let p = min(along, max(0, coordinate)), d = min(depth, max(0, inward))
            switch edge { case .left: return .init(x: d, y: p); case .right: return .init(x: depth - d, y: p)
            case .top: return .init(x: p, y: d); case .bottom: return .init(x: p, y: depth - d) }
        }
        return .init(edgeStart: point(0, center - halfBase), edgeEnd: point(0, center + halfBase),
            joinStart: point(joinDepth, surfaceCenter - halfJoin), joinEnd: point(joinDepth, surfaceCenter + halfJoin),
            control1: point(0, center - halfBase * curveWidth),
            control2: point(joinDepth, surfaceCenter - halfJoin * curveWidth),
            control3: point(joinDepth, surfaceCenter + halfJoin * curveWidth),
            control4: point(0, center + halfBase * curveWidth))
    }
}
