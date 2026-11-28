import SwiftUI
import ReadingCore

private struct ReadingPanelSizingScope: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    var readingPanelSizingScope: String? {
        get { self[ReadingPanelSizingScope.self] }
        set { self[ReadingPanelSizingScope.self] = newValue }
    }
}

/// Measure the mounted content inside its scroll view, at its actual width.
/// A section name is unique within one panel; unrelated floating panels and
/// inactive tabs cannot contribute to that panel's height.
struct ReadingPanelHeights: PreferenceKey {
    static var defaultValue: [String: [String: CGFloat]] = [:]
    static func reduce(value: inout [String: [String: CGFloat]], nextValue: () -> [String: [String: CGFloat]]) {
        for (scope, sections) in nextValue() {
            value[scope, default: [:]].merge(sections, uniquingKeysWith: max)
        }
    }
}

private struct ReadingPanelHeight: ViewModifier {
    @Environment(\.readingPanelSizingScope) private var scope
    let section: String
    var extra: CGFloat
    func body(content: Content) -> some View {
        content.background {
            if let scope {
                GeometryReader { geometry in
                    let height = geometry.size.height + extra
                    Color.clear.preference(key: ReadingPanelHeights.self,
                        value: height.isFinite && height >= 0 ? [scope: [section: ceil(height)]] : [:])
                }.allowsHitTesting(false)
            }
        }
    }
}

private struct ReadingPanelSizingReceiver: ViewModifier {
    let id: String
    let combine: ([String: CGFloat]) -> CGFloat
    let changed: (CGFloat) -> Void
    @State private var pending: Task<Void, Never>?
    @State private var reported: CGFloat?
    @State private var reportedScope: String?
    func body(content: Content) -> some View {
        content.environment(\.readingPanelSizingScope, id)
            .onPreferenceChange(ReadingPanelHeights.self) { values in
                guard let sections = values[id], !sections.isEmpty else { return }
                let height = combine(sections)
                if reportedScope != id { reported = nil; reportedScope = id }
                // Returning to the last reported size must still cancel a
                // queued intermediate size from an earlier layout pass.
                pending?.cancel(); pending = nil
                guard PanelContentSizing.changed(from: reported, to: height) else { return }
                pending = Task { @MainActor in
                    // Coalesce a layout pass or several WebKit height updates;
                    // never publish a store change from the measurement pass.
                    do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
                    guard !Task.isCancelled else { return }
                    reported = ceil(height); changed(ceil(height))
                }
            }
            .onDisappear { pending?.cancel(); pending = nil }
    }
}

extension View {
    func readingPanelHeight(_ section: String = "body", extra: CGFloat = 0) -> some View {
        modifier(ReadingPanelHeight(section: section, extra: extra))
    }
    func readingPanelSizing(_ id: String,
                            combine: @escaping ([String: CGFloat]) -> CGFloat = { $0.values.reduce(0, +) },
                            changed: @escaping (CGFloat) -> Void) -> some View {
        modifier(ReadingPanelSizingReceiver(id: id, combine: combine, changed: changed))
    }
    /// Popovers have no saved user size. Their actual content still uses the
    /// same measurement and bounds policy as resizable floating windows.
    func readingFittedHeight(minimum: CGFloat = 80, maximum: CGFloat = 520) -> some View {
        modifier(ReadingContentFittedHeight(minimum: minimum, maximum: maximum))
    }
}

private struct ReadingContentFittedHeight: ViewModifier {
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var scope = UUID().uuidString
    @State private var naturalHeight: CGFloat?
    let minimum: CGFloat
    let maximum: CGFloat
    func body(content: Content) -> some View {
        content.frame(height: PanelContentSizing.height(natural: naturalHeight, fallback: min(220, maximum), minimum: minimum, maximum: maximum))
            .readingPanelSizing("popover." + scope) { value in
                withAnimation(ReadingPanelMotion.sizing(reduce: reduceMotion)) { naturalHeight = value }
            }
            .readingPanelHeight("popover." + scope)
    }
}

enum ReadingPanelMotion {
    static func sizing(reduce: Bool) -> Animation? { reduce ? nil : .easeOut(duration: 0.18) }
}
