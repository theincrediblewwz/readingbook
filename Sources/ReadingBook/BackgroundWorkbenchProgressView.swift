import SwiftUI
import ReadingCore

struct BackgroundWorkbenchProgressView: View {
    let state: AIProgressPresentationState
    let result: BackgroundWorkbenchResult?
    @EnvironmentObject private var store: AppStore

    private func seconds(_ duration: TimeInterval) -> String {
        duration.formatted(.number.precision(.fractionLength(duration < 1 ? 2 : 1))) + " 秒"
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !state.isRunning)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let timing = state.timing?.report(at: now)
            let progress = state.workbenchMilestones
            VStack(alignment: .leading, spacing: 7) {
                if let result {
                    Text(result.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    if let ready = progress.firstReady {
                        row("首版可打开", time: ready, icon: "checkmark.circle.fill")
                            .accessibilityIdentifier("workbench.progress.ready")
                    }
                }
                if let review = progress.dateReview {
                    let duration = progress.dateReviewSeconds(at: now)
                    let title = review == .started ? "正在复核日期" : review == .verified ? "日期已核对" : "日期待补"
                    row(title, time: duration > 0 ? duration : nil,
                        icon: review == .started ? "clock" : review == .verified ? "checkmark.circle.fill" : "circle.dotted")
                        .accessibilityIdentifier("workbench.progress.calendar")
                }
                if let stages = progress.stagesSaved {
                    row("阶段已保存", time: stages, icon: "checkmark.circle.fill")
                        .accessibilityIdentifier("workbench.progress.stages")
                }
                if store.pendingBackgroundWorkbenchReply != nil, !state.isRunning {
                    Button(action: store.continueBackgroundWorkbenchReply) {
                        Label("续写回答", systemImage: "arrow.clockwise")
                    }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
                        .disabled(!store.canContinueBackgroundWorkbenchReply)
                        .help("沿用本次已保存的工作台和已读原文")
                        .accessibilityIdentifier("workbench.progress.resume-answer")
                }
                if progress.dateReview != .started || !state.isRunning {
                    row(state.phaseTitle, time: timing?.total,
                        icon: state.isRunning ? "clock" : state.status == .completed ? "checkmark.circle.fill" : "pause.circle")
                        .accessibilityIdentifier("workbench.progress.task")
                }
                if let timing {
                    Divider().opacity(0.45)
                    Text("模型与网络 \(seconds(timing.transportSeconds))　 本机处理 \(seconds(timing.localProcessingSeconds))")
                        .accessibilityIdentifier("workbench.progress.timing")
                        .lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.secondary)
                    if let feedback = timing.requestTime[.correction], feedback > 0 {
                        Text("其中反馈与修正 \(seconds(feedback))").foregroundStyle(.secondary)
                    }
                }
                if !state.failureMessage.isEmpty {
                    Text(state.failureMessage).foregroundStyle(Palette.copper).textSelection(.enabled)
                }
            }.font(.system(size: 11)).monospacedDigit()
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityElement(children: .contain)
        }
    }

    private func row(_ title: String, time: TimeInterval?, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(Palette.accent).frame(width: 13).accessibilityHidden(true)
            Text(title).lineLimit(2)
            Spacer(minLength: 3)
            if let time { Text(seconds(time)).foregroundStyle(.secondary) }
        }.accessibilityElement(children: .combine)
    }
}
