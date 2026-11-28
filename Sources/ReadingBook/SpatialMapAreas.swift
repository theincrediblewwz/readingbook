import MapKit
import ReadingCore
import SwiftUI

struct SpatialMapAreas: MapContent {
    let areas: [SpatialArea]
    let selection: Set<String>
    @Binding var inspected: String?
    let select: (String) -> Void
    let follow: (ReadingEvidenceDestination, String) -> Void
    var showsPopover = true

    static let labelWidth: CGFloat = 170
    private let outline = Color(red: 0.13, green: 0.42, blue: 0.66)

    var body: some MapContent {
        ForEach(areas) { area in
            let active = selection.contains(area.eventID) || inspected == area.id
            let ring = area.coordinates.map(\.mapCoordinate)
            MapPolygon(coordinates: ring)
                .foregroundStyle(outline.opacity(active ? 0.24 : 0.12))
                .stroke(outline.opacity(active ? 0.98 : 0.78), style: StrokeStyle(lineWidth: active ? 3 : 1.6, lineJoin: .round, dash: [7, 5]))
                .mapOverlayLevel(level: .aboveRoads)
            Annotation("", coordinate: area.labelCoordinate.mapCoordinate, anchor: .center) {
                Button {
                    if inspected == area.id { inspected = nil }
                    else { inspected = area.id; select(area.eventID) }
                } label: {
                    Label(area.title, systemImage: "square.dashed")
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(active ? Palette.accent : Palette.ink)
                        .padding(.horizontal, 9).frame(minHeight: 32)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(outline.opacity(active ? 0.9 : 0.44), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }.buttonStyle(ReadingQuietButtonStyle())
                    .frame(maxWidth: Self.labelWidth)
                    .help("范围示意 · 点开查看支持这些方位的原文")
                    .accessibilityLabel("查看范围 \(area.title)")
                    .accessibilityIdentifier("spatial-area-" + area.id)
                    .popover(isPresented: Binding(get: { showsPopover && inspected == area.id }, set: { open in
                        if showsPopover, !open, inspected == area.id { inspected = nil }
                    }), arrowEdge: .top) {
                        SpatialAreaDetails(area: area, follow: { follow($0, area.id) })
                            .frame(width: 360).readingFittedHeight(maximum: 380)
                    }
            }.annotationTitles(.hidden)
        }
    }
}

struct SpatialAreaDetails: View {
    @EnvironmentObject private var typography: ReadingTypographySettings
    let area: SpatialArea
    var pinsFirstSource = false
    let follow: (ReadingEvidenceDestination) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView { details }
            if pinsFirstSource, let source = area.sourceDestinations.first {
                VStack(alignment: .leading, spacing: 0) {
                    Divider()
                    entry(source, index: 0).link.padding(.horizontal, 16).padding(.vertical, 4)
                }.frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight("area.source")
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("范围示意", systemImage: "square.dashed").font(.system(size: 13)).foregroundStyle(.secondary)
            Text(area.title).font(typography.font(for: .knowledge, weight: .semibold, scale: 1.12))
            Text(area.placeNames.joined(separator: " · "))
                .font(typography.font(for: .knowledge, weight: .medium)).foregroundStyle(Palette.accent)
            Text(area.explanation).font(typography.font(for: .knowledge)).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if area.timeMatch == .unknown || area.timeMatch == .possible {
                Label("时间范围待核对", systemImage: "clock.badge.questionmark").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            ForEach(Array(area.sourceDestinations.enumerated()), id: \.offset) { index, source in
                Divider()
                entry(source, index: index, showsLink: index != 0 || !pinsFirstSource)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).readingPanelHeight()
    }

    private func entry(_ source: ReadingEvidenceDestination, index: Int, showsLink: Bool = true) -> SpatialSourceEntry {
        .init(source: source, identifier: "spatial-area-source-\(index)",
              help: "回到支持这块范围的原文", showsLink: showsLink, follow: follow, typography: typography)
    }
}

struct SpatialSourceEntry: View {
    @EnvironmentObject private var store: AppStore
    let source: ReadingEvidenceDestination
    let identifier: String
    let help: String
    var showsLink = true
    var compactQuote = false
    let follow: (ReadingEvidenceDestination) -> Void
    let typography: ReadingTypographySettings

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(compactQuote ? source.evidence.quote.split(whereSeparator: \.isNewline).joined(separator: " ") : source.evidence.quote)
                .font(typography.font(for: .knowledge)).lineSpacing(3).lineLimit(6)
                .accessibilityIdentifier(identifier + "-quote")
            if showsLink { link }
        }
    }

    var link: some View {
        let unit = store.book?.units.first { $0.id == source.evidence.unitID }
        let locator = unit.map { source.locators(in: $0).full } ?? "回到原文"
        return Button { follow(source) } label: {
            Label(locator, systemImage: "book")
                .font(typography.font(for: .knowledge, weight: .medium, scale: 0.94)).frame(minHeight: 34)
        }.buttonStyle(ReadingToolbarButtonStyle()).help(help)
            .accessibilityHint("原文：" + source.evidence.quote.prefix(45))
            .accessibilityIdentifier(identifier)
    }
}
