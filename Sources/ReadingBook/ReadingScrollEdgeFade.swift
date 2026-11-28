import SwiftUI

extension View {
    /// Mark the edges that cut through scrollable content without dimming the
    /// first or last record when it reaches its resting position.
    func readingScrollEdgeFade(_ axis: Axis, length: CGFloat = 10) -> some View {
        modifier(ReadingScrollEdgeFade(axis: axis, length: length))
    }
}

private struct ReadingScrollEdgeFade: ViewModifier {
    private struct Edges: Equatable {
        var start = false
        var end = false
    }

    let axis: Axis
    let length: CGFloat
    @State private var edges = Edges()

    func body(content: Content) -> some View {
        let horizontal = axis == .horizontal
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        content.onScrollGeometryChange(for: Edges.self) { geometry in
            let rect = geometry.visibleRect
            let start = horizontal ? rect.minX : rect.minY
            let end = horizontal ? rect.maxX : rect.maxY
            let extent = horizontal ? geometry.contentSize.width : geometry.contentSize.height
            return Edges(start: start > 1, end: end < extent - 1)
        } action: { _, value in edges = value }
        .mask {
            layout {
                if edges.start { gradient(horizontal, from: .clear, to: .black) }
                Rectangle()
                if edges.end { gradient(horizontal, from: .black, to: .clear) }
            }
        }
    }

    private func gradient(_ horizontal: Bool, from: Color, to: Color) -> some View {
        LinearGradient(colors: [from, to], startPoint: horizontal ? .leading : .top,
                       endPoint: horizontal ? .trailing : .bottom)
            .frame(width: horizontal ? length : nil, height: horizontal ? nil : length)
    }
}
