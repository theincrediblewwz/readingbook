import SwiftUI
import ReadingCore

struct SavedAIService: Codable, Identifiable {
    var id: String
    var name: String
    var settings: ProviderSettings
}
extension ProviderCatalog {
    static let current: ProviderCatalog = {
        guard let url = ReadingBookResources.bundle?.url(forResource: "provider-catalog", withExtension: "json"), let data = try? Data(contentsOf: url), let catalog = try? JSONDecoder().decode(ProviderCatalog.self, from: data) else { return ProviderCatalog(verifiedAt: "", providers: []) }
        return catalog
    }()
}

extension AppStore {
    var matchingPreset: ProviderPreset? {
        providerCatalog.matchingProvider(baseURL: settings.baseURL)
    }
    var matchingModel: ModelPreset? { matchingPreset?.models.first { $0.id == settings.model } }

    func loadServiceProfiles() {
        do {
            let profiles: [SavedAIService]
            let selected: SavedAIService?
            let key: String
            if let data = UserDefaults.standard.data(forKey: "service-profiles") {
                do { profiles = try JSONDecoder().decode([SavedAIService].self, from: data) }
                catch { throw ReadingError.invalid("已保存的 AI 配置无法读取；原配置与密钥保留，请检查配置后重试。") }
                guard Set(profiles.map(\.id)).count == profiles.count else {
                    throw ReadingError.invalid("已保存的 AI 配置存在重复标识；原配置与密钥保留。")
                }
                let remembered = UserDefaults.standard.string(forKey: "selected-service")
                selected = profiles.first(where: { $0.id == remembered }) ?? profiles.first
                key = try selected.map { try keyForService($0.id) } ?? ""
            } else {
                // Starting the app never opens Keychain. Existing credentials
                // remain there until the reader explicitly asks to recover one.
                key = try localCredentials.key(for: "legacy") ?? ""
                let legacy = SavedAIService(id: "legacy", name: "我的 AI", settings: settings)
                selected = legacy; profiles = [legacy]
            }
            // Publish one matching tuple only after both metadata and its key
            // are readable. A failed reload must not pair another profile with
            // the previous profile's credential or silently fall back to legacy.
            savedServices = profiles; selectedServiceID = selected?.id
            serviceName = selected?.name ?? "新服务"; settings = selected?.settings ?? ProviderSettings(); apiKey = key
            connectionStatus = ""
            ocrServiceID = UserDefaults.standard.string(forKey: "ocr-service")
            if !savedServices.contains(where: { $0.id == ocrServiceID }) { ocrServiceID = nil }
            serviceProfileDraft.capture(from: self)
        } catch { serviceProfileDraft.errorMessage = error.localizedDescription; connectionStatus = "" }
    }

    func selectService(_ id: String) {
        guard canEditAISettings, !isRecoveringLegacyKey, id != selectedServiceID, savedServices.contains(where: { $0.id == id }) else { return }
        requestServiceChange(.select(id))
    }

    func newService(_ preset: ProviderPreset? = nil) {
        guard canEditAISettings, !isRecoveringLegacyKey else { return }
        requestServiceChange(.create(preset))
    }

    private func requestServiceChange(_ change: ServiceProfileDraftState.Change) {
        serviceProfileDraft.errorMessage = ""
        if serviceProfileDraft.isDirty(in: self) {
            objectWillChange.send()
            serviceProfileDraft.pendingChange = change
        }
        else { performServiceChange(change) }
    }

    func resolveServiceChange(save: Bool) {
        guard canEditAISettings, !isRecoveringLegacyKey, let change = serviceProfileDraft.pendingChange else { return }
        serviceProfileDraft.pendingChange = nil
        do {
            if save { try persistServiceProfile() }
            performServiceChange(change)
        } catch {
            serviceProfileDraft.errorMessage = error.localizedDescription
            if serviceProfileDraft.settingsPresentationCount == 0 { showingSettings = true }
        }
    }

    private func performServiceChange(_ change: ServiceProfileDraftState.Change) {
        do {
            switch change {
            case .select(let id):
                guard let profile = savedServices.first(where: { $0.id == id }) else { throw ReadingError.invalid("所选配置已不存在。当前输入已保留。") }
                // Read first, so a local-file failure leaves the draft intact.
                let key = try keyForService(id)
                settings = profile.settings; serviceName = profile.name; selectedServiceID = profile.id; apiKey = key
                connectionStatus = ""; UserDefaults.standard.set(id, forKey: "selected-service")
                legacyKeyRecoveryStatus = ""
                serviceProfileDraft.capture(from: self)
            case .create(let preset):
                selectedServiceID = nil; apiKey = ""; connectionStatus = ""
                legacyKeyRecoveryStatus = ""
                serviceName = preset?.name ?? "新服务"
                settings = ProviderSettings(baseURL: preset?.baseURL ?? "https://api.openai.com/v1/chat/completions")
                if let model = preset?.models.first { chooseModel(model) }
                serviceProfileDraft.capture(from: self, isNew: true)
            }
        } catch { serviceProfileDraft.errorMessage = error.localizedDescription }
    }

    func saveServiceProfileForUI() {
        do { try persistServiceProfile(); connectionStatus = "配置已保存。" }
        catch { serviceProfileDraft.errorMessage = error.localizedDescription }
    }
    func discardServiceDraftForNavigation() -> Bool {
        guard canEditAISettings, !isRecoveringLegacyKey else { return false }
        serviceProfileDraft.errorMessage = ""
        if let id = selectedServiceID ?? savedServices.first?.id {
            performServiceChange(.select(id))
            return serviceProfileDraft.errorMessage.isEmpty
        }
        selectedServiceID = nil; serviceName = "新服务"; settings = ProviderSettings(); apiKey = ""
        connectionStatus = ""; serviceProfileDraft.capture(from: self)
        return true
    }

    func chooseModel(_ model: ModelPreset) {
        guard canEditAISettings else { return }
        let reselecting = settings.model.trimmingCharacters(in: .whitespacesAndNewlines) == model.id
        settings.model = model.id; settings.contextWindowTokens = model.contextTokens
        settings.tokenLimitParameter = model.tokenParameter
        if !reselecting { settings.maxOutputTokens = min(model.maxOutputTokens ?? 6000, 8192) }
        connectionStatus = model.vision ? "此预设支持图像输入，可选择作为 PDF OCR 服务。" : "此预设用于文本；PDF OCR 请另选支持图像输入的模型。"
    }

    func useMaximumOutput() {
        guard canEditAISettings, let model = matchingModel, let maximum = model.maxOutputTokens else { return }
        settings.maxOutputTokens = maximum; settings.contextWindowTokens = model.contextTokens
        settings.tokenLimitParameter = model.tokenParameter
    }

    func persistServiceProfile() throws {
        guard canEditAISettings, !isRecoveringLegacyKey, !serviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !settings.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...2000).contains(settings.maxRequestsPerRun), (64...1_048_576).contains(settings.maxOutputTokens),
              settings.contextWindowTokens.map({ (1024...4_194_304).contains($0) }) ?? true else { throw ReadingError.invalid("请填写配置名称、模型与有效的请求/token 上限。") }
        guard let url = URL(string: settings.baseURL), url.host != nil else { throw ReadingError.invalid("请填写完整的服务 URL。") }
        try ProviderProbe.validate(settings: settings, apiKey: apiKey)
        let id = selectedServiceID ?? UUID().uuidString
        let profile = SavedAIService(id: id, name: String(serviceName.prefix(80)), settings: settings)
        var profiles = savedServices
        if let index = profiles.firstIndex(where: { $0.id == id }) { profiles[index] = profile } else { profiles.append(profile) }
        let metadata = try JSONEncoder().encode(profiles)
        // An older profile initially has no local entry. Saving only its model
        // settings must not turn that absence into an intentional empty key and
        // block a later explicit recovery. Clearing an existing local key or
        // saving a brand-new keyless local service remains explicit and valid.
        let existingLocalKey = try localCredentials.key(for: id)
        if selectedServiceID == nil || !apiKey.isEmpty || existingLocalKey != nil {
            try localCredentials.save(apiKey, for: id)
        }
        savedServices = profiles; selectedServiceID = id; serviceName = profile.name
        UserDefaults.standard.set(metadata, forKey: "service-profiles")
        UserDefaults.standard.set(id, forKey: "selected-service")
        UserDefaults.standard.set(ocrServiceID, forKey: "ocr-service")
        serviceProfileDraft.capture(from: self)
        legacyKeyRecoveryStatus = ""
    }

    func removeService(_ id: String) {
        guard canEditAISettings, !isRecoveringLegacyKey else { return }
        do {
            try localCredentials.remove(for: id)
            savedServices.removeAll { $0.id == id }
            UserDefaults.standard.set(try JSONEncoder().encode(savedServices), forKey: "service-profiles")
            if ocrServiceID == id { ocrServiceID = nil; UserDefaults.standard.removeObject(forKey: "ocr-service") }
            if selectedServiceID == id {
                if let first = savedServices.first { performServiceChange(.select(first.id)) }
                else { UserDefaults.standard.removeObject(forKey: "selected-service"); performServiceChange(.create(nil)) }
            }
        } catch { serviceProfileDraft.errorMessage = error.localizedDescription }
    }

    func testConnection() {
        guard canTestAIConnection else { return }
        let configuration = settings, key = apiKey, profile = selectedServiceID, root = libraryRootURL
        let waitingMessage = "正在发送一条短文本测试请求…"
        isTestingConnection = true; connectionStatus = waitingMessage
        connectionTestTask = Task {
            defer { isTestingConnection = false; connectionTestTask = nil }
            let result: String
            do { result = try await connectionProbe(configuration, key) }
            catch { result = error.localizedDescription }
            // The editor remains usable. A response for the old endpoint must
            // not label a newly selected/edited connection as tested.
            guard libraryRootURL == root, selectedServiceID == profile,
                  settings == configuration, apiKey == key else {
                if connectionStatus == waitingMessage { connectionStatus = "配置已更改，请重新测试当前配置。" }
                return
            }
            connectionStatus = result
        }
    }

    func startOCR(pages: [Int]) {
        guard let current = book, !isBusy else { return }
        serviceProfileDraft.ocrError = ""
        guard !editorDirty else { serviceProfileDraft.ocrError = "请先保存 Markdown 草稿，再启动页面识别。"; return }
        var configuration = settings, key = apiKey
        do {
            if let id = ocrServiceID, id != selectedServiceID, let profile = savedServices.first(where: { $0.id == id }) {
                configuration = profile.settings; key = try keyForService(id)
            }
        } catch { serviceProfileDraft.ocrError = error.localizedDescription; return }
        guard !configuration.model.isEmpty else { serviceProfileDraft.ocrError = "请先设置支持图像输入的 OCR 模型，再开始识别。"; return }
        guard (1...2000).contains(configuration.maxRequestsPerRun) else { serviceProfileDraft.ocrError = "每轮请求预算须在 1 到 2000 次之间。"; return }
        do { try ProviderProbe.validate(settings: configuration, apiKey: key) }
        catch { serviceProfileDraft.ocrError = error.localizedDescription; return }
        let candidates = Array(Set(pages)).sorted().filter { OCRIntegration.unavailableReason(project: current, page: $0) == nil }
        guard !candidates.isEmpty else { serviceProfileDraft.ocrError = "所选范围没有可识别页。已有分析或引用的页需要导入原书为新项目后识别。"; return }
        let runPages = Array(candidates.prefix(configuration.maxRequestsPerRun))
        configuration.transportSessionID = "readingbook-ocr-" + current.id
        let runSettings = configuration, runKey = key
        isBusy = true; isRecognizingPDF = true; showingOCR = false
        task = Task {
            let aiRunID = await beginAIProgress(title: "识别 PDF", ocr: true, settings: runSettings)
            defer { finishAIProgress(aiRunID); isBusy = false; isRecognizingPDF = false }
            await pdfOCRReader.resetBudget()
            do {
                let source = await repository.sourceURL(for: current)
                guard try await ensurePDFSession(bookID: current.id, sourceURL: source, resumeOCRPages: candidates) else { finishAIProgress(aiRunID, error: CancellationError()); return }
                let sourcePassword = pdfPassword(for: current.id)
                for (index, page) in runPages.enumerated() {
                    try Task.checkCancellation()
                    guard let latest = book, latest.id == current.id else { throw CancellationError() }
                    try await repository.checkOCRPage(project: latest, page: page)
                    activity = "正在识别 PDF 第 \(page) 页（\(index + 1)/\(runPages.count)）…"
                    updateAIProgressDetail(aiRunID, detail: "第 \(page) 页 · 本轮 \(index + 1)/\(runPages.count) 页")
                    let result = try await pdfOCRReader.recognizePage(sourceURL: source, page: page, settings: runSettings, apiKey: runKey, password: sourcePassword)
                    try Task.checkCancellation()
                    let oldPage = selectedUnit?.page
                    markAIProgressSaving(aiRunID)
                    let updated = try await repository.saveOCRPage(project: latest, result: result)
                    publish(updated)
                    if oldPage == page { selectedUnitID = updated.units.first { $0.page == page }?.id }
                    requestsUsed = await pdfOCRReader.requestCount
                }
                activity = runPages.count < candidates.count
                    ? "本轮 \(runPages.count) 页已识别并保存，另有 \(candidates.count - runPages.count) 页可续跑；请在识别面板选择剩余页。"
                    : "所选页面已逐页识别并保存；请对照 PDF 核对，再预读与分析。"
            } catch { finishAIProgress(aiRunID, error: error); handle(error) }
            requestsUsed = await pdfOCRReader.requestCount
        }
    }
    private func keyForService(_ id: String) throws -> String {
        try localCredentials.key(for: id) ?? ""
    }

    /// The sole Keychain entry point is an explicit reader action. Recovery is
    /// additive: it neither deletes the old item nor overwrites a local key.
    func recoverLegacyServiceKey() {
        guard canEditAISettings, !isRecoveringLegacyKey else { return }
        guard let id = selectedServiceID, savedServices.contains(where: { $0.id == id }) else {
            legacyKeyRecoveryStatus = "请先选择已有配置。"; return
        }
        guard apiKey.isEmpty else { legacyKeyRecoveryStatus = "当前已有密钥输入，请先保存。"; return }
        do {
            guard try localCredentials.key(for: id) == nil else {
                legacyKeyRecoveryStatus = "本机已有此配置的密钥，未覆盖。"; return
            }
        } catch { serviceProfileDraft.errorMessage = error.localizedDescription; return }
        isRecoveringLegacyKey = true; legacyKeyRecoveryStatus = "正在取回旧密钥…"
        let local = localCredentials
        Task {
            defer { isRecoveringLegacyKey = false }
            do {
                let key = try await Task.detached(priority: .userInitiated) {
                    let profile = try LegacyServiceKeychain.read(account: "profile-\(id)")
                    if id == "legacy", profile.isEmpty { return try LegacyServiceKeychain.read() }
                    return profile
                }.value
                guard !key.isEmpty else { legacyKeyRecoveryStatus = "旧钥匙串中没有找到此配置的密钥。"; return }
                let saved = try local.saveIfAbsent(key, for: id)
                if selectedServiceID == id, apiKey.isEmpty {
                    let draftWasEdited = serviceProfileDraft.isDirty(in: self)
                    apiKey = saved
                    if !draftWasEdited { serviceProfileDraft.capture(from: self) }
                }
                legacyKeyRecoveryStatus = "旧密钥已保存到本机，旧钥匙串保留。"
            } catch { legacyKeyRecoveryStatus = "未取回旧密钥；已有配置保留。" }
        }
    }
}

struct AIServiceBar: View {
    @EnvironmentObject var store: AppStore
    @AppStorage("ai-service-expanded") private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("使用", selection: Binding(get: { store.selectedServiceID ?? "" }, set: { store.selectService($0) })) {
                    if store.selectedServiceID == nil { Text("未保存配置").tag("") }
                    ForEach(store.savedServices) { service in Text(service.name).tag(service.id) }
                }.labelsHidden().lineLimit(1).frame(maxWidth: .infinity).disabled(!store.canEditAISettings)
                Text(store.settings.model.isEmpty ? "尚未配置模型" : store.settings.model).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                HStack(spacing: 8) {
                    Button("服务设置") { store.showingSettings = true }
                    Spacer(minLength: 0)
                    Button("测试") { store.testConnection() }.disabled(!store.canTestAIConnection || store.settings.model.isEmpty)
                }.buttonStyle(ReadingToolbarButtonStyle())
                if !store.connectionStatus.isEmpty { Text(store.connectionStatus).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3).help(store.connectionStatus) }
                ServiceProfileLocalError(draft: store.serviceProfileDraft)
            }.padding(.top, 12).controlSize(.regular)
        } label: { Label("AI · \(store.serviceName)", systemImage: "sparkles").font(.system(size: 13, weight: .medium)).lineLimit(1).help(store.serviceName) }
        .padding(12).readingGlass(radius: 16).padding(.horizontal, 12).padding(.bottom, 12)
    }
}
