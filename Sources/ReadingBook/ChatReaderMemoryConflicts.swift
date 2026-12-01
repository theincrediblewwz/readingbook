import ReadingCore
import SwiftUI

struct ChatReaderMemoryConflictNotice: View {
    @ObservedObject var memory: ReaderMemorySession
    let sceneID: UUID
    var open: () -> Void

    var body: some View {
        let count = memory.state.conflicts(in: sceneID).count { $0.choice == .pending }
        if count > 0 {
            Button(action: open) {
                Label("\(count) 组偏好待选择", systemImage: "exclamationmark.bubble")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.copper)
            }.buttonStyle(ReadingQuietButtonStyle()).help("相互冲突的偏好会暂缓，其余偏好照常使用。")
                .accessibilityIdentifier("chat-reader-memory-conflicts-notice")
        }
    }
}

struct ChatReaderMemoryConflictControls: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject var memory: ReaderMemorySession
    let scene: ReaderMemoryScene
    let listHeightLimit: CGFloat
    var openOrigin: (ReaderMemorySource) -> Void
    @State private var listHeight: CGFloat = 94

    var body: some View {
        let canCheck = memory.state.canReviewConflicts(in: scene.id)
        let rows = memory.state.conflictResolution(in: scene.id).rows
        let current = memory.state.conflictReviewIsCurrent(in: scene.id)
        if canCheck {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button(current ? "重新核对偏好" : "检查偏好冲突") { store.reviewReaderMemoryConflicts(sceneID: scene.id) }
                        .buttonStyle(.bordered).disabled(memory.checkingConflictsIn != nil || !store.hasConfiguredModel)
                        .help(store.hasConfiguredModel ? "让已连接的 AI 独立核对两类偏好。" : "配置模型后即可核对偏好。")
                        .accessibilityIdentifier("chat-reader-memory-conflict-check")
                    if memory.checkingConflictsIn == scene.id { ProgressView().controlSize(.small).accessibilityLabel("正在核对偏好") }
                    else if current && rows.isEmpty { Text("未发现冲突").font(.caption).foregroundStyle(.secondary) }
                }
                if let error = memory.conflictErrors[scene.id] {
                    Text(error).font(.caption).foregroundStyle(Palette.copper)
                }
                if !rows.isEmpty {
                    let entries = Dictionary(uniqueKeysWithValues: memory.state.entries.map { ($0.id, $0) })
                    Text("选择仅用于「\(scene.title)」。同一条偏好涉及多组时，以各组选择一起判断。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(rows) { row in
                                if let global = entries[row.conflict.globalID], let scoped = entries[row.conflict.sceneEntryID] {
                                    ChatReaderMemoryConflictRow(scene: scene, row: row, global: global, scoped: scoped, openOrigin: openOrigin)
                                }
                            }
                        }.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            listHeight = height.rounded(.up)
                        }
                    }.frame(height: min(listHeightLimit, listHeight))
                }
            }
        }
    }
}

private struct ChatReaderMemoryConflictRow: View {
    @EnvironmentObject private var store: AppStore
    let scene: ReaderMemoryScene
    let row: ReaderMemoryConflictResolution.Row
    let global: ReaderMemoryEntry
    let scoped: ReaderMemoryEntry
    var openOrigin: (ReaderMemorySource) -> Void
    @State private var expanded = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { expanded.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(global.displayName + " / " + scoped.displayName)
                        .font(.system(size: 13, weight: .medium)).lineLimit(2)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(expanded ? "已展开" : "已收起")
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    Text(row.conflict.reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    preference(global, scope: "全局")
                    preference(scoped, scope: scene.title)
                }.padding(.top, 2)
            }
            Picker("本组选择", selection: Binding(get: { row.conflict.choice }, set: choose)) {
                ForEach(ReaderMemoryConflictChoice.allCases, id: \.self) { Text($0.title).tag($0) }
            }.disabled(saving).accessibilityIdentifier("chat-reader-memory-conflict-choice-" + row.id)
            if let blocked = row.decision.blockedPreferenceSummary {
                Text(blocked).font(.caption).foregroundStyle(Palette.copper).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chat-reader-memory-conflict-blocked-" + row.id)
            } else if let name = row.decision.selectedName {
                let activation = row.decision.selectedEntryID == global.id ? global.activation : scoped.activation
                Text("「\(name)」可用于本场景 · " + (activation == .always ? "常态加入" : "按需取用"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chat-reader-memory-conflict-eligible-" + row.id)
            }
            if let error { Text(error).font(.caption).foregroundStyle(Palette.copper) }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func preference(_ entry: ReaderMemoryEntry, scope: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(scope + " · " + entry.displayName).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(entry.text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Button("查看原对话") { openOrigin(entry.source) }
                .buttonStyle(ReadingQuietButtonStyle()).font(.caption).foregroundStyle(Palette.accent)
                .accessibilityLabel("查看「\(entry.displayName)」的原对话")
        }
    }

    private func choose(_ choice: ReaderMemoryConflictChoice) {
        guard !saving else { return }
        saving = true; error = nil
        Task {
            defer { saving = false }
            do {
                try await store.updateReaderMemory { try await $0.chooseReaderMemoryConflict(in: scene.id, expected: row.conflict, choice: choice) }
            } catch { self.error = error.localizedDescription }
        }
    }
}

extension ReaderMemoryRequestReceipt.ConflictDecision {
    var blockedPreferenceSummary: String? {
        guard let name = selectedName, let blockers, !blockers.isEmpty else { return nil }
        let causes = blockers.map { blocker in
            let detail = switch blocker.choice {
            case .pending: "待选择"
            case .omitBoth: "都暂缓"
            case .keepGlobal, .keepScene: "采用了另一条"
            }
            return "与「" + blocker.otherPreference + "」的一组" + detail
        }.joined(separator: "，")
        let more = remainingBlockers.map { "，另有 \($0) 组" } ?? ""
        return "「" + name + "」仍暂缓。" + causes + more + "。"
    }
}
