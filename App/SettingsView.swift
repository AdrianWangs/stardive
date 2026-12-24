import ActionModels
import AgentLoop
import SwiftUI
import UIKit
import UserNotifications

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionController
    @AppStorage("stardive.appearance") private var appearanceRaw = AppAppearance.system.rawValue
    @State private var showingCountdownWarning = false
    @State private var showingActionsPicker = false
    @State private var showingPlannerPicker = false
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
                    Label("令牌与密钥仅保存在本机钥匙串，不经过任何中转服务器。", systemImage: "lock.fill")
                }

                Section {
                    Toggle(isOn: $session.dualModelEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("双模型分工")
                            Text("强推理规划大脑 + 极速执行小脑")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("dual-model-enabled")

                    if session.dualModelEnabled {
                        Button {
                            showingPlannerPicker = true
                        } label: {
                            modelRowLabel(
                                title: "规划大脑",
                                icon: "brain",
                                value: choiceTitle(session.plannerChoice),
                                effort: session.actionCatalog.effortPickerState(for: session.plannerChoice, namespace: "planner").compactSummary
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings-planner-model")
                    }

                    Button {
                        showingActionsPicker = true
                    } label: {
                        modelRowLabel(
                            title: session.dualModelEnabled ? "日常执行" : "操作模型",
                            icon: session.dualModelEnabled ? "bolt.fill" : "cpu",
                            value: choiceTitle(session.actionChoice),
                            effort: session.actionCatalog.effortPickerState(for: session.actionChoice).compactSummary
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings-action-model")

                    Picker(selection: $session.voiceChoice) {
                        VoiceChoiceMenuOptions()
                    } label: {
                        Label("语音输入", systemImage: "waveform")
                    }
                    .accessibilityIdentifier("settings-voice-model")
                } header: {
                    Text("模型配置")
                } footer: {
                    Text(session.dualModelEnabled
                         ? "复杂规划、卡死救场与汇总自动走「规划大脑」，常规点击和打字由「日常执行」快速接力。"
                         : "点击行可切换服务商、具体模型与推理深度；语音输入与操作模型相互独立。")
                }

                Section {
                    NavigationLink {
                        UserContextEditorView()
                    } label: {
                        HStack(spacing: 12) {
                            settingsIcon("person.text.rectangle.fill", color: .blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("我的上下文与偏好")
                                    .lineLimit(1)
                                Text(userContextSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            if !session.userContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("已配置")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                                    .fixedSize()
                            } else {
                                Text("填写")
                                    .font(.subheadline)
                                    .foregroundStyle(.tint)
                                    .fixedSize()
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .accessibilityIdentifier("user-context")

                    NavigationLink {
                        SkillsView(store: session.skillStore)
                    } label: {
                        HStack(spacing: 12) {
                            settingsIcon("wand.and.stars", color: .purple)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("技能库")
                                    .lineLimit(1)
                                Text("查看、启停或删除本地快捷技能")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text("\(session.skillStore.skills.count) 个")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .fixedSize()
                        }
                        .padding(.vertical, 2)
                    }
                    .accessibilityIdentifier("saved-skills")
                } header: {
                    Text("个人上下文与技能")
                } footer: {
                    Text("保存常用地址、口味、预算与个人规则，每次任务自动生效；高频流程可沉淀为技能零延迟复现。")
                }

                Section {
                    Picker("执行中说话", selection: $session.speechDuringTaskMode) {
                        ForEach(SessionController.SpeechDuringTaskMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("speech-during-task-mode")

                    Toggle(isOn: $session.earlyStartWhileSpeaking) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("说话中途提前启动")
                            Text("说到一半先打开目标 App 并准备下一步")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("early-start-while-speaking")

                    Picker("单次步骤上限", selection: $session.stepLimit) {
                        ForEach(SessionController.StepLimitOption.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .accessibilityIdentifier("step-limit")

                    Picker("屏幕感知模式", selection: $session.visionPolicy) {
                        Text("智能按需看图（推荐）").tag(VisionPolicy.onDemand)
                        Text("始终发送截图").tag(VisionPolicy.always)
                        Text("纯控件树（极速省流）").tag(VisionPolicy.textOnly)
                    }
                    .accessibilityIdentifier("vision-policy")

                    Toggle(isOn: $session.autoMuteWhileActing) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("执行期自动静音")
                            Text("干活时暂停收音，完成后自动恢复")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("auto-mute-while-acting")

                    Toggle(isOn: $session.voiceProcessingEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("硬件降噪与回声消除（实验性）")
                            Text("默认关闭保稳定；开启后遇路由冲突会自动回退")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("voice-processing-enabled")
                } header: {
                    Text("交互与流畅度")
                } footer: {
                    Text(visionPolicyFooter)
                }

                Section {
                    Picker("AI 回复提醒", selection: $session.replyAlertMode) {
                        ForEach(ReplyAlertMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("reply-alert-mode")

                    Picker("语音播报（TTS）", selection: $session.ttsMode) {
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
                                    .fixedSize()
                            }
                        }
                    }
                } header: {
                    Text("回复提醒与语音播报")
                } footer: {
                    Text(session.ttsMode == .off ? session.replyAlertMode.footer : session.ttsMode.footer)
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
                    Picker("高风险确认方式", selection: Binding(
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
                        Text("开启后，Siri Auto 将立即执行最终支付、提交订单、发送消息、发帖或删除等不可逆操作，不会暂停审批或倒计时。")
                    }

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
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                    .accessibilityIdentifier("clear-session-memory")
                } header: {
                    Text("安全与记忆")
                } footer: {
                    Text(session.riskConfirmationPreference.footer)
                }

                Section {
                    Picker("外观主题", selection: $appearanceRaw) {
                        ForEach(AppAppearance.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    .accessibilityIdentifier("app-appearance")

                    Toggle("语音会话期间保持屏幕常亮", isOn: $session.keepScreenAwake)
                        .accessibilityIdentifier("keep-screen-awake")
                } header: {
                    Text("外观与显示")
                } footer: {
                    Text("在 Siri Auto 前台语音会话期间保持不息屏，停止后自动恢复系统设定。")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("系统设置 → 操作按钮 → 快捷指令 → Siri Auto", systemImage: "button.vertical.left.press")
                            .font(.subheadline.weight(.medium))
                        Text("绑定「后台开关 Siri Auto 语音控制」后，在任意 App 或锁屏按下侧边键即可直接在后台开启/关闭语音聆听与灵动岛，无需跳回主界面；也可绑定「发送文字指令」或「静音/恢复麦克风」。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("侧边操作按钮（Action Button）")
                }

                Section("诊断信息") {
                    NavigationLink("最近点击记录") { RecentTapsView() }
                        .accessibilityIdentifier("recent-taps")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark") { dismiss() }
                        .accessibilityIdentifier("settings-done")
                }
            }
            .sheet(isPresented: $showingActionsPicker) {
                ActionModelPicker(
                    catalog: session.actionCatalog,
                    selection: $session.actionChoice,
                    title: session.dualModelEnabled ? "日常执行（Fast Actor）" : "操作模型",
                    namespace: ""
                )
            }
            .sheet(isPresented: $showingPlannerPicker) {
                ActionModelPicker(
                    catalog: session.actionCatalog,
                    selection: $session.plannerChoice,
                    title: "规划大脑（Planner）",
                    namespace: "planner"
                )
            }
        }
    }

    private func modelRowLabel(title: String, icon: String, value: String, effort: String?) -> some View {
        HStack(spacing: 10) {
            Label(title, systemImage: icon)
                .foregroundStyle(.primary)
                .fixedSize()
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let effort {
                    Text(effort)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    private func choiceTitle(_ choice: ActionChoice) -> String {
        switch choice {
        case .automatic: "自动"
        case .model(let id): session.actionCatalog.model(id).name
        case .openAI(let id): "OpenAI · \(OpenAIActionPreset(rawValue: id)?.title ?? id)"
        case .chatGPT(let id):
            "ChatGPT · \(session.actionCatalog.chatGPTModel(id)?.name ?? OpenAIActionPreset(rawValue: id)?.title ?? id)"
        case .gemini(let id): "Gemini · \(GeminiActionPreset(rawValue: id)?.title ?? id)"
        }
    }

    private var visionPolicyFooter: String {
        switch session.visionPolicy {
        case .onDemand:
            "智能按需看图：常规页面仅传精简控件树（更快更省），遇到 H5、无标签图标或点空时自动补发截图。"
        case .always:
            "始终发送截图：每步均附带截图，适合图片密集型页面。"
        case .textOnly:
            "纯控件树：仅在页面无控件时才发图，延迟最低。"
        }
    }

    private var userContextSubtitle: String {
        let trimmed = session.userContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "地址、口味忌口、预算与点单习惯" }
        return trimmed.replacingOccurrences(of: "\n", with: " · ")
    }
}

private func settingsIcon(_ systemName: String, color: Color) -> some View {
    Image(systemName: systemName)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white)
        .frame(width: 30, height: 30)
        .background(color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                Text("仅保存在本机，每次执行任务时自动提供给 AI。请勿填写银行卡密码或支付密码。")
            }

            Section("一键填入常用模板") {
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
        .navigationBarTitleDisplayMode(.inline)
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
                ContentUnavailableView("暂无点击记录", systemImage: "hand.tap")
            } else {
                Section {
                    ForEach(taps.indices, id: \.self) { index in
                        Text(taps[index])
                            .font(.footnote.monospacedDigit())
                    }
                } footer: {
                    Text("按时间倒序保留最近 20 条点击目标、坐标与画面延迟，退出后自动清空。")
                }
                Button("清空点击记录", role: .destructive) {
                    session.clearTaps()
                    taps = []
                }
            }
        }
        .navigationTitle("最近点击记录")
        .navigationBarTitleDisplayMode(.inline)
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
                settingsIcon("person.badge.key.fill", color: .green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ChatGPT 官方订阅")
                        .lineLimit(1)
                    Text(authSession?.email ?? "使用 Plus / Pro 订阅额度直连")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if authSession != nil {
                    Text("已登录")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                        .fixedSize()
                } else {
                    Text("登录")
                        .font(.subheadline)
                        .foregroundStyle(.tint)
                        .fixedSize()
                }
            }
            .padding(.vertical, 2)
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
                Text("通过 OpenAI 官方 OAuth 2.0 + PKCE 登录，可使用 ChatGPT Plus / Pro 订阅共享额度直连 Responses API。")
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
        .navigationBarTitleDisplayMode(.inline)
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
        case .openAI: "GPT 官方操作与实时语音"
        case .gemini: "AI Studio 免费 Key / Ultra 赠金"
        case .soniox: "可选，超低延迟实时语音转写"
        }
    }

    var body: some View {
        NavigationLink {
            KeyEditor(provider: provider, saved: $saved)
        } label: {
            HStack(spacing: 12) {
                settingsIcon(iconName, color: iconColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.rawValue)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if saved {
                    Text("已保存")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                        .fixedSize()
                } else {
                    Text("添加")
                        .font(.subheadline)
                        .foregroundStyle(.tint)
                        .fixedSize()
                }
            }
            .padding(.vertical, 2)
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
            return "使用 OpenAI 官方 API 密钥直连 api.openai.com，支持 GPT 视觉操作（Responses API）与实时语音。"
        case .gemini:
            return "使用 Google AI Studio 官方 API 密钥直连 Gemini 视觉操作与 Gemini Live 实时语音（Ultra 会员可领每月赠金）。"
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
                Text(replacing ? "在保存新密钥前，原密钥会继续生效。" : providerFooter)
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
                    Text("留空即直连 OpenAI 官方接口；也可填入兼容 OpenAI 的网关地址。")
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
                Text("仅向 \(provider.rawValue) 验证密钥是否有效，不会发送音频或截图。")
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
        .navigationBarTitleDisplayMode(.inline)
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
