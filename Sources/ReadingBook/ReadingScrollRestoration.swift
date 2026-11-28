import SwiftUI

/// Renderer-owned geometry is sampled without publishing a workspace update
/// for every wheel tick. Navigation copies the last value before unmounting.
@MainActor
final class ReadingScrollMemory {
    struct Position {
        let offset: CGFloat
        let width: CGFloat
        let isAtEnd: Bool
        var leadingID: String?
    }

    var position: Position?
    init(position: Position? = nil) { self.position = position }

    func snapshot() -> ReadingScrollMemory { ReadingScrollMemory(position: position) }
}

struct ReadingScrollRestoration: ViewModifier {
    let scroll: ReadingScrollMemory?
    var rowIDs: [String] = []
    @State private var position = ScrollPosition(idType: String.self)
    @State private var didRestoreScroll = false

    func body(content: Content) -> some View {
        if scroll == nil { content }
        else {
            content.scrollPosition($position, anchor: .top)
                .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, geometry in
                    observeScroll(geometry)
                }
                .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.1) { visible in
                    if didRestoreScroll { scroll?.position?.leadingID = rowIDs.first(where: visible.contains) }
                }
        }
    }

    private func observeScroll(_ geometry: ScrollGeometry) {
        guard let scroll, geometry.containerSize.width > 0, geometry.containerSize.height > 0,
              geometry.contentSize.height > 0 else { return }
        if !didRestoreScroll {
            didRestoreScroll = true
            if let saved = scroll.position, saved.offset > 0 {
                withTransaction(Transaction(animation: nil)) {
                    if saved.isAtEnd {
                        position.scrollTo(edge: .bottom)
                    } else if abs(geometry.containerSize.width - saved.width) > 1, let row = saved.leadingID, rowIDs.contains(row) {
                        position.scrollTo(id: row, anchor: .top)
                    } else {
                        position.scrollTo(y: saved.offset)
                    }
                }
                return
            }
        }
        let maximum = max(0, geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom - geometry.containerSize.height)
        let offset = min(maximum, max(0, geometry.contentOffset.y + geometry.contentInsets.top))
        scroll.position = .init(offset: offset, width: geometry.containerSize.width,
                                isAtEnd: maximum > 0 && maximum - offset <= 0.5, leadingID: scroll.position?.leadingID)
    }
}
