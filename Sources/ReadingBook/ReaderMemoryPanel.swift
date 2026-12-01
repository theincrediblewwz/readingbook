import ReadingCore
import SwiftUI

struct ReaderMemoryNotice: View {
    @ObservedObject var session: ReaderMemorySession
    let action: () -> Void
    @Environment(\.readingReduceMotion) private var reduceMotion
    @State private var glowing = false

    var body: some View {
        if session.state.shouldNotify {
            Button(action: action) {
                Label("准记忆 \(session.state.candidateCount)", systemImage: "sparkle")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.accent)
                    .frame(width: 126, height: 36)
            }.buttonStyle(ReadingQuietButtonStyle()).readingGlass(radius: 18, interactive: true)
                .overlay { Capsule().strokeBorder(Palette.accent.opacity(glowing ? 0.42 : 0.17)).allowsHitTesting(false) }
                .shadow(color: Palette.accent.opacity(glowing ? 0.26 : 0.10), radius: 9)
                .task(id: reduceMotion) {
                    glowing = false
                    if !reduceMotion {
                        withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) { glowing = true }
                    }
                }
                .help("查看待审阅的阅读记忆")
                .accessibilityIdentifier("reader-memory-notice")
        }
    }
}

struct ReaderMemoryPanel: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject var session: ReaderMemorySession
    let onClose: () -> Void
    @State private var showConfirmed = false
    @State private var selectedID: UUID?
    @State private var editing: ReaderMemoryEntry?
    @State private var creatingScene = false
    @State private var changingAutomatic = false

    private var entries: [ReaderMemoryEntry] {
        session.state.entries.filter { $0.status == (showConfirmed ? .confirmed : .candidate) }.reversed()
    }

    private var selection: ReaderMemoryEntry? {
        entries.first { $0.id == selectedID } ?? entries.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Label("阅读记忆", systemImage: "brain").font(.system(size: 17, weight: .semibold))
                Spacer(minLength: 8)
                Button { creatingScene = true } label: { Label("新建场景", systemImage: "folder.badge.plus") }
                    .buttonStyle(.bordered).accessibilityIdentifier("reader-memory-create-scene")
                Button { store.reviewReaderMemory() } label: { Label("回顾本书对话", systemImage: "arrow.clockwise") }
                    .buttonStyle(.bordered).disabled(store.book == nil || !store.hasConfiguredModel || store.isBusy || session.reviewingTitle != nil)
                    .accessibilityIdentifier("reader-memory-review")
                DockIconButton(title: "关闭阅读记忆", icon: "xmark", action: onClose)
            }.padding(.leading, 18).padding(.trailing, 8).frame(height: 52)
            Divider().opacity(0.7)
            GeometryReader { bounds in
                HStack(alignment: .top, spacing: 0) {
                    index.frame(width: min(244, max(178, bounds.size.width * 0.29)))
                    Divider().opacity(0.7)
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: entries.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selectedID }) { selectedID = ids.first }
        }
        .sheet(item: $editing) { entry in
            ReaderMemoryEditSheet(entry: entry, scenes: session.state.scenes)
        }
        .sheet(isPresented: $creatingScene) { ReaderMemorySceneSheet() }
    }

    private var index: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("记忆列表", selection: $showConfirmed) {
                Text("待审阅 \(session.state.candidateCount)").tag(false)
                Text("已收录").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
                .accessibilityIdentifier("reader-memory-list-mode")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if showConfirmed {
                        group("全局", entries: entries.filter { $0.sceneID == nil })
                        ForEach(session.state.scenes) { scene in
                            group(scene.title, entries: entries.filter { $0.sceneID == scene.id })
                        }
                    } else {
                        ForEach(entries) { entry in row(entry) }
                    }
                }
            }
            Divider().opacity(0.55)
            Toggle("自动回顾", isOn: Binding(get: { session.state.automaticReview }, set: setAutomatic))
                .toggleStyle(.switch).controlSize(.small).disabled(changingAutomatic)
                .help("每 8 轮完成的对话，回顾一次读者原话")
                .accessibilityIdentifier("reader-memory-automatic")
        }.padding(12).frame(maxHeight: .infinity, alignment: .top)
            .background(Palette.ink.opacity(0.025)).accessibilityIdentifier("reader-memory-index-pane")
    }

    @ViewBuilder private func group(_ title: String, entries: [ReaderMemoryEntry]) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.top, 8)
        if entries.isEmpty {
            Text("暂无记忆").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
        }
        ForEach(entries) { entry in row(entry) }
    }

    private func row(_ entry: ReaderMemoryEntry) -> some View {
        let selected = selection?.id == entry.id
        return Button { selectedID = entry.id } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name ?? entry.text).font(.system(size: 14, weight: selected ? .semibold : .medium)).lineLimit(2)
                Text(entry.status == .confirmed ? entry.activation.title : entry.source.bookTitle)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8).padding(.horizontal, 8)
            .background(Palette.accent.opacity(selected ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(ReadingQuietButtonStyle(radius: 8))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("reader-memory-select-" + entry.id.uuidString)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            reviewStatus
            if let entry = selection {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let name = entry.name { Text(name).font(.system(size: 17, weight: .semibold)) }
                        Text(entry.text).font(.system(size: 16, weight: entry.name == nil ? .semibold : .regular))
                            .textSelection(.enabled)
                        Text(scopeDescription(entry)).font(.caption).foregroundStyle(.secondary)
                        Divider().opacity(0.55)
                        Text(entry.source.quote).font(.system(size: 14)).textSelection(.enabled)
                            .padding(.leading, 11)
                            .overlay(alignment: .leading) { Rectangle().fill(Palette.accent.opacity(0.64)).frame(width: 2) }
                        Text(entry.source.bookTitle).font(.caption).foregroundStyle(.secondary)
                        if !entry.reason.isEmpty { Text(entry.reason).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
                }.id(entry.id)
                Divider().opacity(0.6)
                HStack(spacing: 10) {
                    Button("查看原话") { Task { await store.openReaderMemorySource(entry.source) } }
                        .buttonStyle(ReadingQuietButtonStyle()).foregroundStyle(Palette.accent)
                        .accessibilityIdentifier("reader-memory-source-" + entry.id.uuidString)
                    Spacer()
                    Button(entry.status == .candidate ? "收录…" : "编辑") { editing = entry }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("reader-memory-edit-" + entry.id.uuidString)
                }.padding(.horizontal, 19).frame(height: 49)
            } else {
                EmptyState(title: showConfirmed ? "暂无已收录的记忆" : "暂无待审阅的准记忆",
                    detail: showConfirmed ? "确认收录的阅读偏好会出现在这里。" : "可回顾本书对话，找出值得保留的阅读偏好。",
                    icon: "brain").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.accessibilityIdentifier("reader-memory-detail-pane")
    }

    private func scopeDescription(_ entry: ReaderMemoryEntry) -> String {
        if entry.status == .candidate { return entry.suggestedScene.map { "建议归入「\($0)」" } ?? "建议归入全局" }
        let scene = session.state.scenes.first { $0.id == entry.sceneID }
        let summary = (scene?.title ?? "全局") + " · " + entry.activation.title
        guard let recommendation = scene?.recommendation, !recommendation.isEmpty else { return summary }
        return summary + "\n" + recommendation
    }

    @ViewBuilder private var reviewStatus: some View {
        if let error = session.error {
            Text(error).font(.callout).foregroundStyle(Palette.copper)
                .textSelection(.enabled).padding(.horizontal, 20).padding(.top, 12)
        } else if let title = session.reviewingTitle {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("正在回顾《\(title)》的对话").font(.callout).foregroundStyle(.secondary)
                Button("停止") { session.task?.cancel() }
            }.padding(.horizontal, 20).padding(.top, 12)
        } else if let message = session.message {
            Text(message).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 12)
        }
    }

    private func setAutomatic(_ enabled: Bool) {
        changingAutomatic = true
        Task {
            defer { changingAutomatic = false }
            do { try await store.setReaderMemoryAutomaticReview(enabled) }
            catch is CancellationError {}
            catch { session.error = error.localizedDescription }
        }
    }
}

private struct ReaderMemoryEditSheet: View {
    enum Scope: Hashable { case global, existing(UUID), new }
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let entry: ReaderMemoryEntry
    let scenes: [ReaderMemoryScene]
    @State private var text: String
    @State private var name: String
    @State private var activation: ReaderMemoryActivation
    @State private var scope: Scope
    @State private var title: String
    @State private var recommendation = ""
    @State private var showsReason = true
    @State private var saving = false
    @State private var error: String?

    init(entry: ReaderMemoryEntry, scenes: [ReaderMemoryScene]) {
        self.entry = entry; self.scenes = scenes
        _text = State(initialValue: entry.text)
        _name = State(initialValue: entry.name ?? "")
        _activation = State(initialValue: entry.activation)
        _title = State(initialValue: entry.suggestedScene ?? "")
        let matching = entry.suggestedScene.flatMap { suggestion in scenes.first { $0.title.localizedCaseInsensitiveCompare(suggestion) == .orderedSame }?.id }
        let initialScope: Scope
        if entry.status == .confirmed { initialScope = entry.sceneID.map(Scope.existing) ?? .global }
        else if let matching { initialScope = .existing(matching) }
        else { initialScope = entry.suggestedScene == nil ? .global : .new }
        _scope = State(initialValue: initialScope)
    }

    private var destination: ReaderMemoryDestination {
        switch scope {
        case .global: return .global
        case .existing(let id): return .scene(id)
        case .new: return .newScene(title: title, recommendation: recommendation)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(entry.status == .candidate ? "审阅准记忆" : "编辑记忆").font(.system(size: 18, weight: .semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("名称，可留空", text: $name).textFieldStyle(.roundedBorder)
                        .help("按需调用时，AI 先看到这条记忆的名称。")
                        .accessibilityIdentifier("reader-memory-name")
                    TextField("记忆内容", text: $text, axis: .vertical)
                        .lineLimit(2...5).textFieldStyle(.roundedBorder).font(.system(size: 15))
                        .accessibilityIdentifier("reader-memory-text")
                    Picker("归入", selection: $scope) {
                        Text("全局").tag(Scope.global)
                        ForEach(scenes) { scene in Text(scene.title).tag(Scope.existing(scene.id)) }
                        Text("新建场景").tag(Scope.new)
                    }.accessibilityIdentifier("reader-memory-scope")
                    if scope == .new { ReaderMemorySceneFields(title: $title, recommendation: $recommendation) }
                    Picker("调用方式", selection: $activation) {
                        ForEach(ReaderMemoryActivation.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.accessibilityIdentifier("reader-memory-activation")
                    Text(activationHelp).font(.caption).foregroundStyle(.secondary)
                    DisclosureGroup("建议理由与原话", isExpanded: $showsReason) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(entry.reason).font(.callout)
                            Text(entry.source.quote).font(.callout).textSelection(.enabled)
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Palette.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                            Text(entry.source.bookTitle).font(.caption).foregroundStyle(.secondary)
                        }.padding(.top, 8)
                    }
                }.padding(2)
            }.frame(minHeight: 315)
            if let error { Text(error).font(.callout).foregroundStyle(Palette.copper).textSelection(.enabled) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if entry.status == .candidate { Button("忽略") { update(ignore: true) } }
                Spacer()
                Button(entry.status == .candidate ? "确认收录" : "保存") { update(ignore: false) }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || (scope == .new && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    .accessibilityIdentifier("reader-memory-save-entry")
            }
        }.padding(20).frame(width: 524).disabled(saving).interactiveDismissDisabled(saving)
    }

    private var activationHelp: String {
        switch activation {
        case .always: "场景匹配时，将偏好随问题一起提供。"
        case .onDemand: "场景匹配时，先提供名称。AI 可以按需读取。"
        case .paused: "保留这条记忆，暂停用在新对话中。"
        }
    }

    private func update(ignore: Bool) {
        guard !saving else { return }
        saving = true; error = nil
        Task {
            defer { saving = false }
            do {
                try await store.updateReaderMemory {
                    if ignore { return try await $0.ignoreReaderMemoryEntry(entry) }
                    return try await $0.saveReaderMemoryEntry(expected: entry, text: text, destination: destination,
                                                              activation: activation, name: name)
                }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct ReaderMemorySceneFields: View {
    @Binding var title: String
    @Binding var recommendation: String
    var body: some View {
        VStack(spacing: 8) {
            TextField("场景名称", text: $title).textFieldStyle(.roundedBorder).accessibilityIdentifier("reader-memory-scene-title")
            TextField("推荐在什么场景使用", text: $recommendation, axis: .vertical)
                .lineLimit(2...3).textFieldStyle(.roundedBorder).accessibilityIdentifier("reader-memory-scene-recommendation")
        }
    }
}

private struct ReaderMemorySceneSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var recommendation = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("新建场景").font(.system(size: 18, weight: .semibold))
            ReaderMemorySceneFields(title: $title, recommendation: $recommendation)
            if let error { Text(error).font(.callout).foregroundStyle(Palette.copper) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("创建") { create() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("reader-memory-save-scene")
            }
        }.padding(20).frame(width: 434).disabled(saving).interactiveDismissDisabled(saving)
    }

    private func create() {
        guard !saving else { return }
        saving = true; error = nil
        Task {
            defer { saving = false }
            do {
                try await store.updateReaderMemory { try await $0.createReaderMemoryScene(title: title, recommendation: recommendation) }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
