import Foundation

/// Quotes for the date form, drawn only from excerpts already sent in this task.
struct ReadingCalendarFormContext {
    static let heading = "填写日期可用的已读原文候选："
    let text: String
    let references: [String: Evidence]

    static let regnalYear = try! NSRegularExpression(
        pattern: #"(?:改|時|时|乃|為|为|在|值)[\t ]*\p{Han}{2,4}[元〇零一二三四五六七八九十百廿卅兩两]{1,7}年"#)
    private static let eraClue = try! NSRegularExpression(
        pattern: #"(?:改元?|選定|选定|擇[於于]|择[於于]|[時时乃為为在值]|(?<=[。；，\n])|^)[\t ]*(?:\p{Han}[\t\r\n ]*){2,4}?[元〇零一二三四五六七八九十百廿卅兩两0-9]{1,7}年"#)
    static let commonEraDate = try! NSRegularExpression(
        pattern: #"(?:公元前?|西元前?|公[曆历]|\b(?:A\.?D|B\.?C|B?CE)\b\.?)[\t ]*[0-9〇零一二三四五六七八九十百千]+|(?<!\d)[0-9]{3,4}(?:[\t ]*年|[-/.][0-9]{1,2}\b|[\t ]+(?:BC|BCE|AD|CE)\b)|[〇零一二三四五六七八九]{4}年"#,
        options: .caseInsensitive)
    private static let month = try! NSRegularExpression(
        pattern: #"(?:是年|其年|明年|次年|擇於|择于|擇|择|約於|约于|定於|定于)?[正閏闰冬臘腊一二三四五六七八九十0-9]{1,3}月(?:初[一二三四五六七八九十]|[甲乙丙丁戊己庚辛壬癸][子丑寅卯辰巳午未申酉戌亥]日)?"#)
    private static let relative = try! NSRegularExpression(pattern: #"至期|屆期|届期|是日|次日|翌日|即日|同日|如期|依約|依约"#)
    private static let duration = try! NSRegularExpression(
        pattern: #"(?:在位|在任|享年|年[壽寿]|[歷历][時时]|相隔|距今|已[過过]|[經经][過过]|耗[時时]|共[計计]?|凡)[ \t]*[約约逾近有]?[〇零一二三四五六七八九十百千萬万廿卅兩两0-9]{1,8}(?:年(?:零?[〇零一二三四五六七八九十兩两0-9]{1,4}[個个]?月)?|[個个]?月)|[〇零一二三四五六七八九十百千萬万廿卅兩两0-9]{1,8}[個个]月"#)

    static func matches(_ regex: NSRegularExpression, in passage: String) -> [Range<String.Index>] {
        regex.matches(in: passage, range: NSRange(passage.startIndex..<passage.endIndex, in: passage))
            .compactMap { Range($0.range, in: passage) }
    }

    static func dateMatches(_ patterns: [NSRegularExpression], in passage: String) -> [Range<String.Index>] {
        let durations = matches(duration, in: passage)
        return patterns.flatMap { matches($0, in: passage) }
            .filter { date in !durations.contains { $0.overlaps(date) } }
    }

    private static func excerpts(around matches: [Range<String.Index>], in text: String) -> [String] {
        var spans: [Range<String.Index>] = []
        for match in matches.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let lower = text.index(match.lowerBound, offsetBy: -16, limitedBy: text.startIndex) ?? text.startIndex
            let upper = text.index(match.upperBound, offsetBy: 24, limitedBy: text.endIndex) ?? text.endIndex
            if let previous = spans.last, lower <= previous.upperBound,
               text.distance(from: previous.lowerBound, to: upper) <= 80 {
                spans[spans.count - 1] = previous.lowerBound..<max(previous.upperBound, upper)
            } else { spans.append(lower..<upper) }
        }
        return spans.map { text[$0].trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static func make(in session: ReadingQuerySession, maximumBytes: Int = 2_600) throws -> Self? {
        guard let project = session.project, !session.sourceExcerpts.isEmpty else { return nil }
        var years: [Evidence] = [], months: [Evidence] = [], relativeDates: [Evidence] = [], seen = Set<Evidence>()
        for (id, passage) in session.sourceExcerpts {
            try Task.checkCancellation()
            let yearSpans = dateMatches([eraClue, commonEraDate], in: passage)
            let monthSpans = dateMatches([month, ReadingCalendarWriteReview.englishMonthDay], in: passage).filter { date in
                !yearSpans.contains { $0.overlaps(date) }
            }
            let relativeSpans = matches(relative, in: passage)
            for (priority, spans) in [(0, yearSpans), (1, monthSpans), (2, relativeSpans)] {
                for quote in excerpts(around: spans, in: passage).prefix(3) {
                    let evidence = Evidence(unitID: id, quote: quote)
                    guard seen.insert(evidence).inserted, session.snapshot.admits(evidence) else { continue }
                    switch priority {
                    case 0: years.append(evidence)
                    case 1: months.append(evidence)
                    default: relativeDates.append(evidence)
                    }
                }
            }
        }
        let guide = """
        \(heading)
        事件、日期以及人物参与可直接填已附的知识简表。anchors用{clientID,sourceRef}，sourceAnchorIDs填clientID。事件evidence为[{sourceRef:原文编号或同批锚点clientID}]。原文明示月日而未记年时用eventMetadata.recordedDay，引用该日短句；手头只有原文页编号时，可由软件定位唯一月日。约期与实际发生分开，干支留原词。完整日期的单点用point与start，推测范围用uncertainRange与start/end并给两端依据，持续区间用interval，仅填已知端；跨年号分用calendar和endCalendar。只取原文先后时可用sourceSpan。其他字段或缺失原句按需查询。
        """
        var sections: [String] = [], references: [String: Evidence] = [:], bytes = guide.utf8.count
        // Give two independent dates on one page room after first sampling
        // different pages. Leave slots for a month clue separate from its era.
        func ordered(_ items: [Evidence]) -> [Evidence] {
            var units = Set<String>(), first: [Evidence] = [], later: [Evidence] = []
            for item in items {
                if units.insert(item.unitID).inserted { first.append(item) } else { later.append(item) }
            }
            return first + later
        }
        for (title, items) in [("纪年", ordered(years).prefix(3)), ("承接", ordered(relativeDates).prefix(2)), ("月日", ordered(months).prefix(3))] {
            for premise in items {
                guard let source = session.snapshot.sourceSlice(id: premise.unitID),
                      (try? ReadingExperienceRuntime.createAnchor(sourceHash: project.sourceHash, unitID: premise.unitID,
                        quote: premise.quote, in: project)) != nil else { continue }
                let reference = try session.sourceReferenceID(unitID: premise.unitID, text: premise.quote)
                let row = "\n\n【\(title) · \(source.locator) [unit:\(premise.unitID)] · sourceRef \(reference)】\n\(premise.quote)"
                guard bytes + row.utf8.count <= maximumBytes else { continue }
                bytes += row.utf8.count
                sections.append(row); references[reference] = premise
            }
        }
        guard !sections.isEmpty else { return nil }
        return .init(text: guide + sections.joined(), references: references)
    }
}
