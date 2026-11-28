import AppKit
import ReadingCore
import SwiftUI
import UniformTypeIdentifiers

struct WorkbenchPackRequest: Identifiable {
    enum Action {
        case export(WorkbenchPackExport, ViewDefinition)
        case bind(PluginManifest, [WorkbenchPack.Binding], String)
    }
    let owner: WorkspacePickerOwner
    let action: Action
    var id: UUID { owner.id }
}

@MainActor extension AppStore {
    func prepareWorkbenchExport(_ viewID: String) {
        guard let book, !isBusy, let view = enabledViews.first(where: { $0.id == viewID }) else { return }
        do {
            let draft = try WorkbenchPack.prepareExport(viewID: viewID, in: book)
            workbenchPackRequest = .init(owner: .init(store: self), action: .export(draft, view))
        } catch { errorMessage = error.localizedDescription }
    }

    func chooseWorkbenchPackFile(_ request: WorkbenchPackRequest, name: String, completion: @escaping (String?) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]; panel.canCreateDirectories = true
        let stem = name.components(separatedBy: CharacterSet(charactersIn: "/:\r\n")).joined(separator: "-")
        panel.nameFieldStringValue = (stem.utf8.count <= 220 ? stem : "阅读工作台") + ".plugin.json"
        panel.prompt = "保存读法"
        panel.begin { [weak self] result in
            Task { @MainActor in
                guard result == .OK, let self, let url = panel.url else { completion(nil); return }
                do { try self.saveWorkbenchPack(request, name: name, to: url); completion(nil) }
                catch { completion(error.localizedDescription) }
            }
        }
    }

    func saveWorkbenchPack(_ request: WorkbenchPackRequest, name: String, to url: URL) throws {
        guard workbenchPackRequest?.id == request.id, request.owner.matches(self),
              case .export(let draft, let original) = request.action,
              enabledViews.contains(original) else { throw ReadingError.invalid("工作台已更新或书籍已切换，请重新打开导出预览。") }
        try draft.data(named: name).write(to: url, options: .atomic)
        workbenchPackRequest = nil
        activity = "读法已保存。可在另一本书的「插件与组件」导入。"
    }
}

struct WorkbenchPackSheet: View {
    @EnvironmentObject private var store: AppStore
    let request: WorkbenchPackRequest
    let close: () -> Void
    @State private var name: String
    @State private var choices: [String: String]
    @State private var error = ""
    @State private var choosingFile = false

    init(request: WorkbenchPackRequest, close: @escaping () -> Void) {
        self.request = request; self.close = close
        switch request.action {
        case .export(let draft, _): _name = State(initialValue: draft.name); _choices = State(initialValue: [:])
        case .bind(_, let bindings, _):
            _name = State(initialValue: "")
            _choices = State(initialValue: Dictionary(uniqueKeysWithValues: bindings.compactMap { binding in
                binding.suggestedID.map { (binding.id, $0) }
            }))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsManagementHeader(title: title, icon: icon, dirty: false, onClose: close) { EmptyView() }
            Divider().opacity(0.4)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch request.action {
                    case .export(let draft, _): exportContent(draft)
                    case .bind(let pack, let bindings, let book): bindingContent(pack, bindings: bindings, book: book)
                    }
                    if !error.isEmpty { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(Palette.copper) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }.scrollBounceBehavior(.basedOnSize).frame(minHeight: contentHeight, maxHeight: contentHeight)
            Divider().opacity(0.4)
            HStack(spacing: 10) {
                Spacer()
                Button("取消", action: close).keyboardShortcut(.cancelAction)
                primaryAction.keyboardShortcut(.defaultAction)
            }.padding(16)
        }.frame(width: 494)
            .background(Palette.surface)
            .interactiveDismissDisabled(choosingFile || store.isBusy)
    }

    private var title: String {
        switch request.action { case .export: return "导出为读法"; case .bind: return "匹配本书类型" }
    }
    private var icon: String {
        switch request.action { case .export: return "square.and.arrow.up"; case .bind: return "link" }
    }
    private var contentHeight: CGFloat {
        switch request.action {
        case .export(let draft, _): return draft.localSettings.isEmpty ? 205 : 265
        case .bind(_, let bindings, _): return CGFloat(min(390, max(180, 106 + bindings.count * 55)))
        }
    }

    private func exportContent(_ draft: WorkbenchPackExport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("读法名称", text: $name).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("workbench-export-name")
            Text("保留布局、表格列和组件联动。原书、笔记与分析留在本书。")
                .foregroundStyle(.secondary)
            Text(draft.components.joined(separator: " · ")).font(.callout).textSelection(.enabled)
            if !draft.typeNames.isEmpty {
                Label("在目标书中匹配\(draft.typeNames.joined(separator: "、"))", systemImage: "link")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !draft.localSettings.isEmpty {
                Label("仅留在本书：\(draft.localSettings.joined(separator: "、"))。", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func bindingContent(_ pack: PluginManifest, bindings: [WorkbenchPack.Binding], book: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("为「\(pack.name)」选择《\(book)》现有的资料类型。")
            ForEach(bindings) { binding in
                if binding.compatible.isEmpty {
                    Text("本书暂无与「\(binding.requirement.name)」相配的类型。" +
                         (binding.requirement.fields.isEmpty ? "" : "需要字段 \(binding.requirement.fields.joined(separator: "、"))。"))
                        .foregroundStyle(.secondary)
                } else {
                    Picker(binding.requirement.name, selection: Binding(get: { choices[binding.id] ?? "" },
                        set: { choices[binding.id] = $0; error = "" })) {
                        Text("选择本书类型").tag("")
                        ForEach(binding.compatible) { type in
                            let duplicate = binding.compatible.contains { $0.id != type.id && $0.name == type.name }
                            Text(duplicate ? "\(type.name) · \(type.id.suffix(8))" : type.name).tag(type.id)
                        }
                    }.accessibilityIdentifier("workbench-type-binding-" + binding.id)
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var primaryAction: some View {
        switch request.action {
        case .export:
            Button("存为文件…") {
                error = ""; choosingFile = true
                store.chooseWorkbenchPackFile(request, name: name) { message in choosingFile = false; error = message ?? "" }
            }.buttonStyle(.borderedProminent).accessibilityIdentifier("workbench-export-save")
                .disabled(choosingFile || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.utf8.count > 400)
        case .bind(_, let bindings, _):
            let selected = bindings.compactMap { choices[$0.id] }.filter { !$0.isEmpty }
            Button("预览安装") { store.confirmWorkbenchBindings(request, bindings: choices) { error = $0 } }
                .buttonStyle(.borderedProminent).accessibilityIdentifier("workbench-bind-preview")
                .disabled(store.isBusy || selected.count != bindings.count || Set(selected).count != selected.count)
        }
    }
}
