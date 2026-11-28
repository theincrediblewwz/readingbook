import SwiftUI
import ReadingCore

/// The same admitted parent/child records on the same browsable axis. Dense
/// groups stay accessible in a list instead of colliding over the map.
struct TimelineHierarchyStrip: View {
    let bands: [TimelineHierarchy.Band]
    let viewport: ClosedRange<Double>
    let label: (Double) -> String
    let select: (String) -> Void
    @State private var showsGroups = false
    @State private var expanded = false
    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 44)
            let placements = TimelineHierarchy.placements(bands, viewport: viewport, width: width, lanes: expanded ? 4 : 2)
            ZStack(alignment: .topLeading) {
                ForEach(placements, id: \.index) { placement in
                    let band = bands[placement.index]
                    Path { path in
                        let x = CGFloat(placement.x) + 22, y = CGFloat(placement.lane) * 28 + 22
                        path.move(to: CGPoint(x: x, y: y - 4)); path.addLine(to: CGPoint(x: x, y: y))
                        path.addLine(to: CGPoint(x: x + placement.width, y: y))
                        path.addLine(to: CGPoint(x: x + placement.width, y: y - 4))
                    }.stroke(Palette.accent.opacity(band.depth == 0 ? 0.42 : 0.24), lineWidth: 1).allowsHitTesting(false)
                    Button { select(band.id) } label: {
                        Text(band.title).font(.system(size: 12, weight: band.depth == 0 ? .medium : .regular))
                            .lineLimit(1).frame(width: placement.labelWidth, height: 22)
                    }.buttonStyle(ReadingQuietButtonStyle())
                        .position(x: 22 + placement.labelX + placement.labelWidth / 2, y: Double(placement.lane) * 28 + 10)
                        .help(description(band)).accessibilityLabel("时间分组：" + band.title)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.frame(height: expanded ? 112 : 56)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 0) {
            Button { expanded.toggle() } label: { Image(systemName: expanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical").frame(width: 32, height: 28) }
                .buttonStyle(ReadingQuietButtonStyle()).help(expanded ? "收拢分组轨道" : "延展分组轨道，为重叠区间留出空间")
                .accessibilityLabel(expanded ? "收拢分组轨道" : "延展分组轨道")
            Button { showsGroups.toggle() } label: { Image(systemName: "list.bullet.indent").frame(width: 32, height: 28) }
                .buttonStyle(ReadingQuietButtonStyle()).help("查看全部时间分组和已有阶段，点击只选中事件，不改变筛选")
                .accessibilityLabel("查看全部时间分组")
                .popover(isPresented: $showsGroups) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(bands) { band in
                                Button { select(band.id); showsGroups = false } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(band.title).font(.subheadline.weight(.medium))
                                        Text(label(band.range.lowerBound) + " — " + label(band.range.upperBound))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                }.buttonStyle(ReadingQuietButtonStyle()).help(description(band))
                            }
                        }.padding(12)
                    }.frame(width: 340, height: min(440, CGFloat(bands.count) * 68 + 24))
                }
            }
        }
    }
    private func description(_ band: TimelineHierarchy.Band) -> String {
        band.title + " · " + String(band.childCount) + " 个已保存子事件\n" + label(band.range.lowerBound) + " — " + label(band.range.upperBound)
            + (band.usesChildrenOnly ? "\n括号仅汇总当前可见子事件的位置，没有补造父事件日期。" : "\n使用已保存的父事件时间；点击选中，不改变地图筛选。")
    }
}
