import SwiftUI

/// Both the built-in map and freely composed workbench use this title and
/// geometry. Data sources and temporal authority remain with their owners.
enum TimelinePanelMetrics {
    static let headerHeight: CGFloat = 60
    static let leading: CGFloat = 18
    static let trailing: CGFloat = 6
    static let radius: CGFloat = 24
    static let compactContentHeight: CGFloat = 280
}

struct TimelinePanelTitle: View {
    let title: String
    var subtitle: String? = nil
    var maximumTitleLines = 2
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.grid.2x3.fill").font(.system(size: 10)).foregroundStyle(.tertiary).accessibilityHidden(true)
            Image(systemName: "clock").foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(maximumTitleLines)
                if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
    }
}

struct TimelineNoRecords: View {
    var hasEvents = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "clock.badge.questionmark").foregroundStyle(.secondary).padding(.top, 2)
            Text(hasEvents ? "已有记录还没有当前时间轴可用的时间。可改用原文顺序，或查看记录详情。" : "当前查看范围还没有已整理的事件。")
                .font(.system(size: 14)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: "info.circle").foregroundStyle(.secondary)
                .help(hasEvents ? "保留已有事件和原文依据，不补造日期。没有可比较时间时不显示虚构的刻度。" : "更换范围只显示已有资料，不会自动分析原书。可以在伴读与对话中请 AI 整理当前范围。")
        }.padding(.horizontal, 18).padding(.vertical, 18).frame(maxWidth: .infinity, alignment: .leading)
    }
}
