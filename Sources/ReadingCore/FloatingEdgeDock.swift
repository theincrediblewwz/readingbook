import Foundation

public enum FloatingWindowEdge: String, CaseIterable, Codable, Sendable {
    case left, right, top, bottom
    public var isVertical: Bool { self == .left || self == .right }
}

/// Only a display preference. The full window, its draft and source facts stay owned by their original view.
public struct FloatingEdgeAttachment: Equatable, Sendable {
    public var edge: FloatingWindowEdge
    public var fraction: Double
    public init(edge: FloatingWindowEdge, fraction: Double) { self.edge = edge; self.fraction = fraction }
    public var isValid: Bool { fraction.isFinite && (0...1).contains(fraction) }
}

public enum FloatingEdgeDock {
    public struct Contact: Equatable, Sendable {
        public let attachment: FloatingEdgeAttachment
        public let strength: Double
    }
    private static func valid(_ frame: CGRect, _ viewport: CGSize) -> Bool {
        [frame.minX, frame.minY, frame.width, frame.height, viewport.width, viewport.height].allSatisfy(\.isFinite)
            && frame.width > 0 && frame.height > 0 && viewport.width > 0 && viewport.height > 0
    }
    private static func distance(_ edge: FloatingWindowEdge, frame: CGRect, viewport: CGSize) -> CGFloat {
        switch edge {
        case .left: return frame.minX
        case .right: return viewport.width - frame.maxX
        case .top: return frame.minY
        case .bottom: return viewport.height - frame.maxY
        }
    }
    public static func nearest(frame: CGRect, viewport: CGSize, preferred: FloatingWindowEdge? = nil) -> FloatingEdgeAttachment? {
        guard valid(frame, viewport) else { return nil }
        let edges = preferred.map { preferred in [preferred] + FloatingWindowEdge.allCases.filter { $0 != preferred } } ?? FloatingWindowEdge.allCases
        // Fixed tie order makes a stationary window deterministic.
        let edge = edges.min { distance($0, frame: frame, viewport: viewport) < distance($1, frame: frame, viewport: viewport) } ?? .right
        let along = edge.isVertical ? frame.midY / viewport.height : frame.midX / viewport.width
        return .init(edge: edge, fraction: Double(min(1, max(0, along))))
    }
    public static func contact(frame: CGRect, viewport: CGSize, previous: FloatingWindowEdge? = nil) -> Contact? {
        guard valid(frame, viewport) else { return nil }
        let nearest = self.nearest(frame: frame, viewport: viewport)!
        let edge: FloatingWindowEdge
        if let previous, distance(previous, frame: frame, viewport: viewport) <= 40 { edge = previous }
        else { edge = nearest.edge }
        let gap = distance(edge, frame: frame, viewport: viewport)
        guard gap <= (previous == edge ? 40 : 28) else { return nil }
        let along = edge.isVertical ? frame.midY / viewport.height : frame.midX / viewport.width
        return Contact(attachment: .init(edge: edge, fraction: Double(min(1, max(0, along)))),
                       strength: Double(min(1, max(0, 1 - gap / 40))))
    }
    /// Pack handles without changing a window's saved origin or attachment preference.
    public static func frames(_ attachments: [String: FloatingEdgeAttachment], viewport: CGSize, avoiding obstacles: [CGRect] = []) -> [String: CGRect] {
        guard viewport.width.isFinite, viewport.height.isFinite, viewport.width > 0, viewport.height > 0 else { return [:] }
        var result: [String: CGRect] = [:]
        for edge in FloatingWindowEdge.allCases {
            let values = attachments.filter { $0.value.edge == edge && $0.value.isValid }
                .sorted { $0.value.fraction == $1.value.fraction ? $0.key < $1.key : $0.value.fraction < $1.value.fraction }
            guard !values.isEmpty else { continue }
            let span = edge.isVertical ? viewport.height : viewport.width
            var start = min(span * 0.4, edge.isVertical ? 96 : 32)
            var end = max(start, span - min(span * 0.1, edge.isVertical ? 32 : 108))
            // Exclude navigation using the entire transparent click target,
            // not merely the visible eight-point glass strip. These rectangles
            // are fixed workspace chrome, never neighbouring floating cards.
            let band: CGRect
            switch edge {
            case .left: band = CGRect(x: -6, y: 0, width: 28, height: viewport.height)
            case .right: band = CGRect(x: viewport.width - 22, y: 0, width: 28, height: viewport.height)
            case .top: band = CGRect(x: 0, y: -6, width: viewport.width, height: 28)
            case .bottom: band = CGRect(x: 0, y: viewport.height - 22, width: viewport.width, height: 28)
            }
            var clear = [start...end]
            for obstacle in obstacles where !obstacle.isEmpty && [obstacle.minX, obstacle.minY, obstacle.width, obstacle.height].allSatisfy(\.isFinite) && band.intersects(obstacle) {
                let low = (edge.isVertical ? obstacle.minY : obstacle.minX) - 10
                let high = (edge.isVertical ? obstacle.maxY : obstacle.maxX) + 10
                clear = clear.flatMap { range -> [ClosedRange<CGFloat>] in
                    guard low < range.upperBound && high > range.lowerBound else { return [range] }
                    var parts: [ClosedRange<CGFloat>] = []
                    if low > range.lowerBound { parts.append(range.lowerBound...min(low, range.upperBound)) }
                    if high < range.upperBound { parts.append(max(high, range.lowerBound)...range.upperBound) }
                    return parts
                }
            }
            if let interval = clear.max(by: { $0.upperBound - $0.lowerBound < $1.upperBound - $1.lowerBound }) {
                start = interval.lowerBound; end = interval.upperBound
            }
            let available = max(0, end - start), count = CGFloat(values.count)
            let gap = min(12, available / (count * 6))
            let length = min(edge.isVertical ? 112 : 132, max(0, (available - gap * max(0, count - 1)) / count))
            var origins: [CGFloat] = []
            for (index, value) in values.enumerated() {
                let desired = CGFloat(value.value.fraction) * span - length / 2
                let minimum = index == 0 ? start : origins[index - 1] + length + gap
                origins.append(max(minimum, min(end - length, desired)))
            }
            for index in origins.indices.reversed() {
                let maximum = index == origins.count - 1 ? end - length : origins[index + 1] - length - gap
                origins[index] = min(origins[index], maximum)
            }
            for (index, value) in values.enumerated() {
                let origin = max(0, origins[index])
                let frame: CGRect
                switch edge {
                case .left: frame = CGRect(x: 0, y: origin, width: min(8, viewport.width), height: length)
                case .right: frame = CGRect(x: max(0, viewport.width - 8), y: origin, width: min(8, viewport.width), height: length)
                case .top: frame = CGRect(x: origin, y: 0, width: length, height: min(8, viewport.height))
                case .bottom: frame = CGRect(x: origin, y: max(0, viewport.height - 8), width: length, height: min(8, viewport.height))
                }
                result[value.key] = frame
            }
        }
        return result
    }
}

public enum FloatingEdgeDockMemory {
    public static func key(_ windowID: String) -> String? {
        guard !windowID.isEmpty, windowID.utf8.count <= 512,
              let hash = try? BookImporter.sha256(Data(windowID.utf8)) else { return nil }
        return "floating-edge." + hash
    }
    public static func attachment(_ windowID: String, in memory: BookWorkspaceMemory) -> FloatingEdgeAttachment? {
        guard let key = key(windowID), let panel = memory.panels[key], panel.collapsed,
              let edge = panel.dock.flatMap(FloatingWindowEdge.init(rawValue:)), let point = panel.origin,
              point.isValid else { return nil }
        let value = FloatingEdgeAttachment(edge: edge, fraction: point.x)
        return value.isValid ? value : nil
    }
    public static func save(_ attachment: FloatingEdgeAttachment?, windowID: String, in memory: inout BookWorkspaceMemory) {
        guard let key = key(windowID) else { return }
        guard let attachment, attachment.isValid else { memory.panels.removeValue(forKey: key); return }
        memory.panels[key] = WorkspacePanelMemory(origin: .init(x: attachment.fraction, y: 0), collapsed: true, dock: attachment.edge.rawValue)
    }
}
