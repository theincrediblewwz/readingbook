import SwiftUI
import AppKit
import Observation
import ReadingCore

/// Only the axis drawing observes these values. Panning does not change the
/// shared filter or cause the workbench to publish a new projection.
@MainActor @Observable final class TimelineBrowsingMemory {
    private struct Key: Hashable { let part: String; let axis: String }
    private var ranges: [Key: ClosedRange<Double>] = [:]

    func range(part: String, axis: String) -> ClosedRange<Double>? { ranges[Key(part: part, axis: axis)] }

    func binding(part: String, axis: String) -> Binding<ClosedRange<Double>?> {
        let key = Key(part: part, axis: axis)
        return Binding(get: { self.ranges[key] }, set: { self.ranges[key] = $0 })
    }

    func snapshot() -> TimelineBrowsingMemory {
        let copy = TimelineBrowsingMemory()
        copy.ranges = ranges
        return copy
    }
}

/// SwiftUI's stepped Slider traps when the interval is shorter than one step.
/// Keep a single-point query exact and expose its value without a fake range.
struct TimelineAccessibleTimeControl: View {
    var value: Binding<Double>
    let bounds: ClosedRange<Double>
    let title: String
    var format: (Double) -> String
    var body: some View {
        if bounds.upperBound - bounds.lowerBound > 1_000 {
            // SwiftUI materializes a tick for every step (also while building
            // its AX tree). A valid broad time query can contain billions of
            // steps. Keep the interval continuous and round only the chosen
            // value; don't allocate a tick list or narrow the saved range.
            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(bounds.upperBound, max(bounds.lowerBound, $0.rounded())) }), in: bounds) { Text(title) }
                .accessibilityValue(format(value.wrappedValue))
                .accessibilityAdjustableAction { direction in
                    let delta = direction == .increment ? 1.0 : -1.0
                    value.wrappedValue = min(bounds.upperBound, max(bounds.lowerBound, value.wrappedValue.rounded() + delta))
                }
        } else if bounds.upperBound - bounds.lowerBound >= 1 {
            Slider(value: value, in: bounds, step: 1) { Text(title) }
                .accessibilityValue(format(value.wrappedValue))
        } else {
            Text(format(value.wrappedValue)).accessibilityLabel(title).accessibilityValue(format(value.wrappedValue))
        }
    }
}

/// One time axis, two independent endpoints. Event dots share that same axis.
struct TimelineRangeControl: View {
    @Binding var lower: Double
    @Binding var upper: Double
    @Binding var storedViewport: ClosedRange<Double>?
    let bounds: ClosedRange<Double>
    let events: [KnowledgeEvent]
    let selectedID: String?
    let select: (String) -> Void
    var cursor: Binding<Double>? = nil
    var label: (Double) -> String = { TimelineRangeControl.yearLabel(Int($0)) }
    var usesRecordedDateTicks = false
    var monthSpacing: TimelineMonthSpacing? = nil
    var preservesSourceOrder = false
    var hierarchy: [TimelineHierarchy.Band] = []
    var dateEvidence: [String: TimelineDateEvidence] = [:]
    var annotations: [TimelineRangeAnnotation] = []
    var additionalMilestones: [TimelineRangeAnnotation] = []
    var summary: String? = nil
    var eventCount: Int? = nil
    var showEvents: (() -> Void)? = nil
    var editRange: (() -> Void)? = nil
    var followObject: (() -> Void)? = nil
    var resetSelection: (() -> Void)? = nil
    var annotationSourceUnit: (String) -> SourceUnit? = { _ in nil }
    var openAnnotationSource: ((ReadingEvidenceDestination) -> Void)? = nil
    /// Floating cards pin their actions below one vertical scroll region.
    /// Inline controls retain their natural height and existing parent scroll.
    var panelHeight: CGFloat? = nil
    var leadingContent: AnyView? = nil
    var trailingContent: AnyView? = nil
    var naturalHeightChanged: (CGFloat) -> Void = { _ in }
    var annotationShelfChanged: (CompositionCanvasLayout.TimelineShelf?) -> Void = { _ in }
    var intervalInspection: Binding<TimelineIntervalInspection?>? = nil

    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var cursorOrigin: Double?
    @State private var cursorMapping: AxisMapping?
    @State private var interaction: DragSnapshot?
    @State private var pointerEpoch = 0
    @State private var showsHierarchy = false
    @State private var showsAdditionalMilestones = false
    @State private var inspectedGroupID: String?
    @State private var inspectedInferredDateID: String?
    @State private var localIntervalInspection: TimelineIntervalInspection?
    @State private var measuredHeight: CGFloat?
    @FocusState private var focused: Endpoint?
    private enum Endpoint: Hashable { case lower, upper }
    private let inset: CGFloat = 22
    private let axisY: CGFloat = 35
    private let railHeight: CGFloat = 63
    private let labelHeight: CGFloat = 40
    private let footerHeight: CGFloat = 45

    private var trackHeight: CGFloat { railHeight + labelHeight }

    private struct AxisMapping: Equatable {
        let bounds: ClosedRange<Double>
        let width: CGFloat
        var span: Double { bounds.upperBound - bounds.lowerBound }
        func projected(_ value: Double) -> CGFloat {
            span > 0 ? CGFloat((value - bounds.lowerBound) / span) * width : width / 2
        }
        func x(_ value: Double) -> CGFloat {
            22 + min(width, max(0, projected(value)))
        }
    }
    private struct DragSnapshot {
        let endpoint: Endpoint
        let originPosition: Double
        let mapping: AxisMapping
        let onThumb: Bool
        let eventID: String?
        var didAdjust = false
    }

    private func plot(_ value: Double) -> Double { monthSpacing?.display(value) ?? value }
    private func plot(_ range: ClosedRange<Double>) -> ClosedRange<Double> { plot(range.lowerBound)...plot(range.upperBound) }
    private func stored(_ position: Double) -> Double { monthSpacing?.stored(position) ?? position }
    private func plotLabel(_ position: Double) -> String {
        label(monthSpacing.map { $0.stored(position).rounded() } ?? position)
    }
    // The return bookmark uses stored coordinates, independent of spacing,
    // window width, and the current display projection.
    private var viewport: ClosedRange<Double>? {
        get { storedViewport.map(plot) }
        nonmutating set { storedViewport = newValue.map { stored($0.lowerBound)...stored($0.upperBound) } }
    }
    private var plotSelection: ClosedRange<Double> { plot(lower...max(lower, upper)) }
    private var browsing: TimelineViewport { .init(bounds: plot(bounds), range: viewport) }
    private var includesAdditionalMilestones: Bool {
        showsAdditionalMilestones || inspection.wrappedValue?.showsAdditionalMilestones == true
    }
    private var visibleAnnotations: [TimelineRangeAnnotation] {
        includesAdditionalMilestones ? annotations + additionalMilestones : annotations
    }
    private var inspection: Binding<TimelineIntervalInspection?> { intervalInspection ?? $localIntervalInspection }
    private var inspectedInterval: TimelineAnnotationLayout.Group? {
        guard let current = inspection.wrappedValue, !current.inPopover else { return nil }
        return current.resolve(in: visibleAnnotations)
    }
    private var intervalPopover: Binding<Bool> {
        Binding(get: {
            guard let current = inspection.wrappedValue, current.inPopover else { return false }
            return current.canShow(in: visibleAnnotations)
        }, set: { presented in
            if !presented, inspection.wrappedValue?.inPopover == true { closeInterval() }
        })
    }
    private var annotationShelf: CompositionCanvasLayout.TimelineShelf? {
        if inspectedInterval != nil { return .intervalDetails }
        return visibleAnnotations.isEmpty ? nil : .annotations
    }

    private func measureHeight(_ height: CGFloat) {
        guard PanelContentSizing.changed(from: measuredHeight, to: height) else { return }
        measuredHeight = ceil(height)
    }

    var body: some View {
        Group {
            if let panelHeight {
                GeometryReader { geometry in
                    VStack(spacing: 0) {
                        if annotationShelf != nil {
                            annotatedBody(height: max(0, panelHeight - footerHeight))
                        } else {
                            ScrollView {
                                VStack(spacing: 8) {
                                    if let leadingContent { leadingContent }
                                    hierarchyContent
                                    axisRail()
                                    if let trailingContent { trailingContent }
                                }.frame(maxWidth: .infinity)
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measureHeight($0 + footerHeight) }
                            }.scrollIndicators(.visible).scrollBounceBehavior(.basedOnSize)
                        }
                        Divider().opacity(0.4)
                        footer(mapping: AxisMapping(bounds: browsing.range, width: max(1, geometry.size.width - inset * 2)))
                            .frame(height: footerHeight - 1)
                            .background {
                                browsingInput(width: geometry.size.width).allowsHitTesting(false).accessibilityHidden(true)
                            }
                    }.frame(width: geometry.size.width, height: max(0, panelHeight), alignment: .top)
                        .clipped()
                }.frame(height: max(0, panelHeight))
            } else {
                VStack(spacing: 8) {
                    if let inspectedInterval {
                        intervalDetails(inspectedInterval, dismiss: closeInterval)
                            .frame(height: TimelineIntervalDetails.preferredHeight(count: inspectedInterval.members.count))
                        annotationTracks(active: inspectedInterval)
                    } else {
                        if let leadingContent { leadingContent }
                        hierarchyContent
                        if !visibleAnnotations.isEmpty { annotationTracks() }
                    }
                    axisRail()
                    if let trailingContent { trailingContent }
                }.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measureHeight($0) }
            }
        }
            .onChange(of: bounds) { _, _ in
                cancelInteraction(); inspectedGroupID = nil; inspectedInferredDateID = nil
            }
            .onChange(of: monthSpacing) { _, _ in cancelInteraction() }
            .onChange(of: lower) { _, _ in revealExternalSelection() }
            .onChange(of: upper) { _, _ in revealExternalSelection() }
            .onChange(of: focused) { _, next in
                if let interaction, interaction.onThumb, next != interaction.endpoint { cancelInteraction() }
            }
            .onChange(of: visibleAnnotations, initial: true) { _, values in
                if let selection = inspection.wrappedValue, !selection.canShow(in: values) {
                    inspection.wrappedValue = nil
                }
            }
            .onChange(of: includesAdditionalMilestones, initial: true) { _, show in
                if show { showsAdditionalMilestones = true }
            }
            .task(id: measuredHeight) {
                guard let height = measuredHeight else { return }
                // Applying the measured height can resize an enclosing card.
                // Publish it after the current layout and coalesce transitions.
                do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
                naturalHeightChanged(height)
            }
            .task(id: annotationShelf) {
                let shelf = annotationShelf
                await Task.yield()
                if !Task.isCancelled { annotationShelfChanged(shelf) }
            }
            .popover(isPresented: intervalPopover) {
                if inspection.wrappedValue?.showsAll == true {
                    TimelineIntervalDetails(records: visibleAnnotations, heading: "全部区间", label: label,
                        select: { closeInterval(); select($0) }, sourceUnit: annotationSourceUnit, openSource: openAnnotationSource,
                        dismiss: closeInterval, scroll: inspection.wrappedValue?.scroll)
                        .padding(12).frame(width: 390, height: TimelineIntervalDetails.preferredHeight(count: visibleAnnotations.count) + 24)
                } else if let group = inspection.wrappedValue?.resolve(in: visibleAnnotations) {
                    intervalDetails(group, dismiss: closeInterval)
                        .padding(12).frame(width: 390, height: TimelineIntervalDetails.preferredHeight(count: group.members.count) + 24)
                }
            }
            .onExitCommand {
                if inspectedInterval != nil { closeInterval() }
                else { cancelInteraction() }
            }
            .onDisappear { cancelInteraction(); focused = nil; inspectedGroupID = nil }
    }


    @ViewBuilder private var hierarchyContent: some View {
        if !hierarchy.isEmpty && showsHierarchy {
            let bands = hierarchy.map { band in
                var plotted = band; plotted.range = plot(band.range); return plotted
            }
            TimelineHierarchyStrip(bands: bands, viewport: browsing.range, label: plotLabel, select: select)
        }
    }

    private func annotatedBody(height: CGFloat) -> some View {
        let laneHeight = TimelineRangeTracks.laneHeight
        let preferredUpper = laneHeight + (leadingContent == nil ? 0 : 63)
        let showsLabels = inspectedInterval == nil && height >= preferredUpper + trackHeight
        let reservedRail = min(height, showsLabels ? trackHeight : railHeight)
        let upper = max(0, height - reservedRail)
        return VStack(spacing: 0) {
            if let inspectedInterval {
                let preferred = TimelineIntervalDetails.preferredHeight(count: inspectedInterval.members.count) + laneHeight
                let showBracket = upper >= laneHeight + TimelineIntervalDetails.headerHeight + TimelineIntervalDetails.rowHeight
                intervalDetails(inspectedInterval, dismiss: closeInterval)
                    .frame(height: max(0, upper - (showBracket ? laneHeight : 0))).clipped()
                    .onChange(of: preferred, initial: true) { _, value in measureHeight(value + railHeight + footerHeight) }
                if showBracket {
                    annotationTracks(active: inspectedInterval).frame(height: laneHeight, alignment: .top)
                }
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        if let leadingContent { leadingContent }
                        hierarchyContent
                        annotationTracks()
                        if let trailingContent { trailingContent }
                    }.frame(maxWidth: .infinity)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measureHeight($0 + trackHeight + footerHeight) }
                }.scrollIndicators(.visible).scrollBounceBehavior(.basedOnSize)
                    .frame(height: upper)
            }
            axisRail(showsLabels: showsLabels).frame(height: reservedRail, alignment: .top).clipped()
        }
    }

    private func annotationTracks(active: TimelineAnnotationLayout.Group? = nil) -> some View {
        let values = visibleAnnotations.map { item in
            var plotted = item; plotted.range = plot(item.range); return plotted
        }
        let activeGroup = active.map { group in
            var plotted = group; plotted.annotation.range = plot(group.annotation.range); return plotted
        }
        return TimelineRangeTracks(values: values, viewport: browsing.range, bounds: browsing.bounds,
            selectedID: selectedID, label: plotLabel, select: select, inspect: { group in
                guard let monthSpacing else { inspectInterval(group); return }
                var original = group
                let start = monthSpacing.stored(group.annotation.range.lowerBound).rounded()
                let end = monthSpacing.stored(group.annotation.range.upperBound).rounded()
                original.annotation.range = start...end
                inspectInterval(original)
            },
            showAll: {
                inspection.wrappedValue = .init(nil, values: visibleAnnotations,
                    showsAdditionalMilestones: includesAdditionalMilestones, inPopover: true)
            }, activeGroup: activeGroup)
            .background {
                GeometryReader { geometry in
                    browsingInput(width: geometry.size.width).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    private func inspectInterval(_ group: TimelineAnnotationLayout.Group) {
        if inspectedInterval?.id == group.id { closeInterval(); return }
        let minimum = footerHeight + railHeight + TimelineIntervalDetails.headerHeight + TimelineIntervalDetails.rowHeight
        let inPopover = panelHeight.map { $0 < minimum } ?? false
        withAnimation(ReadingPanelMotion.sizing(reduce: reduceMotion)) {
            inspection.wrappedValue = .init(group, values: visibleAnnotations, showsAdditionalMilestones: includesAdditionalMilestones,
                                            inPopover: inPopover)
        }
    }

    private func closeInterval() {
        withAnimation(ReadingPanelMotion.sizing(reduce: reduceMotion)) { inspection.wrappedValue = nil }
    }

    private func intervalDetails(_ group: TimelineAnnotationLayout.Group, dismiss: @escaping () -> Void) -> some View {
        let values = visibleAnnotations
        return TimelineIntervalDetails(records: group.members.compactMap { values.indices.contains($0) ? values[$0] : nil },
            heading: timelineIntervalLabel(group.annotation.range, label: label), label: label, select: select,
            sourceUnit: annotationSourceUnit, openSource: openAnnotationSource, dismiss: dismiss, scroll: inspection.wrappedValue?.scroll)
            .id(group.id)
    }

    private var eventRecords: [TimelineEventLayout.Record] {
        events.enumerated().map { index, event in
            .init(id: event.id, title: event.name, value: event.startYear.map { plot(Double($0)) },
                  endValue: event.endYear.map { plot(Double($0)) },
                  sourceOrderRank: preservesSourceOrder ? index : nil)
        }
    }

    private func estimateWindows(_ records: [TimelineEventLayout.Record], mapping: AxisMapping) -> Path {
        let possibleWindows = Set(records.compactMap { record -> ClosedRange<Double>? in
            guard dateEvidence[record.id]?.isPossibleWindow == true, let range = record.range,
                  range.lowerBound < range.upperBound else { return nil }
            return range
        })
        return Path { path in
            let y = axisY - 8
            for span in possibleWindows {
                let start = max(mapping.bounds.lowerBound, span.lowerBound)
                let end = min(mapping.bounds.upperBound, span.upperBound)
                guard start < end else { continue }
                let left = mapping.x(start), right = mapping.x(end)
                path.move(to: CGPoint(x: left, y: y))
                path.addLine(to: CGPoint(x: right, y: y))
                for endpoint in [span.lowerBound, span.upperBound] where mapping.bounds.contains(endpoint) {
                    let x = mapping.x(endpoint)
                    path.move(to: CGPoint(x: x, y: y - 2))
                    path.addLine(to: CGPoint(x: x, y: y + 3))
                }
            }
        }
    }

    private func axisRail(showsLabels: Bool = true) -> some View {
        let plotHeight = showsLabels ? trackHeight : railHeight
        return GeometryReader { geometry in
            let mapping = AxisMapping(bounds: browsing.range, width: max(1, geometry.size.width - inset * 2))
            let selection = plotSelection
            let startX = mapping.x(selection.lowerBound), endX = mapping.x(selection.upperBound)
            let records = eventRecords
            let continuingRanges = Set(dateEvidence.values.lazy.filter(\.isPossibleWindow).map(\.id))
            let groups = TimelineEventLayout.groups(records,
                viewport: mapping.bounds, width: mapping.width, selectedID: selectedID,
                includeEdgeLabels: true, continuingRangeIDs: continuingRanges)
            let dateCounts = Dictionary(uniqueKeysWithValues: groups.map { group in
                (group.id, TimelineDateCounts(records: group.records, dates: dateEvidence))
            })
            let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            let widths = Dictionary(groups.map { group in
                let labelWidth = Double((group.representative.title as NSString).size(withAttributes: [.font: font]).width) + (group.records.count > 1 ? 42 : 16)
                let dateWidth = group.records.count > 1
                    ? (dateCounts[group.id]?.labels.reduce(0) { $0 + TimelineDatePill.width(of: $1.text) + 3 } ?? 0)
                    : (dateEvidence[group.representative.id].map { TimelineDatePill.width(of: $0.caption) } ?? 0)
                return (group.representative.id, max(labelWidth, dateWidth))
            }, uniquingKeysWith: { first, _ in first })
            let labels = TimelineEventLayout.labels(groups, width: mapping.width, measuredWidths: widths,
                projectedTrack: mapping.projected(browsing.bounds.lowerBound)...mapping.projected(browsing.bounds.upperBound))
            let start = thumbCenter(.lower, mapping: mapping), end = thumbCenter(.upper, mapping: mapping)
            ZStack(alignment: .topLeading) {
                Capsule().fill(Palette.line).frame(width: mapping.width, height: 2).offset(x: inset, y: axisY - 1)
                Capsule().fill(Palette.accent.opacity(0.58)).frame(width: max(2, endX - startX), height: 2).offset(x: startX, y: axisY - 1)
                Canvas { context, _ in
                    let windows = estimateWindows(records, mapping: mapping)
                    context.stroke(windows, with: .color(Palette.copper.opacity(0.9)),
                                   style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 3]))
                    for group in groups where group.x >= -16 && group.x <= mapping.width + 16 {
                        let radius: CGFloat = group.isSelected ? 6 : group.records.count > 1 ? 4 : 3.5
                        let point = CGPoint(x: inset + group.x, y: axisY)
                        let dot = CGRect(x: point.x-radius, y: point.y-radius, width: radius*2, height: radius*2)
                        context.fill(Path(ellipseIn: dot.insetBy(dx:-2,dy:-2)), with:.color(Palette.surface))
                        let count = dateCounts[group.id]?.inferences ?? 0
                        let fill = count == group.records.count ? Palette.copper : (group.isSelected ? Palette.accent : Palette.ink.opacity(0.72))
                        context.fill(Path(ellipseIn: dot), with: .color(fill))
                        if count > 0 && count < group.records.count {
                            context.stroke(Path(ellipseIn: dot.insetBy(dx: -2, dy: -2)), with: .color(Palette.copper), lineWidth: 1.2)
                        }
                    }
                    if let cursor, mapping.bounds.contains(plot(cursor.wrappedValue)) {
                        let x=mapping.x(plot(cursor.wrappedValue))
                        var pin=Path();pin.move(to:.init(x:x,y:axisY-11));pin.addLine(to:.init(x:x,y:axisY-5))
                        context.stroke(pin,with:.color(Palette.accent.opacity(0.7)),lineWidth:2)
                    }
                }.mask(TimelineEdgeMask(inset: inset - 12, fade: 12))
                    .allowsHitTesting(false).accessibilityHidden(true)
                Path { path in
                    for center in [start, end] where center.y != axisY {
                        path.move(to: center)
                        path.addLine(to: CGPoint(x: center.x, y: axisY))
                    }
                }.stroke(Palette.accent.opacity(0.65), lineWidth: 1.5).allowsHitTesting(false).accessibilityHidden(true)
                thumb(.lower, center: start, visible: mapping.bounds.contains(selection.lowerBound))
                thumb(.upper, center: end, visible: mapping.bounds.contains(selection.upperBound))
                ForEach(tickLabels(mapping, records: records), id: \.value) { tick in
                    Text(tick.text).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize().frame(width: 0, alignment: tick.alignment)
                        .position(x: mapping.x(tick.value), y: 8).allowsHitTesting(false)
                }
                if showsLabels { eventLabels(labels, dateCounts: dateCounts, width: mapping.width).offset(x: inset, y: railHeight) }
                if let group = groups.first(where: { $0.id == inspectedGroupID }),
                   (0...Double(mapping.width)).contains(group.x) || labels.contains(where: { $0.id == group.id }) {
                    Color.clear.frame(width:1,height:1)
                        .popover(isPresented:Binding(get:{inspectedGroupID==group.id},set:{if !$0 {inspectedGroupID=nil}})) {
                            TimelineEventGroupContents(group: group, location: group.includesContinuingRange ? "此处及跨入画面的推测范围"
                                : (group.representative.value.map(plotLabel) ?? "同一时间位置"),
                                dates: dateEvidence, sourceUnit: annotationSourceUnit,
                                openSource: openTimelineSourceAfterClosing({ inspectedGroupID = nil }, follow: openAnnotationSource)) { id in
                                    inspectedGroupID = nil
                                    select(id)
                                }
                        }.position(x: inset + min(mapping.width, max(0, group.x)), y: axisY)
                }
                if let id = inspectedInferredDateID, let date = dateEvidence[id],
                   let group = groups.first(where: { $0.records.contains { $0.id == id } }) {
                    Color.clear.frame(width: 1, height: 1)
                        .popover(isPresented: Binding(get: { inspectedInferredDateID == id }, set: { if !$0 { inspectedInferredDateID = nil } })) {
                            TimelineDateDetails(date: date, sourceUnit: annotationSourceUnit,
                                openSource: openTimelineSourceAfterClosing({ inspectedInferredDateID = nil }, follow: openAnnotationSource))
                        }.position(x: inset + min(mapping.width, max(0, group.x)), y: axisY)
                }
                if panelHeight == nil {
                    footer(mapping: mapping).frame(width: geometry.size.width, height: 40)
                        .position(x: geometry.size.width / 2, y: trackHeight + 24)
                }
            }
            .overlay(alignment:.topLeading) {
                TimelinePointerInput(epoch:pointerEpoch, railHeight: railHeight,
                    begin:{begin(at:$0,mapping:mapping,groups:groups)},drag:{change(by:$0,ended:$1,mapping:mapping)},
                    click:{finishClick(mapping:mapping,groups:groups)},cancel:{cancelInteraction()},
                    pan:{delta in pan(by: delta, width: mapping.width)},
                    zoom:{factor,x in cancelInteraction();viewport=browsing.zoomed(by:factor,anchor:Double((x-inset)/max(1,mapping.width))).range})
                    .frame(height: panelHeight == nil ? trackHeight + 48 : plotHeight).accessibilityHidden(true)
                    .help("在轴线和事件名称周围横向双指滑动即可浏览；纵向滑动滚动卡片。拖动端点改变筛选，点击事件点或名称定位。")
            }
            .transaction {$0.animation=nil}
            .onChange(of:geometry.size.width) {_,_ in cancelInteraction();cursorOrigin=nil}
        }.frame(height: panelHeight == nil ? trackHeight + 48 : plotHeight)
    }

    private func eventLabels(_ labels: [TimelineEventLayout.Label], dateCounts: [String: TimelineDateCounts], width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(labels) { placement in
                let group = placement.group
                let date = dateEvidence[group.representative.id]
                let counts = dateCounts[group.id]
                let showsDate = counts?.isEmpty == false
                VStack(spacing: 1) {
                    Button {
                        if group.records.count > 1 { inspectedGroupID = group.id }
                        else { select(group.representative.id) }
                    } label: {
                        HStack(spacing: 3) {
                            Text(group.representative.title).lineLimit(showsDate ? 1 : 2).multilineTextAlignment(.center)
                            if group.records.count > 1 {
                                Text("+\(group.records.count - 1)").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                            }
                        }.font(.system(size: 13, weight: group.isSelected ? .semibold : .medium))
                            .foregroundStyle(group.isSelected ? Palette.accent : Palette.ink)
                            .frame(maxWidth: .infinity, minHeight: showsDate ? 18 : labelHeight)
                            .contentShape(RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(ReadingQuietButtonStyle())
                        .help(group.includesContinuingRange ? "其中有从更早时间跨入画面的推测。" :
                            (group.records.count > 1 ? "同一时间位置有\(group.records.count)条记录，点击查看完整名称。" : group.representative.title + "，点击选中事件。"))
                        .accessibilityLabel("时间事件：" + group.representative.title + (group.records.count > 1 ?
                            (group.includesContinuingRange ? "，共\(group.records.count)条，含跨入范围" : "，同处\(group.records.count)条记录") : ""))
                        .accessibilityValue(group.isSelected ? "已选中" : "")
                    if let counts, !counts.isEmpty, group.records.count > 1 {
                        Button { inspectedGroupID = group.id } label: {
                            HStack(spacing: 3) {
                                ForEach(counts.labels, id: \.kind) { label in
                                    TimelineDatePill(title: label.text, kind: label.kind, compact: true)
                                }
                            }
                        }.buttonStyle(ReadingQuietButtonStyle(radius: 8))
                            .accessibilityLabel(counts.caption)
                            .accessibilityIdentifier((counts.agreements == 0 ? "inferred-date-group-" : "timeline-date-types-") + group.id)
                            .help("逐条查看日期和原文依据")
                    } else if let date {
                        TimelineDateBadge(date: date, sourceUnit: annotationSourceUnit, openSource: openAnnotationSource, axisLabel: true)
                    }
                }.frame(width: placement.width, height: labelHeight)
                    .position(x: placement.x + placement.width / 2, y: labelHeight / 2)
            }
        }.frame(width: width, height: labelHeight).clipped().contentShape(Rectangle()).mask(TimelineEdgeMask())
    }

    private func pan(by delta: CGFloat, width: CGFloat) {
        let current = browsing
        let next = current.panned(by: -Double(delta / max(1, width)) * current.span).range
        guard next != current.range else { return }
        if interaction != nil || cursorOrigin != nil { cancelInteraction() }
        viewport = next
    }

    private func browsingInput(width: CGFloat) -> some View {
        let mapping = AxisMapping(bounds: browsing.range, width: max(1, width - inset * 2))
        return TimelinePointerInput(epoch: pointerEpoch, railHeight: 0, begin: { _ in }, drag: { _, _ in }, click: {}, cancel: {},
            pan: { delta in pan(by: delta, width: mapping.width) },
            zoom: { factor, x in cancelInteraction(); viewport = browsing.zoomed(by: factor, anchor: Double((x - inset) / max(1, mapping.width))).range })
    }

    private func footer(mapping: AxisMapping) -> some View {
        HStack(spacing:8) {
            if let summary {
                if let editRange {
                    Button(action:editRange) { Label(summary,systemImage:"arrow.left.and.right").font(.system(size:12,weight:.medium)).lineLimit(1).frame(minHeight:40) }
                        .buttonStyle(ReadingQuietButtonStyle()).help("设置起止范围："+summary).accessibilityLabel("设置起止范围")
                } else {Text(summary).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1)}
            }
            if let showEvents {
                Button(action:showEvents) {
                    Label("\(eventCount ?? events.count)",systemImage:"magnifyingglass").font(.system(size:12,weight:.medium)).fixedSize().frame(minHeight:40)
                }.buttonStyle(ReadingQuietButtonStyle()).help("查看全部事件的完整名称与出处").accessibilityLabel("查看全部\(eventCount ?? events.count)个事件")
            }
            if let followObject {
                Button(action:followObject) { Image(systemName:"person.crop.circle").frame(width:36,height:40) }
                    .buttonStyle(ReadingQuietButtonStyle()).help("跟随人物或地点：选中对象，查看其有据的位置").accessibilityLabel("跟随对象")
            }
            Menu {
                Button("放大时间轴") {cancelInteraction();viewport=browsing.zoomed(by:0.5).range}.disabled(browsing.span<=min(1,browsing.bounds.upperBound-browsing.bounds.lowerBound))
                Button("缩小时间轴") {cancelInteraction();viewport=browsing.zoomed(by:2).range}.disabled(browsing.isFull)
                Button("显示整条时间轴") {cancelInteraction();viewport=nil}.disabled(browsing.isFull)
                Button("定位筛选范围") {cancelInteraction();viewport=browsing.showing(plotSelection).range}.disabled(bounds.lowerBound==bounds.upperBound)
                if let resetSelection { Button("重置时间筛选") { cancelInteraction(); resetSelection() } }
                if !hierarchy.isEmpty { Toggle("显示区间分组",isOn:$showsHierarchy) }
                if !additionalMilestones.isEmpty {
                    Toggle("显示附加事件标记", isOn: Binding(get: { includesAdditionalMilestones }, set: { show in
                        showsAdditionalMilestones = show
                        if !show, inspection.wrappedValue?.showsAdditionalMilestones == true { closeInterval() }
                    }))
                }
            } label: { Image(systemName:"ellipsis").frame(width:36,height:36) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).modifier(ReadingHoverSurface())
                .fixedSize().help("时间轴浏览与分组：放大、平移、恢复范围").accessibilityLabel("时间轴浏览选项")
            Spacer(minLength:4)
            if let cursor {
                Label(label(cursor.wrappedValue),systemImage:"mappin.circle").font(.system(size:13,weight:.semibold)).foregroundStyle(Palette.accent)
                    .lineLimit(1).padding(.horizontal,6).frame(minHeight:40).contentShape(Capsule())
                    .overlay {
                        GraphPointerBridge(enabled:upper>lower,movable:upper>lower,resetID:pointerEpoch,click:{_ in},drag:{delta,ended in
                            moveCursor(cursor,by:delta.width,ended:ended,mapping:mapping)
                        },cancel:{cursorOrigin=nil;cursorMapping=nil})
                    }.accessibilityRepresentation {
                        TimelineAccessibleTimeControl(value: Binding(get: { plot(cursor.wrappedValue) }, set: { cursor.wrappedValue = stored($0).rounded() }),
                            bounds: plotSelection, title: "当前时间", format: plotLabel)
                    }.help("当前时间：\(label(cursor.wrappedValue))。左右拖动可浏览此时的记录；不改变筛选范围。")
            }
            Image(systemName:"info.circle").foregroundStyle(.secondary).font(.system(size:12))
                .help("空间不足时，可从事件清单查看完整名称。两个端点控制筛选；浏览与缩放保留当前地图筛选。")
        }.padding(.horizontal,4)
    }
    private func revealExternalSelection() {
        guard interaction == nil, cursorOrigin == nil, viewport != nil,
              !browsing.range.contains(plotSelection.lowerBound) || !browsing.range.contains(plotSelection.upperBound) else { return }
        viewport = browsing.showing(plotSelection).range
    }

    private struct TickLabel {
        let value: Double
        let text: String
        let alignment: Alignment
        let frame: CGRect
    }

    private func tickLabels(_ mapping: AxisMapping, records: [TimelineEventLayout.Record]) -> [TickLabel] {
        let positions: [Double]
        if mapping.span == 0 { positions = [mapping.bounds.lowerBound] }
        else if usesRecordedDateTicks {
            // The ordinal distance between two dated records can include
            // empty slots in an unfamiliar calendar. Label actual dates.
            let visible = Set(records.flatMap { [$0.value, $0.endValue].compactMap { $0 } } + [plot(lower), plot(upper)])
                .filter(mapping.bounds.contains).sorted()
            positions = visible.count <= 5 ? visible : (0...4).map { visible[$0 * (visible.count - 1) / 4] }
        } else {
            positions = (0...4).map { mapping.bounds.lowerBound + mapping.span * Double($0) / 4 }
        }
        guard !positions.isEmpty else { return [] }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let candidates = positions.map { value -> TickLabel in
            let text = plotLabel(value.rounded())
            let width = ceil((text as NSString).size(withAttributes: [.font: font]).width)
            let x = mapping.x(value)
            let left = x - width / 2 < inset
            let right = x + width / 2 > inset + mapping.width
            return TickLabel(value: value, text: text, alignment: left ? .leading : right ? .trailing : .center,
                frame: CGRect(x: left ? x : right ? x - width : x - width / 2, y: 0, width: width, height: 20))
        }
        var chosen = [candidates[0]]
        let priority = [candidates.count - 1, candidates.count / 2] + Array(candidates.indices.dropFirst())
        for index in priority {
            let tick = candidates[index]
            if chosen.allSatisfy({ $0.text != tick.text && $0.frame.insetBy(dx: -6, dy: 0).intersection(tick.frame).isNull }) {
                chosen.append(tick)
            }
        }
        return chosen.sorted { $0.value < $1.value }
    }

    private func thumb(_ endpoint: Endpoint, center: CGPoint, visible: Bool) -> some View {
        let isLower = endpoint == .lower
        let current = isLower ? lower : upper
        return Circle().fill(Palette.surface)
            .overlay(Circle().stroke(Palette.accent.opacity(0.7), lineWidth: 2))
            .overlay(Circle().stroke(focused == endpoint || interaction?.endpoint == endpoint ? Palette.copper : Palette.accent.opacity(0.55), lineWidth: 1))
            .shadow(color: Palette.accent.opacity(0.14), radius: 4, y: 1)
            .frame(width: 20, height: 20).padding(12).contentShape(Rectangle())
            .focusable(visible || interaction?.endpoint == endpoint).focused($focused, equals: endpoint)
            .focusEffectDisabled()
            .onKeyPress(.leftArrow) { adjust(endpoint, by: -1); return .handled }
            .onKeyPress(.rightArrow) { adjust(endpoint, by: 1); return .handled }
            .help("\(isLower ? "起点" : "终点")：\(label(current))；可拖动或使用方向键")
            .accessibilityRepresentation {
                TimelineAccessibleTimeControl(value: Binding(get: { plot(endpoint == .lower ? lower : upper) }, set: {
                    cancelInteraction(); set(endpoint, to: stored($0))
                }), bounds: browsing.bounds, title: isLower ? "时间范围起点" : "时间范围终点", format: plotLabel)
            }.position(center)
            .opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
    }

    private func thumbCenter(_ endpoint: Endpoint, mapping: AxisMapping) -> CGPoint {
        let isLower = endpoint == .lower
        let selection = plotSelection
        let startX = mapping.x(selection.lowerBound), endX = mapping.x(selection.upperBound)
        let bothVisible = mapping.bounds.contains(selection.lowerBound) && mapping.bounds.contains(selection.upperBound)
        // Separate close grips in place, so they stay on the same time coordinates.
        let lift = bothVisible ? 12 * min(1, max(0, (44 - (endX - startX)) / 24)) : 0
        return CGPoint(x: isLower ? startX : endX, y: axisY + (isLower ? -lift : lift))
    }

    private func thumbDistance(_ endpoint: Endpoint, from point: CGPoint, mapping: AxisMapping) -> CGFloat {
        guard mapping.bounds.contains(plot(endpoint == .lower ? lower : upper)) else { return .infinity }
        let center = thumbCenter(endpoint, mapping: mapping)
        let dx = point.x - center.x, dy = point.y - center.y
        guard abs(dx) <= 22, abs(dy) <= 22 else { return .infinity }
        return dx * dx + dy * dy
    }

    private func begin(at point: CGPoint, mapping: AxisMapping, groups: [TimelineEventLayout.Group]) {
        let startDistance = thumbDistance(.lower, from: point, mapping: mapping)
        let endDistance = thumbDistance(.upper, from: point, mapping: mapping)
        let endpoint: Endpoint = startDistance <= endDistance ? .lower : .upper
        let onThumb = min(startDistance, endDistance).isFinite
        let nearest = groups.compactMap { group -> (String, CGFloat)? in
            guard (0...mapping.width).contains(group.x) else { return nil }
            return (group.representative.id, abs(inset + group.x - point.x))
        }.min { $0.1 < $1.1 }
        interaction = DragSnapshot(endpoint: endpoint, originPosition: plot(endpoint == .lower ? lower : upper),
                                   mapping: mapping, onThumb: onThumb,
                                   eventID: nearest.flatMap { $0.1 <= 8 ? $0.0 : nil })
        focused = onThumb ? endpoint : nil
    }
    private func change(by delta: CGSize, ended: Bool, mapping: AxisMapping) {
        guard var snapshot = interaction else { return }
        guard snapshot.mapping.width == mapping.width, !snapshot.onThumb || snapshot.mapping == mapping else { cancelInteraction(); return }
        // Width, date span and year origin belong to the mouse-down snapshot.
        // A moving thumb or a model update never becomes the next drag origin.
        if snapshot.didAdjust || abs(delta.width) > 3 {
            if !snapshot.didAdjust { snapshot.didAdjust = true; interaction = snapshot }
            if snapshot.onThumb {
                let position = snapshot.originPosition + Double(delta.width / max(1, snapshot.mapping.width)) * snapshot.mapping.span
                set(snapshot.endpoint, to: stored(position))
            } else {
                viewport = TimelineViewport(bounds: browsing.bounds, range: snapshot.mapping.bounds)
                    .panned(by: -Double(delta.width / max(1, snapshot.mapping.width)) * snapshot.mapping.span).range
            }
        }
        if ended { interaction = nil }
    }
    private func finishClick(mapping: AxisMapping, groups: [TimelineEventLayout.Group]) {
        guard let snapshot = interaction else { return }
        guard snapshot.mapping == mapping else { cancelInteraction(); return }
        interaction = nil
        if snapshot.onThumb { return }
        if let eventID = snapshot.eventID {
            if let group = groups.first(where: { $0.records.contains { $0.id == eventID } }) {
                if group.records.count > 1 { inspectedGroupID = group.id }
                else { selectAndInspect(eventID) }
            }
        }
        // A blank click is not a filter edit. Only its two handles own that query.
    }
    private func selectAndInspect(_ id: String) {
        select(id)
        if dateEvidence[id] != nil { inspectedInferredDateID = id }
    }
    private func cancelInteraction() {
        // Keep the last displayed filter; only end ownership of this gesture.
        // Changing the epoch also drops AppKit's origin, so later events from
        // the same held mouse button cannot start another interaction.
        interaction = nil; cursorOrigin = nil; cursorMapping = nil; pointerEpoch &+= 1
    }
    private func adjust(_ endpoint: Endpoint, by delta: Double) {
        cancelInteraction(); set(endpoint, to: stored(plot(endpoint == .lower ? lower : upper) + delta))
    }
    private func set(_ endpoint: Endpoint, to value: Double) {
        let value = min(bounds.upperBound, max(bounds.lowerBound, value.rounded()))
        // Rounded years/narrative positions often stay unchanged across many
        // pointer events. Avoid publishing an identical shared time snapshot.
        if endpoint == .lower {
            let next = min(value, upper); if lower != next { lower = next }
        } else {
            let next = max(value, lower); if upper != next { upper = next }
        }
    }
    private func moveCursor(_ cursor: Binding<Double>, by delta: CGFloat, ended: Bool, mapping: AxisMapping) {
        if cursorOrigin == nil { cursorOrigin = cursor.wrappedValue; cursorMapping = mapping }
        guard cursorMapping == mapping, let cursorOrigin else { cancelInteraction(); return }
        let position = plot(cursorOrigin) + Double(delta / max(1, mapping.width)) * mapping.span
        let next = min(upper, max(lower, stored(position).rounded()))
        if cursor.wrappedValue != next { cursor.wrappedValue = next }
        if ended { self.cursorOrigin = nil; cursorMapping = nil }
    }
    static func yearLabel(_ year: Int) -> String { year < 0 ? "公元前\(-year)年" : "\(year)年" }
}

/// A single receiver owns a press across both moving thumbs and the track.
/// Geometry changes invalidate its epoch; Escape and loss of window focus drop
/// the native origin immediately, before another drag/up event can arrive.
private struct TimelinePointerInput: NSViewRepresentable {
    let epoch: Int
    let railHeight: CGFloat
    let begin: (CGPoint) -> Void
    let drag: (CGSize, Bool) -> Void
    let click: () -> Void
    let cancel: () -> Void
    let pan: (CGFloat) -> Void
    let zoom: (Double, CGFloat) -> Void
    func makeNSView(context: Context) -> PointerView { PointerView() }
    func updateNSView(_ view: PointerView, context: Context) {
        view.railHeight = railHeight
        view.begin = begin; view.drag = drag; view.click = click; view.cancel = cancel; view.pan = pan; view.zoom = zoom
        view.configure(epoch: epoch)
    }
    static func dismantleNSView(_ view: PointerView, coordinator: ()) { view.invalidate() }

    final class PointerView: NSView {
        var railHeight: CGFloat = 0
        var begin: ((CGPoint) -> Void)?
        var drag: ((CGSize, Bool) -> Void)?
        var click: (() -> Void)?
        var cancel: (() -> Void)?
        var pan: ((CGFloat) -> Void)?
        var zoom: ((Double, CGFloat) -> Void)?
        private var epoch: Int?
        private var origin: CGPoint?
        private var didDrag = false
        private var escapeMonitor: Any?
        private var scrollMonitor: Any?
        private var windowObserver: NSObjectProtocol?
        private var appObserver: NSObjectProtocol?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            // The broad scroll region includes event labels and the footer,
            // but their ordinary clicks still belong to the SwiftUI buttons.
            let local = convert(point, from: superview)
            return local.y < railHeight ? super.hitTest(point) : nil
        }
        func configure(epoch: Int) {
            if self.epoch != epoch { stopTracking(); self.epoch = epoch }
        }
        override func mouseDown(with event: NSEvent) {
            stopTracking(); origin = event.locationInWindow; didDrag = false
            begin?(convert(event.locationInWindow, from: nil))
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53, let self, self.origin != nil,
                      event.window == nil || event.window === self.window else { return event }
                self.cancelTracking(); return nil
            }
        }
        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            let delta = CGSize(width: event.locationInWindow.x - origin.x, height: origin.y - event.locationInWindow.y)
            guard didDrag || hypot(delta.width, delta.height) >= 4 else { return }
            didDrag = true; drag?(delta, false)
        }
        override func mouseUp(with event: NSEvent) {
            guard let origin else { return }
            let delta = CGSize(width: event.locationInWindow.x - origin.x, height: origin.y - event.locationInWindow.y)
            let endedDrag = didDrag || hypot(delta.width, delta.height) >= 4; stopTracking()
            if endedDrag { drag?(delta, true) } else { click?() }
        }
        override func scrollWheel(with event: NSEvent) {
            if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), abs(event.scrollingDeltaX) > 0 {
                pan?(event.scrollingDeltaX)
            } else if let scroll = enclosingScrollView {
                // A compact floating card owns the vertical scroll. Forward
                // through the native bridge rather than letting the map eat it.
                scroll.scrollWheel(with: event)
            } else { super.scrollWheel(with: event) }
        }
        override func magnify(with event: NSEvent) {
            zoom?(Double(exp(-event.magnification)), convert(event.locationInWindow, from: nil).x)
        }
        private func stopTracking() {
            origin = nil; didDrag = false
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor); self.escapeMonitor = nil }
        }
        private func cancelTracking() {
            guard origin != nil else { return }
            stopTracking(); cancel?()
        }
        override func cancelOperation(_ sender: Any?) {
            if origin != nil { cancelTracking() } else { super.cancelOperation(sender) }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); stopTracking(); removeObservers()
            guard let window else { return }
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // The hosting view can report a visibleRect that extends into
                // adjacent phase chips and controls. Own only the rail itself.
                guard let self, event.window === self.window, !self.isHiddenOrHasHiddenAncestor,
                      abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), abs(event.scrollingDeltaX) > 0,
                      self.bounds.intersection(self.visibleRect).contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                self.pan?(event.scrollingDeltaX)
                return nil
            }
            windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.cancelTracking() } }
            appObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.cancelTracking() } }
        }
        private func removeObservers() {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor); self.scrollMonitor = nil }
            if let windowObserver { NotificationCenter.default.removeObserver(windowObserver); self.windowObserver = nil }
            if let appObserver { NotificationCenter.default.removeObserver(appObserver); self.appObserver = nil }
        }
        func invalidate() { stopTracking(); removeObservers(); begin = nil; drag = nil; click = nil; cancel = nil; pan = nil; zoom = nil }
        deinit {
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
            if let appObserver { NotificationCenter.default.removeObserver(appObserver) }
        }
    }
}
