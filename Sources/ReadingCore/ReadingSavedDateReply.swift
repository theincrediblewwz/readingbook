import Foundation

/// A publication check against current committed event times. It checks
/// calendar ranges in the answer without changing the saved draft or dates.
struct ReadingSavedDateReply {
    static let receiptGuide = "优先用timeSummary。dateInferred为真要注明推测。约期、原文月日与先后分别说明。"

    struct Correction: Decodable {
        let index: Int
        let text: String
    }

    let rows: [[String: Any]]
    let allowedRanges: Set<String>

    private static let numerals = "元〇零一二三四五六七八九十百千廿卅两兩0-9"
    private static let month = "[正冬腊臘\(numerals)]{1,3}月"
    private static let day = "(?:[\(numerals)]{1,3}日|初[\(numerals)]{0,3}|[上中下]旬|月底|月末)"
    private static let year = "[\(numerals)]{1,8}年"
    private static let date = "(?:\(year)\\s*[春夏秋冬]?\\s*)?\(month)\\s*(?:\(day))?|\(year)|\(day)"
    private static let interval = try! NSRegularExpression(pattern:
        "(?:(?:\(date))|(?<![0-9])[0-9]{1,4})\\s*(?:至|到|—+|–|-|～|~)\\s*(?:\(date))")
    private static let separators = try! NSRegularExpression(pattern: "至|到|—+|–|-|～|~")
    private static let chineseNumber = try! NSRegularExpression(pattern: "[元〇零一二三四五六七八九十百千廿卅两兩正冬腊臘]+(?=[年月日])")

    init?(rows: [[String: Any]], excerpts: [String]) {
        guard rows.contains(where: { $0["dateStatus"] as? String == "source_order_only" }) else { return nil }
        self.rows = rows
        let stored = rows.flatMap { [$0["date"], $0["sourceText"]].compactMap { $0 as? String } }
        allowedRanges = Set((excerpts + stored).flatMap(Self.ranges).flatMap { range -> [String] in
            let original = Self.key(range)
            let endpoints = original.split(separator: "–")
            guard endpoints.count == 2, !endpoints[1].contains("年"), endpoints[1].contains("月"),
                  let year = endpoints[0].firstIndex(of: "年") else { return [original] }
            let monthDay = endpoints[0][endpoints[0].index(after: year)...].drop(while: { "春夏秋冬".contains($0) })
            return monthDay.contains("月") ? [original, String(monthDay) + "–" + endpoints[1]] : [original]
        })
    }

    private static func ranges(_ text: String) -> [String] {
        let cleaned = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\u{00a0}", with: " ")
        return interval.matches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)).compactMap {
            Range($0.range, in: cleaned).map { String(cleaned[$0]).trimmingCharacters(in: .whitespaces) }
        }
    }

    private static func key(_ range: String) -> String {
        let clean = range.filter { !$0.isWhitespace }
        let normalized = NSMutableString(string: clean)
        for match in chineseNumber.matches(in: clean, range: NSRange(clean.startIndex..., in: clean)).reversed() {
            guard let span = Range(match.range, in: clean),
                  let value = ReadingCalendarWriteReview.calendarNumber(String(clean[span])) else { continue }
            normalized.replaceCharacters(in: match.range, with: String(value))
        }
        let value = String(normalized)
        return separators.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: "–")
    }

    func issues(in paragraphs: [String]) -> [(index: Int, ranges: [String])] {
        paragraphs.enumerated().compactMap { index, paragraph in
            let unsupported = Self.ranges(paragraph).filter { !allowedRanges.contains(Self.key($0)) }
            return unsupported.isEmpty ? nil : (index, unsupported)
        }
    }

    func applying(_ repairs: [Correction], to paragraphs: [String], issues: [(index: Int, ranges: [String])]) -> String? {
        guard repairs.count == issues.count, Set(repairs.map(\.index)) == Set(issues.map(\.index)),
              repairs.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        var revised = paragraphs
        for repair in repairs { revised[repair.index] = repair.text }
        guard self.issues(in: revised).isEmpty else { return nil }
        return revised.joined(separator: "\n\n")
    }

    func fallback(paragraphs: [String], issues: [(index: Int, ranges: [String])]) -> String {
        let removed = Set(issues.map(\.index))
        let kept = paragraphs.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
        let undecided = rows.filter { $0["dateStatus"] as? String == "source_order_only" }
            .compactMap { $0["title"] as? String }.prefix(8)
        let detail = undecided.isEmpty ? "具体日期待核实。" : "「" + undecided.joined(separator: "」「") + "」只记录了原文先后，具体日期待核实。"
        return (kept + [detail]).joined(separator: "\n\n")
    }
}

extension ReadingQuerySession {
    func savedDateReply() -> ReadingSavedDateReply? {
        var seen = Set<String>()
        var rows: [[String: Any]] = []
        for raw in hostReceipts.reversed() {
            guard let receipt = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                  receipt["tool"] as? String == "knowledge_changes_propose",
                  receipt["applied"] as? Bool == true, receipt["replayed"] as? Bool != true,
                  let operation = receipt["operationID"] as? String, seen.insert(operation).inserted,
                  let source = closingSavedTimeSources(operationID: operation),
                  let values = source["rows"] as? [[String: Any]] else { continue }
            // An omitted saved date may be the range used in the answer.
            if values.count != source["recordCount"] as? Int { return nil }
            rows += values
        }
        return ReadingSavedDateReply(rows: rows, excerpts: sourceExcerpts.map(\.1))
    }
}
