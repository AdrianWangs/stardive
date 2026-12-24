import ActionModels
import SonioxSpeech
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var session: SessionController
    @State private var showingSettings = false
    @State private var showingSkills = false
    @State private var textCommand = ""
    @FocusState private var isTextCommandFocused: Bool

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("Siri Auto")
                    .font(.largeTitle.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .leading) {
                        Button("技能库", systemImage: "wand.and.stars") { showingSkills = true }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .controlSize(.large)
                            .accessibilityIdentifier("skills")
                            .padding(.leading, 20)
                    }
                    .overlay(alignment: .trailing) {
                        Button("设置", systemImage: "gearshape") { showingSettings = true }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .controlSize(.large)
                            .accessibilityIdentifier("settings")
                            .disabled(!session.canConfigure)
                            .padding(.trailing, 20)
                    }
                Text(session.isRunning || session.isStarting ? session.label : "点击“开始说话”或在下方直接输入文字指令。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 40)

            LevelBar(level: session.isRunning ? session.level : 0)
                .frame(height: 6)
                .padding(.horizontal, 48)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ModelPickers()
                        .disabled(!session.canConfigure)

                    ForEach(session.transcript) { entry in
                        if entry.role == .assistant {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("AI 回复", systemImage: "sparkles")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.mint)
                                Text(entry.text)
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(12)
                            .background(.mint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(entry.text)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if entry.reusableScript != nil {
                                    HStack {
                                        Spacer()
                                        if entry.savedSkillID != nil {
                                            Label("已存为技能", systemImage: "checkmark.circle.fill")
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(.green)
                                        } else {
                                            Button {
                                                session.saveSkillFromTranscript(entryID: entry.id)
                                            } label: {
                                                Label("存为技能", systemImage: "wand.and.stars")
                                                    .font(.caption.weight(.semibold))
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .accessibilityIdentifier("save-skill-button")
                                        }
                                    }
                                }
                            }
                            .padding(12)
                            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    if session.isRunning, !session.heard.isEmpty, session.heard != session.transcript.last?.text {
                        Text(session.heard)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollDismissesKeyboard(.interactively)

            if session.requiresManualApproval {
                VStack(alignment: .leading, spacing: 10) {
                    Label("高风险操作待审批", systemImage: "exclamationmark.shield.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(session.heard.isEmpty ? "请确认是否继续执行此不可逆操作。" : session.heard)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                    HStack(spacing: 10) {
                        Button {
                            Task { await session.approveConfirmation() }
                        } label: {
                            Label("确认执行", systemImage: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .accessibilityIdentifier("approve-risk-button")

                        Button(role: .destructive) {
                            Task { await session.cancelConfirmation() }
                        } label: {
                            Text("取消")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("cancel-risk-button")
                    }
                }
                .padding(14)
                .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 20)
            } else if session.needsHelp {
                VStack(alignment: .leading, spacing: 10) {
                    Label("需要你处理后继续", systemImage: "hand.raised.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.yellow)
                    Text(session.heard.isEmpty ? "请完成面容 ID / 验证码 / 登录后点击继续。" : session.heard)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                    HStack(spacing: 10) {
                        Button {
                            Task { await session.resumeFromHelp() }
                        } label: {
                            Label("已完成，继续执行", systemImage: "play.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .accessibilityIdentifier("resume-help-button")

                        Button(role: .destructive) {
                            Task { await session.stop() }
                        } label: {
                            Text("停止")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(14)
                .background(.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 20)
            }

            if !session.problem.isEmpty {
                Text(session.problem)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    TextField("输入文字指令，无需开麦…", text: $textCommand, axis: .vertical)
                        .lineLimit(1...3)
                        .textFieldStyle(.plain)
                        .submitLabel(.send)
                        .focused($isTextCommandFocused)
                        .onSubmit { sendTextCommand() }
                        .accessibilityIdentifier("text-command-input")
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))

                    Button {
                        sendTextCommand()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                    }
                    .disabled(trimmedTextCommand.isEmpty || session.isStarting || session.isStopping)
                    .accessibilityLabel("发送文字指令")
                    .accessibilityIdentifier("send-text-command")
                }
                .padding(.horizontal, 24)

                HStack(spacing: 12) {
                    if session.isRunning && session.sessionUsesSpeech {
                        Button {
                            Task { await session.toggleMicMute() }
                        } label: {
                            Image(systemName: session.isMicMuted ? "mic.slash.fill" : "mic.fill")
                                .font(.title3.weight(.semibold))
                                .frame(width: 56, height: 56)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(session.isMicMuted ? .orange : .gray.opacity(0.45))
                        .accessibilityLabel(session.isMicMuted ? "恢复收音" : "静音麦克风")
                        .accessibilityIdentifier("mute-mic-button")
                    }

                    Button {
                        Task {
                            if session.isRunning || session.isStarting { await session.stop() } else { await session.start() }
                        }
                    } label: {
                        Label(buttonTitle, systemImage: session.isRunning || session.isStarting ? "stop.fill" : "waveform")
                            .font(.title3.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(session.isRunning || session.isStarting ? .red : .blue)
                    .disabled(session.isStopping)
                    .accessibilityIdentifier("talk-button")
                }
                .padding(.horizontal, 24)
            }
            .padding(.bottom, 20)
        }
        .accessibilityHidden(showingSettings || showingSkills)
        .sheet(isPresented: $showingSettings) {
            SettingsView()
                .disabled(!session.canConfigure)
        }
        .sheet(isPresented: $showingSkills) {
            SkillsView(store: session.skillStore, showsDismissButton: true)
        }
        .onChange(of: session.canConfigure) { _, idle in
            if !idle { showingSettings = false }
        }
        .onChange(of: session.actionChoice) { session.settingsDidChange() }
        .onChange(of: session.plannerChoice) { session.settingsDidChange() }
        .onChange(of: session.dualModelEnabled) { session.settingsDidChange() }
        .onChange(of: session.voiceChoice) { session.settingsDidChange() }
    }

    private var trimmedTextCommand: String {
        textCommand.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func sendTextCommand() {
        let command = trimmedTextCommand
        guard !command.isEmpty, !session.isStarting, !session.isStopping else { return }
        textCommand = ""
        isTextCommandFocused = false
        Task {
            _ = await session.submitTextInstruction(command)
        }
    }

    private var buttonTitle: String {
        if session.isStarting { return "取消" }
        if session.isStopping { return "正在停止…" }
        return session.isRunning ? "停止" : "开始说话"
    }
}

struct ModelPickers: View {
    @EnvironmentObject private var session: SessionController
    @State private var showingActions = false
    @State private var showingPlanner = false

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

    private var actionTitle: String { choiceTitle(session.actionChoice) }
    private var plannerTitle: String { choiceTitle(session.plannerChoice) }

    private var actionEffortCaption: String? {
        session.actionCatalog.effortPickerState(for: session.actionChoice).compactSummary
    }

    private var plannerEffortCaption: String? {
        session.actionCatalog.effortPickerState(for: session.plannerChoice, namespace: "planner").compactSummary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                if session.dualModelEnabled {
                    Button {
                        showingPlanner = true
                    } label: {
                        HStack {
                            Label("规划大脑（Planner）", systemImage: "brain")
                                .foregroundStyle(.primary)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(plannerTitle)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.trailing)
                                    .foregroundStyle(.tint)
                                if let effortCaption = plannerEffortCaption {
                                    Text(effortCaption)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.trailing, 8)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("planner-model")
                    .sheet(isPresented: $showingPlanner) {
                        ActionModelPicker(
                            catalog: session.actionCatalog,
                            selection: $session.plannerChoice,
                            title: "规划大脑（Planner）",
                            namespace: "planner"
                        )
                    }
                    .onChange(of: session.canConfigure) { _, idle in
                        if !idle { showingPlanner = false }
                    }
                    Divider()
                }
                Button {
                    showingActions = true
                } label: {
                    HStack {
                        Label(
                            session.dualModelEnabled ? "日常执行（Fast Actor）" : "操作模型",
                            systemImage: session.dualModelEnabled ? "bolt.fill" : "hand.tap"
                        )
                        .foregroundStyle(.primary)
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(actionTitle)
                                .lineLimit(2)
                                .multilineTextAlignment(.trailing)
                                .foregroundStyle(.tint)
                            if let effortCaption = actionEffortCaption {
                                Text(effortCaption)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.trailing, 8)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("action-model")
                .sheet(isPresented: $showingActions) {
                    ActionModelPicker(
                        catalog: session.actionCatalog,
                        selection: $session.actionChoice,
                        title: session.dualModelEnabled ? "日常执行（Fast Actor）" : "操作模型",
                        namespace: ""
                    )
                }
                .onChange(of: session.canConfigure) { _, idle in
                    if !idle { showingActions = false }
                }
                Divider()
                LabeledContent {
                    Picker("语音输入", selection: $session.voiceChoice) {
                        ForEach([VoiceChoice.automatic, .soniox, .apple], id: \.self) { choice in
                            Text(choice.title).tag(choice)
                        }
                        Section("Google Gemini 官方 · 实时（Live）") {
                            geminiOptions(live: true)
                        }
                        Section("Google Gemini 官方 · 停顿后识别") {
                            geminiOptions(live: false)
                        }
                        Section("OpenAI 官方 · 实时（Live）") {
                            openAIOptions(live: true)
                        }
                        Section("OpenAI 官方 · 停顿后识别") {
                            openAIOptions(live: false)
                        }
                        Section("OpenRouter · 实时（测试版）") {
                            options(live: true)
                        }
                        Section("OpenRouter · 停顿后识别") {
                            options(live: false)
                        }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("voice-model")
                } label: {
                    Label("语音输入", systemImage: "waveform")
                }
                .frame(minHeight: 48)
            }
            .pickerStyle(.menu)
            .buttonStyle(.borderless)
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))

            Text(hint)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
        }
    }

    private func options(live: Bool) -> some View {
        ForEach(OpenRouterSpeechRecognizer.Model.allCases.filter { $0.isLive == live }, id: \.self) { model in
            let choice = VoiceChoice.openRouter(model)
            Text(choice.title).tag(choice)
        }
    }

    private func geminiOptions(live: Bool) -> some View {
        ForEach(GeminiSpeechRecognizer.Model.allCases.filter { $0.isLive == live }, id: \.self) { model in
            let choice = VoiceChoice.gemini(model)
            Text(choice.title).tag(choice)
        }
    }

    private func openAIOptions(live: Bool) -> some View {
        ForEach(OpenAISpeechRecognizer.Model.allCases.filter { $0.isLive == live }, id: \.self) { model in
            let choice = VoiceChoice.openAI(model)
            Text(choice.title).tag(choice)
        }
    }

    private var liveCapabilitySuffix: String {
        switch session.speechDuringTaskMode {
        case .smartSteer: "支持随时打断纠偏与过滤语气词"
        case .parallelQueue: "支持并行排队与随时叫停"
        case .interruptAlways: "支持实时打断与边说边规划"
        }
    }

    private var hint: String {
        if session.isRunning { return "请先停止当前会话再切换模型。" }
        switch session.voiceChoice {
        case .automatic: return "自动模式在已配置 Soniox 密钥时优先使用 Soniox，否则使用 Apple 语音识别。"
        case .apple:
            return "Apple 语音在设备支持时优先使用本地离线识别，免费且\(liveCapabilitySuffix)。"
        case .soniox:
            return "使用你的 Soniox 密钥进行实时语音转写（约 $0.12/小时，\(liveCapabilitySuffix)）。"
        case .openAI(let model):
            if model.isLive {
                return "直连 OpenAI 官方 Realtime API 实时转写，\(liveCapabilitySuffix)。"
            }
            return "直连 OpenAI 官方 Transcriptions 接口，在你说完停顿后转写指令。"
        case .gemini(let model):
            if model.isLive {
                return "直连 Google Gemini Live WebSocket 实时语音转写（支持 AI Studio 免费档与 Ultra 每月赠金），\(liveCapabilitySuffix)。"
            }
            return "直连 Google Gemini 官方接口，在你说完停顿后转写指令（支持免费档与 Ultra 每月赠金）。"
        case .openRouter(let model):
            return model.isLive
                ? "实时音频将发送至 OpenRouter，需要 Realtime 权限并按连接时长计费。"
                : "每次说完停顿后由 OpenRouter 转写指令；如需立即终止，请点击“停止”按钮。"
        }
    }
}

private struct LevelBar: View {
    let level: Float

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12))
                Capsule()
                    .fill(.cyan)
                    .frame(width: max(6, proxy.size.width * CGFloat(level)))
                    .animation(.linear(duration: 0.1), value: level)
            }
        }
    }
}
