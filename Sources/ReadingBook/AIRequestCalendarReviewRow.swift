import SwiftUI
import ReadingCore

struct AIRequestCalendarReviewRow: View {
    @EnvironmentObject private var store: AppStore
    let item: AICalendarReviewItem
    let opensOnArrival: Bool
    let revealOriginal: (() -> Void)?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button { expanded.toggle() } label: {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.system(size: 13, weight: .medium))
                        Text(item.date).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Text(decision).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(decisionColor).multilineTextAlignment(.trailing)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }.padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(ReadingQuietButtonStyle())
                .accessibilityLabel((expanded ? "收起" : "展开") + item.title + " · " + decision)
                .accessibilityIdentifier("ai-calendar-review-" + item.id)
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if !item.reason.isEmpty {
                        Text(item.decision == .inferredDate ? "推测理由" : "复核理由").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Text(item.reason).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            .accessibilityIdentifier("ai-calendar-reason-" + item.id)
                    }
                    if let book = store.book {
                        let indices = item.distinctSourceIndices
                        ForEach(indices, id: \.self) { index in
                            let source = item.sources[index]
                            if let unit = book.units.first(where: { $0.id == source.unitID }) {
                                let anchor = source.resolve(in: book)
                                let locator = anchor.map { unit.locator(for: $0) } ?? unit.locator
                                Button { open(source, anchor: anchor) } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Label(sourceTitle(source) + " · " + locator, systemImage: "book")
                                            .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.accent)
                                        if let anchor {
                                            Text(preview(anchor.quote)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }.padding(.vertical, 3)
                                }.buttonStyle(ReadingQuietButtonStyle())
                                    .accessibilityIdentifier("ai-calendar-source-\(item.id)-\(index)")
                            }
                        }
                    }
                }.padding(.horizontal, 10).padding(.bottom, 8)
            }
        }.background(expanded ? Palette.accent.opacity(0.07) : Color.secondary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            .onChange(of: opensOnArrival, initial: true) { _, focused in if focused { expanded = true } }
    }

    private var decision: String {
        switch item.decision {
        case .recordedDate: return "原文明示"
        case .recordedAgreement: return "原文明示 · 约期"
        case .inferredDate: return "据原文推测"
        case .needsCorrection: return "日期需修正"
        case .insufficientEvidence: return "待补依据"
        }
    }

    private var decisionColor: Color {
        switch item.decision {
        case .recordedDate, .recordedAgreement: return Palette.accent
        case .inferredDate, .needsCorrection: return Palette.copper
        case .insufficientEvidence: return .secondary
        }
    }

    private func sourceTitle(_ source: AICalendarReviewItem.Source) -> String {
        if source.role == .date { return "日期依据" }
        if item.decision == .recordedAgreement { return "约期原文" }
        return "事件原文"
    }

    private func preview(_ quote: String) -> String {
        let first = String(quote.prefix(60)).split(whereSeparator: \.isNewline).joined(separator: " ")
        return quote.count > 60 ? first + "…" : first
    }

    private func open(_ source: AICalendarReviewItem.Source, anchor: SourceAnchor?) {
        guard let book = store.book, book.units.contains(where: { $0.id == source.unitID }) else { return }
        if let anchor { store.followReadingEvidence(.anchor(anchor)) }
        else { store.navigateToEvidenceUnit(source.unitID) }
        revealOriginal?()
    }
}
