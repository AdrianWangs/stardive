import ActionModels
import SonioxSpeech
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var session: SessionController
    @Environment(\.colorScheme) private var colorScheme
    @State private var showingSettings = false
    @State private var showingSkills = false
    @State private var showingActions = false
    @State private var showingPlanner = false
    @State private var textCommand = ""
    @FocusState private var isTextCommandFocused: Bool

    private static let quickPrompts: [(title: String, icon: String, command: String)] = [
        ("打开微信", "message.fill", "打开微信"),
        ("美团点外卖", "takeoutbag.and.cup.and.straw.fill", "打开美团帮我看看外卖"),
        ("查看天气", "cloud.sun.fill", "打开天气帮我看看今天天气"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 12)

            compactModelBar
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                .disabled(!session.canConfigure)
                .opacity(session.canConfigure ? 1 : 0.72)

            Divider()
                .opacity(0.45)

            conversationCanvas

            if session.requiresManualApproval || session.needsHelp || !session.problem.isEmpty {
                VStack(spacing: 10) {
                    if session.requiresManualApproval {
                        manualApprovalBanner
                    } else if session.needsHelp {
                        needsHelpBanner
                    }
                    if !session.problem.isEmpty {
                        errorBanner
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            bottomDock
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, isTextCommandFocused ? 10 : 16)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .animation(.snappy(duration: 0.22), value: isTextCommandFocused)
        .animation(.snappy(duration: 0.22), value: session.requiresManualApproval)
        .animation(.snappy(duration: 0.22), value: session.needsHelp)
        .animation(.snappy(duration: 0.22), value: session.problem.isEmpty)
        .accessibilityHidden(showingSettings || showingSkills)
        .sheet(isPresented: $showingSettings) {
            SettingsView()
                .disabled(!session.canConfigure)
        }
        .sheet(isPresented: $showingSkills) {
            SkillsView(store: session.skillStore, showsDismissButton: true)
        }
        .sheet(isPresented: $showingActions) {
            ActionModelPicker(
                catalog: session.actionCatalog,
                selection: $session.actionChoice,
                title: session.dualModelEnabled ? "日常执行（Fast Actor）" : "操作模型",
                namespace: ""
            )
        }
        .sheet(isPresented: $showingPlanner) {
            ActionModelPicker(
                catalog: session.actionCatalog,
                selection: $session.plannerChoice,
                title: "规划大脑（Planner）",
                namespace: "planner"
            )
        }
        .onChange(of: session.canConfigure) { _, idle in
            if !idle {
                showingSettings = false
                showingActions = false
                showingPlanner = false
            }
        }
        .onChange(of: session.actionChoice) { session.settingsDidChange() }
        .onChange(of: session.plannerChoice) { session.settingsDidChange() }
        .onChange(of: session.dualModelEnabled) { session.settingsDidChange() }
        .onChange(of: session.voiceChoice) { session.settingsDidChange() }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Siri Auto")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)
                    Text(statusSubtitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                Button {
                    showingSkills = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "wand.and.stars")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 38, height: 38)
                            .background(surfaceFill, in: Circle())
                            .overlay(Circle().strokeBorder(hairlineBorder, lineWidth: 0.5))
                        if !session.skillStore.skills.isEmpty {
                            Text("\(min(session.skillStore.skills.count, 99))")
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor, in: Capsule())
                                .offset(x: 4, y: -3)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("技能库")
                .accessibilityIdentifier("skills")

                Button {
                    showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(session.canConfigure ? .primary : .tertiary)
                        .frame(width: 38, height: 38)
                        .background(surfaceFill, in: Circle())
                        .overlay(Circle().strokeBorder(hairlineBorder, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .disabled(!session.canConfigure)
                .accessibilityLabel("设置")
                .accessibilityIdentifier("settings")
            }
        }
    }

    // MARK: - Compact Pinned Model Strip

    private var compactModelBar: some View {
        VStack(spacing: 0) {
            if session.dualModelEnabled {
                Button {
                    showingPlanner = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "brain")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text("规划大脑")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        Spacer(minLength: 6)
                        Text(compactChoiceTitle(session.plannerChoice))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let effort = session.actionCatalog.effortPickerState(for: session.plannerChoice, namespace: "planner").compactSummary {
                            Text(effort)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                                .fixedSize()
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("planner-model")

                Divider()
                    .padding(.leading, 14)
                    .opacity(0.6)
            }

            HStack(spacing: 0) {
                Button {
                    showingActions = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: session.dualModelEnabled ? "bolt.fill" : "cpu")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(compactChoiceTitle(session.actionChoice))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let effort = session.actionCatalog.effortPickerState(for: session.actionChoice).compactSummary {
                            Text(effort)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                                .fixedSize()
                        }
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("action-model")

                Rectangle()
                    .fill(hairlineBorder)
                    .frame(width: 0.5, height: 20)

                Menu {
                    Picker("语音输入", selection: $session.voiceChoice) {
                        VoiceChoiceMenuOptions()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(session.voiceChoice.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40, maxHeight: 40)
                    .frame(maxWidth: 158)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("语音输入")
                .accessibilityIdentifier("voice-model")
            }
        }
        .background(surfaceFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(hairlineBorder, lineWidth: 0.5)
        )
    }

    // MARK: - Conversation Canvas

    private var conversationCanvas: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if session.transcript.isEmpty && session.heard.isEmpty {
                    emptyStateView
                        .padding(.horizontal, 24)
                        .padding(.top, 42)
                        .padding(.bottom, 24)
                } else {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(session.transcript) { entry in
                            transcriptRow(entry)
                                .id(entry.id)
                        }

                        if session.isRunning, !session.heard.isEmpty, session.heard != session.transcript.last?.text {
                            HStack(alignment: .top, spacing: 8) {
                                ProgressView()
                                    .controlSize(.mini)
                                    .padding(.top, 3)
                                Text(session.heard)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(surfaceFill.opacity(0.75), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(hairlineBorder, lineWidth: 0.5)
                            )
                            .id("live-heard")
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("canvas-bottom")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: session.transcript.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("canvas-bottom", anchor: .bottom)
                }
            }
            .onChange(of: session.heard) { _, _ in
                if !session.heard.isEmpty {
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo("canvas-bottom", anchor: .bottom)
                    }
                }
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 22) {
            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(surfaceFill)
                        .frame(width: 64, height: 64)
                        .overlay(Circle().strokeBorder(hairlineBorder, lineWidth: 0.75))
                    Image(systemName: "arrow.up.right.circle.fill")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.primary)
                }

                VStack(spacing: 5) {
                    Text("随时替你操作手机")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text("点击下方「开始说话」，或直接输入文字指令")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            VStack(spacing: 8) {
                ForEach(Self.quickPrompts, id: \.title) { prompt in
                    Button {
                        runQuickPrompt(prompt.command)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: prompt.icon)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            Text(prompt.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(surfaceFill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(hairlineBorder, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(session.isStarting || session.isStopping)
                }
            }
            .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func transcriptRow(_ entry: SessionController.TranscriptEntry) -> some View {
        if entry.role == .assistant {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.caption2.weight(.semibold))
                    Text("AI 回复")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.tint)

                Text(entry.text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background(surfaceFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 0.75)
            )
            .padding(.trailing, 18)
        } else {
            VStack(alignment: .trailing, spacing: 6) {
                Text(entry.text)
                    .font(.subheadline)
                    .foregroundStyle(userBubbleForeground)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(userBubbleBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                if entry.reusableScript != nil {
                    if entry.savedSkillID != nil {
                        Label("已存为技能", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.trailing, 4)
                    } else {
                        Button {
                            session.saveSkillFromTranscript(entryID: entry.id)
                        } label: {
                            Label("存为技能", systemImage: "wand.and.stars")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(surfaceFill, in: Capsule())
                                .overlay(Capsule().strokeBorder(hairlineBorder, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("save-skill-button")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 32)
        }
    }

    // MARK: - Action Banners

    private var manualApprovalBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(.orange)
                Text("高风险操作待审批")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            Text(session.heard.isEmpty ? "请确认是否继续执行此不可逆操作。" : session.heard)
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button {
                    Task { await session.approveConfirmation() }
                } label: {
                    Label("确认执行", systemImage: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(.green)
                .accessibilityIdentifier("approve-risk-button")

                Button(role: .destructive) {
                    Task { await session.cancelConfirmation() }
                } label: {
                    Text("取消")
                        .font(.subheadline.weight(.semibold))
                        .frame(height: 38)
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("cancel-risk-button")
            }
        }
        .padding(14)
        .background(surfaceFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1)
        )
    }

    private var needsHelpBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(.orange)
                Text("需要你处理后继续")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            Text(session.heard.isEmpty ? "请完成面容 ID / 验证码 / 登录后点击继续。" : session.heard)
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button {
                    Task { await session.resumeFromHelp() }
                } label: {
                    Label("已完成，继续执行", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(.green)
                .accessibilityIdentifier("resume-help-button")

                Button(role: .destructive) {
                    Task { await session.stop() }
                } label: {
                    Text("停止")
                        .font(.subheadline.weight(.semibold))
                        .frame(height: 38)
                        .padding(.horizontal, 10)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
        }
        .padding(14)
        .background(surfaceFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.yellow.opacity(0.55), lineWidth: 1)
        )
    }

    private var errorBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.red)
                .padding(.top, 1)
            Text(session.problem)
                .font(.footnote)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                session.clearProblem()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭错误提示")
        }
        .padding(12)
        .background(Color.red.opacity(colorScheme == .dark ? 0.16 : 0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.red.opacity(0.32), lineWidth: 0.75)
        )
    }

    // MARK: - Bottom Control Dock

    private var bottomDock: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("输入文字指令，无需开麦…", text: $textCommand, axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .submitLabel(.send)
                    .focused($isTextCommandFocused)
                    .onSubmit { sendTextCommand() }
                    .accessibilityIdentifier("text-command-input")
                    .padding(.vertical, 6)
                    .padding(.leading, 6)

                Button {
                    sendTextCommand()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(canSendText ? primaryButtonForeground : Color(.tertiaryLabel))
                        .frame(width: 32, height: 32)
                        .background(
                            canSendText ? primaryButtonBackground : Color(.tertiarySystemFill),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSendText)
                .accessibilityLabel("发送文字指令")
                .accessibilityIdentifier("send-text-command")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(surfaceFill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(isTextCommandFocused ? Color.accentColor.opacity(0.6) : hairlineBorder, lineWidth: isTextCommandFocused ? 1 : 0.5)
            )

            if !isTextCommandFocused {
                HStack(spacing: 10) {
                    if session.isRunning && session.sessionUsesSpeech {
                        Button {
                            Task { await session.toggleMicMute() }
                        } label: {
                            Image(systemName: session.isMicMuted ? "mic.slash.fill" : "mic.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(session.isMicMuted ? .white : .primary)
                                .frame(width: 52, height: 52)
                                .background(
                                    session.isMicMuted ? Color.orange : surfaceFill,
                                    in: Circle()
                                )
                                .overlay(
                                    Circle().strokeBorder(
                                        session.isMicMuted ? Color.clear : hairlineBorder,
                                        lineWidth: 0.75
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(session.isMicMuted ? "恢复收音" : "静音麦克风")
                        .accessibilityIdentifier("mute-mic-button")
                    }

                    Button {
                        Task {
                            if session.isRunning || session.isStarting {
                                await session.stop()
                            } else {
                                await session.start()
                            }
                        }
                    } label: {
                        ZStack(alignment: .bottom) {
                            HStack(spacing: 8) {
                                Image(systemName: session.isRunning || session.isStarting ? "stop.fill" : "waveform")
                                    .font(.headline.weight(.semibold))
                                Text(buttonTitle)
                                    .font(.headline.weight(.semibold))
                            }
                            .foregroundStyle(talkButtonForeground)
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)

                            if session.isRunning && !session.isMicMuted {
                                LevelBar(level: session.level)
                                    .frame(height: 3)
                                    .padding(.horizontal, 28)
                                    .padding(.bottom, 5)
                            }
                        }
                        .background(talkButtonBackground, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(session.isStopping)
                    .opacity(session.isStopping ? 0.65 : 1)
                    .accessibilityIdentifier("talk-button")
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    // MARK: - Helpers & Tokens

    private var surfaceFill: Color {
        Color(.secondarySystemGroupedBackground)
    }

    private var hairlineBorder: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)
    }

    private var primaryButtonBackground: Color {
        colorScheme == .dark ? .white : Color(red: 0.07, green: 0.08, blue: 0.10)
    }

    private var primaryButtonForeground: Color {
        colorScheme == .dark ? Color(red: 0.07, green: 0.08, blue: 0.10) : .white
    }

    private var talkButtonBackground: Color {
        (session.isRunning || session.isStarting) ? Color.red : primaryButtonBackground
    }

    private var talkButtonForeground: Color {
        (session.isRunning || session.isStarting) ? .white : primaryButtonForeground
    }

    private var userBubbleBackground: Color {
        colorScheme == .dark ? Color.white.opacity(0.14) : Color(red: 0.10, green: 0.11, blue: 0.14)
    }

    private var userBubbleForeground: Color {
        .white
    }

    private var statusDotColor: Color {
        if !session.isRunning && !session.isStarting { return Color(.tertiaryLabel) }
        if session.requiresManualApproval { return .orange }
        if session.needsHelp { return .yellow }
        if session.isMicMuted { return .orange }
        switch session.phase {
        case .listening: return .cyan
        case .thinking: return .indigo
        case .acting: return .blue
        case .confirming: return .orange
        case .done: return .green
        case .error: return .red
        }
    }

    private var statusSubtitle: String {
        if session.isStarting { return session.label }
        if session.isRunning {
            return session.isMicMuted ? "\(session.label) · 已静音" : session.label
        }
        return "待命中 · 语音或文字驱动"
    }

    private var trimmedTextCommand: String {
        textCommand.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSendText: Bool {
        !trimmedTextCommand.isEmpty && !session.isStarting && !session.isStopping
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

    private func runQuickPrompt(_ command: String) {
        guard !session.isStarting, !session.isStopping else { return }
        isTextCommandFocused = false
        Task {
            _ = await session.submitTextInstruction(command)
        }
    }

    private func compactChoiceTitle(_ choice: ActionChoice) -> String {
        switch choice {
        case .automatic: "自动模型"
        case .model(let id): session.actionCatalog.model(id).name
        case .openAI(let id): OpenAIActionPreset(rawValue: id)?.title ?? id
        case .chatGPT(let id):
            session.actionCatalog.chatGPTModel(id)?.name ?? OpenAIActionPreset(rawValue: id)?.title ?? id
        case .gemini(let id): GeminiActionPreset(rawValue: id)?.title ?? id
        }
    }

    private var buttonTitle: String {
        if session.isStarting { return "取消" }
        if session.isStopping { return "正在停止…" }
        return session.isRunning ? "停止" : "开始说话"
    }
}

/// Shared voice-input options menu used by both the main screen compact strip and Settings.
struct VoiceChoiceMenuOptions: View {
    var body: some View {
        ForEach([VoiceChoice.automatic, .soniox, .apple], id: \.self) { choice in
            Text(choice.title).tag(choice)
        }
        Section("Google Gemini 官方 · 实时（Live）") {
            ForEach(GeminiSpeechRecognizer.Model.allCases.filter(\.isLive), id: \.self) { model in
                let choice = VoiceChoice.gemini(model)
                Text(choice.title).tag(choice)
            }
        }
        Section("Google Gemini 官方 · 停顿后识别") {
            ForEach(GeminiSpeechRecognizer.Model.allCases.filter { !$0.isLive }, id: \.self) { model in
                let choice = VoiceChoice.gemini(model)
                Text(choice.title).tag(choice)
            }
        }
        Section("OpenAI 官方 · 实时（Live）") {
            ForEach(OpenAISpeechRecognizer.Model.allCases.filter(\.isLive), id: \.self) { model in
                let choice = VoiceChoice.openAI(model)
                Text(choice.title).tag(choice)
            }
        }
        Section("OpenAI 官方 · 停顿后识别") {
            ForEach(OpenAISpeechRecognizer.Model.allCases.filter { !$0.isLive }, id: \.self) { model in
                let choice = VoiceChoice.openAI(model)
                Text(choice.title).tag(choice)
            }
        }
        Section("OpenRouter · 实时（测试版）") {
            ForEach(OpenRouterSpeechRecognizer.Model.allCases.filter(\.isLive), id: \.self) { model in
                let choice = VoiceChoice.openRouter(model)
                Text(choice.title).tag(choice)
            }
        }
        Section("OpenRouter · 停顿后识别") {
            ForEach(OpenRouterSpeechRecognizer.Model.allCases.filter { !$0.isLive }, id: \.self) { model in
                let choice = VoiceChoice.openRouter(model)
                Text(choice.title).tag(choice)
            }
        }
    }
}

private struct LevelBar: View {
    let level: Float

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                Capsule()
                    .fill(.white.opacity(0.9))
                    .frame(width: max(8, proxy.size.width * CGFloat(level)))
                    .animation(.linear(duration: 0.08), value: level)
            }
        }
    }
}
