import MapKit
import ReadingCore
import SwiftUI

extension ModernMapBasemap {
    func mapStyle(labelDetail: ModernMapLabelDetail) -> MapStyle {
        switch (self, labelDetail) {
        case (.street, .standard): return .standard
        case (.street, .minimal): return .standard(emphasis: .muted, pointsOfInterest: .excludingAll)
        case (.street, .majorPlaces): return .standard(pointsOfInterest: .excludingAll)
        case (.satellite, .standard): return .hybrid(elevation: .flat)
        case (.satellite, _): return .imagery(elevation: .flat)
        }
    }
}

struct ModernMapLabelControl: View {
    struct Options {
        let personMode: Binding<CompositionMapTimeMode>
        let hasTimeWindow: Bool
        var reset: (() -> Void)?
        var restoreLayout: (() -> Void)?
    }

    @Binding var basemap: ModernMapBasemap
    @Binding var detail: ModernMapLabelDetail
    var options: Options? = nil
    @State private var showsChoices = false

    var body: some View {
        Button { showsChoices.toggle() } label: {
            Label("地图设置", systemImage: "slider.horizontal.3")
                .font(.system(size: 12, weight: .medium)).padding(.horizontal, 9).frame(height: 32)
        }.buttonStyle(ReadingQuietButtonStyle()).padding(4).readingMapControlGlass()
            .help(options == nil ? "切换底图或调整地名详略" : "调整底图、地名、人物轨迹和筛选")
            .accessibilityValue("\(basemap.title) · 地名\(detail.title)")
            .accessibilityIdentifier("map-modern-label-control")
            .popover(isPresented: $showsChoices, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("底图").font(.headline)
                    HStack(spacing: 4) {
                        ForEach(ModernMapBasemap.allCases, id: \.self) { option in
                            Button { basemap = option } label: {
                                Label(option.title, systemImage: option == .street ? "map" : "globe.americas")
                                    .frame(maxWidth: .infinity, minHeight: 34)
                            }.buttonStyle(ReadingToolbarButtonStyle(selected: basemap == option))
                                .accessibilityIdentifier("map-basemap-" + option.rawValue)
                        }
                    }
                    Divider()
                    Text("现代地名").font(.headline)
                    Slider(value: sliderValue, in: 0...2, step: 1) { Text("现代地名详略") }
                        .accessibilityValue(detail.title)
                    HStack(spacing: 4) {
                        ForEach(ModernMapLabelDetail.allCases, id: \.self) { option in
                            Button { detail = option } label: {
                                Text(option.title).frame(maxWidth: .infinity, minHeight: 32)
                            }.buttonStyle(ReadingToolbarButtonStyle(selected: detail == option))
                                .accessibilityIdentifier("map-modern-label-" + option.identifier)
                        }
                    }
                    Text(summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if detail == .majorPlaces { Text("参考地名来自 Natural Earth").font(.caption2).foregroundStyle(.secondary) }
                    if let options { mapOptions(options) }
                }.padding(16).frame(width: options == nil ? 268 : 292)
                    .background(.regularMaterial)
            }
    }

    @ViewBuilder private func mapOptions(_ options: Options) -> some View {
        Divider()
        Text("人物轨迹").font(.headline)
        HStack(spacing: 4) {
            timeOption("此刻位置", .instant, in: options)
            timeOption("时段足迹", .windowFootprints, in: options)
                .disabled(!options.hasTimeWindow)
        }
        if !options.hasTimeWindow {
            Text("在时间轴选择时段后，可查看人物足迹。")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if options.reset != nil || options.restoreLayout != nil {
            Divider()
            if let reset = options.reset {
                Button {
                    showsChoices = false
                    reset()
                } label: { Label("显示本范围全部", systemImage: "line.3.horizontal.decrease.circle").frame(minHeight: 32) }
                    .buttonStyle(ReadingQuietButtonStyle()).help("清除选中项和时间筛选")
                    .accessibilityIdentifier("composition-map-show-all")
            }
            if let restore = options.restoreLayout {
                Button {
                    showsChoices = false
                    restore()
                } label: { Label("恢复上次布局", systemImage: "rectangle.2.swap").frame(minHeight: 32) }
                    .buttonStyle(ReadingQuietButtonStyle())
                    .accessibilityIdentifier("composition-map-restore-layout")
            }
        }
    }

    private func timeOption(_ title: String, _ mode: CompositionMapTimeMode, in options: Options) -> some View {
        Button { options.personMode.wrappedValue = mode } label: {
            Text(title).frame(maxWidth: .infinity, minHeight: 34)
        }.buttonStyle(ReadingToolbarButtonStyle(selected: options.personMode.wrappedValue == mode))
            .accessibilityIdentifier("composition-map-time-" + mode.rawValue)
    }

    private var sliderValue: Binding<Double> {
        Binding(get: { Double(detail.rawValue) }, set: { value in
            if let choice = ModernMapLabelDetail(rawValue: Int(value.rounded())) { detail = choice }
        })
    }

    private var summary: String {
        switch (basemap, detail) {
        case (.street, .minimal): return "柔化底图、隐藏设施注记，保留自带的行政和道路名称。"
        case (.street, .majorPlaces): return "补充省级参照，城市和道路名称沿用底图。"
        case (.street, .standard): return "地名、道路和设施按当前缩放级别显示。"
        case (.satellite, .minimal): return "纯影像，显示书中的标记和路线。"
        case (.satellite, .majorPlaces): return "在影像上标出主要省市。"
        case (.satellite, .standard): return "在影像上显示当前缩放级别的地名和道路。"
        }
    }
}

struct ModernMapPlaceLayer: View {
    let labels: [ModernMapLabelPlacement]

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(labels) { item in
                if item.place.type == .city {
                    Circle().fill(.white).frame(width: 4, height: 4)
                        .background(.black.opacity(0.60), in: Circle().inset(by: -2))
                        .position(x: item.point.x, y: item.point.y)
                }
                Text(item.place.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.60), in: Capsule())
                    .frame(width: item.frame.width, height: item.frame.height)
                    .position(x: item.frame.midX, y: item.frame.midY)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false).accessibilityHidden(true)
    }
}

enum ModernMapReferences {
    private static let places: [ModernMapPlace] = {
        guard let file = ReadingBookResources.bundle?.url(forResource: "places", withExtension: "json", subdirectory: "ModernMap"),
              let data = try? Data(contentsOf: file),
              let catalog = try? JSONDecoder().decode([ModernMapPlace].self, from: data) else { return [] }
        return catalog
    }()
    // Street tiles already label cities at their chosen zoom.
    private static let regions = places.filter { $0.type == .region }
    static var hasPlaces: Bool { !places.isEmpty }

    static func visible(on basemap: ModernMapBasemap, in region: MKCoordinateRegion, size: CGSize, avoiding chrome: [CGRect],
                        markers: [(SpatialMarkerNode, CGPoint)], project: (CLLocationCoordinate2D) -> CGPoint?) -> [ModernMapLabelPlacement] {
        let labels = markers.flatMap { node, point -> [CGRect] in
            let width = node.isGroup ? 68.0 : 32.0
            let glyph = CGRect(x: point.x - width / 2, y: point.y - 19, width: width, height: 38)
            let title = node.titleFrame?.offsetBy(dx: point.x - node.glyphCenterX, dy: point.y - node.glyphCenterY)
            return [glyph.insetBy(dx: -5, dy: -5)] + [title].compactMap { $0?.insetBy(dx: -4, dy: -4) }
        }
        return ModernMapLabelPlacement.visible(basemap == .street ? regions : places, in: size,
            center: .init(latitude: region.center.latitude, longitude: region.center.longitude),
            latitudeSpan: region.span.latitudeDelta, longitudeSpan: region.span.longitudeDelta, avoiding: chrome + labels) { project($0.mapCoordinate) }
    }
}
