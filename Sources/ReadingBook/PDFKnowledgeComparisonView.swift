import ReadingCore
import SwiftUI

struct PDFKnowledgeComparisonView: View {
    let image: NSImage
    let review: PDFQuoteReviewRecord
    let comparison: PDFSavedReviewComparison
    let layerAlreadySaved: Bool
    let width: CGFloat
    let height: CGFloat
    let isChoosing: Bool
    let useLayer: (KnowledgeCitation) -> Void
    let useReview: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if comparison.difference?.changes == true {
                    Label("两处文字有差异", systemImage: "highlighter")
                        .font(.caption.weight(.medium)).foregroundStyle(Palette.copper)
                        .accessibilityIdentifier("knowledge-pdf-differences")
                }
                if width >= 460 {
                    let column = (width - 12) / 2
                    HStack(alignment: .top, spacing: 12) {
                        layerColumn.frame(width: column)
                        reviewColumn(column).frame(width: column)
                    }
                } else {
                    layerColumn
                    reviewColumn(width)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).readingPanelHeight()
        }.readingFittedHeight(minimum: 62, maximum: max(120, height))
            .accessibilityIdentifier("knowledge-pdf-comparison")
    }

    private var layerColumn: some View {
        column("PDF 文字层", symbol: "doc.text") {
            if let text = comparison.textLayer {
                passage(text, marks: comparison.difference?.layer ?? [])
                    .accessibilityIdentifier("knowledge-pdf-text-layer")
                if let citation = comparison.citation {
                    Button(layerAlreadySaved ? "选用文字层" : "加入摘记并选用") { useLayer(citation) }
                        .buttonStyle(.bordered).disabled(isChoosing)
                        .help("在本篇摘记的对照追问中使用这段文字层")
                        .accessibilityIdentifier("knowledge-pdf-use-layer")
                } else {
                    Text("这段文字层暂时无法作为一条原文出处加入。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("这块裁图没有可定位的 PDF 文字层。")
                    .font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("knowledge-pdf-no-layer")
            }
        }
    }

    private func reviewColumn(_ columnWidth: CGFloat) -> some View {
        column("已复核裁图", symbol: "viewfinder") {
            PDFReviewCropImage(image: image, width: columnWidth - 24, heightLimit: min(220, height * 0.48))
            Text("AI 转录 · " + review.model).font(.caption).foregroundStyle(.secondary)
            passage(review.lines.joined(separator: "\n"), marks: comparison.difference?.reviewed ?? [])
                .accessibilityIdentifier("pdf-scan-review-transcript")
            if review.hasUnreadableText {
                Text("有字形看不清").font(.caption).foregroundStyle(Palette.copper)
                    .accessibilityIdentifier("pdf-quote-review-unreadable")
            }
            Button("选用复核转录", action: useReview).buttonStyle(.bordered).disabled(isChoosing)
                .help("在本篇摘记的对照追问中使用这段复核转录")
                .accessibilityIdentifier("knowledge-pdf-use-review")
        }
    }

    private func column<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: symbol).font(.callout.weight(.semibold))
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).background(Palette.ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
    }

    private func passage(_ value: String, marks: IndexSet) -> some View {
        var styled = AttributedString(value)
        for offsets in marks.rangeView {
            let start = styled.characters.index(styled.startIndex, offsetBy: offsets.lowerBound)
            let end = styled.characters.index(start, offsetBy: offsets.count)
            styled[start..<end].foregroundColor = Palette.copper
            styled[start..<end].backgroundColor = Palette.copper.opacity(0.14)
        }
        return Text(styled).font(.system(size: 15)).lineSpacing(3).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}
