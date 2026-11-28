import Foundation

/// Presentation order only. Activation never moves, resizes or edits a panel.
/// The stack is scoped to one live workspace; no knowledge or text is stored.
public struct FloatingWindowOrder: Equatable, Sendable {
    public private(set) var ids: [String] = []
    public init() {}
    public mutating func reconcile(_ visibleIDs: [String]) {
        var seen = Set<String>()
        let admitted = visibleIDs.filter { !$0.isEmpty && $0.utf8.count <= 512 && seen.insert($0).inserted }.prefix(256)
        let keep = Set(admitted)
        ids.removeAll { !keep.contains($0) }
        let retained = Set(ids)
        ids.append(contentsOf: admitted.filter { !retained.contains($0) })
    }
    @discardableResult public mutating func activate(_ id: String) -> Bool {
        guard ids.last != id, let index = ids.firstIndex(of: id) else { return false }
        ids.remove(at: index); ids.append(id)
        return true
    }
    public func rank(_ id: String) -> Int { ids.firstIndex(of: id) ?? -1 }
    public func frontmost(at point: CGPoint, frames: [String: CGRect]) -> String? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        return ids.reversed().first { id in
            guard let frame = frames[id], !frame.isNull, !frame.isInfinite, frame.width > 0, frame.height > 0 else { return false }
            // Match the rounded panel, including exposed corner cut-outs.
            guard frame.contains(point) else { return false }
            let radius = min(24, min(frame.width, frame.height) / 2)
            let x = min(max(point.x, frame.minX + radius), frame.maxX - radius)
            let y = min(max(point.y, frame.minY + radius), frame.maxY - radius)
            return hypot(point.x - x, point.y - y) <= radius
        }
    }
}
