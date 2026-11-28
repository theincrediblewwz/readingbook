import SwiftUI

/// A stable landmark between turns. Only the border sweeps once on appearance;
/// the Markdown body never inherits an animation or a repeating display clock.
struct ChatQuestionHeading: View {
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var revealed = false
    var body: some View {
        Label("你的问题", systemImage: "person.crop.circle")
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.accent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Palette.accent.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(AngularGradient(colors: [Palette.accent.opacity(0.16), Palette.accent.opacity(0.48),
                        .white.opacity(0.8), Palette.accent.opacity(0.22), Palette.accent.opacity(0.16)],
                        center: .center, angle: .degrees(revealed && !reduceMotion ? 210 : 0)), lineWidth: 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.8), value: revealed)
                    .allowsHitTesting(false)
            }
            .accessibilityIdentifier("chat-question-heading")
            .onAppear { revealed = true }
    }
}
