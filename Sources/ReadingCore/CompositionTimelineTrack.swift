import Foundation

public enum TimelineTrackStyle: String, Codable, CaseIterable, Sendable { case bracket, band, milestones }
public enum TimelineTrackTint: String, Codable, CaseIterable, Sendable { case blue, teal, copper, purple, red }
public enum TimelineTrackRangeMode: String, Codable, Sendable { case records, envelope }

/// Display-only tracks reference scoped shared sources. They contain no dates,
/// copied biographies, scripts or additional source-reading permission.
public struct CompositionTimelineTrack: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var sourceID: String
    public var title: String?
    public var style: TimelineTrackStyle
    public var tint: TimelineTrackTint
    public var rangeMode: TimelineTrackRangeMode
    public init(id: String, sourceID: String, title: String? = nil, style: TimelineTrackStyle = .bracket, tint: TimelineTrackTint = .blue, rangeMode: TimelineTrackRangeMode = .records) {
        self.id = id; self.sourceID = sourceID; self.title = title; self.style = style; self.tint = tint; self.rangeMode = rangeMode
    }
    private enum CodingKeys: String, CodingKey, CaseIterable { case id, sourceID, title, style, tint, rangeMode }
    private struct Key: CodingKey {
        let stringValue: String; var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }; init?(intValue: Int) { return nil }
    }
    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: Key.self)
        guard Set(keys.allKeys.map(\.stringValue)).isSubset(of: Set(CodingKeys.allCases.map(\.rawValue))) else {
            throw ReadingError.invalid("时间轴展示轨道包含未知字段；只能引用共享资料，不接收日期副本或代码。")
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); sourceID = try c.decode(String.self, forKey: .sourceID)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        style = try c.decodeIfPresent(TimelineTrackStyle.self, forKey: .style) ?? .bracket
        tint = try c.decodeIfPresent(TimelineTrackTint.self, forKey: .tint) ?? .blue
        rangeMode = try c.decodeIfPresent(TimelineTrackRangeMode.self, forKey: .rangeMode) ?? .records
    }
}

/// Transient drawing values. A missing or incomparable end never becomes an
/// invented lifespan; the host only passes an existing comparable extent.
public struct TimelineRangeAnnotation: Identifiable, Hashable, Sendable {
    public var id: String
    public var objectID: String
    public var title: String
    public var range: ClosedRange<Double>
    public var style: TimelineTrackStyle
    public var tint: TimelineTrackTint
    public var trackTitle: String?
    public var sourceDestinations: [ReadingEvidenceDestination]
    /// An envelope represents every contributing object.
    public var envelopeObjectIDs: [String]?
    public init(id: String, objectID: String, title: String, range: ClosedRange<Double>, style: TimelineTrackStyle = .bracket,
                tint: TimelineTrackTint = .blue, trackTitle: String? = nil, sourceDestinations: [ReadingEvidenceDestination] = [],
                envelopeObjectIDs: [String]? = nil) {
        self.id = id; self.objectID = objectID; self.title = title; self.range = range; self.style = style; self.tint = tint
        self.trackTitle = trackTitle; self.sourceDestinations = sourceDestinations
        self.envelopeObjectIDs = envelopeObjectIDs
    }
}

public enum TimelineAnnotationLayout {
    public struct Placement: Hashable, Sendable {
        public var index: Int
        public var lane: Int
        public var x: Double
        public var endX: Double
        public var labelX: Double
        public var labelWidth: Double
        public var showsStart: Bool
        public var showsEnd: Bool
        /// The brace follows the true midpoint even when its count has to move into view.
        public var middleX: Double
        public var labelCenter: Double { labelX + labelWidth / 2 }
    }

    private struct Entry {
        let index: Int
        let start: Double
        let end: Double
        let labelX: Double
        let labelWidth: Double
        var middle: Double { start + (end - start) / 2 }
        var left: Double { min(start, labelX) }
        var right: Double { max(end, labelX + labelWidth) }
    }

    private static func entries(_ values: [TimelineRangeAnnotation], viewport: ClosedRange<Double>, width: Double,
                                bounds: ClosedRange<Double>?, countIndices: Set<Int> = []) -> [Entry] {
        let span = viewport.upperBound - viewport.lowerBound
        guard width.isFinite, width > 0, viewport.lowerBound.isFinite, span.isFinite else { return [] }
        func x(_ value: Double) -> Double {
            span > 0 ? (value - viewport.lowerBound) / span * width : width / 2 + (value - viewport.lowerBound) * width
        }
        let trackStart = bounds.map { min(0, x($0.lowerBound)) } ?? -.infinity
        let trackEnd = bounds.map { max(width, x($0.upperBound)) } ?? .infinity
        return values.indices.prefix(1600).compactMap { index in
            let item = values[index]
            let start = x(item.range.lowerBound), end = x(item.range.upperBound)
            let middle = start + (end - start) / 2
            guard middle.isFinite else { return nil }
            let count = countIndices.contains(index)
            let labelWidth = min(width, count ? 156 : max(88, min(240, Double(item.title.count) * 12 + 20)))
            let leading = count ? 0 : trackStart, trailing = count ? width : trackEnd
            let labelX = min(trailing - labelWidth, max(leading, middle - labelWidth / 2))
            let entry = Entry(index: index, start: start, end: end, labelX: labelX, labelWidth: labelWidth)
            if count { return end >= 0 && start <= width ? entry : nil }
            return entry.right >= 0 && entry.left <= width ? entry : nil
        }.sorted { ($0.left, values[$0.index].id) < ($1.left, values[$1.index].id) }
    }
    /// Interval packing reserves space for both the actual range and its label.
    /// Bounded work, stable lanes and no offscreen labels clamped onto an edge.
    public static func placements(_ values: [TimelineRangeAnnotation], viewport: ClosedRange<Double>, width: Double, lanes: Int = 12) -> [Placement] {
        pack(entries(values, viewport: viewport, width: width, bounds: nil), width: width, lanes: lanes)
    }

    public static func placements(_ groups: [Group], viewport: ClosedRange<Double>, width: Double,
                                  bounds: ClosedRange<Double>) -> [Placement] {
        let counts = Set(groups.indices.filter { groups[$0].members.count > 1 })
        return pack(entries(groups.map(\.annotation), viewport: viewport, width: width, bounds: bounds, countIndices: counts),
                    width: width, lanes: 12)
    }

    private static func pack(_ entries: [Entry], width: Double, lanes: Int) -> [Placement] {
        var ends = [Double](repeating: -.infinity, count: max(1, min(24, lanes)))
        return entries.compactMap { entry in
            guard let lane = ends.firstIndex(where: { $0 + 12 <= entry.left }) else { return nil }
            ends[lane] = entry.right
            return Placement(index: entry.index, lane: lane, x: min(width, max(0, entry.start)), endX: min(width, max(0, entry.end)),
                labelX: entry.labelX, labelWidth: entry.labelWidth, showsStart: (0...width).contains(entry.start),
                showsEnd: (0...width).contains(entry.end), middleX: entry.middle)
        }
    }

    public struct Group: Identifiable, Hashable, Sendable {
        public var id: String
        public var members: [Int]
        public var annotation: TimelineRangeAnnotation
    }
    /// Preserve sparse labels. Only a connected region requiring more than two
    /// label lanes becomes a counted interval; every input remains reachable.
    public static func groups(_ values: [TimelineRangeAnnotation], viewport: ClosedRange<Double>, width: Double,
                              bounds: ClosedRange<Double>? = nil) -> [Group] {
        var components = [[Entry]](), current = [Entry](), end = -Double.infinity
        for entry in entries(values, viewport: viewport, width: width, bounds: bounds) {
            if entry.left > end + 12, !current.isEmpty { components.append(current); current = []; end = -.infinity }
            current.append(entry); end = max(end, entry.right)
        }
        if !current.isEmpty { components.append(current) }
        return components.flatMap { component -> [Group] in
            var lanes = [-Double.infinity, -Double.infinity], dense = false
            for entry in component {
                if let lane = lanes.firstIndex(where: { $0 + 12 <= entry.left }) { lanes[lane] = entry.right }
                else { dense = true; break }
            }
            guard dense else {
                return component.map { .init(id: values[$0.index].id, members: [$0.index], annotation: values[$0.index]) }
            }
            let members = component.map(\.index).sorted(), first = values[members[0]]
            let lower = members.map { values[$0].range.lowerBound }.min()!, upper = members.map { values[$0].range.upperBound }.max()!
            let id = "group." + members.map { values[$0].id }.sorted().joined(separator: "|")
            return [.init(id: id, members: members, annotation: .init(id: id, objectID: first.objectID,
                title: "\(members.count) 项", range: lower...upper, style: .bracket, tint: first.tint))]
        }
    }
}
