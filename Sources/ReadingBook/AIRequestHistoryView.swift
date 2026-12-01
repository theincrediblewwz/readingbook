import SwiftUI
import ReadingCore

struct AIRequestHistoryView: View {
    private enum ReviewDestination: Hashable {
        case current(UUID), archived(String)
    }
    private struct ReviewFocus: Hashable {
        let destination: ReviewDestination
        let itemID: String?
    }

    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var state: AIProgressObservableState
    var onClose: (() -> Void)? = nil
    var usesNativeWindowSurface = false
    var naturalHeightChanged: (CGFloat) -> Void = { _ in }
    var resetSize: (() -> Void)? = nil
    var focusedStep: AIProgressPresentationState.ToolStep? = nil
    var revealOriginal: (() -> Void)? = nil
    @State private var historicalRequests: [AIRequestHistoryRecord] = []
    @State private var selectedRequestID: UUID?
    @State private var showingArchive = false
    @State private var focusedReview: ReviewFocus?
    @State private var returnToRequestID: UUID?
    @State private var missingMemoryOrigin: UUID?

    private var currentRequests: [AIProgressPresentationState.Request] {
        state.value.bookID == store.bookID && state.value.libraryRoot == store.libraryRootURL ? state.value.requests : []
    }
    private var selectedRequest: AIProgressPresentationState.Request? {
        currentRequests.first { $0.id == selectedRequestID } ?? focusedStep.flatMap(requestForStep) ?? currentRequests.last
    }
    private var savedRequests: [AIRequestHistoryRecord] {
        let current = Set(currentRequests.map { $0.id.uuidString })
        return historicalRequests.filter { !current.contains($0.id) }
    }
    private var archiveLoadID: String {
        [store.libraryRootURL.path, store.bookID ?? "", state.value.runID?.uuidString ?? "",
         String(store.pendingAIHistoryWrites), String(showingArchive)].joined(separator: "|")
    }
    private func requestForStep(_ step: AIProgressPresentationState.ToolStep) -> AIProgressPresentationState.Request? {
        currentRequests.first { request in
            if let id = step.requestID { return request.id == id }
            return request.number == step.requestNumber
        }
    }
    private var otherOperations: [ToolAudit] {
        let represented = Set(currentRequests.map { $0.id.uuidString }).union(savedRequests.map(\.id))
        return Array((store.book?.audit ?? []).filter { $0.requestID.map { !represented.contains($0) } ?? true }.suffix(200).reversed())
    }
    private func steps(_ request: AIProgressPresentationState.Request) -> [AIProgressPresentationState.ToolStep] {
        state.value.toolSteps.filter { $0.requestID.map { $0 == request.id } ?? ($0.requestNumber == request.number) }
    }
    private func status(_ request: AIProgressPresentationState.Request) -> String {
        if request.interruption != nil { return "未完整返回" }
        if request.finishedAt == nil { return state.value.isRunning ? "进行中" : "未完整返回" }
        if request.response?.finishReason == "length" { return "输出被截断" }
        if steps(request).contains(where: \.requiresReview) { return "已返回 · 待审阅" }
        if steps(request).contains(where: { $0.succeeded == false }) { return "已返回 · 操作未通过" }
        return "已返回"
    }
    private func close() { if let onClose { onClose() } else { dismiss() } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("请求记录与详情", systemImage: "clock.arrow.circlepath").font(.system(size: 17, weight: .semibold))
                    .contextMenu { if let resetSize { Button("按内容调整大小", action: resetSize) } }
                Spacer(minLength: 12)
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                    .help("查看当前请求的实际收发文字和软件回执。以前的记录保留时间、操作与日期复核依据。")
                DockIconButton(title: "关闭请求记录", icon: "xmark", action: close)
            }.padding(.horizontal, 20).frame(height: 56).background(FrostWindowDragRegion())
            Divider().opacity(0.4)
            HStack(spacing: 0) {
                requestList.frame(width: 160)
                Divider().opacity(0.35)
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if !showingArchive, let request = selectedRequest { requestContent(request).id(request.id) }
                            else { archiveContent }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(22).readingPanelHeight("detail")
                    }.accessibilityIdentifier("ai-request-detail-content")
                    .task(id: focusedStep?.id) {
                        guard let step = focusedStep, let request = requestForStep(step) else { return }
                        selectRequest(request.id)
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        reader.scrollTo(step.id, anchor: .top)
                    }
                    .task(id: focusedReview) {
                        guard let focusedReview else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        reader.scrollTo(focusedReview, anchor: .top)
                    }
                }
            }
        }.frame(minWidth: 680, idealWidth: 900, minHeight: 180, idealHeight: 440)
            .readingPanelSizing("request-history", combine: { max($0["list"] ?? 0, $0["detail"] ?? 0) + 57 }, changed: naturalHeightChanged)
            .modifier(AIRequestHistorySurface(nativeWindow: usesNativeWindowSurface))
            .task(id: archiveLoadID) {
                guard let id = store.bookID, store.pendingAIHistoryWrites == 0 else { return }
                let root = store.libraryRootURL
                let records = try? await store.repository.aiRequestHistory(bookID: id)
                guard store.bookID == id, store.libraryRootURL == root, !Task.isCancelled else { return }
                if let records { historicalRequests = records }
            }
            .onChange(of: store.bookID) { _, _ in onClose?() }
            .onChange(of: store.libraryRootURL) { _, _ in onClose?() }
    }

    private var requestList: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(currentRequests.reversed()) { request in
                        Button { selectRequest(request.id) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("请求 \(request.number)").font(.system(size: 14, weight: .semibold))
                                Text(status(request)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(12).contentShape(Rectangle())
                        }.buttonStyle(ReadingQuietButtonStyle())
                            .background(!showingArchive && selectedRequest?.id == request.id ? Palette.accent.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityLabel("查看第 \(request.number) 次请求").help("查看这次发送内容、AI返回和执行结果")
                    }
                }.padding(8).readingPanelHeight("list", extra: 43)
            }
            Divider().opacity(0.3)
            Button { showingArchive = true; focusedReview = nil; returnToRequestID = nil } label: {
                Label("以前的记录", systemImage: "archivebox").font(.system(size: 12)).frame(maxWidth: .infinity, minHeight: 42)
            }.buttonStyle(ReadingQuietButtonStyle()).help("以前请求的时间、计数与已保存操作；不重新请求模型")
        }
    }

    private func selectRequest(_ id: UUID) {
        selectedRequestID = id
        showingArchive = false
        focusedReview = nil
        returnToRequestID = nil
    }

    @ViewBuilder private func requestContent(_ request: AIProgressPresentationState.Request) -> some View {
        if let returnToRequestID, focusedReview?.destination == .current(request.id) {
            Button { selectRequest(returnToRequestID) } label: { Label("返回原请求", systemImage: "chevron.left") }
                .buttonStyle(ReadingQuietButtonStyle())
        }
        HStack(alignment: .firstTextBaseline) {
            Text("请求 \(request.number)").font(.system(size: 20, weight: .semibold)).accessibilityIdentifier("ai-request-heading")
            Text(status(request)).font(.system(size: 12)).foregroundStyle(.secondary)
            if let purpose = request.purpose, purpose != .primary {
                Text(purpose.displayTitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        Text("\(request.output) 个输出字符 · \(max(0, Int((request.finishedAt ?? Date()).timeIntervalSince(request.startedAt)))) 秒")
            .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
        if let report = state.value.timing?.requestReport(request.id, at: ProcessInfo.processInfo.systemUptime) {
            AIRequestTimingView(report: report, purpose: request.purpose)
        }
        if request.id == currentRequests.last?.id, !state.value.failureMessage.isEmpty {
            Text(state.value.failureMessage).font(.system(size: 13)).foregroundStyle(Palette.copper).textSelection(.enabled)
        }
        if request.id == currentRequests.last?.id, let timing = state.value.timing {
            AITaskTimingView(report: timing.report(at: ProcessInfo.processInfo.systemUptime),
                openingSeconds: state.value.backgroundWorkbench?.openingSeconds)
        }
        if !request.calendarReviewItems.isEmpty { calendarReviews(request.calendarReviewItems, destination: .current(request.id)) }
        if !request.reusedDates.isEmpty { reusedDates(request.reusedDates) }
        if let memory = request.readerMemory { readerMemoryDetails(memory) }
        AITraceDisclosure(title: "发送给 AI", subtitle: request.trace.map { "\($0.messages.count) 条文字" } ?? "未保留文字") {
            if let trace = request.trace {
                ForEach(trace.messages) { message in
                    AITraceDisclosure(title: traceRole(message.role), subtitle: String(message.content.text.prefix(45)).replacingOccurrences(of: "\n", with: " ")) {
                        AITraceTextView(content: message.content).equatable()
                    }
                }
                if trace.omittedMessages > 0 { notice("另有 \(trace.omittedMessages) 条未保留在诊断记录中；实际发送没有因此缩短。") }
                if !trace.toolNames.isEmpty {
                    AITraceDisclosure(title: "本次可用工具", subtitle: "\(trace.toolNames.count) 项") {
                        Text(trace.toolNames.map { AIProgressPresentationState.toolTitle($0) + "（" + $0 + "）" }.joined(separator: "\n"))
                            .font(.system(size: 12)).textSelection(.enabled)
                    }
                }
            } else { notice(request.traceExpired ? "为控制内存，较早记录的文字已释放；计数和操作状态保留。" : "这次没有保留发送文字。") }
        }
        Divider().opacity(0.35)
        let responseFocus = ReviewFocus(destination: .current(request.id), itemID: nil)
        AITraceDisclosure(title: "AI 返回", subtitle: responseSummary(request), expandOnAppear: focusedReview == responseFocus) {
            if let response = request.response {
                if response.finishReason == "length" { notice("模型报告输出达到上限。这是未完整结束的返回，不表示整理已经完成。") }
                if let content = response.content { AITraceTextView(content: content).equatable() }
                if let refusal = response.refusal { Text("模型未接受这次请求").font(.system(size: 13, weight: .medium)); AITraceTextView(content: refusal).equatable() }
                if response.content == nil && !response.toolCalls.isEmpty { notice("本次没有正文回答，AI 返回了以下操作请求；是否执行请看下方软件回执。") }
                ForEach(response.toolCalls) { call in
                    AITraceDisclosure(title: AIProgressPresentationState.toolTitle(call.name), subtitle: "AI 提出的操作") {
                        AITraceTextView(content: call.arguments).equatable()
                    }
                }
                if response.omittedToolCalls > 0 { notice("另有 \(response.omittedToolCalls) 项未留存在有界诊断记录中。") }
            } else { notice(request.interruption ?? (request.traceExpired ? "这次返回文字已释放；计数与执行记录仍保留。" : request.finishedAt == nil && state.value.isRunning ? "模型尚未完整返回。" : "这次没有保留完整的返回文字。")) }
        }.id(responseFocus)
        Divider().opacity(0.35)
        Text("软件执行结果").font(.system(size: 14, weight: .semibold))
        let operations = steps(request)
        if operations.isEmpty { notice(request.response?.toolCalls.isEmpty == false ? "尚无执行回执；提出操作不等于已保存。" : "这次没有执行工具操作。") }
        ForEach(operations) { step in
            AITraceDisclosure(title: step.title, subtitle: step.requiresReview ? "待审阅，尚未应用" : step.succeeded == true ? "已返回回执" : step.succeeded == false ? "未通过" : "处理中", expandOnAppear: focusedStep?.id == step.id) {
                if !step.summary.isEmpty { Text(step.summary).font(.system(size: 13)).textSelection(.enabled) }
                if let trace = step.trace {
                    ForEach(trace.fragments) { fragment in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(fragment.title).font(.system(size: 13, weight: .medium))
                            Text(fragment.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                            AITraceTextView(content: AITraceText(fragment.text)).equatable()
                        }
                    }
                    AITraceDisclosure(title: "实际执行的参数", expandOnAppear: focusedStep?.id == step.id) { AITraceTextView(content: trace.arguments).equatable() }
                    AITraceDisclosure(title: "软件返回的完整文字", expandOnAppear: focusedStep?.id == step.id) { AITraceTextView(content: trace.result).equatable() }
                } else if step.traceExpired { notice("这条较早记录的文字已释放。") }
            }.id(step.id)
        }
    }

    private func reusedDates(_ dates: [AICalendarDateReuse]) -> some View {
        AITraceDisclosure(title: "沿用的日期", subtitle: "\(dates.count) 条") {
            ForEach(dates, id: \.self) { item in
                VStack(alignment: .leading, spacing: 3) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.system(size: 13, weight: .medium))
                        Text(item.date + " · " + reuseTitle(item.basis))
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine).accessibilityIdentifier("ai-reused-date-" + item.eventID)
                    if let target = reviewDestination(for: item) {
                        Button { openReview(target.focus) } label: {
                            Label(target.focus.itemID == nil ? "查看独立复核 · 请求 \(target.number)" : "查看这条复核 · 请求 \(target.number)", systemImage: "arrow.up.right")
                                .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.accent)
                        }.buttonStyle(ReadingQuietButtonStyle()).accessibilityIdentifier("ai-date-review-" + item.eventID)
                    }
                }
            }
        }
    }

    private func readerMemoryDetails(_ receipt: ReaderMemoryRequestReceipt) -> some View {
        let supplied = receipt.items.count { $0.exposure != .listed }
        let scope = receipt.scene.map { "全局与" + $0 } ?? "仅全局"
        let subtitle = switch receipt.availability {
        case .available: "\(scope) · 正文 \(supplied) 条"
        case .disabled: "这次已关闭"
        case .unavailable: "读取失败"
        }
        return AITraceDisclosure(title: "本次阅读记忆", subtitle: subtitle) {
            if receipt.availability == .unavailable { notice("无法加载正式记忆。这次发送了原问题。") }
            if receipt.availability == .available, receipt.items.isEmpty { notice("本次请求没有提供正式记忆。") }
            ForEach(receipt.conflictDecisions ?? []) { decision in
                VStack(alignment: .leading, spacing: 3) {
                    notice(decision.global + " / " + decision.scene + " · "
                        + (decision.choice == .pending ? "待选择，本次暂缓" : "本组" + decision.choice.title))
                    if let detail = decision.blockedPreferenceSummary {
                        notice(detail)
                    } else if let id = decision.selectedEntryID, let name = decision.selectedName {
                        let exposure = switch receipt.items.first(where: { $0.id == id })?.exposure {
                        case .included: "正文已发"
                        case .retrieved: "正文已按需取用"
                        case .listed: "本次只列出名称"
                        case nil: "本次未发"
                        }
                        notice("「\(name)」\(exposure)。")
                    }
                }.accessibilityIdentifier("ai-reader-memory-conflict-" + decision.id)
            }
            if let omitted = receipt.omittedConflictDecisions, omitted > 0 { notice("另有 \(omitted) 组选择未保留在这条请求记录里。") }
            ForEach(receipt.items) { item in
                let exposure = switch item.exposure {
                case .included: "常态加入"
                case .retrieved: "按需取用"
                case .listed: "仅列出名称"
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.system(size: 13, weight: .medium))
                    Text(exposure + " · " + (item.scene ?? "全局")).font(.caption).foregroundStyle(.secondary)
                    Button {
                        Task {
                            if await store.openReaderMemoryOrigin(bookID: item.bookID, messageID: item.messageID) { close() }
                            else { missingMemoryOrigin = item.id }
                        }
                    } label: {
                        Label(item.bookTitle, systemImage: "text.bubble").font(.caption).foregroundStyle(Palette.accent)
                    }.buttonStyle(ReadingQuietButtonStyle()).help("查看这条记忆的原对话")
                        .accessibilityLabel("查看「\(item.name)」的原对话，\(item.bookTitle)")
                        .accessibilityIdentifier("ai-reader-memory-origin-" + item.id.uuidString)
                    if missingMemoryOrigin == item.id { notice("原对话暂时不可用。") }
                }.padding(.vertical, 3)
            }
            if receipt.omittedForBudget > 0 { notice("还有 \(receipt.omittedForBudget) 条受本次上下文额度限制。") }
        }
    }

    private func reviewDestination(for reuse: AICalendarDateReuse) -> (focus: ReviewFocus, number: Int)? {
        guard let id = reuse.reviewRequestID else { return nil }
        func itemID(_ rows: [AICalendarReviewItem]) -> String? {
            rows.first { $0.id == reuse.reviewItemID && $0.eventID == reuse.eventID }?.id
        }
        if let request = currentRequests.first(where: { $0.id == id && $0.purpose == .review }) {
            return (.init(destination: .current(id), itemID: itemID(request.calendarReviewItems)), request.number)
        }
        if let request = savedRequests.first(where: { UUID(uuidString: $0.id) == id && $0.purpose == .review }) {
            return (.init(destination: .archived(request.id), itemID: itemID(request.calendarReviewItems ?? [])), request.number)
        }
        return nil
    }

    private func openReview(_ focus: ReviewFocus) {
        let origin = showingArchive ? nil : selectedRequest?.id
        switch focus.destination {
        case .current(let id): selectRequest(id)
        case .archived: showingArchive = true
        }
        focusedReview = focus
        returnToRequestID = origin
    }

    private func calendarReviews(_ items: [AICalendarReviewItem], destination: ReviewDestination) -> some View {
        let focused = focusedReview?.destination == destination ? focusedReview?.itemID : nil
        return VStack(alignment: .leading, spacing: 6) {
            Text("日期复核").font(.system(size: 14, weight: .semibold))
            ForEach(items) { row in
                AIRequestCalendarReviewRow(item: row, opensOnArrival: focused == row.id, revealOriginal: revealOriginal)
                    .id(ReviewFocus(destination: destination, itemID: row.id))
            }
        }
    }

    private func reuseTitle(_ basis: AICalendarDateReuse.Basis) -> String {
        switch basis {
        case .saved: return "沿用已保存日期"
        case .reviewed: return "沿用本轮复核"
        case .approvedBounds: return "沿用已核界限，采纳推测理由"
        }
    }

    private func responseSummary(_ request: AIProgressPresentationState.Request) -> String {
        if request.interruption != nil { return "未完整返回" }
        guard let response = request.response else { return request.finishedAt == nil && state.value.isRunning ? "等待返回" : "未保留文字" }
        if !response.toolCalls.isEmpty { return "\(response.toolCalls.count) 项操作请求" }
        return response.refusal != nil ? "未接受请求" : response.content != nil ? "文字回答" : "无正文"
    }
    private func notice(_ text: String) -> some View { Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func traceRole(_ role: String) -> String {
        switch role { case "system": return "软件要求"; case "user": return "问题与已分享资料"; case "assistant": return "前一轮公开回答或操作"; case "tool": return "软件返回的资料"; default: return "本次文字" }
    }
    private var archiveContent: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            if case .archived(let id) = focusedReview?.destination, let request = savedRequests.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 14) {
                    if let returnToRequestID {
                        Button { selectRequest(returnToRequestID) } label: { Label("返回原请求", systemImage: "chevron.left") }
                            .buttonStyle(ReadingQuietButtonStyle())
                    } else {
                        Button { focusedReview = nil } label: { Label("返回以前的记录", systemImage: "chevron.left") }
                            .buttonStyle(ReadingQuietButtonStyle())
                    }
                    Text("独立日期复核 · 请求 \(request.number)").font(.system(size: 18, weight: .semibold))
                        .accessibilityIdentifier("ai-archived-review-heading")
                    archivedRequestDetails(request)
                }.id(ReviewFocus(destination: .archived(id), itemID: nil))
            } else {
                Text("以前的请求与操作").font(.system(size: 18, weight: .semibold))
                notice("这里可查看以前请求的时间、操作结果与已保存的日期复核依据。")
                if savedRequests.isEmpty && otherOperations.isEmpty { EmptyState(title: "还没有以前的记录", detail: "本次请求可在左边逐条查看。", icon: "clock.arrow.circlepath") }
                ForEach(savedRequests.reversed()) { request in
                    AITraceDisclosure(title: request.title + " · 第 \(request.number) 次请求", subtitle: "\(max(0, Int(request.finishedAt.timeIntervalSince(request.startedAt)))) 秒" + (request.status == "failed" ? " · 未完整返回" : "")) {
                        archivedRequestDetails(request)
                    }
                }
                ForEach(otherOperations) { audit in
                    AITraceDisclosure(title: AIProgressPresentationState.toolTitle(audit.name)) {
                        Text(audit.createdAt, style: .date).font(.system(size: 12)).foregroundStyle(.secondary)
                        ForEach(audit.resultDetails ?? [], id: \.self) { Text($0).font(.system(size: 13)) }
                        Text(audit.summary).font(.system(size: 13)).textSelection(.enabled)
                    }
                }
            }
        }
    }

    @ViewBuilder private func archivedRequestDetails(_ request: AIRequestHistoryRecord) -> some View {
        if case .archived = focusedReview?.destination { Text(request.title).font(.system(size: 13, weight: .medium)) }
        Text(request.startedAt, style: .date).font(.system(size: 12)).foregroundStyle(.secondary)
        Text("输出 \(request.answerCharacters) 字符").font(.system(size: 12))
        if let purpose = request.purpose, purpose != .primary { Text(purpose.displayTitle).font(.system(size: 12)) }
        if let report = request.requestTiming { AIRequestTimingView(report: report, purpose: request.purpose) }
        if let report = request.taskTiming { AITaskTimingView(report: report) }
        if let items = request.calendarReviewItems, !items.isEmpty { calendarReviews(items, destination: .archived(request.id)) }
        if let dates = request.reusedDates, !dates.isEmpty { reusedDates(dates) }
        if let memory = request.readerMemory { readerMemoryDetails(memory) }
        ForEach((store.book?.audit ?? []).filter { $0.requestID == request.id }) { audit in
            Text(AIProgressPresentationState.toolTitle(audit.name)).font(.system(size: 13, weight: .medium))
            ForEach(audit.resultDetails ?? [], id: \.self) { Text($0).font(.system(size: 13)).foregroundStyle(.secondary) }
        }
    }
}

/// A real window already supplies its rounded edge and exterior shadow.
/// Do not draw a second glass rim inside that system frame.
private struct AIRequestHistorySurface: ViewModifier {
    let nativeWindow: Bool
    @Environment(\.readingReduceTransparency) private var reduceTransparency
    @ViewBuilder func body(content: Content) -> some View {
        if nativeWindow {
            content.background(Palette.surface.opacity(reduceTransparency ? 1 : 0.84)).background(.regularMaterial)
        } else {
            content.readingGlass(radius: 22, prominent: true)
        }
    }
}
