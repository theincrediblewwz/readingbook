import SwiftUI
import ReadingCore

struct SmartReadingProgressPanel: View {
    @ObservedObject var activityState: AIProgressObservableState
    @ObservedObject var companionState: AIProgressObservableState
    @ObservedObject var queryState: AIProgressObservableState
    @ObservedObject var summaryState: AIProgressObservableState
    var maximumExpandedHeight: CGFloat = 360
    var compactInteraction: FloatingLauncherInteraction?
    var resetCompactPosition: (() -> Void)?
    @EnvironmentObject private var store: AppStore
    @Environment(\.readingReduceMotion) private var reduceMotion
    @Environment(\.workspaceWindowDock) private var dock
    @State private var expanded = false
    @State private var minimized = false
    @State private var naturalDetailHeight: CGFloat?
    private var session: SmartReadingSession? { store.book?.smartReading }
    private var progress: SmartReadingProgress? { store.smartReadingProgress }
    private var awaiting: Bool { store.book?.bookSchemes?.pending != nil }
    private func owns(_ value: AIProgressPresentationState) -> Bool {
        value.bookID == store.bookID && value.libraryRoot == store.libraryRootURL
    }
    private var hasCompanion: Bool { owns(companionState.value) && companionState.value.isRunning }
    private var hasQuery: Bool { owns(queryState.value) && (queryState.value.isRunning || queryState.value.isBackgroundOrganization || queryState.value.hasPendingLayoutSave) }
    private var hasBackgroundOrganization: Bool { hasQuery && queryState.value.isBackgroundOrganization }
    private var layoutNeedsAttention: Bool { hasQuery && queryState.value.hasPendingLayoutSave && !queryState.value.isRunning }
    private var queryTitle: String { hasBackgroundOrganization ? "后台整理" : "对话" }
    private var canOpenBackgroundResult: Bool { hasBackgroundOrganization && store.savedBackgroundWorkbench != nil }
    private var openBackgroundResult: (() -> Void)? {
        guard canOpenBackgroundResult else { return nil }
        return openSavedWorkbench
    }
    private var hasSummary: Bool { owns(summaryState.value) && summaryState.value.isRunning }
    private var hasActivity: Bool { owns(activityState.value) && activityState.value.isRunning }
    private var readingRunning: Bool { store.isSmartReadingRunning && owns(activityState.value) }
    private var hasReading: Bool { hasActivity || readingRunning || awaiting || (!hasCompanion && !hasQuery && !hasSummary) }
    private var headerCount: Int { (hasCompanion ? 1 : 0) + (hasQuery ? 1 : 0) + (hasSummary ? 1 : 0) + (hasReading ? 1 : 0) }
    private var detailHeight: CGFloat {
        PanelContentSizing.height(natural: naturalDetailHeight, fallback: 180, minimum: 44,
            maximum: max(0, maximumExpandedHeight - CGFloat(headerCount) * 52 - 1))
    }
    private var currentReceipts: [ParagraphReceipt] {
        guard let book = store.book, let id = progress?.currentUnitID,
              let unit = book.units.first(where: { $0.id == id }) else { return [] }
        return (try? ReadingLedger.receipts(for: unit, in: book)) ?? []
    }
    private var readingTitle: String {
        if hasActivity { return activityState.value.title }
        if readingRunning { return session?.status == .planning ? "正在制定阅读方案" : "正在分析" }
        if awaiting { return "阅读方案待确认" }
        if session?.status == .completed { return "本轮已结束" }
        return session == nil ? "智能阅读" : "智能阅读已暂停"
    }
    private var title: String {
        if headerCount > 1 { return "AI任务进度" }
        if hasCompanion { return "伴读生成" }
        if hasQuery { return hasBackgroundOrganization ? queryTitle : "阅读对话" }
        if hasSummary { return "对话摘要" }
        return readingTitle
    }
    private var compactTitle: String {
        if readingRunning { return session?.status == .planning ? "制定方案" : "分析中" }
        if awaiting { return "待确认" }
        return session?.status == .completed ? "已结束" : session == nil ? "智能阅读" : "已暂停"
    }
    private var statusIcon: String {
        if layoutNeedsAttention { return "clock.badge.exclamationmark" }
        if canOpenBackgroundResult { return "checkmark.circle.fill" }
        return (hasCompanion || hasQuery || hasSummary || readingRunning || hasActivity) ? "sparkles" : session?.status == .completed ? "checkmark.circle" : "book.pages"
    }
    private var countText: String? {
        guard let progress, session?.isPlanConfirmed == true else { return nil }
        if let continuation = store.readingContinuationProgress {
            return "已存 \(continuation.available)/\(continuation.total)"
        }
        return "已存 \(progress.completed)/\(progress.total)"
    }
    private var progressAccessibilityValue: String {
        var values: [String] = []
        if hasCompanion { values.append("伴读：" + companionState.value.phaseTitle) }
        if hasQuery { values.append(queryTitle + "：" + queryState.value.phaseTitle) }
        if hasSummary { values.append("摘要：" + summaryState.value.phaseTitle) }
        if hasReading { values.append(hasActivity ? readingTitle + "：" + activityState.value.phaseTitle : readingTitle) }
        if let countText, hasReading { values.append("本次范围 " + countText + " 个内容单元，包含沿用") }
        return values.joined(separator: "，")
    }
    var body: some View {
        Group {
            if minimized { minimizedControl }
            else {
                VStack(spacing: 0) {
                    if hasCompanion { laneHeader("伴读", state: companionState.value, icon: "sparkles") }
                    if hasQuery {
                        laneHeader(queryTitle, state: queryState.value, icon: hasBackgroundOrganization ? "square.grid.2x2" : "bubble.left.and.bubble.right",
                            openResult: openBackgroundResult)
                    }
                    if hasSummary { laneHeader("摘要", state: summaryState.value, icon: "brain.head.profile") }
                    if hasReading { readingHeader }
                    if expanded, detailHeight > 0 {
                        Divider().opacity(0.3)
                        progressDetails
                    }
                }.frame(width: expanded ? 306 : 260).readingGlass(radius: expanded ? 23 : 26)
            }
        }
        .onChange(of: store.bookID) { _, _ in expanded = false; minimized = false }
        .onChange(of: store.libraryRootURL) { _, _ in expanded = false; minimized = false }
        .animation(ReadingMotion.animation(reduce: reduceMotion), value: expanded)
        .animation(ReadingMotion.animation(reduce: reduceMotion), value: minimized)
    }
    private var progressDetails: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if hasCompanion {
                        detailLabel("伴读生成", icon: "sparkles")
                        AIProgressStatusView(state: companionState, showsDetailsButton: false)
                    }
                    if hasQuery {
                        if hasCompanion { Divider().opacity(0.3) }
                        if hasBackgroundOrganization { BackgroundWorkbenchProgressView(state: queryState.value, result: store.savedBackgroundWorkbench) }
                        else { detailLabel("阅读对话", icon: "bubble.left.and.bubble.right") }
                        AIProgressStatusView(state: queryState, showsDetailsButton: false, showsPhaseHeader: !hasBackgroundOrganization,
                            onLayoutCardLocated: { expanded = false })
                        if let answerID = queryState.value.layoutContinuationAnswerID, !queryState.value.isRunning {
                            PendingWorkbenchLayoutControl(answerID: answerID, showsConflicts: false)
                                .accessibilityIdentifier("workbench.progress.continue-layout")
                        }
                    }
                    if hasReading {
                        if hasCompanion || hasQuery || hasSummary { Divider().opacity(0.3) }
                        readingDetails
                    }
                    if hasSummary {
                        if hasCompanion || hasQuery { Divider().opacity(0.3) }
                        detailLabel("对话摘要", icon: "brain.head.profile")
                        AIProgressStatusView(state: summaryState, showsDetailsButton: false)
                    }
                }.padding(17).readingPanelHeight("body")
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().opacity(0.3)
            Button { store.showAIRequestHistory(hasQuery ? queryState : hasCompanion ? companionState : hasSummary ? summaryState : activityState) } label: {
                HStack {
                    Label("请求记录与详情", systemImage: "clock.arrow.circlepath")
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium))
                }.font(.system(size: 13)).frame(maxWidth: .infinity, minHeight: 42).padding(.horizontal, 16).contentShape(Rectangle())
            }.buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent).readingPanelHeight("footer", extra: 1)
                .help("在独立浮窗查看实际发送内容、AI返回与软件执行结果")
        }.frame(height: detailHeight)
            .readingPanelSizing("progress.details") { value in
                withAnimation(ReadingPanelMotion.sizing(reduce: reduceMotion)) { naturalDetailHeight = value }
            }
    }
    private func detailLabel(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent)
    }
    @ViewBuilder private var readingDetails: some View {
        if owns(activityState.value), activityState.value.hasActivity { AIProgressStatusView(state: activityState, showsDetailsButton: false) }
        if let progress, session?.isPlanConfirmed == true {
            VStack(alignment: .leading, spacing: 12) {
                if let continuation = store.readingContinuationProgress {
                    ReadingContinuationSavedProgressView(available: continuation.available, total: continuation.total,
                        inherited: continuation.inherited, newlySaved: continuation.newlySaved, blocked: continuation.blocked,
                        scopeSummary: continuation.scopeSummary, wholeBookSummary: continuation.wholeBookSummary,
                        hasBaselineDetails: continuation.hasBaselineDetails, compact: true)
                } else {
                    if let scope = session?.scopeTitle { Text(scope).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    statusRow("本次范围已保存 · \(progress.completed)/\(progress.total) 个内容单元", completed: progress.completed == progress.total)
                }
                statusRow("预读并确定阅读方案", completed: store.book?.plan != nil && !awaiting)
                if !progress.isStandardAnalysis { statusRow("逐段回执 · \(progress.receiptCount)/\(progress.receiptTotal)", completed: progress.receiptTotal > 0 && progress.receiptCount == progress.receiptTotal) }
                if progress.excludedCount > 0 || progress.blankCount > 0 {
                    Text("\(progress.excludedCount) 个片段暂缓未读，\(progress.blankCount) 个片段由你确认空白。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if !progress.currentStepTitle.isEmpty { Text(progress.currentStepTitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2) }
                ForEach(Array(currentReceipts.suffix(4))) { receipt in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.accent)
                        Text(receipt.summary).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                ForEach(progress.steps) { step in statusRow(step.title, completed: step.isCompleted) }
                if let message = session?.lastMessage { Text(message).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled) }
                HStack(spacing: 10) {
                    Button { store.requestedWorkspaceRoute = awaiting ? "book.scheme" : "workflow" } label: { Text(awaiting ? "确认方案" : "阅读方案") }
                        .buttonStyle(ReadingToolbarButtonStyle()).help("打开阅读方案和已保存的分析进度，不重新请求模型。")
                    Spacer(minLength: 0)
                    if store.canStartReading && !awaiting {
                        Button { store.requestedWorkspaceRoute = "workflow"; expanded = false } label: { Label("继续 / 调整", systemImage: "play.fill") }
                            .buttonStyle(ReadingToolbarButtonStyle(selected: true)).help("选择范围，查看沿用与缺项安排后继续；已有分析保留。")
                    }
                    resultMenu
                }
            }
        } else if session != nil || !owns(activityState.value) || !activityState.value.hasActivity {
            VStack(alignment: .leading, spacing: 12) {
                Text(session?.lastMessage ?? (awaiting ? "预读不计入正文覆盖。确认方案后，才开始所选范围的逐段分析。" : "上次预读尚未确认，可重新制定方案，原文与已有分析仍保留。"))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(4)
                Button { store.requestedWorkspaceRoute = awaiting ? "book.scheme" : "workflow" } label: { Label(awaiting ? "查看并确认方案" : "重新设置范围", systemImage: "slider.horizontal.3") }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("查看或调整阅读范围和方案；打开此页不会立即调用模型。")
            }
        }
    }
    private func expandProgress() {
        dock?.activate()
        minimized = false
        expanded = true
    }
    private func toggleProgress() {
        if expanded { expanded = false }
        else { expandProgress() }
    }
    private func openSavedWorkbench() {
        guard store.openBackgroundWorkbench() else { return }
        expanded = false
        if !hasCompanion, !hasSummary, !hasActivity, !readingRunning, !awaiting { minimized = true }
    }
    private var compactOpensWorkbench: Bool { canOpenBackgroundResult && !layoutNeedsAttention && store.route == "reader" }
    private func activateMinimizedControl() {
        if compactOpensWorkbench { openSavedWorkbench() }
        else { expandProgress() }
    }
    private var minimizedControl: some View {
        Button(action: activateMinimizedControl) {
            Image(systemName: statusIcon).font(.system(size: 20, weight: .medium)).foregroundStyle(Palette.accent)
                .frame(width: 52, height: 52).contentShape(Circle())
        }.buttonStyle(ReadingQuietButtonStyle()).readingGlass(radius: 26, interactive: true)
            .overlay { minimizedPointerInput }
            .help(compactOpensWorkbench ? "打开已保存的工作台，右键查看过程" : "\(title)；点击展开进度，拖动调整位置")
            .accessibilityLabel(compactOpensWorkbench ? "打开后台整理成果" : "展开" + title + "进度")
            .accessibilityValue(Text(progressAccessibilityValue))
            .contextMenu { minimizedActions }
    }
    @ViewBuilder private var minimizedPointerInput: some View {
        if let compactInteraction { FloatingLauncherPointerInput(interaction: compactInteraction, activate: activateMinimizedControl, docksWindow: true) }
    }
    @ViewBuilder private var minimizedActions: some View {
        if hasCompanion { Button("停止伴读，保留已保存内容") { store.cancelAIActivity(companionState.value.runID) } }
        if hasQuery, queryState.value.isRunning { Button("停止本次" + queryTitle) { store.cancelAIActivity(queryState.value.runID) } }
        if canOpenBackgroundResult {
            Button("打开工作台", action: openSavedWorkbench)
            Button("查看整理过程", action: expandProgress)
            if store.canContinueBackgroundWorkbenchReply {
                Button("续写回答", action: store.continueBackgroundWorkbenchReply)
            }
        }
        if hasSummary { Button("停止整理摘要，其他任务继续") { store.cancelAIActivity(summaryState.value.runID) } }
        if readingRunning { Button("暂停智能阅读，其他任务继续", action: cancelReadingActivity) }
        else if hasActivity { Button("停止本次" + readingTitle, action: cancelReadingActivity) }
        if let resetCompactPosition { Button("还原浮钮位置", action: resetCompactPosition) }
    }
    private func laneHeader(_ title: String, state: AIProgressPresentationState, icon: String, openResult: (() -> Void)? = nil) -> some View {
        let activate = openResult ?? toggleProgress
        let resultIcon = state.hasPendingLayoutSave && !state.isRunning ? "clock.badge.exclamationmark" : "checkmark.circle.fill"
        return HStack(spacing: 0) {
            Button(action: activate) {
                HStack(spacing: 7) {
                    Image(systemName: openResult == nil ? icon : resultIcon)
                        .foregroundStyle(Palette.accent)
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(openResult == nil ? title + " · " + state.phaseTitle : "打开工作台")
                            .font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85)
                        if openResult != nil, let subtitle = backgroundProgressSubtitle(state) {
                            Text(subtitle)
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }.padding(.leading, 15).padding(.trailing, 5).frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
            }.buttonStyle(ReadingQuietButtonStyle()).help(openResult == nil ? "查看\(title)的操作与请求详情" :
                state.isRunning ? "打开工作台，整理继续在后台运行" : "打开已保存的工作台")
                .accessibilityLabel(openResult == nil ? title + "进度" : "打开后台整理成果")
                .accessibilityValue(Text(openResult != nil
                    ? [state.backgroundWorkbench?.title, backgroundProgressSubtitle(state)].compactMap { $0 }.joined(separator: "，")
                    : state.phaseTitle))
                .overlay { if let compactInteraction { FloatingLauncherPointerInput(interaction: compactInteraction, activate: activate, docksWindow: true) } }
            if state.isRunning {
                Button { store.cancelAIActivity(state.runID) } label: { Image(systemName: "pause") }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("只停止本次\(title)，其他AI任务继续").accessibilityLabel("停止本次" + title)
            }
            if openResult != nil {
                Button(action: toggleProgress) { Image(systemName: expanded ? "chevron.down" : "clock.arrow.circlepath") }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("查看整理过程").accessibilityLabel("查看后台整理过程")
            }
            WorkspaceWindowMinimizeButton(title: "AI任务进度") { expanded = false; minimized = true }
        }.padding(.trailing, 4).frame(height: 52)
            .animation(ReadingMotion.animation(reduce: reduceMotion), value: openResult != nil)
    }
    private func backgroundProgressSubtitle(_ state: AIProgressPresentationState) -> String? {
        if state.hasPendingLayoutSave && !state.isRunning { return "还有调整待保存" }
        if state.workbenchMilestones.dateReview == .started { return "正在复核日期" }
        if store.pendingBackgroundWorkbenchReply != nil {
            if !state.isRunning { return "已保存 · 回答可续" }
            if state.title == "续写回答" { return "正在续写回答" }
            if state.phase == .waitingForResponse { return "已保存 · 等待模型" }
        }
        return state.isRunning ? "后台整理中" : nil
    }
    private func cancelReadingActivity() {
        guard owns(activityState.value) else { return }
        if readingRunning { store.pauseReading() }
        else { store.cancelAIActivity(activityState.value.runID) }
    }
    private var readingHeader: some View {
        HStack(spacing: 0) {
            Button(action: toggleProgress) {
                HStack(spacing: 7) {
                    Image(systemName: statusIcon).font(.system(size: 18)).foregroundStyle(Palette.accent)
                    Text(expanded ? readingTitle : hasActivity ? activityState.value.phaseTitle : compactTitle)
                        .font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    if let countText { Text(countText).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85).layoutPriority(1) }
                }.padding(.leading, 15).padding(.trailing, 5).frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
            }.buttonStyle(ReadingQuietButtonStyle()).help("\(readingTitle)；点击\(expanded ? "收起" : "展开")进度")
                .accessibilityLabel(expanded ? "收起阅读任务详情" : "展开阅读任务详情").accessibilityValue(Text(progressAccessibilityValue))
                .overlay { if let compactInteraction { FloatingLauncherPointerInput(interaction: compactInteraction, activate: toggleProgress, docksWindow: true) } }
            if readingRunning || hasActivity {
                Button(action: cancelReadingActivity) { Image(systemName: "pause") }
                    .buttonStyle(ReadingToolbarButtonStyle()).help("停止这项阅读任务，伴读与对话继续").accessibilityLabel("停止本次阅读任务")
            }
            WorkspaceWindowMinimizeButton(title: "AI任务进度") { expanded = false; minimized = true }
        }.padding(.trailing, 4).frame(height: 52)
    }
    private func statusRow(_ title: String, completed: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: completed ? "checkmark.circle.fill" : "circle").foregroundStyle(completed ? Palette.accent : Color.secondary.opacity(0.4))
            Text(title).font(.system(size: 12)).foregroundStyle(completed ? Color.primary : Color.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var resultMenu: some View {
        let views = WorkspaceComponentRegistry.shared.navigationViews(store.book?.views ?? [])
        return Menu {
            ForEach(views) { view in Button { store.requestedWorkspaceRoute = view.id } label: { Label(view.title, systemImage: view.kind.icon) } }
            if views.isEmpty { Text("适用组件会随分析创建") }
        } label: { Image(systemName: "square.grid.2x2").frame(width: 24, height: 28) }
            .menuStyle(.borderlessButton).modifier(ReadingHoverSurface()).help("查看已创建的组件，不重新生成。")
    }
}
