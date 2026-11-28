import SwiftUI

/// Small atlas symbols, built as vectors rather than emoji. The flame has
/// narrow, wind-swept tongues and a single vermilion ink, with no yellow core.
struct AtlasMapGlyph: Shape {
    let kind: String
    func path(in rect: CGRect) -> Path {
        var p = Path()
        switch kind {
        case "fire":
            p.move(to: .init(x: 5, y: 23))
            p.addCurve(to: .init(x: 3, y: 14), control1: .init(x: 1, y: 21), control2: .init(x: 1, y: 17))
            p.addCurve(to: .init(x: 6, y: 7), control1: .init(x: 5, y: 11), control2: .init(x: 6, y: 10))
            p.addCurve(to: .init(x: 7, y: 16), control1: .init(x: 8, y: 10), control2: .init(x: 5, y: 13))
            p.addCurve(to: .init(x: 13, y: 1), control1: .init(x: 7, y: 8), control2: .init(x: 13, y: 7))
            p.addCurve(to: .init(x: 14, y: 15), control1: .init(x: 18, y: 7), control2: .init(x: 9, y: 10))
            p.addCurve(to: .init(x: 20, y: 7), control1: .init(x: 17, y: 14), control2: .init(x: 16, y: 9))
            p.addCurve(to: .init(x: 22, y: 19), control1: .init(x: 19, y: 12), control2: .init(x: 26, y: 15))
            p.addCurve(to: .init(x: 17, y: 24), control1: .init(x: 21, y: 22), control2: .init(x: 20, y: 23))
            p.closeSubpath()
        case "battle":
            // A single exterior contour keeps opposite winding and white
            // subpath outlines from cutting a hole through the crossed blades.
            let outline: [CGPoint] = [
                .init(x: 3, y: 1), .init(x: 6, y: 2), .init(x: 12, y: 8.5),
                .init(x: 18, y: 2), .init(x: 21, y: 1), .init(x: 22, y: 5),
                .init(x: 15.12, y: 11.88), .init(x: 18, y: 15),
                .init(x: 20, y: 13), .init(x: 22, y: 15), .init(x: 19, y: 18),
                .init(x: 23, y: 22), .init(x: 21, y: 24), .init(x: 17, y: 20),
                .init(x: 14, y: 23), .init(x: 12, y: 21), .init(x: 10, y: 23),
                .init(x: 7, y: 20), .init(x: 3, y: 24), .init(x: 1, y: 22),
                .init(x: 5, y: 18), .init(x: 2, y: 15), .init(x: 4, y: 13),
                .init(x: 6, y: 15), .init(x: 8.88, y: 11.88), .init(x: 2, y: 5)
            ]
            p.move(to: outline[0])
            for point in outline.dropFirst() { p.addLine(to: point) }
            p.closeSubpath()
            // Keep the space between the hilts, below the solid blade crossing.
            p.move(to: .init(x: 9, y: 18))
            p.addLine(to: .init(x: 12, y: 15)); p.addLine(to: .init(x: 15, y: 18))
            p.addLine(to: .init(x: 12, y: 21)); p.closeSubpath()
        case "retreat":
            p.move(to: .init(x: 10, y: 3)); p.addLine(to: .init(x: 1, y: 10)); p.addLine(to: .init(x: 10, y: 17))
            p.addLine(to: .init(x: 10, y: 12)); p.addLine(to: .init(x: 16, y: 12))
            p.addCurve(to: .init(x: 17, y: 23), control1: .init(x: 24, y: 12), control2: .init(x: 24, y: 21))
            p.addCurve(to: .init(x: 16, y: 7), control1: .init(x: 30, y: 20), control2: .init(x: 25, y: 7))
            p.addLine(to: .init(x: 10, y: 7)); p.closeSubpath()
        case "event":
            p.addRoundedRect(in: CGRect(x: 4, y: 1, width: 16, height: 23), cornerSize: .init(width: 1.5, height: 1.5))
            p.move(to: .init(x: 14, y: 1)); p.addLine(to: .init(x: 14, y: 8)); p.addLine(to: .init(x: 20, y: 8)); p.closeSubpath()
        case "group":
            // Two receding page edges and one readable front page, rather than
            // three intersecting frames that turn into a knot at map scale.
            p.addRoundedRect(in: CGRect(x: 7, y: 0, width: 12, height: 2), cornerSize: .init(width: 1, height: 1))
            p.addRoundedRect(in: CGRect(x: 4, y: 4, width: 18, height: 2), cornerSize: .init(width: 1, height: 1))
            p.addRoundedRect(in: CGRect(x: 2, y: 8, width: 22, height: 17), cornerSize: .init(width: 2.5, height: 2.5))
            p.addRoundedRect(in: CGRect(x: 7, y: 13, width: 12, height: 1.4), cornerSize: .init(width: 0.7, height: 0.7))
            p.addRoundedRect(in: CGRect(x: 7, y: 18, width: 9, height: 1.4), cornerSize: .init(width: 0.7, height: 0.7))
        default: break
        }
        return p.applying(.init(scaleX: rect.width / 26, y: rect.height / 26).translatedBy(x: 0.4, y: 0.4))
    }
}

struct ReadingSelectionGlint: ViewModifier {
    let selected: Bool
    let radius: CGFloat
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var sweep: CGFloat = 0
    @State private var glowing = false
    @State private var revision = 0
    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Palette.accent.opacity(selected ? 0.5 : 0), lineWidth: 0.9)
                .overlay {
                    if glowing {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .trim(from: max(0, sweep - 0.15), to: sweep)
                            .stroke(LinearGradient(colors: [.clear, .cyan.opacity(0.6), .white], startPoint: .leading, endPoint: .trailing),
                                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                            .shadow(color: .blue.opacity(0.45), radius: 3)
                    }
                }.allowsHitTesting(false).accessibilityHidden(true)
        }.onChange(of: selected) { _, value in
            revision += 1; let token = revision; glowing = false; sweep = 0
            guard value && !reduceMotion else { return }
            glowing = true
            withAnimation(.linear(duration: 0.6), completionCriteria: .removed) { sweep = 1 } completion: {
                if revision == token { glowing = false }
            }
        }.onChange(of: reduceMotion) { _, value in if value { revision += 1; glowing = false } }
    }
}
extension View {
    func readingSelectionGlint(selected: Bool, radius: CGFloat = 12) -> some View {
        modifier(ReadingSelectionGlint(selected: selected, radius: radius))
    }
}
