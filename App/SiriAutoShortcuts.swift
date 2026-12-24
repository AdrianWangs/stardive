import AppIntents
import Foundation

/// Starts a voice session from Shortcuts or Siri (preserved for backwards compatibility).
struct StartSessionIntent: AppIntent {
    static var title: LocalizedStringResource = "启动 Siri Auto"
    static var description = IntentDescription("开始聆听，让你用语音控制 iPhone。")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        await SessionController.shared.start()
        return .result()
    }
}

/// Toggles Siri Auto voice control with one press of the iPhone Action Button.
/// Opens the app because iOS requires foreground state to start audio capture and Live Activities.
struct ToggleVoiceSessionIntent: AppIntent {
    static var title: LocalizedStringResource = "启动 / 停止 Siri Auto 语音控制"
    static var description = IntentDescription("按一次启动语音操控，再次按下停止当前会话，适合绑定侧边操作按钮。")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        await SessionController.shared.toggleVoiceSession()
        return .result()
    }
}

/// Prompts for a text instruction via iOS's native lightweight dialog and dispatches it in the
/// background without foregrounding Siri Auto or requiring microphone permissions.
struct RunTextInstructionIntent: AppIntent {
    static var title: LocalizedStringResource = "向 Siri Auto 发送文字指令"
    static var description = IntentDescription("在任意 App 中按下操作按钮弹出文字输入框，输入指令后由 Siri Auto 后台自动执行，无需开麦或切回主界面。")
    static var openAppWhenRun: Bool = false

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
    static var openAppWhenRun: Bool = false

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
            shortTitle: "语音控制开关",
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
            shortTitle: "启动 Siri Auto",
            systemImageName: "play.circle.fill"
        )
    }
}
