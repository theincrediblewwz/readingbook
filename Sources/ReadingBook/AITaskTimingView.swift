import SwiftUI
import ReadingCore

extension AITaskRequestPurpose {
    var displayTitle: String {
        switch self {
        case .primary: return "本题"
        case .review: return "独立复核"
        case .correction: return "反馈与修正"
        case .contextSummary: return "整理上下文"
        }
    }
}

private extension AITaskTimingStage {
    var displayTitle: String {
        switch self {
        case .preparation: return "准备阅读资料与请求"
        case .queue: return "软件排队"
        case .waiting: return "等待首段输出"
        case .streamedReasoning: return "流式思考"
        case .receivingAnswer: return "接收正文"
        case .receivingOperations: return "接收操作请求"
        case .checking: return "本地校验与调度"
        case .tools: return "执行本地工具"
        case .saving: return "保存"
        case .presentation: return "更新界面"
        case .awaitingReader: return "等待读者审阅"
        }
    }
}

struct AIRequestTimingView: View {
    let report: AIRequestTimingReport
    var purpose: AITaskRequestPurpose?

    private func seconds(_ time: TimeInterval) -> String {
        time.formatted(.number.precision(.fractionLength(time < 1 ? 2 : 1))) + " 秒"
    }

    var body: some View {
        let labels = [
            ("ai-request-first-output", "首段等待", report.firstOutputSeconds.map(seconds) ?? "尚未收到"),
            ("ai-request-reasoning", "流式思考", report.reasoningSeconds.map(seconds) ?? "未观测到"),
            ("ai-request-transport", purpose == .correction ? "修正往返" : "模型往返", seconds(report.transportSeconds))
        ]
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
            ForEach(labels, id: \.0) { id, title, value in
                GridRow {
                    Text(title).foregroundStyle(.secondary)
                    Text(value).gridColumnAlignment(.trailing).monospacedDigit().accessibilityIdentifier(id)
                }
            }
        }.font(.system(size: 12))
            .help("首段包括思考、正文或工具片段。流式思考按收到的阶段计时。往返已包含这两段。")
    }
}

struct AITaskTimingView: View {
    let report: AITaskTimingReport
    var openingSeconds: TimeInterval?

    private func seconds(_ value: TimeInterval) -> String {
        value.formatted(.number.precision(.fractionLength(value < 1 ? 2 : 1))) + " 秒"
    }
    var body: some View {
        AITraceDisclosure(title: "任务耗时", subtitle: seconds(report.total)) {
            if let ready = report.firstWorkbenchReadySeconds {
                Text("首版可打开 · 任务开始后 \(seconds(ready))")
                    .accessibilityIdentifier("ai-timing-workbench-ready")
                Text("首版保存后的处理 · \(seconds(max(0, report.total - ready)))")
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                ForEach(AITaskTimingStage.allCases, id: \.self) { stage in
                    if let duration = report.stages[stage], duration > 0.005 {
                        GridRow {
                            Text(stage.displayTitle)
                            Text(seconds(duration)).gridColumnAlignment(.trailing)
                            Text((report.percent(duration) / 100).formatted(.percent.precision(.fractionLength(1))))
                                .foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        }
                    }
                }
            }.monospacedDigit()
            Text("思考按可观测的流式片段计时。服务排队、网络和首段输出前的耗时合计在等待里。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let followups = AITaskRequestPurpose.allCases.filter { $0 != .primary && report.requestTime[$0, default: 0] > 0 }
            if !followups.isEmpty {
                ForEach(followups, id: \.self) { purpose in
                    Text("其中\(purpose.displayTitle)往返 \(seconds(report.requestTime[purpose, default: 0]))").monospacedDigit()
                }
            }
            if let duration = report.citationCheckSeconds {
                Text("其中本地引用核验 \(seconds(duration))")
                    .accessibilityIdentifier("ai-timing-citation-check")
            }
            if let openingSeconds {
                Text("读者点开后的界面准备另计 \(seconds(openingSeconds))").monospacedDigit()
            }
        }.font(.system(size: 12))
    }
}
