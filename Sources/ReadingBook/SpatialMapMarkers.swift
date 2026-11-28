import SwiftUI
import MapKit
import ReadingCore

extension SpatialRouteProgress {
    var symbol: String {
        switch self {
        case .arrived: "checkmark.circle.fill"
        case .underway: "arrow.right.circle.fill"
        case .planned: "clock.fill"
        case .dispatched: "arrow.up.right.circle.fill"
        }
    }

    var ink: Color {
        switch self {
        case .arrived: Color(red: 0.04, green: 0.40, blue: 0.29)
        case .underway: Color(red: 0.11, green: 0.33, blue: 0.76)
        case .planned: Color(red: 0.52, green: 0.28, blue: 0.06)
        case .dispatched: Color(red: 0.38, green: 0.21, blue: 0.63)
        }
    }
}

/// Shared visual materials for standalone and composed maps. A material is a
/// presentation hint, not an additional persisted event type or fact store.
struct SpatialMarkerGlyph: View {
    let assetID: String
    var isAction = false
    var highlighted = false
    var routeProgress: SpatialRouteProgress?
    var tint: Color {
        switch SpatialMarkerAssets.asset(assetID).tint {
        case "fire": return Color(red: 0.85, green: 0.055, blue: 0.10)
        case "battle": return Color(red: 0.66, green: 0.20, blue: 0.22)
        case "retreat": return .teal
        case "march": return Palette.accent
        case "water": return .cyan
        case "camp": return Palette.copper
        case "meeting": return .purple
        default: return Color(red: 0.27, green: 0.35, blue: 0.42)
        }
    }
    @ViewBuilder private var glyph: some View {
        if ["fire", "battle", "retreat", "event", "group"].contains(assetID) {
            AtlasMapGlyph(kind: assetID).fill(tint, style: FillStyle(eoFill: ["battle", "event", "group"].contains(assetID)))
                .overlay(AtlasMapGlyph(kind: assetID).stroke(.white.opacity(0.95), style: StrokeStyle(lineWidth: 1.05, lineCap: .round, lineJoin: .round)))
                .frame(width: 26, height: 28)
        } else {
            Image(systemName: SpatialMarkerAssets.asset(assetID).symbol)
        }
    }
    var body: some View {
        glyph
            .font(.system(size: assetID == "group" ? 19 : 22, weight: .semibold)).foregroundStyle(tint)
            .frame(width: 26, height: 28)
            .shadow(color: .white.opacity(0.98), radius: highlighted ? 1.25 : 0.65)
            .shadow(color: .white.opacity(highlighted ? 0.98 : 0.92), radius: highlighted ? 3.5 : 2)
            .shadow(color: highlighted ? tint.opacity(0.46) : .clear, radius: 5)
            .shadow(color: .black.opacity(0.14), radius: 0.8, y: 0.5)
            .overlay(alignment: .bottomTrailing) {
                if let routeProgress {
                    Image(systemName: routeProgress.symbol).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(routeProgress.ink)
                        .background(.white, in: Circle())
                        .shadow(color: .white.opacity(0.9), radius: 1)
                        .offset(x: 3, y: 2)
                } else if isAction && !["march", "retreat", "battle", "fire"].contains(assetID) { Image(systemName: "arrow.right").font(.system(size: 8, weight: .bold)).foregroundStyle(tint)
                    .shadow(color: .white, radius: 1).offset(x: 3, y: 2) }
            }.accessibilityHidden(true)
    }
}

struct SpatialMapAnnotations: MapContent {
    let nodes: [SpatialMarkerNode]
    var overImagery = false
    var transitioningIDs = Set<String>()
    var activate: (SpatialMarkerNode) -> Void
    private func anchor(for node: SpatialMarkerNode) -> UnitPoint {
        let width = node.annotationWidth
        let baseX = node.glyphCenterX / width
        // Position the native annotation itself, including its hit area. Moving
        // only the SwiftUI button leaves MapKit intercepting clicks at its old
        // geographic frame when labels are packed away from nearby markers.
        return UnitPoint(x: baseX - node.offsetX / width, y: (node.glyphCenterY - node.offsetY) / node.annotationHeight)
    }
    var body: some MapContent {
        ForEach(nodes) { node in
            Annotation("", coordinate: node.coordinate.mapCoordinate,
                       anchor: anchor(for: node)) {
                SpatialMarkerButton(node: node, overImagery: overImagery, transitioning: transitioningIDs.contains(node.id)) {
                    activate(node)
                }
            }.annotationTitles(.hidden)
        }
    }
}

private struct SpatialMarkerButton: View {
    let node: SpatialMarkerNode
    let overImagery: Bool
    let transitioning: Bool
    let activate: () -> Void

    private var tooltip: String {
        guard node.isGroup else { return node.title + " · " + node.members[0].subtitle }
        let detail = SpatialMarkerPacking.isCoincident(node.members)
            ? "记录在同一地点，放大后临时展开，连线指向原位置。" : "缩远时合并，放大后按实际距离分开。"
        return "\(node.title) · \(node.members.count) 个标记，点此展开。" + detail
    }

    var body: some View {
        let label = node.isGroup ? "展开 \(node.members.count) 个地图标记" : node.title + "，" + node.members[0].subtitle
        let identifier = node.isGroup ? "spatial-marker-group" : "spatial-marker-" + node.members[0].id
        Button(action: activate) {
            SpatialMarkerFace(node: node, overImagery: overImagery)
                .contentShape(Rectangle())
                .background {
                    if node.isExpandedMember || node.offsetX != 0 || node.offsetY != 0 {
                        SpatialMarkerTether(offset: .init(x: node.offsetX, y: node.offsetY))
                    }
                }
        }.buttonStyle(ReadingQuietButtonStyle())
            .opacity(transitioning ? 0 : 1)
            .allowsHitTesting(!transitioning)
            .accessibilityHidden(transitioning)
            .help(tooltip)
            .accessibilityLabel(label)
            .accessibilityAddTraits(node.isSelected ? .isSelected : [])
            .accessibilityIdentifier(identifier)
    }
}

struct SpatialMarkerFace: View {
    let node: SpatialMarkerNode
    var overImagery = false
    var body: some View {
        ZStack(alignment: .topLeading) {
            if node.isGroup {
                HStack(spacing: 6) {
                    SpatialMarkerGlyph(assetID: node.assetID, highlighted: node.isSelected)
                    HStack(spacing: 6) {
                        Text("\(node.members.count)").font(.system(size: 12, weight: .semibold)).monospacedDigit().fixedSize()
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                    }.foregroundStyle(overImagery ? .white : Palette.ink)
                        .background {
                            if overImagery { Capsule().inset(by: -4).fill(.black.opacity(0.64)) }
                        }
                }.frame(width: 60, height: 30).padding(.horizontal, 4).frame(height: 44)
            } else {
                SpatialMarkerGlyph(assetID: node.assetID, isAction: node.members[0].routeID != nil,
                                   highlighted: node.isSelected, routeProgress: node.members[0].routeProgress)
                    .frame(width: 32, height: 36)
                    .position(x: node.glyphCenterX, y: node.glyphCenterY)
                if let frame = node.titleFrame {
                    markerTitle(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        }.frame(width: node.annotationWidth, height: node.annotationHeight)
            .foregroundStyle(node.isSelected ? Palette.accent : Palette.ink)
            .shadow(color: .black.opacity(0.12), radius: 1.2, y: 0.5)
    }

    @ViewBuilder private func markerTitle(width: CGFloat, height: CGFloat) -> some View {
        let category = node.members[0].category
        if category == .event || category == .route {
            let title = Text(node.title).font(.system(size: 12, weight: node.isSelected ? .bold : .semibold))
            let outline = node.isSelected
                ? Color(red: 0.07, green: 0.20, blue: 0.48)
                : Color(red: 0.10, green: 0.13, blue: 0.17)
            let alignment: Alignment = switch node.titlePlacement {
            case .leading: .trailing
            case .trailing: .leading
            case .above, .below: .center
            }
            title
                .foregroundStyle(.white)
                .background {
                    // Keep the contrast on the letters and preserve the map between them.
                    let edge = title.foregroundStyle(outline).accessibilityHidden(true)
                    ZStack {
                        edge.offset(x: -0.8)
                        edge.offset(x: 0.8)
                        edge.offset(y: -0.8)
                        edge.offset(y: 0.8)
                    }
                }
                .lineLimit(1)
                .compositingGroup()
                .shadow(color: outline.opacity(0.62), radius: 2.2, y: 0.6)
                .padding(.horizontal, 4)
                .frame(width: width, height: height, alignment: alignment)
        } else {
            Text(node.title).font(.system(size: 12, weight: node.isSelected ? .semibold : .medium)).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.65), lineWidth: 0.7))
                .frame(width: width, height: height)
        }
    }
}

private struct SpatialMarkerTether: View {
    let offset: CGPoint
    var body: some View {
        GeometryReader { geometry in
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let anchor = CGPoint(x: center.x - offset.x, y: center.y - offset.y)
            let path = Path { path in path.move(to: center); path.addLine(to: anchor) }
            path.stroke(.white.opacity(0.95), lineWidth: 2.5)
            path.stroke(Palette.accent.opacity(0.55), lineWidth: 0.8)
            Circle().fill(Palette.accent).frame(width: 4, height: 4).position(anchor)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct SpatialMarkerGroupCard: View {
    @Environment(\.readingReduceMotion) private var reduceMotion
    let members: [SpatialMarkerSeed]
    var windowID = "map.marker-group"
    var events: [CompositionItem] = []
    var selectEvent: ((String) -> Void)?
    var width: CGFloat = 330
    var height: CGFloat = 350
    var heightChanged: (CGFloat) -> Void = { _ in }
    var select: (SpatialMarkerSeed) -> Void
    var zoom: () -> Void
    var close: () -> Void

    private enum Section: Hashable {
        case markers(SpatialMarkerCategory), relatedEvents

        var identifier: String {
            switch self {
            case .markers(let category): category.rawValue
            case .relatedEvents: "related"
            }
        }

        var label: String {
            switch self {
            case .markers(let category): category.title
            case .relatedEvents: "相关事件"
            }
        }
    }

    @State private var selection: Section?
    @State private var naturalHeight: CGFloat?

    var body: some View {
        let markers = Dictionary(grouping: members, by: \.category)
        let directIDs = Set((markers[.event] ?? []).compactMap(\.objectID))
        let related = events.filter { !directIDs.contains($0.objectID ?? $0.id) }
        let markerSections = SpatialMarkerCategory.allCases.compactMap { category in
            markers[category].map { _ in Section.markers(category) }
        }
        let sections = markerSections + (related.isEmpty || selectEvent == nil ? [] : [.relatedEvents])
        let active = selection.flatMap { sections.contains($0) ? $0 : nil } ?? sections.first
        let fitted = PanelContentSizing.height(natural: naturalHeight, fallback: min(230, height), minimum: min(132, height), maximum: height)

        VStack(spacing: 0) {
            header.readingPanelHeight("header")
            if let active {
                sectionPicker(sections, active: active, markers: markers, relatedCount: related.count)
                    .readingPanelHeight("sections")
                ScrollView {
                    LazyVStack(spacing: 4) {
                        if case .markers(let category) = active {
                            markerRows(markers[category] ?? [], category: category)
                        } else if let selectEvent {
                            ForEach(related) { item in
                                let id = item.objectID ?? item.id
                                record(title: item.title, subtitle: item.extent?.sourceText ?? "",
                                       assetID: SpatialMarkerAssets.resolve(kind: item.kind, title: item.title).id,
                                       id: "spatial-group-event-" + id, linksTimeline: true) { selectEvent(id) }
                            }
                        }
                    }.padding(.horizontal, 8).padding(.bottom, 8).readingPanelHeight("records")
                }.scrollIndicators(.visible).scrollBounceBehavior(.basedOnSize)
                    .readingScrollEdgeFade(.vertical).id(active)
            }
        }.frame(width: width, height: fitted, alignment: .top)
            .readingPanelSizing(windowID) { measured in
                withAnimation(ReadingPanelMotion.sizing(reduce: reduceMotion)) { naturalHeight = measured }
            }
            .onChange(of: fitted, initial: true) { _, value in heightChanged(value) }
            .readingGlass(radius: 20).shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("spatial-marker-group-details")
            .workspaceFloatingWindow(windowID, size: CGSize(width: width, height: fitted))
    }

    private var header: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(members.count) 个标记").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityIdentifier("spatial-group-total")
            }
            Spacer(minLength: 6)
            Button(action: zoom) { Image(systemName: "plus.magnifyingglass").frame(width: 34, height: 34) }
                .buttonStyle(ReadingQuietButtonStyle()).help("放大本组，查看各标记的位置").accessibilityLabel("放大这一组")
                .accessibilityIdentifier("spatial-group-zoom")
            Button(action: close) { Image(systemName: "xmark").frame(width: 34, height: 34) }
                .buttonStyle(ReadingQuietButtonStyle()).help("关闭相邻标记").accessibilityLabel("关闭相邻标记")
                .accessibilityIdentifier("spatial-group-close")
        }.padding(.horizontal, 12).padding(.vertical, 7)
    }

    private func sectionPicker(_ sections: [Section], active: Section, markers: [SpatialMarkerCategory: [SpatialMarkerSeed]], relatedCount: Int) -> some View {
        func caption(_ section: Section) -> String {
            switch section {
            case .markers(let category): "\(section.label) \(markers[category]?.count ?? 0)"
            case .relatedEvents: "\(section.label) \(relatedCount)"
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                ForEach(sections, id: \.self) { section in
                    if sections.count == 1 {
                        Text(caption(section)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).frame(height: 27)
                            .accessibilityIdentifier("spatial-group-tab-" + section.identifier)
                    } else {
                        Button { selection = section } label: {
                            Text(caption(section)).font(.caption.weight(.semibold)).monospacedDigit()
                                .padding(.horizontal, 8).frame(height: 27)
                                .foregroundStyle(active == section ? Palette.accent : .secondary)
                                .background(Palette.accent.opacity(active == section ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(ReadingQuietButtonStyle())
                            .accessibilityAddTraits(active == section ? .isSelected : [])
                            .accessibilityIdentifier("spatial-group-tab-" + section.identifier)
                    }
                }
            }.fixedSize(horizontal: true, vertical: false)
            Menu {
                ForEach(sections, id: \.self) { section in
                    Button(caption(section)) { selection = section }
                }
            } label: { Text(caption(active)) }.fixedSize()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 6)
    }

    private func markerRows(_ seeds: [SpatialMarkerSeed], category: SpatialMarkerCategory) -> some View {
        let order = category == .event ? Dictionary(events.enumerated().map { ($0.element.objectID ?? $0.element.id, $0.offset) },
                                                      uniquingKeysWith: { first, _ in first }) : [:]
        let rows = order.isEmpty ? seeds : seeds.sorted { (order[$0.objectID ?? ""] ?? .max) < (order[$1.objectID ?? ""] ?? .max) }
        return ForEach(rows) { seed in
            let eventID = seed.objectID.flatMap { category == .event && order[$0] != nil ? $0 : nil }
            let linksTimeline = eventID != nil && selectEvent != nil
            record(title: seed.title, subtitle: seed.subtitle, assetID: seed.assetID, route: category == .route,
                   id: eventID.map { "spatial-group-event-" + $0 } ?? "spatial-group-member-" + seed.id,
                   linksTimeline: linksTimeline, progress: seed.routeProgress) {
                if let eventID, let selectEvent { selectEvent(eventID) }
                else { select(seed) }
            }
        }
    }

    private func record(title: String, subtitle: String, assetID: String, route: Bool = false, id: String, linksTimeline: Bool,
                        progress: SpatialRouteProgress? = nil,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                SpatialMarkerGlyph(assetID: assetID, isAction: route, routeProgress: progress)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    if !subtitle.isEmpty { Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: linksTimeline ? "clock.arrow.circlepath" : "chevron.right")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(linksTimeline ? Palette.accent : .secondary)
            }.padding(.horizontal, 9).padding(.vertical, 7)
                .background(Palette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }.buttonStyle(ReadingToolbarButtonStyle())
            .help(title + (linksTimeline ? "\n定位时间轴并查看出处" : "\n查看详情和出处"))
            .accessibilityIdentifier(id)
    }
    private var title: String {
        let families = Set(members.compactMap(\.affinityID))
        if SpatialMarkerPacking.isCoincident(members) { return "同一地点" }
        return families.count == 1 && members.allSatisfy { $0.affinityID != nil } ? (members.first?.affinityTitle ?? "相邻记录") : "相邻记录"
    }
}

struct SpatialMapToolsSize: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

struct SpatialMarkerLegend: View {
    let seeds: [SpatialMarkerSeed]
    @State private var expanded = false
    private var assets: [SpatialMarkerAsset] {
        let used = Set(seeds.map(\.assetID)); return SpatialMarkerAssets.all.filter { used.contains($0.id) }
    }
    private var progresses: [SpatialRouteProgress] {
        let used = Set(seeds.compactMap(\.routeProgress))
        return SpatialRouteProgress.allCases.filter(used.contains)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { expanded.toggle() } label: {
                Label("图例", systemImage: "square.grid.2x2").font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).frame(height: 32)
            }.buttonStyle(ReadingQuietButtonStyle()).help("显示图标含义；图标仅提示内容，不增加史实分类")
                .accessibilityLabel("地图图例")
                .accessibilityIdentifier("spatial-map-legend")
                .popover(isPresented: $expanded, arrowEdge: .top) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            if !progresses.isEmpty {
                                Text("路线进程").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                ForEach(progresses, id: \.self) { progress in
                                    Label(progress.title, systemImage: progress.symbol).font(.system(size: 13))
                                        .foregroundStyle(progress.ink)
                                        .frame(minHeight: 24)
                                        .accessibilityIdentifier("spatial-legend-progress-" + progress.rawValue)
                                }
                                Divider().padding(.vertical, 3)
                            }
                            ForEach(assets) { asset in
                                HStack(spacing: 8) { SpatialMarkerGlyph(assetID: asset.id); Text(asset.title).font(.system(size: 12)) }
                                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                            }
                        }.padding(12)
                    }.frame(width: 164, height: min(330, max(48,
                        CGFloat(assets.count) * 32 + 20 + (progresses.isEmpty ? 0 : CGFloat(progresses.count) * 28 + 25))))
                        .accessibilityElement(children: .contain).accessibilityIdentifier("spatial-map-legend-entries")
                }
            if seeds.count > SpatialMarkerPacking.maximumMarkers {
                Text("先显示2,048条").font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 5)
                    .help("地图记录较多，所选记录优先。缩小时间或查看范围可浏览其余记录；书中资料没有删除。")
            }
        }.padding(4).readingMapControlGlass()
    }
}

/// MapProxy reads can flush a pending SwiftUI graph update. Run the settled
/// projection on a fresh main-queue turn, outside a SwiftUI task/change callback,
/// so replacing annotations cannot recursively update their hosting views.
@MainActor final class SpatialMapProjectionRefresh: ObservableObject {
    private var pending: DispatchWorkItem?
    private var revision: UInt64 = 0
    private var zoomWidth: Double?
    private var lastZoomRefresh = 0.0
    func request(_ update: @escaping @MainActor () -> Bool) {
        cancel()
        enqueue(update, attempt: 0, revision: revision)
    }
    func cancel() {
        revision &+= 1
        pending?.cancel(); pending = nil
    }
    func settleZoom(at width: Double) {
        cancel()
        zoomWidth = width > 0 ? width : nil
    }
    func refreshDuringZoom(width: Double, _ update: @escaping @MainActor () -> Bool) {
        guard width.isFinite, width > 0, let previous = zoomWidth else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastZoomRefresh >= 0.072, abs(log(width / previous)) >= 0.085 else { return }
        lastZoomRefresh = now
        zoomWidth = width
        request(update)
    }
    private func enqueue(_ update: @escaping @MainActor () -> Bool, attempt: Int, revision: UInt64) {
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.revision == revision else { return }
                self.pending = nil
                if !update(), attempt < 5 { self.enqueue(update, attempt: attempt + 1, revision: revision) }
            }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16), execute: item)
    }
}

/// Read the rendered MapKit view's coordinates without asking MapProxy to flush
/// a SwiftUI annotation graph that is currently being replaced. Both the map
/// and the transparent surface must still belong to this window.
@MainActor final class SpatialNativeMapGeometry: ObservableObject {
    private weak var map: MKMapView?
    private weak var surface: NSView?
    func attach(map: MKMapView, surface: NSView) -> Bool {
        let changed = self.map !== map || self.surface !== surface
        self.map = map; self.surface = surface
        return changed
    }
    func point(_ coordinate: CLLocationCoordinate2D) -> CGPoint? {
        guard let map, let surface, let window = surface.window, map.window === window,
              surface.bounds.width > 0, surface.bounds.height > 0 else { return nil }
        let point = map.convert(coordinate, toPointTo: surface)
        return point.x.isFinite && point.y.isFinite ? point : nil
    }
}
struct SpatialNativeMapGeometryReader: NSViewRepresentable {
    let geometry: SpatialNativeMapGeometry
    let ready: () -> Void
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.geometry = geometry; view.ready = ready; view.captureLater() }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.generation &+= 1; view.ready = nil; view.geometry = nil }
    final class Surface: NSView {
        var geometry: SpatialNativeMapGeometry?
        var ready: (() -> Void)?
        var generation: UInt64 = 0
        private var capturedSize: CGSize = .zero
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() { super.layout(); captureLater() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); captureLater() }
        func captureLater() {
            generation &+= 1; let token = generation
            DispatchQueue.main.async { [weak self] in self?.capture(token, attempt: 0) }
        }
        private func capture(_ token: UInt64, attempt: Int) {
            guard token == generation, window != nil, let geometry else { return }
            var ancestor = superview
            for _ in 0..<7 {
                guard let container = ancestor else { break }
                var remaining = 4096
                if let map = findMap(container, remaining: &remaining), map.window === window {
                    let changed = geometry.attach(map: map, surface: self)
                    if changed || capturedSize != bounds.size { capturedSize = bounds.size; ready?() }
                    return
                }
                ancestor = container.superview
            }
            if attempt < 5 { DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in self?.capture(token, attempt: attempt + 1) } }
        }
        private func findMap(_ view: NSView, remaining: inout Int) -> MKMapView? {
            guard remaining > 0, view !== self else { return nil }; remaining -= 1
            if let map = view as? MKMapView { return map }
            for child in view.subviews { if let map = findMap(child, remaining: &remaining) { return map } }
            return nil
        }
    }
}

func spatialMarkerLayout(seeds: [SpatialMarkerSeed], size: CGSize, selected: Set<String>, routeID: String?, longitudeSpan: Double,
                         previousNodes: [SpatialMarkerNode],
                         project: (CLLocationCoordinate2D) -> CGPoint?) -> [SpatialMarkerNode]? {
    let admitted = SpatialMarkerPacking.boundedSeeds(seeds, selectedObjectIDs: selected, selectedRouteID: routeID)
    let screen = admitted.compactMap { seed -> SpatialMarkerScreenPoint? in
        guard let point = project(seed.coordinate.mapCoordinate) else { return nil }
        return .init(seed: seed, x: point.x, y: point.y)
    }
    // MapKit briefly cannot convert during camera/annotation replacement. A
    // missing transform is not a valid empty map and must not erase good nodes.
    guard size.width > 0, size.height > 0, seeds.isEmpty || !screen.isEmpty else { return nil }
    // Compositions cap their publication at 400 points and 128 routes; the
    // standalone map discloses the 2,048-marker display ceiling in its legend.
    // Keep its bounded annotations; MapKit virtualizes their visible views.
    // SwiftUI safe-area proposals and the native tile viewport can differ, so
    // independently deleting "offscreen" records here can lose visible data.
    let titleLimit = previousNodes.contains(where: \.showsTitle) ? 1.58 : 1.5
    let fanLimit = previousNodes.contains(where: \.isExpandedMember) ? 0.059 : 0.05
    return SpatialMarkerPacking.layout(screen, width: size.width, height: size.height,
        selectedObjectIDs: selected, selectedRouteID: routeID, showTitles: longitudeSpan < titleLimit, retainOffscreen: true,
        revealCoincident: longitudeSpan < fanLimit, previousNodes: previousNodes).nodes
}

func spatialMarkerGroupAfterRebuild(_ group: [SpatialMarkerSeed]?, nodes: [SpatialMarkerNode]) -> [SpatialMarkerSeed]? {
    guard let first = group?.first else { return nil }
    // A camera can split the old group, or a scope can remove its members.
    // Never keep a stale inspector presenting a now-expanded/hidden group.
    return nodes.first { $0.isGroup && $0.members.contains(where: { $0.id == first.id }) }?.members
}

func spatialMarkerGroupRegion(_ seeds: [SpatialMarkerSeed]) -> MKCoordinateRegion? {
    guard !seeds.isEmpty else { return nil }
    let lat = seeds.map(\.coordinate.latitude), lon = seeds.map(\.coordinate.longitude)
    let minLat = lat.min()!, maxLat = lat.max()!, minLon = lon.min()!, maxLon = lon.max()!
    return .init(center: .init(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
                 span: .init(latitudeDelta: max(0.005, (maxLat - minLat) * 2), longitudeDelta: min(360, max(0.005, (maxLon - minLon) * 2))))
}
