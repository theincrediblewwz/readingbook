import Foundation

/// Ephemeral labels over an already scoped axis, never another event store.
public enum TimelineHierarchy {
    public struct Entry: Sendable {
        public var id: String
        public var title: String
        public var parentID: String?
        public var start: Double?
        public var end: Double?
        public init(id: String, title: String, parentID: String? = nil, start: Double?, end: Double? = nil) {
            self.id = id; self.title = title; self.parentID = parentID; self.start = start; self.end = end
        }
    }
    public struct Band: Identifiable, Hashable, Sendable {
        public var id: String
        public var title: String
        public var range: ClosedRange<Double>
        public var depth: Int
        public var childCount: Int
        public var usesChildrenOnly: Bool
    }
    public struct Placement: Hashable, Sendable {
        public var index: Int
        public var lane: Int
        public var x: Double
        public var width: Double
        public var labelX: Double
        public var labelWidth: Double
    }

    public static func bands(_ entries: [Entry]) -> [Band] {
        let rows = Dictionary(entries.prefix(4096).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func depth(_ id: String) -> Int? {
            var current = id, seen = Set<String>(), count = 0
            while let row = rows[current] {
                guard seen.insert(current).inserted, count < 48 else { return nil }
                guard let parent = row.parentID, rows[parent] != nil else { return count }
                current = parent; count += 1
            }
            return count
        }
        func range(_ entry: Entry) -> ClosedRange<Double>? {
            guard let from = entry.start, from.isFinite else { return nil }
            let to = entry.end ?? from
            return to.isFinite && to >= from ? from...to : nil
        }
        var children: [String: [Entry]] = [:]
        for entry in rows.values {
            guard let parent = entry.parentID, rows[parent] != nil, depth(entry.id) != nil else { continue }
            children[parent, default: []].append(entry)
        }
        return children.compactMap { id, values -> Band? in
            guard let parent = rows[id], let level = depth(id) else { return nil }
            let own = range(parent), spans = values.compactMap(range)
            guard let span = own ?? spans.map(\.lowerBound).min().flatMap({ lo in spans.map(\.upperBound).max().map { lo...$0 } }) else { return nil }
            return Band(id: id, title: parent.title, range: span, depth: level,
                childCount: Set(values.map(\.id)).count, usesChildrenOnly: own == nil)
        }.sorted { ($0.depth, $0.range.lowerBound, $0.id) < ($1.depth, $1.range.lowerBound, $1.id) }
    }

    /// Clip actual spans, then pack labels into lanes without turning offscreen
    /// groups into labels piled on an edge. Omitted groups remain in the list.
    public static func placements(_ bands: [Band], viewport: ClosedRange<Double>, width: Double, lanes: Int = 2) -> [Placement] {
        guard width.isFinite, width > 0, viewport.lowerBound.isFinite, viewport.upperBound.isFinite else { return [] }
        let span = max(1, viewport.upperBound - viewport.lowerBound), count = max(1, min(4, lanes))
        var occupied = [[ClosedRange<Double>]](repeating: [], count: count), result: [Placement] = []
        for (index, band) in bands.enumerated() where band.range.overlaps(viewport) {
            let x = max(0, (band.range.lowerBound - viewport.lowerBound) / span * width)
            let end = min(width, (band.range.upperBound - viewport.lowerBound) / span * width)
            let labelWidth = min(width, max(100, min(220, end - x)))
            let labelX = min(width - labelWidth, max(0, (x + end - labelWidth) / 2))
            let interval = max(0, min(x, labelX) - 6)...min(width, max(end, labelX + labelWidth) + 6)
            guard let lane = (0..<count).first(where: { occupied[$0].allSatisfy { !$0.overlaps(interval) } }) else { continue }
            occupied[lane].append(interval)
            result.append(.init(index: index, lane: lane, x: x, width: max(1, end - x), labelX: labelX, labelWidth: labelWidth))
        }
        return result
    }
}
