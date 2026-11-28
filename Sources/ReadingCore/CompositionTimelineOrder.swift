/// One reading order for native timeline lists and the contents the model reads.
/// Source offsets break ties on the original-text axis without changing its
/// page coordinates or making claims about calendar dates.
public enum CompositionTimelineOrder {
    public static func value(_ item: CompositionItem, on axis: TemporalAxis, end: Bool = false) -> Double? {
        axis.value(axis.narrativeDomain == "source-order" ? item.sourceExtent ?? item.extent : item.extent, end: end)
    }

    public static func sections(_ ordered: [CompositionItem], on axis: TemporalAxis, groups: [TimelineProgressGroup]) -> [TimelineEventLayout.Section] {
        let originalText = axis.narrativeDomain == "source-order"
        return TimelineEventLayout.sections(ordered.enumerated().map { index, item in
            .init(id: item.objectID ?? item.id, title: item.title, value: value(item, on: axis),
                  endValue: axis.narrativeDomain == "source-order" || axis.calendar != nil ? value(item, on: axis, end: true) : nil,
                  parentID: item.references["parentEvent"]?.first,
                  phaseOrder: Int(item.fields["phaseOrder"] ?? ""), sourceOrderRank: originalText ? index : nil)
        }, on: axis, named: groups)
    }

    public static func ordered(_ items: [CompositionItem], on axis: TemporalAxis, groups: [TimelineProgressGroup]) -> [CompositionItem] {
        let originalText = axis.narrativeDomain == "source-order"
        let savedOrder = originalText ? Dictionary(groups.flatMap(\.eventIDs).enumerated().map { ($0.element, $0.offset) },
                                                   uniquingKeysWith: { first, _ in first }) : [:]
        let rows = items.enumerated().map { index, item in
            (item: item, value: value(item, on: axis) ?? .infinity,
             fallback: savedOrder[item.objectID ?? item.id] ?? Int.max, index: index)
        }.sorted { ($0.value, $0.fallback, $0.index) < ($1.value, $1.fallback, $1.index) }
        var ordered = rows.map(\.item)
        guard originalText else { return ordered }

        // An old record with only a page-wide quote keeps its saved slot.
        // Sort the proven positions within their own slots, so an ambiguous
        // record can neither push them out of order nor gain a made-up offset.
        let located = rows.indices.compactMap { index -> (index: Int, unit: Int, offset: Int)? in
            guard let source = rows[index].item.eventSourcePosition,
                  rows[index].value == Double(source.unitOrder) else { return nil }
            return (index, source.unitOrder, source.offsetUTF16)
        }
        for page in Dictionary(grouping: located, by: \.unit).values {
            let sorted = page.sorted { ($0.offset, $0.index) < ($1.offset, $1.index) }
            for (destination, source) in zip(page, sorted) { ordered[destination.index] = rows[source.index].item }
        }
        return ordered
    }
}
