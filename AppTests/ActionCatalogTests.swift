import XCTest
import AVFoundation
import ActionModels
import AgentLoop
import StardiveProtocol
@testable import Stardive

final class TapHistoryTests: XCTestCase {
    func testPrivateBoundedTapHistory() {
        let log = SessionLog()
        let screen = Observation(jpeg: nil, width: 440, height: 956, elements: [
            ScreenElement(index: 1, kind: "Button", label: "Compose post", x: 375, y: 808, width: 56, height: 56),
            ScreenElement(index: 2, kind: "Key", label: "7", x: 5, y: 500, width: 32, height: 32),
            ScreenElement(index: 3, kind: "Cell", label: "Private content", x: 0, y: 160, width: 440, height: 100),
        ])
        log.recordTap(.type(text: "Secret"), on: screen)
        log.recordTap(.tap(element: 2), on: screen)
        log.recordTap(.tapPoint(x: 12, y: 510), on: screen)
        XCTAssertTrue(log.recentTaps.isEmpty)
        for _ in 0..<20 { log.recordTap(.tap(element: 3), on: screen) }
        log.recordTap(.tap(element: 1), on: screen)
        XCTAssertEqual(log.recentTaps.count, 20)
        XCTAssertTrue(log.recentTaps[0].contains("Compose post #1"))
        XCTAssertTrue(log.recentTaps[0].contains("403, 836"))
        XCTAssertFalse(log.recentTaps.joined().contains("Private content"))
        log.clearTaps()
        XCTAssertTrue(log.recentTaps.isEmpty)
    }
}

final class ActionCatalogTests: XCTestCase {
    func testEffortMetadataDistinguishesNullFromMissingAndMandatory() throws {
        let models = try CatalogModel.decode(Data(#"""
        {"data":[
          {"id":"a/one","architecture":{"input_modalities":["image","text"],"output_modalities":["text"]},"reasoning":{"mandatory":true,"supported_efforts":["high","low","none"],"default_effort":"high"}},
          {"id":"a/two","architecture":{"input_modalities":["image","text"],"output_modalities":["text"]},"reasoning":{"supported_efforts":null}},
          {"id":"a/three","architecture":{"input_modalities":["image","text"],"output_modalities":["text"]},"reasoning":{"mandatory":false}}
        ]}
        """#.utf8))
        XCTAssertEqual(models[0].efforts, ["low", "high"])
        XCTAssertEqual(models[0].defaultEffort, "high")
        XCTAssertEqual(models[1].efforts, ["none", "minimal", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(models[2].efforts, [])
    }

    @MainActor
    func testSavedOverridesAreScopedAndCannotLeakIntoFallback() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let deepSeek = CatalogModel(id: ActionPreset.deepSeek.rawValue, reasoning: ["supported_efforts": ["low", "none"]])
        defaults.set(try JSONEncoder().encode([deepSeek]), forKey: "actionCatalog")
        let catalog = ActionCatalog(defaults: defaults)
        XCTAssertEqual(catalog.routing, .recommended)
        let first = catalog.actionModels(for: .automatic, apiKey: "test")
        XCTAssertEqual(first.primary.configuration.extraBody, ChatCompletionsActionModel.deepSeekFlash(apiKey: "test").configuration.extraBody)
        XCTAssertEqual(first.fallback?.configuration.extraBody, ChatCompletionsActionModel.terraFast(apiKey: "test").configuration.extraBody)
        catalog.setEffort("low", for: .automatic)
        catalog.setProvider("modal/fast", for: .automatic)
        let restored = ActionCatalog(defaults: defaults)
        let models = restored.actionModels(for: .automatic, apiKey: "test")
        XCTAssertEqual(models.primary.configuration.extraBody["reasoning"], ["effort": "low"])
        XCTAssertEqual(models.primary.configuration.extraBody["provider"], ["order": ["modal/fast"], "allow_fallbacks": false])
        XCTAssertEqual(models.fallback?.configuration.extraBody, first.fallback?.configuration.extraBody)
        let manual = ActionChoice.model(deepSeek.id)
        XCTAssertNil(restored.effort(for: manual))
        XCTAssertNil(restored.provider(for: manual))
        XCTAssertNil(restored.actionModels(for: manual, apiKey: "test").fallback)
        restored.setEffort("medium", for: .automatic)
        XCTAssertNil(restored.effort(for: .automatic))
        restored.setProvider(nil, for: .automatic)
        restored.routing = .ultrafast
        let reloaded = ActionCatalog(defaults: defaults)
        XCTAssertNil(reloaded.provider(for: .automatic))
        XCTAssertEqual(reloaded.routing, .ultrafast)
        defaults.set("price", forKey: "actionRouting")
        XCTAssertEqual(ActionCatalog(defaults: defaults).routing, .price)
    }

    func testProviderVariantsKeepTheirExactSlugsAndPricing() throws {
        let endpoints = try ProviderEndpoint.decode(Data(#"""
        {"data":{"endpoints":[
            {"provider_name":"Modal","tag":"modal/fast","service_tier":"priority","pricing":{"prompt":"0.00000025","completion":"0.000001"}},
            {"provider_name":"Modal","tag":"modal"},
            {"provider_name":"Modal","tag":"modal/fast"},
            {"provider_name":"Unknown"}
        ]}}
        """#.utf8))
        XCTAssertEqual(endpoints.map(\.id), ["modal", "modal/fast"])
        XCTAssertEqual(endpoints.last?.rates, "$0.25 in  /  $1 out")
        XCTAssertEqual(endpoints.last?.tier, "priority")
    }

    func testCatalogKeepsOnlyVisionChatModelsAndDeduplicates() throws {
        let data = Data(#"""
        {"data":[
          {"id":"acme/sight","name":"Acme: Sight","architecture":{"input_modalities":["image","text"],"output_modalities":["text"]},"pricing":{"prompt":"0.000000034","completion":"0.000005"}},
          {"id":"acme/sight","architecture":{"input_modalities":["text","image"],"output_modalities":["text"]}},
          {"id":"acme/text","architecture":{"input_modalities":["text"],"output_modalities":["text"]}},
          {"id":"acme/bad","architecture":{"input_modalities":["image","text"],"output_modalities":["image"]}},
          {"id":"acme/sight:batch","architecture":{"input_modalities":["image","text"],"output_modalities":["text"]}},
          {"id":"acme/nochat","architecture":{"input_modalities":["image","text"],"output_modalities":["text"]},"endpoints":["/api/v1/responses"]},
          {"id":"missing-fields"},
          {"id":"other/vision","name":"Partner: View","architecture":{"input_modalities":["image","text"],"output_modalities":["text"]},"pricing":{"prompt":"0","completion":"-1"}}
        ]}
        """#.utf8)
        let models = try CatalogModel.decode(data)
        XCTAssertEqual(models.map(\.id), ["acme/sight", "other/vision"])
        XCTAssertTrue(models[0].matches("ACME"))
        XCTAssertTrue(models[0].matches("sight"))
        XCTAssertTrue(models[1].matches("other"))
        XCTAssertTrue(models[1].matches("partner"))
        XCTAssertFalse(models[1].matches("acme"))
        XCTAssertEqual(models[0].inputPrice, "$0.034")
        XCTAssertEqual(models[0].outputPrice, "$5")
        XCTAssertEqual(models[1].inputPrice, "$0")
        XCTAssertEqual(models[1].outputPrice, "Varies")
    }

    func testLegacyChoicesAndNewSlugs() {
        for (stored, preset) in [("deepSeek", ActionPreset.deepSeek), ("gemini", .gemini), ("opus", .opus), ("terra", .terra)] {
            XCTAssertEqual(ActionChoice(rawValue: stored), .model(preset.rawValue))
        }
        XCTAssertEqual(ActionChoice(rawValue: "acme/vision"), .model("acme/vision"))
        XCTAssertEqual(ActionChoice(rawValue: "openai-direct:gpt-6.1-terra"), .openAI("gpt-6.1-terra"))
        XCTAssertEqual(ActionChoice(rawValue: "chatgpt-plan:gpt-6-luna"), .chatGPT("gpt-6-luna"))
        XCTAssertEqual(ActionChoice(rawValue: "gemini-direct:gemini-3.8-flash"), .gemini("gemini-3.8-flash"))
        XCTAssertEqual(ActionChoice.openAI("gpt-6.1-terra").rawValue, "openai-direct:gpt-6.1-terra")
        XCTAssertEqual(ActionChoice.chatGPT("gpt-6-luna").rawValue, "chatgpt-plan:gpt-6-luna")
        XCTAssertEqual(ActionChoice.gemini("gemini-3.8-flash").rawValue, "gemini-direct:gemini-3.8-flash")
        XCTAssertEqual(ActionChoice(rawValue: "automatic"), .automatic)
        XCTAssertNil(ActionChoice(rawValue: ""))
        XCTAssertNil(ActionChoice(rawValue: "openai-direct:"))
        XCTAssertNil(ActionChoice(rawValue: "chatgpt-plan:"))
        XCTAssertNil(ActionChoice(rawValue: "gemini-direct:"))
        XCTAssertEqual(VoiceChoice(rawValue: "openai-speech:gpt-transcribe"), .openAI(.gptTranscribe))
        XCTAssertEqual(VoiceChoice(rawValue: "openai-speech:live:gpt-4o-mini-transcribe"), .openAI(.gpt4oMiniLive))
        XCTAssertEqual(VoiceChoice(rawValue: "gemini-speech:live:gemini-transcribe-live-1"), .gemini(.transcribeLive))
        XCTAssertEqual(VoiceChoice(rawValue: "gemini-speech:gemini-transcribe-1"), .gemini(.transcribe1))
    }

    @MainActor
    func testDirectModelsDefaultToLowEffortAndRespectOverridesAndGeminiGuards() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let catalog = ActionCatalog(defaults: defaults)

        // Direct ChatGPT, OpenAI, and Gemini reasoning models default to "low" when unset.
        let chatGPT = ActionChoice.chatGPT(OpenAIActionPreset.gpt61Terra.rawValue)
        let openAI = ActionChoice.openAI(OpenAIActionPreset.gpt6Luna.rawValue)
        let gemini38 = ActionChoice.gemini(GeminiActionPreset.gemini38Flash.rawValue)
        let gemini35Lite = ActionChoice.gemini(GeminiActionPreset.gemini35FlashLite.rawValue)
        let gemini4 = ActionChoice.gemini(GeminiActionPreset.gemini4Hydrogen.rawValue)
        let geminiHelium = ActionChoice.gemini(GeminiActionPreset.geminiHelium.rawValue)
        let gemini4Carbon = ActionChoice.gemini(GeminiActionPreset.gemini4Carbon.rawValue)

        for choice in [chatGPT, openAI, gemini38, gemini35Lite, gemini4, geminiHelium, gemini4Carbon] {
            XCTAssertNil(catalog.effort(for: choice))
            XCTAssertEqual(catalog.resolvedEffort(for: choice), "low")
            XCTAssertEqual(ActionCatalog.defaultDirectEffort(for: choice), "low")
        }

        // Exact per-model supported levels verified against official OpenAI & Gemini APIs.
        XCTAssertEqual(catalog.supportedEfforts(for: chatGPT), ["none", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(catalog.supportedEfforts(for: gemini38), ["low", "medium", "high"])
        XCTAssertEqual(catalog.supportedEfforts(for: gemini35Lite), ["minimal", "low", "medium", "high"])
        XCTAssertEqual(catalog.supportedEfforts(for: gemini4), ["low", "medium", "high", "xhigh"])
        XCTAssertEqual(catalog.supportedEfforts(for: geminiHelium), ["minimal", "low", "medium", "high", "xhigh"])
        XCTAssertEqual(catalog.supportedEfforts(for: gemini4Carbon), ["low", "medium", "high"])

        // Gemini 3.8 Flash and Gemini 4 Hydrogen reject "minimal", falling back safely to "low".
        for noMinimal in [gemini38, gemini4] {
            catalog.setEffort("minimal", for: noMinimal)
            XCTAssertNil(catalog.effort(for: noMinimal))
            XCTAssertEqual(catalog.resolvedEffort(for: noMinimal), "low")
        }

        // Explicit "auto" selects the model's native default (sending nil).
        catalog.setEffort(ActionCatalog.nativeDefaultEffort, for: chatGPT)
        catalog.setEffort("high", for: openAI)
        catalog.setEffort("minimal", for: gemini35Lite)
        catalog.setEffort("xhigh", for: gemini4)

        let reloaded = ActionCatalog(defaults: defaults)
        XCTAssertEqual(reloaded.effort(for: chatGPT), ActionCatalog.nativeDefaultEffort)
        XCTAssertNil(reloaded.resolvedEffort(for: chatGPT))
        XCTAssertEqual(reloaded.effort(for: openAI), "high")
        XCTAssertEqual(reloaded.resolvedEffort(for: openAI), "high")
        XCTAssertEqual(reloaded.effort(for: gemini35Lite), "minimal")
        XCTAssertEqual(reloaded.resolvedEffort(for: gemini35Lite), "minimal")
        XCTAssertEqual(reloaded.effort(for: gemini4), "xhigh")
        XCTAssertEqual(reloaded.resolvedEffort(for: gemini4), "xhigh")

        // Non-reasoning OpenAI & Gemini models never emit a reasoning effort.
        for nonReasoning in [ActionChoice.openAI(OpenAIActionPreset.gpt4o.rawValue),
                             ActionChoice.chatGPT(OpenAIActionPreset.gpt41Mini.rawValue),
                             ActionChoice.openAI("gpt-4.1-nano"),
                             ActionChoice.gemini("gemini-2.0-flash")] {
            XCTAssertTrue(reloaded.supportedEfforts(for: nonReasoning).isEmpty)
            XCTAssertNil(reloaded.resolvedEffort(for: nonReasoning))
            XCTAssertNil(ActionCatalog.defaultDirectEffort(for: nonReasoning))
            reloaded.setEffort("low", for: nonReasoning)
            XCTAssertNil(reloaded.effort(for: nonReasoning))
            XCTAssertNil(reloaded.resolvedEffort(for: nonReasoning))
        }
    }

    @MainActor
    func testLayeredResolutionPrecedenceAcrossAllChannels() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Layer 3 (cold start, empty OpenRouter & ChatGPT caches): Core presets & family inference work offline.
        let coldCatalog = ActionCatalog(defaults: defaults)
        let coldOpenRouterTerra = coldCatalog.resolvedEffortProfile(for: .model(ActionPreset.terra.rawValue))
        XCTAssertEqual(coldOpenRouterTerra.source, .builtInProfile)
        XCTAssertEqual(coldOpenRouterTerra.profile.supportedEfforts, ["none", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(coldCatalog.resolvedEffort(for: .model(ActionPreset.terra.rawValue)), "low")

        let coldMimo = coldCatalog.resolvedEffortProfile(for: .model(ActionPreset.mimoFlash.rawValue))
        XCTAssertEqual(coldMimo.source, .unsupported)
        XCTAssertFalse(coldMimo.profile.supportsReasoning)

        let coldGpt54Pro = coldCatalog.resolvedEffortProfile(for: .openAI("gpt-5.4-pro"))
        XCTAssertEqual(coldGpt54Pro.source, .builtInProfile)
        XCTAssertEqual(coldGpt54Pro.profile.supportedEfforts, ["medium", "high", "xhigh"])
        XCTAssertEqual(coldCatalog.resolvedEffort(for: .openAI("gpt-5.4-pro")), "medium")

        // Layer 2: Populate OpenRouter catalog for direct OpenRouter + cross-channel openai/ and google/ lookup.
        let orModels: [CatalogModel] = [
            CatalogModel(
                id: "openai/gpt-6.1-terra",
                reasoning: [
                    "supported_efforts": ["none", "low", "medium", "high", "xhigh"],
                    "default_effort": "medium",
                    "mandatory": false,
                ]
            ),
            CatalogModel(
                id: "openai/gpt-5.4-mini",
                reasoning: [
                    "supported_efforts": ["none", "low", "medium", "high", "xhigh"],
                    "default_effort": "medium",
                    "default_enabled": false,
                    "mandatory": false,
                ]
            ),
            CatalogModel(
                id: "google/gemini-3.8-flash",
                reasoning: [
                    "supported_efforts": ["none", "low", "medium", "high"],
                    "default_effort": "medium",
                    "mandatory": false,
                ]
            ),
            CatalogModel(
                id: "google/gemini-2.5-flash",
                reasoning: ["mandatory": false]
            ),
            CatalogModel(
                id: "openai/gpt-future-vision",
                reasoning: [
                    "supported_efforts": ["low", "high"],
                    "default_effort": "high",
                    "mandatory": true,
                ]
            ),
        ]
        defaults.set(try JSONEncoder().encode(orModels), forKey: "actionCatalog")

        // Layer 1: Live ChatGPT `/v1/models` overrides OpenRouter & Core for `.chatGPT` only.
        let liveChatGPT: [ChatGPTModel] = [
            ChatGPTModel(
                id: "gpt-6.1-terra",
                name: "GPT-6.1 Terra",
                supportedReasoningLevels: ["low", "medium", "high"],
                defaultReasoningLevel: "high"
            ),
            ChatGPTModel(
                id: "gpt-custom-noreason",
                name: "GPT No Reason",
                supportedReasoningLevels: [],
                defaultReasoningLevel: nil
            ),
        ]
        defaults.set(try JSONEncoder().encode(liveChatGPT), forKey: ChatGPTAuth.cachedModelsKey)

        let layered = ActionCatalog(defaults: defaults)

        // ChatGPT live wins over OpenRouter for `.chatGPT("gpt-6.1-terra")`.
        let chatGPTTerra = layered.resolvedEffortProfile(for: .chatGPT("gpt-6.1-terra"))
        XCTAssertEqual(chatGPTTerra.source, .chatGPTLive)
        XCTAssertEqual(chatGPTTerra.profile.supportedEfforts, ["low", "medium", "high"])
        XCTAssertEqual(chatGPTTerra.profile.defaultEffort, "high")
        XCTAssertTrue(chatGPTTerra.profile.mandatory)

        // ChatGPT live explicit `[]` marks model unsupported.
        let chatGPTNoReason = layered.resolvedEffortProfile(for: .chatGPT("gpt-custom-noreason"))
        XCTAssertEqual(chatGPTNoReason.source, .chatGPTLive)
        XCTAssertFalse(chatGPTNoReason.profile.supportsReasoning)

        // Direct `.openAI` does NOT use ChatGPT live metadata; uses OpenRouter cross-ref (`openai/<id>`).
        let openAITerra = layered.resolvedEffortProfile(for: .openAI("gpt-6.1-terra"))
        XCTAssertEqual(openAITerra.source, .openRouterCrossReference)
        XCTAssertEqual(openAITerra.profile.supportedEfforts, ["none", "low", "medium", "high", "xhigh"])
        XCTAssertEqual(openAITerra.profile.defaultEffort, "medium")

        let openAIFuture = layered.resolvedEffortProfile(for: .openAI("gpt-future-vision"))
        XCTAssertEqual(openAIFuture.source, .openRouterCrossReference)
        XCTAssertEqual(openAIFuture.profile.supportedEfforts, ["low", "high"])

        // OpenRouter `default_enabled: false` sets native default to `"none"` when `"none"` is supported.
        let orMini = layered.resolvedEffortProfile(for: .model("openai/gpt-5.4-mini"))
        XCTAssertEqual(orMini.source, .openRouterLive)
        XCTAssertEqual(orMini.profile.defaultEffort, "none")

        // Cross-referenced `google/gemini-3.8-flash` strips gateway `"none"` for direct `.gemini` (HTTP 400 safety).
        let directGemini38 = layered.resolvedEffortProfile(for: .gemini("gemini-3.8-flash"))
        XCTAssertEqual(directGemini38.source, .openRouterCrossReference)
        XCTAssertEqual(directGemini38.profile.supportedEfforts, ["low", "medium", "high"])
        XCTAssertTrue(directGemini38.profile.mandatory)

        // Cross-referenced toggle-only OpenRouter `google/gemini-2.5-flash` (`[]`) restores direct Gemini 2.5 efforts.
        let directGemini25 = layered.resolvedEffortProfile(for: .gemini("gemini-2.5-flash"))
        XCTAssertEqual(directGemini25.source, .builtInProfile)
        XCTAssertEqual(directGemini25.profile.supportedEfforts, ["none", "minimal", "low", "medium", "high"])
    }

    @MainActor
    func testPickerStateGuaranteesValidTagsNoDuplicatesAndChineseCopy() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let catalog = ActionCatalog(defaults: defaults)

        // 1. Standard reasoning model where fast ("low") != native default ("medium").
        let terra = ActionChoice.openAI(OpenAIActionPreset.gpt61Terra.rawValue)
        let terraState = catalog.effortPickerState(for: terra)
        XCTAssertTrue(terraState.isSupported)
        XCTAssertEqual(terraState.presetOptions.map(\.tag), [nil, ActionCatalog.nativeDefaultEffort])
        XCTAssertEqual(terraState.presetOptions.map(\.title), ["智能推荐（低 · 极速）", "模型默认（原生：中）"])
        XCTAssertEqual(terraState.levelOptions.map(\.tag), ["none", "low", "medium", "high", "xhigh", "max"].map(Optional.some))
        XCTAssertEqual(Set(terraState.allOptions.map(\.title)).count, terraState.allOptions.count)
        XCTAssertEqual(Set(terraState.allOptions.map(\.tag)).count, terraState.allOptions.count)
        XCTAssertTrue(terraState.allOptions.map(\.tag).contains(terraState.selectedTag))
        XCTAssertTrue(terraState.footerText.contains("当前生效：低（智能推荐）"))
        XCTAssertTrue(terraState.footerText.contains("该模型支持：关闭 / 低 / 中 / 高 / 超高 / 最高"))
        XCTAssertFalse(terraState.footerText.contains("不可关闭"))

        // 2. Mandatory reasoning model with smart != native default ("high") shows "不可关闭".
        let hydrogen = ActionChoice.gemini(GeminiActionPreset.gemini4Hydrogen.rawValue)
        let hydrogenState = catalog.effortPickerState(for: hydrogen)
        XCTAssertEqual(hydrogenState.presetOptions.map(\.title), ["智能推荐（低 · 极速）", "模型默认（原生：高）"])
        XCTAssertTrue(hydrogenState.footerText.contains("该模型支持：低 / 中 / 高 / 超高（不可关闭）"))

        // 3. Model where smart fast == native default (`gpt-5.4-pro`: both "medium") omits redundant "auto" option.
        let gpt54Pro = ActionChoice.openAI("gpt-5.4-pro")
        catalog.setEffort(ActionCatalog.nativeDefaultEffort, for: gpt54Pro)
        let proState = catalog.effortPickerState(for: gpt54Pro)
        XCTAssertEqual(proState.presetOptions.map(\.tag), [nil])
        XCTAssertEqual(proState.presetOptions.map(\.title), ["智能推荐（中 · 同模型默认）"])
        XCTAssertEqual(proState.levelOptions.map(\.tag), ["medium", "high", "xhigh"].map(Optional.some))
        // Even with stored "auto", selectedTag normalizes to nil (a valid rendered tag!).
        XCTAssertNil(proState.selectedTag)
        XCTAssertTrue(proState.allOptions.map(\.tag).contains(proState.selectedTag))

        // 4. Automatic / DeepSeek (no fast override) omits redundant "auto" and safely handles stale stored "auto".
        catalog.setEffort(ActionCatalog.nativeDefaultEffort, for: .automatic)
        let autoState = catalog.effortPickerState(for: .automatic)
        XCTAssertTrue(autoState.isSupported)
        XCTAssertEqual(autoState.presetOptions.map(\.tag), [nil])
        XCTAssertEqual(autoState.presetOptions.map(\.title), ["模型默认（原生：高）"])
        XCTAssertNil(autoState.selectedTag)
        XCTAssertTrue(autoState.allOptions.map(\.tag).contains(autoState.selectedTag))
        XCTAssertEqual(Set(autoState.allOptions.map(\.title)).count, autoState.allOptions.count)

        // 5. Stale unsupported stored value clamps safely and keeps selectedTag valid.
        let carbon = ActionChoice.gemini(GeminiActionPreset.gemini4Carbon.rawValue)
        catalog.setEffort("xhigh", for: carbon)
        let carbonState = catalog.effortPickerState(for: carbon)
        XCTAssertNil(carbonState.selectedTag)
        XCTAssertEqual(carbonState.effectiveEffort, "low")
        XCTAssertEqual(catalog.effectiveReasoningEffort(for: carbon, requested: "xhigh"), "high")
        XCTAssertTrue(carbonState.allOptions.map(\.tag).contains(carbonState.selectedTag))

        // 6. Non-reasoning model reports unsupported with Chinese copy and no options.
        let gpt4o = ActionChoice.openAI(OpenAIActionPreset.gpt4o.rawValue)
        let unsupportedState = catalog.effortPickerState(for: gpt4o)
        XCTAssertFalse(unsupportedState.isSupported)
        XCTAssertTrue(unsupportedState.allOptions.isEmpty)
        XCTAssertNil(unsupportedState.effectiveEffort)
        XCTAssertNil(unsupportedState.compactSummary)
        XCTAssertTrue(unsupportedState.footerText.contains("不支持推理深度调节"))
    }

    @MainActor
    func testManualOpenRouterModelsPreferLowWhenSupportedWhileAutomaticStaysUnchanged() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let deepSeek = CatalogModel(id: ActionPreset.deepSeek.rawValue, reasoning: ["supported_efforts": ["low", "none"]])
        let terra = CatalogModel(id: ActionPreset.terra.rawValue, reasoning: ["supported_efforts": ["low", "medium", "high"], "default_effort": "medium"])
        defaults.set(try JSONEncoder().encode([deepSeek, terra]), forKey: "actionCatalog")

        let catalog = ActionCatalog(defaults: defaults)
        let manualTerra = ActionChoice.model(terra.id)
        let manualDeepSeek = ActionChoice.model(deepSeek.id)

        XCTAssertNil(catalog.effort(for: manualTerra))
        XCTAssertTrue(catalog.prefersFastDefaultEffort(for: manualTerra))
        XCTAssertEqual(catalog.resolvedEffort(for: manualTerra), "low")
        XCTAssertEqual(catalog.actionModels(for: manualTerra, apiKey: "test").primary.configuration.extraBody["reasoning"], ["effort": "low"])

        // Switching manual OpenRouter model to native default omits the reasoning override.
        catalog.setEffort(ActionCatalog.nativeDefaultEffort, for: manualTerra)
        XCTAssertNil(catalog.resolvedEffort(for: manualTerra))
        XCTAssertNil(catalog.actionModels(for: manualTerra, apiKey: "test").primary.configuration.extraBody["reasoning"])

        // Automatic & DeepSeek Flash retain their native ~30-token fast reasoning when unset.
        XCTAssertFalse(catalog.prefersFastDefaultEffort(for: .automatic))
        XCTAssertFalse(catalog.prefersFastDefaultEffort(for: manualDeepSeek))
        XCTAssertNil(catalog.resolvedEffort(for: .automatic))
        XCTAssertNil(catalog.resolvedEffort(for: manualDeepSeek))
    }
}

final class SessionSettingsTests: XCTestCase {
    @MainActor
    func testParallelListeningAndEarlyStartPersistenceDefaults() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Default values before any save.
        XCTAssertTrue(SessionController.loadParallelListening(from: defaults))
        XCTAssertFalse(SessionController.loadEarlyStartWhileSpeaking(from: defaults))

        SessionController.saveParallelListening(false, to: defaults)
        SessionController.saveEarlyStartWhileSpeaking(true, to: defaults)

        XCTAssertFalse(SessionController.loadParallelListening(from: defaults))
        XCTAssertTrue(SessionController.loadEarlyStartWhileSpeaking(from: defaults))

        SessionController.saveParallelListening(true, to: defaults)
        XCTAssertTrue(SessionController.loadParallelListening(from: defaults))

        XCTAssertEqual(SessionController.loadUserContext(from: defaults), "")
        SessionController.saveUserContext("地址：公司\n不吃香菜", to: defaults)
        XCTAssertEqual(SessionController.loadUserContext(from: defaults), "地址：公司\n不吃香菜")

        XCTAssertEqual(SessionController.loadSpeechDuringTaskMode(from: defaults), .smartSteer)
        SessionController.saveSpeechDuringTaskMode(.parallelQueue, to: defaults)
        XCTAssertEqual(SessionController.loadSpeechDuringTaskMode(from: defaults), .parallelQueue)

        XCTAssertEqual(SessionController.loadStepLimit(from: defaults), .unlimited)
        SessionController.saveStepLimit(.steps60, to: defaults)
        XCTAssertEqual(SessionController.loadStepLimit(from: defaults), .steps60)

        XCTAssertEqual(SessionController.loadVisionPolicy(from: defaults), .always)
        SessionController.saveVisionPolicy(.onDemand, to: defaults)
        XCTAssertEqual(SessionController.loadVisionPolicy(from: defaults), .onDemand)
        SessionController.saveVisionPolicy(.textOnly, to: defaults)
        XCTAssertEqual(SessionController.loadVisionPolicy(from: defaults), .textOnly)

        XCTAssertEqual(SessionController.loadSpeechLanguage(from: defaults), .chineseEnglish)
        XCTAssertEqual(SpeechLanguage.chineseEnglish.geminiLanguageCodes, ["cmn-Hans-CN", "en-US"])
        XCTAssertEqual(SpeechLanguage.chineseEnglish.openAILanguageCode, "zh")
        XCTAssertEqual(SpeechLanguage.chineseEnglish.appleLocaleIdentifier, "zh-CN")
        XCTAssertFalse(SpeechLanguage.chineseEnglish.geminiCustomVocabulary.isEmpty)
        XCTAssertNotNil(SpeechLanguage.chineseEnglish.openAIPrompt)

        SessionController.saveSpeechLanguage(.cantonese, to: defaults)
        XCTAssertEqual(SessionController.loadSpeechLanguage(from: defaults), .cantonese)
        XCTAssertEqual(SpeechLanguage.cantonese.geminiLanguageCodes, ["yue-Hant-HK", "cmn-Hans-CN"])
        XCTAssertEqual(SpeechLanguage.automatic.geminiLanguageCodes, [])
        XCTAssertNil(SpeechLanguage.automatic.openAILanguageCode)
    }

    @MainActor
    func testMakeLoopConfigReflectsParallelListeningAndLongMemory() {
        let smartDefault = SessionController.makeLoopConfig(
            parallelListening: true,
            earlyStartWhileSpeaking: false,
            skipActionCountdowns: false,
            userContext: "  点外卖优先美团  ",
            speechMode: .smartSteer,
            stepLimit: .unlimited,
            visionPolicy: .always
        )
        XCTAssertEqual(smartDefault.maxActions, 0)
        XCTAssertEqual(smartDefault.maxModelCalls, 0)
        XCTAssertEqual(smartDefault.userContext, "点外卖优先美团")
        XCTAssertEqual(smartDefault.visionPolicy, .always)
        XCTAssertEqual(smartDefault.tapFreshness, 6.0)
        XCTAssertEqual(smartDefault.tapGatherPause, 0.02)
        XCTAssertTrue(smartDefault.settling is AdaptiveSettling)
        XCTAssertFalse(smartDefault.verifiesBeforeDone)
        XCTAssertTrue(smartDefault.steersImmediatelyOnSpeech)
        XCTAssertFalse(smartDefault.interruptsOnSpeech)
        XCTAssertFalse(smartDefault.startsWhileSpeaking)
        XCTAssertEqual(smartDefault.correctionWindow, 5)
        XCTAssertTrue(smartDefault.preservesMemoryOnScroll)
        XCTAssertEqual(smartDefault.sessionMemoryMaxTurns, 24)
        XCTAssertEqual(smartDefault.sessionMemoryMaxChars, 3600)
        XCTAssertEqual(smartDefault.confirmationSeconds, 3)

        let smartNoEarly = SessionController.makeLoopConfig(
            parallelListening: true,
            earlyStartWhileSpeaking: false,
            skipActionCountdowns: false,
            speechMode: .smartSteer
        )
        XCTAssertTrue(smartNoEarly.steersImmediatelyOnSpeech)
        XCTAssertFalse(smartNoEarly.startsWhileSpeaking)

        let parallelQueue = SessionController.makeLoopConfig(
            parallelListening: true,
            earlyStartWhileSpeaking: true,
            skipActionCountdowns: false,
            speechMode: .parallelQueue,
            stepLimit: .steps60
        )
        XCTAssertFalse(parallelQueue.steersImmediatelyOnSpeech)
        XCTAssertFalse(parallelQueue.interruptsOnSpeech)
        XCTAssertTrue(parallelQueue.startsWhileSpeaking)
        XCTAssertEqual(parallelQueue.maxActions, 60)
        XCTAssertEqual(parallelQueue.maxModelCalls, 60)

        let interruptingNoEarly = SessionController.makeLoopConfig(
            parallelListening: false,
            earlyStartWhileSpeaking: false,
            skipActionCountdowns: false
        )
        XCTAssertTrue(interruptingNoEarly.interruptsOnSpeech)
        XCTAssertFalse(interruptingNoEarly.startsWhileSpeaking)

        let interruptingEarlySkip = SessionController.makeLoopConfig(
            parallelListening: false,
            earlyStartWhileSpeaking: true,
            skipActionCountdowns: true
        )
        XCTAssertTrue(interruptingEarlySkip.interruptsOnSpeech)
        XCTAssertTrue(interruptingEarlySkip.startsWhileSpeaking)
        XCTAssertEqual(interruptingEarlySkip.confirmationSeconds, 0)
    }

    func testBackgroundAudioSessionProfilesAndOSStatusErrorHandling() {
        let backgroundProfiles = MicCapture.candidateProfiles(voiceProcessing: true, preferRecordOnly: true)
        XCTAssertEqual(backgroundProfiles.first, MicCapture.recordBluetooth)
        XCTAssertEqual(backgroundProfiles.first?.category, .record)
        XCTAssertEqual(backgroundProfiles.first?.options, [.allowBluetoothHFP])
        XCTAssertFalse(backgroundProfiles.first?.options.contains(.mixWithOthers) ?? true)
        XCTAssertFalse(backgroundProfiles.first?.options.contains(.defaultToSpeaker) ?? true)
        XCTAssertFalse(backgroundProfiles.first?.options.contains(.allowBluetoothA2DP) ?? true)
        XCTAssertEqual(backgroundProfiles.dropFirst().first, MicCapture.recordBare)

        let foregroundProfiles = MicCapture.candidateProfiles(voiceProcessing: false, preferRecordOnly: false)
        XCTAssertEqual(foregroundProfiles.first, MicCapture.playAndRecordMixable)
        XCTAssertEqual(foregroundProfiles.first?.category, .playAndRecord)

        let foregroundVPProfiles = MicCapture.candidateProfiles(voiceProcessing: true, preferRecordOnly: false)
        XCTAssertEqual(foregroundVPProfiles.first, MicCapture.voiceProcessingProfile)

        for code in [561015905, 561145187, 560557684, 561017449, 1768841571] {
            let err = NSError(domain: NSOSStatusErrorDomain, code: code)
            XCTAssertTrue(SessionController.isBackgroundAudioActivationDenied(err), "code \(code) should be treated as background audio denial")
        }
        XCTAssertFalse(SessionController.isBackgroundAudioActivationDenied(NSError(domain: NSOSStatusErrorDomain, code: -50)))
        XCTAssertFalse(SessionController.isBackgroundAudioActivationDenied(NSError(domain: NSURLErrorDomain, code: -1009)))

        let cannotStartPlaying = L10n.describe(NSError(domain: NSOSStatusErrorDomain, code: 561015905))
        XCTAssertTrue(cannotStartPlaying.contains("后台麦克风启动被系统拦截"))
        XCTAssertFalse(cannotStartPlaying.contains("NSOSStatusErrorDomain"))

        let busyPriority = L10n.describe(NSError(domain: NSOSStatusErrorDomain, code: 561017449))
        XCTAssertTrue(busyPriority.contains("麦克风正被通话"))
        XCTAssertFalse(busyPriority.contains("NSOSStatusErrorDomain"))
    }
}
