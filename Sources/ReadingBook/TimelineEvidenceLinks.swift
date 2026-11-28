import SwiftUI
import ReadingCore

/// Put two distinct source positions within one click when they fit. For
/// longer or ambiguous lists, show the full locators and excerpts together.
struct TimelineEvidenceLinks: View {
    let destinations: [ReadingEvidenceDestination]
    let sourceUnit: (String) -> SourceUnit?
    let identifier: String
    var preferredQuote: Evidence? = nil
    var showsPageLocator = false
    var usesMenu = false
    let open: (ReadingEvidenceDestination) -> Void
    @State private var showsChoices = false
    @State private var excludedChoiceID: String?

    private struct Link: Identifiable {
        let id: String
        let destination: ReadingEvidenceDestination
        let locator: String
        let title: String
        let hasPage: Bool
        let chapter: String?
        let preview: String
        let preferred: Bool
    }

    private var links: [Link] {
        var presented = destinations
        var preferredIndex: Int?
        if let quote = preferredQuote, let index = presented.firstIndex(where: {
            $0.evidence.unitID == quote.unitID &&
            NativeQuoteRangeMatcher.range(of: quote.quote, in: $0.evidence.quote as NSString) != nil
        }) {
            preferredIndex = index
            if case .quotation = presented[index] { presented[index] = .quotation(quote) }
        }
        let counts = Dictionary(grouping: presented, by: { $0.evidence.unitID }).mapValues(\.count)
        let occurrences = Dictionary(grouping: presented, by: \.evidence).mapValues(\.count)
        return presented.enumerated().compactMap { index, destination in
            let proof = destination.evidence, id = proof.unitID
            guard let unit = sourceUnit(id) else { return nil }
            let suffix = counts[id] == 1 ? id : id + "." + String(index + 1)
            let locators = destination.locators(in: unit)
            var excerpt = proof.quote[...]
            if excerpt.count > 180 { excerpt = excerpt.prefix(180) }
            let preview: String
            if (occurrences[proof] ?? 0) > 1, case .anchor(let anchor) = destination {
                preview = [String(anchor.prefix.suffix(32)), "「\(excerpt)」", String(anchor.suffix.prefix(32))].joined()
            } else { preview = String(excerpt) + (excerpt.endIndex == proof.quote.endIndex ? "" : "…") }
            return Link(id: identifier + "." + suffix, destination: destination,
                locator: locators.full, title: locators.compact, hasPage: unit.page != nil,
                chapter: unit.page == nil && !unit.chapter.isEmpty ? unit.chapter : nil,
                preview: preview.split(whereSeparator: \.isWhitespace).joined(separator: " "), preferred: index == preferredIndex)
        }
    }

    var body: some View {
        let links = links
        Group {
            if let first = links.first, links.count == 1 {
                linkButton(first, title: first.hasPage && !showsPageLocator ? "原文" : first.title, icon: "book", id: identifier)
            } else if usesMenu, !links.isEmpty {
                choicesButton(count: links.count)
            } else if links.count == 2, links[0].title != links[1].title {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 3) {
                        ForEach(links) { link in linkButton(link, title: link.title) }
                    }.fixedSize(horizontal: true, vertical: false)
                    choicesButton(count: links.count)
                }
            } else if let primary = links.first(where: \.preferred), links.count > 1 {
                let headline = primary.hasPage && links.contains(where: { $0.id != primary.id && $0.title == primary.title }) ? primary.locator : primary.title
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 3) {
                        linkButton(primary, title: headline)
                        choicesButton(count: links.count - 1, excluding: primary.id)
                    }.fixedSize(horizontal: true, vertical: false)
                    choicesButton(count: links.count)
                }
            } else if !links.isEmpty {
                choicesButton(count: links.count)
            }
        }.popover(isPresented: $showsChoices) {
            sourceChoices(links.filter { $0.id != excludedChoiceID })
        }
    }

    private func linkButton(_ link: Link, title: String, icon: String? = nil, id: String? = nil) -> some View {
        Button { open(link.destination) } label: {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }.font(.system(size: showsPageLocator ? 13 : 12, weight: .medium))
                .foregroundStyle(Palette.accent)
                .fixedSize().padding(.horizontal, 7).frame(minHeight: 33)
                .background(icon == nil ? Palette.accent.opacity(0.09) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(ReadingQuietButtonStyle(radius: 8)).help(link.locator)
            .accessibilityLabel("原文 · " + link.locator)
            .accessibilityIdentifier(id ?? link.id)
    }

    private func choicesButton(count: Int, excluding id: String? = nil) -> some View {
        Button {
            excludedChoiceID = id
            showsChoices = true
        } label: {
            Label((id == nil ? "" : "另 ") + "\(count) 处原文", systemImage: "book")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.accent)
                .fixedSize().padding(.horizontal, 7).frame(minHeight: 33)
        }.buttonStyle(ReadingQuietButtonStyle(radius: 8))
            .accessibilityIdentifier(identifier + ".choices")
    }

    private func sourceChoices(_ links: [Link]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(links) { link in
                    Button {
                        showsChoices = false
                        open(link.destination)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(link.hasPage ? link.locator : link.title)
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accent)
                            if let chapter = link.chapter {
                                Text(chapter).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Text(link.preview).font(.callout).foregroundStyle(Palette.ink).lineLimit(3)
                        }.multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                            .background(Palette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(ReadingQuietButtonStyle(radius: 10))
                        .help(link.locator).accessibilityLabel("原文 · \(link.locator) · \(link.preview)")
                        .accessibilityIdentifier(link.id)
                }
            }.readingPanelHeight()
        }.scrollBounceBehavior(.basedOnSize).readingFittedHeight(minimum: 44, maximum: 300)
            .padding(10).frame(width: 320)
    }
}
