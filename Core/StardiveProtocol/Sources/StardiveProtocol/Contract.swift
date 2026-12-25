import Foundation

// The contract between Stardive's parts. Each part lives in its own package under Core/ and
// depends only on this one:
//
//   RunnerClient   implements PhoneControl against the on-phone iCTRL runner
//   ActionModels   implements ActionModel against hosted models
//   SonioxSpeech   implements SpeechRecognizing against Soniox
//   AgentLoop      drives a PhoneControl with an ActionModel and reports AgentStatus

// MARK: - What the agent sees

/// A control the user can see, taken from the runner's element list.
public struct ScreenElement: Sendable, Equatable, Codable {
    /// 1-based position in the list shown to the model. `Action.tap(element:)` refers to it.
    public var index: Int
    /// The accessibility type, such as "Button", "Key", "TextField" or "Cell".
    public var kind: String
    public var label: String
    /// The accessibility identifier; empty when the element has none.
    public var identifier: String
    /// Frame in points, origin at the top left of the screen.
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public var centerX: Double { x + width / 2 }
    public var centerY: Double { y + height / 2 }

    public init(index: Int, kind: String, label: String, identifier: String = "", x: Double, y: Double, width: Double, height: Double) {
        self.index = index
        self.kind = kind
        self.label = label
        self.identifier = identifier
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// One look at the screen.
public struct Observation: Sendable, Equatable {
    /// A JPEG of the whole screen at one pixel per point, or nil when no image was requested.
    public var jpeg: Data?
    /// Screen size in points. Tap coordinates use this space.
    public var width: Double
    public var height: Double
    /// Visible elements, numbered from 1 in list order.
    public var elements: [ScreenElement]
    /// Bundle identifier of the app in front; empty when unknown.
    public var appBundleID: String
    public var keyboardVisible: Bool
    /// Top edge of the on-screen keyboard in points, when visible and known.
    public var keyboardTop: Double?
    public var capturedAt: Date

    public init(
        jpeg: Data?,
        width: Double,
        height: Double,
        elements: [ScreenElement],
        appBundleID: String = "",
        keyboardVisible: Bool = false,
        keyboardTop: Double? = nil,
        capturedAt: Date = Date()
    ) {
        self.jpeg = jpeg
        self.width = width
        self.height = height
        self.elements = elements
        self.appBundleID = appBundleID
        self.keyboardVisible = keyboardVisible
        self.keyboardTop = keyboardTop
        self.capturedAt = capturedAt
    }

    public func element(_ index: Int) -> ScreenElement? {
        elements.first { $0.index == index }
    }
}

// MARK: - What the agent does

public enum SwipeDirection: String, Sendable, Codable, CaseIterable {
    case up, down, left, right
}

/// One step decided by a model.
///
/// Models write actions as text, one per line. The line format, which `ActionModels` parses and
/// documents in its prompt, is:
///
///     tap <number>              a listed element
///     tap_xy <x> <y>            a point, in points, when no listed element fits
///     tap_text "<label>"        find and tap a control by label on the current or next screen
///     scroll_to_text "<label>"  scroll down locally until a control matching label appears, then tap it
///     double_tap <number>       double-tap a listed element
///     long_press <number>       long-press a listed element
///     clear_text                clear the focused text field
///     type "<text>"             into the focused field
///     enter                     the keyboard's Return, Search or Send key
///     swipe <up|down|left|right>
///     home
///     open "<app name>"
///     open_url "<url>"          open a URL or app deep link directly
///     wait <seconds>
///     plan "<steps>"            outline or update the concise multi-step checklist for this task
///     note "<fact>"             record key findings/progress to the persistent working scratchpad
///     need_help "<reason>"      pause and ask the user to complete Face ID, CAPTCHA, or login
///     script { ... }            run a bounded local Mini-DSL script with branches, loops, and collect
///     save_skill "<name>" "<t1|t2>" save the latest succeeded script as a reusable skill
///     confirm "<what>"          the next action is risky; the loop counts down first
///     say "<text>"              a short answer for the user
///     done "<few words>"        the instruction is complete
public enum Action: Sendable, Equatable {
    case tap(element: Int)
    case tapPoint(x: Double, y: Double)
    case tapText(label: String)
    case scrollToText(label: String)
    case doubleTap(element: Int)
    case longPress(element: Int)
    case clearText
    case type(text: String)
    case enter
    case swipe(SwipeDirection)
    case home
    case open(app: String)
    case openURL(url: String)
    case wait(seconds: Double)
    case plan(steps: String)
    case note(text: String)
    case needHelp(reason: String)
    case loadScriptGuide
    case runScript(String)
    case saveSkill(name: String, triggers: [String])
    case confirm(what: String)
    case say(text: String)
    case done(summary: String)

    /// Whether a `PhoneControl` performs this action. Meta-actions (`plan`, `note`, `needHelp`,
    /// `loadScriptGuide`, `runScript`, `saveSkill`, `confirm`, `say`, `done`) are handled locally by the loop.
    public var touchesPhone: Bool {
        switch self {
        case .plan, .note, .needHelp, .loadScriptGuide, .runScript, .saveSkill, .confirm, .say, .done: false
        default: true
        }
    }

    /// Whether this is a tap on an element or at a point.
    public var isTap: Bool {
        switch self {
        case .tap, .tapPoint: true
        default: false
        }
    }
}

/// The phone's eyes and hands.
public protocol PhoneControl: Sendable {
    /// Reads the screen. The image costs about as much time as the element list, so callers
    /// that only need elements pass `includeImage: false`.
    func observe(includeImage: Bool) async throws -> Observation

    /// Performs one action for which `touchesPhone` is true and returns once it has been sent,
    /// without waiting for the screen to settle. Element numbers in `action` refer to
    /// `observation`, the look the action was decided from. `open` is the exception to not
    /// waiting: it returns once the app is in front and has drawn its first screen.
    func perform(_ action: Action, decidedFrom observation: Observation) async throws

    /// Performs several taps (`tap` and `tapPoint` actions only), all decided from
    /// `observation`, in order, and returns once they have been sent. A phone that can send
    /// them in one go does: that costs little more than one tap. Either all are sent or, when
    /// this throws, it is unknown how many were.
    func perform(taps: [Action], decidedFrom observation: Observation) async throws

    /// Types `text` and submits (Return / Search / Send) in one runner call when supported.
    func perform(typeAndSubmit text: String, decidedFrom observation: Observation) async throws
}

public extension PhoneControl {
    /// One at a time, for a phone with no faster way.
    func perform(taps: [Action], decidedFrom observation: Observation) async throws {
        for tap in taps { try await perform(tap, decidedFrom: observation) }
    }

    /// Two calls for a phone with no combined type+submit path.
    func perform(typeAndSubmit text: String, decidedFrom observation: Observation) async throws {
        try await perform(.type(text: text), decidedFrom: observation)
        try await perform(.enter, decidedFrom: observation)
    }
}

/// An error thrown by `PhoneControl.perform` caused by a single UI action failing (for example,
/// typing with no focused field, an app not installed, or a stale element index) rather than a
/// broken runner connection. When `recoverableActionOutcome` is non-nil, `AgentLoop` records it
/// as a failed step and re-observes the screen so the model can recover instead of aborting.
public protocol RecoverablePhoneActionError: Error, Sendable {
    var recoverableActionOutcome: String? { get }
}

// MARK: - The model

/// An action already performed for the current instruction, and how it went.
public struct CompletedStep: Sendable, Equatable {
    public var action: Action
    /// For a tap, the label of what it touched on the screen it was decided from. Element
    /// numbers change from one screen to the next, so the number alone would not tell a later
    /// request what was tapped. Empty for other actions and for a tap on nothing listed.
    public var target: String
    /// "ok", or a short description of what went wrong.
    public var outcome: String

    public init(action: Action, target: String = "", outcome: String = "ok") {
        self.action = action
        self.target = target
        self.outcome = outcome
    }
}

/// One prior turn in the underlying action model's managed multi-turn conversation history.
///
/// Recent turns inside the Hot visual window keep `jpeg` so the multimodal model can directly
/// compare consecutive screenshots (e.g. detecting that a list reached its bottom or a popup did
/// not dismiss). Older turns in the Warm window strip `jpeg` while retaining a compact digest of
/// visible screen content (`screenSummary`), the model's `assistantActions`, and real `outcomes`.
public struct ConversationTurn: Sendable, Equatable {
    /// 1-based round number within the current task.
    public var turnIndex: Int
    /// Foreground app bundle ID observed on this turn.
    public var appBundleID: String
    /// Screen dimensions in points on this turn.
    public var screenWidth: Double
    public var screenHeight: Double
    /// Deduplicated visible screen content digest preserved even after the screenshot is pruned.
    public var screenSummary: String
    /// Raw JPEG screenshot kept only while this turn sits inside the Hot visual window.
    public var jpeg: Data?
    /// Canonical actions emitted by the model on this turn.
    public var assistantActions: [Action]
    /// Execution outcomes for the actions performed on this turn.
    public var outcomes: [CompletedStep]
    /// Optional user steering message delivered on this turn.
    public var userMessage: String

    public init(
        turnIndex: Int,
        appBundleID: String = "",
        screenWidth: Double = 0,
        screenHeight: Double = 0,
        screenSummary: String = "",
        jpeg: Data? = nil,
        assistantActions: [Action] = [],
        outcomes: [CompletedStep] = [],
        userMessage: String = ""
    ) {
        self.turnIndex = turnIndex
        self.appBundleID = appBundleID
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.screenSummary = screenSummary
        self.jpeg = jpeg
        self.assistantActions = assistantActions
        self.outcomes = outcomes
        self.userMessage = userMessage
    }
}

public struct ModelRequest: Sendable {
    /// What the user asked for, with any later corrections appended on new lines.
    public var instruction: String
    public var observation: Observation
    /// Steps already performed for this instruction, oldest first.
    public var history: [CompletedStep]
    /// True while the user is still speaking: `instruction` then ends with their words so far,
    /// cut off mid-sentence, and the model is asked again as they say more.
    public var sentenceUnfinished: Bool
    /// Earlier session turns and compressed rolling summary lines for cross-turn continuity.
    public var sessionMemory: [String] = []
    /// New user utterances captured in parallel while the current task is still running,
    /// so the model can decide whether to keep executing, adjust the plan, or pivot.
    public var pendingUserMessages: [String] = []
    /// Persistent user-provided profile, preferences, addresses, and task rules.
    public var userContext: String = ""
    /// Auto-compressed summary of earlier steps dropped from `history` in long-running tasks.
    public var compressedHistorySummary: String = ""
    /// True when the loop intentionally omitted the screenshot for a fast text-only decision.
    public var textOnlyMode: Bool = false
    /// Current multi-step plan saved by the AI via `plan "..."`, always pinned near the top.
    public var activePlan: String = ""
    /// Working scratchpad facts recorded by the AI via `note "..."` (or script `collect`), never pruned.
    public var scratchpad: [String] = []
    /// Short recovery hint attached when the loop detects stuck/unchanged screens or failed verification.
    public var recoveryHint: String = ""
    /// When `true`, appends the local Mini-DSL scripting & skill-saving guide to the system prompt.
    public var includeScriptGuide: Bool = false
    /// Managed multi-turn conversation history (Warm text turns + Hot visual turns) within the
    /// current task, rendered as real alternating `user` / `assistant` messages.
    public var conversationTurns: [ConversationTurn] = []
    /// Cold-tier rolling summary produced when older Warm turns are auto-compacted near budget.
    public var compactedContextSummary: String = ""

    public init(
        instruction: String,
        observation: Observation,
        history: [CompletedStep] = [],
        sentenceUnfinished: Bool = false,
        sessionMemory: [String] = [],
        pendingUserMessages: [String] = [],
        userContext: String = "",
        compressedHistorySummary: String = "",
        textOnlyMode: Bool = false,
        activePlan: String = "",
        scratchpad: [String] = [],
        recoveryHint: String = "",
        includeScriptGuide: Bool = false,
        conversationTurns: [ConversationTurn] = [],
        compactedContextSummary: String = ""
    ) {
        self.instruction = instruction
        self.observation = observation
        self.history = history
        self.sentenceUnfinished = sentenceUnfinished
        self.sessionMemory = sessionMemory
        self.pendingUserMessages = pendingUserMessages
        self.userContext = userContext
        self.compressedHistorySummary = compressedHistorySummary
        self.textOnlyMode = textOnlyMode
        self.activePlan = activePlan
        self.scratchpad = scratchpad
        self.recoveryHint = recoveryHint
        self.includeScriptGuide = includeScriptGuide
        self.conversationTurns = conversationTurns
        self.compactedContextSummary = compactedContextSummary
    }
}

public struct ModelTiming: Sendable, Equatable {
    /// Milliseconds from sending the request to the first streamed token of any kind.
    public var firstTokenMs: Double
    /// Milliseconds to the first complete action.
    public var firstActionMs: Double
    public var totalMs: Double
    public var promptTokens: Int
    public var completionTokens: Int

    public init(firstTokenMs: Double, firstActionMs: Double, totalMs: Double, promptTokens: Int = 0, completionTokens: Int = 0) {
        self.firstTokenMs = firstTokenMs
        self.firstActionMs = firstActionMs
        self.totalMs = totalMs
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
    }
}

public enum ModelEvent: Sendable, Equatable {
    /// Emitted as soon as the action's line is complete, before the model finishes its reply.
    case action(Action)
    /// Emitted once, last.
    case finished(ModelTiming)
}

/// A model that turns one look at the screen into the next actions.
public protocol ActionModel: Sendable {
    /// A short name for logs and comparisons, such as "inkling-2-small".
    var name: String { get }

    /// Streams the actions the model can decide from `request.observation`, in order. Ending the
    /// consuming task cancels the network request.
    func actions(for request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error>
}

// MARK: - Speech

public enum SpeechEvent: Sendable, Equatable {
    /// The transcript so far of the utterance in progress.
    case partial(String)
    /// A finished utterance.
    case utterance(String)
    /// Recognition stopped working; the text says why.
    case failed(String)
}

/// Streaming speech recognition fed with microphone audio.
public protocol SpeechRecognizing: AnyObject, Sendable {
    /// Delivers events until `stop()`. Read by one consumer.
    var events: AsyncStream<SpeechEvent> { get }
    /// Opens the recognizer for mono 16-bit little-endian PCM at `sampleRate` hertz.
    func start(sampleRate: Double) async throws
    /// Adds audio. Safe to call from the audio thread; never blocks.
    func append(pcm16 audio: Data)
    func stop() async
}

// MARK: - What the user is shown

public enum AgentPhase: String, Sendable, Codable {
    case listening, thinking, acting, confirming, done, error
}

/// What the Dynamic Island should show.
public struct AgentStatus: Sendable, Equatable {
    public var phase: AgentPhase
    /// One or two words, such as "Listening", "Tapping" or "Typing".
    public var label: String
    /// A longer line for the expanded island: what was heard, an answer, or what is about to happen.
    public var detail: String
    /// Seconds left before a risky action runs, while `phase` is `.confirming`.
    public var countdown: Double?
    /// True when the loop paused via `need_help` and is waiting for the user to tap Resume.
    public var waitingForHelp: Bool
    /// True when a high-risk action is paused waiting for explicit manual approval.
    public var requiresApproval: Bool

    public init(
        phase: AgentPhase,
        label: String,
        detail: String = "",
        countdown: Double? = nil,
        waitingForHelp: Bool = false,
        requiresApproval: Bool = false
    ) {
        self.phase = phase
        self.label = label
        self.detail = detail
        self.countdown = countdown
        self.waitingForHelp = waitingForHelp
        self.requiresApproval = requiresApproval
    }
}
