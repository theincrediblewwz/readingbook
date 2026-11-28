import Foundation
import os

/// Stable date-order coordinates in the named source calendar. Day positions
/// are ordinal keys, not Gregorian conversions or a claim of elapsed days.
public struct TemporalAxis: Hashable, Sendable {
    public let id: String
    public init(_ id: String) {
        if let prefix = ["calendar-day:", "calendar-month:", "calendar:"].first(where: { id.hasPrefix($0) }) {
            self.id = prefix + Self.calendarName(String(id.dropFirst(prefix.count)))
        } else {
            self.id = id
        }
    }

    private static let calendarNames = OSAllocatedUnfairLock(initialState: [String: String]())
    private static let twelveMonthCalendars: Set<String> = ["gregorian", "proleptic-gregorian", "公历"]

    /// Treat simple and traditional spellings of short Han-era names as one
    /// axis while displaying each date and quote in its saved spelling.
    private static func calendarName(_ label: String) -> String {
        let scalars = label.unicodeScalars
        guard (2...4).contains(scalars.count), scalars.allSatisfy({ (0x3400...0x9FFF).contains($0.value) }) else { return label }
        if let name = calendarNames.withLock({ $0[label] }) { return name }
        let simplified = label.applyingTransform(StringTransform(rawValue: "Traditional-Simplified"), reverse: false) ?? label
        // The identifier also encodes a coordinate scale. An older spelling
        // must keep its scale so saved window endpoints remain valid.
        let name = twelveMonthCalendars.contains(simplified) == twelveMonthCalendars.contains(label) ? simplified : label
        calendarNames.withLock { if $0.count < 512 { $0[label] = name } }
        return name
    }

    public static func sameCalendar(_ first: String?, _ second: String?) -> Bool {
        guard let first, let second, !first.isEmpty else { return false }
        return first == second || calendarName(first) == calendarName(second)
    }
    public func usesCalendar(_ label: String?) -> Bool { Self.sameCalendar(calendar, label) }
    public var calendar: String? {
        if id.hasPrefix("calendar-day:") { return String(id.dropFirst(13)) }
        if isMonthOrder { return String(id.dropFirst("calendar-month:".count)) }
        if id.hasPrefix("calendar:") { return String(id.dropFirst(9)) }
        return nil
    }
    public var isDateOrder: Bool { id.hasPrefix("calendar-day:") }
    public var isMonthOrder: Bool { id.hasPrefix("calendar-month:") }
    public var hasMonthFields: Bool { isMonthOrder || isDateOrder }
    private var monthStride: Double {
        Self.twelveMonthCalendars.contains(calendar ?? "") ? 12 : 64
    }
    public func monthSpacing(for extents: [TemporalExtent], including coordinates: [Double] = []) -> TimelineMonthSpacing? {
        guard isMonthOrder, monthStride > 12 else { return nil }
        let observed = extents.lazy.flatMap { extent in
            if extent.isCrossEraRange { return [boundary(for: extent)?.month].compactMap { $0 } }
            return usesCalendar(extent.calendar) ? [extent.start?.month, extent.end?.month].compactMap { $0 } : []
        }
        let active = coordinates.compactMap { date($0)?.month }.max() ?? 12
        let months = max(12, active, observed.max() ?? 12)
        guard Double(months) < monthStride else { return nil }
        return TimelineMonthSpacing(storageStride: monthStride, months: Double(months))
    }
    public var narrativeDomain: String? {
        guard id.hasPrefix("narrative-domain:") else { return nil }
        let value = String(id.dropFirst(17))
        return !value.isEmpty && value.count <= 80 && !value.contains("\0") ? value : nil
    }
    public var isNarrative: Bool { id == "narrative" || narrativeDomain != nil }
    public var title: String {
        if let domain = narrativeDomain { return domain == "source-order" ? "原文顺序" : domain + " · 叙事顺序" }
        if id == "narrative" { return "叙事顺序" }
        let name = calendar == "gregorian" ? "公历" : calendar ?? id
        return name + (isDateOrder ? " · 年月日" : isMonthOrder ? " · 年月" : " · 年份")
    }
    public static func available(_ extents: [TemporalExtent]) -> [String] {
        var ids = Set<String>()
        func add(_ calendar: String, dates: [TemporalDate]) {
            guard !calendar.isEmpty, !dates.isEmpty else { return }
            let calendar = calendarName(calendar)
            ids.insert("calendar:" + calendar)
            if dates.contains(where: { $0.month != nil }) { ids.insert("calendar-month:" + calendar) }
            if dates.contains(where: { $0.day != nil }) { ids.insert("calendar-day:" + calendar) }
        }
        for extent in extents {
            if extent.narrativeStart != nil { ids.insert(extent.narrativeDomain.map { "narrative-domain:" + $0 } ?? "narrative") }
            if let calendar = extent.calendar {
                if let ending = extent.endCalendar {
                    add(calendar, dates: [extent.start].compactMap { $0 })
                    add(ending, dates: [extent.end].compactMap { $0 })
                } else {
                    add(calendar, dates: [extent.start, extent.end].compactMap { $0 })
                }
            }
        }
        return ids.sorted()
    }
    /// Prefer the scale covering the most records; retain calendar preference
    /// on ties. A record's alternative source position counts only once.
    public static func preferred(for records: [[TemporalExtent]]) -> String? {
        let axes = available(records.flatMap { $0 })
        let ranked = axes.enumerated().map { entry in
            (id: entry.element, index: entry.offset, count: records.filter { row in row.contains { TemporalAxis(entry.element).value($0) != nil } }.count)
        }
        return ranked.max { lhs, rhs in lhs.count == rhs.count ? lhs.index > rhs.index : lhs.count < rhs.count }?.id
    }
    public func value(_ extent: TemporalExtent?, end: Bool = false) -> Double? {
        guard let extent else { return nil }
        if isNarrative {
            guard extent.narrativeDomain == narrativeDomain else { return nil }
            return (end ? extent.narrativeEnd ?? extent.narrativeStart : extent.narrativeStart).map(Double.init)
        }
        guard !extent.isCrossEraRange, usesCalendar(extent.calendar),
              let date = end ? extent.end ?? extent.start : extent.start ?? extent.end else { return nil }
        return coordinate(for: date)
    }
    private func boundary(for extent: TemporalExtent) -> TemporalDate? {
        guard let ending = extent.endCalendar else { return nil }
        if usesCalendar(extent.calendar) { return extent.start }
        if usesCalendar(ending) { return extent.end }
        return nil
    }
    /// A bound can frame its own calendar axis without locating the event there.
    public func boundaryCoordinate(for extent: TemporalExtent) -> Double? {
        boundary(for: extent).flatMap { coordinate(for: $0) }
    }
    public func coordinate(for date: TemporalDate) -> Double? {
        guard calendar?.isEmpty == false else { return nil }
        if !hasMonthFields { return Double(date.year) }
        guard let month = date.month else { return nil }
        if isMonthOrder {
            guard (1...Int(monthStride)).contains(month) else { return nil }
            return Double(date.year) * monthStride + Double(month - 1)
        }
        guard let day = date.day else { return nil }
        return Double(date.year) * 8192 + Double(month - 1) * 128 + Double(day - 1)
    }
    public func date(_ value: Double) -> TemporalDate? {
        guard calendar?.isEmpty == false, value.isFinite else { return nil }
        if isMonthOrder {
            guard abs(value) <= 1_000_000_000_000 * monthStride + monthStride - 1 else { return nil }
            let year = floor(value / monthStride)
            guard abs(year) <= 1_000_000_000_000 else { return nil }
            return .init(year: Int(year), month: Int(value - year * monthStride) + 1)
        }
        if !isDateOrder {
            guard abs(value) <= 1_000_000_000_000 else { return nil }
            return .init(year: Int(value))
        }
        guard value >= -8_192_000_000_000_000, value <= 8_192_000_000_008_191 else { return nil }
        let year = floor(value / 8192), remainder = Int(value - year * 8192)
        let date = TemporalDate(year: Int(year), month: remainder / 128 + 1, day: remainder % 128 + 1)
        let extent = TemporalExtent(sourceText: "时间轴", calendar: calendar, start: date, precision: .day, uncertainty: .exact)
        guard (try? TemporalKnowledgeRuntime.validateExtent(extent)) != nil else { return nil }; return date
    }
    public func point(_ value: Double) -> TemporalQueryPoint? {
        if let domain = narrativeDomain { return value.isFinite && (0...1_000_000_000).contains(value) ? .ordered(Int(value), domain: domain) : nil }
        if id == "narrative" { return value.isFinite && (0...1_000_000_000).contains(value) ? .narrative(Int(value)) : nil }
        guard let calendar, let date = date(value) else { return nil }; return .date(date, calendar: calendar)
    }
    public func window(from: Double, to: Double) -> TemporalQueryWindow? {
        guard from.isFinite, to.isFinite, from <= to else { return nil }
        if let domain = narrativeDomain, from >= 0, to <= 1_000_000_000 { return .ordered(from: Int(from), to: Int(to), domain: domain) }
        if id == "narrative", from >= 0, to <= 1_000_000_000 { return .narrative(from: Int(from), to: Int(to)) }
        guard let calendar, let start = date(from), let end = date(to) else { return nil }
        return .date(from: start, to: end, calendar: calendar)
    }
    /// UI drags choose existing source milestones, avoiding invented dates in
    /// gaps between months or in an unfamiliar calendar. Typed dates stay exact.
    public func snapped(_ proposed: Double, among extents: [TemporalExtent]) -> Double {
        guard hasMonthFields else { return proposed }
        let values = extents.flatMap { [value($0), value($0, end: true), boundaryCoordinate(for: $0)].compactMap { $0 } }.filter { date($0) != nil }
        return values.min { abs($0-proposed) < abs($1-proposed) } ?? proposed
    }
    public func input(_ value: Double) -> String {
        guard hasMonthFields else { return value.isFinite && abs(value) <= 1_000_000_000_000 ? String(Int(value)) : "" }
        guard let date = date(value), let month = date.month else { return "" }
        return "\(date.year)/\(month)" + (date.day.map { "/\($0)" } ?? "")
    }
    public func parse(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        if !hasMonthFields { guard parts.count == 1, let value = Double(parts[0]), point(value) != nil else { return nil }; return value }
        guard parts.count == (isMonthOrder ? 2 : 3), let year = Int(parts[0]), let month = Int(parts[1]),
              !isMonthOrder || (1...Int(monthStride)).contains(month) else { return nil }
        let day = isDateOrder ? Int(parts[2]) : nil
        guard !isDateOrder || day != nil else { return nil }
        let extent = TemporalExtent(sourceText: "时间轴", calendar: calendar, start: .init(year: year, month: month, day: day),
                                   precision: isMonthOrder ? .month : .day, uncertainty: .exact)
        guard (try? TemporalKnowledgeRuntime.validateExtent(extent)) != nil else { return nil }
        return value(extent)
    }
    /// Continuous imported text uses source line numbers. A long source line
    /// can span adjoining units, while section-local numbering may restart.
    public func usesSourceLineNumbers(_ units: [SourceUnit]) -> Bool {
        guard narrativeDomain == "source-order", !units.isEmpty,
              units.allSatisfy({ $0.page == nil && $0.sourceLines != nil }) else { return false }
        let ordered = zip(units, units.dropFirst()).allSatisfy { $0.order < $1.order } ? units : units.sorted { $0.order < $1.order }
        return zip(ordered, ordered.dropFirst()).allSatisfy { earlier, later in
            earlier.lineEnd < later.lineStart || (earlier.lineEnd == later.lineStart && earlier.chapter == later.chapter)
        }
    }

    /// A physical page or source line can span several units. Range endpoints
    /// choose the first and last matching coordinates to include all of them.
    public func input(_ value: Double, units: [SourceUnit], end: Bool = false) -> String {
        guard narrativeDomain == "source-order", value.isFinite, (0...1_000_000_000).contains(value),
              let unit = units.first(where: { $0.order == Int(value) }) else { return input(value) }
        if let page = unit.page, units.allSatisfy({ $0.page != nil }) { return String(page) }
        if usesSourceLineNumbers(units) { return String(end ? unit.lineEnd : unit.lineStart) }
        return input(value)
    }
    public func parse(_ text: String, units: [SourceUnit], end: Bool = false) -> Double? {
        guard narrativeDomain == "source-order", !units.isEmpty else { return parse(text) }
        let pages = units.allSatisfy { $0.page != nil }
        guard pages || usesSourceLineNumbers(units) else { return parse(text) }
        guard let position = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), position > 0 else { return nil }
        let orders = units.filter { pages ? $0.page == position : $0.sourceLines?.contains(position) == true }.map(\.order)
        return (end ? orders.max() : orders.min()).map(Double.init)
    }
    public func label(_ value: Double) -> String {
        if isNarrative { return value.isFinite && (0...1_000_000_000).contains(value) ? (narrativeDomain == "source-order" ? "原文位置 " : "叙事 ") + String(Int(value)) : "时间待定" }
        guard let date = date(value) else { return "时间待定" }
        return "\(date.year)年" + (date.month.map { "\($0)月" } ?? "") + (date.day.map { "\($0)日" } ?? "")
    }

    /// Source order is an internal coordinate, not a page number. Resolve it
    /// through the caller's admitted units, just as the visible timeline does.
    public func label(_ value: Double, units: [SourceUnit]) -> String {
        if narrativeDomain == "source-order", value.isFinite, (0...1_000_000_000).contains(value),
           let unit = units.first(where: { $0.order == Int(value) }) {
            if let page = unit.page { return "第\(page)页" }
            if let start = unit.sourceLines?.lowerBound { return SourceUnit.lineLabel(start...start) }
        }
        return label(value)
    }

    public func rangeLabel(from: Double, to: Double, units: [SourceUnit]) -> String {
        if narrativeDomain == "source-order", (0...1_000_000_000).contains(from), (0...1_000_000_000).contains(to),
           let first = units.first(where: { $0.order == Int(from) }), let last = units.first(where: { $0.order == Int(to) }),
           first.page == nil, last.page == nil, let start = first.sourceLines?.lowerBound, let end = last.sourceLines?.upperBound,
           first.order <= last.order, start <= end, first.order == last.order || usesSourceLineNumbers(units) {
            return SourceUnit.lineLabel(start...end)
        }
        let start = label(from, units: units), end = label(to, units: units)
        return start == end ? start : start + " — " + end
    }
}
