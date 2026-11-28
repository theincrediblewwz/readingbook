import AppKit
import SwiftUI

/// Actions belong to this host window, never whichever floating panel is key.
struct FrostWindowControls: View {
    @StateObject private var host = Host()
    var body: some View {
        HStack(spacing: 0) {
            control("关闭窗口", symbol: "xmark", enabled: host.window?.styleMask.contains(.closable) == true) { $0.performClose(nil) }
            control("最小化窗口", symbol: "minus", enabled: host.window?.styleMask.contains(.miniaturizable) == true) { $0.performMiniaturize(nil) }
            control("切换全屏", symbol: "arrow.up.left.and.arrow.down.right", enabled: host.window?.styleMask.contains(.resizable) == true) { $0.toggleFullScreen(nil) }
        }.padding(4).readingGlass(radius: 24, interactive: true)
            .background(Probe(host: host).frame(width: 0, height: 0))
            .accessibilityElement(children: .contain).accessibilityLabel("窗口控制")
    }
    private func control(_ title: String, symbol: String, enabled: Bool, action: @escaping (NSWindow) -> Void) -> some View {
        Button { if let window = host.window { action(window) } } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 32, height: 36).contentShape(Capsule())
        }.buttonStyle(ReadingQuietButtonStyle()).disabled(!enabled).help(title).accessibilityLabel(title)
            .accessibilityIdentifier("window-control-" + symbol)
    }
    @MainActor private final class Host: ObservableObject {
        weak var window: NSWindow?
        func attach(_ next: NSWindow?) {
            guard window !== next else { return }
            objectWillChange.send(); window = next
            // Only hide the traffic lights after the replacement has a host.
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                next?.standardWindowButton(type)?.isHidden = true
            }
        }
    }
    private struct Probe: NSViewRepresentable {
        let host: Host
        func makeNSView(context: Context) -> Attachment { let view = Attachment(); view.host = host; return view }
        func updateNSView(_ view: Attachment, context: Context) { view.host = host; view.publishWindow() }
        final class Attachment: NSView {
            weak var host: Host?
            override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); publishWindow() }
            func publishWindow() {
                let target = window
                DispatchQueue.main.async { [weak self, weak target] in
                    guard let self, self.window === target else { return }; self.host?.attach(target)
                }
            }
        }
    }
}
