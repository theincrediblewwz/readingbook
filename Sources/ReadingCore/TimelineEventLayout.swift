import Foundation

/// Read-only presentation of saved events. Positions are supplied by the chosen
/// time system; representative labels reuse recorded event titles.
public enum TimelineEventLayout {
    private static let maximumLabelWidth = 164.0

    public struct Record: Equatable, Sendable {
        public var id: String
        public var title: String
        public var value: Double?
        public var endValue: Double?
        public var parentID: String?
        public var phaseOrder: Int?
        public var sourceOrderRank: Int?
        public init(id: String, title: String, value: Double?, endValue: Double? = nil, parentID: String? = nil, phaseOrder: Int? = nil,
                    sourceOrderRank: Int? = nil) {
            self.id = id; self.title = title; self.value = value; self.endValue = endValue; self.parentID = parentID; self.phaseOrder = phaseOrder
            self.sourceOrderRank = sourceOrderRank
        }
        public var range: ClosedRange<Double>? {
            guard let value, value.isFinite else { return nil }
            let end = endValue.flatMap { $0.isFinite && $0 >= value ? $0 : nil } ?? value
            return value...end
        }
    }
    public struct Group: Equatable, Sendable, Identifiable {
        public var id: String
        public var records: [Record]
        public var representative: Record
        public var x: Double
        public var isSelected: Bool
        public var includesContinuingRange: Bool
    }
    public struct Label: Equatable, Sendable, Identifiable {
        public var id: String { group.id }
        public var group: Group
        public var x: Double
        public var width: Double
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String?
        public let records: [Record]

        public var range: ClosedRange<Double>? {
            let ranges = records.compactMap(\.range)
            guard let first = ranges.map(\.lowerBound).min(), let last = ranges.map(\.upperBound).max() else { return nil }
            return first...last
        }
    }

    /// A summary of the admitted axis. Saved headings have priority. Flat data
    /// is grouped by consecutive axis positions, keeping same-position events
    /// together. Opening a group has no effect on the underlying time filter.
    public static func overview(_ input: [Record], named: [TimelineProgressGroup] = []) -> [Section] {
        var seen = Set<String>()
        let records = input.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        func position(_ record: Record) -> Double {
            record.value.flatMap { $0.isFinite ? $0 : nil } ?? .infinity
        }
        let ordered = records.sorted { (position($0), $0.sourceOrderRank ?? Int.max, $0.id) < (position($1), $1.sourceOrderRank ?? Int.max, $1.id) }
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        var placed = Set<String>()
        var result = named.compactMap { group -> Section? in
            let members = group.eventIDs.enumerated().compactMap { index, id -> (Int, Record)? in
                guard let record = byID[id], placed.insert(id).inserted else { return nil }
                return (index, record)
            }.sorted { (position($0.1), $0.1.sourceOrderRank ?? Int.max, $0.0)
                < (position($1.1), $1.1.sourceOrderRank ?? Int.max, $1.0) }.map(\.1)
            guard !members.isEmpty else { return nil }
            return Section(id: "named." + group.id, title: group.title, records: members)
        }
        if result.isEmpty {
            let phases = sequence(records).filter { $0.parentID != nil && $0.phaseOrder != nil }
            let children = Dictionary(grouping: ordered.filter { $0.parentID != nil }, by: { $0.parentID ?? "" })
            result = phases.compactMap { phase in
                var next = [phase.id]
                var index = 0
                var ids = Set<String>()
                while index < next.count {
                    let id = next[index]
                    index += 1
                    guard placed.insert(id).inserted else { continue }
                    ids.insert(id)
                    next.append(contentsOf: (children[id] ?? []).map(\.id))
                }
                let members = ordered.filter { ids.contains($0.id) }
                guard !members.isEmpty else { return nil }
                return Section(id: "phase." + phase.id, title: phase.title, records: members)
            }
        }
        let other = ordered.filter { !placed.contains($0.id) }
        guard !other.isEmpty else { return result }
        if !result.isEmpty {
            return result + [Section(id: "other", title: "其他事件", records: other)]
        }
        let positions = Dictionary(grouping: other.filter { $0.value?.isFinite == true }, by: { $0.value! })
        let keys = positions.keys.sorted()
        if other.count <= 4 {
            result = keys.flatMap { positions[$0] ?? [] }.map { Section(id: "event." + $0.id, title: nil, records: [$0]) }
        } else if !keys.isEmpty {
            let count = min(keys.count, max(2, min(4, (other.count + 4) / 5)))
            result = (0..<count).map { index in
                let span = keys[(index * keys.count / count)..<((index + 1) * keys.count / count)]
                let members = span.flatMap { positions[$0] ?? [] }
                return Section(id: "range." + members[0].id, title: nil, records: members)
            }
        }
        let unplaced = other.filter { $0.value?.isFinite != true }
        if !unplaced.isEmpty { result.append(Section(id: "unplaced", title: "未标在轴上的事件", records: unplaced)) }
        return result
    }

    public static func sections(_ input: [Record], on axis: TemporalAxis, named: [TimelineProgressGroup] = []) -> [Section] {
        guard let calendar = axis.calendar else {
            let sections = overview(input, named: named)
            guard axis.narrativeDomain == "source-order" else { return sections }
            return sections.map { section in
                guard section.title == nil, section.records.count > 1 else { return section }
                return Section(id: section.id, title: section.records.first?.title, records: section.records)
            }
        }
        let calendarName = calendar == "gregorian" ? "公历" : calendar
        let ordered = input.enumerated().sorted {
            ($0.element.value ?? .infinity, $0.offset) < ($1.element.value ?? .infinity, $1.offset)
        }.map(\.element)
        var seen = Set<String>()
        var order: [String] = [], buckets: [String: [Record]] = [:], titles: [String: String] = [:]
        for record in ordered where seen.insert(record.id).inserted {
            let id: String, title: String
            if let date = record.value.flatMap(axis.date) {
                let month = axis.hasMonthFields ? date.month : nil
                id = "calendar." + String(date.year) + (month.map { "." + String($0) } ?? "")
                title = calendarName + "\(date.year)年" + (month.map { "\($0)月" } ?? "")
            } else {
                id = "calendar.unplaced"
                title = "此刻度未定位的事件"
            }
            if buckets[id] == nil { order.append(id); titles[id] = title }
            buckets[id, default: []].append(record)
        }
        return order.compactMap { id in buckets[id].map { Section(id: id, title: titles[id], records: $0) } }
    }

    public static func groups(_ records: [Record], viewport: ClosedRange<Double>, width: Double, selectedID: String?,
                              includeEdgeLabels: Bool = false, continuingRangeIDs: Set<String> = []) -> [Group] {
        guard width.isFinite, width > 0, viewport.lowerBound.isFinite, viewport.upperBound.isFinite else { return [] }
        let span = viewport.upperBound - viewport.lowerBound
        guard span.isFinite else { return [] }
        let margin = includeEdgeLabels ? min(width, maximumLabelWidth) : 0
        let insetInTime = span * (margin / width)
        let candidates = (viewport.lowerBound - insetInTime)...(viewport.upperBound + insetInTime)
        var seen = Set<String>()
        let admitted = records.compactMap { record -> (position: Double, record: Record)? in
            guard !record.id.isEmpty, let value = record.value, value.isFinite else { return nil }
            let continues = continuingRangeIDs.contains(record.id) && value < viewport.lowerBound
                && (record.range?.upperBound ?? value) >= viewport.lowerBound
            let position = continues ? viewport.lowerBound : value
            guard candidates.contains(position), seen.insert(record.id).inserted else { return nil }
            return (position, record)
        }
        let groups = Dictionary(grouping: admitted, by: \.position)
        return groups.keys.sorted().map { value in
            let members = groups[value]!.map(\.record).sorted { ($0.sourceOrderRank ?? Int.max, $0.title, $0.id) < ($1.sourceOrderRank ?? Int.max, $1.title, $1.id) }
            let selected = members.first { $0.id == selectedID }
            return Group(id: members.map(\.id).min()!, records: members, representative: selected ?? members[0],
                x: span > 0 ? (value - viewport.lowerBound) / span * width : width / 2, isSelected: selected != nil,
                includesContinuingRange: members.contains { $0.value != value })
        }
    }
    /// Selected labels have priority. Others are distributed into remaining
    /// space. All event dots and the full event list remain available.
    public static func labels(_ groups: [Group], width: Double, measuredWidths: [String: Double], gap: Double = 12,
                              projectedTrack: ClosedRange<Double>? = nil) -> [Label] {
        guard width.isFinite, width > 0 else { return [] }
        let limit = min(8, max(1, Int(width / 105)))
        // Keep an end label readable at the end of the full track. Its gutter
        // moves with the data when a smaller viewport scrolls across the track.
        let trackStart = min(0, projectedTrack?.lowerBound ?? 0)
        let trackEnd = max(width, projectedTrack?.upperBound ?? width)
        var remaining = groups.compactMap { group -> Label? in
            guard group.x.isFinite, projectedTrack != nil || (0...width).contains(group.x) else { return nil }
            let measured = measuredWidths[group.representative.id] ?? 140
            let labelWidth = min(width, max(52, min(maximumLabelWidth, measured.isFinite ? measured : 140)))
            let leading = group.includesContinuingRange ? 0 : trackStart
            let x = min(max(leading, group.x - labelWidth / 2), trackEnd - labelWidth)
            guard x < width, x + labelWidth > 0 else { return nil }
            return Label(group: group, x: x, width: labelWidth)
        }
        var result = [Label]()
        while !remaining.isEmpty && result.count < limit {
            let next: Int
            if let selected = remaining.firstIndex(where: { $0.group.isSelected }) { next = selected }
            else if result.isEmpty { next = 0 }
            else {
                next = remaining.indices.max { a, b in
                    let ax = remaining[a].group.x, bx = remaining[b].group.x
                    let da = result.map { abs($0.group.x - ax) }.min() ?? 0
                    let db = result.map { abs($0.group.x - bx) }.min() ?? 0
                    return da == db ? ax > bx : da < db
                }!
            }
            let label = remaining.remove(at: next)
            if result.allSatisfy({ label.x + label.width + gap <= $0.x || $0.x + $0.width + gap <= label.x }) {
                result.append(label)
            }
        }
        return result.sorted { $0.x < $1.x }
    }
    /// Prefer the outermost explicit phase layer. Without phase metadata, the
    /// arrow chain is simply the saved event order in this axis, not new facts.
    public static func sequence(_ records: [Record]) -> [Record] {
        var seen = Set<String>()
        let records = records.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var depths = [String: Int](), cyclic = Set<String>()
        func depth(_ record: Record) -> Int? {
            if let cached = depths[record.id] { return cached }
            if cyclic.contains(record.id) { return nil }
            var path = [String](), visited = Set<String>(), current = record.id
            var base = -1
            while let node = byID[current] {
                if let cached = depths[current] { base = cached; break }
                if cyclic.contains(current) || !visited.insert(current).inserted {
                    cyclic.formUnion(path); return nil
                }
                path.append(current)
                guard let parent = node.parentID, byID[parent] != nil else { break }
                current = parent
            }
            for id in path.reversed() { base += 1; depths[id] = base }
            return depths[record.id]
        }
        let explicit = records.filter { $0.parentID != nil && $0.phaseOrder != nil && depth($0) != nil }
        let candidates: [Record]
        if let shallowest = explicit.compactMap(depth).min() { candidates = explicit.filter { depth($0) == shallowest } }
        else { candidates = records.filter { $0.value?.isFinite == true && depth($0) != nil } }
        func chronological(_ lhs: Record, _ rhs: Record) -> Bool {
            let a = lhs.value.flatMap { $0.isFinite ? $0 : nil } ?? .infinity
            let b = rhs.value.flatMap { $0.isFinite ? $0 : nil } ?? .infinity
            return (a, lhs.sourceOrderRank ?? Int.max, lhs.id) < (b, rhs.sourceOrderRank ?? Int.max, rhs.id)
        }
        guard !explicit.isEmpty else { return candidates.sorted(by: chronological) }
        let families = Dictionary(grouping: candidates, by: { $0.parentID ?? "" })
        let parents = families.keys.sorted { a, b in
            let av = families[a]!.compactMap(\.value).filter(\.isFinite).min() ?? .infinity
            let bv = families[b]!.compactMap(\.value).filter(\.isFinite).min() ?? .infinity
            return av == bv ? a < b : av < bv
        }
        return parents.flatMap { parent in families[parent]!.sorted { lhs, rhs in
            let a = lhs.phaseOrder ?? .max, b = rhs.phaseOrder ?? .max
            return a == b ? chronological(lhs, rhs) : a < b
        } }
    }
}
