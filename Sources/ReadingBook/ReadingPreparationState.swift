import SwiftUI
import ReadingCore

/// Small presentation state: progress never invalidates every AppStore consumer.
@MainActor final class ReadingPreparationState: ObservableObject {
    @Published private(set) var current: ReadingPreparationProgress?

    private struct Entry {
        let owner: String
        let run: UUID
        var progress: ReadingPreparationProgress
        var order: UInt64
    }
    private var entries: [String: Entry] = [:]
    private var order: UInt64 = 0
    private var flushGeneration: UInt64 = 0
    private var flushTask: Task<Void, Never>?

    func apply(_ event: ReadingPreparationEvent, lane: String, owner: String) {
        switch event {
        case .started(let run, let progress):
            order &+= 1
            entries[lane] = Entry(owner: owner, run: run, progress: progress, order: order)
            cancelFlush()
            publishCurrent()
        case .advanced(let run, let progress):
            guard var entry = entries[lane], entry.owner == owner, entry.run == run,
                  entry.progress != progress else { return }
            order &+= 1
            entry.progress = progress; entry.order = order
            entries[lane] = entry
            scheduleFlush()
        case .finished(let run):
            guard let entry = entries[lane], entry.owner == owner, entry.run == run else { return }
            entries.removeValue(forKey: lane)
            // Do not leave a completed phase visible until the next timer tick.
            cancelFlush()
            publishCurrent()
        }
    }

    func reset() {
        cancelFlush()
        entries.removeAll()
        order = 0
        if current != nil { current = nil }
    }

    private func publishCurrent() {
        let next = entries.values.max { $0.order < $1.order }?.progress
        if current != next { current = next }
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        let generation = flushGeneration
        flushTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
            guard !Task.isCancelled, let self, self.flushGeneration == generation else { return }
            self.flushTask = nil
            self.publishCurrent()
        }
    }

    private func cancelFlush() {
        flushGeneration &+= 1
        flushTask?.cancel(); flushTask = nil
    }
}

/// Can be placed at a reading edge or inside the companion without blocking input.
struct ReadingPreparationIndicator: View {
    @ObservedObject var state: ReadingPreparationState

    var body: some View {
        if let progress = state.current {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if progress.fraction == nil { ProgressView().controlSize(.small) }
                    Text(title(for: progress.phase)).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let page = progress.page {
                        Text("第 \(page) 页").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                if let fraction = progress.fraction {
                    ProgressView(value: fraction).progressViewStyle(.linear)
                }
                if let completed = progress.completed {
                    Text(countLabel(completed: completed, total: progress.total))
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(width: 220, alignment: .leading)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
        }
    }

    private func countLabel(completed: Int, total: Int?) -> String {
        if let total { return "\(completed) / \(total)" }
        return "已处理 \(completed)"
    }

    private func title(for phase: ReadingPreparationProgress.Phase) -> String {
        switch phase {
        case .sourceIndex: return "准备原文"
        case .pageText: return "读取页面"
        case .nativeLines: return "定位原文"
        case .matching: return "对齐原句"
        case .geometry: return "准备划线"
        case .companion: return "整理伴读"
        case .outline: return "读取目录"
        }
    }
}

/// Stable reading-edge status. Brief page preparations change a small color,
/// not the size or presence of a text panel while the reader is scrolling.
struct ReadingPreparationStatusDot: View {
    @ObservedObject var state: ReadingPreparationState
    @ObservedObject var activity: PDFReviewActivity
    let showingReview: Bool
    let toggleReview: () -> Void
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var active = false
    @State private var lastProgress: ReadingPreparationProgress?
    @State private var showingPreparation = false
    @State private var hovering = false
    @State private var showingHint = false

    private var detail: String {
        if let review = activity.featured {
            if activity.workingCount > 1 { return "正在复核 \(activity.workingCount) 处选区" }
            return "\(review.phase.title) · \(review.pageLabel)"
        }
        return preparationDetail
    }

    private var preparationDetail: String {
        guard active, let progress = state.current ?? lastProgress else { return "空闲中" }
        let phase: String
        switch progress.phase {
        case .sourceIndex: phase = "正在准备原文"
        case .pageText: phase = "正在读取页面"
        case .nativeLines: phase = "正在定位原文"
        case .matching: phase = "正在对齐原句"
        case .geometry: phase = "正在准备划线"
        case .companion: phase = "正在整理伴读"
        case .outline: phase = "正在读取目录"
        }
        return progress.page.map { "\(phase) · 第 \($0) 页" } ?? phase
    }

    private var isWorking: Bool { activity.workingCount > 0 || (activity.featured == nil && active) }

    private var color: Color {
        if let review = activity.featured {
            switch review.phase {
            case .working, .stopping: return Palette.accent
            case .ready: return Color(red: 0.19, green: 0.56, blue: 0.40)
            case .stopped: return .secondary
            case .failed: return Palette.copper
            }
        }
        return active ? Palette.accent : Color(red: 0.27, green: 0.59, blue: 0.43)
    }

    var body: some View {
        Button {
            showingHint = false
            if activity.featured != nil {
                showingPreparation = false
                toggleReview()
            } else {
                showingPreparation.toggle()
            }
        } label: {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isWorking || reduceMotion)) { context in
                let breath = isWorking && !reduceMotion ? (sin(context.date.timeIntervalSinceReferenceDate * .pi / 1.25) + 1) / 2 : 0.5
                ZStack {
                    if activity.featured != nil {
                        Circle().fill(color.opacity(isWorking ? 0.10 + breath * 0.16 : 0.12)).frame(width: 14, height: 14)
                    }
                    Circle().fill(color).frame(width: 6, height: 6)
                        .opacity(isWorking ? 0.67 + breath * 0.33 : 0.85)
                        .scaleEffect(isWorking && !reduceMotion ? 0.90 + breath * 0.34 : 1)
                }.frame(width: 24, height: 24).contentShape(Rectangle())
            }
        }
        .buttonStyle(ReadingQuietButtonStyle())
        .accessibilityLabel(activity.featured == nil ? "页面读取状态" : "读图复核状态")
        .accessibilityValue(Text(detail))
        .accessibilityIdentifier("reader-review-indicator")
        .onHover { hovering = $0 }
        .overlay(alignment: .bottomLeading) {
            if showingHint && !showingPreparation && !showingReview {
                Label(detail, systemImage: activity.featured == nil ? "circle.fill" : "viewfinder")
                    .font(.system(size: 12, weight: .medium)).fixedSize()
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .readingGlass(radius: 13, prominent: true)
                    .offset(x: -4, y: -28).allowsHitTesting(false)
                    .accessibilityIdentifier("reader-review-hover")
                    .transition(.opacity)
            }
        }
        .task(id: hovering && !showingPreparation && !showingReview) {
            guard hovering, !showingPreparation, !showingReview else { showingHint = false; return }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { showingHint = true }
        }
        .popover(isPresented: $showingPreparation, arrowEdge: .top) {
            Text(preparationDetail).font(.system(size: 12)).padding(12)
                .frame(minWidth: 100, maxWidth: 240, alignment: .leading)
        }
        .animation(.easeInOut(duration: reduceMotion ? 0.25 : 0.7), value: active)
        .onChange(of: state.current) { _, progress in if let progress { lastProgress = progress } }
        .task(id: state.current != nil) {
            if let progress = state.current {
                lastProgress = progress; active = true
            } else {
                // Coalesce the short gaps between preparation lanes, so one
                // scroll does not repeatedly toggle green/blue at full speed.
                do { try await Task.sleep(nanoseconds: 450_000_000) } catch { return }
                guard !Task.isCancelled, state.current == nil else { return }
                active = false; lastProgress = nil
            }
        }
    }
}

struct WorkspaceReadingStatus: View {
    @ObservedObject var activity: PDFReviewActivity
    let preparation: ReadingPreparationState
    let viewport: CGSize
    let obstacles: [CGRect]
    let isReading: Bool
    let percentage: Int?
    var quoteReviewTitle: String? = nil
    var openQuoteReview: (() -> Void)? = nil
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var showingReview = false

    var body: some View {
        let area = CGRect(x: 16, y: 88, width: max(0, viewport.width - 32), height: max(0, viewport.height - 104))
        let reviewWidth: CGFloat = quoteReviewTitle == nil ? 0 : 106
        let size = CGSize(width: (percentage == nil ? 24 : 78) + reviewWidth, height: reviewWidth > 0 ? 32 : 24)
        if isReading || activity.featured != nil, let frame = FloatingChromeGeometry.place(size: size,
            preferredOrigin: CGPoint(x: 20, y: viewport.height - 42), within: area, avoiding: obstacles) {
            HStack(spacing: 0) {
                if let percentage {
                    Text("\(percentage)%").font(.system(size: 12, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary).opacity(0.6).frame(width: 50, height: 24).allowsHitTesting(false)
                        .accessibilityLabel("阅读位置 \(percentage)%")
                }
                ReadingPreparationStatusDot(state: preparation, activity: activity, showingReview: showingReview) {
                    setReviewVisible(!showingReview)
                }
                if let title = quoteReviewTitle, let openQuoteReview {
                    Button {
                        setReviewVisible(false)
                        openQuoteReview()
                    } label: {
                        Label(title, systemImage: "viewfinder").font(.system(size: 13, weight: .medium))
                            .frame(minWidth: 96, minHeight: 32)
                    }.buttonStyle(ReadingQuietButtonStyle(radius: 16))
                        .readingGlass(radius: 16).padding(.leading, 8)
                        .help("对照这句引文在扫描 PDF 中的图像")
                        .accessibilityIdentifier("focused-pdf-quote-review")
                }
            }.frame(width: size.width, height: size.height)
                .workspaceChromeBounds("reading-position").position(x: frame.midX, y: frame.midY)
                .overlay(alignment: .bottomLeading) {
                    if showingReview, activity.featured != nil {
                        // Keep the entire popover inside a window that is narrower
                        // than its screen, even when the status light hugs an edge.
                        let widest = min(880, viewport.width - 32)
                        let left = min(max(16, frame.minX), viewport.width - widest - 16)
                        PDFReviewPopover(activity: activity, availableWidth: viewport.width,
                                         spaceAboveStatus: frame.minY, close: { setReviewVisible(false) })
                            .fixedSize(horizontal: true, vertical: true)
                            .readingGlass(radius: 22, prominent: true)
                            .padding(.leading, left)
                            .padding(.bottom, viewport.height - frame.minY + 8)
                            .transition(.opacity.combined(with: .offset(y: 7)))
                    }
                }
                .onChange(of: activity.jobs.isEmpty) { _, empty in if empty { setReviewVisible(false) } }
        }
    }

    private func setReviewVisible(_ visible: Bool) {
        withAnimation(ReadingPanelMotion.sizing(reduce: reduceMotion)) { showingReview = visible }
    }
}
