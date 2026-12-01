import SwiftUI

/// A small, shared spacing scale keeps controls calm and easy to acquire without
/// turning a reading workspace into a wall of oversized buttons.
enum ReadingLayout {
    static let controlHeight: CGFloat = 44
    static let workspaceToolbarTopInset: CGFloat = 14
    static let workspaceToolbarClearance = workspaceToolbarTopInset + controlHeight + 10
    static let groupSpacing: CGFloat = 8
    static let panelPadding: CGFloat = 16
    static let panelHeaderHeight: CGFloat = 56
    static let panelTitleSize: CGFloat = 16
    static let bodySize: CGFloat = 15
    static let secondarySize: CGFloat = 13
    static let nodeBrowserWidth: CGFloat = 370
    static let navigationRowHeight: CGFloat = 48
}

enum ReadingMotion {
    static func animation(reduce: Bool) -> Animation? {
        reduce ? nil : .snappy(duration: 0.24, extraBounce: 0.04)
    }
}

private struct WorkspaceGlassFusionKey: EnvironmentKey { static let defaultValue: WorkspaceGlassFusion? = nil }
private struct WorkspaceSuppressOuterGlassKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var workspaceGlassFusion: WorkspaceGlassFusion? {
        get { self[WorkspaceGlassFusionKey.self] }
        set { self[WorkspaceGlassFusionKey.self] = newValue }
    }
    var workspaceSuppressOuterGlass: Bool {
        get { self[WorkspaceSuppressOuterGlassKey.self] }
        set { self[WorkspaceSuppressOuterGlassKey.self] = newValue }
    }
}

/// Content remains at a stable identity while only its backdrop changes shape.
/// The panel and docking neck share one outline, tint and sampling region.
struct ReadingGlassSurface: ViewModifier {
    var radius: CGFloat = 22
    var interactive = false
    var prominent = false
    var highlighted = false
    @Environment(\.readingReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    @Environment(\.workspaceGlassFusion) private var fusion
    @Environment(\.workspaceSuppressOuterGlass) private var suppressed

    func body(content: Content) -> some View {
        let contour = fusion?.contour(radius: radius)
        let insets = fusion.map { value in
            let bounds = contour!.bounds
            return EdgeInsets(top: value.surface.minY - bounds.minY,
                              leading: value.surface.minX - bounds.minX,
                              bottom: bounds.maxY - value.surface.maxY,
                              trailing: bounds.maxX - value.surface.maxX)
        } ?? EdgeInsets()
        let shape = Outline(radius: radius, fused: contour?.path)
        // The native effect must wrap its foreground, otherwise a separate
        // background sampling layer can blur the controls it is meant to back.
        // Padding expands only that sampling region; inverse padding preserves
        // the content's layout and identity throughout contact and restoration.
        material(content.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .environment(\.workspaceGlassFusion, nil)
            .environment(\.workspaceSuppressOuterGlass, false)
            .padding(insets), shape: shape)
            .overlay {
                if !suppressed {
                    shape.stroke(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.27 : 0.9), Palette.line.opacity(prominent ? 0.95 : 0.65)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: prominent ? 1 : 0.7)
                        .allowsHitTesting(false)
                    if highlighted { shape.stroke(Palette.accent.opacity(0.13), lineWidth: 0.7).allowsHitTesting(false) }
                }
            }
            .shadow(color: suppressed ? .clear : .black.opacity(scheme == .dark ? (prominent ? 0.38 : 0.27) : (prominent ? 0.15 : 0.085)), radius: prominent ? 28 : 20, x: 0, y: prominent ? 14 : 8)
            .shadow(color: suppressed ? .clear : .black.opacity(scheme == .dark ? 0.14 : (prominent ? 0.075 : 0.04)), radius: 4, x: 0, y: 2)
            .shadow(color: suppressed ? .clear : .black.opacity(scheme == .dark ? 0.10 : 0.09), radius: 1.5, x: 0, y: 0.5)
            .padding(EdgeInsets(top: -insets.top, leading: -insets.leading,
                                bottom: -insets.bottom, trailing: -insets.trailing))
    }
    private struct Outline: Shape {
        let radius: CGFloat
        let fused: Path?
        func path(in rect: CGRect) -> Path {
            fused?.offsetBy(dx: rect.minX, dy: rect.minY)
                ?? RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        }
    }
    @ViewBuilder private func material<Surface: View>(_ content: Surface, shape: Outline) -> some View {
        if reduceTransparency {
            content.background(suppressed ? Color.clear : Palette.surface, in: shape)
        } else if #available(macOS 26.0, *) {
            content
                .background(Palette.surface.opacity(!suppressed && prominent ? (scheme == .dark ? 0.88 : 0.84) : 0), in: shape)
                .glassEffect(suppressed ? .identity : .regular.interactive(interactive), in: shape)
        } else {
            content
                .background(Palette.surface.opacity(!suppressed && prominent ? 0.72 : 0), in: shape)
                .background {
                    if !suppressed { shape.fill(.regularMaterial) }
                }
        }
    }

}

/// Quiet controls keep their existing layout but always acknowledge pointer
/// hover and press. Unlike the toolbar style this adds no sizing or padding.
struct ReadingQuietButtonStyle: ButtonStyle {
    var radius: CGFloat = 10
    @Environment(\.isEnabled) private var enabled
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(Palette.accent.opacity(enabled ? (configuration.isPressed ? 0.14 : hovered ? 0.075 : 0) : 0),
                in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: hovered)
    }
}

/// Native Menu labels keep their intrinsic size and extraction semantics.
struct ReadingHoverSurface: ViewModifier {
    var radius: CGFloat = 10
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.readingReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.background {
            ReadingGlassHighlight(shape: RoundedRectangle(cornerRadius: radius, style: .continuous),
                                  strength: enabled && hovered ? 0.6 : 0)
        }
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: hovered)
    }
}

/// Tint and specular light both sit inside the parent glass material.
struct ReadingGlassHighlight<Outline: InsettableShape>: View {
    let shape: Outline
    let strength: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.readingReduceTransparency) private var reduceTransparency

    var body: some View {
        let dark = scheme == .dark
        let tint = Palette.accent.opacity(strength * (reduceTransparency ? 0.14 : 0.075))
        let light = Color.white.opacity(strength * (dark ? 0.09 : 0.49))
        shape.fill(tint)
            .overlay {
                if !reduceTransparency {
                    shape.fill(LinearGradient(stops: [.init(color: light, location: 0),
                        .init(color: .clear, location: 0.42), .init(color: light.opacity(0.30), location: 1)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [light, tint.opacity(0.74), light.opacity(0.42)],
                    startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8)
            }
            .allowsHitTesting(false)
    }
}

/// The terminal segment reaches the island's top, bottom and outer edge. The
/// enclosing glass clips its trailing corners to the shared silhouette.
struct ReadingIslandEndButtonStyle: ButtonStyle {
    let selected: Bool
    @State private var hovered = false
    @Environment(\.readingReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let glow = enabled ? (configuration.isPressed ? 1.45 : selected ? (hovered ? 1.35 : 1) : hovered ? 1 : 0) : 0
        configuration.label
            .frame(height: ReadingLayout.controlHeight)
            .background {
                ReadingGlassHighlight(shape: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14),
                                      strength: glow)
            }
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: glow)
    }
}

struct ReadingToolbarButtonStyle: ButtonStyle {
    var selected = false
    @Environment(\.readingReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .padding(.horizontal, 10).frame(minWidth: ReadingLayout.controlHeight, minHeight: ReadingLayout.controlHeight)
            .background {
                ReadingGlassHighlight(shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                    strength: configuration.isPressed ? 1.85 : selected ? (hovered ? 1.65 : 1.30) : hovered ? 0.75 : 0).padding(4)
            }
            .foregroundStyle(selected ? Palette.accent : .primary)
            .opacity(enabled ? 1 : 0.42)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(ReadingMotion.animation(reduce: reduceMotion), value: configuration.isPressed)
            .animation(ReadingMotion.animation(reduce: reduceMotion), value: hovered)
            .animation(ReadingMotion.animation(reduce: reduceMotion), value: selected)
            .onHover { hovered = $0 }
    }
}

/// The paired actions in companion and editor surfaces share the reference
/// design's generous targets, blue primary and quiet outlined secondary.
struct ReadingActionButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 15, weight: .medium)).padding(.horizontal, 12)
            .frame(minHeight: 44).frame(maxWidth: .infinity)
            .foregroundStyle(prominent ? Color.white : Palette.ink)
            .background(prominent ? Palette.accent : Palette.paper.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).fill(prominent ? Color.white.opacity(enabled && hovered ? 0.09 : 0) : Palette.accent.opacity(enabled && hovered ? 0.06 : 0)).allowsHitTesting(false) }
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(prominent ? Color.white.opacity(0.22) : Palette.accent.opacity(0.14), lineWidth: 0.8) }
            .shadow(color: Palette.accent.opacity(prominent ? 0.16 : 0), radius: 10, y: 4)
            .opacity(enabled ? 1 : 0.45).scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(ReadingMotion.animation(reduce: reduceMotion), value: configuration.isPressed)
            .onHover { hovered = $0 }
            .animation(ReadingMotion.animation(reduce: reduceMotion), value: hovered)
    }
}

extension View {
    func readingGlass(radius: CGFloat = 20, interactive: Bool = false, prominent: Bool = false, highlighted: Bool = false) -> some View {
        modifier(ReadingGlassSurface(radius: radius, interactive: interactive, prominent: prominent, highlighted: highlighted))
    }
    func readingMapControlGlass() -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return background(Palette.surface.opacity(0.65), in: shape)
            .readingGlass(radius: 14, interactive: true)
            .overlay { shape.strokeBorder(.primary.opacity(0.21), lineWidth: 1).allowsHitTesting(false) }
    }
    @ViewBuilder func readingGlassGroup() -> some View {
        if #available(macOS 26.0, *) { GlassEffectContainer(spacing: 16) { self } }
        else { self }
    }
    @ViewBuilder func readingGlassIdentity(_ id: String, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) { self.glassEffectID(id, in: namespace) }
        else { self }
    }
}
