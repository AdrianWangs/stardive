import ActionModels
import SwiftUI

struct ActionModelPicker: View {
    let catalog: ActionCatalog
    var selection: Binding<ActionChoice>? = nil
    var title: String = "操作模型"
    var namespace: String = ""
    @EnvironmentObject private var session: SessionController
    @Environment(\.dismiss) private var dismiss
    private enum CustomChannel { case chatGPT, openAI, gemini }
    @State private var query = ""
    @State private var customModelID = ""
    @State private var customChannel: CustomChannel = .openAI
    @State private var showingCustomInput = false
    @State private var loadingChatGPTModels = false

    private var selectedChoice: ActionChoice {
        selection?.wrappedValue ?? session.actionChoice
    }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            List {
                if !searching {
                    preferences
                }
                if catalog.failed {
                    Button {
                        Task { await catalog.refresh() }
                    } label: {
                        Label(catalog.models.isEmpty ? "模型目录加载失败，点击重试" : "当前显示缓存价格，点击刷新",
                              systemImage: "arrow.clockwise")
                            .font(.subheadline)
                    }
                }
                modelSections
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "搜索模型或服务商")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark") { dismiss() }
                        .accessibilityIdentifier("actions-done")
                }
            }
            .refreshable {
                await catalog.refresh()
                await refreshChatGPTModels()
            }
            .task {
                catalog.reloadChatGPTModels()
                await catalog.refresh()
                await refreshChatGPTModels()
            }
            .disabled(!session.canConfigure)
            .alert(customAlertTitle, isPresented: $showingCustomInput) {
                TextField(customChannel == .gemini ? "例如 gemini-3.8-flash 或 gemini-4-hydrogen" : "例如 gpt-6.1-terra 或 gpt-5.4", text: $customModelID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("使用") {
                    let trimmed = customModelID.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    switch customChannel {
                    case .chatGPT: choose(.chatGPT(trimmed))
                    case .openAI: choose(.openAI(trimmed))
                    case .gemini: choose(.gemini(trimmed))
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(customChannel == .gemini ? "输入 Google Gemini 官方模型 ID（不带 google/ 前缀）。" : "输入 OpenAI 官方模型 ID（不带 openai/ 前缀）。")
            }
        }
    }

    private var customAlertTitle: String {
        switch customChannel {
        case .chatGPT: "自定义 ChatGPT 模型 ID"
        case .openAI: "自定义 OpenAI 官方模型 ID"
        case .gemini: "自定义 Gemini 官方模型 ID"
        }
    }

    @ViewBuilder private var preferences: some View {
        @Bindable var catalog = catalog
        let choice = selectedChoice
        if choice.isDirectProvider {
            directPreferences(for: choice)
        } else {
            openRouterPreferences(for: choice, catalog: catalog)
        }

        Section {
            Button { choose(.automatic) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("自动").font(.body.weight(.medium))
                        Text("依次自动选择 OpenRouter / ChatGPT / OpenAI / Gemini")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selectedChoice == .automatic { checkmark }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("automatic")
        } footer: {
            Text("价格为参考基准价（美元 / 百万 Token），图片输入和具体通道费率可能导致实际费用不同。")
        }
    }

    private func directMeta(for choice: ActionChoice, effortFooter: String) -> (header: String, footer: String) {
        let modelID = choice.primaryID
        switch choice {
        case .chatGPT:
            let title = catalog.chatGPTModel(modelID)?.name ?? OpenAIActionPreset(rawValue: modelID)?.title ?? modelID
            let base = "通过官方 OAuth（Responses API）直连，消耗你的 ChatGPT Plus / Pro 订阅共享额度。"
            return ("ChatGPT 订阅直连 · \(title)", "\(effortFooter)\n\(base)")
        case .openAI:
            let title = OpenAIActionPreset(rawValue: modelID)?.title ?? modelID
            let base = "使用你的 OpenAI 官方 API 密钥直连 \(KeyProvider.resolvedOpenAIBaseURL().absoluteString)（Responses API）。"
            return ("OpenAI 官方直连 · \(title)", "\(effortFooter)\n\(base)")
        case .gemini:
            let preset = GeminiActionPreset(rawValue: modelID)
            let title = preset?.title ?? modelID
            let base = "使用你的 Google AI Studio API 密钥直连（支持 Ultra 每月赠金及免费层），已自动启用 0–1000 归一化坐标。"
            return ("Google Gemini 官方直连 · \(title)", "\(effortFooter)\n\(base)")
        default:
            return (modelID, effortFooter)
        }
    }

    @ViewBuilder private func reasoningEffortRow(for choice: ActionChoice, state: ReasoningEffortPickerState) -> some View {
        if state.isSupported {
            let effort = Binding<String?>(
                get: { catalog.effortPickerState(for: choice, namespace: namespace).selectedTag },
                set: { catalog.setEffort($0, for: choice, namespace: namespace) }
            )
            Picker(selection: effort) {
                ForEach(state.presetOptions) { option in
                    Text(option.title).tag(option.tag)
                }
                Divider()
                ForEach(state.levelOptions) { option in
                    Text(option.title).tag(option.tag)
                }
            } label: {
                Label("推理深度", systemImage: "brain")
            }
            .pickerStyle(.menu)
            .id("\(namespace)|\(choice.rawValue)|\(state.allOptions.map(\.id).joined(separator: ","))")
            .accessibilityIdentifier("action-effort")
        } else {
            LabeledContent {
                Text("该模型不支持调节")
                    .foregroundStyle(.secondary)
            } label: {
                Label("推理深度", systemImage: "brain")
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("action-effort-unsupported")
        }
    }

    @ViewBuilder private func directPreferences(for choice: ActionChoice) -> some View {
        let effortState = catalog.effortPickerState(for: choice, namespace: namespace)
        let meta = directMeta(for: choice, effortFooter: effortState.footerText)

        Section {
            reasoningEffortRow(for: choice, state: effortState)
        } header: {
            Text(meta.header)
        } footer: {
            Text(meta.footer)
        }
    }

    @ViewBuilder private func openRouterPreferences(for choice: ActionChoice, catalog: ActionCatalog) -> some View {
        @Bindable var catalog = catalog
        let model = catalog.model(choice.primaryID)
        let provider = catalog.provider(for: choice, namespace: namespace)
        let effortState = catalog.effortPickerState(for: choice, namespace: namespace)
        Section {
            if provider == nil {
                Picker(selection: $catalog.routing) {
                    ForEach(OpenRouterRouting.allCases, id: \.self) { route in
                        Text(route.title).tag(route)
                    }
                } label: {
                    Label("路由策略", systemImage: "arrow.triangle.branch")
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("action-routing")
            }
            NavigationLink {
                ProviderPicker(catalog: catalog, choice: choice, namespace: namespace)
            } label: {
                LabeledContent {
                    Text(provider ?? "自动").lineLimit(1)
                } label: {
                    Label("服务商", systemImage: "server.rack")
                }
            }
            .accessibilityIdentifier("action-provider")
            reasoningEffortRow(for: choice, state: effortState)
        } header: {
            Text(choice == .automatic ? "自动 · \(model.name)" : model.name)
        } footer: {
            Text(openRouterFooter(effortFooter: effortState.footerText, model: model, provider: provider))
        }
    }

    private func openRouterFooter(effortFooter: String, model: CatalogModel, provider: String?) -> String {
        var lines: [String] = [effortFooter]
        if provider != nil {
            lines.append("已固定此服务商，将覆盖路由策略。选择“使用路由偏好”可恢复默认。")
        } else if catalog.routing == .ultrafast {
            lines.append("极速通道费用可能更高；不可用时将自动回退至优先节点和标准节点。")
        } else if catalog.routing == .recommended {
            lines.append(recommendation(for: model.id))
        }
        return lines.joined(separator: "\n")
    }

    private func recommendation(for id: String) -> String {
        switch ActionPreset(rawValue: id) {
        case .deepSeek: "优先尝试 Modal Fast、Fireworks Ultrafast，其次 Particle Fast，高速通道费用可能更高。"
        case .terra: "优先尝试 OpenAI Fast，再回退标准节点，可能适用优先费率。"
        default: "优先选择响应延迟最低的节点。"
        }
    }

    @ViewBuilder private var modelSections: some View {
        let favorites = catalog.favorites.map(catalog.model)
        let recommended = ActionPreset.allCases.map { catalog.model($0.rawValue) }
            .filter { !catalog.favorites.contains($0.id) }
        let other = catalog.models.filter {
            ActionPreset(rawValue: $0.id) == nil && !catalog.favorites.contains($0.id)
        }
        if searching {
            let matchingChatGPT: [ChatGPTModel] = {
                let live = catalog.chatGPTModels
                let source = live.isEmpty
                    ? [OpenAIActionPreset.gpt6Luna, .gpt61Terra, .gpt62Sol, .gpt63Astra].map {
                        ChatGPTModel(id: $0.rawValue, name: $0.title)
                    }
                    : live
                return source.filter {
                    "\($0.id) \($0.name) chatgpt openai plus pro".localizedCaseInsensitiveContains(query)
                }
            }()
            let matchingOpenAI = OpenAIActionPreset.allCases.filter {
                "\($0.rawValue) \($0.title) openai gpt".localizedCaseInsensitiveContains(query)
            }
            let matchingGemini = GeminiActionPreset.allCases.filter {
                "\($0.rawValue) \($0.title) google gemini ultra".localizedCaseInsensitiveContains(query)
            }
            let results = (favorites + recommended + other).filter { $0.matches(query) }
            if results.isEmpty && matchingChatGPT.isEmpty && matchingOpenAI.isEmpty && matchingGemini.isEmpty && !catalog.loading {
                ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
            } else {
                if !matchingChatGPT.isEmpty {
                    chatGPTSearchSection(models: matchingChatGPT)
                }
                if !matchingGemini.isEmpty {
                    geminiDirectSection(presets: matchingGemini)
                }
                if !matchingOpenAI.isEmpty {
                    directSection("OpenAI 官方 API 直连", presets: matchingOpenAI, isChatGPT: false)
                }
                section("OpenRouter 搜索结果 · 美元 / 百万 Token", models: results)
            }
        } else {
            chatGPTDirectSection
            geminiDirectSection(presets: GeminiActionPreset.allCases)
            directSection("OpenAI 官方 API 直连（GPT）",
                          presets: OpenAIActionPreset.allCases,
                          isChatGPT: false)
            section("OpenRouter · 收藏", models: favorites)
            section("OpenRouter · 推荐", models: recommended)
            section("OpenRouter · 全部视觉模型", models: other)
        }
        if catalog.loading {
            HStack {
                ProgressView()
                Text("正在更新 OpenRouter 模型列表…").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func chatGPTSearchSection(models: [ChatGPTModel]) -> some View {
        Section {
            ForEach(models) { item in
                let choice = ActionChoice.chatGPT(item.id)
                let selected = selectedChoice == choice
                Button { choose(choice) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).font(.body.weight(.medium))
                            HStack(spacing: 6) {
                                Text(item.id)
                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text("订阅额度")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(.green.opacity(0.14), in: Capsule())
                            }
                        }
                        Spacer(minLength: 8)
                        if selected { checkmark }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chatgpt-\(item.id)")
            }
        } header: {
            HStack {
                Text("ChatGPT 官方订阅直连（Plus / Pro）")
                Spacer()
                Text("\(models.count)").monospacedDigit()
            }
        }
    }

    @ViewBuilder private var chatGPTDirectSection: some View {
        let liveModels = catalog.chatGPTModels
        let fallbackPresets: [OpenAIActionPreset] = [.gpt6Luna, .gpt61Terra, .gpt62Sol, .gpt63Astra]
        let count = liveModels.isEmpty ? fallbackPresets.count : liveModels.count
        Section {
            if !liveModels.isEmpty {
                ForEach(liveModels) { item in
                    let choice = ActionChoice.chatGPT(item.id)
                    let selected = selectedChoice == choice
                    Button { choose(choice) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name).font(.body.weight(.medium))
                                HStack(spacing: 6) {
                                    Text(item.id)
                                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text("订阅额度")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(.green.opacity(0.14), in: Capsule())
                                }
                            }
                            Spacer(minLength: 8)
                            if selected { checkmark }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chatgpt-\(item.id)")
                }
            } else {
                ForEach(fallbackPresets, id: \.self) { preset in
                    let choice = ActionChoice.chatGPT(preset.rawValue)
                    let selected = selectedChoice == choice
                    Button { choose(choice) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(preset.title).font(.body.weight(.medium))
                                HStack(spacing: 6) {
                                    Text(preset.rawValue)
                                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text("订阅额度")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(.green.opacity(0.14), in: Capsule())
                                }
                            }
                            Spacer(minLength: 8)
                            if selected { checkmark }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chatgpt-\(preset.rawValue)")
                }
            }
            if loadingChatGPTModels {
                HStack {
                    ProgressView()
                    Text("正在拉取 ChatGPT 订阅可用模型…").font(.caption).foregroundStyle(.secondary)
                }
            }
            Button {
                customChannel = .chatGPT
                customModelID = ""
                showingCustomInput = true
            } label: {
                Label("输入其他官方模型 ID…", systemImage: "plus.circle")
                    .font(.subheadline)
            }
        } header: {
            HStack {
                Text("ChatGPT 官方订阅直连（Plus / Pro）")
                Spacer()
                Text("\(count)").monospacedDigit()
            }
        }
    }

    private func refreshChatGPTModels() async {
        guard ChatGPTAuth.isSignedIn, !loadingChatGPTModels else { return }
        loadingChatGPTModels = true
        defer { loadingChatGPTModels = false }
        if let fetched = try? await ChatGPTAuth.shared.fetchModels(), !fetched.isEmpty {
            catalog.updateChatGPTModels(fetched)
        }
    }

    @ViewBuilder private func geminiDirectSection(presets: [GeminiActionPreset]) -> some View {
        Section {
            ForEach(presets, id: \.self) { preset in
                let choice = ActionChoice.gemini(preset.rawValue)
                let selected = selectedChoice == choice
                Button { choose(choice) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(preset.title).font(.body.weight(.medium))
                            Text("\(preset.rawValue)  ·  输入 \(preset.inputPriceUSD)  /  输出 \(preset.outputPriceUSD)\(preset.supportsFreeTier ? " · 免费档可用" : "")")
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selected { checkmark }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("gemini-\(preset.rawValue)")
            }
            Button {
                customChannel = .gemini
                customModelID = ""
                showingCustomInput = true
            } label: {
                Label("输入其他 Gemini 模型 ID…", systemImage: "plus.circle")
                    .font(.subheadline)
            }
        } header: {
            HStack {
                Text("Google Gemini 官方直连（AI Studio / Ultra 赠金）")
                Spacer()
                Text("\(presets.count)").monospacedDigit()
            }
        }
    }

    @ViewBuilder private func directSection(_ title: String, presets: [OpenAIActionPreset], isChatGPT: Bool) -> some View {
        Section {
            ForEach(presets, id: \.self) { preset in
                let choice: ActionChoice = isChatGPT ? .chatGPT(preset.rawValue) : .openAI(preset.rawValue)
                let selected = selectedChoice == choice
                Button { choose(choice) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(preset.title).font(.body.weight(.medium))
                            Text(isChatGPT
                                 ? "\(preset.rawValue)  ·  消耗 ChatGPT 订阅额度"
                                 : "\(preset.rawValue)  ·  输入 \(preset.inputPriceUSD)  /  输出 \(preset.outputPriceUSD)")
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selected { checkmark }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(isChatGPT ? "chatgpt" : "openai")-\(preset.rawValue)")
            }
            Button {
                customChannel = isChatGPT ? .chatGPT : .openAI
                customModelID = ""
                showingCustomInput = true
            } label: {
                Label("输入其他官方模型 ID…", systemImage: "plus.circle")
                    .font(.subheadline)
            }
        } header: {
            HStack {
                Text(title)
                Spacer()
                Text("\(presets.count)").monospacedDigit()
            }
        }
    }

    @ViewBuilder private func section(_ title: String, models: [CatalogModel]) -> some View {
        if !models.isEmpty {
            Section {
                ForEach(models) { model in
                    row(model)
                }
            } header: {
                HStack {
                    Text(title)
                    Spacer()
                    Text("\(models.count)").monospacedDigit()
                }
            }
        }
    }

    private func row(_ model: CatalogModel) -> some View {
        let pinned = catalog.favorites.contains(model.id)
        let selected = selectedChoice == .model(model.id)
        return HStack(spacing: 0) {
            Button { choose(.model(model.id)) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.name).font(.body.weight(.medium))
                        Text("\(model.provider)  ·  输入 \(L10n.displayPrice(model.inputPrice))  /  输出 \(L10n.displayPrice(model.outputPrice))")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selected { checkmark }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("model-\(model.id)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button {
                withAnimation { catalog.toggleFavorite(model.id) }
            } label: {
                Image(systemName: pinned ? "star.fill" : "star")
                    .foregroundStyle(pinned ? Color.yellow : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(pinned ? "取消收藏" : "收藏") \(model.name)")
            .accessibilityIdentifier("pin-\(model.id)")
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 9, leading: 18, bottom: 9, trailing: 5))
    }

    private var checkmark: some View {
        Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
    }

    private func choose(_ choice: ActionChoice) {
        guard session.canConfigure else { return }
        if let selection {
            selection.wrappedValue = choice
        } else {
            session.actionChoice = choice
        }
        dismiss()
    }
}
