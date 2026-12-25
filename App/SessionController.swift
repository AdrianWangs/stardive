import ActionModels
import AgentLoop
import AVFoundation
import Combine
import Foundation
import RunnerClient
import SonioxSpeech
import StardiveProtocol
import UIKit

/// One voice session: microphone and speech in, actions on the phone, Dynamic Island out.
@MainActor
final class SessionController: ObservableObject {
    typealias Phase = StardiveActivityAttributes.Phase

    enum Failure: Error, CustomStringConvertible {
        case microphoneDenied
        case microphoneNeedsForegroundGrant
        case noModelKey
        case missingKey(String)
        case chatGPTNotSignedIn

        var description: String {
            switch self {
            case .microphoneDenied: "麦克风权限被拒绝，请在系统设置中允许 Siri Auto 使用麦克风。"
            case .microphoneNeedsForegroundGrant: "首次使用请先打开 Siri Auto 点击一次“开始说话”授予麦克风权限，之后即可全程后台静默开关。"
            case .noModelKey: "请先在设置中登录 ChatGPT 账号，或添加 OpenRouter / Google Gemini / OpenAI API 密钥后再开始。"
            case .missingKey(let provider): "缺少 \(provider) API 密钥，请在设置中添加或切换其他模型。"
            case .chatGPTNotSignedIn: "尚未登录 ChatGPT 官方账号，请在设置中点击“ChatGPT 官方订阅”完成登录。"
            }
        }
    }

    static let shared = SessionController()

    enum PreferenceKey {
        static let parallelListening = "parallelListening"
        static let speechDuringTaskMode = "speechDuringTaskMode"
        static let earlyStartWhileSpeaking = "earlyStartWhileSpeakingV2"
        static let skipActionCountdowns = "skipActionCountdowns"
        static let keepScreenAwake = "keepScreenAwake"
        static let replyAlertMode = "replyAlertMode"
        static let userContext = "userContext"
        static let stepLimit = "stepLimit"
        static let visionPolicy = "visionPolicy"
        static let contextWindowOption = "contextWindowOption"
        static let visualWindowFrames = "visualWindowFrames"
        static let autoMuteWhileActing = "autoMuteWhileActing"
        static let voiceProcessingEnabled = "voiceProcessingEnabled"
        static let riskConfirmationMode = "riskConfirmationMode"
        static let ttsMode = "ttsMode"
        static let ttsRatePreset = "ttsRatePreset"
        static let speechLanguage = "speechLanguage"
    }

    enum RiskConfirmationPreference: String, CaseIterable, Identifiable, Sendable {
        case manualApproval
        case countdown
        case skip

        var id: String { rawValue }

        var title: String {
            switch self {
            case .manualApproval: "手动审批（暂停等待确认，推荐）"
            case .countdown: "3 秒倒计时自动执行"
            case .skip: "跳过确认直接执行"
            }
        }

        var loopMode: RiskConfirmationMode {
            switch self {
            case .manualApproval: .manualApproval
            case .countdown: .countdown(seconds: 3)
            case .skip: .skip
            }
        }

        var footer: String {
            switch self {
            case .manualApproval:
                "仅在最终不可逆提交前（如最终支付扣款、提交订单、发送/发布、永久删除）暂停并在灵动岛与通知横幅展示「确认执行 / 取消」按钮；打开 App、搜索、选规格、加入购物车、点「去结算」或「立即购买」进入订单确认页等中间步骤不会打断。"
            case .countdown:
                "在最终不可逆操作前提供 3 秒倒计时，期间可随时取消；打开 App、搜索、加购、去结算等可逆中间步骤直接执行不拦截。"
            case .skip:
                "当前所有操作均直接执行，无审批暂停与倒计时缓冲；建议仅在完全信任当前流程时使用。"
            }
        }
    }

    enum SpeechDuringTaskMode: String, CaseIterable, Identifiable, Sendable {
        /// Ignore short fillers/noise, but immediately halt stale planning on correction cues
        /// ("不对/别点/等等") and steer right away on any real finished sentence with full context.
        case smartSteer
        /// Keep current model call running and queue finished utterances for the next step.
        case parallelQueue
        /// Classic mode: any speech immediately interrupts the active turn.
        case interruptAlways

        var id: String { rawValue }

        var title: String {
            switch self {
            case .smartSteer: "智能实时纠偏（推荐）"
            case .parallelQueue: "并行排队（不打断当前请求）"
            case .interruptAlways: "传统立即打断"
            }
        }

        var footer: String {
            switch self {
            case .smartSteer:
                "执行中自动忽略“嗯/好的”等语气词，不误打断；一旦你说出“不对/别点/等等”等纠偏词或说完新指令，会立刻中止当前错误规划并保留完整上下文转向新方向，操控更跟手。"
            case .parallelQueue:
                "前台持续聆听，不打断正在思考的模型请求；等当前步执行完后，把你说的新指令交给模型决定继续、微调还是切换任务。"
            case .interruptAlways:
                "只要检测到你在说话就会立刻中止当前后台操作；可配合“说话中途提前启动”在话未说完时抢跑规划。"
            }
        }
    }

    enum StepLimitOption: Int, CaseIterable, Identifiable, Sendable {
        case unlimited = 0
        case steps30 = 30
        case steps60 = 60
        case steps100 = 100

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .unlimited: "无上限（超长自动压缩，推荐）"
            case .steps30: "30 步"
            case .steps60: "60 步"
            case .steps100: "100 步"
            }
        }
    }

    enum ContextWindowOption: Int, CaseIterable, Identifiable, Sendable {
        case auto = 0
        case k128 = 128_000
        case k272 = 272_000
        case k512 = 512_000
        case m1 = 1_000_000

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .auto: "自动匹配模型（推荐 · 128K~1M）"
            case .k128: "128K Tokens"
            case .k272: "272K Tokens（GPT 标准）"
            case .k512: "512K Tokens"
            case .m1: "1M Tokens（超长多屏任务）"
            }
        }

        static func formattedTokens(_ tokens: Int) -> String {
            if tokens >= 1_000_000 {
                return "\(tokens / 1_000_000)M Tokens"
            }
            return "\(tokens / 1_000)K Tokens"
        }
    }

    enum VisualWindowFramesOption: Int, CaseIterable, Identifiable, Sendable {
        case two = 2
        case three = 3
        case five = 5

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .two: "2 帧（上一帧 + 当前帧 · 省流）"
            case .three: "3 帧（推荐 · 连续视觉对比）"
            case .five: "5 帧（强视觉记忆）"
            }
        }
    }

    struct TranscriptEntry: Identifiable, Equatable {
        enum Role: Equatable {
            case user
            case assistant
        }

        let id: UUID
        let role: Role
        let text: String
        var reusableScript: String?
        var savedSkillID: UUID?

        init(
            id: UUID = UUID(),
            role: Role,
            text: String,
            reusableScript: String? = nil,
            savedSkillID: UUID? = nil
        ) {
            self.id = id
            self.role = role
            self.text = text
            self.reusableScript = reusableScript
            self.savedSkillID = savedSkillID
        }
    }

    struct ReplyPresentationState: Equatable {
        var activeReply: String?
        var replySequence: Int = 0
    }

    struct PresentedStatus: Equatable {
        let phase: Phase
        let label: String
        let heard: String
        let countdown: Int?
        let isReply: Bool
        let replySequence: Int
        let newReplyText: String?
        let needsHelp: Bool
        let requiresManualApproval: Bool

        init(
            phase: Phase,
            label: String,
            heard: String,
            countdown: Int?,
            isReply: Bool,
            replySequence: Int,
            newReplyText: String?,
            needsHelp: Bool = false,
            requiresManualApproval: Bool = false
        ) {
            self.phase = phase
            self.label = label
            self.heard = heard
            self.countdown = countdown
            self.isReply = isReply
            self.replySequence = replySequence
            self.newReplyText = newReplyText
            self.needsHelp = needsHelp
            self.requiresManualApproval = requiresManualApproval
        }
    }

    static func loadReplyAlertMode(from defaults: UserDefaults = .standard) -> ReplyAlertMode {
        guard let raw = defaults.string(forKey: PreferenceKey.replyAlertMode),
              let mode = ReplyAlertMode(rawValue: raw) else {
            return .dynamicIsland
        }
        return mode
    }

    static func saveReplyAlertMode(_ mode: ReplyAlertMode, to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: PreferenceKey.replyAlertMode)
    }

    static func loadUserContext(from defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: PreferenceKey.userContext) ?? ""
    }

    static func saveUserContext(_ value: String, to defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: PreferenceKey.userContext)
    }

    static func reduceStatus(
        _ status: AgentStatus,
        lastUtterance: String?,
        state: inout ReplyPresentationState
    ) -> PresentedStatus {
        let phase = Phase(rawValue: status.phase.rawValue) ?? .listening
        let translatedDetail = status.detail.isEmpty ? "" : L10n.statusDetail(status.detail)
        let fallbackDetail = translatedDetail.isEmpty ? (lastUtterance ?? "") : translatedDetail

        if status.requiresApproval {
            state.activeReply = nil
            return PresentedStatus(
                phase: .confirming,
                label: L10n.statusLabel(status.label),
                heard: fallbackDetail,
                countdown: nil,
                isReply: false,
                replySequence: state.replySequence,
                newReplyText: nil,
                needsHelp: false,
                requiresManualApproval: true
            )
        }

        if status.waitingForHelp {
            state.activeReply = nil
            return PresentedStatus(
                phase: .confirming,
                label: L10n.statusLabel(status.label),
                heard: fallbackDetail,
                countdown: nil,
                isReply: false,
                replySequence: state.replySequence,
                newReplyText: nil,
                needsHelp: true
            )
        }

        if status.label == "Answering" {
            let reply = translatedDetail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reply.isEmpty {
                state.activeReply = reply
                state.replySequence += 1
                return PresentedStatus(
                    phase: .done,
                    label: "AI 回复",
                    heard: reply,
                    countdown: nil,
                    isReply: true,
                    replySequence: state.replySequence,
                    newReplyText: reply
                )
            }
        }

        if status.phase == .confirming {
            state.activeReply = nil
            return PresentedStatus(
                phase: .confirming,
                label: L10n.statusLabel(status.label),
                heard: fallbackDetail,
                countdown: status.countdown.map { Int($0.rounded(.up)) },
                isReply: false,
                replySequence: state.replySequence,
                newReplyText: nil
            )
        }

        if status.phase == .error || ["Stopped", "Cancelled", "Memory Cleared"].contains(status.label) {
            state.activeReply = nil
            return PresentedStatus(
                phase: phase,
                label: L10n.statusLabel(status.label),
                heard: fallbackDetail,
                countdown: nil,
                isReply: false,
                replySequence: state.replySequence,
                newReplyText: nil
            )
        }

        if status.phase == .done && status.label == "Done" {
            let trimmed = translatedDetail.trimmingCharacters(in: .whitespacesAndNewlines)
            if let activeReply = state.activeReply, trimmed.isEmpty || trimmed == activeReply {
                return PresentedStatus(
                    phase: .done,
                    label: "AI 回复",
                    heard: activeReply,
                    countdown: nil,
                    isReply: true,
                    replySequence: state.replySequence,
                    newReplyText: nil
                )
            }
            state.activeReply = nil
            return PresentedStatus(
                phase: .done,
                label: L10n.statusLabel(status.label),
                heard: fallbackDetail,
                countdown: nil,
                isReply: false,
                replySequence: state.replySequence,
                newReplyText: nil
            )
        }

        if status.phase == .listening {
            if let activeReply = state.activeReply {
                return PresentedStatus(
                    phase: .listening,
                    label: "聆听中",
                    heard: activeReply,
                    countdown: nil,
                    isReply: true,
                    replySequence: state.replySequence,
                    newReplyText: nil
                )
            }
            return PresentedStatus(
                phase: .listening,
                label: "聆听中",
                heard: fallbackDetail,
                countdown: nil,
                isReply: false,
                replySequence: state.replySequence,
                newReplyText: nil
            )
        }

        if let activeReply = state.activeReply {
            return PresentedStatus(
                phase: phase,
                label: L10n.statusLabel(status.label),
                heard: activeReply,
                countdown: nil,
                isReply: true,
                replySequence: state.replySequence,
                newReplyText: nil
            )
        }

        return PresentedStatus(
            phase: phase,
            label: L10n.statusLabel(status.label),
            heard: fallbackDetail,
            countdown: nil,
            isReply: false,
            replySequence: state.replySequence,
            newReplyText: nil
        )
    }

    static func loadSpeechDuringTaskMode(from defaults: UserDefaults = .standard) -> SpeechDuringTaskMode {
        if let raw = defaults.string(forKey: PreferenceKey.speechDuringTaskMode),
           let mode = SpeechDuringTaskMode(rawValue: raw) {
            return mode
        }
        if defaults.object(forKey: PreferenceKey.parallelListening) != nil,
           !defaults.bool(forKey: PreferenceKey.parallelListening) {
            return .interruptAlways
        }
        return .smartSteer
    }

    static func saveSpeechDuringTaskMode(_ mode: SpeechDuringTaskMode, to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: PreferenceKey.speechDuringTaskMode)
        defaults.set(mode != .interruptAlways, forKey: PreferenceKey.parallelListening)
    }

    static func loadStepLimit(from defaults: UserDefaults = .standard) -> StepLimitOption {
        let raw = defaults.object(forKey: PreferenceKey.stepLimit) as? Int ?? 0
        return StepLimitOption(rawValue: raw) ?? .unlimited
    }

    static func saveStepLimit(_ option: StepLimitOption, to defaults: UserDefaults = .standard) {
        defaults.set(option.rawValue, forKey: PreferenceKey.stepLimit)
    }

    static func loadVisionPolicy(from defaults: UserDefaults = .standard) -> VisionPolicy {
        guard let raw = defaults.string(forKey: PreferenceKey.visionPolicy),
              let policy = VisionPolicy(rawValue: raw) else {
            return .always
        }
        return policy
    }

    static func saveVisionPolicy(_ policy: VisionPolicy, to defaults: UserDefaults = .standard) {
        defaults.set(policy.rawValue, forKey: PreferenceKey.visionPolicy)
    }

    static func loadContextWindowOption(from defaults: UserDefaults = .standard) -> ContextWindowOption {
        guard defaults.object(forKey: PreferenceKey.contextWindowOption) != nil,
              let option = ContextWindowOption(rawValue: defaults.integer(forKey: PreferenceKey.contextWindowOption)) else {
            return .auto
        }
        return option
    }

    static func saveContextWindowOption(_ option: ContextWindowOption, to defaults: UserDefaults = .standard) {
        defaults.set(option.rawValue, forKey: PreferenceKey.contextWindowOption)
    }

    static func loadVisualWindowFrames(from defaults: UserDefaults = .standard) -> VisualWindowFramesOption {
        guard defaults.object(forKey: PreferenceKey.visualWindowFrames) != nil,
              let option = VisualWindowFramesOption(rawValue: defaults.integer(forKey: PreferenceKey.visualWindowFrames)) else {
            return .three
        }
        return option
    }

    static func saveVisualWindowFrames(_ option: VisualWindowFramesOption, to defaults: UserDefaults = .standard) {
        defaults.set(option.rawValue, forKey: PreferenceKey.visualWindowFrames)
    }

    static func loadParallelListening(from defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: PreferenceKey.parallelListening) as? Bool ?? true
    }

    static func saveParallelListening(_ value: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: PreferenceKey.parallelListening)
    }

    static func loadEarlyStartWhileSpeaking(from defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: PreferenceKey.earlyStartWhileSpeaking) as? Bool ?? false
    }

    static func saveEarlyStartWhileSpeaking(_ value: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: PreferenceKey.earlyStartWhileSpeaking)
    }

    static func loadAutoMuteWhileActing(from defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: PreferenceKey.autoMuteWhileActing)
    }

    static func saveAutoMuteWhileActing(_ value: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: PreferenceKey.autoMuteWhileActing)
    }

    static func loadVoiceProcessingEnabled(from defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: PreferenceKey.voiceProcessingEnabled) as? Bool ?? false
    }

    static func saveVoiceProcessingEnabled(_ value: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: PreferenceKey.voiceProcessingEnabled)
    }

    static func loadRiskConfirmationPreference(from defaults: UserDefaults = .standard) -> RiskConfirmationPreference {
        if let raw = defaults.string(forKey: PreferenceKey.riskConfirmationMode),
           let pref = RiskConfirmationPreference(rawValue: raw) {
            return pref
        }
        if defaults.bool(forKey: PreferenceKey.skipActionCountdowns) {
            return .skip
        }
        return .countdown
    }

    static func saveRiskConfirmationPreference(_ preference: RiskConfirmationPreference, to defaults: UserDefaults = .standard) {
        defaults.set(preference.rawValue, forKey: PreferenceKey.riskConfirmationMode)
        defaults.set(preference == .skip, forKey: PreferenceKey.skipActionCountdowns)
    }

    static func loadTTSMode(from defaults: UserDefaults = .standard) -> TTSMode {
        guard let raw = defaults.string(forKey: PreferenceKey.ttsMode),
              let mode = TTSMode(rawValue: raw) else {
            return .off
        }
        return mode
    }

    static func saveTTSMode(_ mode: TTSMode, to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: PreferenceKey.ttsMode)
    }

    static func loadTTSRatePreset(from defaults: UserDefaults = .standard) -> TTSRatePreset {
        guard let raw = defaults.string(forKey: PreferenceKey.ttsRatePreset),
              let preset = TTSRatePreset(rawValue: raw) else {
            return .normal
        }
        return preset
    }

    static func saveTTSRatePreset(_ preset: TTSRatePreset, to defaults: UserDefaults = .standard) {
        defaults.set(preset.rawValue, forKey: PreferenceKey.ttsRatePreset)
    }

    static func loadSpeechLanguage(from defaults: UserDefaults = .standard) -> SpeechLanguage {
        guard let raw = defaults.string(forKey: PreferenceKey.speechLanguage),
              let language = SpeechLanguage(rawValue: raw) else {
            return .chineseEnglish
        }
        return language
    }

    static func saveSpeechLanguage(_ language: SpeechLanguage, to defaults: UserDefaults = .standard) {
        defaults.set(language.rawValue, forKey: PreferenceKey.speechLanguage)
    }

    static func makeLoopConfig(
        parallelListening: Bool,
        earlyStartWhileSpeaking: Bool,
        skipActionCountdowns: Bool,
        userContext: String = "",
        speechMode: SpeechDuringTaskMode? = nil,
        stepLimit: StepLimitOption = .unlimited,
        visionPolicy: VisionPolicy = .always,
        riskConfirmationMode: RiskConfirmationMode? = nil,
        contextTokenBudget: Int = 272_000,
        visualWindowFrames: Int = 3
    ) -> AgentLoopConfig {
        let resolvedMode = speechMode ?? (parallelListening ? .parallelQueue : .interruptAlways)
        var config = AgentLoopConfig()
        config.maxActions = stepLimit.rawValue
        config.maxModelCalls = stepLimit.rawValue
        config.settling = AdaptiveSettling(initialDelay: 0.16, retryDelay: 0.24)
        config.tapGatherPause = 0.02
        config.glanceFreshness = 1.5
        config.tapFreshness = 6.0
        config.visionPolicy = visionPolicy
        config.contextTokenBudget = contextTokenBudget
        config.visualWindowFrames = max(1, visualWindowFrames)
        if let riskConfirmationMode {
            config.riskConfirmationMode = riskConfirmationMode
        } else if skipActionCountdowns {
            config.riskConfirmationMode = .skip
        }
        switch resolvedMode {
        case .smartSteer:
            config.steersImmediatelyOnSpeech = true
            config.interruptsOnSpeech = false
            config.startsWhileSpeaking = earlyStartWhileSpeaking
        case .parallelQueue:
            config.steersImmediatelyOnSpeech = false
            config.interruptsOnSpeech = false
            config.startsWhileSpeaking = earlyStartWhileSpeaking
        case .interruptAlways:
            config.steersImmediatelyOnSpeech = false
            config.interruptsOnSpeech = true
            config.startsWhileSpeaking = earlyStartWhileSpeaking
        }
        config.correctionWindow = 5
        config.preservesMemoryOnScroll = true
        config.sessionMemoryMaxTurns = 24
        config.sessionMemoryMaxChars = 3600
        config.verifiesBeforeDone = false
        config.stuckDetectionThreshold = 2
        config.userContext = userContext.trimmingCharacters(in: .whitespacesAndNewlines)
        return config
    }

    let actionCatalog = ActionCatalog()
    let skillStore = SkillStore.shared
    @Published var actionChoice = ActionChoice(rawValue: UserDefaults.standard.string(forKey: "actionModel") ?? "") ?? .automatic {
        didSet { UserDefaults.standard.set(actionChoice.rawValue, forKey: "actionModel") }
    }
    @Published var voiceChoice = VoiceChoice(rawValue: UserDefaults.standard.string(forKey: "voiceModel") ?? "") ?? .automatic {
        didSet { UserDefaults.standard.set(voiceChoice.rawValue, forKey: "voiceModel") }
    }
    @Published var speechLanguage = SessionController.loadSpeechLanguage() {
        didSet { SessionController.saveSpeechLanguage(speechLanguage) }
    }
    @Published var speechDuringTaskMode = SessionController.loadSpeechDuringTaskMode() {
        didSet {
            SessionController.saveSpeechDuringTaskMode(speechDuringTaskMode)
            let isParallel = speechDuringTaskMode != .interruptAlways
            if parallelListening != isParallel { parallelListening = isParallel }
        }
    }
    @Published var parallelListening = SessionController.loadParallelListening() {
        didSet { SessionController.saveParallelListening(parallelListening) }
    }
    @Published var stepLimit = SessionController.loadStepLimit() {
        didSet { SessionController.saveStepLimit(stepLimit) }
    }
    @Published var visionPolicy = SessionController.loadVisionPolicy() {
        didSet { SessionController.saveVisionPolicy(visionPolicy) }
    }
    @Published var contextWindowOption = SessionController.loadContextWindowOption() {
        didSet { SessionController.saveContextWindowOption(contextWindowOption) }
    }
    @Published var visualWindowFrames = SessionController.loadVisualWindowFrames() {
        didSet { SessionController.saveVisualWindowFrames(visualWindowFrames) }
    }

    var effectiveContextTokenBudget: Int {
        ModelContextBudget.effectiveBudgetTokens(
            requested: contextWindowOption.rawValue,
            modelID: actionChoice.primaryID
        )
    }
    @Published var autoMuteWhileActing = SessionController.loadAutoMuteWhileActing() {
        didSet { SessionController.saveAutoMuteWhileActing(autoMuteWhileActing) }
    }
    @Published var voiceProcessingEnabled = SessionController.loadVoiceProcessingEnabled() {
        didSet { SessionController.saveVoiceProcessingEnabled(voiceProcessingEnabled) }
    }
    @Published var earlyStartWhileSpeaking = SessionController.loadEarlyStartWhileSpeaking() {
        didSet { SessionController.saveEarlyStartWhileSpeaking(earlyStartWhileSpeaking) }
    }
    @Published var riskConfirmationPreference = SessionController.loadRiskConfirmationPreference() {
        didSet {
            SessionController.saveRiskConfirmationPreference(riskConfirmationPreference)
            let isSkip = riskConfirmationPreference == .skip
            if skipActionCountdowns != isSkip { skipActionCountdowns = isSkip }
        }
    }
    @Published var skipActionCountdowns = UserDefaults.standard.bool(forKey: PreferenceKey.skipActionCountdowns) {
        didSet {
            UserDefaults.standard.set(skipActionCountdowns, forKey: PreferenceKey.skipActionCountdowns)
            if skipActionCountdowns, riskConfirmationPreference != .skip {
                riskConfirmationPreference = .skip
            } else if !skipActionCountdowns, riskConfirmationPreference == .skip {
                riskConfirmationPreference = .countdown
            }
        }
    }
    @Published var keepScreenAwake = UserDefaults.standard.object(forKey: PreferenceKey.keepScreenAwake) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(keepScreenAwake, forKey: PreferenceKey.keepScreenAwake)
            updateIdleTimer()
        }
    }
    @Published var replyAlertMode = SessionController.loadReplyAlertMode() {
        didSet {
            SessionController.saveReplyAlertMode(replyAlertMode)
            island.alertsOnReply = replyAlertMode.alertsDynamicIsland
        }
    }
    @Published var ttsMode = SessionController.loadTTSMode() {
        didSet {
            SessionController.saveTTSMode(ttsMode)
            if ttsMode == .off { speaker.stop() }
        }
    }
    @Published var ttsRatePreset = SessionController.loadTTSRatePreset() {
        didSet { SessionController.saveTTSRatePreset(ttsRatePreset) }
    }
    @Published var userContext = SessionController.loadUserContext() {
        didSet { SessionController.saveUserContext(userContext) }
    }
    @Published private(set) var isStarting = false
    @Published private(set) var isStopping = false
    @Published private(set) var isRunning = false
    @Published private(set) var isMicMuted = false
    @Published private(set) var needsHelp = false
    @Published private(set) var requiresManualApproval = false
    @Published private(set) var sessionUsesSpeech = false
    var canConfigure: Bool { !isRunning && !isStarting && !isStopping }
    @Published private(set) var phase: Phase = .listening
    @Published private(set) var label = "待机"
    @Published private(set) var heard = ""
    @Published private(set) var lastReply = ""
    @Published private(set) var utterances: [String] = []
    @Published private(set) var transcript: [TranscriptEntry] = []
    @Published private(set) var problem = ""
    @Published private(set) var level: Float = 0

    private let mic = MicCapture()
    private let speaker = SpeechSpeaker()
    private var appleSpeech: SpeechPipeline?
    private var inputMonitor: AudioInputMonitor?
    private var speechTask: Task<Void, Never>?
    private var speechName = "off"
    private let island = IslandController()
    private var replyState = ReplyPresentationState()
    private var replyHoldUntil = Date.distantPast
    private var replyHoldTimer: Task<Void, Never>?
    private var recognizer: (any SpeechRecognizing)?
    private var loop: AgentLoop?
    private var phone: RunnerClient?
    private var work: [Task<Void, Never>] = []
    private var meter: Timer?
    private var startup: Task<Void, Error>?
    private var startedAt: Date?
    private var modelName = ""
    private var lastTask: TaskMetrics?
    private var log = SessionLog()
    private var textBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var isManuallyMuted = false

    var currentIslandActivityID: String? { island.currentActivityID }
    private var isAutoMuted = false
    private var isTTSMuted = false
    private var voiceProcessingFallbackTriggered = false
    private var speechStreamPaused = false
    private var muteSyncGeneration = 0
    private var lastCountdown: Int?
    private var lastIsReply = false

    private init() {
        island.alertsOnReply = replyAlertMode.alertsDynamicIsland
        speaker.onWillStartSpeaking = { [weak self] in
            self?.setTTSMute(true)
        }
        speaker.onDidFinishSpeaking = { [weak self] in
            self?.setTTSMute(false)
        }
        NotificationCenter.default.addObserver(forName: .stardiveStopRequested, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.stop() }
        }
        NotificationCenter.default.addObserver(forName: .stardiveCancelRequested, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.cancelConfirmation() }
        }
        NotificationCenter.default.addObserver(forName: .stardiveApproveRiskRequested, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.approveConfirmation() }
        }
        NotificationCenter.default.addObserver(forName: .stardiveToggleMicMuteRequested, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.toggleMicMute() }
        }
        NotificationCenter.default.addObserver(forName: .stardiveResumeRequested, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.resumeFromHelp() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateIdleTimer() }
        }
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = keepScreenAwake && (isRunning || isStarting)
    }

    // MARK: - Lifecycle

    func settingsDidChange() {
        if canConfigure { problem = "" }
    }

    enum BackgroundStartOutcome: Equatable {
        case startedInBackground
        case needsForegroundActivation
        case failed
    }

    nonisolated static func isBackgroundAudioActivationDenied(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSOSStatusErrorDomain else { return false }
        switch nsError.code {
        case 561015905, // '!pla' AVAudioSessionErrorCodeCannotStartPlaying
             561145187, // '!rec' AVAudioSessionErrorCodeCannotStartRecording
             560557684, // '!int' AVAudioSessionErrorCodeCannotInterruptOthers
             561017449, // '!pri' AVAudioSessionErrorCodeInsufficientPriority
             1768841571: // 'inac' AVAudioSessionErrorCodeSessionNotActive
            return true
        default:
            return false
        }
    }

    /// Fast non-blocking startup for `AudioRecordingIntent` (Action Button / Shortcuts).
    /// Synchronously starts the Dynamic Island Live Activity and activates input-only `.record`
    /// Background Audio inside `perform()` (with bounded short retries for Live Activity XPC /
    /// Action Button chime settling), then connects iCTRL and speech recognition asynchronously.
    @discardableResult
    func startFromBackgroundIntent(allowForegroundFallback: Bool = false) async -> BackgroundStartOutcome {
        guard canConfigure else { return .startedInBackground }
        prepareSessionState(listening: true, logLine: "session started (background intent)")

        // 1. Check microphone permission synchronously (never prompt in background).
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            break
        case .denied:
            await failBackgroundIntentStart(Failure.microphoneDenied)
            return .failed
        case .undetermined:
            await failBackgroundIntentStart(Failure.microphoneNeedsForegroundGrant)
            return .failed
        @unknown default:
            break
        }

        // 2. Validate model & speech credentials synchronously (0ms keychain check) before priming audio.
        let model: any ActionModel
        do {
            model = try makeModel()
            try prepareSpeech()
        } catch {
            await failBackgroundIntentStart(error)
            return .failed
        }

        // 3. Synchronously request Live Activity FIRST, then activate background `.record` audio
        //    inside `perform()`'s authorization window with brief async retries if SpringBoard is
        //    still committing the Live Activity XPC registration or Action Button press chime.
        island.startImmediate(.init(phase: .thinking, label: "启动中", heard: ""))
        var audioStarted = false
        var lastAudioError: Error?
        let retryDelaysMs = [0, 80, 180, 320]
        for delayMs in retryDelaysMs {
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
                if !island.isShowing {
                    island.startImmediate(.init(phase: .thinking, label: "启动中", heard: ""))
                }
            }
            do {
                try mic.start(.meterOnly, voiceProcessing: false, preferRecordOnly: true)
                audioStarted = true
                break
            } catch {
                lastAudioError = error
                guard Self.isBackgroundAudioActivationDenied(error) else { break }
            }
        }
        if !audioStarted {
            let error = lastAudioError ?? NSError(domain: NSOSStatusErrorDomain, code: 561015905)
            if allowForegroundFallback && Self.isBackgroundAudioActivationDenied(error) {
                isStarting = false
                updateIdleTimer()
                await teardown()
                await island.end()
                label = "待机"
                return .needsForegroundActivation
            }
            await failBackgroundIntentStart(error)
            return .failed
        }

        // 4. Finish iCTRL + speech WebSocket handshakes asynchronously after `perform()` returns.
        let bgStartup = Task<Void, Error> { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.startup = nil
                self.isStarting = false
                self.updateIdleTimer()
            }
            do {
                try Task.checkCancellation()
                let phone = try await self.connectRunner()
                try Task.checkCancellation()
                self.phone = phone
                let config = Self.makeLoopConfig(
                    parallelListening: self.parallelListening,
                    earlyStartWhileSpeaking: self.earlyStartWhileSpeaking,
                    skipActionCountdowns: self.skipActionCountdowns,
                    userContext: self.userContext,
                    speechMode: self.speechDuringTaskMode,
                    stepLimit: self.stepLimit,
                    visionPolicy: self.visionPolicy,
                    riskConfirmationMode: self.riskConfirmationPreference.loopMode,
                    contextTokenBudget: self.effectiveContextTokenBudget,
                    visualWindowFrames: self.visualWindowFrames.rawValue
                )
                let loop = AgentLoop(phone: LoggedPhone(phone: phone, log: self.log), model: model, config: config)
                self.loop = loop
                self.modelName = model.name
                try await self.startListening(loop: loop, allowPermissionPrompt: false)
                try Task.checkCancellation()
                self.follow(loop)
                self.activateRunningSession(listening: true)
            } catch {
                if !Task.isCancelled {
                    let message = self.describe(error)
                    self.problem = message
                    await ReplyNotifier.shared.postReply("无法启动语音控制：\(message)", sequence: -1, silent: false)
                }
                await self.teardown()
                await self.island.end()
                self.label = "待机"
            }
        }
        self.startup = bgStartup
        return .startedInBackground
    }

    func reportBackgroundAudioFallbackBlocked() async {
        let message = L10n.describe(NSError(domain: NSOSStatusErrorDomain, code: 561015905))
        problem = message
        await ReplyNotifier.shared.postReply("无法启动语音控制：\(message)", sequence: -1, silent: false)
    }

    private func failBackgroundIntentStart(_ error: Error) async {
        let message = describe(error)
        problem = message
        isStarting = false
        updateIdleTimer()
        await teardown()
        await island.end()
        label = "待机"
        await ReplyNotifier.shared.postReply("无法启动语音控制：\(message)", sequence: -1, silent: false)
    }

    private func prepareSessionState(listening: Bool, logLine: String) {
        isStarting = true
        updateIdleTimer()
        problem = ""
        utterances = []
        transcript = []
        lastReply = ""
        replyState = ReplyPresentationState()
        lastTask = nil
        isManuallyMuted = false
        isAutoMuted = false
        isTTSMuted = false
        voiceProcessingFallbackTriggered = false
        speechStreamPaused = false
        isMicMuted = false
        needsHelp = false
        requiresManualApproval = false
        sessionUsesSpeech = listening
        mic.setGateMuted(false)
        log.add(logLine)
        phase = .thinking
        label = "启动中"
        heard = ""
        island.alertsOnReply = replyAlertMode.alertsDynamicIsland
    }

    private func activateRunningSession(listening: Bool) {
        isRunning = true
        updateIdleTimer()
        monitorInput(listening: listening)
        startedAt = .now
        if !island.lastError.isEmpty { problem = island.lastError }
        meter?.invalidate()
        meter = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                let stats = self.mic.stats
                self.inputMonitor?.check(buffers: stats.buffers)
                if self.inputMonitor?.paused == false, self.level != stats.level {
                    self.level = stats.level
                }
            }
        }
    }

    /// `listening: false` starts a test session: the microphone runs only to keep the app alive
    /// in the background, and nothing it picks up is recognised or sent anywhere.
    func start(listening: Bool = true, fromBackground: Bool = false) async {
        if fromBackground && listening {
            await startFromBackgroundIntent()
            return
        }
        guard canConfigure else { return }
        let runningInBackground = fromBackground || UIApplication.shared.applicationState == .background
        prepareSessionState(listening: listening, logLine: runningInBackground ? "session started (background)" : "session started")
        defer {
            startup = nil
            isStarting = false
            updateIdleTimer()
        }
        let startup = Task {
            island.startImmediate(.init(phase: .thinking, label: "启动中", heard: ""))
            try Task.checkCancellation()

            if runningInBackground {
                switch AVAudioApplication.shared.recordPermission {
                case .granted:
                    break
                case .denied:
                    throw Failure.microphoneDenied
                case .undetermined:
                    throw Failure.microphoneNeedsForegroundGrant
                @unknown default:
                    break
                }
            } else {
                guard await AVAudioApplication.requestRecordPermission() else { throw Failure.microphoneDenied }
                try Task.checkCancellation()
                if replyAlertMode.postsNotificationBanner || riskConfirmationPreference == .manualApproval {
                    _ = await ReplyNotifier.shared.requestAuthorizationIfNeeded()
                    try Task.checkCancellation()
                }
            }

            if runningInBackground {
                try mic.start(.meterOnly, voiceProcessing: false, preferRecordOnly: true)
            }

            let model = try makeModel()
            if listening { try prepareSpeech() }
            try Task.checkCancellation()

            let phone = try await connectRunner()
            try Task.checkCancellation()
            self.phone = phone
            let config = Self.makeLoopConfig(
                parallelListening: parallelListening,
                earlyStartWhileSpeaking: earlyStartWhileSpeaking,
                skipActionCountdowns: skipActionCountdowns,
                userContext: userContext,
                speechMode: speechDuringTaskMode,
                stepLimit: stepLimit,
                visionPolicy: visionPolicy,
                riskConfirmationMode: riskConfirmationPreference.loopMode,
                contextTokenBudget: effectiveContextTokenBudget,
                visualWindowFrames: visualWindowFrames.rawValue
            )
            let loop = AgentLoop(phone: LoggedPhone(phone: phone, log: log), model: model, config: config)
            self.loop = loop
            modelName = model.name
            if listening {
                try await startListening(loop: loop, allowPermissionPrompt: !runningInBackground)
            } else {
                try mic.start(.meterOnly, voiceProcessing: effectiveVoiceProcessingEnabled, preferRecordOnly: runningInBackground)
                log.add("test session: speech is not recognised")
            }
            follow(loop)
        }
        self.startup = startup
        do {
            try await startup.value
            if startup.isCancelled { throw CancellationError() }
        } catch {
            if !startup.isCancelled {
                let message = describe(error)
                problem = message
                if runningInBackground {
                    await ReplyNotifier.shared.postReply("无法启动语音控制：\(message)", sequence: -1, silent: false)
                }
            }
            await teardown()
            await island.end()
            label = "待机"
            return
        }

        activateRunningSession(listening: listening)
    }

    func stop() async {
        if let startup {
            startup.cancel()
            await recognizer?.stop()
            _ = try? await startup.value
            return
        }
        guard isRunning else { return }
        isStopping = true
        defer { isStopping = false }
        isRunning = false
        updateIdleTimer()
        await teardown()
        replyState.activeReply = nil
        level = 0
        label = "待机"
        await island.end()
    }

    /// Action Button / Shortcuts entry: toggles a full voice session on or off immediately without
    /// blocking `AudioRecordingIntent.perform()` on network handshakes.
    @discardableResult
    func toggleVoiceSessionFromBackgroundIntent(allowForegroundFallback: Bool = false) async -> BackgroundStartOutcome {
        if isRunning || isStarting {
            await stop()
            return .startedInBackground
        } else {
            return await startFromBackgroundIntent(allowForegroundFallback: allowForegroundFallback)
        }
    }

    /// Action Button / Shortcuts entry: toggles a full voice session on or off.
    func toggleVoiceSession(fromBackground: Bool = false) async {
        if fromBackground {
            await toggleVoiceSessionFromBackgroundIntent()
            return
        }
        if isRunning || isStarting {
            await stop()
        } else {
            await start(listening: true, fromBackground: false)
        }
    }

    private func beginTextBackgroundTaskIfNeeded() {
        guard !sessionUsesSpeech, textBackgroundTaskID == .invalid else { return }
        textBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "SiriAutoTextCommand") { [weak self] in
            Task { @MainActor in
                self?.endTextBackgroundTask()
            }
        }
    }

    private func endTextBackgroundTask() {
        guard textBackgroundTaskID != .invalid else { return }
        let id = textBackgroundTaskID
        textBackgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    /// Dispatches a text instruction immediately (from the in-app input bar or Action Button
    /// `RunTextInstructionIntent`). If no session is running yet, starts a microphone-free
    /// text-only session connected directly to iCTRL without requesting microphone permission.
    @discardableResult
    func submitTextInstruction(_ rawText: String) async -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "请输入指令内容" }
        beginTextBackgroundTaskIfNeeded()
        guard await startTextOnlyIfNeeded(), let loop else {
            endTextBackgroundTask()
            return problem.isEmpty ? "无法启动文字执行会话，请检查模型配置与 iCTRL Runner 连接。" : problem
        }
        replyState.activeReply = nil
        utterances.append(trimmed)
        transcript.append(TranscriptEntry(role: .user, text: trimmed))
        log.add("text command: \(trimmed)")
        await dispatchUtterance(trimmed, to: loop)
        return "已开始执行：\(trimmed)"
    }

    /// Connects iCTRL Runner and starts `AgentLoop` in text-only mode (no microphone permission,
    /// no audio capture, no speech recognizer) if no session is currently active.
    private func startTextOnlyIfNeeded() async -> Bool {
        if isRunning, loop != nil { return true }
        if let startup {
            _ = try? await startup.value
            return isRunning && loop != nil
        }
        guard canConfigure else { return false }

        isStarting = true
        updateIdleTimer()
        defer {
            startup = nil
            isStarting = false
            updateIdleTimer()
        }
        problem = ""
        replyState = ReplyPresentationState()
        lastTask = nil
        isManuallyMuted = false
        isAutoMuted = false
        isTTSMuted = false
        voiceProcessingFallbackTriggered = false
        speechStreamPaused = false
        isMicMuted = false
        needsHelp = false
        requiresManualApproval = false
        sessionUsesSpeech = false
        speechName = "text-only"
        log.add("text-only session started (no microphone)")
        phase = .thinking
        label = "启动中"
        heard = ""
        island.alertsOnReply = replyAlertMode.alertsDynamicIsland

        let startup = Task {
            let model = try makeModel()
            try Task.checkCancellation()
            if UIApplication.shared.applicationState == .active,
               replyAlertMode.postsNotificationBanner || riskConfirmationPreference == .manualApproval {
                _ = await ReplyNotifier.shared.requestAuthorizationIfNeeded()
                try Task.checkCancellation()
            }
            if UIApplication.shared.applicationState == .active {
                island.startImmediate(.init(phase: .thinking, label: "启动中", heard: ""))
                try Task.checkCancellation()
            }
            let phone = try await connectRunner()
            try Task.checkCancellation()
            self.phone = phone
            let config = Self.makeLoopConfig(
                parallelListening: parallelListening,
                earlyStartWhileSpeaking: false,
                skipActionCountdowns: skipActionCountdowns,
                userContext: userContext,
                speechMode: speechDuringTaskMode,
                stepLimit: stepLimit,
                visionPolicy: visionPolicy,
                riskConfirmationMode: riskConfirmationPreference.loopMode,
                contextTokenBudget: effectiveContextTokenBudget,
                visualWindowFrames: visualWindowFrames.rawValue
            )
            let loop = AgentLoop(phone: LoggedPhone(phone: phone, log: log), model: model, config: config)
            self.loop = loop
            modelName = model.name
            follow(loop)
        }
        self.startup = startup
        do {
            try await startup.value
            if startup.isCancelled { throw CancellationError() }
        } catch {
            if !startup.isCancelled { problem = describe(error) }
            await teardown()
            await island.end()
            label = "待机"
            return false
        }

        isRunning = true
        updateIdleTimer()
        startedAt = .now
        return true
    }

    /// Toggles "quiet work mode": pauses/resumes the speech recognition stream without cancelling
    /// any running `AgentLoop` task.
    func toggleMicMute() async {
        guard isRunning else { return }
        if isManuallyMuted || isAutoMuted {
            isManuallyMuted = false
            isAutoMuted = false
        } else {
            isManuallyMuted = true
        }
        await syncSpeechMuteState()
    }

    /// Sets manual mute explicitly.
    func setManualMicMute(_ muted: Bool) async {
        guard isRunning else { return }
        isManuallyMuted = muted
        if !muted { isAutoMuted = false }
        await syncSpeechMuteState()
    }

    private func setAutoMute(_ muted: Bool) {
        guard autoMuteWhileActing, sessionUsesSpeech, isRunning else { return }
        guard isAutoMuted != muted else { return }
        isAutoMuted = muted
        Task { @MainActor in
            await self.syncSpeechMuteState()
        }
    }

    /// Gates microphone audio frames during TTS playback to prevent echo feedback while strictly
    /// preserving any explicit manual mute or auto-mute state once playback finishes.
    private func setTTSMute(_ muted: Bool) {
        guard isTTSMuted != muted else { return }
        isTTSMuted = muted
        let effectiveMuted = SpeechSpeaker.effectiveMicMuted(
            manual: isManuallyMuted,
            auto: isAutoMuted,
            tts: isTTSMuted
        )
        isMicMuted = effectiveMuted
        mic.setGateMuted(effectiveMuted)
        if effectiveMuted { level = 0 }
        if isRunning {
            refreshIslandForCurrentState()
        }
    }

    /// Synchronizes actual speech stream pause/resume and microphone frame gating against
    /// manual mute, auto-mute while acting, and TTS anti-echo mute states.
    private func syncSpeechMuteState() async {
        let shouldPauseSpeech = isManuallyMuted || isAutoMuted
        let effectiveMuted = SpeechSpeaker.effectiveMicMuted(
            manual: isManuallyMuted,
            auto: isAutoMuted,
            tts: isTTSMuted
        )
        isMicMuted = effectiveMuted
        mic.setGateMuted(effectiveMuted)
        inputMonitor?.suppressWatchdog = shouldPauseSpeech
        if effectiveMuted { level = 0 }
        refreshIslandForCurrentState()

        guard sessionUsesSpeech, isRunning else { return }
        if inputMonitor?.paused == true {
            // If the user explicitly unmutes while the audio monitor was paused/interrupted,
            // kick immediate recovery so they are never stuck on "麦克风已暂停" or "已静音".
            if !shouldPauseSpeech {
                inputMonitor?.forceRecover()
            }
            return
        }

        if shouldPauseSpeech {
            guard !speechStreamPaused else { return }
            speechStreamPaused = true
            muteSyncGeneration += 1
            let previous = detachSpeechOnly()
            await previous?.stop()
            log.add(isManuallyMuted ? "mic muted (quiet work mode)" : "mic auto-muted while acting")
        } else {
            guard speechStreamPaused, let loop else { return }
            speechStreamPaused = false
            muteSyncGeneration += 1
            let expectedGeneration = muteSyncGeneration
            var lastError: Error?
            for attempt in 0..<2 {
                do {
                    if attempt == 1 {
                        // Retry with a clean audio engine restart in case iOS deactivated the route.
                        let stale = detachInput()
                        await stale?.stop()
                        try? await Task.sleep(for: .milliseconds(250))
                        guard expectedGeneration == muteSyncGeneration, isRunning, !isManuallyMuted, !isAutoMuted else { return }
                    }
                    try prepareSpeech()
                    try await startListening(loop: loop, allowPermissionPrompt: UIApplication.shared.applicationState == .active)
                    guard expectedGeneration == muteSyncGeneration, isRunning, !isManuallyMuted, !isAutoMuted else {
                        let stale = detachSpeechOnly()
                        await stale?.stop()
                        return
                    }
                    mic.setGateMuted(isTTSMuted)
                    inputMonitor?.suppressWatchdog = false
                    problem = ""
                    log.add("mic unmuted (speech stream resumed)")
                    return
                } catch {
                    lastError = error
                }
            }
            if let lastError {
                // Never flip `isManuallyMuted = true` on a transient resume failure — keep
                // speechStreamPaused accurate and let the user retry or monitor recover cleanly.
                speechStreamPaused = true
                isMicMuted = true
                mic.setGateMuted(true)
                log.add("failed to resume speech stream: \(lastError)")
                problem = describe(lastError)
                refreshIslandForCurrentState()
            }
        }
    }

    private func teardown() async {
        meter?.invalidate()
        meter = nil
        inputMonitor?.stop()
        inputMonitor = nil
        work.forEach { $0.cancel() }
        work = []
        replyHoldTimer?.cancel()
        replyHoldTimer = nil
        replyHoldUntil = .distantPast
        endTextBackgroundTask()
        speaker.stop()
        muteSyncGeneration += 1
        isManuallyMuted = false
        isAutoMuted = false
        isTTSMuted = false
        voiceProcessingFallbackTriggered = false
        speechStreamPaused = false
        isMicMuted = false
        needsHelp = false
        requiresManualApproval = false
        sessionUsesSpeech = false
        mic.setGateMuted(false)
        ReplyNotifier.shared.clearNeedHelpRequest()
        ReplyNotifier.shared.clearRiskApprovalRequest()
        let recognizer = detachInput()
        speechName = "off"
        let previous = loop
        loop = nil
        phone = nil
        await previous?.stop()
        await recognizer?.stop()
    }

    private func detachSpeechOnly() -> (any SpeechRecognizing)? {
        speechTask?.cancel()
        speechTask = nil
        appleSpeech?.stop()
        appleSpeech = nil
        mic.setOutput(.meterOnly)
        mic.setGateMuted(true)
        let previous = recognizer
        recognizer = nil
        return previous
    }

    private func detachInput() -> (any SpeechRecognizing)? {
        speechTask?.cancel()
        speechTask = nil
        mic.stop()
        appleSpeech?.stop()
        appleSpeech = nil
        let previous = recognizer
        recognizer = nil
        return previous
    }

    private var effectiveVoiceProcessingEnabled: Bool {
        voiceProcessingEnabled && !voiceProcessingFallbackTriggered
    }

    private func monitorInput(listening: Bool) {
        inputMonitor = AudioInputMonitor(engine: { [weak self] in self?.mic.engine }, pause: { [weak self] in
            guard let self, self.loop != nil else { return }
            // If hardware VPIO stalled with zero buffers or triggered a route drop, automatically
            // fall back to standard capture on recovery so the mic never loops in paused state.
            if self.mic.isVoiceProcessingActive {
                self.voiceProcessingFallbackTriggered = true
                self.log.add("voice processing stalled/interrupted; falling back to standard mic capture")
            }
            // Detach only the microphone/recognizer during a route blip or transient system audio
            // interruption — NEVER kill an active AI task running on the phone!
            let previous = self.detachInput()
            self.level = 0
            if self.phase == .listening {
                self.show(.thinking, "麦克风恢复中", heard: "音频路由切换中，即将自动恢复。")
            }
            Task {
                await previous?.stop()
            }
        }, resume: { [weak self] in
            guard let self, self.isRunning, let loop = self.loop else { throw CancellationError() }
            let shouldPauseSpeech = self.isManuallyMuted || self.isAutoMuted
            if listening, !shouldPauseSpeech {
                self.speechStreamPaused = false
                try self.prepareSpeech()
                try await self.startListening(loop: loop, allowPermissionPrompt: UIApplication.shared.applicationState == .active)
                self.isMicMuted = self.isTTSMuted
                self.mic.setGateMuted(self.isTTSMuted)
                self.inputMonitor?.suppressWatchdog = false
            } else {
                self.speechStreamPaused = listening
                let effectiveMuted = SpeechSpeaker.effectiveMicMuted(
                    manual: self.isManuallyMuted,
                    auto: self.isAutoMuted,
                    tts: self.isTTSMuted
                )
                self.isMicMuted = effectiveMuted
                self.mic.setGateMuted(effectiveMuted)
                self.inputMonitor?.suppressWatchdog = shouldPauseSpeech
                let isBackground = UIApplication.shared.applicationState != .active
                try self.mic.start(
                    .meterOnly,
                    voiceProcessing: isBackground ? false : self.effectiveVoiceProcessingEnabled,
                    preferRecordOnly: isBackground
                )
            }
            if self.phase == .listening || self.label == "麦克风恢复中" || self.label == "麦克风已暂停" {
                self.show(.listening, self.isMicMuted ? "已静音" : "聆听中", heard: "")
            } else {
                self.refreshIslandForCurrentState()
            }
        }, fail: { [weak self] message in
            guard let self, let loop = self.loop else { return }
            self.problem = message
            Task { [weak self] in
                guard self?.loop === loop else { return }
                await self?.stop()
            }
        })
    }

    // MARK: - Parts

    /// Only Automatic may send a request to a different model after a failure.
    private func makeModel() throws -> any ActionModel {
        try makeModel(for: actionChoice, namespace: "")
    }

    private func makeModel(for choice: ActionChoice, namespace: String = "") throws -> any ActionModel {
        let log = log
        func loggedChat(_ model: ChatCompletionsActionModel) -> LoggedActionModel {
            Task.detached(priority: .utility) { await model.warmUp() }
            return LoggedActionModel(model: model, log: log)
        }
        func loggedResponses(_ model: OpenAIResponsesActionModel) -> LoggedActionModel {
            Task.detached(priority: .utility) { await model.warmUp() }
            return LoggedActionModel(model: model, log: log)
        }

        switch choice {
        case .chatGPT(let modelID):
            guard ChatGPTAuth.isSignedIn else { throw Failure.chatGPTNotSignedIn }
            actionCatalog.reloadChatGPTModels()
            let config = OpenAIResponsesActionModel.Configuration(
                model: modelID,
                name: "chatgpt/\(modelID)",
                reasoningEffort: actionCatalog.resolvedEffort(for: choice, namespace: namespace),
                reasoningProfile: actionCatalog.reasoningProfile(for: choice)
            )
            let direct = OpenAIResponsesActionModel(config) { try await ChatGPTAuth.shared.validAccessToken() }
            return RetryingActionModel(loggedResponses(direct))

        case .openAI(let modelID):
            guard let key = SecretStore.get(.openai) else { throw Failure.missingKey("OpenAI 官方") }
            let direct = OpenAIResponsesActionModel(
                baseURL: KeyProvider.resolvedOpenAIBaseURL(),
                apiKey: key,
                model: modelID,
                name: "openai/\(modelID)",
                reasoningEffort: actionCatalog.resolvedEffort(for: choice, namespace: namespace),
                reasoningProfile: actionCatalog.reasoningProfile(for: choice)
            )
            return RetryingActionModel(loggedResponses(direct))

        case .gemini(let modelID):
            guard let key = SecretStore.get(.gemini) else { throw Failure.missingKey("Google Gemini 官方") }
            let direct = ChatCompletionsActionModel.geminiModel(
                id: modelID,
                apiKey: key,
                effort: actionCatalog.resolvedEffort(for: choice, namespace: namespace),
                reasoningProfile: actionCatalog.reasoningProfile(for: choice)
            )
            return RetryingActionModel(loggedChat(direct))

        case .model:
            guard let openRouter = SecretStore.get(.openrouter) else { throw Failure.missingKey("OpenRouter") }
            let models = actionCatalog.actionModels(for: choice, apiKey: openRouter, namespace: namespace)
            return RetryingActionModel(loggedChat(models.primary))

        case .automatic:
            if let openRouter = SecretStore.get(.openrouter) {
                let models = actionCatalog.actionModels(for: .automatic, apiKey: openRouter, namespace: namespace)
                let primary = RetryingActionModel(loggedChat(models.primary))
                if let fallback = models.fallback {
                    return FallbackActionModel(primary: primary, secondary: loggedChat(fallback))
                }
                return primary
            }
            if ChatGPTAuth.isSignedIn {
                actionCatalog.reloadChatGPTModels()
                let cached = actionCatalog.chatGPTModels
                let primaryID = cached.first?.id ?? OpenAIActionPreset.gpt61Terra.rawValue
                let fallbackID = cached.dropFirst().first?.id ?? OpenAIActionPreset.gpt6Luna.rawValue
                let primaryProfile = actionCatalog.reasoningProfile(for: .chatGPT(primaryID))
                let primaryModel = OpenAIResponsesActionModel(.init(
                    model: primaryID,
                    name: "chatgpt/\(primaryID)",
                    reasoningEffort: primaryProfile.recommendedFastEffort,
                    reasoningProfile: primaryProfile
                )) {
                    try await ChatGPTAuth.shared.validAccessToken()
                }
                if fallbackID != primaryID {
                    let fallbackProfile = actionCatalog.reasoningProfile(for: .chatGPT(fallbackID))
                    let fallbackModel = OpenAIResponsesActionModel(.init(
                        model: fallbackID,
                        name: "chatgpt/\(fallbackID)",
                        reasoningEffort: fallbackProfile.recommendedFastEffort,
                        reasoningProfile: fallbackProfile
                    )) {
                        try await ChatGPTAuth.shared.validAccessToken()
                    }
                    return FallbackActionModel(
                        primary: RetryingActionModel(loggedResponses(primaryModel)),
                        secondary: loggedResponses(fallbackModel)
                    )
                }
                return RetryingActionModel(loggedResponses(primaryModel))
            }
            if let openAIKey = SecretStore.get(.openai) {
                let baseURL = KeyProvider.resolvedOpenAIBaseURL()
                let primaryModel = OpenAIResponsesActionModel(
                    baseURL: baseURL,
                    apiKey: openAIKey,
                    model: OpenAIActionPreset.gpt61Terra.rawValue,
                    reasoningEffort: OpenAIActionPreset.gpt61Terra.defaultReasoningEffort
                )
                let fallbackModel = OpenAIResponsesActionModel(
                    baseURL: baseURL,
                    apiKey: openAIKey,
                    model: OpenAIActionPreset.gpt6Luna.rawValue,
                    reasoningEffort: OpenAIActionPreset.gpt6Luna.defaultReasoningEffort
                )
                return FallbackActionModel(
                    primary: RetryingActionModel(loggedResponses(primaryModel)),
                    secondary: loggedResponses(fallbackModel)
                )
            }
            if let geminiKey = SecretStore.get(.gemini) {
                let primary = ChatCompletionsActionModel.geminiModel(
                    id: GeminiActionPreset.gemini38Flash.rawValue,
                    apiKey: geminiKey,
                    effort: GeminiActionPreset.gemini38Flash.defaultReasoningEffort
                )
                let fallback = ChatCompletionsActionModel.geminiModel(
                    id: GeminiActionPreset.gemini35FlashLite.rawValue,
                    apiKey: geminiKey,
                    effort: GeminiActionPreset.gemini35FlashLite.defaultReasoningEffort
                )
                return FallbackActionModel(
                    primary: RetryingActionModel(loggedChat(primary)),
                    secondary: loggedChat(fallback)
                )
            }
            let primary: (any ActionModel)? = SecretStore.get(.cerebras).map { RetryingActionModel(loggedChat(.inkling(apiKey: $0))) }
            let secondary: (any ActionModel)? = SecretStore.get(.gmi).map { loggedChat(.terra(apiKey: $0)) }
            switch (primary, secondary) {
            case let (primary?, secondary?): return FallbackActionModel(primary: primary, secondary: secondary)
            case let (model?, nil), let (nil, model?): return model
            case (nil, nil): throw Failure.noModelKey
            }
        }
    }

    /// Uses the stored pairing with the on-phone runner, or asks the user to approve a new one.
    private func connectRunner() async throws -> RunnerClient {
        if let stored = SecretStore.get(.runner),
           let credentials = try? JSONDecoder().decode(RunnerCredentials.self, from: Data(stored.utf8)) {
            let client = RunnerClient(credentials: credentials)
            do {
                _ = try await client.call("device_info", timeout: 5)
                return client
            } catch RunnerError.unauthorized {
                // The runner no longer knows this key; pair again below.
                SecretStore.remove(.runner)
            } catch RunnerError.unreachable, RunnerError.timeout {
                // Cold background wake can transiently drop the very first loopback call;
                // retry this idempotent health check once before failing.
                try await Task.sleep(for: .milliseconds(250))
                try Task.checkCancellation()
                do {
                    _ = try await client.call("device_info", timeout: 10)
                    return client
                } catch RunnerError.unauthorized {
                    SecretStore.remove(.runner)
                }
            }
        }
        show(.confirming, "配对中", heard: "请在顶部的 iCTRL 通知中长按并点击“允许”完成配对。")
        let client = RunnerClient(credentials: nil)
        let credentials = try await client.pair(clientName: "Siri Auto")
        SecretStore.set(String(decoding: try JSONEncoder().encode(credentials), as: UTF8.self), for: .runner)
        // Negotiate runner capabilities (such as `fast_observe`) and prime screen geometry now.
        _ = try? await client.call("device_info")
        show(.thinking, "启动中", heard: "")
        return client
    }

    private func prepareSpeech() throws {
        switch voiceChoice {
        case .automatic, .soniox:
            if let key = SecretStore.get(.soniox) {
                let hints = speechLanguage.sonioxLanguageHints(devicePreferred: Self.preferredSpeechLanguages())
                recognizer = SonioxSpeechRecognizer(apiKey: key, languageHints: hints)
                speechName = "soniox"
            } else if voiceChoice == .soniox {
                throw Failure.missingKey("Soniox")
            } else {
                speechName = "apple"
            }
        case .apple:
            speechName = "apple"
        case .openRouter(let model):
            guard let key = SecretStore.get(.openrouter) else { throw Failure.missingKey("OpenRouter") }
            recognizer = OpenRouterSpeechRecognizer(
                apiKey: key,
                model: model,
                languageCode: speechLanguage.openRouterLanguageCode
            )
            speechName = model.rawValue
        case .openAI(let model):
            guard let key = SecretStore.get(.openai) else { throw Failure.missingKey("OpenAI 官方") }
            recognizer = OpenAISpeechRecognizer(
                apiKey: key,
                model: model,
                baseURL: KeyProvider.resolvedOpenAIBaseURL(),
                language: speechLanguage.openAILanguageCode,
                prompt: speechLanguage.openAIPrompt
            )
            speechName = "openai/\(model.rawValue)"
        case .gemini(let model):
            guard let key = SecretStore.get(.gemini) else { throw Failure.missingKey("Google Gemini 官方") }
            recognizer = GeminiSpeechRecognizer(
                apiKey: key,
                model: model,
                languageCodes: speechLanguage.geminiLanguageCodes,
                customVocabulary: speechLanguage.geminiCustomVocabulary
            )
            speechName = "gemini/\(model.rawValue)"
        }
    }

    private static func preferredSpeechLanguages() -> [String] {
        var hints: [String] = []
        for identifier in Locale.preferredLanguages.prefix(3) {
            let code = Locale(identifier: identifier).language.languageCode?.identifier ?? ""
            if !code.isEmpty, !hints.contains(code) { hints.append(code) }
        }
        if !hints.contains("en") { hints.append("en") }
        return hints
    }

    private func startListening(loop: AgentLoop, allowPermissionPrompt: Bool = true) async throws {
        guard let recognizer else {
            try await SpeechPipeline.ensurePermissions(allowPrompt: allowPermissionPrompt)
            try Task.checkCancellation()
            let appleSpeech = SpeechPipeline(localeIdentifier: speechLanguage.appleLocaleIdentifier)
            self.appleSpeech = appleSpeech
            appleSpeech.onPartial = { [weak self, weak appleSpeech] text in
                Task { @MainActor in
                    guard let appleSpeech, self?.appleSpeech === appleSpeech else { return }
                    await self?.receive(.partial(text), from: loop)
                }
            }
            appleSpeech.onUtterance = { [weak self, weak appleSpeech] text in
                Task { @MainActor in
                    guard let appleSpeech, self?.appleSpeech === appleSpeech else { return }
                    await self?.receive(.utterance(text), from: loop)
                }
            }
            if !mic.setOutput(.native(appleSpeech.append)) {
                let isBackground = UIApplication.shared.applicationState != .active
                try mic.start(
                    .native(appleSpeech.append),
                    voiceProcessing: isBackground ? false : effectiveVoiceProcessingEnabled,
                    preferRecordOnly: isBackground
                )
            }
            try appleSpeech.start()
            return
        }
        try await recognizer.start(sampleRate: MicCapture.outputSampleRate)
        try Task.checkCancellation()
        speechTask = Task { [weak self] in
            for await event in recognizer.events {
                guard !Task.isCancelled else { break }
                await self?.receive(event, from: loop)
            }
        }
        if !mic.setOutput(.pcm16 { audio in recognizer.append(pcm16: audio) }) {
            let isBackground = UIApplication.shared.applicationState != .active
            try mic.start(
                .pcm16 { audio in recognizer.append(pcm16: audio) },
                voiceProcessing: isBackground ? false : effectiveVoiceProcessingEnabled,
                preferRecordOnly: isBackground
            )
        }
    }

    private func follow(_ loop: AgentLoop) {
        work.append(Task { [weak self] in
            for await status in loop.statuses {
                guard !Task.isCancelled else { break }
                self?.apply(status)
            }
        })
        work.append(Task { [weak self] in
            for await metrics in loop.metrics {
                guard !Task.isCancelled else { break }
                self?.handleMetrics(metrics)
            }
        })
    }

    private func handleMetrics(_ metrics: TaskMetrics) {
        lastTask = metrics
        let early = metrics.startedEarlyBy > 0
            ? String(format: ", started %.2f s before the sentence ended (%d early calls)", metrics.startedEarlyBy, metrics.earlyModelCalls)
            : ""
        log.add("task \(metrics.outcome): \(metrics.actions) actions, \(metrics.modelCalls) model calls, \(String(format: "%.2f", metrics.totalTime)) s after the sentence\(early)")

        if let proposal = metrics.savedSkillProposal {
            let saved = skillStore.save(
                name: proposal.name,
                triggerPhrases: proposal.triggers,
                summary: proposal.summary,
                dslScript: proposal.dslScript
            )
            log.add("saved skill from model proposal: \(saved.name)")
            if let index = transcript.lastIndex(where: { $0.role == .user }) {
                transcript[index].reusableScript = saved.dslScript
                transcript[index].savedSkillID = saved.id
            }
            return
        }

        if metrics.outcome == .done,
           let script = metrics.reusableScript,
           let index = transcript.lastIndex(where: { $0.role == .user }),
           transcript[index].savedSkillID == nil {
            if let existing = skillStore.match(utterance: transcript[index].text) {
                transcript[index].reusableScript = script
                transcript[index].savedSkillID = existing.id
            } else {
                transcript[index].reusableScript = script
            }
        }
    }

    @discardableResult
    func saveSkillFromTranscript(entryID: UUID) -> SavedSkill? {
        guard let index = transcript.firstIndex(where: { $0.id == entryID }),
              let script = transcript[index].reusableScript,
              !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let instruction = transcript[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = instruction.count > 22 ? String(instruction.prefix(21)) + "…" : (instruction.isEmpty ? "快捷技能" : instruction)
        let saved = skillStore.save(
            name: name,
            triggerPhrases: instruction.isEmpty ? [name] : [instruction],
            summary: lastReply.isEmpty ? instruction : lastReply,
            dslScript: script
        )
        transcript[index].savedSkillID = saved.id
        log.add("saved skill from transcript: \(saved.name)")
        return saved
    }

    // MARK: - Events

    private func dispatchUtterance(_ text: String, to loop: AgentLoop) async {
        if let skill = skillStore.match(utterance: text) {
            skillStore.recordRun(skill.id)
            log.add("matched saved skill '\(skill.name)' for utterance")
            if let index = transcript.lastIndex(where: { $0.role == .user }) {
                transcript[index].reusableScript = skill.dslScript
                transcript[index].savedSkillID = skill.id
            }
            await loop.runSkill(name: skill.name, script: skill.dslScript, fallbackInstruction: text)
            return
        }
        await loop.handle(utterance: text)
    }

    private func receive(_ event: SpeechEvent, from loop: AgentLoop) async {
        guard self.loop === loop else { return }
        switch event {
        case .partial(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if phase == .listening, !trimmed.isEmpty, Date.now >= replyHoldUntil {
                replyState.activeReply = nil
                show(.listening, "聆听中", heard: text)
            }
            await loop.handle(partial: text)
        case .utterance(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                replyState.activeReply = nil
                utterances.append(text)
                transcript.append(TranscriptEntry(role: .user, text: text))
            }
            log.add("heard: \(text)")
            await dispatchUtterance(text, to: loop)
        case .failed(let reason):
            log.add("speech failed: \(reason)")
            problem = L10n.translateSystemMessage(reason)
            await stop()
        }
    }

    /// Sends text through the loop as if it had been spoken. For tests.
    func inject(utterance text: String) async {
        guard let loop, !text.isEmpty else { return }
        replyState.activeReply = nil
        utterances.append(text)
        transcript.append(TranscriptEntry(role: .user, text: text))
        log.add("injected: \(text)")
        await dispatchUtterance(text, to: loop)
    }

    /// Sends an unfinished transcript through the loop as if the user were still speaking. For tests.
    func inject(partial text: String) async {
        guard let loop, !text.isEmpty else { return }
        if phase == .listening {
            replyState.activeReply = nil
            show(.listening, "聆听中", heard: text)
        }
        await loop.handle(partial: text)
    }

    /// What the session sees on the phone right now: the numbered element list the model would
    /// get, and how long the read took. For tests.
    func look() async -> [String: Any] {
        guard let phone else { return ["error": "no session is running"] }
        let began = Date()
        do {
            let seen = try await phone.observe(includeImage: true)
            return [
                "took_ms": Int(Date().timeIntervalSince(began) * 1000),
                "app": seen.appBundleID,
                "size": [seen.width, seen.height],
                "image_bytes": seen.jpeg?.count ?? 0,
                "elements": seen.elements.map { "\($0.index) \($0.kind) \"\($0.label)\" at \(Int($0.x + $0.width / 2)),\(Int($0.y + $0.height / 2))" },
            ]
        } catch {
            return ["error": String(describing: error)]
        }
    }

    func approveConfirmation() async {
        requiresManualApproval = false
        ReplyNotifier.shared.clearRiskApprovalRequest()
        await loop?.approvePendingConfirmation()
    }

    func cancelConfirmation() async {
        requiresManualApproval = false
        ReplyNotifier.shared.clearRiskApprovalRequest()
        await loop?.cancelPendingConfirmation()
    }

    func resumeFromHelp() async {
        needsHelp = false
        ReplyNotifier.shared.clearNeedHelpRequest()
        await loop?.resumeFromHelp()
    }

    func clearMemory() async {
        utterances = []
        transcript = []
        lastReply = ""
        replyState.activeReply = nil
        replyHoldUntil = .distantPast
        replyHoldTimer?.cancel()
        replyHoldTimer = nil
        lastTask = nil
        ReplyNotifier.shared.clearDeliveredReplies()
        log.add("memory cleared")
        if let loop {
            await loop.clearMemory()
        } else if !isRunning && !isStarting {
            heard = ""
        }
    }

    private func apply(_ status: AgentStatus) {
        guard inputMonitor?.paused != true else { return }
        if autoMuteWhileActing && sessionUsesSpeech {
            switch status.phase {
            case .acting:
                // Only auto-mute while actively executing on the phone (NOT during `.thinking`),
                // so mid-sentence early start never cuts off the user's microphone before they finish speaking.
                setAutoMute(true)
            case .listening, .done, .error, .confirming:
                setAutoMute(false)
            case .thinking:
                break
            }
        }
        if !sessionUsesSpeech, status.phase == .listening || status.phase == .done || status.phase == .error {
            endTextBackgroundTask()
        }
        let presented = Self.reduceStatus(status, lastUtterance: utterances.last, state: &replyState)
        if presented.requiresManualApproval {
            let detail = presented.heard
            if !requiresManualApproval {
                log.add("manual approval requested: \(detail)")
                let prompt = detail.isEmpty ? "有高风险操作等待你确认。" : "请确认是否执行：\(detail)"
                speaker.speak(prompt, mode: ttsMode, rate: ttsRatePreset.rate)
                Task {
                    await ReplyNotifier.shared.postRiskApprovalRequest(detail)
                }
            }
        } else if requiresManualApproval {
            ReplyNotifier.shared.clearRiskApprovalRequest()
        }
        if presented.needsHelp {
            let reason = presented.heard
            if !needsHelp {
                log.add("need_help: \(reason)")
                let prompt = reason.isEmpty ? "需要你处理当前验证后点击继续。" : "需要协助：\(reason)"
                speaker.speak(prompt, mode: ttsMode, rate: ttsRatePreset.rate)
                Task {
                    await ReplyNotifier.shared.postNeedHelpRequest(reason)
                }
            }
        } else if needsHelp {
            ReplyNotifier.shared.clearNeedHelpRequest()
        }
        if let reply = presented.newReplyText {
            lastReply = reply
            transcript.append(TranscriptEntry(role: .assistant, text: reply))
            log.add("ai reply: \(reply)")
            speaker.speak(reply, mode: ttsMode, rate: ttsRatePreset.rate)
            let holdSeconds = IslandController.minimumReplyHoldDuration
            replyHoldUntil = .now.addingTimeInterval(holdSeconds)
            replyHoldTimer?.cancel()
            replyHoldTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(holdSeconds))
                guard !Task.isCancelled, let self, self.isRunning else { return }
                if self.phase == .done, self.label == "AI 回复", let active = self.replyState.activeReply {
                    self.show(.listening, "聆听中", heard: active, isReply: true, replySequence: self.replyState.replySequence)
                }
            }
            let shouldPostBanner = replyAlertMode.postsNotificationBanner
                || (replyAlertMode == .dynamicIsland && !island.isShowing)
            if shouldPostBanner {
                let sequence = presented.replySequence
                Task {
                    await ReplyNotifier.shared.postReply(reply, sequence: sequence, silent: true)
                }
            }
        }
        // Keep the "AI 回复" state visible for at least 5 seconds before returning to "聆听中".
        if presented.phase == .listening, presented.isReply, Date.now < replyHoldUntil,
           let active = replyState.activeReply {
            show(.done, "AI 回复", heard: active, isReply: true, replySequence: presented.replySequence)
            return
        }
        if presented.countdown != nil || presented.requiresManualApproval || presented.needsHelp || presented.phase == .error {
            replyHoldUntil = .distantPast
            replyHoldTimer?.cancel()
            replyHoldTimer = nil
        }
        show(
            presented.phase,
            presented.label,
            heard: presented.heard,
            countdown: presented.countdown,
            isReply: presented.isReply,
            replySequence: presented.replySequence,
            needsHelp: presented.needsHelp,
            requiresManualApproval: presented.requiresManualApproval
        )
    }

    private func refreshIslandForCurrentState() {
        guard isRunning else { return }
        let displayLabel: String
        if phase == .listening {
            if !sessionUsesSpeech {
                displayLabel = "文字待命"
            } else {
                displayLabel = isMicMuted ? "已静音" : "聆听中"
            }
        } else {
            displayLabel = label
        }
        self.label = displayLabel
        island.set(.init(
            phase: phase,
            label: displayLabel,
            heard: heard,
            countdown: lastCountdown,
            isReply: lastIsReply,
            replySequence: replyState.replySequence,
            isMicMuted: isMicMuted,
            needsHelp: needsHelp,
            requiresManualApproval: requiresManualApproval
        ))
    }

    private func show(
        _ phase: Phase,
        _ label: String,
        heard: String,
        countdown: Int? = nil,
        isReply: Bool = false,
        replySequence: Int? = nil,
        needsHelp: Bool = false,
        requiresManualApproval: Bool = false
    ) {
        let resolvedLabel: String
        if phase == .listening {
            if !sessionUsesSpeech {
                resolvedLabel = "文字待命"
            } else {
                resolvedLabel = isMicMuted ? "已静音" : label
            }
        } else {
            resolvedLabel = label
        }
        self.phase = phase
        self.label = resolvedLabel
        self.heard = heard
        self.needsHelp = needsHelp
        self.requiresManualApproval = requiresManualApproval
        self.lastCountdown = countdown
        self.lastIsReply = isReply
        island.set(.init(
            phase: phase,
            label: resolvedLabel,
            heard: heard,
            countdown: countdown,
            isReply: isReply,
            replySequence: replySequence ?? replyState.replySequence,
            isMicMuted: isMicMuted,
            needsHelp: needsHelp,
            requiresManualApproval: requiresManualApproval
        ))
    }

    private func describe(_ error: Error) -> String {
        L10n.describe(error)
    }

    // MARK: - Status

    var recentTaps: [String] { log.recentTaps }

    func clearTaps() { log.clearTaps() }

    func clearProblem() { problem = "" }

    /// A snapshot for the debug server and for tests.
    func status() -> [String: Any] {
        let audio = mic.stats
        var result: [String: Any] = [
            "running": isRunning,
            "phase": phase.rawValue,
            "label": label,
            "heard": heard,
            "last_reply": lastReply,
            "reply_alert_mode": replyAlertMode.rawValue,
            "tts_mode": ttsMode.rawValue,
            "mic_muted": isMicMuted,
            "needs_help": needsHelp,
            "requires_manual_approval": requiresManualApproval,
            "risk_confirmation_mode": riskConfirmationPreference.rawValue,
            "auto_mute_while_acting": autoMuteWhileActing,
            "voice_processing_enabled": voiceProcessingEnabled,
            "voice_processing_active": mic.isVoiceProcessingActive,
            "utterances": utterances,
            "problem": problem,
            "audio_buffers": audio.buffers,
            "audio_level": audio.level,
            "model": modelName,
            "speech": speechName,
            "speech_language": speechLanguage.rawValue,
            "speech_during_task_mode": speechDuringTaskMode.rawValue,
            "step_limit": stepLimit.rawValue,
            "vision_policy": visionPolicy.rawValue,
            "parallel_listening": parallelListening,
            "early_start_while_speaking": earlyStartWhileSpeaking,
            "island_showing": island.isShowing,
            "island_updates": island.updatesSent,
            "island_error": island.lastError,
            "uptime_s": startedAt.map { Date.now.timeIntervalSince($0) } ?? 0,
            "app_state": AppState.current,
            "secrets": SecretStore.present,
            "log": log.recent,
        ]
        if let task = lastTask {
            result["last_task"] = [
                "instruction": task.instruction,
                "outcome": "\(task.outcome)",
                "first_action_emitted_s": task.firstActionEmittedAfter ?? -1,
                "first_action_performed_s": task.firstActionPerformedAfter ?? -1,
                "model_calls": task.modelCalls,
                "early_model_calls": task.earlyModelCalls,
                "started_early_by_s": task.startedEarlyBy,
                "actions": task.actions,
                "total_s": task.totalTime,
                "model_first_action_ms": task.modelTimings.map(\.firstActionMs),
                "model_first_token_ms": task.modelTimings.map(\.firstTokenMs),
            ] as [String: Any]
        }
        return result
    }
}
