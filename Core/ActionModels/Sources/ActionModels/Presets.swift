import Foundation

public enum OpenRouterRouting: String, CaseIterable, Sendable {
    case recommended, ultrafast, latency, throughput, price
}

public enum ActionPreset: String, CaseIterable, Sendable {
    case deepSeek = "deepseek/deepseek-v4.1-flash-1214"
    case qwen4 = "qwen/qwen4-35b-a3b"
    case glmFlash = "z-ai/glm-5.3-flash"
    case gpt6Luna = "openai/gpt-6-luna"
    case mimoFlash = "xiaomi/mimo-v2.6-flash"
    case gemini38Flash = "google/gemini-3.8-flash"
    case terra = "openai/gpt-6.1-terra"
    case gpt62Sol = "openai/gpt-6.2-sol"
    case sonnet56 = "anthropic/claude-sonnet-5.6"
    case gemini = "google/gemini-3.5-flash"
    case opus56 = "anthropic/claude-opus-5.6"
    case gpt63Astra = "openai/gpt-6.3-astra"
    case opus = "anthropic/claude-opus-5.5"

    /// Curated OpenRouter reasoning effort profile verified against live OpenRouter `/api/v1/models`.
    public var reasoningProfile: ReasoningEffortProfile {
        switch self {
        case .deepSeek:
            ReasoningEffortProfile(
                supportedEfforts: ["none", "low", "high", "max"],
                defaultEffort: "high",
                recommendedFastEffort: nil,
                mandatory: false
            )
        case .qwen4:
            ReasoningEffortProfile(
                supportedEfforts: ["none", "low", "high", "xhigh"],
                defaultEffort: "high",
                recommendedFastEffort: "low",
                mandatory: false
            )
        case .glmFlash:
            ReasoningEffortProfile(
                supportedEfforts: ["low", "high", "max"],
                defaultEffort: "max",
                recommendedFastEffort: "low",
                mandatory: true
            )
        case .gpt6Luna, .terra:
            ReasoningEffortProfile(
                supportedEfforts: ["none", "low", "medium", "high", "xhigh", "max"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: false
            )
        case .mimoFlash:
            .unsupported
        case .gemini38Flash:
            ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        case .gpt62Sol, .sonnet56, .opus56, .gpt63Astra:
            ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high", "xhigh", "max"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        case .gemini:
            ReasoningEffortProfile(
                supportedEfforts: ["minimal", "low", "medium", "high"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        case .opus:
            ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high", "xhigh", "max"],
                defaultEffort: "high",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }
    }

    public var supportedEfforts: [String] { reasoningProfile.supportedEfforts }
    public var defaultEffort: String? { reasoningProfile.defaultEffort }
    public var recommendedFastEffort: String? { reasoningProfile.recommendedFastEffort }
    public var supportsReasoningEffort: Bool { reasoningProfile.supportsReasoning }
}

/// Official OpenAI / ChatGPT direct model identifiers (without OpenRouter's `openai/` prefix).
public enum OpenAIActionPreset: String, CaseIterable, Sendable {
    case gpt6Luna = "gpt-6-luna"
    case gpt61Terra = "gpt-6.1-terra"
    case gpt62Sol = "gpt-6.2-sol"
    case gpt63Astra = "gpt-6.3-astra"
    case gpt54Mini = "gpt-5.4-mini"
    case gpt41Mini = "gpt-4.1-mini"
    case gpt4o = "gpt-4o"

    public var inputPriceUSD: String {
        switch self {
        case .gpt6Luna: "$0.10"
        case .gpt61Terra: "$1"
        case .gpt62Sol: "$2"
        case .gpt63Astra: "$8"
        case .gpt54Mini: "$0.75"
        case .gpt41Mini: "$0.40"
        case .gpt4o: "$2.50"
        }
    }

    public var outputPriceUSD: String {
        switch self {
        case .gpt6Luna: "$0.50"
        case .gpt61Terra: "$5"
        case .gpt62Sol: "$10"
        case .gpt63Astra: "$40"
        case .gpt54Mini: "$4.50"
        case .gpt41Mini: "$1.60"
        case .gpt4o: "$10"
        }
    }

    /// Official OpenAI / ChatGPT direct reasoning effort profile for this preset.
    public var reasoningProfile: ReasoningEffortProfile {
        switch self {
        case .gpt6Luna, .gpt61Terra:
            ReasoningEffortProfile(
                supportedEfforts: ["none", "low", "medium", "high", "xhigh", "max"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: false
            )
        case .gpt62Sol, .gpt63Astra:
            ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high", "xhigh", "max"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        case .gpt54Mini:
            ReasoningEffortProfile(
                supportedEfforts: ["none", "low", "medium", "high", "xhigh"],
                defaultEffort: "none",
                recommendedFastEffort: "low",
                mandatory: false
            )
        case .gpt41Mini, .gpt4o:
            .unsupported
        }
    }

    public var supportedEfforts: [String] { reasoningProfile.supportedEfforts }
    public var defaultEffort: String? { reasoningProfile.defaultEffort }
    public var recommendedFastEffort: String? { reasoningProfile.recommendedFastEffort }

    public var supportsReasoningEffort: Bool {
        reasoningProfile.supportsReasoning
    }

    public var defaultReasoningEffort: String? {
        reasoningProfile.recommendedFastEffort
    }
}

/// Official Google Gemini API model identifiers (without OpenRouter's `google/` prefix),
/// compatible with Google AI Studio Free Tier and Google AI Ultra monthly API credits.
public enum GeminiActionPreset: String, CaseIterable, Sendable {
    case gemini38Flash = "gemini-3.8-flash"
    case gemini35FlashLite = "gemini-3.5-flash-lite"
    case gemini4Hydrogen = "gemini-4-hydrogen"
    case geminiHelium = "gemini-helium"
    case gemini4Neon = "gemini-4-neon"
    case gemini4Carbon = "gemini-4-carbon"

    public var inputPriceUSD: String {
        switch self {
        case .gemini38Flash: "$0.825"
        case .gemini35FlashLite: "$0.30"
        case .gemini4Hydrogen: "$1.50"
        case .geminiHelium: "$1.50"
        case .gemini4Neon: "$3"
        case .gemini4Carbon: "$4"
        }
    }

    public var outputPriceUSD: String {
        switch self {
        case .gemini38Flash: "$4.125"
        case .gemini35FlashLite: "$2.50"
        case .gemini4Hydrogen: "$7.50"
        case .geminiHelium: "$7.50"
        case .gemini4Neon: "$15"
        case .gemini4Carbon: "$20"
        }
    }

    public var supportsFreeTier: Bool {
        switch self {
        case .gemini38Flash, .gemini35FlashLite, .gemini4Hydrogen: true
        case .geminiHelium, .gemini4Neon, .gemini4Carbon: false
        }
    }

    /// Official Google Gemini direct OpenAI-compatible reasoning effort profile.
    public var reasoningProfile: ReasoningEffortProfile {
        switch self {
        case .gemini38Flash:
            ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        case .gemini35FlashLite:
            ReasoningEffortProfile(
                supportedEfforts: ["minimal", "low", "medium", "high"],
                defaultEffort: "minimal",
                recommendedFastEffort: "low",
                mandatory: true
            )
        case .gemini4Hydrogen, .gemini4Neon:
            ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high", "xhigh"],
                defaultEffort: "high",
                recommendedFastEffort: "low",
                mandatory: true
            )
        case .geminiHelium:
            ReasoningEffortProfile(
                supportedEfforts: ["minimal", "low", "medium", "high", "xhigh"],
                defaultEffort: "high",
                recommendedFastEffort: "low",
                mandatory: true
            )
        case .gemini4Carbon:
            ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }
    }

    public var supportedEfforts: [String] { reasoningProfile.supportedEfforts }
    public var defaultEffort: String? { reasoningProfile.defaultEffort }
    public var recommendedFastEffort: String? { reasoningProfile.recommendedFastEffort }
    public var supportsReasoningEffort: Bool { reasoningProfile.supportsReasoning }

    /// Whether the direct Gemini API accepts `reasoning_effort = "minimal"` for this preset.
    public var supportsMinimalEffort: Bool {
        reasoningProfile.supports("minimal")
    }

    public var defaultReasoningEffort: String {
        reasoningProfile.recommendedFastEffort ?? ChatCompletionsActionModel.defaultFastReasoningEffort
    }
}

/// Adaptive request timeout and output-token budgets based on reasoning effort and dual-model role.
/// Prevents reasoning models (which spend hidden tokens before emitting the first action line) from
/// hitting premature 20–25s idle timeouts or exhausting a tiny 2000-token output cap on thinking.
public enum ActionModelBudgets {
    public static func timeout(
        forEffort effort: String?,
        isPlanner: Bool,
        base: TimeInterval = 30
    ) -> TimeInterval {
        let level = effort?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let target: TimeInterval
        switch level {
        case "xhigh", "max":
            target = isPlanner ? 95 : 75
        case "high":
            target = isPlanner ? 85 : 65
        case "medium":
            target = isPlanner ? 65 : 45
        case "low", "minimal":
            target = isPlanner ? 45 : 30
        case "none", "off":
            target = isPlanner ? 35 : 25
        default:
            target = isPlanner ? 60 : 35
        }
        return max(base, target)
    }

    public static func maxOutputTokens(
        forEffort effort: String?,
        isPlanner: Bool,
        base: Int = 2000
    ) -> Int {
        let level = effort?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let target: Int
        switch level {
        case "xhigh", "max", "high":
            target = 8192
        case "medium":
            target = isPlanner ? 6144 : 4096
        case "low", "minimal":
            target = isPlanner ? 4096 : 3072
        case "none", "off":
            target = isPlanner ? 3072 : 2000
        default:
            target = isPlanner ? 4096 : 3072
        }
        return max(base, target)
    }
}

extension ChatCompletionsActionModel {
    /// Recommended lower-latency reasoning effort for responsive per-step UI decisions.
    public static let defaultFastReasoningEffort = "low"

    static func normalizedReasoningEffort(_ effort: String?) -> String? {
        ReasoningEffortProfile.normalizeEffortToken(effort)
    }
    /// How long inkling-2-small reasons before it answers. Reasoning always stays on: with it
    /// off, the model leaked its thinking into the answer.
    public enum InklingReasoning: String, Sendable {
        /// The endpoint's default effort. The most accurate setting measured.
        case standard
        /// `reasoning_effort` "low": about 300 ms faster, but in testing it often answered with
        /// no action or a mis-aimed point tap.
        case low
        /// `reasoning_effort` "minimal": faster still, and less reliable than `low`.
        case minimal
    }

    /// inkling-2-small on Cerebras, the primary when there is no OpenRouter key. `max_tokens` leaves room for about 1,000
    /// reasoning tokens plus the answer.
    public static func inkling(apiKey: String, reasoning: InklingReasoning = .standard) -> ChatCompletionsActionModel {
        var extraBody: [String: JSONValue] = ["max_tokens": 2000, "stream_options": ["include_usage": true]]
        if reasoning != .standard { extraBody["reasoning_effort"] = .string(reasoning.rawValue) }
        return ChatCompletionsActionModel(Configuration(
            endpoint: URL(string: "https://api.cerebras.ai/v1/chat/completions")!,
            apiKey: apiKey,
            model: "inkling-2-small",
            name: reasoning == .standard ? "inkling-2-small" : "inkling-2-small (\(reasoning.rawValue) reasoning)",
            extraBody: extraBody,
            timeout: 10
        ))
    }

    /// The OpenRouter endpoint every OpenRouter preset posts to.
    private static let openRouter = URL(string: "https://openrouter.ai/api/v1/chat/completions")!

    public static func geminiFlash(apiKey: String) -> ChatCompletionsActionModel {
        openRouterModel(id: ActionPreset.gemini.rawValue, apiKey: apiKey)
    }

    public static func opus(apiKey: String) -> ChatCompletionsActionModel {
        openRouterModel(id: ActionPreset.opus.rawValue, apiKey: apiKey)
    }

    /// DeepSeek V4.1 Flash (the December 14 build) through OpenRouter, the fast primary: about
    /// 0.3 to 0.5 s to its first action, with its default reasoning (some 30 tokens a look).
    ///
    /// Only the providers' fast tiers are used, quickest first; all three were equally accurate.
    /// The ordinary tiers of the same model run at a third of the speed, so a request is never
    /// routed to them: when all three fast tiers are down the request fails and the caller's
    /// fallback model answers.
    public static func deepSeekFlash(apiKey: String) -> ChatCompletionsActionModel {
        openRouterModel(id: ActionPreset.deepSeek.rawValue, apiKey: apiKey)
    }

    /// openai/gpt-6.1-terra on OpenAI's priority tier through OpenRouter: accurate, about 1.1 s
    /// to its first action. Falls back to OpenAI's ordinary tier when the priority one is down.
    public static func terraFast(apiKey: String) -> ChatCompletionsActionModel {
        openRouterModel(id: ActionPreset.terra.rawValue, apiKey: apiKey)
    }

    public static func openRouterModel(
        id: String, apiKey: String, routing: OpenRouterRouting? = nil,
        effort: String? = nil, providerTag: String? = nil,
        reasoningProfile: ReasoningEffortProfile? = nil,
        timeout: TimeInterval? = nil,
        maxTokens: Int? = nil
    ) -> ChatCompletionsActionModel {
        var config = Configuration(
            endpoint: openRouter, apiKey: apiKey, model: id,
            extraBody: ["max_tokens": .integer(maxTokens ?? 2000), "usage": ["include": true]],
            coordinates: ModelCoordinates.preferred(forModelID: id)
        )
        switch ActionPreset(rawValue: id) {
        case .deepSeek:
            config.name = "deepseek-v4.1-flash"
            config.timeout = 8
            config.extraBody["provider"] = [
                "order": ["modal/fast", "fireworks/ultrafast", "particle-ai/us/fast"],
                "allow_fallbacks": false
            ]
        case .qwen4:
            config.name = "qwen4-35b-a3b"
            config.timeout = 12
        case .glmFlash:
            config.name = "glm-5.3-flash"
            config.timeout = 12
        case .gpt6Luna:
            config.name = "gpt-6-luna"
            config.timeout = 12
        case .mimoFlash:
            config.name = "mimo-v2.6-flash"
            config.timeout = 12
        case .gemini38Flash:
            config.name = "gemini-3.8-flash"
            config.timeout = 15
        case .terra:
            config.name = "gpt-6.1-terra"
            config.timeout = 15
            config.extraBody["provider"] = ["order": ["openai/fast", "openai"], "allow_fallbacks": false]
        case .gpt62Sol:
            config.name = "gpt-6.2-sol"
            config.timeout = 20
        case .sonnet56:
            config.name = "claude-sonnet-5.6"
            config.timeout = 20
        case .gemini:
            config.name = "gemini-3.5-flash"
            config.timeout = 15
        case .opus56:
            config.name = "claude-opus-5.6"
        case .gpt63Astra:
            config.name = "gpt-6.3-astra"
        case .opus:
            config.name = "claude-opus-5.5"
        case nil:
            break
        }
        // OpenRouter's explicit order supersedes sorting, so never send both.
        if let providerTag {
            config.extraBody["provider"] = ["order": [.string(providerTag)], "allow_fallbacks": false]
        } else if let routing, routing != .recommended || config.extraBody["provider"] == nil {
            let sort: String
            switch routing {
            case .ultrafast:
                config.extraBody["service_tier"] = "ultrafast"
                sort = "latency"
            case .recommended, .latency: sort = "latency"
            case .throughput, .price: sort = routing.rawValue
            }
            config.extraBody["provider"] = ["sort": .string(sort), "allow_fallbacks": true]
        }
        if let effort = ReasoningEffortProfile.sanitizeForRequest(
            effort,
            channel: .openRouter,
            modelID: id,
            explicitProfile: reasoningProfile
        ) {
            config.extraBody["reasoning"] = ["effort": .string(effort)]
        }
        if let timeout {
            config.timeout = max(config.timeout, timeout)
        }
        return ChatCompletionsActionModel(config)
    }

    /// Direct OpenAI official Chat Completions endpoint (`https://api.openai.com/v1/chat/completions`
    /// by default, or an OpenAI-compatible base URL). Uses `max_completion_tokens` and top-level
    /// `reasoning_effort` required by OpenAI's official API.
    public static func openAIModel(
        id: String,
        apiKey: String,
        baseURL: URL = URL(string: "https://api.openai.com/v1")!,
        effort: String? = nil,
        reasoningProfile: ReasoningEffortProfile? = nil,
        timeout: TimeInterval? = nil,
        maxTokens: Int? = nil
    ) -> ChatCompletionsActionModel {
        let endpoint = baseURL.appending(path: "chat/completions")
        var extra: [String: JSONValue] = [
            "max_completion_tokens": .integer(maxTokens ?? 2000),
            "stream_options": ["include_usage": true],
        ]
        if let effort = ReasoningEffortProfile.sanitizeForRequest(
            effort,
            channel: .openAI,
            modelID: id,
            explicitProfile: reasoningProfile
        ) {
            extra["reasoning_effort"] = .string(effort)
        }
        return ChatCompletionsActionModel(Configuration(
            endpoint: endpoint,
            apiKey: apiKey,
            model: id,
            name: "openai/\(id)",
            extraBody: extra,
            timeout: timeout ?? 30,
            coordinates: .points
        ))
    }

    /// Direct Google Gemini API via Google's official OpenAI-compatible Chat Completions endpoint
    /// (`https://generativelanguage.googleapis.com/v1beta/openai/chat/completions`).
    /// Always uses `.normalized1000` grounding coordinates so taps stay aligned on every iPhone.
    public static func geminiModel(
        id: String,
        apiKey: String,
        baseURL: URL = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!,
        effort: String? = nil,
        reasoningProfile: ReasoningEffortProfile? = nil,
        timeout: TimeInterval? = nil,
        maxTokens: Int? = nil
    ) -> ChatCompletionsActionModel {
        let endpoint = baseURL.appending(path: "chat/completions")
        var extra: [String: JSONValue] = [
            "max_tokens": .integer(maxTokens ?? 2000),
            "stream_options": ["include_usage": true],
        ]
        if let effort = ReasoningEffortProfile.sanitizeForRequest(
            effort,
            channel: .gemini,
            modelID: id,
            explicitProfile: reasoningProfile
        ) {
            extra["reasoning_effort"] = .string(effort)
        }
        return ChatCompletionsActionModel(Configuration(
            endpoint: endpoint,
            apiKey: apiKey,
            model: id,
            name: "gemini/\(id)",
            extraBody: extra,
            timeout: timeout ?? 30,
            coordinates: .normalized1000
        ))
    }

    /// openai/gpt-6.1-terra on GMI Cloud: accurate, but takes about 3 to 5 seconds. Used only
    /// when there is no OpenRouter key.
    public static func terra(apiKey: String) -> ChatCompletionsActionModel {
        ChatCompletionsActionModel(Configuration(
            endpoint: URL(string: "https://api.gmi-serving.com/v1/chat/completions")!,
            apiKey: apiKey,
            model: "openai/gpt-6.1-terra",
            name: "gpt-6.1-terra",
            extraBody: ["stream_options": ["include_usage": true]]
        ))
    }

    /// google/gemini-3.5-flash-lite on GMI Cloud. It writes tap points as 0-1000 of the screen
    /// whatever the prompt says, so it is shown and read positions that way.
    public static func flashLite(apiKey: String) -> ChatCompletionsActionModel {
        ChatCompletionsActionModel(Configuration(
            endpoint: URL(string: "https://api.gmi-serving.com/v1/chat/completions")!,
            apiKey: apiKey,
            model: "google/gemini-3.5-flash-lite",
            name: "gemini-3.5-flash-lite",
            extraBody: ["stream_options": ["include_usage": true]],
            coordinates: .normalized1000
        ))
    }
}
