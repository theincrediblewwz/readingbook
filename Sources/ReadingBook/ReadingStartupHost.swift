import SwiftUI

/// Loading is a separate state from a genuinely empty library. No timer or
/// artificial minimum display time delays an already-ready local collection.
struct ReadingStartupHost: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var opening = true
    var body: some View {
        ZStack {
            WorkspaceView().opacity(opening ? 0 : 1).allowsHitTesting(!opening).accessibilityHidden(opening)
            if opening {
                Palette.canvas.ignoresSafeArea()
                BrandGlyph(name: "mark").frame(width: 58, height: 58).foregroundStyle(Palette.accent)
                    .accessibilityLabel("正在打开书库").accessibilityIdentifier("library-startup-logo")
                    .transition(.opacity)
                FrostWindowControls().padding(.top, ReadingLayout.workspaceToolbarTopInset).padding(.leading, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        // Loading and WorkspaceView must share the same origin under the
        // transparent titlebar. Otherwise the loading controls use the native
        // titlebar inset and jump upward when the workspace replaces them.
        .ignoresSafeArea(.container, edges: .top)
        .task {
            await store.load()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { opening = false }
        }
    }
}
