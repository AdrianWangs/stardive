import Foundation

/// The API channel through which an action model is invoked.
public enum ReasoningEffortChannel: String, CaseIterable, Sendable, Equatable, Hashable, Codable {
    /// Sign in with ChatGPT OAuth (`https://api.openai.com/v1/responses` with plan usage).
    case chatGPT
    /// Direct OpenAI Platform API (`https://api.openai.com/v1/responses` or `/chat/completions`).
    case openAI
    /// Direct Google Gemini OpenAI-compatible API (`generativelanguage.googleapis.com/v1beta/openai`).
    case gemini
    /// OpenRouter unified gateway (`https://openrouter.ai/api/v1/chat/completions`).
    case openRouter
}

/// Per-model reasoning effort capabilities, defaults, and HTTP-400-safe clamping rules.
public struct ReasoningEffortProfile: Equatable, Hashable, Sendable, Codable {
    /// Canonical effort scale ordered from lowest to highest thinking budget.
    public static let canonicalLevels: [String] = [
        "none", "minimal", "low", "medium", "high", "xhigh", "max",
    ]

    /// Sentinel preference value meaning "omit the effort parameter so the model uses its native default".
    public static let nativeDefaultSentinel = "auto"

    /// Profile for models that do not accept a reasoning effort parameter (must omit it to avoid HTTP 400).
    public static let unsupported = ReasoningEffortProfile(
        supportedEfforts: [],
        defaultEffort: nil,
        recommendedFastEffort: nil,
        mandatory: false
    )

    /// Low-latency preference order when selecting a fast effort for responsive phone UI automation.
    private static let fastPreferenceOrder: [String] = [
        "low", "minimal", "medium", "none", "high", "xhigh", "max",
    ]

    /// Supported effort levels ordered lowest -> highest. Empty means reasoning effort is unsupported.
    public let supportedEfforts: [String]
    /// The model's native default effort when the parameter is omitted, if known.
    public let defaultEffort: String?
    /// Recommended low-latency effort for phone UI automation, or `nil` when native default is preferred/unsupported.
    public let recommendedFastEffort: String?
    /// `true` when reasoning cannot be disabled (`"none"` is rejected by the API).
    public let mandatory: Bool

    /// Whether this model accepts a reasoning effort parameter.
    public var supportsReasoning: Bool { !supportedEfforts.isEmpty }

    public init(
        supportedEfforts: [String],
        defaultEffort: String? = nil,
        recommendedFastEffort: String? = nil,
        mandatory: Bool = false
    ) {
        let ordered = Self.canonicalize(supportedEfforts, mandatory: mandatory)
        let effectiveMandatory = !ordered.isEmpty && (mandatory || !ordered.contains("none"))
        self.supportedEfforts = ordered
        self.mandatory = effectiveMandatory

        if let normalizedDefault = Self.normalizeEffortToken(defaultEffort),
           ordered.contains(normalizedDefault) {
            self.defaultEffort = normalizedDefault
        } else {
            self.defaultEffort = nil
        }

        if let normalizedFast = Self.normalizeEffortToken(recommendedFastEffort),
           ordered.contains(normalizedFast) {
            self.recommendedFastEffort = normalizedFast
        } else {
            self.recommendedFastEffort = nil
        }
    }

    /// Whether `effort` (case-insensitive) is directly supported by this profile.
    public func supports(_ effort: String) -> Bool {
        guard let normalized = Self.normalizeEffortToken(effort) else { return false }
        return supportedEfforts.contains(normalized)
    }

    /// Selects the lowest-latency safe effort level for phone UI automation from `supportedEfforts`.
    public static func recommendedFastEffort(for supportedEfforts: [String]) -> String? {
        let ordered = canonicalize(supportedEfforts, mandatory: false)
        guard !ordered.isEmpty else { return nil }
        for candidate in fastPreferenceOrder where ordered.contains(candidate) {
            return candidate
        }
        return ordered.first
    }

    /// Constructs a profile from live server/catalog metadata (e.g. ChatGPT `/v1/models` or OpenRouter `/api/v1/models`).
    public static func fromMetadata(
        supportedEfforts: [String],
        defaultEffort: String? = nil,
        mandatory: Bool? = nil,
        defaultEnabled: Bool? = nil,
        preferNativeDefault: Bool = false
    ) -> ReasoningEffortProfile {
        let ordered = canonicalize(supportedEfforts, mandatory: mandatory ?? false)
        let resolvedMandatory = !ordered.isEmpty && (mandatory ?? !ordered.contains("none"))
        let effectiveDefault: String?
        if defaultEnabled == false, !resolvedMandatory, ordered.contains("none") {
            effectiveDefault = "none"
        } else {
            effectiveDefault = defaultEffort
        }
        let fast = preferNativeDefault ? nil : recommendedFastEffort(for: ordered)
        return ReasoningEffortProfile(
            supportedEfforts: ordered,
            defaultEffort: effectiveDefault,
            recommendedFastEffort: fast,
            mandatory: resolvedMandatory
        )
    }

    /// Normalizes a raw effort string. Returns `nil` for `nil`, blank strings, or the `"auto"` sentinel.
    public static func normalizeEffortToken(_ effort: String?) -> String? {
        guard let trimmed = effort?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        let lower = trimmed.lowercased()
        guard lower != nativeDefaultSentinel else { return nil }
        return lower
    }

    /// Clamps a requested effort string to the nearest valid level supported by this profile.
    ///
    /// - Returns `nil` for `nil`, empty strings, `"auto"`, unsupported/non-reasoning models,
    ///   or unrecognized effort tokens (meaning "omit the parameter safely").
    /// - Exact supported levels are returned lowercased as-is.
    /// - Unsupported canonical levels clamp to the nearest supported canonical level.
    ///   On an equal-distance tie: never tie-break down to `"none"` when reasoning was explicitly
    ///   requested (`> "none"`); otherwise prefer the lower (faster) level.
    public func clamp(_ requested: String?) -> String? {
        guard let normalized = Self.normalizeEffortToken(requested) else { return nil }
        guard !supportedEfforts.isEmpty else { return nil }
        if supportedEfforts.contains(normalized) { return normalized }
        guard let targetIndex = Self.canonicalLevels.firstIndex(of: normalized) else { return nil }

        var bestLevel: String?
        var bestDistance = Int.max
        var bestIndex = Int.max

        for level in supportedEfforts {
            guard let candidateIndex = Self.canonicalLevels.firstIndex(of: level) else { continue }
            let distance = abs(candidateIndex - targetIndex)
            if distance < bestDistance {
                bestLevel = level
                bestDistance = distance
                bestIndex = candidateIndex
            } else if distance == bestDistance {
                // Never tie-break down to "none" when the caller explicitly requested reasoning on.
                if targetIndex > 0 && bestIndex == 0 && candidateIndex > 0 {
                    bestLevel = level
                    bestIndex = candidateIndex
                } else if targetIndex > 0 && candidateIndex == 0 {
                    continue
                } else if candidateIndex < bestIndex {
                    bestLevel = level
                    bestIndex = candidateIndex
                }
            }
        }
        return bestLevel
    }

    /// Resolves a user/stored reasoning preference into an effective API parameter value.
    ///
    /// - `requested == nil` (or blank): uses `recommendedFastEffort` when `preferFast == true`, else `nil`.
    /// - `requested == "auto"`: returns `(nil, false)` to omit the parameter (model native default).
    /// - Any explicit level: returns `(level, false)` if supported, or `(clamped, true)` if adjusted/dropped.
    public func resolve(
        requested: String?,
        preferFast: Bool = true
    ) -> (effectiveEffort: String?, wasClamped: Bool) {
        guard let trimmed = requested?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            guard supportsReasoning else { return (nil, false) }
            return (preferFast ? recommendedFastEffort : nil, false)
        }
        let lower = trimmed.lowercased()
        if lower == Self.nativeDefaultSentinel {
            return (nil, false)
        }
        guard supportsReasoning else {
            return (nil, true)
        }
        if supportedEfforts.contains(lower) {
            return (lower, false)
        }
        return (clamp(lower), true)
    }

    /// Adapts a live/cross-referenced profile (e.g. from OpenRouter's catalog) so it honors
    /// channel-specific constraints for `channel` and `modelID` without risking HTTP 400.
    public func adapted(for channel: ReasoningEffortChannel, modelID: String) -> ReasoningEffortProfile {
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch channel {
        case .gemini:
            let bare = Self.stripVariant(Self.stripPrefix(lower, "google/"))
            let directKnown = Self.inferIfKnown(channel: .gemini, modelID: modelID)
            if let directKnown, !directKnown.supportsReasoning {
                return .unsupported
            }
            if !supportsReasoning {
                return directKnown ?? .unsupported
            }
            var filtered = supportedEfforts
            // Direct Gemini 3/4+ and 2.5 Pro reject "none" with HTTP 400.
            let rejectsNone = bare.hasPrefix("gemini-3") || bare.hasPrefix("gemini-4")
                || bare.hasPrefix("gemini-helium") || bare.hasPrefix("gemini-5")
                || bare.hasPrefix("gemini-2.5-pro")
            if rejectsNone {
                filtered.removeAll { $0 == "none" }
            }
            let rejectsMinimal = bare.hasPrefix("gemini-3.7-flash") || bare.hasPrefix("gemini-3.8-flash")
                || (bare.hasPrefix("gemini-3") && bare.contains("-pro"))
                || bare.hasPrefix("gemini-4")
            if rejectsMinimal {
                filtered.removeAll { $0 == "minimal" }
            }
            let rejectsXHigh = bare.hasPrefix("gemini-2.5") || bare.hasPrefix("gemini-3")
                || bare.hasPrefix("gemini-4-carbon") || bare.hasPrefix("gemini-4-argon")
            if rejectsXHigh {
                filtered.removeAll { $0 == "xhigh" }
            }
            filtered.removeAll { $0 == "max" }
            let resolvedMandatory = !filtered.isEmpty && (mandatory || rejectsNone || !filtered.contains("none"))
            let preferredDefault: String?
            if let directDefault = directKnown?.defaultEffort, filtered.contains(directDefault) {
                preferredDefault = directDefault
            } else if let currentDefault = defaultEffort, filtered.contains(currentDefault) {
                preferredDefault = currentDefault
            } else {
                preferredDefault = nil
            }
            let preferredFast: String?
            if let directFast = directKnown?.recommendedFastEffort, filtered.contains(directFast) {
                preferredFast = directFast
            } else {
                preferredFast = Self.recommendedFastEffort(for: filtered)
            }
            return ReasoningEffortProfile(
                supportedEfforts: filtered,
                defaultEffort: preferredDefault,
                recommendedFastEffort: preferredFast,
                mandatory: resolvedMandatory
            )

        case .openAI, .chatGPT:
            let directKnown = Self.inferIfKnown(channel: channel, modelID: modelID)
            if let directKnown, !directKnown.supportsReasoning {
                return .unsupported
            }
            if !supportsReasoning {
                return directKnown ?? .unsupported
            }
            let resolvedDefault: String?
            if let directDefault = directKnown?.defaultEffort,
               directDefault == "none",
               supportedEfforts.contains("none") {
                resolvedDefault = "none"
            } else if let currentDefault = defaultEffort, supportedEfforts.contains(currentDefault) {
                resolvedDefault = currentDefault
            } else if let directDefault = directKnown?.defaultEffort, supportedEfforts.contains(directDefault) {
                resolvedDefault = directDefault
            } else {
                resolvedDefault = nil
            }
            let fast = recommendedFastEffort ?? Self.recommendedFastEffort(for: supportedEfforts)
            return ReasoningEffortProfile(
                supportedEfforts: supportedEfforts,
                defaultEffort: resolvedDefault,
                recommendedFastEffort: fast,
                mandatory: mandatory
            )

        case .openRouter:
            if lower == ActionPreset.deepSeek.rawValue {
                return ReasoningEffortProfile(
                    supportedEfforts: supportedEfforts,
                    defaultEffort: defaultEffort,
                    recommendedFastEffort: nil,
                    mandatory: mandatory
                )
            }
            return self
        }
    }

    /// Infers the reasoning effort profile for `modelID` on `channel`.
    ///
    /// Uses curated per-preset profiles first, then verified model-family patterns.
    /// Returns `.unsupported` (`supportedEfforts: []`) for non-reasoning or unrecognized model IDs.
    public static func infer(channel: ReasoningEffortChannel, modelID: String) -> ReasoningEffortProfile {
        inferIfKnown(channel: channel, modelID: modelID) ?? .unsupported
    }

    /// Infers a profile if `modelID` matches any curated preset, known reasoning family,
    /// or known non-reasoning family. Returns `nil` only for completely unrecognized custom IDs.
    public static func inferIfKnown(channel: ReasoningEffortChannel, modelID: String) -> ReasoningEffortProfile? {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unsupported }
        let lower = trimmed.lowercased()

        switch channel {
        case .chatGPT, .openAI:
            let bare = stripVariant(stripPrefix(lower, "openai/"))
            if let preset = OpenAIActionPreset(rawValue: bare) {
                return preset.reasoningProfile
            }
            return inferOpenAIFamily(bare)

        case .gemini:
            let bare = stripVariant(stripPrefix(lower, "google/"))
            if let preset = GeminiActionPreset(rawValue: bare) {
                return preset.reasoningProfile
            }
            return inferGeminiFamily(bare, channel: .gemini)

        case .openRouter:
            if let preset = ActionPreset(rawValue: lower) {
                return preset.reasoningProfile
            }
            return inferOpenRouterFamily(lower)
        }
    }

    /// Sanitizes an explicit effort parameter before encoding an outbound API request.
    ///
    /// - `"auto"`, `nil`, and empty strings always return `nil` (omit parameter).
    /// - When `explicitProfile` is provided, clamps against `explicitProfile`.
    /// - Otherwise, when `modelID` matches a known reasoning or non-reasoning family via `inferIfKnown`,
    ///   clamps against that profile (so non-reasoning models like `gpt-4o`/`gpt-4.1` omit the field and
    ///   constrained models like `gemini-4-hydrogen`/`gpt-6.2-sol`/`gpt-5.4-pro` never send an HTTP-400 value).
    /// - For completely unrecognized custom/future model IDs without an `explicitProfile`, preserves a
    ///   normalized non-empty effort string so future models and test stubs continue to work.
    public static func sanitizeForRequest(
        _ requested: String?,
        channel: ReasoningEffortChannel,
        modelID: String,
        explicitProfile: ReasoningEffortProfile? = nil
    ) -> String? {
        guard let normalized = normalizeEffortToken(requested) else { return nil }
        if let explicitProfile {
            return explicitProfile.clamp(normalized)
        }
        if let known = inferIfKnown(channel: channel, modelID: modelID) {
            return known.clamp(normalized)
        }
        return normalized
    }

    // MARK: - Family Inference

    private static func inferOpenAIFamily(_ bare: String) -> ReasoningEffortProfile? {
        // Explicit non-reasoning OpenAI / ChatGPT families — MUST omit reasoning params.
        if bare.hasSuffix("-chat") || bare.contains("-chat-") || bare.hasPrefix("gpt-chat")
            || bare.hasPrefix("gpt-4") || bare.hasPrefix("chatgpt-4") || bare.hasPrefix("gpt-3.5")
            || bare.hasPrefix("gpt-audio") || bare.hasPrefix("gpt-realtime") || bare.hasPrefix("gpt-image")
            || bare.contains("-audio") || bare.contains("-realtime") || bare.contains("-image")
            || bare.contains("-transcribe") || bare.contains("-tts") || bare.contains("-embedding")
            || bare.contains("-moderation") || bare.hasPrefix("whisper") || bare.hasPrefix("dall-e")
            || bare.hasPrefix("o1-mini") || bare.hasPrefix("o1-preview") {
            return .unsupported
        }

        // GPT-6 family
        if bare == "gpt-6" || bare.hasPrefix("gpt-6-") || bare.hasPrefix("gpt-6.") {
            if bare == "gpt-6-luna" || bare.hasPrefix("gpt-6-luna-")
                || bare == "gpt-6-sol" || bare.hasPrefix("gpt-6-sol-") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["none", "low", "medium", "high", "xhigh", "max"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: false
                )
            }
            if bare == "gpt-6.1-terra-pro" || bare.hasPrefix("gpt-6.1-terra-pro-") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "medium", "high", "xhigh", "max"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if bare == "gpt-6.1-terra" || bare.hasPrefix("gpt-6.1-terra-") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["none", "low", "medium", "high", "xhigh", "max"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: false
                )
            }
            // gpt-6.2-sol*, gpt-6.3-astra*, gpt-6-astra*, gpt-6.1-sol*, gpt-6.2-astra*, etc.
            return ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high", "xhigh", "max"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }

        // GPT-5.6 family
        if bare == "gpt-5.6" || bare.hasPrefix("gpt-5.6-") {
            return ReasoningEffortProfile(
                supportedEfforts: ["none", "low", "medium", "high", "xhigh", "max"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: false
            )
        }

        // GPT-5.2 / 5.3 / 5.4 / 5.5 families
        if bare == "gpt-5.2" || bare.hasPrefix("gpt-5.2-")
            || bare == "gpt-5.3" || bare.hasPrefix("gpt-5.3-")
            || bare == "gpt-5.4" || bare.hasPrefix("gpt-5.4-")
            || bare == "gpt-5.5" || bare.hasPrefix("gpt-5.5-") {
            if bare.hasPrefix("gpt-5.2-pro") || bare.hasPrefix("gpt-5.3-pro")
                || bare.hasPrefix("gpt-5.4-pro") || bare.hasPrefix("gpt-5.5-pro") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["medium", "high", "xhigh"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "medium",
                    mandatory: true
                )
            }
            if bare.hasPrefix("gpt-5.2-codex") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "medium", "high", "xhigh"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            return ReasoningEffortProfile(
                supportedEfforts: ["none", "low", "medium", "high", "xhigh"],
                defaultEffort: "none",
                recommendedFastEffort: "low",
                mandatory: false
            )
        }

        // GPT-5.1 family
        if bare == "gpt-5.1" || bare.hasPrefix("gpt-5.1-") {
            if bare.hasPrefix("gpt-5.1-codex-max") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "medium", "high", "xhigh"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if bare.hasPrefix("gpt-5.1-codex") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "medium", "high"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            return ReasoningEffortProfile(
                supportedEfforts: ["none", "low", "medium", "high"],
                defaultEffort: "none",
                recommendedFastEffort: "low",
                mandatory: false
            )
        }

        // Original GPT-5 family (only OpenAI family accepting `minimal`; rejects `none`)
        if bare == "gpt-5" || bare.hasPrefix("gpt-5-") {
            if bare.hasPrefix("gpt-5-pro") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["high"],
                    defaultEffort: "high",
                    recommendedFastEffort: "high",
                    mandatory: true
                )
            }
            if bare.hasPrefix("gpt-5-codex") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "medium", "high"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            return ReasoningEffortProfile(
                supportedEfforts: ["minimal", "low", "medium", "high"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }

        // Future GPT-5.x (e.g. gpt-5.7+)
        if bare.hasPrefix("gpt-5.") {
            return ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high", "xhigh"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }

        // OpenAI o-series reasoning models (o1, o3, o3-mini, o3-pro, o4-mini, codex-mini)
        if bare == "o1" || bare.hasPrefix("o1-")
            || bare == "o3" || bare.hasPrefix("o3-")
            || bare == "o4" || bare.hasPrefix("o4-")
            || bare.hasPrefix("codex-mini") {
            return ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }

        // Conservative future GPT-7+/o5+ fallback
        if bare.hasPrefix("gpt-7") || bare.hasPrefix("gpt-8") || bare.hasPrefix("gpt-9")
            || bare == "o5" || bare.hasPrefix("o5-") {
            return ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }

        return nil
    }

    private static func inferGeminiFamily(_ bare: String, channel: ReasoningEffortChannel) -> ReasoningEffortProfile? {
        // Explicit non-thinking / non-reasoning Google models
        if bare == "gemma" || bare.hasPrefix("gemma-")
            || bare.hasPrefix("gemini-2.0") || bare.hasPrefix("gemini-1.5") || bare.hasPrefix("gemini-1.0")
            || bare == "gemini-pro" || bare.hasPrefix("gemini-pro-vision")
            || bare.contains("-image") || bare.contains("-tts") || bare.contains("-audio")
            || bare.contains("-live") || bare.contains("-transcribe") || bare.contains("-embedding")
            || bare.hasPrefix("imagen-") || bare.hasPrefix("veo-") {
            return .unsupported
        }

        // Gemini 2.5 family (direct API supports effort -> thinking_budget; OpenRouter is toggle-only)
        if bare.hasPrefix("gemini-2.5") {
            if channel == .openRouter {
                return .unsupported
            }
            if bare.hasPrefix("gemini-2.5-pro") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["minimal", "low", "medium", "high"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if bare.hasPrefix("gemini-2.5-flash") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["none", "minimal", "low", "medium", "high"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: false
                )
            }
            return ReasoningEffortProfile(
                supportedEfforts: ["minimal", "low", "medium", "high"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }

        // Gemini Helium (only Gemini 4-gen model supporting `minimal`)
        if bare == "gemini-helium" || bare.hasPrefix("gemini-helium-") {
            return ReasoningEffortProfile(
                supportedEfforts: ["minimal", "low", "medium", "high", "xhigh"],
                defaultEffort: channel == .gemini ? "high" : "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }

        // Gemini 4 family
        if bare.hasPrefix("gemini-4") {
            if bare.hasPrefix("gemini-4-carbon") || bare.hasPrefix("gemini-4-argon") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "medium", "high"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if bare.hasPrefix("gemini-4-hydrogen") || bare.hasPrefix("gemini-4-neon") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "medium", "high", "xhigh"],
                    defaultEffort: channel == .gemini ? "high" : "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            return ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }

        // Gemini 3 family
        if bare.hasPrefix("gemini-3") {
            if bare.hasPrefix("gemini-3.8-flash") || bare.hasPrefix("gemini-3.7-flash") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "medium", "high"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if bare.hasPrefix("gemini-3.5-flash-lite") || bare.hasPrefix("gemini-3.1-flash-lite")
                || bare.hasPrefix("gemini-3-flash-lite") || bare.hasPrefix("gemini-3.6-flash-lite") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["minimal", "low", "medium", "high"],
                    defaultEffort: "minimal",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if bare.hasPrefix("gemini-3.5-flash") || bare.hasPrefix("gemini-3.6-flash")
                || bare.hasPrefix("gemini-3-flash") || bare.hasPrefix("gemini-3.1-flash") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["minimal", "low", "medium", "high"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if bare.contains("-pro") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "medium", "high"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            return ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }

        // Future Gemini 5+ conservative fallback
        if bare.hasPrefix("gemini-5") || bare.hasPrefix("gemini-6") {
            return ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }

        return nil
    }

    private static func inferOpenRouterFamily(_ lower: String) -> ReasoningEffortProfile? {
        let id = stripVariant(lower)
        guard let slashIndex = id.firstIndex(of: "/") else { return nil }
        let vendor = String(id[..<slashIndex])
        let model = String(id[id.index(after: slashIndex)...])

        switch vendor {
        case "openai":
            return inferOpenAIFamily(model)

        case "google":
            return inferGeminiFamily(model, channel: .openRouter)

        case "anthropic":
            return inferAnthropicFamily(model)

        case "deepseek":
            if id == ActionPreset.deepSeek.rawValue {
                return ActionPreset.deepSeek.reasoningProfile
            }
            if model.hasPrefix("deepseek-v4") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["none", "low", "high", "max"],
                    defaultEffort: "high",
                    recommendedFastEffort: "low",
                    mandatory: false
                )
            }
            if model.hasPrefix("deepseek-v3") || model.hasPrefix("deepseek-v2")
                || model.hasPrefix("deepseek-chat") || model.hasPrefix("deepseek-r1") {
                return .unsupported
            }
            return nil

        case "qwen":
            if model.hasPrefix("qwen4") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["none", "low", "high", "xhigh"],
                    defaultEffort: "high",
                    recommendedFastEffort: "low",
                    mandatory: false
                )
            }
            if model.hasPrefix("qwen3.8-max") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["minimal", "low", "medium", "high", "xhigh"],
                    defaultEffort: "xhigh",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if model.hasPrefix("qwen3.8-27b") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["none", "low", "medium", "xhigh"],
                    defaultEffort: "xhigh",
                    recommendedFastEffort: "low",
                    mandatory: false
                )
            }
            if model.hasPrefix("qwen3.8-flash") || model.hasPrefix("qwen3.8-omni")
                || model.hasPrefix("qwen3.7") || model.hasPrefix("qwen3.6") || model.hasPrefix("qwen3.5")
                || model.hasPrefix("qwen3-vl") || model.hasPrefix("qwen2.5") || model.hasPrefix("qwen2") {
                return .unsupported
            }
            return nil

        case "z-ai", "thudm":
            if model.hasPrefix("glm-5.3") || model.hasPrefix("glm-5.4") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "high", "max"],
                    defaultEffort: "max",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if model.hasPrefix("glm-4") || model.hasPrefix("glm-5v") {
                return .unsupported
            }
            return nil

        case "xiaomi":
            if model.hasPrefix("mimo-v2.6") {
                return .unsupported
            }
            return nil

        case "mistralai":
            if model.hasPrefix("mistral-5-flash") || model.hasPrefix("mistral-5-nano") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "high", "max"],
                    defaultEffort: "high",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if model.hasPrefix("mistral-small-2603") || model.hasPrefix("mistral-medium-3-5")
                || model.hasPrefix("mistral-large-4-0") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["none", "high"],
                    defaultEffort: "high",
                    recommendedFastEffort: "none",
                    mandatory: false
                )
            }
            if model.hasPrefix("ministral") || model.hasPrefix("pixtral")
                || model.hasPrefix("mistral-small-3") || model.hasPrefix("mistral-large-2512") {
                return .unsupported
            }
            return nil

        case let v where v.hasPrefix("bytedance"):
            if model.hasPrefix("seed-2.0-lite") || model.hasPrefix("seed-2.0-mini") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["none", "minimal", "low", "medium", "high"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: false
                )
            }
            if model.hasPrefix("ui-tars") || model.hasPrefix("seed-2-1-turbo") || model.hasPrefix("seed-1") {
                return .unsupported
            }
            return nil

        case "moonshotai":
            if model.hasPrefix("kimi-k3") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["none", "low", "high", "max"],
                    defaultEffort: "max",
                    recommendedFastEffort: "low",
                    mandatory: false
                )
            }
            if model.hasPrefix("kimi-k2") {
                return .unsupported
            }
            return nil

        case "x-ai":
            if model.hasPrefix("grok-4.20-multi-agent") || model.hasPrefix("grok-4.6") || model.hasPrefix("grok-4.7") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "medium", "high", "xhigh"],
                    defaultEffort: "medium",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if model.hasPrefix("grok-4.5") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["low", "medium", "high"],
                    defaultEffort: "high",
                    recommendedFastEffort: "low",
                    mandatory: true
                )
            }
            if model.hasPrefix("grok-4.3") {
                return ReasoningEffortProfile(
                    supportedEfforts: ["none", "low", "medium", "high"],
                    defaultEffort: "low",
                    recommendedFastEffort: "low",
                    mandatory: false
                )
            }
            if model == "grok-4.20" || model.hasPrefix("grok-4.20-")
                || model.hasPrefix("grok-3") || model.hasPrefix("grok-2") {
                return .unsupported
            }
            return nil

        default:
            return nil
        }
    }

    private static func inferAnthropicFamily(_ model: String) -> ReasoningEffortProfile? {
        if model.hasPrefix("claude-opus-5.5") {
            return ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high", "xhigh", "max"],
                defaultEffort: "high",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }
        if model.hasPrefix("claude-opus-5.6") || model.hasPrefix("claude-sonnet-5.6")
            || model.hasPrefix("claude-sonnet-5.5")
            || model.hasPrefix("claude-fable-5") || model.hasPrefix("claude-mythos-5") {
            return ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high", "xhigh", "max"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }
        if model == "claude-opus-5" || model.hasPrefix("claude-opus-5-")
            || model == "claude-sonnet-5" || model.hasPrefix("claude-sonnet-5-")
            || model.hasPrefix("claude-haiku-5.5")
            || model.hasPrefix("claude-opus-4.7") || model.hasPrefix("claude-opus-4.8") {
            return ReasoningEffortProfile(
                supportedEfforts: ["none", "low", "medium", "high", "xhigh", "max"],
                defaultEffort: "none",
                recommendedFastEffort: "low",
                mandatory: false
            )
        }
        if model.hasPrefix("claude-opus-4.6") || model.hasPrefix("claude-sonnet-4.6") {
            return ReasoningEffortProfile(
                supportedEfforts: ["none", "low", "medium", "high", "max"],
                defaultEffort: "none",
                recommendedFastEffort: "low",
                mandatory: false
            )
        }
        if model.contains("-4.5") || model.contains("-4.1")
            || model.hasSuffix("-4") || model.contains("-4-")
            || model.hasPrefix("claude-3") || model.hasPrefix("claude-2") {
            return .unsupported
        }
        if model.hasPrefix("claude-opus-5.") || model.hasPrefix("claude-sonnet-5.")
            || model.hasPrefix("claude-opus-6") || model.hasPrefix("claude-sonnet-6") {
            return ReasoningEffortProfile(
                supportedEfforts: ["low", "medium", "high", "xhigh", "max"],
                defaultEffort: "medium",
                recommendedFastEffort: "low",
                mandatory: true
            )
        }
        return nil
    }

    // MARK: - Helpers

    private static func canonicalize(_ efforts: [String], mandatory: Bool) -> [String] {
        var seen = Set<String>()
        var normalized: [String] = []
        for raw in efforts {
            guard let token = normalizeEffortToken(raw) else { continue }
            if mandatory && token == "none" { continue }
            if seen.insert(token).inserted {
                normalized.append(token)
            }
        }
        let known = canonicalLevels.filter { seen.contains($0) }
        let extras = normalized.filter { !canonicalLevels.contains($0) }
        return known + extras
    }

    private static func stripPrefix(_ value: String, _ prefix: String) -> String {
        value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
    }

    private static func stripVariant(_ value: String) -> String {
        if let colon = value.firstIndex(of: ":") {
            return String(value[..<colon])
        }
        return value
    }
}
