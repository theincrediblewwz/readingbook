import Foundation

/// A readable interpretation of an already scoped extent, never a persisted
/// date, calendar conversion or additional source permission.
public enum TemporalDatePresentation {
    private static let inferenceTerms = [
        "按 uncertainRange 含两端记录": "记为可能发生的时间范围，包含起止两端",
        "eventMetadata.inferredDate.sourceAnchorIDs": "推测所据的原文出处",
        "inferredDate.sourceAnchorIDs": "推测所据的原文出处",
        "eventMetadata.inferredDate": "推测日期",
        "inferredDate": "推测日期",
        "kind=uncertainRange": "可能发生的时间范围",
        "uncertainRange": "可能发生的时间范围",
        "kind=interval": "持续区间",
        "kind=point": "单个时间点",
        "assertion=inferred": "按上下文推测",
        "precision=month": "精确到月",
        "precision=year": "精确到年",
        "precision=day": "精确到日",
        "sourceAnchorIDs": "原文出处"
    ]
    private static let inferenceNotation: NSRegularExpression? = {
        let terms = inferenceTerms.keys.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        // Keep the reader's literal quotations intact, including mixed-language text.
        let quotes = #"「[^」]*」|『[^』]*』|“[^”]*”|"[^"]*""#
        let boundary = #"(?<![A-Za-z0-9_.])`?("# + terms + #")`?(?![A-Za-z0-9_.])"#
        return try? NSRegularExpression(pattern: quotes + "|" + boundary)
    }()

    /// Convert recognizable schema notation only at presentation time.
    public static func readerExplanation(_ extent: TemporalExtent) -> String? {
        guard let text = extent.explanation?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        guard extent.hasInferredDateAssociation, let inferenceNotation else { return text }
        let displayed = NSMutableString(string: text)
        for match in inferenceNotation.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            if let range = Range(match.range(at: 1), in: text), let phrase = inferenceTerms[String(text[range])] {
                displayed.replaceCharacters(in: match.range, with: phrase)
            }
        }
        return displayed as String
    }

    /// Both bounds retain their own era label and precision.
    public static func crossEraLabels(_ extent: TemporalExtent) -> (earliest: String, latest: String)? {
        guard let calendar = extent.calendar, let ending = extent.endCalendar,
              let start = extent.start, let end = extent.end else { return nil }
        func label(_ calendar: String, _ date: TemporalDate) -> String {
            let era = calendar == "gregorian" ? "公历" : calendar
            let year = date.year == 1 && calendar != "gregorian" ? "元年" : "\(date.year)年"
            return era + year + (date.month.map { "\($0)月" } ?? "") + (date.day.map { "\($0)日" } ?? "")
        }
        return (label(calendar, start), label(ending, end))
    }

    public static func calendarLabel(_ extent: TemporalExtent) -> String {
        if extent.precision == .monthDay { return ReadingReviewQuote.display(extent.sourceText) }
        if let range = crossEraLabels(extent) { return range.earliest + " — " + range.latest }
        func date(_ value: TemporalDate, includeYear: Bool = true) -> String {
            (includeYear ? "\(value.year)年" : "") + (value.month.map { "\($0)月" } ?? "") + (value.day.map { "\($0)日" } ?? "")
        }
        let calendar = extent.calendar.map { $0 == "gregorian" ? "公历" : $0 } ?? ""
        if let from = extent.start, let to = extent.end, from != to {
            return calendar + date(from) + "—" + date(to, includeYear: extent.precision == .year || from.year != to.year)
        }
        if let from = extent.start { return calendar + date(from) + (extent.kind == .interval && extent.end == nil ? "起，终点未定" : "") }
        return extent.end.map { "截至" + calendar + date($0) + "，起点未定" } ?? "日期尚未确定"
    }

    public static func summary(_ extent: TemporalExtent) -> String {
        if extent.precision == .monthDay {
            let date = calendarLabel(extent)
            if extent.recordedRole == .occurrence {
                if extent.assertion == .inferred { return "从原文上下文推测在\(date) · 年份未记" }
                if extent.assertion == .unknown { return "原文有\(date)的月日 · 事件是否发生在这一天仍待核对 · 年份未记" }
            }
            return originalMonthDaySummary(extent)
        }
        let source = extent.sourceText.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if extent.precision == .narrative {
            let label = extent.narrativeDomain == "source-order" ? "原文先后，非史事日期" : "叙事先后，非确定日期"
            return label + (source.isEmpty ? "" : " · " + String(source.prefix(100)))
        }
        guard extent.precision != .unknown, extent.start != nil || extent.end != nil else {
            return source.isEmpty || source == "时间待考" ? "日期尚未确定" : "日期尚未确定 · 原文时语：" + String(source.prefix(120))
        }
        let classification: String
        switch extent.assertion {
        case .inferred: classification = "推算时间"
        case .explicit: classification = "原文明示时间"
        case .unknown, nil: classification = "时间依据待核对"
        }
        let qualifier: String
        switch extent.uncertainty {
        case .exact: qualifier = ""
        case .approximate: qualifier = "（约略）"
        case .disputed: qualifier = "（有争议）"
        case .unknown: qualifier = "（不确定）"
        }
        let possibleWindow = extent.isInferredDate && extent.kind == .uncertainRange ? "可能发生在" : ""
        return classification + qualifier + " · " + possibleWindow + calendarLabel(extent)
    }

    static func originalMonthDaySummary(_ extent: TemporalExtent) -> String {
        (extent.recordedRole == .agreement ? "约期 · " : "原文月日 · ") + calendarLabel(extent) + " · 年份未记"
    }
}
