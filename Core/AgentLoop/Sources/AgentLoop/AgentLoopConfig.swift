import Foundation
import StardiveProtocol

/// Controls when screenshots are attached to cloud model requests alongside the element tree.
public enum VisionPolicy: String, CaseIterable, Sendable, Equatable, Codable {
    /// Always attach the screenshot (maximum visual context, highest token/latency cost).
    case always
    /// Omit screenshots when the accessibility element tree is rich and clean; automatically
    /// attach the screenshot for browsers/WebViews, sparse screens, visual questions, or retries.
    case onDemand
    /// Send only the element tree unless the screen reports zero visible elements.
    case textOnly
}

/// Controls how high-risk irreversible actions are confirmed before execution.
public enum RiskConfirmationMode: Sendable, Equatable, Codable {
    /// Counts down for `seconds` and executes automatically unless cancelled.
    case countdown(seconds: Int)
    /// Pauses indefinitely until the user explicitly taps Approve or Cancel.
    case manualApproval
    /// Executes immediately without countdown or pause.
    case skip

    private enum CodingKeys: String, CodingKey {
        case kind
        case seconds
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "countdown"
        switch kind {
        case "manualApproval":
            self = .manualApproval
        case "skip":
            self = .skip
        default:
            let seconds = try container.decodeIfPresent(Int.self, forKey: .seconds) ?? 3
            self = .countdown(seconds: max(1, seconds))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .countdown(let seconds):
            try container.encode("countdown", forKey: .kind)
            try container.encode(seconds, forKey: .seconds)
        case .manualApproval:
            try container.encode("manualApproval", forKey: .kind)
        case .skip:
            try container.encode("skip", forKey: .kind)
        }
    }
}

/// Limits and timings of an `AgentLoop`.
public struct AgentLoopConfig: Sendable {
    /// Phone actions one task may perform before it is stopped with an error. `<= 0` disables the limit.
    public var maxActions: Int
    /// Model calls one task may make before it is stopped with an error. A task always makes
    /// its first call. `<= 0` disables the limit.
    public var maxModelCalls: Int
    /// How risky actions are confirmed: countdown, manual approval, or skipped.
    public var riskConfirmationMode: RiskConfirmationMode
    /// Length of the cancellable countdown in whole seconds. Zero skips the countdown (or indicates
    /// manual approval mode when `riskConfirmationMode == .manualApproval`), while risky actions
    /// still wait for the end of the sentence.
    public var confirmationSeconds: Int {
        get {
            switch riskConfirmationMode {
            case .countdown(let seconds): max(0, seconds)
            case .manualApproval, .skip: 0
            }
        }
        set {
            riskConfirmationMode = newValue > 0 ? .countdown(seconds: newValue) : .skip
        }
    }
    /// How long "Done", an error, "Stopped" or "Cancelled" stays up before the status returns
    /// to listening.
    public var outcomePause: TimeInterval
    /// How long after a task ends an utterance still counts as a correction of it. An utterance
    /// that lands within this many seconds of the end is appended to the ended task's
    /// instruction; a later one starts a fresh task.
    public var correctionWindow: TimeInterval
    /// The oldest look taken during speech (see `AgentLoop.handle(partial:)`) that a new turn
    /// may start from, in seconds.
    public var glanceFreshness: TimeInterval
    /// How the loop waits for the screen to stop changing between model calls.
    public var settling: any ScreenSettling
    /// Whether a turn starts from the partial transcript while the user is still speaking,
    /// instead of when the utterance ends. See `AgentLoop`.
    public var startsWhileSpeaking: Bool
    /// Model calls one sentence may cost before it has ended. Later calls wait for its end.
    public var maxEarlyModelCalls: Int
    /// How long a look serves for asking the model again while the user is still speaking and
    /// nothing has been done on the phone since it was taken. An older one is replaced first.
    public var earlyLookLifetime: TimeInterval
    /// The most taps of one reply sent to the phone in a single request. See `AgentLoop`.
    public var maxTapsTogether: Int
    /// How long a tap waits for the next line of the reply, so that taps on a keypad go to the
    /// phone together. Only spent while the screen is still as the model saw it.
    public var tapGatherPause: TimeInterval
    /// When `true` (default), new speech cancels the running task immediately.
    /// When `false`, foreground listening runs in parallel without cancelling in-flight actions
    /// or model calls; finished utterances are delivered to the model via `pendingUserMessages`
    /// so the model decides whether to continue, adjust, or pivot.
    public var interruptsOnSpeech: Bool
    /// When `true`, enables smart live steering during an active task: short fillers/noise are
    /// ignored, urgent correction cues on partials freeze stale work immediately, and any real
    /// finished utterance cancels in-flight stale model calls/waits to steer onto the new direction
    /// right away while preserving full task history and session memory.
    public var steersImmediatelyOnSpeech: Bool
    /// When `true`, local `scrollDown` and `scrollUp` commands do not wipe the active task
    /// assignment or cross-turn `SessionMemory`.
    public var preservesMemoryOnScroll: Bool
    /// Maximum number of completed/halted turns retained in cross-turn `SessionMemory`.
    /// `0` disables `SessionMemory` for backwards compatibility.
    public var sessionMemoryMaxTurns: Int
    /// Maximum total characters rendered by `SessionMemory` before older turns are automatically
    /// compressed into rolling `[Earlier]` summary lines.
    public var sessionMemoryMaxChars: Int
    /// Persistent user profile, preferences, addresses, and standing instructions injected into each prompt.
    public var userContext: String
    /// Controls whether screenshots are always attached, attached on demand, or omitted when elements exist.
    public var visionPolicy: VisionPolicy
    /// Maximum age (seconds) of an observation before a tap re-verifies the element tree first.
    /// Set `<= 0` to skip pre-tap re-verification.
    public var tapFreshness: TimeInterval
    /// When `true`, performs a lightweight tree-only verification check if the model emits `done`
    /// in the same batch right after a state-changing action, preventing hallucinated completion.
    public var verifiesBeforeDone: Bool
    /// Consecutive batches whose actions leave the screen controls unchanged before forcing a
    /// screenshot and attaching a short stuck-recovery notice. `<= 0` disables stuck detection.
    public var stuckDetectionThreshold: Int
    /// Target token budget for managed multi-turn context inside the underlying action model
    /// (e.g. `128_000`, `272_000`, `512_000`, `1_000_000`). Set `<= 0` to disable multi-turn
    /// conversation history and send stateless single-user requests.
    public var contextTokenBudget: Int
    /// Maximum number of consecutive screenshots kept in the Hot visual window per request
    /// (including the current observation). E.g. `3` keeps screenshots on the 2 most recent prior
    /// turns plus the current screen so the model can natively compare frames.
    public var visualWindowFrames: Int

    public init(
        maxActions: Int = 25,
        maxModelCalls: Int = 12,
        confirmationSeconds: Int = 3,
        riskConfirmationMode: RiskConfirmationMode? = nil,
        outcomePause: TimeInterval = 1.2,
        correctionWindow: TimeInterval = 5,
        glanceFreshness: TimeInterval = 0.7,
        settling: any ScreenSettling = ElementListSettling(),
        startsWhileSpeaking: Bool = true,
        maxEarlyModelCalls: Int = 8,
        earlyLookLifetime: TimeInterval = 2,
        maxTapsTogether: Int = 8,
        tapGatherPause: TimeInterval = 0.02,
        interruptsOnSpeech: Bool = true,
        steersImmediatelyOnSpeech: Bool = false,
        preservesMemoryOnScroll: Bool = false,
        sessionMemoryMaxTurns: Int = 0,
        sessionMemoryMaxChars: Int = 3200,
        userContext: String = "",
        visionPolicy: VisionPolicy = .always,
        tapFreshness: TimeInterval = 2,
        verifiesBeforeDone: Bool = false,
        stuckDetectionThreshold: Int = 2,
        contextTokenBudget: Int = 272_000,
        visualWindowFrames: Int = 3
    ) {
        self.maxActions = maxActions
        self.maxModelCalls = maxModelCalls
        self.riskConfirmationMode = riskConfirmationMode
            ?? (confirmationSeconds > 0 ? .countdown(seconds: confirmationSeconds) : .skip)
        self.outcomePause = outcomePause
        self.correctionWindow = correctionWindow
        self.glanceFreshness = glanceFreshness
        self.settling = settling
        self.startsWhileSpeaking = startsWhileSpeaking
        self.maxEarlyModelCalls = maxEarlyModelCalls
        self.earlyLookLifetime = earlyLookLifetime
        self.maxTapsTogether = maxTapsTogether
        self.tapGatherPause = tapGatherPause
        self.interruptsOnSpeech = interruptsOnSpeech
        self.steersImmediatelyOnSpeech = steersImmediatelyOnSpeech
        self.preservesMemoryOnScroll = preservesMemoryOnScroll
        self.sessionMemoryMaxTurns = sessionMemoryMaxTurns
        self.sessionMemoryMaxChars = sessionMemoryMaxChars
        self.userContext = userContext
        self.visionPolicy = visionPolicy
        self.tapFreshness = tapFreshness
        self.verifiesBeforeDone = verifiesBeforeDone
        self.stuckDetectionThreshold = stuckDetectionThreshold
        self.contextTokenBudget = contextTokenBudget
        self.visualWindowFrames = max(1, visualWindowFrames)
    }
}
