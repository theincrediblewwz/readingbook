import Foundation

/// Read-only coordinates of a record's admitted source, independent of its
/// calendar date. These are not historical dates or a new persisted timeline.
enum TemporalSourceOrder {
    static func orders(in project: BookProject, boundary: KnowledgeReadBoundary) -> [String: Int] {
        Dictionary(project.units.filter { boundary.allowedUnitIDs?.contains($0.id) ?? true }
            .map { ($0.id, $0.order) }, uniquingKeysWith: { first, _ in first })
    }
    static func extent(_ original: TemporalExtent?, evidence: [Evidence], orders: [String: Int]) -> TemporalExtent? {
        let positions = evidence.compactMap { orders[$0.unitID] }
        guard positions.count == evidence.count, let first = positions.min(), let last = positions.max() else { return nil }
        if let original, original.precision == .narrative, original.narrativeDomain == "source-order",
           original.narrativeStart != nil { return original }
        return sourceExtent(from: first, to: last)
    }

    /// An event with its own cited passages belongs on those pages. Calendar
    /// anchors can establish a date years or chapters away; they remain date
    /// evidence but do not extend the original-text range of the event.
    static func eventExtent(_ metadata: EventTemporalMetadata?, evidence: [Evidence],
                            anchors: [String: SourceAnchor], orders: [String: Int]) -> TemporalExtent? {
        let explicitUnits = evidence.map(\.unitID)
        let metadataUnits = (metadata?.sourceAnchorIDs ?? []).compactMap { anchors[$0]?.unitID }
        guard metadataUnits.count == (metadata?.sourceAnchorIDs.count ?? 0) else { return nil }
        let unitIDs = metadata?.calendarOrRecordedExtent?.hasCalendarDate == true && !explicitUnits.isEmpty
            ? explicitUnits : explicitUnits + metadataUnits
        let positions = unitIDs.compactMap { orders[$0] }
        guard positions.count == unitIDs.count, var first = positions.min(), var last = positions.max() else { return nil }
        if let recorded = metadata?.extent, recorded.precision == .narrative, recorded.narrativeDomain == "source-order" {
            // Never normalize a malformed saved range, or clip a wider one to
            // the current permission boundary to make presentation succeed.
            guard (try? TemporalKnowledgeRuntime.validateExtent(recorded)) != nil, let start = recorded.narrativeStart else { return nil }
            first = min(first, start); last = max(last, recorded.narrativeEnd ?? start)
            var coverage = recorded
            coverage.narrativeStart = first
            coverage.kind = recorded.kind == .uncertainRange ? .uncertainRange : (first == last ? .point : .interval)
            coverage.narrativeEnd = first == last && coverage.kind == .point ? nil : last
            // Wider proof must not turn an uncertain or inferred saved
            // assertion into an exact, explicitly established event.
            return coverage
        }
        return sourceExtent(from: first, to: last)
    }

    private static func sourceExtent(from first: Int, to last: Int) -> TemporalExtent {
        return TemporalExtent(sourceText: "", precision: .narrative, uncertainty: .exact,
            kind: first == last ? .point : .interval, narrativeStart: first, narrativeEnd: first == last ? nil : last,
            assertion: .explicit, explanation: "按原文出处位置排列，不代表史事日期或实际经过的时间。", narrativeDomain: "source-order")
    }
    static func isSource(_ point: TemporalQueryPoint?) -> Bool {
        if case .ordered(_, "source-order") = point { return true }; return false
    }
    static func isSource(_ window: TemporalQueryWindow) -> Bool {
        if case .ordered(_, _, "source-order") = window { return true }; return false
    }
}
