import Foundation
import CoreFoundation

/// Model-facing dates stay dates. Internal ordinal coordinates are calculated
/// by the same axis used by the map/timeline, never guessed by the model.
public struct TemporalViewWindow: Equatable, Sendable {
    public let axis: String
    public let from: Double
    public let to: Double
    public let cursor: Double

    init?(axis: TemporalAxis, from: Double, to: Double, cursor: Double) {
        guard axis.window(from: from, to: to) != nil, axis.point(cursor) != nil, from <= cursor, cursor <= to else { return nil }
        self.axis = axis.id; self.from = from; self.to = to; self.cursor = cursor
    }
    public init(arguments: Data, availableAxes: [String]) throws {
        guard let args = try JSONSerialization.jsonObject(with: arguments) as? [String: Any], let at = args["at"] as? [String: Any] else { throw ReadingError.invalid("请提供时间体系和当前时间at。") }
        func number(_ value: Any?) -> Double? {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        func integer(_ value: Any?) -> Int? {
            guard let value = number(value), value.rounded() == value, abs(value) <= 1_000_000_000_000 else { return nil }; return Int(value)
        }
        let selected: String
        if let order = integer(at["narrativeOrder"]), (0...1_000_000_000).contains(order) {
            guard Set(at.keys).isSubset(of: ["narrativeOrder", "narrativeDomain"]) else { throw ReadingError.invalid("叙事顺序不能混入日期。") }
            if let raw = at["narrativeDomain"] {
                guard let domain = raw as? String, !domain.isEmpty, domain.utf8.count <= 80, !domain.contains("\u{0}") else { throw ReadingError.invalid("叙事顺序需明确且有效的基准。") }
                selected = "narrative-domain:" + domain
            } else { selected = "narrative" }
        } else if let calendar = at["calendar"] as? String, !calendar.isEmpty,
                  integer(at["year"]) != nil, Set(at.keys).isSubset(of: ["calendar", "year", "month", "day"]) {
            selected = (at["day"] != nil ? "calendar-day:" : at["month"] != nil ? "calendar-month:" : "calendar:") + calendar
        } else { throw ReadingError.invalid("当前时间须是明确历法的日期，或同一基准的叙事位置。") }
        let time = TemporalAxis(selected)
        guard availableAxes.contains(where: { TemporalAxis($0) == time }) else { throw ReadingError.invalid("该时间体系在本次范围内尚无可用数据。") }
        func coordinate(_ value: [String: Any]) -> Double? {
            guard Set(value.keys).isSubset(of: ["year", "month", "day"]), let year = integer(value["year"]) else { return nil }
            if time.hasMonthFields {
                guard let month = integer(value["month"]) else { return nil }
                if time.isMonthOrder {
                    return value["day"] == nil ? time.parse("\(year)/\(month)") : nil
                }
                guard let day = integer(value["day"]) else { return nil }
                return time.parse("\(year)/\(month)/\(day)")
            }
            return value["month"] == nil && value["day"] == nil ? Double(year) : nil
        }
        let current: Double?
        if time.isNarrative { current = number(at["narrativeOrder"]) }
        else { current = coordinate(at.filter { $0.key != "calendar" }) }
        let lower: Double?, upper: Double?
        if time.hasMonthFields {
            guard args["from"] == nil, args["to"] == nil, let first = args["fromDate"] as? [String: Any], let last = args["toDate"] as? [String: Any] else { throw ReadingError.invalid("按年月或年月日筛选时，提供同等精度的fromDate/toDate。") }
            lower = coordinate(first); upper = coordinate(last)
        } else {
            guard args["fromDate"] == nil, args["toDate"] == nil else { throw ReadingError.invalid("日期边界不能混入年份或叙事轴。") }
            lower = number(args["from"]); upper = number(args["to"])
        }
        guard let lower, let upper, let current else {
            throw ReadingError.invalid("必须同时提供当前时间at和两个范围边界。年份或叙事轴用from/to，年月和年月日轴用同等精度的fromDate/toDate。叙事刻度沿用软件返回的位置。")
        }
        guard let result = Self(axis: time, from: lower, to: upper, cursor: current) else {
            throw ReadingError.invalid("时间窗、当前时间或先后顺序无效。")
        }
        self = result
    }
}
