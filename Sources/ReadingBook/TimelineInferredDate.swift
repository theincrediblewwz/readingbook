import AppKit
import SwiftUI
import ReadingCore

struct TimelineDateEvidence: Identifiable {
    enum Kind: Hashable {
        case agreement, inference, recorded
        var title: String {
            switch self { case .agreement: "约期"; case .inference: "推测"; case .recorded: "原文月日" }
        }
        var tint: Color { self == .inference ? Palette.copper : Palette.accent }
    }

    let id: String
    let title: String
    let kind: Kind
    let caption: String
    let isPossibleWindow: Bool
    let reason: String
    let sources: [ReadingEvidenceDestination]
    let dateText: String
    let calendar: String?
    let eraRange: EraRange?
    let recordedMonthDay: String?
    let inferredYear: String?
    let yearUnrecorded: Bool

    var identifier: String {
        if yearUnrecorded { return "recorded-date-" }
        return kind == .agreement ? "agreement-date-" : "inferred-date-"
    }

    struct EraRange {
        let earliest: String
        let latest: String
        let calendars: Set<String>
    }

    init?(id: String, title: String, extent: TemporalExtent?, sources: [ReadingEvidenceDestination],
          eventSources: [ReadingEvidenceDestination] = [], eventEvidence: [Evidence] = []) {
        guard let extent, extent.hasCalendarDate || extent.precision == .monthDay else { return nil }
        self.id = id; self.title = title
        calendar = extent.calendar
        dateText = extent.sourceText
        yearUnrecorded = extent.precision == .monthDay
        if yearUnrecorded {
            guard !sources.isEmpty else { return nil }
            let label = TemporalDatePresentation.calendarLabel(extent)
            let timeExplanation = TemporalDatePresentation.readerExplanation(extent)
            if extent.recordedRole == .agreement {
                kind = .agreement
                caption = "约期 · " + label
            } else if extent.assertion == .inferred {
                kind = .inference
                caption = "推测 · " + label
            } else {
                kind = .recorded
                caption = extent.assertion == .unknown ? "待核对 · " + label : label
            }
            self.sources = sources
            recordedMonthDay = label
            inferredYear = nil
            reason = [timeExplanation, "年份未记，按原文顺序定位。"].compactMap { $0 }.joined(separator: "\n\n")
            isPossibleWindow = false
            eraRange = nil
            return
        }
        let linkable = Set(eventSources.map(\.evidence))
        let evidence = eventEvidence.filter(linkable.contains).sorted { $0.quote.utf8.count < $1.quote.utf8.count }
        let partial = TemporalDatePresentation.recordedMonthDay(extent, in: evidence)
        recordedMonthDay = partial?.text
        inferredYear = partial?.inferredYear
        let agreement = TemporalDatePresentation.agreementSource(extent, title: title, in: evidence)
        func destination(_ proof: Evidence) -> ReadingEvidenceDestination {
            eventSources.first(where: { $0.evidence == proof }) ?? .quotation(proof)
        }
        if extent.isInferredDate {
            kind = agreement == nil ? .inference : .agreement
            let direct = (agreement ?? partial?.source).map(destination)
            self.sources = sources + (direct.map { proof in
                sources.contains { $0.evidence == proof.evidence } ? [] : [proof]
            } ?? [])
            isPossibleWindow = extent.kind == .uncertainRange
            let uncertainty = extent.uncertainty == .approximate ? "约" : ""
            let dispute = extent.uncertainty == .disputed ? "（有争议）" : ""
            if let partial {
                caption = (agreement == nil ? "" : "约期 · ") + partial.text + "（年份推测）" + dispute
            } else {
                caption = "推测 · " + uncertainty + TemporalDatePresentation.calendarLabel(extent) + dispute
            }
            reason = TemporalDatePresentation.readerExplanation(extent) ?? ""
            eraRange = TemporalDatePresentation.crossEraLabels(extent).map {
                .init(earliest: $0.earliest, latest: $0.latest, calendars: Set([extent.calendar, extent.endCalendar].compactMap { $0 }))
            }
        } else {
            let available = eventSources.sorted { $0.evidence.quote.utf8.count < $1.evidence.quote.utf8.count }
            guard let proof = agreement ?? TemporalDatePresentation.agreementSource(extent, title: title, in: available.map(\.evidence)) else { return nil }
            kind = .agreement
            self.sources = [destination(proof)]
            caption = "约期 · " + TemporalDatePresentation.calendarLabel(extent)
            reason = ""
            isPossibleWindow = false
            eraRange = nil
        }
    }
    init?(_ item: CompositionItem) {
        self.init(id: item.objectID ?? item.id, title: item.title, extent: item.extent,
                  sources: item.dateInferenceDestinations, eventSources: item.sourceDestinations, eventEvidence: item.evidence)
    }

    var hover: String {
        let heading = inferredYear.map { caption + "\n年份据上下文推测为 " + $0 }
            ?? (isPossibleWindow ? caption + "\n事件可能发生在这段时间。" : caption)
        return reason.isEmpty ? heading : heading + "\n" + String(reason.prefix(120))
    }
}

struct TimelineDateCounts {
    let agreements: Int
    let inferences: Int
    let recorded: Int

    init(records: [TimelineEventLayout.Record], dates: [String: TimelineDateEvidence]) {
        let kinds = records.compactMap { dates[$0.id]?.kind }
        agreements = kinds.count { $0 == .agreement }
        inferences = kinds.count { $0 == .inference }
        recorded = kinds.count { $0 == .recorded }
    }

    var isEmpty: Bool { agreements + inferences + recorded == 0 }
    var labels: [(kind: TimelineDateEvidence.Kind, text: String)] {
        var values: [(TimelineDateEvidence.Kind, String)] = []
        if agreements > 0 { values.append((.agreement, "约期 \(agreements)")) }
        if inferences > 0 { values.append((.inference, "推测 \(inferences)")) }
        if recorded > 0 { values.append((.recorded, "月日 \(recorded)")) }
        return values
    }
    var caption: String { labels.map(\.text).joined(separator: " · ") }
}

struct TimelineDatePill: View {
    let title: String
    var kind: TimelineDateEvidence.Kind = .inference
    var compact = false

    static func width(of title: String) -> Double {
        let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        return Double((title as NSString).size(withAttributes: [.font: font]).width) + 14
    }

    var body: some View {
        Text(title)
            .font(.system(size: compact ? 10 : 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(kind.tint)
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(kind.tint.opacity(0.12), in: Capsule())
    }
}

func openTimelineSourceAfterClosing(
    _ close: @escaping () -> Void,
    follow: ((ReadingEvidenceDestination) -> Void)?
) -> ((ReadingEvidenceDestination) -> Void)? {
    follow.map { open in
        { source in
            close()
            // Mount the reader after the popover's presentation update.
            DispatchQueue.main.async { open(source) }
        }
    }
}

struct TimelineDateBadge: View {
    let date: TimelineDateEvidence
    let sourceUnit: (String) -> SourceUnit?
    let openSource: ((ReadingEvidenceDestination) -> Void)?
    var axisLabel = false
    @State private var expanded = false

    var body: some View {
        Button { expanded = true } label: {
            TimelineDatePill(title: date.caption, kind: date.kind, compact: axisLabel)
        }
        .buttonStyle(ReadingQuietButtonStyle(radius: 8))
        .accessibilityIdentifier((axisLabel ? "timeline-" : "") + date.identifier + date.id)
        .accessibilityHint(date.reason)
        .help(date.hover)
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            TimelineDateDetails(date: date, sourceUnit: sourceUnit,
                openSource: openTimelineSourceAfterClosing({ expanded = false }, follow: openSource))
        }
    }
}

struct TimelineDateDetails: View {
    let date: TimelineDateEvidence
    let sourceUnit: (String) -> SourceUnit?
    let openSource: ((ReadingEvidenceDestination) -> Void)?

    var body: some View {
        var seen = Set<ReadingEvidenceDestination>()
        let sources = date.sources.compactMap { source -> ReadingEvidenceDestination? in
            let excerpt = sourceUnit(source.evidence.unitID).flatMap { ReadingEvidenceExcerpt.date(source, near: date.dateText, in: $0.text) }
            let destination = excerpt.map(ReadingEvidenceDestination.quotation) ?? source
            return seen.insert(destination).inserted ? destination : nil
        }
        VStack(alignment: .leading, spacing: 12) {
            Text(date.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                if let range = date.eraRange {
                    TimelineEraBoundLabels(range: range)
                    Text("可能发生的范围。两端沿用各自纪年。")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("inferred-date-window-meaning")
                } else {
                    Text(date.caption).font(.subheadline.weight(.semibold)).foregroundStyle(date.kind.tint)
                }
                if let monthDay = date.recordedMonthDay, let year = date.inferredYear {
                    Text("原文月日 · " + monthDay).font(.caption)
                        .accessibilityIdentifier("date-literal-month-day")
                    Text("据上下文推测年份 · " + year).font(.caption).foregroundStyle(Palette.copper)
                        .accessibilityIdentifier("date-inferred-year")
                }
                if date.isPossibleWindow, date.eraRange == nil {
                    Text("事件可能发生在这段时间，包含两端")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("inferred-date-window-meaning")
                }
            }
            if date.isPossibleWindow, let openSource, !sources.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(sources.prefix(3).enumerated()), id: \.offset) { index, source in
                        TimelineEvidenceLinks(destinations: [source], sourceUnit: sourceUnit,
                            identifier: (date.eraRange == nil ? "inferred-range-source-" : "cross-era-source-") + String(index),
                            showsPageLocator: true, open: openSource)
                    }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !date.reason.isEmpty {
                        Text(date.reason).font(.callout).textSelection(.enabled)
                            .accessibilityIdentifier(date.yearUnrecorded ? "recorded-date-reason" : "inferred-date-reason")
                    }
                    if !sources.isEmpty {
                        Text(date.yearUnrecorded ? "日期出处" : date.kind == .agreement && date.inferredYear == nil ? "约期原文" : "原文线索").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(Array(sources.enumerated()), id: \.offset) { index, source in
                            VStack(alignment: .leading, spacing: 3) {
                                if let openSource, !date.isPossibleWindow || index >= 3 {
                                    TimelineEvidenceLinks(destinations: [source], sourceUnit: sourceUnit,
                                        identifier: date.identifier + "source-" + String(index),
                                        showsPageLocator: true, open: openSource)
                                } else if (openSource == nil || index >= 3), let unit = sourceUnit(source.evidence.unitID) {
                                    Text(unit.locator).font(.caption).foregroundStyle(.secondary)
                                }
                                Text(source.evidence.quote).font(.system(size: 14, design: .serif))
                                    .textSelection(.enabled).accessibilityIdentifier("inferred-date-quote-\(index)")
                            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(date.kind.tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight()
            }.scrollBounceBehavior(.basedOnSize).readingFittedHeight(minimum: 54, maximum: 300)
        }.padding(18).frame(width: 370)
    }
}

/// Keep the ruler visible when several ranges need an explanation.
struct TimelineInferenceRanges: View {
    let dates: [TimelineDateEvidence]
    let axis: TemporalAxis
    let sourceUnit: (String) -> SourceUnit?
    let openSource: (ReadingEvidenceDestination) -> Void
    var focusedDate: Binding<String?> = .constant(nil)
    @State private var expanded = false
    @State private var inspectedID: String?

    private var ranges: [TimelineDateEvidence] {
        var seen = Set<String>()
        return dates.filter { date in
            guard date.isPossibleWindow else { return false }
            let onAxis = axis.isNarrative || axis.usesCalendar(date.calendar)
                || date.eraRange?.calendars.contains(where: { axis.usesCalendar($0) }) == true
            return onAxis && seen.insert(date.id).inserted
        }
    }

    var body: some View {
        let ranges = self.ranges
        let focused = dates.first { $0.id == focusedDate.wrappedValue }
        let showing = Binding(get: { expanded || focused != nil }, set: { if !$0 { close() } })
        if let first = ranges.first ?? focused {
            Group {
                if ranges.count <= 1 {
                    rangeButton(first) { focusedDate.wrappedValue = nil; inspectedID = first.id; expanded = true }
                } else {
                    Button { focusedDate.wrappedValue = nil; inspectedID = nil; expanded = true } label: {
                        HStack(spacing: 7) {
                            Label("推测范围", systemImage: "clock.badge.questionmark")
                            Text("\(ranges.count) 条").monospacedDigit()
                            Image(systemName: "chevron.down").font(.caption2).accessibilityHidden(true)
                        }.font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.copper)
                            .padding(.horizontal, 9).frame(minHeight: 28)
                            .background(Palette.copper.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(ReadingQuietButtonStyle(radius: 9))
                        .accessibilityIdentifier("timeline-inference-ranges")
                }
            }.popover(isPresented: showing, arrowEdge: .top) {
                if let date = focused ?? dates.first(where: { $0.id == inspectedID }) {
                    VStack(alignment: .leading, spacing: 0) {
                        if ranges.count > 1 {
                            Button { expanded = true; focusedDate.wrappedValue = nil; inspectedID = nil } label: {
                                Label("返回推测范围", systemImage: "chevron.left").font(.callout)
                            }.buttonStyle(ReadingQuietButtonStyle()).padding(.horizontal, 18).padding(.top, 12)
                                .accessibilityIdentifier("timeline-inference-ranges-back")
                        }
                        TimelineDateDetails(date: date, sourceUnit: sourceUnit,
                            openSource: openTimelineSourceAfterClosing(close, follow: openSource))
                    }
                } else {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("推测范围").font(.headline)
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(ranges) { date in rangeButton(date) { inspectedID = date.id } }
                            }.readingPanelHeight()
                        }.scrollBounceBehavior(.basedOnSize).readingFittedHeight(minimum: 48, maximum: 286)
                    }.padding(16).frame(width: 370)
                }
            }
        }
    }

    private func close() {
        expanded = false
        inspectedID = nil
        focusedDate.wrappedValue = nil
    }

    private func rangeButton(_ date: TimelineDateEvidence, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Image(systemName: "clock.badge.questionmark").foregroundStyle(Palette.copper).accessibilityHidden(true)
                    Text(date.title).foregroundStyle(.primary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 3)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                }.font(.system(size: 12, weight: .semibold))
                if let range = date.eraRange {
                    TimelineEraBoundLabels(range: range)
                } else {
                    Text(date.caption).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.copper)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.horizontal, 9).padding(.vertical, 7)
                .background(Palette.copper.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(ReadingQuietButtonStyle(radius: 9))
            .accessibilityIdentifier((date.eraRange == nil ? "timeline-inferred-range-" : "timeline-cross-era-") + date.id)
            .help(date.hover)
    }
}

private struct TimelineEraBoundLabels: View {
    let range: TimelineDateEvidence.EraRange

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                Text("不早于 " + range.earliest).fixedSize()
                Rectangle().stroke(style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(minWidth: 18, maxWidth: 80, maxHeight: 1)
                    .accessibilityHidden(true)
                Text("至迟 " + range.latest).fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("不早于 " + range.earliest)
                Text("至迟 " + range.latest)
            }
        }.font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.copper)
            .accessibilityElement(children: .combine)
    }
}

struct TimelineEventGroupContents: View {
    let group: TimelineEventLayout.Group
    let location: String
    let dates: [String: TimelineDateEvidence]
    let sourceUnit: (String) -> SourceUnit?
    let openSource: ((ReadingEvidenceDestination) -> Void)?
    let select: (String) -> Void
    @State private var inspectedID: String?

    var body: some View {
        if let inspectedID, let date = dates[inspectedID] {
            VStack(alignment: .leading, spacing: 0) {
                Button { self.inspectedID = nil } label: {
                    Label("返回同组事件", systemImage: "chevron.left").font(.callout)
                }.buttonStyle(ReadingQuietButtonStyle()).padding(.horizontal, 18).padding(.top, 12)
                    .accessibilityIdentifier("inferred-date-group-back")
                TimelineDateDetails(date: date, sourceUnit: sourceUnit, openSource: openSource)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(location + " · \(group.records.count) 条事件").font(.headline)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(group.records, id: \.id) { record in
                            VStack(alignment: .leading, spacing: 3) {
                                Button { select(record.id) } label: {
                                    HStack(spacing: 8) {
                                        Text(record.title).font(.subheadline.weight(.semibold))
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 0)
                                        Image(systemName: group.isSelected && group.representative.id == record.id ? "checkmark.circle.fill" : "chevron.right")
                                            .font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(ReadingQuietButtonStyle(radius: 8))
                                    .accessibilityIdentifier("timeline-group-event-" + record.id)
                                if let date = dates[record.id] {
                                    Button { inspectedID = record.id } label: { TimelineDatePill(title: date.caption, kind: date.kind) }
                                        .buttonStyle(ReadingQuietButtonStyle(radius: 8))
                                        .accessibilityIdentifier((date.kind == .agreement ? "agreement" : "inferred") + "-date-group-record-" + record.id)
                                        .accessibilityHint(date.reason).help(date.hover)
                                }
                            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Palette.surface.opacity(0.86), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }.readingPanelHeight()
                }.scrollBounceBehavior(.basedOnSize).readingFittedHeight(minimum: 44, maximum: 316)
            }.padding(16).frame(width: 370)
        }
    }
}
