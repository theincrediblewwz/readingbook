import Foundation
import XCTest
@testable import ReadingCore

final class TemporalDatePresentationTests: XCTestCase {
    func testRecordedDayKeepsItsOwnEvidenceAndUsesOriginalOrderForDateNavigation() throws {
        let heading = SourceUnit(id: "heading", order: 8, chapter: "航记", page: 8, text: "Sept. 12th. At dawn the survey resumed.")
        let action = SourceUnit(id: "action", order: 9, chapter: "航记", page: 9, text: "We marked the channel with a line of buoys.")
        var book = BookProject(title: "航记", originalName: "log.txt", sourceHash: "log", units: [heading, action])
        let proofs = try book.units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: $0.id, quote: $0.text, in: book) }
        book.events = [.init(id: "survey", name: "标出航道", evidence: [.init(unitID: action.id, quote: action.text)])]
        let narrative = TemporalExtent(precision: .narrative, uncertainty: .exact, narrativeStart: action.order,
            assertion: .explicit, narrativeDomain: "source-order")
        book.temporalKnowledge = .init(anchors: proofs, eventMetadata: [.init(eventID: "survey", extent: narrative,
            sourceAnchorIDs: [proofs[1].id], assertion: .explicit,
            recordedDay: .init(text: "Sept. 12th", sourceAnchorID: proofs[0].id, role: .occurrence))])
        XCTAssertNoThrow(try TemporalKnowledgeRuntime.validateStoredState(in: book))
        let decoded = try JSONDecoder().decode(BookProject.self, from: JSONEncoder().encode(book))
        XCTAssertEqual(decoded.temporalKnowledge?.eventMetadata.first?.extent, narrative)
        let event = try XCTUnwrap(TemporalKnowledgeRuntime.events(in: decoded, boundary: .all).first)
        XCTAssertEqual(event.extent.precision, .monthDay)
        XCTAssertFalse(event.extent.hasCalendarDate)
        XCTAssertEqual(event.sourceExtent?.narrativeStart, action.order)
        XCTAssertEqual(TemporalDatePresentation.summary(event.extent), "原文月日 · Sept. 12th · 年份未记")
        let hidden = try XCTUnwrap(TemporalKnowledgeRuntime.events(in: decoded, boundary: .init(allowedUnitIDs: [action.id])).first)
        XCTAssertNil(hidden.metadata?.recordedDay)
        XCTAssertEqual(hidden.extent, narrative)
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: decoded)
        let plan = try ReadingEventPresentationPlan.resolve(eventID: "survey", in: decoded, snapshot: snapshot, timelineOnly: true, focusDate: true)
        XCTAssertEqual(plan.window.axis, "narrative-domain:source-order")
        XCTAssertEqual(plan.window.cursor, Double(action.order))
        XCTAssertTrue(plan.sourceUnitIDs.contains(heading.id))
    }

    func testRecordedMonthDayRequiresTheWholeLiteralAndDistinguishesAgreement() {
        func accepts(_ label: String, _ quote: String, title: String = "返航", role: RecordedEventDay.Role = .occurrence) -> Bool {
            ReadingCalendarWriteReview.acceptsRecordedDay(label, role: role, title: title, quote: quote)
        }
        XCTAssertTrue(accepts("二月庚午日", "二月庚午日，舟出港。"))
        XCTAssertTrue(accepts("8th of January", "On the 8th of January we reached the coast."))
        XCTAssertFalse(accepts("June 1", "June 12. The expedition returned."))
        XCTAssertFalse(accepts("三月", "三月後仍未回航。"))
        XCTAssertFalse(accepts("三月初七", "建興元年三月初七，舟出港。"))
        XCTAssertFalse(accepts("June 12", "We arrived on June 12, 1890."))
        XCTAssertFalse(accepts("二月十二日", "兩人約於二月十二日出航，至期乃出。"))
        XCTAssertTrue(accepts("二月十二日", "兩人約於二月十二日出航。", title: "約定出航日", role: .agreement))
        XCTAssertFalse(accepts("二月十二日", "兩人約於二月十二日出航。", role: .agreement))
        let longPage = String(repeating: "We waited for calmer water.\n", count: 20)
        let entry = "Sept. 12th. The pilot reached the harbour."
        XCTAssertEqual(ReadingCalendarWriteReview.recordedDayProof("Sept. 12th.", role: .occurrence, title: "抵达", quote: longPage + entry)?.text, "Sept. 12th")
        XCTAssertNil(ReadingCalendarWriteReview.recordedDayProof("Sept. 12th", role: .occurrence, title: "抵达", quote: longPage + entry + "\n" + entry))
    }

    func testRecordedDayWithInferredOccurrenceKeepsAnOlderDateLinkAndAStableRecordVersion() throws {
        let heading = SourceUnit(id: "heading", order: 8, chapter: "船日志", page: 8, text: "October 14. At dawn repairs resumed.")
        let action = SourceUnit(id: "action", order: 9, chapter: "船日志", page: 9, text: "We replaced the rudder after lunch.")
        var book = BookProject(title: "船日志", originalName: "log.txt", sourceHash: "log", units: [heading, action])
        let proofs = try book.units.map { try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: $0.id, quote: $0.text, in: book) }
        book.events = [.init(id: "repair", name: "换舵", evidence: [.init(unitID: action.id, quote: action.text)])]
        let literal = RecordedEventDay(text: "October 14", sourceAnchorID: proofs[0].id, role: .occurrence)
        let explanation = "这一动作仍在同一日的叙述之内。"
        book.temporalKnowledge = .init(anchors: proofs, eventMetadata: [
            .init(eventID: "repair", sourceAnchorIDs: [proofs[1].id], assertion: .inferred, explanation: explanation, recordedDay: literal)
        ])
        let event = try XCTUnwrap(TemporalKnowledgeRuntime.events(in: book, boundary: .all).first)
        XCTAssertEqual(event.object.temporalExtent, event.extent)
        XCTAssertFalse(event.extent.hasCalendarDate)
        XCTAssertEqual(TemporalDatePresentation.readerExplanation(event.extent), explanation)
        var previousObject = event.object
        previousObject.temporalExtent = literal.extent
        previousObject.version = ""
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(event.object.version, try BookImporter.sha256(encoder.encode(previousObject)))
        let snapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: book)
        let plan = try ReadingEventPresentationPlan.resolve(eventID: "repair", in: book, snapshot: snapshot, timelineOnly: true, focusDate: true)
        XCTAssertEqual(plan.dateLabel, "从原文上下文推测在October 14 · 年份未记")
        XCTAssertTrue(plan.acceptsSavedDateLabel("原文月日 · October 14 · 年份未记"))
        XCTAssertFalse(plan.acceptsSavedDateLabel("原文月日 · October 15 · 年份未记"))
        XCTAssertEqual(plan.window.axis, "narrative-domain:source-order")
    }

    func testAgreementRequiresTheStoredDateAndItsSchedulingClause() throws {
        let title = "孔明擬定出師日期"
        let scheduled = Evidence(unitID: "one", quote: "又檄李嚴等守川口。選定建\n興五年春三月丙寅日，出師伐魏。")
        let sameMonth = Evidence(unitID: "two", quote: "至建興五年春三月丙寅日，孔明出師。")
        var date = TemporalExtent(sourceText: "建興五年春三月丙寅日", calendar: "建興", start: .init(year: 5, month: 3),
            precision: .month, uncertainty: .exact, assertion: .explicit)
        XCTAssertEqual(TemporalDatePresentation.agreementSource(date, title: title, in: [sameMonth, scheduled]), scheduled)
        XCTAssertNil(TemporalDatePresentation.agreementSource(date, title: title, in: [sameMonth]))
        XCTAssertNil(TemporalDatePresentation.agreementSource(date, title: "实際出師", in: [scheduled]))
        date.assertion = .inferred
        XCTAssertNil(TemporalDatePresentation.agreementSource(date, title: title, in: [scheduled]))
        date.assertion = .explicit
        date.sourceText = "至期"
        XCTAssertNil(TemporalDatePresentation.agreementSource(date, title: title,
            in: [.init(unitID: "one", quote: "已擇於四月出師。至期便作罷。")]))
    }

    func testOriginalMonthDayAndInferredYearUseTheCurrentEventWitness() throws {
        let source = Evidence(unitID: "act", quote: "前文議定。至八月戊\n申日，行人渡河。")
        let plan = Evidence(unitID: "plan", quote: "私書中約於八月十二日到達。")
        let other = Evidence(unitID: "unrelated", quote: "至景和二年八月戊申日，行人渡河。")
        var date = TemporalExtent(sourceText: "至八月戊申日", calendar: "景和", start: .init(year: 2, month: 8),
            precision: .month, uncertainty: .exact, assertion: .inferred)
        XCTAssertEqual(TemporalDatePresentation.recordedMonthDay(date, in: [plan, source])?.text, "八月戊申日")
        XCTAssertEqual(TemporalDatePresentation.recordedMonthDay(date, in: [source])?.inferredYear, "景和2年")
        XCTAssertEqual(TemporalDatePresentation.recordedMonthDay(date, in: [source])?.source, source)
        XCTAssertNil(TemporalDatePresentation.agreementSource(date, title: "渡河", in: [source]))
        XCTAssertNil(TemporalDatePresentation.recordedMonthDay(date, in: [plan]))
        date.sourceText = "八月戊申日"
        XCTAssertNil(TemporalDatePresentation.recordedMonthDay(date, in: [other]))
        date.start?.month = 9
        XCTAssertNil(TemporalDatePresentation.recordedMonthDay(date, in: [source]))
        date.sourceText = "書中約於八月十二日"
        date.start = .init(year: 2, month: 8, day: 12)
        date.precision = .day
        XCTAssertEqual(TemporalDatePresentation.recordedMonthDay(date, in: [plan])?.text, "八月十二日")
        XCTAssertEqual(TemporalDatePresentation.agreementSource(date, title: "私書約八月十二日到達", in: [plan]), plan)
        XCTAssertNil(TemporalDatePresentation.agreementSource(date, title: "行人實際到達", in: [plan]))
        let differentEra = Evidence(unitID: "journal", quote: "到站後再記。4月18日到達港口。")
        date.calendar = "開泰"
        date.start = .init(year: 3, month: 4, day: 18)
        date.sourceText = "4月18日"
        XCTAssertEqual(TemporalDatePresentation.recordedMonthDay(date, in: [differentEra])?.text, "4月18日")
        XCTAssertEqual(TemporalDatePresentation.recordedMonthDay(date, in: [differentEra])?.inferredYear, "開泰3年")
        date.sourceText = "4月18日到20日"
        XCTAssertNil(TemporalDatePresentation.recordedMonthDay(date, in: [.init(unitID: "journal", quote: "4月18日到20日到達。")]))
    }

    func testFinalDateCorrectionRetainsSupportedRangesOtherParagraphsAndReceipt() throws {
        let saved = [["title": "启行", "dateStatus": "source_order_only"],
                     ["title": "返京", "dateStatus": "inferred", "date": "景和2年9月—10月"]]
        let reply = try XCTUnwrap(ReadingSavedDateReply(rows: saved, excerpts: ["其役自五月至六月。"]))
        let paragraphs = ["原文明写这场战事从五月至六月。", "启行很可能在**七月至八月初**。", "返京推测为九月到十月。"]
        let issues = reply.issues(in: paragraphs)
        XCTAssertEqual(issues.map(\.index), [1])
        XCTAssertEqual(issues.first?.ranges, ["七月至八月初"])
        XCTAssertNil(reply.applying([.init(index: 1, text: "启行在七月至八月初。")], to: paragraphs, issues: issues))
        let patched = try XCTUnwrap(reply.applying([.init(index: 1, text: "启行的具体日期待考。")], to: paragraphs, issues: issues))
        XCTAssertTrue(patched.hasPrefix(paragraphs[0]))
        XCTAssertTrue(patched.hasSuffix(paragraphs[2]))
        XCTAssertTrue(reply.fallback(paragraphs: paragraphs, issues: issues).contains("「启行」只记录了原文先后"))
        XCTAssertFalse(reply.fallback(paragraphs: paragraphs, issues: issues).contains("八月初"))
        XCTAssertNil(ReadingSavedDateReply(rows: [saved[1]], excerpts: []))
    }

    func testDateReplyChecksOtherCalendarRangesWithoutKnowingTheEventNames() throws {
        let rows = [["title": "第一次航行", "dateStatus": "source_order_only"],
                    ["title": "第二次航行", "dateStatus": "inferred", "date": "明道2年4月21日—4月23日"]]
        let reply = try XCTUnwrap(ReadingSavedDateReply(rows: rows, excerpts: ["五日至七日風雨甚。"]))
        let paragraphs = ["书里写五日到七日风雨很大。", "那次返航约在2019至2021年。", "再航可能在四月二十一日到四月二十三日。"]
        XCTAssertEqual(reply.issues(in: paragraphs).map(\.index), [1])
        XCTAssertEqual(reply.issues(in: paragraphs).first?.ranges, ["2019至2021年"])
    }

    func testEnglishOriginalDateKeepsOnlyAttestedMonthDayApartFromTheInferredYear() throws {
        let source = Evidence(unitID: "voyage", quote: "We left on December 27, 1847. On the 8th of January we reached the coast.")
        let elsewhere = Evidence(unitID: "journal", quote: "The meeting was scheduled for Sept. 12th, 1872.")
        var date = TemporalExtent(sourceText: "the 8th of January", calendar: "gregorian", start: .init(year: 1848, month: 1, day: 8),
            precision: .day, uncertainty: .exact, assertion: .inferred)
        XCTAssertEqual(TemporalDatePresentation.recordedMonthDay(date, in: [source])?.text, "8th of January")
        XCTAssertEqual(TemporalDatePresentation.recordedMonthDay(date, in: [source])?.inferredYear, "公历1848年")
        date.calendar = "公元"
        XCTAssertEqual(TemporalDatePresentation.recordedMonthDay(date, in: [source])?.inferredYear, "公元1848年")
        date.sourceText = "Sept. 12th"
        date.start = .init(year: 1872, month: 9, day: 12)
        XCTAssertNil(TemporalDatePresentation.recordedMonthDay(date, in: [elsewhere]))
        let opening = Evidence(unitID: "memoir", quote: "Sept. 12th we reached the harbour.")
        XCTAssertEqual(TemporalDatePresentation.recordedMonthDay(date, in: [opening])?.text, "Sept. 12th")
        XCTAssertNil(TemporalDatePresentation.recordedMonthDay(date, in: [.init(unitID: "memoir", quote: "Sept. 12th–14th we stayed.")]))
    }

    func testCrossEraRangeKeepsBothPrecisionsAndRequiresAllPremises() throws {
        let before = SourceUnit(id: "before", order: 10, chapter: "前", page: 10, text: "時景和三年四月二十四日，君薨。")
        let event = SourceUnit(id: "event", order: 11, chapter: "後", page: 11, text: "乃立嗣君，改元承平。")
        let after = SourceUnit(id: "after", order: 12, chapter: "後", page: 12, text: "承平元年秋八月，詔頒天下。")
        var book = BookProject(title: "本紀", originalName: "book.txt", sourceHash: "test", units: [before, event, after])
        let anchors = try book.units.map {
            try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: $0.id, quote: $0.text, in: book)
        }
        let extent = TemporalExtent(sourceText: "景和三年四月二十四日", calendar: "景和",
            start: .init(year: 3, month: 4, day: 24), end: .init(year: 1, month: 8), precision: .day,
            uncertainty: .approximate, kind: .uncertainRange, assertion: .inferred,
            explanation: "先君薨後登位改元，到八月已頒詔。", endCalendar: "承平")
        XCTAssertNoThrow(try TemporalKnowledgeRuntime.validateInferredDate(extent))
        XCTAssertThrowsError(try TemporalKnowledgeRuntime.validateExtent(extent))
        var sameEra = extent
        sameEra.endCalendar = nil
        XCTAssertThrowsError(try TemporalKnowledgeRuntime.validateInferredDate(sameEra))
        let restored = try JSONDecoder().decode(TemporalExtent.self, from: JSONEncoder().encode(extent))
        XCTAssertEqual(restored, extent)
        XCTAssertEqual(TemporalDatePresentation.calendarLabel(extent), "景和3年4月24日 — 承平元年8月")
        let starts = TemporalAxis("calendar-day:景和")
        let ends = TemporalAxis("calendar-month:承平")
        XCTAssertNotNil(starts.boundaryCoordinate(for: extent))
        XCTAssertNotNil(ends.boundaryCoordinate(for: extent))
        XCTAssertNil(starts.value(extent))
        XCTAssertNil(ends.value(extent))
        XCTAssertTrue(TemporalAxis.available([extent]).contains("calendar-day:景和"))
        XCTAssertTrue(TemporalAxis.available([extent]).contains("calendar-month:承平"))
        XCTAssertFalse(TemporalAxis.available([extent]).contains("calendar-day:承平"))
        XCTAssertEqual(TemporalKnowledgeRuntime.match(extent, at: .date(.init(year: 3, month: 4, day: 23), calendar: "景和")), .outside)
        XCTAssertEqual(TemporalKnowledgeRuntime.match(extent, at: .date(.init(year: 1, month: 8), calendar: "承平")), .possible)
        XCTAssertEqual(TemporalKnowledgeRuntime.match(extent, within: .date(from: .init(year: 1, month: 9), to: nil, calendar: "承平")), .outside)
        XCTAssertEqual(TemporalKnowledgeRuntime.match(extent, at: .date(.init(year: 1), calendar: "其他纪年")), .unknown)
        let record = KnowledgeEvent(id: "accession", name: "立嗣", evidence: [.init(unitID: event.id, quote: event.text)])
        book.events = [record]
        book.temporalKnowledge = .init(anchors: anchors, eventMetadata: [.init(eventID: record.id, sourceAnchorIDs: [anchors[1].id],
            assertion: .explicit, inferredDate: .init(extent: extent, sourceAnchorIDs: anchors.map(\.id)))])
        let full = try XCTUnwrap(TemporalKnowledgeRuntime.events(in: book, boundary: .all).first)
        XCTAssertEqual(full.extent, extent)
        let scoped = try XCTUnwrap(TemporalKnowledgeRuntime.events(in: book, boundary: .init(allowedUnitIDs: [before.id, event.id])).first)
        XCTAssertNil(scoped.metadata?.inferredDate)
        XCTAssertEqual(scoped.object.id, record.id)
    }

    func testNamedCalendarMonthSpacingKeepsStoredCoordinatesAndObservedExtraMonths() throws {
        let axis = TemporalAxis("calendar-month:建安")
        let july = try XCTUnwrap(axis.coordinate(for: .init(year: 24, month: 7)))
        let december = try XCTUnwrap(axis.coordinate(for: .init(year: 24, month: 12)))
        let january = try XCTUnwrap(axis.coordinate(for: .init(year: 25, month: 1)))
        let spacing = try XCTUnwrap(axis.monthSpacing(for: []))
        XCTAssertEqual(january - december, 53)
        XCTAssertEqual(spacing.display(january) - spacing.display(december), 1)
        XCTAssertEqual(spacing.display(december) - spacing.display(july), 5)
        XCTAssertEqual(spacing.stored(spacing.display(january)), january)
        XCTAssertEqual(spacing.stored(spacing.display(july)), july)
        XCTAssertEqual(spacing.stored(spacing.display(0)), 0)
        XCTAssertTrue(abs(spacing.stored(spacing.display(-1)) + 1) < 0.00001)
        XCTAssertNil(TemporalAxis("calendar-month:gregorian").monthSpacing(for: []))

        let additional = TemporalExtent(calendar: "建安", start: .init(year: 24, month: 13), precision: .month)
        let extra = try XCTUnwrap(axis.value(additional))
        let withExtra = try XCTUnwrap(axis.monthSpacing(for: [additional]))
        XCTAssertEqual(withExtra.display(extra) - withExtra.display(december), 1)
        XCTAssertEqual(withExtra.display(january) - withExtra.display(extra), 1)
        XCTAssertEqual(withExtra.stored(withExtra.display(extra)), extra)
        XCTAssertEqual(axis.monthSpacing(for: [], including: [extra]), withExtra)
    }

    func testRegnalSpellingsShareOneAxisAndKeepEachRangesOriginalLabel() throws {
        let earlier = TemporalDate(year: 3, month: 4, day: 24)
        let later = TemporalDate(year: 1, month: 8)
        let first = TemporalExtent(sourceText: "章武三年四月二十四日", calendar: "章武", start: earlier, end: later, precision: .day,
            uncertainty: .approximate, kind: .uncertainRange, assertion: .inferred, explanation: "依原文先後。", endCalendar: "建興")
        var second = first
        second.endCalendar = "建兴"
        let axes = TemporalAxis.available([first, second])
        XCTAssertEqual(axes, ["calendar-day:章武", "calendar-month:建兴", "calendar-month:章武", "calendar:建兴", "calendar:章武"])
        let ending = TemporalAxis("calendar-month:建興")
        XCTAssertEqual(ending.id, "calendar-month:建兴")
        XCTAssertEqual(ending.boundaryCoordinate(for: first), ending.coordinate(for: later))
        XCTAssertEqual(ending.boundaryCoordinate(for: second), ending.coordinate(for: later))
        XCTAssertNil(ending.value(first))
        XCTAssertEqual(TemporalDatePresentation.crossEraLabels(first)?.latest, "建興元年8月")
        XCTAssertEqual(TemporalDatePresentation.crossEraLabels(second)?.latest, "建兴元年8月")
        XCTAssertEqual(TemporalKnowledgeRuntime.match(first, at: .date(later, calendar: "建兴")), .possible)
        XCTAssertEqual(TemporalKnowledgeRuntime.match(second, within: .date(from: .init(year: 1, month: 9), to: nil, calendar: "建興")), .outside)
        let wire = Data(#"{"at":{"calendar":"建興","year":1,"month":8},"fromDate":{"year":1,"month":8},"toDate":{"year":1,"month":8}}"#.utf8)
        XCTAssertEqual(try TemporalViewWindow(arguments: wire, availableAxes: axes).axis, ending.id)
        XCTAssertEqual(TemporalAxis("calendar-month:公曆").coordinate(for: .init(year: 2, month: 1)), 128)
        XCTAssertFalse(TemporalAxis.sameCalendar("公曆", "公历"))
        var invalid = second
        invalid.calendar = "建興"
        XCTAssertThrowsError(try TemporalKnowledgeRuntime.validateInferredDate(invalid))
    }

    func testDateLinkUsesActualCalendarAndDoesNotSpanAcrossTwoEraScales() throws {
        let start = TemporalDate(year: 5, month: 4)
        let end = TemporalDate(year: 5, month: 6)
        var dates = TemporalExtent(sourceText: "甘露五年夏四月", calendar: "甘露", start: start, end: end,
            precision: .month, uncertainty: .approximate, kind: .uncertainRange, assertion: .inferred, explanation: "原文前后两处纪月。")
        let linked = try XCTUnwrap(ReadingEventPresentationPlan.dateWindow(dates, preferredAxis: "narrative-domain:source-order"))
        XCTAssertEqual(linked.axis, "calendar-month:甘露")
        XCTAssertEqual(linked.to - linked.from, 2)
        XCTAssertEqual(ReadingEventPresentationPlan.dateLinkLabel(dates), "推测 · 甘露5年4月—6月")
        dates.endCalendar = "景元"
        dates.end = .init(year: 1, month: 6)
        let across = try XCTUnwrap(ReadingEventPresentationPlan.dateWindow(dates, preferredAxis: "calendar-month:景元"))
        XCTAssertEqual(across.axis, "calendar-month:景元")
        XCTAssertEqual(across.from, across.to)
        XCTAssertEqual(TemporalAxis(across.axis).date(across.cursor), dates.end)
    }

    func testInferredDateAddsCalendarTrackWhileNarrativePositionAndEventEvidenceSurvive() throws {
        let dated = SourceUnit(id: "day", order: 20, chapter: "例文", page: 21, text: "甲历三年九月一日祭江。")
        let relative = SourceUnit(id: "next", order: 21, chapter: "例文", page: 22, text: "次日舟楫渡江。")
        var project = BookProject(title: "次日", originalName: "date.txt", sourceHash: "source", units: [dated, relative])
        PluginEngine.seed(&project)
        project.events = [.init(id: "crossing", name: "渡江", evidence: [.init(unitID: relative.id, quote: relative.text)])]
        let first = try ReadingExperienceRuntime.createAnchor(sourceHash: project.sourceHash, unitID: dated.id, quote: dated.text, in: project)
        let second = try ReadingExperienceRuntime.createAnchor(sourceHash: project.sourceHash, unitID: relative.id, quote: relative.text, in: project)
        let narrative = TemporalExtent(precision: .narrative, uncertainty: .exact, narrativeStart: relative.order,
            assertion: .explicit, narrativeDomain: "source-order")
        let old = EventTemporalMetadata(eventID: "crossing", extent: narrative, sourceAnchorIDs: [second.id], assertion: .explicit)
        project.temporalKnowledge = .init(anchors: [first, second], eventMetadata: [old])
        var estimate = old
        estimate.extent = nil
        estimate.sourceAnchorIDs = [second.id, first.id]
        estimate.explanation = "补充推测日期。"
        estimate.inferredDate = .init(extent: .init(sourceText: "次日", calendar: "甲历", start: .init(year: 3, month: 9, day: 2),
            precision: .day, uncertainty: .exact, assertion: .inferred, explanation: "九月一日祭江，次日即九月二日。"),
            sourceAnchorIDs: [first.id, second.id])
        let change = ControlledKnowledgeChanges(eventMetadata: [estimate])
        func apply(_ units: Set<String>, to target: inout BookProject) throws {
            var identity = ControlledIdentityMap(operationID: "date-review", project: target)
            try ControlledKnowledgeRuntime.apply(change, to: &target, allowedUnitIDs: units, requiresReceipts: false, identity: &identity)
        }
        var partial = project
        XCTAssertThrowsError(try apply([relative.id], to: &partial))
        try apply([dated.id, relative.id], to: &project)
        let saved = try XCTUnwrap(project.temporalKnowledge?.eventMetadata.first)
        XCTAssertEqual(saved.extent, narrative)
        XCTAssertEqual(saved.assertion, .explicit)
        XCTAssertEqual(saved.sourceAnchorIDs, [second.id])
        XCTAssertEqual(saved.explanation, old.explanation)
        let day = TemporalQueryPoint.date(.init(year: 3, month: 9, day: 2), calendar: "甲历")
        let full = try XCTUnwrap(TemporalKnowledgeRuntime.events(in: project, at: day, boundary: .all).first)
        XCTAssertEqual(full.match, .possible)
        XCTAssertEqual(full.sourceExtent, narrative)
        XCTAssertEqual(TemporalDatePresentation.calendarLabel(full.extent), "甲历3年9月2日")
        let fullSnapshot = try ReadingQuerySnapshot.freeze(scope: .book, in: project)
        let plan = try ReadingEventPresentationPlan.resolve(eventID: "crossing", in: project, snapshot: fullSnapshot,
            preferredAxis: "calendar-day:甲历", timelineOnly: true)
        XCTAssertTrue(plan.usesInferredDate)
        XCTAssertEqual(plan.window.axis, "calendar-day:甲历")
        XCTAssertEqual(Set(plan.sourceUnitIDs), [dated.id, relative.id])
        let session = ReadingQuerySession(snapshot: fullSnapshot, history: [], loader: nil, providedDocuments: [:], project: project)
        let context = try XCTUnwrap(session.eventReceiptContext(plan, maximumBytes: 6_000, includePassages: true))
        let passages = try XCTUnwrap(context["sourcePassages"] as? [[String: Any]])
        XCTAssertEqual(Set(passages.compactMap { $0["quote"] as? String }), [dated.text, relative.text])
        let template = try XCTUnwrap(ReadingWorkbench.definition(for: ReadingWorkbench.timeMapTemplateID))
        let manifest = try ReadingComponentManifest.boundContent(template, project: project, snapshot: fullSnapshot)
        let parts = try XCTUnwrap(manifest["parts"] as? [[String: Any]])
        let timeline = try XCTUnwrap(parts.first { $0["primitive"] as? String == "time.axis" })
        let example = try XCTUnwrap((timeline["datedEventExamples"] as? [[String: Any]])?.first)
        XCTAssertEqual(example["dateBasis"] as? String, "inferred")
        XCTAssertEqual(example["datePrecision"] as? String, "day")
        XCTAssertEqual(example["dateKind"] as? String, "point")
        XCTAssertEqual(example["inferenceReason"] as? String, "九月一日祭江，次日即九月二日。")
        XCTAssertEqual(Set(example["sourceUnitIDs"] as? [String] ?? []), [dated.id, relative.id])
        let narrow = try XCTUnwrap(TemporalKnowledgeRuntime.events(in: project, boundary: .init(allowedUnitIDs: [relative.id])).first)
        XCTAssertEqual(narrow.metadata, old)
        XCTAssertEqual(narrow.extent, narrative)
        XCTAssertEqual(narrow.object.evidence, full.object.evidence)
    }

    func testInferredMonthRangeSelectsTheMonthAxisWithoutAddingDays() throws {
        let first = TemporalDate(year: 3, month: 9)
        let last = TemporalDate(year: 3, month: 10)
        let estimate = TemporalExtent(sourceText: "九月以后", calendar: "甲历", start: first, end: last, precision: .month,
            uncertainty: .approximate, kind: .uncertainRange, assertion: .inferred, explanation: "到达在九月以后、十月以内。")
        try TemporalKnowledgeRuntime.validateInferredDate(estimate)
        let window = try XCTUnwrap(ReadingEventPresentationPlan.presentationWindow(recorded: estimate, source: nil,
            preferredAxis: "calendar-day:甲历"))
        XCTAssertEqual(window.axis, "calendar-month:甲历")
        let axis = TemporalAxis(window.axis)
        XCTAssertEqual(axis.date(window.from), first)
        XCTAssertEqual(axis.date(window.to), last)
        XCTAssertEqual(TemporalKnowledgeRuntime.match(estimate, at: .date(last, calendar: "甲历")), .possible)
        XCTAssertEqual(TemporalKnowledgeRuntime.match(estimate, at: .date(.init(year: 3, month: 11), calendar: "甲历")), .outside)
        XCTAssertEqual(TemporalDatePresentation.calendarLabel(estimate), "甲历3年9月—10月")
        XCTAssertEqual(TemporalDatePresentation.summary(estimate), "推算时间（约略） · 可能发生在甲历3年9月—10月")
        var duration = estimate
        duration.kind = .interval
        XCTAssertEqual(TemporalDatePresentation.summary(duration), "推算时间（约略） · 甲历3年9月—10月")
    }

    func testTimeAssertionIsDistinctFromEventAssertionAndPreservesUncertainty() {
        var extent = TemporalExtent(sourceText: "三更", calendar: "建安", start: .init(year: 12, month: 11, day: 20),
            precision: .day, uncertainty: .approximate, assertion: .inferred, explanation: "由祭风日及密书推断")
        XCTAssertEqual(TemporalDatePresentation.summary(extent), "推算时间（约略） · 建安12年11月20日")
        extent.assertion = .explicit; extent.uncertainty = .disputed
        XCTAssertEqual(TemporalDatePresentation.summary(extent), "原文明示时间（有争议） · 建安12年11月20日")
        extent.assertion = nil; extent.uncertainty = .exact
        XCTAssertEqual(TemporalDatePresentation.summary(extent), "时间依据待核对 · 建安12年11月20日")
    }

    func testReaderExplanationTranslatesSchemaTermsAndKeepsQuotedSourceAndStoredReason() {
        let raw = "原文「uncertainRange」、\"interval\"；按 uncertainRange 含两端记录，核对 `sourceAnchorIDs`。"
        var extent = TemporalExtent(calendar: "建安", start: .init(year: 24, month: 12),
            end: .init(year: 25, month: 1), precision: .month, uncertainty: .approximate,
            kind: .uncertainRange, assertion: .inferred, explanation: raw)
        XCTAssertEqual(TemporalDatePresentation.readerExplanation(extent),
            "原文「uncertainRange」、\"interval\"；记为可能发生的时间范围，包含起止两端，核对 原文出处。")
        XCTAssertEqual(extent.explanation, raw)
        extent.assertion = .explicit
        XCTAssertEqual(TemporalDatePresentation.readerExplanation(extent), raw)
    }

    func testUnknownNarrativeAndOpenIntervalsNeverInventADate() {
        XCTAssertEqual(TemporalDatePresentation.summary(.init(sourceText: "时间待考")), "日期尚未确定")
        XCTAssertEqual(TemporalDatePresentation.summary(.init(sourceText: "當夜\n三更")), "日期尚未确定 · 原文时语：當夜 三更")
        XCTAssertEqual(TemporalDatePresentation.summary(.init(precision: .narrative, narrativeStart: 612, narrativeEnd: 613, narrativeDomain: "source-order")), "原文先后，非史事日期")
        let open = TemporalExtent(calendar: "gregorian", start: .init(year: 208), precision: .year, uncertainty: .unknown, kind: .interval, assertion: .inferred)
        XCTAssertEqual(TemporalDatePresentation.summary(open), "推算时间（不确定） · 公历208年起，终点未定")
        let interval = TemporalExtent(calendar: "自定历法", start: .init(year: 5), end: .init(year: 6), precision: .year, uncertainty: .exact, kind: .interval, assertion: .explicit)
        XCTAssertEqual(TemporalDatePresentation.summary(interval), "原文明示时间 · 自定历法5年—6年")
    }
    func testScopedDiscoveryAndClosingKeepInferredDateWithoutChangingCanonicalVersionOrSourcePermissions() async throws {
        let unit = SourceUnit(id: "u1", order: 0, chapter: "火攻", page: 1, text: "十一月二十日，黄盖约三更火攻。")
        var book = BookProject(title: "日期", originalName: "date.txt", sourceHash: "source", units: [unit])
        PluginEngine.seed(&book)
        book.events = [.init(id: "fire", name: "黄盖火攻", evidence: [.init(unitID: "u1", quote: unit.text)])]
        let anchor = try ReadingExperienceRuntime.createAnchor(sourceHash: book.sourceHash, unitID: "u1", quote: unit.text, in: book)
        book.temporalKnowledge = .init(anchors: [anchor], eventMetadata: [.init(eventID: "fire", kind: "fire",
            extent: .init(sourceText: "三更", calendar: "建安", start: .init(year: 12, month: 11, day: 20), precision: .day, uncertainty: .approximate, assertion: .inferred, explanation: "约略推断"),
            sourceAnchorIDs: [anchor.id], assertion: .explicit)])
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(book)
        var q = ReadingQuerySession(snapshot: try .freeze(scope: .page, in: book, context: .init(unitID: "u1", page: 1)), history: [], loader: nil, providedDocuments: [:], project: book)
        let scoped = try XCTUnwrap(q.scopedKnowledgeProject())
        let version = try XCTUnwrap(TemporalKnowledgeRuntime.events(in: scoped, boundary: .init(allowedUnitIDs: Set(q.snapshot.unitIDs))).first?.object.version)
        for full in [false, true] {
            let text = try await q.execute(name: "events_query", arguments: ["includeEvidence": full], maximumBytes: 16_000)
            let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            let row = try XCTUnwrap((root["items"] as? [[String: Any]])?.first)
            XCTAssertEqual(row["timeSummary"] as? String, "推算时间（约略） · 建安12年11月20日")
            XCTAssertEqual((row["object"] as? [String: Any])?["version"] as? String, version)
            if !full { XCTAssertTrue(q.sourceReferences.isEmpty); XCTAssertTrue(q.sourceExcerpts.isEmpty) }
        }
        let closing = try XCTUnwrap(q.finalEvidence(maximumBytes: 16_000))
        XCTAssertTrue(closing.contains("timeSummary")); XCTAssertTrue(closing.contains("推算时间"))
        let rendered = try q.modelSourceText(closing)
        XCTAssertTrue(rendered.contains("时间说明：推算时间（约略）"))
        XCTAssertEqual(Set(q.sourceExcerpts.map { $0.0 }), ["u1"], "Only the explicitly requested evidence is supplied")
        XCTAssertEqual(try encoder.encode(book), before); XCTAssertEqual(book.events.first?.dateText, "时间待考")
    }
}
