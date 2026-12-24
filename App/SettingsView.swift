import AgentLoop
import SwiftUI
import UIKit
import UserNotifications

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionController
    @State private var showingCountdownWarning = false
    @State private var memoryClearedFeedback = false
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ChatGPTRow()
                    ForEach(KeyProvider.allCases, id: \.self) { provider in
                        ProviderRow(provider: provider)
                    }
                } header: {
                    Text("官方账号与 API 密钥")
                } footer: {
                    Label("登录令牌与 API 密钥均安全保存在本机钥匙串中。", systemImage: "lock.fill")
                }

                Section {
                    Toggle("启用双模型分工（大脑规划 + 小脑执行）", isOn: $session.dualModelEnabled)
                        .accessibilityIdentifier("dual-model-enabled")
                    ModelPickers()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                } header: {
                    Text("模型配置")
                } footer: {
                    Text(session.dualModelEnabled
                         ? "已开启双模型分工：复杂多步首轮规划、卡死救场、脚本异常接管与跨页汇总自动走「规划大脑（Planner）」，常规点击/翻页/打字由「日常执行（Fast Actor）」极速接力；两者拥有独立的模型与推理深度配置。"
                         : "默认使用单一操作模型；开启上方开关后可分别指定强推理规划模型与极速执行模型。")
                }

                Section {
                    NavigationLink {
                        UserContextEditorView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.text.rectangle.fill")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Color.blue, in: .rect(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("我的上下文与偏好")
                                Text(userContextSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if !session.userContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Label("已配置", systemImage: "checkmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.green)
                            } else {
                                Text("填写").foregroundStyle(.tint)
                            }
                        }
                        .padding(.vertical, 5)
                    }
                    .accessibilityIdentifier("user-context")
                    NavigationLink {
                        SkillsView(store: session.skillStore)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "wand.and.stars")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Color.purple, in: .rect(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("技能库")
                                Text("管理已保存的本地快捷技能（只读查看 / 开关 / 删除）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text("\(session.skillStore.skills.count) 个")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5)
                    }
                    .accessibilityIdentifier("saved-skills")
                } header: {
                    Text("AI 个人上下文与技能")
                } footer: {
                    Text("填写常用地址、饮食口味、预算、常用 App 或固定操作规则，每次决策都会提供给 AI；高频流程也可沉淀至技能库零延迟本地复现。")
                }

                Section {
                    Picker("执行中说话", selection: $session.speechDuringTaskMode) {
                        ForEach(SessionController.SpeechDuringTaskMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("speech-during-task-mode")
                    if session.speechDuringTaskMode == .interruptAlways {
                        Toggle("说话中途提前启动", isOn: $session.earlyStartWhileSpeaking)
                            .accessibilityIdentifier("early-start-while-speaking")
                    }
                    Picker("单次步骤上限", selection: $session.stepLimit) {
                        ForEach(SessionController.StepLimitOption.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .accessibilityIdentifier("step-limit")
                    Picker("屏幕感知模式", selection: $session.visionPolicy) {
                        Text("智能按需看图（极速推荐）").tag(VisionPolicy.onDemand)
                        Text("始终发送截图（最稳）").tag(VisionPolicy.always)
                        Text("纯控件树（最省最快）").tag(VisionPolicy.textOnly)
                    }
                    .accessibilityIdentifier("vision-policy")
                    Toggle("任务执行期间自动静音，完成后恢复收音", isOn: $session.autoMuteWhileActing)
                        .accessibilityIdentifier("auto-mute-while-acting")
                    Toggle("硬件人声降噪与回声消除", isOn: $session.voiceProcessingEnabled)
                        .accessibilityIdentifier("voice-processing-enabled")
                } header: {
                    Text("交互与流畅度")
                } footer: {
                    Text(session.speechDuringTaskMode.footer + "\n" + visionPolicyFooter + "\n开启执行期自动静音后，AI 执行操作时会自动暂停语音识别流以防环境杂音打断并节省识别计费，完成后自动恢复；执行中也可随时在灵动岛手动切换静音。\n硬件人声降噪与回声消除默认开启，通过 iOS 硬件语音处理（VoiceProcessingIO）几乎零延迟过滤环境杂音与本机外放视频/播客回声（下次启动或切麦时生效）。")
                }

                Section {
                    Picker("AI 回复提醒", selection: $session.replyAlertMode) {
                        ForEach(ReplyAlertMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("reply-alert-mode")
                    Picker("语音播报 AI 回复（TTS）", selection: $session.ttsMode) {
                        ForEach(TTSMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("tts-mode")
                    if session.ttsMode != .off {
                        Picker("播报语速", selection: $session.ttsRatePreset) {
                            ForEach(TTSRatePreset.allCases) { preset in
                                Text(preset.title).tag(preset)
                            }
                        }
                        .accessibilityIdentifier("tts-rate")
                    }
                    if session.replyAlertMode.postsNotificationBanner, notificationStatus == .denied {
                        HStack(spacing: 8) {
                            Image(systemName: "bell.slash.fill")
                                .foregroundStyle(.orange)
                            Text("系统通知权限已关闭，无法显示顶部横幅。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                Link("去开启", destination: url)
                                    .font(.caption.weight(.semibold))
                            }
                        }
                    }
                } header: {
                    Text("AI 回复展示与语音播报")
                } footer: {
                    Text(session.replyAlertMode.footer + "\n" + session.ttsMode.footer)
                }
                .task {
                    notificationStatus = await ReplyNotifier.shared.authorizationStatus()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    Task {
                        notificationStatus = await ReplyNotifier.shared.authorizationStatus()
                    }
                }
                .onChange(of: session.replyAlertMode) { _, mode in
                    guard mode.postsNotificationBanner else { return }
                    Task {
                        _ = await ReplyNotifier.shared.requestAuthorizationIfNeeded()
                        notificationStatus = await ReplyNotifier.shared.authorizationStatus()
                    }
                }

                Section {
                    Button {
                        Task {
                            await session.clearMemory()
                            memoryClearedFeedback = true
                        }
                    } label: {
                        HStack {
                            Label("清空会话记忆", systemImage: "trash")
                                .foregroundStyle(.red)
                            Spacer()
                            if memoryClearedFeedback {
                                Label("已清空", systemImage: "checkmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                    .accessibilityIdentifier("clear-session-memory")
                } footer: {
                    Text("后台模型会自动保留更长的多轮操作上下文，并在过长时自动压缩历史摘要；说“清除记忆”或点上方按钮可随时重置。")
                }

                Section {
                    Picker("高风险操作确认方式", selection: Binding(
                        get: { session.riskConfirmationPreference },
                        set: { next in
                            if next == .skip {
                                showingCountdownWarning = true
                            } else {
                                session.riskConfirmationPreference = next
                                if next == .manualApproval {
                                    Task {
                                        _ = await ReplyNotifier.shared.requestAuthorizationIfNeeded()
                                        notificationStatus = await ReplyNotifier.shared.authorizationStatus()
                                    }
                                }
                            }
                        }
                    )) {
                        ForEach(SessionController.RiskConfirmationPreference.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .accessibilityIdentifier("risk-confirmation-mode")
                    .alert("确认跳过高风险操作确认？", isPresented: $showingCountdownWarning) {
                        Button("取消", role: .cancel) {}
                        Button("跳过确认", role: .destructive) {
                            session.riskConfirmationPreference = .skip
                        }
                    } message: {
                        Text("开启后，Siri Auto 将立即执行最终支付、提交订单、发送消息、发帖或删除等不可逆操作，不会暂停等待审批或倒计时。此选项会保持开启，直到你手动改回。")
                    }
                } header: {
                    Text("安全设置")
                } footer: {
                    Text(session.riskConfirmationPreference.footer)
                }

                Section {
                    Toggle("语音操控时屏幕常亮", isOn: $session.keepScreenAwake)
                        .accessibilityIdentifier("keep-screen-awake")
                } header: {
                    Text("屏幕显示")
                } footer: {
                    Text("开启后，在 Siri Auto 前台进行语音会话期间将保持屏幕常亮，停止会话后自动恢复。切换到其他 App 后，系统会遵循该 App 或系统“自动锁定”设置。")
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("系统设置 → 操作按钮 → 快捷指令 → Siri Auto", systemImage: "button.vertical.left.press")
                            .font(.subheadline.weight(.medium))
                        Text("• 「启动 / 停止 Siri Auto 语音控制」：侧边键一键开关语音操控\n• 「向 Siri Auto 发送文字指令」：在任意 App 按下直接弹出系统文字框，输入后后台自动执行（免开麦、免切回主 App）\n• 「静音 / 恢复 Siri Auto 麦克风」：快速切换安静干活模式")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("侧边操作按钮（Action Button）")
                }

                Section("诊断信息") {
                    NavigationLink("最近点击记录") { RecentTapsView() }
                        .accessibilityIdentifier("recent-taps")
                }
            }
        .navigationTitle("设置")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成", systemImage: "checkmark") { dismiss() }
                    .accessibilityIdentifier("settings-done")
            }
        }
        }
    }

    private var visionPolicyFooter: String {
        switch session.visionPolicy {
        case .onDemand:
            "智能按需看图：控件树完整时仅发纯文本给 AI（提速 30%~60% 且大幅省费）；遇到 H5 网页、无标签图标或点空时自动补发截图。"
        case .always:
            "始终发送截图：每一步都附带画面截图，适合视觉/图片密集场景。"
        case .textOnly:
            "纯控件树：仅在页面无控件时才发图，速度最快、消耗最低。"
        }
    }

    private var userContextSubtitle: String {
        let trimmed = session.userContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "地址、口味忌口、预算与点单习惯（选填）" }
        return trimmed.replacingOccurrences(of: "\n", with: " · ")
    }
}

private struct UserContextEditorView: View {
    @EnvironmentObject private var session: SessionController

    private static let deliveryTemplate = """
    常用地址：默认使用当前已选收货地址（若需区分，公司/家按我口头说的选）
    口味偏好：微辣，不吃香菜和葱，少油
    外卖习惯：点外卖默认优先打开美团；直接帮我搜索、挑评分高的店、选好菜品加入购物车并一路进到结算页，最后提交支付前停下向我确认。
    """

    private static let generalTemplate = """
    常用习惯：
    - 点外卖优先美团，打车优先滴滴，网购优先淘宝/京东
    - 能自己一步步操作的尽量直接帮我做到确认页，不要只回复文字步骤
    - 涉及发送消息、提交订单、付款、删除前先确认
    """

    var body: some View {
        Form {
            Section {
                TextEditor(text: $session.userContext)
                    .frame(minHeight: 190)
                    .accessibilityIdentifier("user-context-editor")
            } header: {
                Text("背景信息与操作偏好")
            } footer: {
                Text("仅保存在你的 iPhone 本机，每次执行任务时会作为“User profile & preferences”注入给 AI。请勿在此填写银行卡密码或支付密码。")
            }

            Section("一键填入常用模板（可再自行修改）") {
                Button {
                    applyTemplate(Self.deliveryTemplate)
                } label: {
                    Label("填入「外卖点单」模板", systemImage: "takeoutbag.and.cup.and.straw")
                }
                Button {
                    applyTemplate(Self.generalTemplate)
                } label: {
                    Label("填入「通用生活助手」模板", systemImage: "sparkles")
                }
                if !session.userContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("清空上下文", role: .destructive) {
                        session.userContext = ""
                    }
                }
            }
        }
        .navigationTitle("我的上下文与偏好")
    }

    private func applyTemplate(_ template: String) {
        let current = session.userContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty {
            session.userContext = template
        } else {
            session.userContext = current + "\n\n" + template
        }
    }
}

private struct RecentTapsView: View {
    @EnvironmentObject private var session: SessionController
    @State private var taps: [String] = []

    var body: some View {
        List {
            if taps.isEmpty {
                Text("暂无最近点击记录").foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(taps.indices, id: \.self) { index in
                        Text(taps[index]).monospacedDigit()
                    }
                } footer: {
                    Text("按时间倒序排列。每条记录显示点击目标、屏幕坐标以及决策所用画面的延迟。最多在内存中保留 20 条，退出应用后自动清空。")
                }
                Button("清空点击记录", role: .destructive) {
                    session.clearTaps()
                    taps = []
                }
            }
        }
        .navigationTitle("最近点击记录")
        .onAppear { taps = session.recentTaps }
    }
}

private struct ChatGPTRow: View {
    @State private var authSession: ChatGPTSession?

    var body: some View {
        NavigationLink {
            ChatGPTAccountView(authSession: $authSession)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.badge.key.fill")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.green, in: .rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text("ChatGPT 官方订阅")
                    Text(authSession?.email ?? "使用 Plus / Pro 订阅额度直连")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if authSession != nil {
                    Label("已登录", systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                } else {
                    Text("登录").foregroundStyle(.tint)
                }
            }
            .padding(.vertical, 5)
        }
        .accessibilityIdentifier("provider-chatgpt")
        .onAppear { authSession = ChatGPTAuth.loadSession() }
    }
}

private struct ChatGPTAccountView: View {
    @Binding var authSession: ChatGPTSession?
    @EnvironmentObject private var session: SessionController
    @State private var signingIn = false
    @State private var testing = false
    @State private var checkResult: ChatGPTAuth.ConnectionCheck?
    @State private var errorMessage: String?
    @State private var confirmingSignOut = false

    var body: some View {
        Form {
            Section {
                if let current = authSession {
                    Label(current.email ?? "已通过官方 OAuth 登录", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    if current.hasPlanUsageScope {
                        Label("已授权 ChatGPT 订阅额度共享（Responses API）", systemImage: "sparkles")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Label("未授权订阅额度共享，请重新登录并勾选权限", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                    Button("重新授权登录") { startSignIn() }
                        .disabled(signingIn)
                } else {
                    Button {
                        startSignIn()
                    } label: {
                        HStack {
                            Label("使用 ChatGPT 账号登录", systemImage: "arrow.up.forward.app")
                            Spacer()
                            if signingIn { ProgressView() }
                        }
                    }
                    .disabled(signingIn)
                    .accessibilityIdentifier("chatgpt-signin")
                }
            } header: {
                Text("Sign in with ChatGPT")
            } footer: {
                Text("通过 OpenAI 官方 OAuth 2.0 + PKCE 登录（auth.openai.com），可使用 ChatGPT Plus / Pro 订阅共享额度直连官方 Responses API，App 不会获取你的密码或聊天记录。")
            }

            if authSession != nil {
                Section {
                    Button {
                        checkResult = nil
                        testing = true
                    } label: {
                        HStack {
                            Label("测试连接", systemImage: "network")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(testing)
                    if let checkResult {
                        Label(checkResult.message, systemImage: checkResult.accepted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(checkResult.accepted ? Color.green : Color.orange)
                            .font(.subheadline)
                    }
                }

                Section {
                    Button("退出 ChatGPT 登录", role: .destructive) { confirmingSignOut = true }
                }
            }
        }
        .navigationTitle("ChatGPT 官方订阅")
        .task(id: testing) {
            guard testing else { return }
            let result = await ChatGPTAuth.shared.testConnection()
            guard !Task.isCancelled else { return }
            if result.accepted, !result.models.isEmpty {
                session.actionCatalog.updateChatGPTModels(result.models)
            }
            checkResult = result
            testing = false
        }
        .alert("退出 ChatGPT 登录？", isPresented: $confirmingSignOut) {
            Button("退出", role: .destructive) {
                ChatGPTAuth.signOut()
                session.actionCatalog.reloadChatGPTModels()
                authSession = nil
                checkResult = nil
                session.settingsDidChange()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从本机钥匙串移除登录令牌，需要再次登录才能使用 ChatGPT 订阅直连。")
        }
        .alert("ChatGPT 登录", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func startSignIn() {
        signingIn = true
        errorMessage = nil
        checkResult = nil
        Task {
            do {
                let signed = try await ChatGPTAuth.shared.signIn()
                authSession = signed
                session.actionCatalog.reloadChatGPTModels()
                session.settingsDidChange()
            } catch ChatGPTAuth.Failure.cancelled {
                // User dismissed sheet.
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
            signingIn = false
        }
    }
}

private struct ProviderRow: View {
    let provider: KeyProvider
    @State private var saved = false

    private var iconName: String {
        switch provider {
        case .openRouter: "arrow.triangle.branch"
        case .openAI: "bolt.circle.fill"
        case .gemini: "sparkles"
        case .soniox: "waveform"
        }
    }

    private var iconColor: Color {
        switch provider {
        case .openRouter: .blue
        case .openAI: .teal
        case .gemini: .orange
        case .soniox: .indigo
        }
    }

    private var subtitle: String {
        switch provider {
        case .openRouter: "聚合 270+ 视觉与语音模型"
        case .openAI: "GPT 官方直连操作与语音（api.openai.com）"
        case .gemini: "Ultra 每月赠金 / AI Studio 免费 Key（含 Live 语音）"
        case .soniox: "可选，超低延迟实时语音转写"
        }
    }

    var body: some View {
        NavigationLink {
            KeyEditor(provider: provider, saved: $saved)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: iconName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(iconColor, in: .rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text(provider.rawValue)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if saved {
                    Label("已保存", systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                } else {
                    Text("添加").foregroundStyle(.tint)
                }
            }
            .padding(.vertical, 5)
        }
        .accessibilityIdentifier("provider-\(provider.account.rawValue)")
        .onAppear { saved = SecretStore.get(provider.account) != nil }
    }
}

private struct KeyEditor: View {
    let provider: KeyProvider
    @Binding var saved: Bool
    @EnvironmentObject private var session: SessionController
    @State private var draft = ""
    @State private var replacing = false
    @State private var confirmingRemoval = false
    @State private var testing = false
    @State private var result: KeyProvider.Check?
    @State private var storageError: String?
    @State private var baseURLDraft = KeyProvider.customOpenAIBaseURLString

    private var editing: Bool { !saved || replacing }
    private var input: String? { KeyProvider.cleaned(draft) }

    private var providerFooter: String {
        switch provider {
        case .openRouter:
            return "OpenRouter 负责驱动手机操作模型，也可用于语音转写。"
        case .openAI:
            return "使用 OpenAI 官方 API 密钥直连 api.openai.com，支持 GPT 视觉操作（Responses API）、实时语音与停顿转写，无中转延迟。"
        case .gemini:
            return "使用 Google AI Studio 官方 API 密钥直连 Gemini 视觉操作与 Gemini Live 实时语音。Google AI Ultra 会员可在 AI Studio 左侧领取每月 $40/$100 赠金免费抵扣。"
        case .soniox:
            return "Soniox 可在你说话的同时实时转写；未配置时，“自动”模式会使用 Apple 语音识别。"
        }
    }

    var body: some View {
        Form {
            Section {
                if editing {
                    HStack {
                        Image(systemName: "key.fill").foregroundStyle(.secondary)
                        SecureField(replacing ? "输入新的 API 密钥" : "粘贴 API 密钥", text: $draft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .privacySensitive()
                            .accessibilityIdentifier("key-input")
                            .onChange(of: draft) { resetFeedback() }
                    }
                    if !draft.isEmpty && input == nil {
                        Text("请输入单个密钥，且不要包含空格。").foregroundStyle(.red)
                    }
                    Button(replacing ? "保存替换" : "保存密钥", action: save)
                        .disabled(input == nil || result?.isRejected == true)
                        .accessibilityIdentifier("save-key")
                    if replacing {
                        Button("取消替换", role: .cancel) { finishEditing() }
                    }
                } else {
                    Label("已保存在钥匙串", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Button("替换密钥") {
                        resetFeedback()
                        replacing = true
                    }
                }
            } header: {
                Text("API 密钥")
            } footer: {
                if replacing {
                    Text("在保存新密钥前，原密钥会继续生效。")
                } else {
                    Text(providerFooter)
                }
            }

            if provider == .openAI {
                Section {
                    TextField("默认 https://api.openai.com/v1", text: $baseURLDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onChange(of: baseURLDraft) {
                            KeyProvider.customOpenAIBaseURLString = baseURLDraft
                            resetFeedback()
                        }
                    if !baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("恢复官方默认地址") {
                            baseURLDraft = ""
                            KeyProvider.customOpenAIBaseURLString = ""
                            resetFeedback()
                        }
                    }
                } header: {
                    Text("接口地址（选填）")
                } footer: {
                    Text("留空即直连 OpenAI 官方接口（https://api.openai.com/v1）；也可填入兼容 OpenAI 的企业网关或自建转发地址。")
                }
            }

            Section {
                Button {
                    resetFeedback()
                    testing = true
                } label: {
                    HStack {
                        Label("测试连接", systemImage: "network")
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                .disabled(editing && input == nil)
                .accessibilityIdentifier("test-key")
                if let result {
                    Label(result.message, systemImage: result == .accepted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(result == .accepted ? Color.green : Color.orange)
                        .font(.subheadline)
                }
            } footer: {
                Text("仅向 \(provider.rawValue) 验证密钥是否有效，不会发送任何音频或截图。")
            }

            Section {
                Link(destination: provider.dashboard) {
                    Label("前往 \(provider.rawValue) 获取 API 密钥", systemImage: "arrow.up.right.square")
                }
                if !editing {
                    Button("移除密钥", role: .destructive) { confirmingRemoval = true }
                        .accessibilityIdentifier("remove-key")
                }
            }
        }
        .disabled(testing)
        .navigationTitle(provider.rawValue)
        .task(id: testing) {
            guard testing else { return }
            guard let key = editing ? input : SecretStore.get(provider.account) else {
                storageError = "无法读取密钥，请重新打开设置后再试。"
                testing = false
                return
            }
            let check = await provider.check(key: key, baseURLOverride: provider == .openAI ? baseURLDraft : nil)
            guard !Task.isCancelled else { return }
            result = check
            testing = false
        }
        .alert("移除 \(provider.rawValue) 密钥？", isPresented: $confirmingRemoval) {
            Button("移除", role: .destructive) {
                guard session.canConfigure else { return }
                guard SecretStore.remove(provider.account) else {
                    storageError = "无法移除密钥，请重试。"
                    return
                }
                saved = false
                finishEditing()
                session.settingsDidChange()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作仅从本机删除该密钥，不会在 \(provider.rawValue) 后台将其吊销。")
        }
        .alert("钥匙串", isPresented: Binding(get: { storageError != nil }, set: { if !$0 { storageError = nil } })) {
            Button("好") {}
        } message: {
            Text(storageError ?? "")
        }
    }

    private func save() {
        guard session.canConfigure, let input else { return }
        guard SecretStore.set(input, for: provider.account) else {
            storageError = "无法保存密钥，请重试。"
            return
        }
        saved = true
        finishEditing()
        session.settingsDidChange()
    }

    private func finishEditing() {
        draft = ""
        replacing = false
        resetFeedback()
    }

    private func resetFeedback() {
        result = nil
        storageError = nil
    }
}
