import SwiftUI

/// The viewport is a camera over existing world coordinates; moving it never
/// rewrites the user's graph. A very small minimum supports fitting old, widely
/// separated nodes without creating an enormous backing view.
struct GraphCamera: Equatable {
    static let minimumScale: CGFloat = 0.00001
    static let maximumScale: CGFloat = 4
    var center = CGPoint.zero
    var scale: CGFloat = 1

    func screen(_ point: CGPoint, in viewport: CGSize) -> CGPoint {
        CGPoint(x: (point.x - center.x) * scale + viewport.width / 2,
                y: (point.y - center.y) * scale + viewport.height / 2)
    }
    func world(_ point: CGPoint, in viewport: CGSize) -> CGPoint {
        CGPoint(x: (point.x - viewport.width / 2) / scale + center.x,
                y: (point.y - viewport.height / 2) / scale + center.y)
    }
    mutating func pan(by delta: CGSize) {
        guard delta.width.isFinite, delta.height.isFinite else { return }
        center.x -= delta.width / scale; center.y -= delta.height / scale
    }
    mutating func zoom(by factor: CGFloat, at anchor: CGPoint, in viewport: CGSize) {
        guard factor.isFinite, factor > 0 else { return }
        let fixed = world(anchor, in: viewport)
        scale = min(Self.maximumScale, max(Self.minimumScale, scale * factor))
        center = CGPoint(x: fixed.x - (anchor.x - viewport.width / 2) / scale,
                         y: fixed.y - (anchor.y - viewport.height / 2) / scale)
    }
    /// The visual focus belongs to the unobscured area, not the full window.
    /// A right-side browser therefore moves the camera's screen anchor left.
    static func usableRect(in viewport: CGSize, obscuredLeadingWidth: CGFloat = 0, obscuredTrailingWidth: CGFloat = 0) -> CGRect {
        let leading = min(max(0, obscuredLeadingWidth), max(0, viewport.width - 80))
        let trailing = min(max(0, obscuredTrailingWidth), max(0, viewport.width - leading - 80))
        return CGRect(x: leading, y: 0, width: max(0, viewport.width - leading - trailing), height: max(0, viewport.height))
    }
    mutating func focus(_ point: CGPoint, in viewport: CGSize, obscuredLeadingWidth: CGFloat = 0, obscuredTrailingWidth: CGFloat = 0) {
        let usable = Self.usableRect(in: viewport, obscuredLeadingWidth: obscuredLeadingWidth, obscuredTrailingWidth: obscuredTrailingWidth)
        center = CGPoint(x: point.x - (usable.midX - viewport.width / 2) / scale, y: point.y)
    }
    mutating func fit(_ bounds: CGRect, in viewport: CGSize, obscuredLeadingWidth: CGFloat = 0, obscuredTrailingWidth: CGFloat = 0) {
        guard viewport.width > 0, viewport.height > 0, !bounds.isNull else { return }
        let usable = Self.usableRect(in: viewport, obscuredLeadingWidth: obscuredLeadingWidth, obscuredTrailingWidth: obscuredTrailingWidth)
        let available = CGSize(width: max(80, usable.width - 80), height: max(80, usable.height - 120))
        let region = CGRect(x: usable.midX - available.width / 2, y: usable.midY - available.height / 2,
                            width: available.width, height: available.height)
        fit(bounds, in: viewport, within: region)
    }
    mutating func fit(_ bounds: CGRect, in viewport: CGSize, within region: CGRect) {
        guard viewport.width > 0, viewport.height > 0, !bounds.isNull, !region.isEmpty else { return }
        scale = min(1, max(Self.minimumScale, min(region.width / max(1, bounds.width), region.height / max(1, bounds.height))))
        center = CGPoint(x: bounds.midX - (region.midX - viewport.width / 2) / scale,
                         y: bounds.midY - (region.midY - viewport.height / 2) / scale)
    }
}
