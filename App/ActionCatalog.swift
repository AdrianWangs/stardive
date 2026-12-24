import ActionModels
import Foundation
import Observation

enum ReasoningMetadataSource: Equatable, Sendable {
    case chatGPTLive
    case openRouterLive
    case openRouterCrossReference
    case builtInProfile
    case unsupported
}

struct ResolvedReasoningProfile: Equatable, Sendable {
    let profile: ReasoningEffortProfile
    let source: ReasoningMetadataSource
}

struct ReasoningEffortPickerOption: Equatable, Identifiable, Sendable {
    /// Picker tag: `nil` = smart recommended (or model default when no fast recommendation applies),
    /// `"auto"` = explicitly omit parameter for model native default, or an explicit supported level string.
    let tag: String?
    let title: String
    /// `true` for concrete fixed levels (`none`...`max`), `false` for smart/default entries.
    let isPinnedLevel: Bool

    var id: String {
        tag ?? "__smart_default__"
    }
}

struct ReasoningEffortPickerState: Equatable, Sendable {
    let profile: ReasoningEffortProfile
    let source: ReasoningMetadataSource
    /// Smart/default options shown at the top of the menu (`nil`, and optionally `"auto"`).
    let presetOptions: [ReasoningEffortPickerOption]
    /// Concrete levels supported by this exact model, ordered lowest -> highest.
    let levelOptions: [ReasoningEffortPickerOption]
    /// Normalized selection tag guaranteed to match a rendered option tag whenever `isSupported == true`.
    let selectedTag: String?
    /// Effective effort sent to the API (`nil` omits the parameter -> model native default).
    let effectiveEffort: String?
    /// Concise Simplified Chinese footer summarizing effective effort, supported levels, and source.
    let footerText: String
    /// Compact Simplified Chinese caption for summary rows (nil when reasoning effort is unsupported).
    let compactSummary: String?

    var allOptions: [ReasoningEffortPickerOption] { presetOptions + levelOptions }
    var isSupported: Bool { profile.supportsReasoning }
}

struct CatalogModel: Codable, Identifiable {
    let id: String
    let name: String
    let provider: String
    let inputPrice: String
    let outputPrice: String
    let efforts: [String]?
    let defaultEffort: String?
    let reasoningMandatory: Bool?
    let reasoningDefaultEnabled: Bool?

    init(id: String, label: String? = nil, prompt: String? = nil, completion: String? = nil,
         reasoning: [String: Any]? = nil) {
        self.id = id
        let parts = label?.components(separatedBy: ": ") ?? []
        let author = String(id.prefix { $0 != "/" })
        provider = parts.count > 1 ? parts[0] : author.capitalized
        let title = parts.count > 1 ? parts.dropFirst().joined(separator: ": ") : label
        name = ActionPreset(rawValue: id)?.title ?? title ?? String(id.dropFirst(author.count + 1))
        inputPrice = Self.price(prompt)
        outputPrice = Self.price(completion)
        // An explicit null means all gateway levels. An omitted field means no effort picker.
        let levels = ReasoningEffortProfile.canonicalLevels
        let supported = reasoning?["supported_efforts"]
        let listed = supported is NSNull
            ? levels
            : (supported as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let mandatory = reasoning?["mandatory"] as? Bool == true
        efforts = levels.filter { listed.contains($0) && ($0 != "none" || !mandatory) }
        defaultEffort = reasoning?["default_effort"] as? String
        reasoningMandatory = reasoning?["mandatory"] as? Bool
        reasoningDefaultEnabled = reasoning?["default_enabled"] as? Bool
    }

    func reasoningProfile(preferNativeDefault: Bool = false) -> ReasoningEffortProfile {
        let supported = efforts ?? []
        guard !supported.isEmpty else { return .unsupported }
        return ReasoningEffortProfile.fromMetadata(
            supportedEfforts: supported,
            defaultEffort: defaultEffort,
            mandatory: reasoningMandatory,
            defaultEnabled: reasoningDefaultEnabled,
            preferNativeDefault: preferNativeDefault
        )
    }

    static func price(_ value: String?) -> String {
        guard let value, let price = Double(value), price.isFinite else { return "—" }
        guard price >= 0 else { return "Varies" }
        let million = price * 1_000_000
        if million > 0 && million < 0.0001 { return "<$0.0001" }
        return "$" + million.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(0...4)))
    }

    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy {
            "\(provider) \(name) \(id)".localizedCaseInsensitiveContains(String($0))
        }
    }

    static func decode(_ data: Data) throws -> [CatalogModel] {
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let rows = json?["data"] as? [[String: Any]] else { throw URLError(.cannotParseResponse) }
        var seen = Set<String>()
        return rows.compactMap { row in
            guard let id = row["id"] as? String, id.contains("/"), !id.hasSuffix(":batch"),
                  let architecture = row["architecture"] as? [String: Any],
                  let inputs = architecture["input_modalities"] as? [String],
                  let outputs = architecture["output_modalities"] as? [String],
                  inputs.contains("image"), inputs.contains("text"), outputs.contains("text") else { return nil }
            if let endpoints = row["endpoints"] as? [String], !endpoints.contains("/api/v1/chat/completions") {
                return nil
            }
            guard seen.insert(id).inserted else { return nil }
            let prices = row["pricing"] as? [String: Any]
            return CatalogModel(id: id, label: row["name"] as? String, prompt: prices?["prompt"] as? String,
                                completion: prices?["completion"] as? String, reasoning: row["reasoning"] as? [String: Any])
        }
    }

    static func fetch() async throws -> [CatalogModel] {
        let url = URL(string: "https://openrouter.ai/api/v1/models")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let models = try decode(data)
        guard !models.isEmpty else { throw URLError(.cannotParseResponse) }
        return models
    }
}

@MainActor @Observable
final class ActionCatalog {
    /// Sentinel value meaning "do not send a reasoning effort override; use the model's native default".
    static let nativeDefaultEffort = ReasoningEffortProfile.nativeDefaultSentinel

    private let defaults: UserDefaults
    var routing: OpenRouterRouting {
        didSet { defaults.set(routing.rawValue, forKey: "actionRouting") }
    }
    private var efforts: [String: String]
    private var providers: [String: String]
    private(set) var favorites: [String]
    private(set) var models: [CatalogModel]
    private(set) var chatGPTModels: [ChatGPTModel]
    private(set) var loading = false
    private(set) var failed = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        routing = OpenRouterRouting(rawValue: defaults.string(forKey: "actionRouting") ?? "") ?? .recommended
        efforts = defaults.dictionary(forKey: "actionEfforts") as? [String: String] ?? [:]
        providers = defaults.dictionary(forKey: "actionProviders") as? [String: String] ?? [:]
        favorites = defaults.stringArray(forKey: "favoriteActions") ?? []
        let data = defaults.data(forKey: "actionCatalog") ?? Data()
        models = (try? JSONDecoder().decode([CatalogModel].self, from: data)) ?? []
        let chatGPTData = defaults.data(forKey: ChatGPTAuth.cachedModelsKey) ?? Data()
        chatGPTModels = (try? JSONDecoder().decode([ChatGPTModel].self, from: chatGPTData)) ?? []
    }

    func model(_ id: String) -> CatalogModel {
        cachedOpenRouterModel(id) ?? CatalogModel(id: id)
    }

    func chatGPTModel(_ id: String) -> ChatGPTModel? {
        chatGPTModels.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    func updateChatGPTModels(_ fresh: [ChatGPTModel]) {
        chatGPTModels = fresh
        if let data = try? JSONEncoder().encode(fresh) {
            defaults.set(data, forKey: ChatGPTAuth.cachedModelsKey)
        }
    }

    func reloadChatGPTModels() {
        let data = defaults.data(forKey: ChatGPTAuth.cachedModelsKey) ?? Data()
        chatGPTModels = (try? JSONDecoder().decode([ChatGPTModel].self, from: data)) ?? []
    }

    private func cachedOpenRouterModel(_ id: String) -> CatalogModel? {
        models.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    // MARK: - Layered Reasoning Profile Resolution

    /// Resolves the active model's reasoning effort capabilities using a 3-layer hierarchy:
    /// 1. Live `ChatGPTModel` reasoning metadata (when channel is `.chatGPT` and reported by `/v1/models`).
    /// 2. Live OpenRouter catalog `reasoning` metadata (direct ID match for `.openRouter`, and
    ///    cross-referenced `openai/<id>` / `google/<id>` for `.chatGPT`/`.openAI`/`.gemini`,
    ///    adapted to channel constraints).
    /// 3. Built-in `ReasoningEffortProfile` from `ActionModels` (curated presets + family inference).
    func resolvedEffortProfile(for choice: ActionChoice) -> ResolvedReasoningProfile {
        switch choice {
        case .chatGPT(let modelID):
            return resolveDirectProfile(channel: .chatGPT, modelID: modelID, openRouterPrefix: "openai/")

        case .openAI(let modelID):
            return resolveDirectProfile(channel: .openAI, modelID: modelID, openRouterPrefix: "openai/")

        case .gemini(let modelID):
            return resolveDirectProfile(channel: .gemini, modelID: modelID, openRouterPrefix: "google/")

        case .automatic, .model:
            let modelID = choice.primaryID
            let preferNative = choice == .automatic || modelID.lowercased() == ActionPreset.deepSeek.rawValue
            if let liveModel = cachedOpenRouterModel(modelID) {
                let rawProfile = liveModel.reasoningProfile(preferNativeDefault: preferNative)
                let adapted = rawProfile.adapted(for: .openRouter, modelID: modelID)
                return ResolvedReasoningProfile(profile: adapted, source: .openRouterLive)
            }
            let inferred = ReasoningEffortProfile.infer(channel: .openRouter, modelID: modelID)
            if inferred.supportsReasoning {
                let finalProfile = preferNative
                    ? ReasoningEffortProfile(
                        supportedEfforts: inferred.supportedEfforts,
                        defaultEffort: inferred.defaultEffort,
                        recommendedFastEffort: nil,
                        mandatory: inferred.mandatory
                    )
                    : inferred
                return ResolvedReasoningProfile(profile: finalProfile, source: .builtInProfile)
            }
            return ResolvedReasoningProfile(profile: .unsupported, source: .unsupported)
        }
    }

    private func resolveDirectProfile(
        channel: ReasoningEffortChannel,
        modelID: String,
        openRouterPrefix: String
    ) -> ResolvedReasoningProfile {
        let liveChatGPT = (channel == .chatGPT) ? chatGPTModel(modelID) : nil

        // Layer 1: Live ChatGPT `/v1/models` reasoning metadata.
        if let liveChatGPT, let liveLevels = liveChatGPT.supportedReasoningLevels {
            if liveLevels.isEmpty {
                return ResolvedReasoningProfile(profile: .unsupported, source: .chatGPTLive)
            }
            let fallbackDefault = ReasoningEffortProfile.inferIfKnown(channel: .chatGPT, modelID: modelID)?.defaultEffort
            let profile = ReasoningEffortProfile.fromMetadata(
                supportedEfforts: liveLevels,
                defaultEffort: liveChatGPT.defaultReasoningLevel ?? fallbackDefault
            )
            return ResolvedReasoningProfile(profile: profile, source: .chatGPTLive)
        }

        // Layer 2: Live OpenRouter catalog cross-reference (`openai/<id>` or `google/<id>`).
        let baseResolved: ResolvedReasoningProfile
        let bareID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let crossRefID = bareID.contains("/") ? bareID : "\(openRouterPrefix)\(bareID)"
        if let crossModel = cachedOpenRouterModel(crossRefID) {
            let rawOR = crossModel.reasoningProfile()
            let adapted = rawOR.adapted(for: channel, modelID: bareID)
            if adapted.supportsReasoning {
                let source: ReasoningMetadataSource = rawOR.supportsReasoning ? .openRouterCrossReference : .builtInProfile
                baseResolved = ResolvedReasoningProfile(profile: adapted, source: source)
            } else {
                baseResolved = ResolvedReasoningProfile(profile: .unsupported, source: .unsupported)
            }
        } else {
            // Layer 3: Built-in preset + family inference.
            let inferred = ReasoningEffortProfile.infer(channel: channel, modelID: bareID)
            baseResolved = ResolvedReasoningProfile(
                profile: inferred,
                source: inferred.supportsReasoning ? .builtInProfile : .unsupported
            )
        }

        // If ChatGPT live metadata reported only a default level without an explicit supported list, apply it when valid.
        if let liveDefault = liveChatGPT?.defaultReasoningLevel,
           baseResolved.profile.supports(liveDefault),
           baseResolved.profile.defaultEffort != liveDefault {
            let enriched = ReasoningEffortProfile(
                supportedEfforts: baseResolved.profile.supportedEfforts,
                defaultEffort: liveDefault,
                recommendedFastEffort: baseResolved.profile.recommendedFastEffort,
                mandatory: baseResolved.profile.mandatory
            )
            return ResolvedReasoningProfile(profile: enriched, source: baseResolved.source)
        }
        return baseResolved
    }

    func reasoningProfile(for choice: ActionChoice) -> ReasoningEffortProfile {
        resolvedEffortProfile(for: choice).profile
    }

    func reasoningProfile(for channel: ReasoningEffortChannel, modelID: String) -> ReasoningEffortProfile {
        switch channel {
        case .chatGPT: return reasoningProfile(for: .chatGPT(modelID))
        case .openAI: return reasoningProfile(for: .openAI(modelID))
        case .gemini: return reasoningProfile(for: .gemini(modelID))
        case .openRouter: return reasoningProfile(for: .model(modelID))
        }
    }

    func supportedEfforts(for choice: ActionChoice) -> [String] {
        reasoningProfile(for: choice).supportedEfforts
    }

    /// Best low-latency effort recommended by Stardive for `choice`, or `nil` when native default is preferred/unsupported.
    func recommendedFastEffort(for choice: ActionChoice) -> String? {
        guard choice != .automatic else { return nil }
        return reasoningProfile(for: choice).recommendedFastEffort
    }

    /// Whether an unset reasoning preference should use Stardive's smart low-latency recommendation.
    func prefersFastDefaultEffort(for choice: ActionChoice) -> Bool {
        recommendedFastEffort(for: choice) != nil
    }

    private func storageKey(for choice: ActionChoice, namespace: String) -> String {
        namespace.isEmpty ? choice.rawValue : "\(namespace)::\(choice.rawValue)"
    }

    /// The user's explicit reasoning preference (`nil` = Stardive smart default, `"auto"` = model native default).
    /// Unsupported stored values return `nil` so callers and SwiftUI Pickers never observe invalid tags.
    func effort(for choice: ActionChoice, namespace: String = "") -> String? {
        guard let raw = efforts[storageKey(for: choice, namespace: namespace)]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let profile = reasoningProfile(for: choice)
        guard profile.supportsReasoning else { return nil }
        let lower = raw.lowercased()
        if lower == Self.nativeDefaultEffort {
            return prefersFastDefaultEffort(for: choice) ? Self.nativeDefaultEffort : nil
        }
        return profile.supports(lower) ? lower : nil
    }

    /// Resolves any explicit or stored preference into a safe API effort value (`nil` omits the parameter).
    func effectiveReasoningEffort(for choice: ActionChoice, requested: String?) -> String? {
        let profile = reasoningProfile(for: choice)
        return profile.resolve(
            requested: requested,
            preferFast: prefersFastDefaultEffort(for: choice)
        ).effectiveEffort
    }

    /// The effective reasoning effort to send to the API (`nil` omits the override for native default).
    func resolvedEffort(for choice: ActionChoice, namespace: String = "") -> String? {
        effectiveReasoningEffort(for: choice, requested: effort(for: choice, namespace: namespace))
    }

    /// Default fast reasoning effort for a direct provider model when no per-model override applies.
    static func defaultDirectEffort(for choice: ActionChoice) -> String? {
        switch choice {
        case .chatGPT(let modelID):
            return ReasoningEffortProfile.infer(channel: .chatGPT, modelID: modelID).recommendedFastEffort
        case .openAI(let modelID):
            return ReasoningEffortProfile.infer(channel: .openAI, modelID: modelID).recommendedFastEffort
        case .gemini(let modelID):
            return ReasoningEffortProfile.infer(channel: .gemini, modelID: modelID).recommendedFastEffort
        case .automatic, .model:
            return nil
        }
    }

    /// Builds the Simplified Chinese reasoning depth picker options, guaranteed-valid selection tag,
    /// and summary copy for `choice`.
    func effortPickerState(for choice: ActionChoice, namespace: String = "") -> ReasoningEffortPickerState {
        let resolved = resolvedEffortProfile(for: choice)
        let profile = resolved.profile
        guard profile.supportsReasoning else {
            return ReasoningEffortPickerState(
                profile: profile,
                source: resolved.source,
                presetOptions: [],
                levelOptions: [],
                selectedTag: nil,
                effectiveEffort: nil,
                footerText: "该模型不支持推理深度调节，请求时将自动省略该参数。",
                compactSummary: nil
            )
        }

        let fast = recommendedFastEffort(for: choice)
        let nativeDefault = profile.defaultEffort
        let smartMatchesNative = (fast != nil && fast == nativeDefault)

        var presetOptions: [ReasoningEffortPickerOption] = []
        if let fast {
            if smartMatchesNative {
                presetOptions.append(ReasoningEffortPickerOption(
                    tag: nil,
                    title: "智能推荐（\(L10n.effortShortTitle(fast)) · 同模型默认）",
                    isPinnedLevel: false
                ))
            } else {
                presetOptions.append(ReasoningEffortPickerOption(
                    tag: nil,
                    title: "智能推荐（\(L10n.effortShortTitle(fast)) · 极速）",
                    isPinnedLevel: false
                ))
                let nativeTitle = nativeDefault.map { "模型默认（原生：\(L10n.effortShortTitle($0))）" }
                    ?? "模型默认（不传参数）"
                presetOptions.append(ReasoningEffortPickerOption(
                    tag: Self.nativeDefaultEffort,
                    title: nativeTitle,
                    isPinnedLevel: false
                ))
            }
        } else {
            let nativeTitle = nativeDefault.map { "模型默认（原生：\(L10n.effortShortTitle($0))）" }
                ?? "模型默认（不传参数）"
            presetOptions.append(ReasoningEffortPickerOption(
                tag: nil,
                title: nativeTitle,
                isPinnedLevel: false
            ))
        }

        let levelOptions = profile.supportedEfforts.map { level in
            ReasoningEffortPickerOption(
                tag: level,
                title: L10n.effortOptionTitle(level),
                isPinnedLevel: true
            )
        }

        let allTags = Set((presetOptions + levelOptions).map(\.tag))
        let storedValid = effort(for: choice, namespace: namespace)
        let selectedTag: String? = allTags.contains(storedValid) ? storedValid : nil
        let effective = resolvedEffort(for: choice, namespace: namespace)

        let activeLine: String
        let compactSummary: String
        if let pinned = selectedTag, pinned != Self.nativeDefaultEffort {
            let short = L10n.effortShortTitle(pinned)
            activeLine = "当前生效：\(short)（手动固定）"
            compactSummary = "推理：\(short)"
        } else if let effective {
            let short = L10n.effortShortTitle(effective)
            if smartMatchesNative {
                activeLine = "当前生效：\(short)（智能推荐 · 同模型默认）"
            } else {
                activeLine = "当前生效：\(short)（智能推荐）"
            }
            compactSummary = "推理：\(short)（智能推荐）"
        } else if let nativeDefault {
            let short = L10n.effortShortTitle(nativeDefault)
            activeLine = "当前生效：模型默认（原生：\(short)，不传参数）"
            compactSummary = "推理：模型默认（\(short)）"
        } else {
            activeLine = "当前生效：模型默认（不传参数）"
            compactSummary = "推理：模型默认"
        }

        let supportedList = profile.supportedEfforts.map(L10n.effortShortTitle).joined(separator: " / ")
        let mandatorySuffix = profile.mandatory ? "（不可关闭）" : ""
        let sourceSuffix = L10n.effortSourceTitle(resolved.source).map { " · 来源：\($0)" } ?? ""
        let supportLine = "该模型支持：\(supportedList)\(mandatorySuffix)\(sourceSuffix)"

        return ReasoningEffortPickerState(
            profile: profile,
            source: resolved.source,
            presetOptions: presetOptions,
            levelOptions: levelOptions,
            selectedTag: selectedTag,
            effectiveEffort: effective,
            footerText: "\(activeLine)\n\(supportLine)",
            compactSummary: compactSummary
        )
    }

    func setEffort(_ value: String?, for choice: ActionChoice, namespace: String = "") {
        efforts[storageKey(for: choice, namespace: namespace)] = value
        defaults.set(efforts, forKey: "actionEfforts")
    }

    func provider(for choice: ActionChoice, namespace: String = "") -> String? {
        providers[storageKey(for: choice, namespace: namespace)]
    }

    func setProvider(_ tag: String?, for choice: ActionChoice, namespace: String = "") {
        providers[storageKey(for: choice, namespace: namespace)] = tag
        defaults.set(providers, forKey: "actionProviders")
    }

    func actionModels(for choice: ActionChoice, apiKey: String, namespace: String = "", isPlanner: Bool = false)
        -> (primary: ChatCompletionsActionModel, fallback: ChatCompletionsActionModel?) {
        let profile = reasoningProfile(for: choice)
        let effort = resolvedEffort(for: choice, namespace: namespace)
        let timeout = ActionModelBudgets.timeout(forEffort: effort, isPlanner: isPlanner)
        let maxTokens = ActionModelBudgets.maxOutputTokens(forEffort: effort, isPlanner: isPlanner)
        let primary = ChatCompletionsActionModel.openRouterModel(
            id: choice.primaryID, apiKey: apiKey, routing: routing,
            effort: effort,
            providerTag: provider(for: choice, namespace: namespace),
            reasoningProfile: profile,
            timeout: timeout,
            maxTokens: maxTokens)
        // A DeepSeek endpoint or reasoning level is not a valid override for Terra.
        guard choice == .automatic else { return (primary, nil) }
        return (primary, .openRouterModel(
            id: ActionPreset.terra.rawValue,
            apiKey: apiKey,
            routing: routing,
            timeout: ActionModelBudgets.timeout(forEffort: nil, isPlanner: isPlanner),
            maxTokens: ActionModelBudgets.maxOutputTokens(forEffort: nil, isPlanner: isPlanner)
        ))
    }

    func toggleFavorite(_ id: String) {
        if favorites.contains(id) {
            favorites.removeAll { $0 == id }
        } else {
            favorites.insert(id, at: 0)
        }
        defaults.set(favorites, forKey: "favoriteActions")
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        failed = false
        defer { loading = false }
        do {
            let fresh = try await CatalogModel.fetch()
            try Task.checkCancellation()
            models = fresh
            defaults.set(try JSONEncoder().encode(fresh), forKey: "actionCatalog")
        } catch {
            failed = !Task.isCancelled
        }
    }
}
