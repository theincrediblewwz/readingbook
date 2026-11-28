import SwiftUI
import AppKit

enum FloatingPanelPointerStyle: Equatable {
    case move, horizontalResize, verticalResize, diagonalDownResize, diagonalUpResize

    var cursor: NSCursor {
        switch self {
        case .move: return .openHand
        case .horizontalResize: return .resizeLeftRight
        case .verticalResize: return .resizeUpDown
        case .diagonalDownResize, .diagonalUpResize:
            let name = self == .diagonalDownResize ? "arrow.up.left.and.arrow.down.right" : "arrow.up.right.and.arrow.down.left"
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return .crosshair }
            image.size = NSSize(width: 18, height: 18)
            return NSCursor(image: image, hotSpot: NSPoint(x: 9, y: 9))
        }
    }
}

/// Only covers the panel's title/handle, leaving its axis, buttons and text alone.
/// AppKit retains the mouse receiver; window-space deltas never follow the panel.
struct FloatingPanelPointerInput: NSViewRepresentable {
    var epoch: Int
    var style: FloatingPanelPointerStyle = .move
    var docksWindow = false
    @Environment(\.workspaceWindowDock) private var dock
    var begin: () -> Void
    var drag: (CGSize, Bool) -> Void
    var cancel: () -> Void

    func makeNSView(context: Context) -> PointerView { PointerView() }
    func updateNSView(_ view: PointerView, context: Context) {
        if view.epoch != epoch { view.stopTracking(); view.epoch = epoch }
        if view.style != style { view.style = style; view.window?.invalidateCursorRects(for: view) }
        view.begin = begin; view.drag = drag; view.cancel = cancel
        view.dock = docksWindow && style == .move ? dock : nil
    }

    final class PointerView: NSView {
        var epoch = 0
        var style: FloatingPanelPointerStyle = .move { didSet { cachedCursor = nil } }
        var begin: (() -> Void)?
        var drag: ((CGSize, Bool) -> Void)?
        var cancel: (() -> Void)?
        var dock: WorkspaceWindowDockContext?
        private var origin: CGPoint?
        private var didDrag = false
        private var escapeMonitor: Any?
        private var focusObservers: [NSObjectProtocol] = []
        private var cachedCursor: NSCursor?
        private var currentCursor: NSCursor {
            if let cachedCursor { return cachedCursor }
            let value = style.cursor; cachedCursor = value; return value
        }
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: currentCursor) }
        override func mouseDown(with event: NSEvent) {
            stopTracking(); origin = event.locationInWindow; dock?.beginDrag(); begin?()
            (style == .move ? NSCursor.closedHand : currentCursor).set()
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53, let self, self.origin != nil,
                      event.window === self.window, self.window?.attachedSheet == nil else { return event }
                self.stopTracking(); self.cancel?(); return nil
            }
            for (name, object) in [(NSWindow.didResignKeyNotification, window as AnyObject?), (NSApplication.didResignActiveNotification, NSApplication.shared as AnyObject?)] {
                focusObservers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.origin != nil else { return }
                        self.stopTracking(); self.cancel?()
                    }
                })
            }
        }
        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            let delta = CGSize(width: event.locationInWindow.x - origin.x, height: origin.y - event.locationInWindow.y)
            guard didDrag || hypot(delta.width, delta.height) >= 4 else { return }
            didDrag = true; drag?(delta, false); dock?.drag(delta, ended: false)
        }
        override func mouseUp(with event: NSEvent) {
            guard let origin else { return }
            let moved = didDrag
            let delta = CGSize(width: event.locationInWindow.x - origin.x, height: origin.y - event.locationInWindow.y)
            stopTracking(cancelDock: false)
            if moved { drag?(delta, true); dock?.drag(delta, ended: true) } else { cancel?(); dock?.cancelDrag() }
        }
        func stopTracking(cancelDock: Bool = true) {
            let wasTracking = origin != nil
            if wasTracking && cancelDock { dock?.cancelDrag() }
            origin = nil; didDrag = false
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor); self.escapeMonitor = nil }
            for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
            focusObservers = []
            if wasTracking { currentCursor.set() }
        }
        override func cancelOperation(_ sender: Any?) { stopTracking(); cancel?() }
        override func viewDidMoveToWindow() {
            if window == nil {
                let wasTracking = origin != nil; stopTracking()
                if wasTracking { cancel?() }
            }
        }
        deinit {
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
