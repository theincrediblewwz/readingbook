import SwiftUI
import MapKit
import QuartzCore
import ReadingCore

/// One renderer for standalone and composed maps. Routes retain canonical IDs.
struct SpatialMapRoutes: MapContent {
    static let crossRegionInk = Color(red: 0.02, green: 0.42, blue: 0.62)

    struct Arrow: Identifiable {
        let id: [SpatialCoordinate]
        let shape: MKPolygon
    }
    struct Line: Identifiable {
        let id: String
        let color: Color
        let widthScale: Double
        let uncertain: Bool
        let path: MKPolyline
        let glow: [MKPolygon]
        let ribbon: MKPolygon?
        let arrows: [Arrow]
    }
    let lines: [Line]
    var highlightedID: String? = nil

    private var drawingOrder: [Line] {
        guard let highlightedID, let index = lines.firstIndex(where: { $0.id == highlightedID }) else { return lines }
        var ordered = lines
        let highlighted = ordered.remove(at: index)
        ordered.append(highlighted)
        return ordered
    }

    var body: some MapContent {
        // MapKit orders the overlay levels independently of how the strokes
        // and polygons are grouped here. Keep the white light below both
        // types of colored ink, including where routes cross.
        ForEach(drawingOrder) { line in
            let highlighted = line.id == highlightedID
            if line.glow.isEmpty {
                MapPolyline(line.path).stroke(.white.opacity(highlighted ? 0.90 : 0.40),
                    style: StrokeStyle(lineWidth: (highlighted ? 10 : 7) * line.widthScale, lineCap: .round))
                    .mapOverlayLevel(level: .aboveRoads)
            } else {
                ForEach(line.glow.indices, id: \.self) { index in
                    MapPolygon(line.glow[index]).foregroundStyle(.white.opacity(index == 0 ? (highlighted ? 0.34 : 0.14) : (highlighted ? 0.88 : 0.44)))
                        .mapOverlayLevel(level: .aboveRoads)
                }
            }
        }
        ForEach(drawingOrder) { line in
            if let ribbon = line.ribbon {
                MapPolygon(ribbon).foregroundStyle(line.color)
                    .mapOverlayLevel(level: .aboveLabels)
            } else {
                MapPolyline(line.path)
                    .stroke(line.color, style: StrokeStyle(lineWidth: 3 * line.widthScale, lineCap: .round, dash: line.uncertain ? [8 * line.widthScale, 5 * line.widthScale] : []))
                    .mapOverlayLevel(level: .aboveLabels)
            }
        }
        ForEach(drawingOrder) { line in
            ForEach(line.arrows) { arrow in
                MapPolygon(arrow.shape)
                    .foregroundStyle(line.color).stroke(.white.opacity(0.72), lineWidth: 0.95)
                    .mapOverlayLevel(level: .aboveLabels)
            }
        }
    }
}

/// Keep native overlays alive across annotation, panel and small camera updates.
@MainActor final class SpatialRouteLayer: ObservableObject {
    struct Source: Equatable {
        let routes: [SpatialRoute]
        var crossRegion: Set<String> = []
    }
    private struct Route {
        let id: String
        let relationID: String
        let uncertain: Bool
        let scale: Double
        let color: Color
        let centerline: SpatialRouteDrawing.Centerline
        let path: MKPolyline
    }
    @Published private var lines: [SpatialMapRoutes.Line] = []
    private var source: Source?
    private var prepared: [Route] = []
    private var viewport: SpatialRouteViewport?
    private var drawn: SpatialRouteViewport?
    private var lastDraw = 0.0

    func lines(for source: Source) -> [SpatialMapRoutes.Line] { self.source == source ? lines : [] }

    func centerlines(for source: Source) -> [(id: String, coordinates: [SpatialCoordinate])]? {
        guard self.source == source else { return nil }
        return prepared.map { ($0.relationID, $0.centerline.coordinates) }
    }

    func setSource(_ source: Source) {
        guard self.source != source else { return }
        self.source = source
        let routes = source.routes
        let regional = source.crossRegion
        let ordered = routes.filter { regional.contains($0.relationID) } + routes.filter { !regional.contains($0.relationID) }
        prepared = ordered.compactMap { route in
            guard let centerline = SpatialRouteDrawing.Centerline(route.coordinates) else { return nil }
            let coordinates = centerline.coordinates.map(\.mapCoordinate)
            let crossed = regional.contains(route.relationID)
            let key = route.actorIDs.first ?? route.relationID
            let index = key.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0x7fffffff } % Self.colors.count
            return Route(id: route.id, relationID: route.relationID, uncertain: route.isUncertain, scale: crossed ? 0.58 : 1,
                         color: crossed ? SpatialMapRoutes.crossRegionInk : Self.colors[index], centerline: centerline,
                         path: MKPolyline(coordinates: coordinates, count: coordinates.count))
        }
        rebuild()
    }

    func update(_ rect: MKMapRect, size: CGSize, settled: Bool = false) {
        guard let next = SpatialRouteViewport(mapRect: rect, size: size) else { return }
        update(next, settled: settled)
    }

    private func update(_ next: SpatialRouteViewport, settled: Bool) {
        viewport = next
        guard !prepared.isEmpty else { return }
        if let drawn {
            let scaleChange = abs(log(next.unitsPerPoint / drawn.unitsPerPoint))
            let covered = next.x >= drawn.x && next.y >= drawn.y
                && next.x + next.width <= drawn.x + drawn.width && next.y + next.height <= drawn.y + drawn.height
            if covered && scaleChange < (settled ? 0.025 : 0.105) { return }
            if !settled && covered && scaleChange < 0.23 && CACurrentMediaTime() - lastDraw < 0.055 { return }
            rebuild(keepingScale: scaleChange < 0.003 ? drawn.unitsPerPoint : nil)
        } else {
            rebuild()
        }
    }

    func resize(_ size: CGSize) {
        guard var viewport, size.width > 0, size.width.isFinite else { return }
        viewport.screenWidth = size.width
        update(viewport, settled: true)
    }

    private func rebuild(keepingScale: Double? = nil) {
        let prior = keepingScale.map { _ in Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) } ?? [:]
        // Keep some arrows beyond the viewport. Recentering at a fixed scale
        // reuses the route body and any arrow that still has the same vertices.
        let margin = 0.36
        drawn = viewport.flatMap { value in
            let width = value.width * (1 + margin * 2)
            return SpatialRouteViewport(x: value.x - value.width * margin, y: value.y - value.height * margin,
                             width: width, height: value.height * (1 + margin * 2),
                             screenWidth: width / (keepingScale ?? value.unitsPerPoint)) ?? value
        }
        lastDraw = CACurrentMediaTime()
        lines = prepared.map { route in
            let drawing = drawn.flatMap { SpatialRouteDrawing.make(route.centerline, viewport: $0, widthScale: route.scale) }
            let old = prior[route.id]
            let oldArrows = Dictionary(old?.arrows.map { ($0.id, $0) } ?? [], uniquingKeysWith: { first, _ in first })
            var seen = Set<[SpatialCoordinate]>()
            let heads: [SpatialMapRoutes.Arrow] = (drawing?.arrows ?? []).compactMap { points in
                guard seen.insert(points).inserted else { return nil }
                return oldArrows[points] ?? polygon(points).map { .init(id: points, shape: $0) }
            }
            return SpatialMapRoutes.Line(id: route.id, color: route.color, widthScale: route.scale, uncertain: route.uncertain,
                                         path: route.path, glow: old?.glow ?? drawing.map { [$0.outerGlow, $0.innerGlow].compactMap(polygon) } ?? [],
                                         ribbon: route.uncertain ? nil : old?.ribbon ?? drawing.flatMap { polygon($0.ribbon) }, arrows: heads)
        }
    }

    private func polygon(_ path: [SpatialCoordinate]) -> MKPolygon? {
        guard path.count >= 3 else { return nil }
        let coordinates = path.map(\.mapCoordinate)
        return MKPolygon(coordinates: coordinates, count: coordinates.count)
    }

    private static let colors = [
        Color(red: 0.13, green: 0.36, blue: 0.91),
        Color(red: 0.84, green: 0.24, blue: 0.13),
        Color(red: 0.00, green: 0.52, blue: 0.54),
        Color(red: 0.54, green: 0.20, blue: 0.88),
        Color(red: 0.83, green: 0.15, blue: 0.48)
    ]
}
extension SpatialCoordinate {
    var mapCoordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}
extension SpatialRouteViewport {
    init?(mapRect: MKMapRect, size: CGSize) {
        let world = MKMapSize.world.width
        self.init(x: mapRect.origin.x / world, y: mapRect.origin.y / world,
                  width: mapRect.size.width / world, height: mapRect.size.height / world, screenWidth: size.width)
    }
}

struct SpatialRouteDetails: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var typography: ReadingTypographySettings
    let route: SpatialRoute
    var embedded = false
    var openSource: ((ReadingEvidenceDestination) -> Void)? = nil
    @State private var preview: (request: PreviewRequest, primary: ReadingEvidenceDestination?)?

    private struct PreviewRequest: Equatable {
        let bookID: String?
        let revision: Int
        let routeID: String
        let title: String
        let sources: [ReadingEvidenceDestination]
    }

    var body: some View {
        let request = PreviewRequest(bookID: store.bookID, revision: store.currentBookRevision, routeID: route.id,
                                     title: route.title, sources: route.sourceDestinations)
        let primary = preview.flatMap { $0.request == request ? $0.primary : nil }
        Group {
            if embedded { content(primary) }
            else { ScrollView { content(primary) }.frame(width: 380).readingFittedHeight(maximum: 520) }
        }
        .task(id: request) {
            let first = store.book.flatMap { route.cardSources(in: $0).first } ?? route.sourceDestinations.first
            guard !Task.isCancelled else { return }
            preview = (request, first)
        }
    }

    private func content(_ primary: ReadingEvidenceDestination?) -> some View {
        let additional = route.sourceDestinations.filter { $0 != primary }
        return VStack(alignment: .leading, spacing: 12) {
                Text(route.title).font(.system(size: 18, weight: .semibold))
                if !route.actorNames.isEmpty { Text(route.actorNames.joined(separator: "、")).foregroundStyle(Palette.accent) }
                Text(route.placeNames.joined(separator: " → ")).font(.system(size: 15, weight: .medium))
                if let progress = route.progress {
                    Label(progress.title, systemImage: progress.symbol)
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(progress.ink)
                        .accessibilityIdentifier("spatial-route-progress-" + progress.rawValue)
                }
                Text(route.assertion == .explicit ? "原文记载的行动 · 方向示意" : "推断的行动路线 · 方向示意").font(.caption).foregroundStyle(.secondary)
                if let primary {
                    sourceEntry(primary, identifier: "spatial-route-source-0", compact: true)
                        .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.accent.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
                }
                if !route.extent.sourceText.isEmpty { Text(route.extent.sourceText).font(.subheadline) }
                if route.timeMatch == .unknown {
                    Text("这条路线的时间尚不能与所选时间比较，保留虚线供核对，不代表发生在这个区间。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if route.extent.assertion == .inferred || route.timeMatch == .possible {
                    Text("时间为推算或待考：" + (route.extent.explanation ?? route.explanation)).font(.caption).foregroundStyle(.secondary)
                }
                if !route.explanation.isEmpty { Text(route.explanation).font(.subheadline) }
                if primary != nil, !additional.isEmpty {
                    DisclosureGroup("更多原文依据") {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(additional.enumerated()), id: \.offset) { index, source in
                                sourceEntry(source, identifier: "spatial-route-source-\(index + 1)")
                            }
                        }.padding(.top, 8)
                    }.id(route.id).accessibilityIdentifier("spatial-route-more-sources")
                }
                Divider()
                Text(Array(Set(route.locationNotes)).sorted().joined(separator: "；") + "。连线只表示行动方向，不表示精确古道、河道或战场边界。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(embedded ? 0 : 20).frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight()
    }

    private func sourceEntry(_ source: ReadingEvidenceDestination, identifier: String, compact: Bool = false) -> SpatialSourceEntry {
        SpatialSourceEntry(source: source, identifier: identifier,
            help: "定位到这条行动的原文出处", compactQuote: compact,
            follow: openSource ?? { store.followReadingEvidence($0, from: .route(route.id)) }, typography: typography)
    }
}

/// Shared by standalone and composed maps; uncertainty stays discoverable
/// without adding another permanent explanatory paragraph to the canvas.
struct SpatialRouteTimeNotice: View {
    let routes: [SpatialRoute]
    @State private var showingDetails = false
    var body: some View {
        let count = routes.filter { $0.timeMatch == .unknown }.count
        if count > 0 {
            Button { showingDetails.toggle() } label: {
                Label("时间待定 \(count)", systemImage: "clock.badge.questionmark")
                    .font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
            }.buttonStyle(ReadingQuietButtonStyle()).padding(12)
                .help("这些虚线路线的时间未定，或与当前时间轴不可比较；点击查看说明")
                .popover(isPresented: $showingDetails) {
                    Text("保留这些路线供你核对；它们不代表已落在所选时间内。只有先后顺序、日期未明或历法不同的记录都可能出现在这里。点击路线可查看原文依据。")
                        .font(.subheadline).padding(18).frame(width: 290)
                }
        }
    }
}
