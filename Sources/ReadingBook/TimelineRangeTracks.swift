import SwiftUI
import ReadingCore

extension TimelineTrackTint {
    var color: Color {
        switch self { case .blue: return Palette.accent; case .teal: return .teal; case .copper: return Palette.copper; case .purple: return .purple; case .red: return .red }
    }
}

struct TimelineEdgeMask: View {
    var inset: CGFloat = 0
    var fade: CGFloat = 14

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: inset)
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: fade)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: fade)
            Color.clear.frame(width: inset)
        }
    }
}

/// The opened interval belongs to the workbench. Rebuild its current indices
/// from stable record IDs when a projection is refreshed or a source is opened.
@MainActor
struct TimelineIntervalInspection {
    private let group: TimelineAnnotationLayout.Group?
    private let records: Set<String>
    let showsAdditionalMilestones: Bool
    let inPopover: Bool
    private(set) var scroll = ReadingScrollMemory()
    var showsAll: Bool { group == nil }

    init(_ group: TimelineAnnotationLayout.Group?, values: [TimelineRangeAnnotation], showsAdditionalMilestones: Bool, inPopover: Bool) {
        self.group = group
        records = Set(group?.members.compactMap { values.indices.contains($0) ? values[$0].id : nil } ?? values.map(\.id))
        self.showsAdditionalMilestones = showsAdditionalMilestones
        self.inPopover = inPopover
    }

    func capturingScroll() -> Self {
        var snapshot = self
        snapshot.scroll = scroll.snapshot()
        return snapshot
    }

    func canShow(in values: [TimelineRangeAnnotation]) -> Bool {
        showsAll ? !values.isEmpty && Set(values.map(\.id)) == records : resolve(in: values) != nil
    }

    func resolve(in values: [TimelineRangeAnnotation]) -> TimelineAnnotationLayout.Group? {
        guard let group else { return nil }
        let members = values.indices.filter { records.contains(values[$0].id) }
        guard members.count == records.count, members.count > 1 else { return nil }
        let annotations = members.map { values[$0] }
        guard let lower = annotations.map(\.range.lowerBound).min(),
              let upper = annotations.map(\.range.upperBound).max() else { return nil }
        var current = group
        current.members = members
        current.annotation.range = lower...upper
        return current
    }

    func readback(_ values: [TimelineRangeAnnotation]) -> [TimelineRangeAnnotation]? {
        guard canShow(in: values) else { return nil }
        let rows = showsAll ? values : values.filter { records.contains($0.id) }
        return TimelineIntervalDetails.ordered(rows)
    }
}

@MainActor
struct TimelineEventListInspection {
    enum Panel: Equatable {
        case phase(String), all

        func readback(sections: [TimelineEventLayout.Section], allEventIDs: [String],
                      label: (Double) -> String) -> ReadingWorkbenchContents.TimelineFocus.EventList? {
            switch self {
            case .all:
                return .init(title: "事件清单", eventIDs: allEventIDs)
            case .phase(let id):
                guard let section = sections.first(where: { $0.id == id }), section.records.count > 1 else { return nil }
                return .init(phaseID: id, title: timelineStageTitle(section, label: label), eventIDs: section.records.map(\.id))
            }
        }
    }
    let panel: Panel
    private(set) var scroll = ReadingScrollMemory()

    func capturingScroll() -> Self {
        var copy = self
        copy.scroll = scroll.snapshot()
        return copy
    }
}

private func timelineStageTitle(_ section: TimelineEventLayout.Section, label: (Double) -> String) -> String {
    section.title ?? section.range.flatMap { section.records.count > 1 ? timelineIntervalLabel($0, label: label, compactPages: true) : nil }
        ?? section.records.first?.title ?? "阶段"
}

/// Each bracket uses the same projection as the rail. A counted button may move
/// into reach at the viewport edge while its bracket stays at the true range.
struct TimelineRangeTracks: View {
    let values: [TimelineRangeAnnotation]
    let viewport: ClosedRange<Double>
    let bounds: ClosedRange<Double>
    let selectedID: String?
    let label: (Double) -> String
    let select: (String) -> Void
    let inspect: (TimelineAnnotationLayout.Group) -> Void
    let showAll: () -> Void
    var activeGroup: TimelineAnnotationLayout.Group? = nil

    @State private var contentHeight: CGFloat = TimelineRangeTracks.laneHeight
    static let laneHeight: CGFloat = 52
    private let inset: CGFloat = 22

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - inset * 2)
            let groups = activeGroup.map { [$0] } ?? TimelineAnnotationLayout.groups(values, viewport: viewport, width: width, bounds: bounds)
            let placements = TimelineAnnotationLayout.placements(groups, viewport: viewport, width: width, bounds: bounds)
            let lanes = (placements.map(\.lane).max() ?? -1) + 1
            let height = CGFloat(max(activeGroup == nil ? 1 : 0, lanes)) * Self.laneHeight
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for placement in placements { draw(placement, annotation: groups[placement.index].annotation, in: context) }
                }.allowsHitTesting(false).accessibilityHidden(true)
                ZStack(alignment: .topLeading) {
                    ForEach(placements, id: \.index) { placement in
                        let group = groups[placement.index]
                        annotationButton(group, width: placement.labelWidth)
                            .position(x: inset + placement.labelCenter, y: CGFloat(placement.lane) * Self.laneHeight + 19)
                    }
                }.frame(width: geometry.size.width, height: height).mask(TimelineEdgeMask(inset: inset))
            }.frame(width: geometry.size.width, height: height).clipped()
                .onChange(of: height, initial: true) { _, next in contentHeight = next }
        }.frame(height: contentHeight)
            .overlay(alignment: .topTrailing) {
                if activeGroup == nil && contentHeight > 0 {
                    Button(action: showAll) { Image(systemName: "list.bullet").frame(width: 30, height: 32) }
                        .buttonStyle(ReadingQuietButtonStyle()).help("查看全部区间及出处")
                        .accessibilityLabel("查看全部区间")
                        .accessibilityIdentifier("timeline-annotations-all")
                }
            }
    }

    private func annotationButton(_ group: TimelineAnnotationLayout.Group, width: CGFloat) -> some View {
        let item = group.annotation
        let counted = group.members.count > 1
        let range = timelineIntervalLabel(item.range, label: label)
        return Button {
            if counted { inspect(group) }
            else { select(item.objectID) }
        } label: {
            VStack(spacing: 2) {
                if counted {
                    HStack(spacing: 5) {
                        Image(systemName: "square.stack.3d.up")
                        Text("\(group.members.count) 项").monospacedDigit()
                        Image(systemName: activeGroup == nil ? "chevron.down" : "chevron.up").font(.system(size: 9, weight: .semibold))
                    }.font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(item.tint.color.opacity(0.12), in: Capsule())
                } else {
                    Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                }
                Text(range).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: width, height: 38).contentShape(RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(ReadingQuietButtonStyle())
            .foregroundStyle(counted || selectedID == item.objectID ? item.tint.color : Palette.ink)
            .accessibilityIdentifier(counted ? "timeline-interval-group" : "timeline-interval-" + item.id)
            .accessibilityLabel(counted ? "\(range)，\(group.members.count) 项区间" : item.title + "，" + range)
            .accessibilityValue(counted ? (activeGroup == nil ? "已折叠" : "已展开") : "")
            .help(counted ? (activeGroup == nil ? "展开这段范围的记录" : "收起这段范围的记录")
                : [item.trackTitle, item.title, range].compactMap { $0 }.joined(separator: " · "))
    }

    private func draw(_ placement: TimelineAnnotationLayout.Placement, annotation: TimelineRangeAnnotation, in context: GraphicsContext) {
        let color = annotation.tint.color
        let y = CGFloat(placement.lane) * Self.laneHeight
        let start = inset + placement.x, end = inset + placement.endX
        let baseline = y + (annotation.style == .bracket ? 44 : 40)
        if annotation.style == .band, end > start {
            let band = CGRect(x: start, y: y + 3, width: end - start, height: 42)
            context.fill(Path(roundedRect: band, cornerRadius: 7), with: .color(color.opacity(0.13)))
        }

        var line = Path()
        if annotation.style == .bracket, end > start {
            let middle = inset + placement.middleX
            let curl = min(8, (end - start) / 8)
            line.move(to: CGPoint(x: start, y: baseline + (placement.showsStart ? 6 : 0)))
            if placement.showsStart {
                line.addQuadCurve(to: CGPoint(x: start + curl, y: baseline), control: CGPoint(x: start, y: baseline))
            }
            if middle - curl >= start, middle + curl <= end {
                line.addLine(to: CGPoint(x: middle - curl, y: baseline))
                line.addQuadCurve(to: CGPoint(x: middle, y: baseline - 6), control: CGPoint(x: middle - curl / 3, y: baseline))
                line.addQuadCurve(to: CGPoint(x: middle + curl, y: baseline), control: CGPoint(x: middle + curl / 3, y: baseline))
            }
            line.addLine(to: CGPoint(x: end - (placement.showsEnd ? curl : 0), y: baseline))
            if placement.showsEnd {
                line.addQuadCurve(to: CGPoint(x: end, y: baseline + 6), control: CGPoint(x: end, y: baseline))
            }
        } else {
            line.move(to: CGPoint(x: start, y: baseline))
            line.addLine(to: CGPoint(x: end, y: baseline))
            var endpoints = [CGFloat]()
            if placement.showsStart { endpoints.append(start) }
            if placement.showsEnd && (!placement.showsStart || end != start) { endpoints.append(end) }
            for x in endpoints {
                if annotation.style == .milestones || start == end {
                    context.fill(Path(ellipseIn: CGRect(x: x - 3, y: baseline - 3, width: 6, height: 6)), with: .color(color))
                } else {
                    line.move(to: CGPoint(x: x, y: baseline - 6))
                    line.addLine(to: CGPoint(x: x, y: baseline + 2))
                }
            }
        }
        let emphasized = selectedID == annotation.objectID || activeGroup != nil
        context.stroke(line, with: .color(color.opacity(emphasized ? 0.9 : 0.72)),
                       style: StrokeStyle(lineWidth: emphasized ? 2 : 1.2, lineCap: .round))
    }
}

func timelineIntervalLabel(_ range: ClosedRange<Double>, label: (Double) -> String, compactPages: Bool = false) -> String {
    let start = label(range.lowerBound), end = label(range.upperBound)
    if start == end { return start }
    if compactPages, start.hasPrefix("第"), start.hasSuffix("页"), end.hasPrefix("第"), end.hasSuffix("页") {
        return "第" + start.dropFirst().dropLast() + "–" + end.dropFirst().dropLast() + "页"
    }
    return start + " — " + end
}

/// Page provenance is independent of the axis the reader is browsing.
func timelineEvidencePageLabels(_ extents: [(String, TemporalExtent?)], units: [SourceUnit], includesSinglePages: Bool = false) -> [String: String] {
    let pageByOrder = Dictionary(units.compactMap { unit in unit.page.map { (unit.order, $0) } },
                                 uniquingKeysWith: { first, _ in first })
    let labels = extents.compactMap { id, extent -> (String, String)? in
        guard let extent, extent.narrativeDomain == "source-order", let start = extent.narrativeStart,
              let first = pageByOrder[start], let last = pageByOrder[extent.narrativeEnd ?? start], last >= first else { return nil }
        if first == last { return includesSinglePages ? (id, "第\(first)页") : nil }
        return (id, "第\(first)–\(last)页")
    }
    return Dictionary(labels, uniquingKeysWith: { first, _ in first })
}

struct TimelineIntervalDetails: View {
    let records: [TimelineRangeAnnotation]
    let heading: String
    let label: (Double) -> String
    let select: (String) -> Void
    let sourceUnit: (String) -> SourceUnit?
    let openSource: ((ReadingEvidenceDestination) -> Void)?
    let dismiss: () -> Void
    let scroll: ReadingScrollMemory?

    static let headerHeight: CGFloat = 35
    static let rowHeight: CGFloat = 54

    static func preferredHeight(count: Int) -> CGFloat {
        headerHeight + CGFloat(min(4, count)) * rowHeight
    }

    static func ordered(_ records: [TimelineRangeAnnotation]) -> [TimelineRangeAnnotation] {
        records.enumerated().sorted {
            ($0.element.range.lowerBound, $0.offset) < ($1.element.range.lowerBound, $1.offset)
        }.map(\.element)
    }

    var body: some View {
        let rows = Self.ordered(records)
        VStack(spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up").foregroundStyle(Palette.accent)
                Text(heading).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text("\(records.count) 项").font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.accent).fixedSize()
                Spacer(minLength: 0)
                Button(action: dismiss) {
                    Image(systemName: "xmark").frame(width: 32, height: 32)
                }.buttonStyle(ReadingQuietButtonStyle()).help("收起区间详情").accessibilityLabel("收起区间详情")
            }.padding(.leading, 8).frame(height: Self.headerHeight)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(rows) { item in
                        HStack(spacing: 4) {
                            Button { select(item.objectID) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).font(.system(size: 13, weight: .medium))
                                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                    Text(timelineIntervalLabel(item.range, label: label))
                                        .font(.system(size: 11)).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                                    .padding(.leading, 8).padding(.vertical, 4)
                                    .contentShape(Rectangle())
                            }.buttonStyle(ReadingQuietButtonStyle()).help(item.title)
                                .accessibilityIdentifier("timeline-interval-record-" + item.id)
                            if !item.sourceDestinations.isEmpty, let openSource {
                                TimelineEvidenceLinks(destinations: item.sourceDestinations, sourceUnit: sourceUnit,
                                    identifier: "timeline-interval-source-" + item.id, open: openSource).padding(.trailing, 3)
                            }
                        }.background(Palette.accent.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
                    }
                }.scrollTargetLayout().padding(.horizontal, 4).padding(.bottom, 4)
            }.modifier(ReadingScrollRestoration(scroll: scroll, rowIDs: rows.map(\.id)))
                .scrollIndicators(.visible).scrollBounceBehavior(.basedOnSize)
        }.accessibilityIdentifier("timeline-expanded-interval")
    }

}

struct TimelineProgressOverview: View {
    let sections: [TimelineEventLayout.Section]
    let selectedIDs: Set<String>
    let label: (Double) -> String
    let recordedTime: (String) -> String?
    var evidencePageLabels: [String: String] = [:]
    var usesCalendarStages = false
    var evidence: [String: [ReadingEvidenceDestination]] = [:]
    var dateEvidence: [String: TimelineDateEvidence] = [:]
    var sourceUnit: (String) -> SourceUnit? = { _ in nil }
    var openSource: ((ReadingEvidenceDestination) -> Void)? = nil
    var eventListInspection: Binding<TimelineEventListInspection?>? = nil
    let select: (String) -> Void
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var localInspection: TimelineEventListInspection?

    private var inspection: Binding<TimelineEventListInspection?> { eventListInspection ?? $localInspection }
    private var openID: String? {
        if case .phase(let id) = inspection.wrappedValue?.panel { return id }
        return nil
    }

    private var activeID: String? {
        sections.first { $0.records.contains { selectedIDs.contains($0.id) } }?.id
    }

    var body: some View {
        GeometryReader { geometry in
            let titles = sections.map { timelineStageTitle($0, label: label) }
            let widths = stageWidths(titles, available: geometry.size.width)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: -8) {
                        ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                            sectionButton(section, title: titles[index], width: widths[index], first: index == 0).id(section.id)
                        }
                    }.padding(.horizontal, 1)
                }.scrollIndicators(.automatic)
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .readingScrollEdgeFade(.horizontal)
                    .accessibilityIdentifier("timeline-progress-strip")
                    .onChange(of: openID ?? activeID, initial: true) { _, id in
                        if let id { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { reader.scrollTo(id, anchor: .center) } }
                    }
            }
        }.frame(height: 61)
            .onChange(of: sections.map(\.id)) { _, ids in
                if let openID, !ids.contains(openID) { inspection.wrappedValue = nil }
            }
    }

    private func stageWidths(_ titles: [String], available: CGFloat) -> [CGFloat] {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let minimums = titles.map { title in
            let line = (title as NSString).size(withAttributes: [.font: font]).width
            return min(266, max(110, ceil(line * 0.64) + 28))
        }
        let used = minimums.reduce(0, +) - CGFloat(max(0, titles.count - 1)) * 8 + 2
        let surplus = max(0, available - used) / CGFloat(max(1, titles.count))
        return minimums.map { $0 + surplus }
    }

    private func sectionButton(_ section: TimelineEventLayout.Section, title: String, width: CGFloat, first: Bool) -> some View {
        let count = section.records.count
        let range = section.range.map { timelineIntervalLabel($0, label: label, compactPages: true) }
        let counts = TimelineDateCounts(records: section.records, dates: usesCalendarStages ? dateEvidence : [:])
        let possibleWindows = usesCalendarStages ? section.records.filter { dateEvidence[$0.id]?.isPossibleWindow == true }.count : 0
        let windowNote = possibleWindows > 0 ? "，含 \(possibleWindows) 条推测范围" : ""
        let dateNote = counts.isEmpty ? "" : "，" + counts.caption
        let subtitle = possibleWindows > 0 ? "\(count) 件 · 含 \(possibleWindows) 条范围"
            : count > 1 ? (section.title == nil || usesCalendarStages ? nil : range) ?? "\(count) 件" : nil
        let selected = activeID == section.id
        let shape = TimelineStageChevron(first: first)
        return Button {
            if count == 1 { select(section.records[0].id) }
            else { inspection.wrappedValue = .init(panel: .phase(section.id)) }
        } label: {
            VStack(spacing: 3) {
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .lineLimit(2).multilineTextAlignment(.center).layoutPriority(1)
                if counts.agreements > 0 {
                    HStack(spacing: 5) {
                        ForEach(counts.labels, id: \.kind) { label in
                            Text(label.text).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(label.kind.tint)
                        }
                    }.lineLimit(1)
                } else if let subtitle { Text(subtitle).font(.system(size: 11)).lineLimit(1).foregroundStyle(.secondary) }
            }.padding(.horizontal, 12).frame(width: width, height: 55)
                .foregroundStyle(selected ? Palette.accent : Palette.ink)
                .background(LinearGradient(colors: [Palette.accent.opacity(selected ? 0.17 : 0.055), Palette.accent.opacity(selected ? 0.27 : 0.09)], startPoint: .leading, endPoint: .trailing))
                .clipShape(shape)
                .overlay(shape.stroke(Palette.surface.opacity(0.8), lineWidth: 1.5))
                .contentShape(shape)
        }.buttonStyle(ReadingQuietButtonStyle())
            .help((count > 1 ? "\(title) · 查看\(count)件事件" : title) + dateNote + windowNote)
            .accessibilityLabel((count > 1 ? "\(title)，\(count)件事件" : "查看阶段：" + title) + dateNote + windowNote)
            .accessibilityValue(selected ? "已选中" : "")
            .accessibilityIdentifier("timeline-progress-" + section.id)
            .popover(isPresented: Binding(get: { openID == section.id }, set: { if !$0 && openID == section.id { inspection.wrappedValue = nil } })) {
                eventList(section, title: title)
            }
    }

    private func eventList(_ section: TimelineEventLayout.Section, title: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
                    ForEach(section.records, id: \.id) { event in
                        eventButton(event)
                    }
                }.scrollTargetLayout().readingPanelHeight()
            }.scrollBounceBehavior(.basedOnSize)
                .modifier(ReadingScrollRestoration(scroll: inspection.wrappedValue?.scroll, rowIDs: section.records.map(\.id)))
                .readingFittedHeight(minimum: 56, maximum: 294)
        }.padding(12).frame(width: 334)
    }

    private func eventButton(_ event: TimelineEventLayout.Record) -> some View {
        let time = recordedTime(event.id)
        let position = event.range.map { timelineIntervalLabel($0, label: label, compactPages: true) }
        let pages = evidencePageLabels[event.id]
        let detail = [time, position == time || (usesCalendarStages && time != nil) ? nil : position,
                      pages == position || pages == time ? nil : pages]
            .compactMap { $0 }.joined(separator: " · ")
        let selected = selectedIDs.contains(event.id)
        let card = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(spacing: 4) {
            Button {
                inspection.wrappedValue = nil
                select(event.id)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if !detail.isEmpty {
                            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: selected ? "checkmark.circle.fill" : "chevron.right")
                        .font(.system(size: selected ? 14 : 10, weight: .semibold))
                        .foregroundStyle(selected ? Palette.accent : Palette.ink.opacity(0.44))
                        .accessibilityHidden(true)
                }.padding(.horizontal, 12).padding(.vertical, 9).frame(minHeight: 46)
                    .contentShape(card)
            }.buttonStyle(ReadingQuietButtonStyle(radius: 12))
                .accessibilityValue(selected ? "已选中" : "")
                .accessibilityIdentifier("timeline-progress-event-" + event.id)
            if let date = dateEvidence[event.id] {
                TimelineDateBadge(date: date, sourceUnit: sourceUnit, openSource: openSource)
            }
            if let links = evidence[event.id], !links.isEmpty, (links.count > 1 || usesCalendarStages), let openSource {
                TimelineEvidenceLinks(destinations: links, sourceUnit: sourceUnit,
                    identifier: "timeline-progress-source-" + event.id, open: openSource).padding(.trailing, 7)
            }
        }.background {
            card.fill(Palette.surface.opacity(0.90))
            if selected { card.fill(Palette.accent.opacity(0.10)) }
        }.overlay { card.strokeBorder(selected ? Palette.accent.opacity(0.55) : Palette.line, lineWidth: 1).allowsHitTesting(false) }
    }

}
private struct TimelineStageChevron: Shape {
    var first: Bool
    func path(in r: CGRect) -> Path {
        var p=Path();let tip:CGFloat=10,corner:CGFloat=first ? 8:0
        p.move(to:.init(x:corner,y:0));p.addLine(to:.init(x:r.maxX-tip,y:0));p.addLine(to:.init(x:r.maxX,y:r.midY));p.addLine(to:.init(x:r.maxX-tip,y:r.maxY));p.addLine(to:.init(x:corner,y:r.maxY))
        if first {p.addQuadCurve(to:.init(x:0,y:r.maxY-8),control:.init(x:0,y:r.maxY));p.addLine(to:.init(x:0,y:8));p.addQuadCurve(to:.init(x:8,y:0),control:.zero)}
        else {p.addLine(to:.init(x:tip,y:r.midY));p.addLine(to:.zero)}
        p.closeSubpath();return p
    }
}
