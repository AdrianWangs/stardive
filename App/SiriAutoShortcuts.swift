import AppIntents
import Foundation

/// Starts a voice session directly in the background via `AudioRecordingIntent` (no foreground
/// app launch required). Synchronously starts Live Activity + Background Audio and returns immediately
/// so the Action Button / Shortcuts HUD never times out while iCTRL & speech sockets connect.
struct StartSessionIntent: AudioRecordingIntent {
    static var title: LocalizedStringResource = "启动 Siri Auto"
    static var description = IntentDescription("在后台静默开启语音聆听与灵动岛，无需打开主界面。")
    static var supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult {
        let canPromote = systemContext.currentMode == .background
            && systemContext.currentMode.canContinueInForeground
        let outcome = await SessionController.shared.startFromBackgroundIntent(
            allowForegroundFallback: canPromote
        )
        if outcome == .needsForegroundActivation, canPromote {
            do {
                try await continueInForeground(alwaysConfirm: false)
                await SessionController.shared.start(listening: true, fromBackground: false)
            } catch {
                await SessionController.shared.reportBackgroundAudioFallbackBlocked()
            }
        }
        return .result()
    }
}

/// Toggles Siri Auto voice control silently in the background with one press of the iPhone Action Button,
/// Control Center, Back Tap, or Shortcuts — without ever jumping into the Siri Auto app.
struct ToggleVoiceSessionIntent: AudioRecordingIntent {
    static var title: LocalizedStringResource = "后台开关 Siri Auto 语音控制"
    static var description = IntentDescription("按一次直接在后台开启语音操控（通过灵动岛运行），再次按下静默停止；不跳转打开 App，适合绑定侧边操作按钮。")
    static var supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult {
        let session = SessionController.shared
        if session.isRunning || session.isStarting {
            await session.stop()
            return .result()
        }
        let canPromote = systemContext.currentMode == .background
            && systemContext.currentMode.canContinueInForeground
        let outcome = await session.startFromBackgroundIntent(
            allowForegroundFallback: canPromote
        )
        if outcome == .needsForegroundActivation, canPromote {
            do {
                try await continueInForeground(alwaysConfirm: false)
                await session.start(listening: true, fromBackground: false)
            } catch {
                await session.reportBackgroundAudioFallbackBlocked()
            }
        }
        return .result()
    }
}

/// Prompts for a text instruction via iOS's native lightweight dialog and dispatches it in the
/// background without foregrounding Siri Auto or requiring microphone permissions.
struct RunTextInstructionIntent: AppIntent {
    static var title: LocalizedStringResource = "向 Siri Auto 发送文字指令"
    static var description = IntentDescription("在任意 App 中按下操作按钮弹出文字输入框，输入指令后由 Siri Auto 后台自动执行，无需开麦或切回主界面。")
    static var supportedModes: IntentModes = .background
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(
        title: "指令",
        requestValueDialog: IntentDialog("请输入想让 Siri Auto 执行的指令")
    )
    var instruction: String

    static var parameterSummary: some ParameterSummary {
        Summary("向 Siri Auto 发送文字指令 \(\.$instruction)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let feedback = await SessionController.shared.submitTextInstruction(instruction)
        return .result(dialog: IntentDialog("\(feedback)"))
    }
}

/// Toggles quiet-work microphone mute silently from Action Button, Shortcuts, or Siri.
struct ToggleMicMuteShortcutIntent: AppIntent {
    static var title: LocalizedStringResource = "静音 / 恢复 Siri Auto 麦克风"
    static var description = IntentDescription("在不打断后台任务的情况下，暂停或恢复 Siri Auto 的语音收音。")
    static var supportedModes: IntentModes = .background
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let session = SessionController.shared
        guard session.isRunning else {
            return .result(dialog: IntentDialog("当前没有运行中的 Siri Auto 会话"))
        }
        await session.toggleMicMute()
        let message = session.isMicMuted ? "Siri Auto 麦克风已静音" : "Siri Auto 麦克风已恢复收音"
        return .result(dialog: IntentDialog("\(message)"))
    }
}

/// Single `AppShortcutsProvider` registering Siri Auto's Action Button & Shortcuts intents.
struct StardiveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleVoiceSessionIntent(),
            phrases: [
                "切换 \(.applicationName) 语音控制",
                "开关 \(.applicationName)",
            ],
            shortTitle: "后台开关语音控制",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: RunTextInstructionIntent(),
            phrases: [
                "给 \(.applicationName) 发指令",
                "让 \(.applicationName) 执行指令",
            ],
            shortTitle: "发送文字指令",
            systemImageName: "text.bubble.fill"
        )
        AppShortcut(
            intent: ToggleMicMuteShortcutIntent(),
            phrases: [
                "静音 \(.applicationName)",
                "切换 \(.applicationName) 静音",
            ],
            shortTitle: "静音/恢复麦克风",
            systemImageName: "mic.slash.fill"
        )
        AppShortcut(
            intent: StartSessionIntent(),
            phrases: [
                "启动 \(.applicationName)",
                "打开 \(.applicationName)",
            ],
            shortTitle: "后台启动 Siri Auto",
            systemImageName: "play.circle.fill"
        )
    }
}
