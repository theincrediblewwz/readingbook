import AppKit
import SwiftUI
import ReadingCore

/// Modeless diagnostics: never changes the reader/companion panel's saved
/// frame, blocks its editor, or suspends an AI task when this window closes.
@MainActor final class AIRequestHistoryWindow: NSObject, NSWindowDelegate {
    private weak var store: AppStore?
    private var panel: NSWindow?
    private weak var ownerWindow: NSWindow?
    private var state: AIProgressObservableState?
    private var manualSize = false
    private var naturalHeight: CGFloat?
    private var automaticResize = false
    private var resizeGeneration = 0

    init(store: AppStore) { self.store = store }

    func show(_ state: AIProgressObservableState, focusing step: AIProgressPresentationState.ToolStep? = nil) {
        guard let store else { return }
        if let panel, self.state === state, step == nil { panel.makeKeyAndOrderFront(nil); return }
        if let key = NSApp.keyWindow, key !== panel { ownerWindow = key }
        let owner = ownerWindow
        let panel = self.panel ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 660),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let first = self.panel == nil
        self.panel = panel; self.state = state
        panel.title = "请求记录与详情"; panel.titleVisibility = .hidden; panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false; panel.delegate = self
        panel.minSize = NSSize(width: 680, height: 180)
        panel.backgroundColor = .clear; panel.isOpaque = false
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.contentView = NSHostingView(rootView: AIRequestHistoryView(state: state, onClose: { [weak self] in self?.close() }, usesNativeWindowSurface: true,
            naturalHeightChanged: { [weak self] height in self?.fitContent(height) },
            resetSize: { [weak self] in
                guard let self else { return }; self.manualSize = false
                if let height = self.naturalHeight { self.fitContent(height) }
            }, focusedStep: step, revealOriginal: { [weak self] in
                guard let self else { return }
                if let ownerWindow = self.ownerWindow, ownerWindow.isVisible { ownerWindow.makeKeyAndOrderFront(nil) }
                else { self.panel?.orderBack(nil) }
            })
            .environmentObject(store).ignoresSafeArea())
        if first {
            if let screen = owner?.screen ?? NSScreen.main {
                let space = screen.visibleFrame
                let size = NSSize(width: min(900, space.width - 48), height: min(360, space.height - 64))
                panel.setFrame(NSRect(x: space.midX - size.width / 2, y: space.midY - size.height / 2, width: size.width, height: size.height), display: false)
            } else { panel.center() }
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func fitContent(_ height: CGFloat) {
        naturalHeight = height
        guard !manualSize, let panel, !panel.inLiveResize || automaticResize else { return }
        let space = (panel.screen ?? NSScreen.main)?.visibleFrame ?? panel.frame
        let wanted = PanelContentSizing.height(natural: height, fallback: 360, minimum: 180, maximum: max(0, space.height - 64))
        guard abs(panel.frame.height - wanted) > 0.5 else { return }
        var target = panel.frame
        target.origin.y = min(space.maxY - wanted - 16, max(space.minY + 16, target.maxY - wanted))
        target.size.height = wanted
        resizeGeneration &+= 1
        let generation = resizeGeneration
        automaticResize = true
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrame(target, display: true); automaticResize = false
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18; panel.animator().setFrame(target, display: true)
            } completionHandler: { [weak self, weak panel] in
                Task { @MainActor in
                    guard let self, self.panel === panel, self.resizeGeneration == generation else { return }
                    self.automaticResize = false
                }
            }
        }
    }
    func windowWillStartLiveResize(_ notification: Notification) {
        // AppKit also emits this during an animator-driven frame change.
        // Only a reader's resize should disable content fitting.
        let pointerResize: Bool
        if let panel, NSApp.currentEvent?.window === panel, (NSEvent.pressedMouseButtons & 1) != 0 {
            let pointer = NSEvent.mouseLocation
            pointerResize = panel.frame.insetBy(dx: -4, dy: -4).contains(pointer)
                && !panel.frame.insetBy(dx: 16, dy: 16).contains(pointer)
        } else { pointerResize = false }
        guard !automaticResize || pointerResize else { return }
        manualSize = true; automaticResize = false; resizeGeneration &+= 1
    }
    func close() { panel?.close() }
    func windowWillClose(_ notification: Notification) {
        panel?.contentView = nil; panel = nil; state = nil; manualSize = false; naturalHeight = nil; automaticResize = false; resizeGeneration &+= 1
        if store?.requestHistoryWindow === self { store?.requestHistoryWindow = nil }
    }
}

@MainActor extension AppStore {
    func showAIRequestHistory(_ state: AIProgressObservableState, focusing step: AIProgressPresentationState.ToolStep? = nil) {
        if requestHistoryWindow == nil { requestHistoryWindow = AIRequestHistoryWindow(store: self) }
        requestHistoryWindow?.show(state, focusing: step)
    }
}
