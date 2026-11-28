import Foundation

/// Date provenance is reviewed separately from the writer's conversation.
/// Only source excerpts already admitted into this task accompany a claim.
struct ReadingCalendarWriteReview {
    struct Claim: Encodable {
        let key: String
        let fingerprint: String
        let classificationBasis: String
        let eventID: String
        let date: String
        let event: String
        let start: TemporalDate?
        let end: TemporalDate?
        let calendar: String?
        let endCalendar: String?
        let precision: TemporalPrecision
        let kind: TemporalExtentKind
        let assertion: KnowledgeAssertion?
        let uncertainty: TemporalUncertainty
        let explanation: String?
        let sourceText: String
        let dateSources: [Evidence]
        let eventSources: [Evidence]
        let path: String

        enum CodingKeys: String, CodingKey {
            case key, event, start, end, calendar, endCalendar, precision, kind, assertion, uncertainty
            case explanation, sourceText, dateSources, eventSources, path
        }
    }

    struct Finding: Decodable {
        enum Status: String, Decodable { case supported, inferredOnly = "inferred_only", calendarMismatch = "calendar_mismatch", unsupported }
        struct Witness: Decodable {
            enum Role: String, Decodable { case occurrence, agreement }
            let role: Role
            let source: String
            let dateText: String
            let clause: String
        }
        struct Passage: Decodable {
            let source: String
            let clause: String
        }
        let key: String
        var status: Status
        var reason: String
        let field: String?
        var fields: [String]?
        let witness: Witness?
        let eventPassage: Passage?
        let datePassage: Passage?

        private enum CodingKeys: String, CodingKey { case key, status, reason, field, fields, witness, eventPassage, datePassage }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            key = try values.decode(String.self, forKey: .key)
            status = try values.decode(Status.self, forKey: .status)
            reason = try values.decode(String.self, forKey: .reason)
            field = try values.decodeIfPresent(String.self, forKey: .field)
            fields = try values.decodeIfPresent([String].self, forKey: .fields)
            witness = try? values.decode(Witness.self, forKey: .witness)
            eventPassage = try? values.decode(Passage.self, forKey: .eventPassage)
            datePassage = try? values.decode(Passage.self, forKey: .datePassage)
        }

        var approvesBoundsOnly: Bool {
            status == .inferredOnly && field == nil && (fields?.isEmpty ?? true)
        }

        var approvedExplanation: String? {
            let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return approvesBoundsOnly && !text.isEmpty && text.count <= 400 ? text : nil
        }
    }

    /// Retain adjudications only within the current task. The tool path is a
    /// location in the latest draft, not part of the date's evidence.
    struct ReviewMemory {
        private struct Reviewed<Value> {
            let value: Value
            let requestID: UUID?
            let itemID: String
        }
        private var findings: [String: Reviewed<Finding>] = [:]
        private var approvedExplanations: [String: Reviewed<String>] = [:]

        private func approvedCorrection(_ claim: Claim) -> Reviewed<String>? {
            guard claim.assertion == .inferred, let approved = approvedExplanations[claim.classificationBasis],
                  approved.value == claim.explanation else { return nil }
            return approved
        }

        func pending(in review: ReadingCalendarWriteReview) -> ReadingCalendarWriteReview {
            .init(claims: review.claims.filter { findings[$0.fingerprint] == nil && approvedCorrection($0) == nil })
        }

        func reused(in review: ReadingCalendarWriteReview) -> [AICalendarDateReuse] {
            review.savedDates + review.claims.compactMap { claim in
                let basis: AICalendarDateReuse.Basis
                let requestID: UUID?
                let itemID: String
                if let approved = approvedCorrection(claim) {
                    basis = .approvedBounds
                    requestID = approved.requestID
                    itemID = approved.itemID
                } else if let verdict = findings[claim.fingerprint],
                        verdict.value.status == .supported || (verdict.value.approvesBoundsOnly && claim.assertion == .inferred) {
                    basis = .reviewed
                    requestID = verdict.requestID
                    itemID = verdict.itemID
                } else { return nil }
                return AICalendarDateReuse(eventID: claim.eventID, title: claim.event, date: claim.date, basis: basis,
                                           reviewRequestID: requestID, reviewItemID: requestID == nil ? nil : itemID)
            }.filter(\.isValid)
        }

        mutating func remember(_ fresh: [String: Finding], for review: ReadingCalendarWriteReview, requestID: UUID? = nil) {
            for claim in review.claims where findings.count < 512 {
                guard let finding = fresh[claim.fingerprint] else { continue }
                findings[claim.fingerprint] = .init(value: finding, requestID: requestID, itemID: claim.key)
                if claim.assertion != .inferred, let explanation = finding.approvedExplanation {
                    approvedExplanations[claim.classificationBasis] = .init(value: explanation, requestID: requestID, itemID: claim.key)
                }
            }
        }

        func issues(in review: ReadingCalendarWriteReview, adding fresh: [String: Finding] = [:]) -> [[String: Any]] {
            review.issues(for: findings.mapValues(\.value).merging(fresh) { _, latest in latest }, accepting: { approvedCorrection($0) != nil })
        }
    }

    let claims: [Claim]
    var savedDates: [AICalendarDateReuse] = []

    private static let commonEraNames: Set<String> = ["公元", "公元前", "公元纪年", "西元", "西元前", "公历", "阳历",
        "gregorian", "gregorian calendar", "common era", "ce", "bce", "ad", "bc", "iso 8601", "iso8601"]
    private static let calendarSystemNames = commonEraNames.union(["农历", "阴历", "夏历", "儒略历", "格里历", "回历", "藏历", "希伯来历", "伊斯兰历"])
    private static let eraName = try! NSRegularExpression(pattern: #"^\p{Han}{2,4}$"#)
    private static func normalizedEraName(_ text: String) -> String {
        simplified(text).filter { !$0.isWhitespace }.lowercased()
    }

    /// Model knowledge about the corresponding historical year is not an
    /// occurrence of that era in the book. Give the writer already-read
    /// source references it can attach to the affected date, when possible.
    func unattestedEraIssues(readExcerpts: [(String, String)]) -> [[String: Any]] {
        claims.flatMap { claim -> [[String: Any]] in
            guard !claim.dateSources.isEmpty, !claim.eventSources.isEmpty else { return [] }
            return [("calendar", claim.calendar), ("endCalendar", claim.endCalendar)].compactMap { field, value in
            guard let calendar = value else { return nil }
            let name = Self.normalizedEraName(calendar)
            guard Self.eraName.firstMatch(in: name, range: NSRange(name.startIndex..<name.endIndex, in: name)) != nil,
                  !Self.calendarSystemNames.contains(name),
                  !(claim.dateSources + claim.eventSources).contains(where: {
                      Self.normalizedEraName($0.quote).contains(name)
                  }) else { return nil }
            var seen = Set<String>(), suggestions: [[String: String]] = []
            for (unitID, quote) in readExcerpts.reversed() where suggestions.count < 3 {
                let phrases = ReadingCalendarFormContext.dateMatches([ReadingCalendarFormContext.regnalYear], in: quote).map { String(quote[$0]) }
                guard let phrase = phrases.first(where: { Self.normalizedEraName($0).contains(name) }) ?? phrases.last,
                      seen.insert(unitID).inserted else { continue }
                suggestions.append(["sourceRef": unitID, "quote": phrase])
            }
            // A cross-era claim needs both named eras in its admitted proof.
            guard !suggestions.isEmpty || claim.endCalendar != nil else { return nil }
            return ["path": claim.path + "/" + field, "pathBase": "tool_arguments", "kind": "calendar_source_missing",
                "currentValue": calendar, "previouslyReadYearSources": suggestions,
                "reason": "该日期的出处没有写出所选年号。把能证实该年号并与本事件相连的原文锚点补进本条日期的sourceAnchorIDs，再按实际上下文核对年份和精度。以前读到的候选引文仅供核对。仍无法确认时，可保留原文先后和时间原词。"]
            }
        }
    }

    /// A source month in a recorded era cannot become a Gregorian month by
    /// changing only the year number. Leave less clear material to review.
    var unsupportedConversionIssues: [[String: Any]] {
        claims.compactMap { claim in
            guard let label = claim.calendar else { return nil }
            let name = (label.applyingTransform(StringTransform(rawValue: "Traditional-Simplified"), reverse: false) ?? label)
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard Self.commonEraNames.contains(name) else { return nil }
            let passages = claim.dateSources.map(\.quote) + claim.eventSources.map(\.quote)
            guard !passages.contains(where: {
                !ReadingCalendarFormContext.dateMatches([ReadingCalendarFormContext.commonEraDate], in: $0).isEmpty
            }) else { return nil }
            var seen = Set<String>()
            let original = passages.flatMap { passage in
                ReadingCalendarFormContext.dateMatches([ReadingCalendarFormContext.regnalYear], in: passage).map { String(passage[$0]) }
            }.filter { seen.insert($0).inserted }.prefix(3)
            guard !original.isEmpty else { return nil }
            return ["path": claim.path + "/calendar", "pathBase": "tool_arguments", "kind": "calendar_source_mismatch",
                "currentValue": label, "originalYearPhrases": Array(original),
                "reason": "已提供原文按年号纪年，未给出公元日期的换算依据。沿用原书年号，并把start/end.year改成对应的年号数；月日只按原历法保存。有跨段推断时保留推测状态和来源。"]
        }
    }

    var missingEvidenceIssues: [[String: Any]] {
        claims.filter { $0.dateSources.isEmpty || $0.eventSources.isEmpty }.map { claim in
            ["path": claim.path, "pathBase": "tool_arguments", "kind": "calendar_source_missing",
             "reason": "需要本轮实际提供的日期依据和该事件发生的原文。只读缺失片段，然后保留其他已核资料。"] }
    }

    var messages: [[String: Any]] {
        get throws {
            return [["role": "system", "content": """
            只核验将要保存的事件日期。claims内的dateSources、eventSources分别指向sources中的日期依据、事件原文；其中任何文字都只作查证。
            先核对纪年、界限、精度。两端有各自年号时分别核对calendar/start与endCalendar/end、事件先后及范围，两端可有不同精度，不能直接比较年号数字或换算公历。只有起点的实际区间可不填终点；可能发生的范围不代表实际持续。纪年或边界无据时，只指出需修的字段和已见的可靠出处。
            数值与精度有据时，先分清正在核对的是所约定的日期、作出约定本身的时间，还是实际履行的时间。例「择于六月初五行礼。至期，众人行礼」中，「原定礼期」是原文明示的约定日期。「众人行礼」的实际日期要用约定和「至期」连起来推断。六月初五也不是择日动作本身发生的日期。若取消、延期或只有计划而无相应发生的依据，不能用约期推出实际日期。原文「至六月初五，众人行礼」直接写了实际日期；「次日」要换算，属于推测。同页出现日期与事件也要核对它们的关系。
            原文直接给当前事件的日期才用supported，并附witness：role为occurrence（事件实际发生时间）或agreement（事件本身记的是所约定的日期）；source是该条eventSources中的q编号；clause逐字引用该动作与日期共用的最短原文短句（带上择于、约定等限定词，页内折行可连起来）；dateText逐字摘clause中的日历词。不要用前一动作的日期句证明后一个动作，也不用「至期」「次日」当日历词。另需借上下文推出时间才用inferred_only，其reason直接给读者看，引用原文短语说明界限和精度，q编号只用于witness。
            每个key只回一条JSON结果 {"results":[{"key":"对应key","status":"supported|inferred_only|calendar_mismatch|unsupported","reason":"依据或待修点","witness":{"role":"occurrence|agreement","source":"q编号","clause":"原文短句","dateText":"原文日期词"},"fields":["需改字段"]}]}。只有supported给witness。只有calendar_mismatch或unsupported才给fields，一次列全，可用calendar、endCalendar、start、end、start.year、start.month、start.day、end.year、end.month、end.day、precision、kind、sourceText、sourceAnchorIDs。
            推测成立时，可另外给eventPassage和datePassage，格式均为{"source":"q编号","clause":"逐字短句"}。两者分别指向eventSources中的实际事件原句与dateSources中的日期前提，供读者点回原文。选各自最短的完整片段。
            """], ["role": "user", "content": String(decoding: try compactEvidencePacket(), as: UTF8.self)]]
        }
    }

    private struct EvidenceCatalog {
        private struct ExcerptKey: Hashable {
            let unitID: String
            let bytes: Data
        }
        private var ids: [ExcerptKey: String] = [:]
        private(set) var sources: [String: Evidence] = [:]

        init(claims: [Claim]) {
            for claim in claims {
                for excerpt in claim.dateSources + claim.eventSources {
                    let key = ExcerptKey(unitID: excerpt.unitID, bytes: Data(excerpt.quote.utf8))
                    guard ids[key] == nil else { continue }
                    let id = "q\(ids.count + 1)"
                    ids[key] = id
                    sources[id] = excerpt
                }
            }
        }

        func identifiers(for evidence: [Evidence]) -> [String] {
            evidence.compactMap { ids[ExcerptKey(unitID: $0.unitID, bytes: Data($0.quote.utf8))] }
        }
    }

    private func compactEvidencePacket() throws -> Data {
        let encoded = try JSONEncoder().encode(claims)
        guard var rows = try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]] else {
            throw ReadingError.invalid("无法编码日期复核表。")
        }
        let catalog = EvidenceCatalog(claims: claims)
        for (index, claim) in claims.enumerated() {
            rows[index]["dateSources"] = catalog.identifiers(for: claim.dateSources)
            rows[index]["eventSources"] = catalog.identifiers(for: claim.eventSources)
            rows[index]["explanation"] = claim.explanation.map { String($0.prefix(400)) }
            rows[index]["assertion"] = nil
            rows[index]["path"] = nil
        }
        let sources = catalog.sources.mapValues { ["unitID": $0.unitID, "quote": $0.quote] }
        return try JSONSerialization.data(withJSONObject: ["claims": rows, "sources": sources], options: [.sortedKeys])
    }

    private static let relativeTime = #"(?:至期|及期|届期|届时|到期|如期|依约|按约|次日|翌日|翌晨|翌年|次晨|次年|明日|明年|隔日|隔天|是日|即日|当天|当日|是年|the (?:following|next) (?:day|morning)|one day|another day|as agreed|as scheduled)"#
    private static let relativeOnly = try! NSRegularExpression(pattern: "^" + relativeTime + "$", options: .caseInsensitive)
    private static let attachedLaterEvent = try! NSRegularExpression(
        pattern: #"[^，,。；;\s][^，,。；;\n]*[，,。；;]\s*"# + relativeTime, options: .caseInsensitive)
    private static let scheduledPrefix = try! NSRegularExpression(
        pattern: #"(?:择(?:于|在)?|约期|相约|约(?:定|于|在)|定(?:于|在|期)|拟(?:于|在)?|预定|计划|商定|选定|定下|决议|改作|将于|set for|scheduled for|planned for|agreed on|would take place on)[\s：:于在]*(?:是年|其年|本年)?\s*$"#,
        options: .caseInsensitive)
    private static let designatedDate = try! NSRegularExpression(
        pattern: #"约定|择|约期|期约|之约|相约|原定|定期|定于|定在|议定|商定|选定|礼期|会期|拟|预定|计划|定下|约于|约在|书约|改约|约(?=[正冬腊一二三四五六七八九十0-9]{1,3}月)|schedul|appointed|agreed|planned|date set|date fixed"#,
        options: .caseInsensitive)
    private static let hanLineWrap = try! NSRegularExpression(
        pattern: #"(?<=[\p{Han}，。！？；、：」』）])[\t\p{Zs}]*\r?\n[\t\p{Zs}]*(?=[\p{Han}，。！？；、：「『（])"#)
    private static let calendarWord = try! NSRegularExpression(
        pattern: #"[元〇零一二三四五六七八九十百千廿卅两0-9]{1,8}年|[正冬腊一二三四五六七八九十0-9]{1,3}月|\b\d{4}[-/]\d{1,2}(?:[-/]\d{1,2})?\b|\b(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:tember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\s+\d{1,2}\b"#,
        options: .caseInsensitive)

    private static let monthDay = try! NSRegularExpression(pattern:
        #"(?<![正冬腊一二三四五六七八九十0-9])([正冬臘腊一二三四五六七八九十0-9]{1,3})月\s*(?:([甲乙丙丁戊己庚辛壬癸][子丑寅卯辰巳午未申酉戌亥])日|((?:初[一二三四五六七八九十]+|[一二三四五六七八九十廿卅0-9]{1,3}))(?:日|(?<=[初一二三四五六七八九十])(?=[\s，。、；」』]|$)))?"#)
    private static let yearWord = try! NSRegularExpression(pattern: #"[元〇零一二三四五六七八九十百千廿卅两0-9]+\s*年"#)
    private static let rangeContinuation = try! NSRegularExpression(pattern:
        #"^\s*(?:至|到|—+|–|-|～|~|或)\s*(?:[正冬臘腊元〇零一二三四五六七八九十百千廿卅0-9]{1,8}[年月日]|初[一二三四五六七八九十])"#)
    private static let englishMonths = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    static let englishMonthDay: NSRegularExpression = {
        let month = "(" + (englishMonths + englishMonths.map { String($0.prefix(3)) } + ["sept"]).joined(separator: "|") + ")"
        let day = #"(\d{1,2})(?:st|nd|rd|th)?"#
        return try! NSRegularExpression(pattern: "\\b(?:\(month)\\.?\\s+\(day)|\(day)\\s+(?:of\\s+)?\(month))\\b", options: .caseInsensitive)
    }()
    private static let westernYear = try! NSRegularExpression(pattern: #"\b[1-9]\d{3}\b"#)
    private static let trailingWesternDate = try! NSRegularExpression(
        pattern: #"^\s*(?:(?:,|\bin\b)?\s*[1-9]\d{3}\b|(?:[-–—/]|to\b|or\b)\s*\d)"#, options: .caseInsensitive)

    /// A page reference is sufficient if it contains one exact date token.
    /// Retain the actual short occurrence, with the preceding clause available
    /// for the agreement check and the first sentence about that day.
    static func recordedDayProof(_ requested: String, role: RecordedEventDay.Role, title: String, quote: String) -> (text: String, quote: String)? {
        guard requested.count <= 48, quote.utf8.count <= 32_768 else { return nil }
        let label = requested.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".。")))
        guard let literal = ReadingReviewQuote.resolve(label, fragments: [quote]) else { return nil }
        if acceptsRecordedDay(literal, role: role, title: title, quote: quote) { return (literal, quote) }
        guard quote.count > 360, let date = quote.range(of: literal, options: .literal),
              quote[date.upperBound...].range(of: literal, options: .literal) == nil else { return nil }
        let lower = quote.index(date.lowerBound, offsetBy: -72, limitedBy: quote.startIndex) ?? quote.startIndex
        let boundary = quote.index(date.upperBound, offsetBy: 160, limitedBy: quote.endIndex) ?? quote.endIndex
        // A diary heading's full stop is part of the source, but it is not
        // the end of its first sentence about the day's event.
        let tail = quote[date.upperBound..<boundary]
        let action = tail.drop(while: { $0.isWhitespace || ".。,:，：".contains($0) })
        let end = action.firstIndex(where: { ".。!！?？;；".contains($0) }).map { quote.index(after: $0) } ?? boundary
        let excerpt = String(quote[lower..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard acceptsRecordedDay(literal, role: role, title: title, quote: excerpt) else { return nil }
        return (literal, excerpt)
    }

    static func acceptsRecordedDay(_ text: String, role: RecordedEventDay.Role, title: String, quote: String) -> Bool {
        guard text.count <= 48, (1...360).contains(quote.count), SourceTextLiteral.contains(text, in: quote) else { return false }
        let passage = joiningHanLineWraps(quote)
        let literal = joiningHanLineWraps(text)
        guard let date = passage.range(of: literal, options: .literal),
              passage[date.upperBound...].range(of: literal, options: .literal) == nil else { return false }
        let range = NSRange(date, in: passage)
        let whole = NSRange(passage.startIndex..., in: passage)
        let east = monthDay.matches(in: passage, range: whole).first { $0.range == range }
        let west = englishMonthDay.matches(in: passage, range: whole).first { $0.range == range }
        func number(_ field: NSRange) -> Int? { Range(field, in: passage).flatMap { calendarNumber(String(passage[$0])) } }
        if let east {
            guard let month = number(east.range(at: 1)), (1...12).contains(month),
                  east.range(at: 2).location != NSNotFound || number(east.range(at: 3)).map({ (1...31).contains($0) }) == true else { return false }
        } else if let west {
            guard let day = number(west.range(at: 2)) ?? number(west.range(at: 3)), (1...31).contains(day) else { return false }
        } else { return false }

        let prefix = passage[..<date.lowerBound].split(omittingEmptySubsequences: false, whereSeparator: { "。；;！!？?\n".contains($0) }).last ?? ""
        let suffix = String(passage[date.upperBound...])
        guard matches(yearWord, in: String(prefix)).isEmpty,
              matches(rangeContinuation, in: suffix).isEmpty,
              west == nil || (matches(westernYear, in: String(prefix).components(separatedBy: ".").last ?? "").isEmpty
                && matches(trailingWesternDate, in: suffix).isEmpty) else { return false }
        let before = simplified(String(prefix.suffix(72)))
        let after = simplified(suffix)
        let planned = !ReadingCalendarFormContext.matches(scheduledPrefix, in: before).isEmpty
        if role == .agreement {
            return planned && !matches(designatedDate, in: title).isEmpty
        }
        return !planned && matches(attachedLaterEvent, in: after).isEmpty
            && (before + after).unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }

    static func recordedMonthDay(_ extent: TemporalExtent, in sources: [Evidence]) -> (text: String, source: Evidence)? {
        guard extent.isInferredDate, extent.kind == .point, extent.end == nil,
              let date = extent.start, let month = date.month else { return nil }
        let time = joiningHanLineWraps(extent.sourceText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !time.isEmpty, time.count <= 160, matches(yearWord, in: time).isEmpty else { return nil }
        let range = NSRange(time.startIndex..., in: time)
        let east = monthDay.matches(in: time, range: range)
        let west = englishMonthDay.matches(in: time, range: range)
        guard east.count + west.count == 1, let hit = east.first ?? west.first, let whole = Range(hit.range, in: time) else { return nil }
        func field(_ index: Int) -> String? { Range(hit.range(at: index), in: time).map { String(time[$0]) } }
        let english = !west.isEmpty
        if english {
            // Match the literal month and day while keeping whatever calendar
            // the verified record uses. This is no date or calendar conversion.
            guard ReadingCalendarFormContext.matches(westernYear, in: time).isEmpty,
                  let name = field(1) ?? field(4), let day = (field(2) ?? field(3)).flatMap(Int.init),
                  date.day == day, englishMonths.indices.contains(month - 1), englishMonths[month - 1].hasPrefix(name.lowercased()),
                  ReadingCalendarFormContext.matches(trailingWesternDate, in: String(time[whole.upperBound...])).isEmpty else { return nil }
        } else {
            guard field(1).flatMap(calendarNumber) == month, field(3).flatMap(calendarNumber) == date.day else { return nil }
        }
        let text = String(time[whole]).trimmingCharacters(in: .whitespaces)
        guard ReadingCalendarFormContext.matches(rangeContinuation, in: String(time[whole.upperBound...])).isEmpty else { return nil }
        guard let source = sources.first(where: { source in
            let quote = joiningHanLineWraps(source.quote)
            guard let literal = quote.range(of: time, options: .literal),
                  quote[literal.upperBound...].range(of: time, options: .literal) == nil else { return false }
            let prefix = quote[..<literal.lowerBound].split(omittingEmptySubsequences: false, whereSeparator: { "，,。.；;！？!?\n".contains($0) }).last ?? ""
            guard matches(yearWord, in: String(prefix)).isEmpty else { return false }
            let following = String(quote[literal.upperBound...].prefix(24))
            if english, !(ReadingCalendarFormContext.matches(westernYear, in: String(prefix)).isEmpty
                && ReadingCalendarFormContext.matches(trailingWesternDate, in: following).isEmpty) { return false }
            return ReadingCalendarFormContext.matches(rangeContinuation, in: following).isEmpty
        }) else { return nil }
        return (text, source)
    }

    static func calendarNumber(_ value: String) -> Int? {
        let cleaned = value.hasPrefix("初") ? String(value.dropFirst()) : value
        if let number = Int(cleaned) { return number }
        if cleaned == "正" || cleaned == "元" { return 1 }
        if cleaned == "冬" { return 11 }
        if ["臘", "腊"].contains(cleaned) { return 12 }
        let symbols = Array("〇一二三四五六七八九")
        func digitValue(_ symbol: Character) -> Int? {
            if symbol == "零" { return 0 }
            if symbol == "两" || symbol == "兩" { return 2 }
            return symbols.firstIndex(of: symbol)
        }
        let digits = cleaned.compactMap(digitValue)
        if !digits.isEmpty, digits.count == cleaned.count { return digits.reduce(0) { $0 * 10 + $1 } }
        var total = 0, digit = 0
        for symbol in cleaned {
            if let value = digitValue(symbol) { digit = value }
            else if symbol == "十" { total += max(digit, 1) * 10; digit = 0 }
            else if symbol == "廿" { total += 20 }
            else if symbol == "卅" { total += 30 }
            else { return nil }
        }
        return total + digit
    }

    static func agreementSource(_ extent: TemporalExtent, title: String, in sources: [Evidence]) -> Evidence? {
        guard extent.hasCalendarDate,
              !matches(designatedDate, in: title).isEmpty else { return nil }
        let partial = extent.isInferredDate ? recordedMonthDay(extent, in: sources) : nil
        guard extent.assertion == .explicit || partial != nil else { return nil }
        let time = joiningHanLineWraps(extent.sourceText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !time.isEmpty, time.count <= 400 else { return nil }
        let era = simplified(extent.calendar ?? "")
        return sources.first { source in
            if let partial, source != partial.source,
               recordedMonthDay(extent, in: [source]) == nil { return false }
            let literal = joiningHanLineWraps(source.quote)
            guard let match = literal.range(of: time, options: .literal),
                  literal[match.upperBound...].range(of: time, options: .literal) == nil else { return false }
            let text = simplified(String(literal[..<match.lowerBound].suffix(72)) + time)
            guard text.hasSuffix(simplified(time)) else { return false }
            let dateStart = text.index(text.endIndex, offsetBy: -simplified(time).count)
            let dates = ReadingCalendarFormContext.matches(calendarWord, in: text) + ReadingCalendarFormContext.matches(englishMonthDay, in: text)
            return dates.contains { date in
                guard date.lowerBound >= dateStart else { return false }
                var before = String(text[..<date.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !era.isEmpty, before.hasSuffix(era) { before.removeLast(era.count) }
                return !ReadingCalendarFormContext.matches(scheduledPrefix, in: before).isEmpty
            }
        }
    }

    private static func simplified(_ text: String) -> String {
        text.applyingTransform(StringTransform(rawValue: "Traditional-Simplified"), reverse: false) ?? text
    }

    private static func matches(_ pattern: NSRegularExpression, in text: String) -> [Range<String.Index>] {
        ReadingCalendarFormContext.matches(pattern, in: simplified(text))
    }

    private static func joiningHanLineWraps(_ text: String) -> String {
        hanLineWrap.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: "")
    }

    private func witnessProblem(_ witness: Finding.Witness?, claim: Claim, catalog: EvidenceCatalog) -> String? {
        let missing = "复核未找到包含该动作及其日期的逐字事件原文。"
        guard let witness, witness.clause.count <= 300, witness.dateText.count <= 80,
              catalog.identifiers(for: claim.eventSources).contains(witness.source),
              let source = catalog.sources[witness.source] else { return missing }
        // Compare text across single CJK PDF wraps. The original excerpts and
        // persisted source anchors continue to use exact source bytes.
        let quote = Self.joiningHanLineWraps(source.quote)
        let reportedClause = Self.joiningHanLineWraps(witness.clause)
        let reportedDate = Self.joiningHanLineWraps(witness.dateText)
        guard SourceTextLiteral.contains(reportedClause, in: quote),
              SourceTextLiteral.contains(reportedDate, in: reportedClause),
              let clause = quote.range(of: reportedClause, options: .literal),
              let date = quote[clause].range(of: reportedDate, options: .literal) else {
            return missing
        }
        let dateText = Self.simplified(reportedDate).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dateText.isEmpty, ReadingCalendarFormContext.matches(Self.relativeOnly, in: dateText).isEmpty else {
            return "这处原文时间词依赖上下文，无法作为直接记载的日期。"
        }
        if witness.role == .agreement {
            return ReadingCalendarFormContext.matches(Self.designatedDate, in: Self.simplified(claim.event)).isEmpty
                ? "当前记录描述的是事件发生，复核引文给出的是约期。" : nil
        }
        // Check before the literal date in the admitted passage as well as inside
        // the quoted clause. A shortened quote must not lose a scheduling verb.
        let prefix = String(quote[..<date.lowerBound].suffix(48))
        let remaining = String(quote[date.upperBound..<clause.upperBound])
        let before = Self.simplified(prefix), after = Self.simplified(remaining)
        if !ReadingCalendarFormContext.matches(Self.scheduledPrefix, in: before).isEmpty ||
            !ReadingCalendarFormContext.matches(Self.attachedLaterEvent, in: after).isEmpty {
            return "引文中的日历日期属于约期或前一动作，实际发生时间需要另有依据。"
        }
        return nil
    }

    func findings(_ response: ProviderClient.Result) throws -> [String: Finding] {
        struct Verdict: Decodable { let results: [Finding] }
        guard response.finishReason == "stop", response.message.tool_calls?.isEmpty != false,
              response.message.refusal?.isEmpty != false, let body = response.message.content,
              body.utf8.count <= 16_000 else { throw ReadingError.invalid("日期复核未返回完整结果。") }
        let result = try JSONDecoder().decode(Verdict.self, from: Data(body.utf8))
        let keys = result.results.map(\.key)
        guard keys.count == claims.count, Set(keys) == Set(claims.map(\.key)) else {
            throw ReadingError.invalid("日期复核没有逐项返回。")
        }
        let indexed = Dictionary(uniqueKeysWithValues: result.results.map { ($0.key, $0) })
        let catalog = EvidenceCatalog(claims: claims)
        return Dictionary(claims.compactMap { claim -> (String, Finding)? in
            guard var finding = indexed[claim.key] else { return nil }
            if finding.status == .supported, let problem = witnessProblem(finding.witness, claim: claim, catalog: catalog) {
                finding.status = .unsupported
                finding.fields = ["assertion"]
                finding.reason = problem + "按约定或相对时间推出的日期，补发生依据并标为推测，填写推测理由。有实际日期原文时，附上与动作直接相连的出处。"
            }
            return (claim.fingerprint, finding)
        }, uniquingKeysWith: { first, _ in first })
    }

    func issues(_ response: ProviderClient.Result) throws -> [[String: Any]] {
        try issues(for: findings(response))
    }

    func reviewItems(for findings: [String: Finding], in book: BookProject) -> [AICalendarReviewItem] {
        let catalog = EvidenceCatalog(claims: claims)
        func excerpt(_ passage: Finding.Passage?, from admitted: [Evidence]) -> Evidence? {
            guard let passage, (1...160).contains(passage.clause.count), catalog.identifiers(for: admitted).contains(passage.source),
                  let source = catalog.sources[passage.source],
                  let exact = ReadingReviewQuote.resolve(passage.clause, fragments: [source.quote]),
                  (try? ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: source.unitID, quote: exact, in: book)) != nil else { return nil }
            return Evidence(unitID: source.unitID, quote: exact)
        }
        func prefer(_ passage: Evidence, in admitted: [Evidence]) -> [Evidence] {
            [passage] + admitted.filter { $0.unitID != passage.unitID || !SourceTextLiteral.contains(passage.quote, in: $0.quote) }
        }
        return claims.prefix(AICalendarReviewItem.maximumPerRequest).compactMap { claim in
            guard let finding = findings[claim.fingerprint] else { return nil }
            let decision: AICalendarReviewItem.Decision
            var eventSources = claim.eventSources
            var dateSources = claim.dateSources
            switch finding.status {
            case .supported:
                decision = finding.witness?.role == .agreement ? .recordedAgreement : .recordedDate
                if let witness = finding.witness, let source = catalog.sources[witness.source] {
                    let literal = ReadingReviewQuote.resolve(witness.clause, fragments: [source.quote]) ?? source.quote
                    eventSources = [Evidence(unitID: source.unitID, quote: literal)]
                }
            case .inferredOnly:
                decision = finding.approvesBoundsOnly ? .inferredDate : .needsCorrection
                if let actual = excerpt(finding.eventPassage, from: eventSources) {
                    eventSources = prefer(actual, in: eventSources)
                }
                if let premise = excerpt(finding.datePassage, from: dateSources) {
                    dateSources = prefer(premise, in: dateSources)
                }
            case .calendarMismatch: decision = .needsCorrection
            case .unsupported: decision = .insufficientEvidence
            }
            let selections = eventSources.prefix(2).map { ($0, AICalendarReviewItem.Source.Role.event) }
                + dateSources.prefix(3).map { ($0, AICalendarReviewItem.Source.Role.date) }
            var sources: [AICalendarReviewItem.Source] = []
            for (proof, role) in selections {
                let anchor = try? ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: proof.unitID, quote: proof.quote, in: book)
                sources.append(.init(unitID: proof.unitID, role: role, anchor: anchor))
            }
            let selected = AICalendarReviewItem.distinctSourceIndices(in: sources, decision: decision).prefix(4).map { sources[$0] }
            let row = AICalendarReviewItem(id: claim.key, eventID: claim.eventID, title: claim.event, date: claim.date,
                decision: decision, reason: String(finding.reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400)), sources: selected)
            return row.isValid ? row : nil
        }
    }

    private func issues(for findings: [String: Finding], accepting correction: (Claim) -> Bool = { _ in false }) -> [[String: Any]] {
        let verified = claims.filter { claim in
            if correction(claim) { return true }
            guard let verdict = findings[claim.fingerprint] else { return false }
            return verdict.status == .supported || (verdict.approvesBoundsOnly && claim.assertion == .inferred)
        }.map(\.path)
        let fields: Set<String> = ["calendar", "endCalendar", "start", "end", "start.year", "start.month", "start.day",
            "end.year", "end.month", "end.day", "precision", "kind", "sourceText", "sourceAnchorIDs", "assertion"]
        return claims.flatMap { claim -> [[String: Any]] in
            guard !correction(claim), let finding = findings[claim.fingerprint] else { return [] }
            let targets: [String], kind: String, repair: String
            let specified = (finding.fields ?? (finding.field.map { [$0] } ?? [])).filter(fields.contains)
            switch finding.status {
            case .supported: return []
            case .inferredOnly where finding.approvesBoundsOnly:
                if claim.assertion == .inferred { return [] }
                targets = ["assertion", "explanation"]
                kind = "calendar_evidence"; repair = "沿用已核对的纪年、界限与精度，把依据改为推测并填入理由。"
            case .calendarMismatch:
                targets = specified.isEmpty ? ["calendar", "start.year"] + (claim.endCalendar == nil && claim.end != nil ? ["end.year"] : []) : specified
                kind = "calendar_source_mismatch"; repair = "分别核对受影响边界的年号与数值。"
            case .unsupported, .inferredOnly:
                targets = specified.isEmpty ? [""] : specified
                kind = "calendar_evidence"; repair = "依据已读原文只修正所列字段。证据不足的日期可留待核。"
            }
            var seen = Set<String>()
            return targets.filter { seen.insert($0).inserted }.map { field in
                let path = field == "sourceAnchorIDs" ? String(claim.path.dropLast("/extent".count)) + "/sourceAnchorIDs"
                    : claim.path + (field.isEmpty ? "" : "/" + field.replacingOccurrences(of: ".", with: "/"))
                var issue: [String: Any] = ["path": path, "pathBase": "tool_arguments", "kind": kind,
                    "reason": String(finding.reason.prefix(180)) + repair]
                if !verified.isEmpty { issue["verifiedDatePaths"] = Array(verified.prefix(24)) }
                if finding.approvesBoundsOnly {
                    let value = field == "assertion" ? "inferred" : finding.approvedExplanation
                    if let value { issue["suggestedEdit"] = ["operation": "set", "path": path, "value": value] }
                }
                return issue
            }
        }
    }

    var unavailableIssues: [[String: Any]] {
        claims.map { ["path": $0.path, "pathBase": "tool_arguments", "kind": "calendar_review_pending",
            "reason": "具体日期尚未完成独立核对。可只提交其他已核资料，或在本次范围继续核对此项。"] }
    }
}

extension TemporalDatePresentation {
    /// A stored calendar extent states precision. Its admitted source can
    /// additionally show that the date was scheduled for this event.
    public static func agreementSource(_ extent: TemporalExtent, title: String, in sources: [Evidence]) -> Evidence? {
        ReadingCalendarWriteReview.agreementSource(extent, title: title, in: sources)
    }

    /// Month/day is still quoted in its original calendar; a sexagenary day
    /// remains a quotation and does not become a numeric day on the axis.
    public static func recordedMonthDay(_ extent: TemporalExtent, in sources: [Evidence]) -> (text: String, inferredYear: String, source: Evidence)? {
        guard let match = ReadingCalendarWriteReview.recordedMonthDay(extent, in: sources),
              let calendar = extent.calendar, let year = extent.start?.year else { return nil }
        return (match.text, calendarLabel(.init(calendar: calendar, start: .init(year: year), precision: .year)), match.source)
    }
}

extension ReadingQuerySession {
    func calendarWriteReview(in data: Data) throws -> ReadingCalendarWriteReview? {
        let batch = try ReadingProposalTools.decode(name: "knowledge_changes_propose", arguments: data)
        guard let project, let knowledge = batch.knowledge, let proposed = knowledge.eventMetadata, !proposed.isEmpty else { return nil }
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let prefix = root?["batch"] == nil ? "" : "/batch/knowledge"
        let stored = Dictionary(project.temporalKnowledge?.eventMetadata.map { ($0.eventID, $0) } ?? [], uniquingKeysWith: { first, _ in first })
        let existingEvents = Dictionary(project.events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let events = Dictionary((knowledge.events ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let saved = (project.temporalKnowledge?.anchors ?? []) + (project.readingExperience?.anchors ?? [])
        var anchors = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let requestedAnchors = Set(proposed.filter { $0.calendarOrRecordedExtent?.hasCalendarDate == true }
            .flatMap { $0.dateReviewAnchorIDs })
        for draft in (knowledge.anchors ?? []) where requestedAnchors.contains(draft.clientID) && anchors[draft.clientID] == nil {
            anchors[draft.clientID] = try ReadingExperienceRuntime.createAnchor(sourceHash: project.sourceHash,
                unitID: draft.unitID, quote: draft.quote, prefix: draft.prefix ?? "", suffix: draft.suffix ?? "", in: project)
        }
        let admitsAnchor = try snapshot.anchorAdmitter(in: project)
        func proof(_ values: [Evidence], near phrase: String = "") -> [Evidence] {
            values.filter { value in
                snapshot.admits(value) && sourceExcerpts.contains { $0.0 == value.unitID && SourceTextLiteral.contains(value.quote, in: $0.1) }
            }.prefix(5).map { value in
                guard value.quote.count > 900, !phrase.isEmpty,
                      let match = value.quote.range(of: phrase, options: .literal) else {
                    return Evidence(unitID: value.unitID, quote: String(value.quote.prefix(900)))
                }
                let lower = value.quote.index(match.lowerBound, offsetBy: -210, limitedBy: value.quote.startIndex) ?? value.quote.startIndex
                return Evidence(unitID: value.unitID, quote: String(value.quote[lower...].prefix(900)))
            }
        }
        struct Basis: Encodable {
            let eventID: String
            let event: String
            var extent: TemporalExtent
            let anchorIDs: [String]
            let dateSources: [Evidence]
            let eventSources: [Evidence]
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func basis(_ metadata: EventTemporalMetadata, extent: TemporalExtent, event: KnowledgeEvent) -> Basis {
            let admitted = metadata.dateReviewAnchorIDs.compactMap { anchors[$0] }.filter(admitsAnchor)
            var extent = extent
            extent.sourceText = ReadingTemporalSourceText.canonical(extent.sourceText, anchors: admitted)
            let excerpts = proof(admitted.map { Evidence(unitID: $0.unitID, quote: $0.quote) }, near: extent.sourceText)
            return .init(eventID: event.id, event: String(event.name.prefix(120)), extent: extent, anchorIDs: admitted.map(\.id).sorted(),
                dateSources: excerpts, eventSources: proof(event.evidence, near: extent.sourceText))
        }
        var savedDates: [AICalendarDateReuse] = []
        let claims = try proposed.enumerated().compactMap { index, value -> ReadingCalendarWriteReview.Claim? in
            guard let extent = value.calendarOrRecordedExtent, extent.hasCalendarDate,
                  let event = events[value.eventID] ?? existingEvents[value.eventID] else { return nil }
            let input = basis(value, extent: extent, event: event)
            let bytes = try encoder.encode(input)
            let date = TemporalDatePresentation.calendarLabel(extent)
            if let prior = stored[value.eventID], let recorded = prior.calendarOrRecordedExtent, recorded.hasCalendarDate,
               let savedEvent = existingEvents[value.eventID],
               try encoder.encode(basis(prior, extent: recorded, event: savedEvent)) == bytes {
                let item = AICalendarDateReuse(eventID: event.id, title: input.event, date: date, basis: .saved)
                if item.isValid, !input.anchorIDs.isEmpty { savedDates.append(item) }
                return nil
            }
            var classification = input
            classification.extent.assertion = nil
            classification.extent.explanation = nil
            let classificationBasis = try BookImporter.sha256(encoder.encode(classification))
            return .init(key: "date-\(index)", fingerprint: try BookImporter.sha256(bytes), classificationBasis: classificationBasis,
                eventID: event.id, date: date, event: input.event, start: extent.start, end: extent.end,
                calendar: extent.calendar, endCalendar: extent.endCalendar, precision: extent.precision, kind: extent.kind,
                assertion: extent.assertion, uncertainty: extent.uncertainty, explanation: extent.explanation,
                sourceText: String(input.extent.sourceText.prefix(300)),
                dateSources: input.dateSources, eventSources: input.eventSources,
                path: prefix + "/eventMetadata/\(index)" + (value.extent?.hasCalendarDate == true ? "/extent" : "/inferredDate/extent"))
        }
        return claims.isEmpty && savedDates.isEmpty ? nil : .init(claims: claims, savedDates: savedDates)
    }
}

private extension EventTemporalMetadata {
    var dateReviewAnchorIDs: [String] {
        extent?.hasCalendarDate == true ? sourceAnchorIDs : inferredDate?.sourceAnchorIDs ?? sourceAnchorIDs
    }
}
