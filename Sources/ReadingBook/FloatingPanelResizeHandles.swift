import SwiftUI
import ReadingCore

/// A narrow native perimeter shared by reading and component cards. The body
/// retains scrolling/text selection and the title retains movement/docking.
struct FloatingPanelResizeHandles: View {
    var title: String
    var epoch: Int
    var begin: () -> Void
    var resize: (CGSize, FloatingPanelResizeDirection, Bool) -> Void
    var cancel: () -> Void

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                ForEach(FloatingPanelResizeDirection.allCases, id: \.self) { direction in
                    let rect = handleFrame(direction, size: geometry.size)
                    FloatingPanelPointerInput(epoch: epoch, style: cursor(direction), begin: begin,
                        drag: { delta, ended in resize(delta, direction, ended) }, cancel: cancel)
                        .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                        .help("拖动边缘或角落调整\(title)大小").accessibilityHidden(true)
                }
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 9)).foregroundStyle(.tertiary)
                    .frame(width: 16, height: 16).position(x: geometry.size.width - 8, y: geometry.size.height - 8)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
    private func handleFrame(_ direction: FloatingPanelResizeDirection, size: CGSize) -> CGRect {
        let corner: CGFloat = 16, edge: CGFloat = 6
        switch direction {
        case .top: return CGRect(x: corner, y: 0, width: max(0, size.width - corner * 2), height: edge)
        case .bottom: return CGRect(x: corner, y: size.height - edge, width: max(0, size.width - corner * 2), height: edge)
        case .leading: return CGRect(x: 0, y: corner, width: edge, height: max(0, size.height - corner * 2))
        case .trailing: return CGRect(x: size.width - edge, y: corner, width: edge, height: max(0, size.height - corner * 2))
        case .topLeading: return CGRect(x: 0, y: 0, width: corner, height: corner)
        case .topTrailing: return CGRect(x: size.width - corner, y: 0, width: corner, height: corner)
        case .bottomLeading: return CGRect(x: 0, y: size.height - corner, width: corner, height: corner)
        case .bottomTrailing: return CGRect(x: size.width - corner, y: size.height - corner, width: corner, height: corner)
        }
    }
    private func cursor(_ direction: FloatingPanelResizeDirection) -> FloatingPanelPointerStyle {
        switch direction {
        case .top, .bottom: return .verticalResize
        case .leading, .trailing: return .horizontalResize
        case .topLeading, .bottomTrailing: return .diagonalDownResize
        case .topTrailing, .bottomLeading: return .diagonalUpResize
        }
    }
}
