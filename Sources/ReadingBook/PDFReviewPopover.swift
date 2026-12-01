import ReadingCore
import SwiftUI

struct PDFReviewResultContent: View {
    let image: NSImage?
    let record: PDFQuoteReviewRecord
    let originalText: String?
    let availableWidth: CGFloat
    let heightLimit: CGFloat

    static func width(for record: PDFQuoteReviewRecord?, available: CGFloat) -> CGFloat {
        let wide = record.map { $0.lines.count > 6 || $0.lines.joined().count > 340 } ?? false
        return min(max(280, available - 64), wide ? 880 : 635)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if availableWidth >= 490, let image {
                    let imageWidth = floor(availableWidth * 0.46)
                    HStack(alignment: .top, spacing: 15) {
                        PDFReviewCropImage(image: image, width: imageWidth, heightLimit: min(300, heightLimit))
                        Rectangle().fill(Palette.line).frame(width: 1).frame(minHeight: 40)
                        result.frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    if let image { PDFReviewCropImage(image: image, width: availableWidth, heightLimit: min(190, heightLimit)) }
                    result
                }
                if let originalText, !originalText.isEmpty {
                    DisclosureGroup("PDF 文字层") {
                        Text(originalText).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .readingPanelHeight()
        }.readingFittedHeight(minimum: 48, maximum: max(68, heightLimit))
    }

    private var result: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("AI 转录 · " + record.model).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(record.lines.joined(separator: "\n")).font(.body).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pdf-scan-review-transcript")
            if record.hasUnreadableText {
                Text("有字形看不清").font(.caption).foregroundStyle(Palette.copper)
                    .accessibilityIdentifier("pdf-quote-review-unreadable")
            }
        }
    }
}

struct PDFReviewCropImage: View {
    let image: NSImage
    let width: CGFloat
    let heightLimit: CGFloat

    var body: some View {
        let scale = min(width / max(1, image.size.width), heightLimit / max(1, image.size.height))
        Image(nsImage: image).resizable().interpolation(.high)
            .frame(width: image.size.width * scale, height: image.size.height * scale)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.line.opacity(0.6)).allowsHitTesting(false) }
            .accessibilityLabel("扫描原文裁图")
            .accessibilityIdentifier("pdf-scan-review-crop")
            .frame(width: width, alignment: .leading)
    }
}

struct PDFReviewPopover: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.readingReduceMotion) private var reduceMotion
    @ObservedObject var activity: PDFReviewActivity
    let availableWidth: CGFloat
    let spaceAboveStatus: CGFloat
    let close: () -> Void
    @State private var selectedID: UUID?
    @State private var failure: String?

    private var selected: PDFReviewWork? {
        activity.jobs.first { $0.id == selectedID } ?? activity.featured
    }

    var body: some View {
        if let work = selected {
            panel(work)
                .task { selectedID = selectedID ?? work.id }
                .onChange(of: work.id) { _, _ in failure = nil }
        }
    }

    private func panel(_ work: PDFReviewWork) -> some View {
        let record = work.phase.result?.record
        let width = PDFReviewResultContent.width(for: record, available: availableWidth)
        let contentWidth = width - 36
        let height = min(500, max(68, spaceAboveStatus - 145))
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Label("读图复核", systemImage: "viewfinder").font(.headline)
                Text(work.pageLabel).font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if activity.jobs.count > 1 {
                    Menu {
                        ForEach(activity.jobs) { job in
                            Button(job.bookTitle + " · " + job.pageLabel + " · " + job.phase.title) { selectedID = job.id }
                        }
                    } label: {
                        Label("最近复核", systemImage: "list.bullet").font(.callout)
                    }.menuStyle(.borderlessButton).fixedSize()
                      .accessibilityIdentifier("pdf-review-recent")
                }
                Button(action: close) { Image(systemName: "xmark").frame(width: 30, height: 30) }
                    .buttonStyle(ReadingQuietButtonStyle()).accessibilityLabel("收起读图复核")
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("pdf-review-hide")
            }
            if work.bookID != store.bookID {
                Text(work.bookTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let record {
                PDFReviewResultContent(image: NSImage(data: work.crop.png), record: record, originalText: work.source.originalText,
                                       availableWidth: contentWidth, heightLimit: height)
            } else if let image = NSImage(data: work.crop.png) {
                PDFReviewCropImage(image: image, width: contentWidth, heightLimit: min(180, height))
            }
            if let failure {
                Text(failure).font(.callout).foregroundStyle(Palette.copper)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            } else if case .failed(let message) = work.phase {
                Text(message).font(.callout).foregroundStyle(Palette.copper).lineLimit(4).textSelection(.enabled)
            }
            Divider().opacity(0.65)
            actions(work)
        }
        .padding(18).frame(width: width)
        .animation(ReadingPanelMotion.sizing(reduce: reduceMotion), value: width)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pdf-review-details")
    }

    private func actions(_ work: PDFReviewWork) -> some View {
        HStack(spacing: 10) {
            if let result = work.phase.result {
                Button {
                    close()
                    Task { await store.openPDFReviewOriginal(result, work: work) }
                } label: { Label("打开原页", systemImage: "arrow.up.right") }
                .buttonStyle(ReadingQuietButtonStyle()).accessibilityIdentifier("pdf-scan-review-original")
                Spacer()
                PDFReviewSaveMenu(review: result, bookID: work.bookID, owner: WorkspacePickerOwner(store: store), close: close)
                    .id(work.id)
            } else if work.phase.isActive {
                ProgressView().controlSize(.small)
                Text(work.phase.title).font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("pdf-review-running")
                if case .working = work.phase {
                    Button("取消") { activity.cancel(work.id) }
                        .accessibilityIdentifier("pdf-review-cancel")
                }
                Spacer()
            } else {
                Text(work.phase.title).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("移除") { activity.remove(work.id); if activity.jobs.isEmpty { close() } }
                Button("重试") {
                    do { try store.startPDFReview(work.source, crop: work.crop, bookID: work.bookID) }
                    catch { failure = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
            }
        }
    }
}
