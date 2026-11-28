import Foundation

/// A reversible display trajectory: touch, flatten along the whole side, then
/// shorten the edge strip. It never changes the owner's saved window frame.
public enum FloatingEdgeDockMotion {
    public static func gap(_ frame: CGRect, edge: FloatingWindowEdge, viewport: CGSize) -> CGFloat {
        switch edge { case .left: return frame.minX; case .right: return viewport.width - frame.maxX
        case .top: return frame.minY; case .bottom: return viewport.height - frame.maxY }
    }
    public static func frame(source: CGRect, target: CGRect, edge: FloatingWindowEdge,
                             viewport: CGSize, progress: Double) -> CGRect {
        guard [source.minX, source.minY, source.width, source.height, target.minX, target.minY,
               target.width, target.height, viewport.width, viewport.height, progress].allSatisfy(\.isFinite),
              source.width > 0, source.height > 0, target.width > 0, target.height > 0,
              viewport.width > 0, viewport.height > 0 else { return .zero }
        let t = min(1, max(0, progress))
        var contact = source
        switch edge {
        case .left: contact.origin.x = 0
        case .right: contact.origin.x = viewport.width - source.width
        case .top: contact.origin.y = 0
        case .bottom: contact.origin.y = viewport.height - source.height
        }
        var fullSide = contact
        switch edge {
        case .left: fullSide.size.width = target.width
        case .right: fullSide.origin.x = viewport.width - target.width; fullSide.size.width = target.width
        case .top: fullSide.size.height = target.height
        case .bottom: fullSide.origin.y = viewport.height - target.height; fullSide.size.height = target.height
        }
        func lerp(_ a: CGRect, _ b: CGRect, _ fraction: Double) -> CGRect {
            let x = CGFloat(min(1, max(0, fraction))), p = x*x*(3-2*x)
            return CGRect(x: a.minX + (b.minX-a.minX)*p, y: a.minY + (b.minY-a.minY)*p,
                          width: a.width + (b.width-a.width)*p, height: a.height + (b.height-a.height)*p)
        }
        if t < 0.18 { return lerp(source, contact, t/0.18) }
        if t < 0.66 { return lerp(contact, fullSide, (t-0.18)/0.48) }
        return lerp(fullSide, target, (t-0.66)/0.34)
    }
}
