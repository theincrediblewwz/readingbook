import SwiftUI
import ReadingCore

struct CompositionEvidencePreview {
    let primary: Evidence?
    let remaining: [Evidence]

    init(_ evidence: [Evidence], in units: [SourceUnit]) {
        let ids = Set(evidence.map(\.unitID))
        let text = Dictionary(units.filter { ids.contains($0.id) }.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<Evidence>()
        let available = evidence.compactMap { proof -> Evidence? in
            let quote = proof.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !quote.isEmpty, let source = text[proof.unitID], source.range(of: quote, options: .literal) != nil else { return nil }
            let entry = Evidence(unitID: proof.unitID, quote: quote)
            return seen.insert(entry).inserted ? entry : nil
        }
        let first = ReadingEvidenceExcerpt.short(available, near: nil) { text[$0] } ?? available.first
        primary = first
        remaining = available.filter { $0 != first }
    }
}

struct CompositionRelationDetails: View {
    @EnvironmentObject private var store: AppStore
    let edge: CompositionEdge
    let endpoints: [String]
    let close: () -> Void

    var body: some View {
        let proofs = CompositionEvidencePreview(edge.evidence, in: store.book?.units ?? [])
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Palette.accent).accessibilityHidden(true)
                Text(endpoints.joined(separator: " → ")).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if edge.temporalMatch == .possible || edge.temporalMatch == .unknown {
                    Image(systemName: "clock.badge.questionmark").foregroundStyle(Palette.copper)
                        .help("关系时间待考").accessibilityLabel("关系时间待考")
                }
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 30, height: 30)
                }.buttonStyle(ReadingQuietButtonStyle()).accessibilityLabel("收起关系详情")
                    .accessibilityIdentifier("composition-relation-close")
            }
            Text(edge.label).font(.system(size: 14)).lineLimit(4).textSelection(.enabled)
            if let proof = proofs.primary {
                let locator = store.book?.units.first { $0.id == proof.unitID }.map { ReadingEvidenceDestination.quotation(proof).locators(in: $0) }
                Text(proof.quote.split(whereSeparator: \.isWhitespace).joined(separator: " "))
                    .font(.system(size: 15, design: .serif)).lineLimit(3).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                    .background(Palette.accent.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
                HStack(spacing: 4) {
                    Button { store.followReadingEvidence(proof) } label: {
                        Label(proofs.remaining.isEmpty ? "回到原文" : (locator?.compact ?? "回到原文"), systemImage: "book")
                            .font(.system(size: 13, weight: .medium)).frame(minHeight: 32)
                    }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
                        .help(locator?.full ?? "回到原文")
                        .accessibilityLabel(locator.map { "原文 · " + $0.full } ?? "回到原文")
                        .accessibilityIdentifier("composition-relation-source")
                    if !proofs.remaining.isEmpty {
                        TimelineEvidenceLinks(destinations: proofs.remaining.map(ReadingEvidenceDestination.quotation),
                            sourceUnit: { id in store.book?.units.first { $0.id == id } }, identifier: "composition-relation-other-source",
                            showsPageLocator: true, open: { store.followReadingEvidence($0) })
                    }
                }
            } else {
                Text("这条关系在当前范围没有可打开的原文出处。").font(.callout).foregroundStyle(.secondary)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .readingGlass(radius: 18, prominent: true)
            .accessibilityElement(children: .contain).accessibilityIdentifier("composition-relation-details")
    }
}
