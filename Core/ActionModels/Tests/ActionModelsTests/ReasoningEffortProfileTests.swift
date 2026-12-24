import XCTest
import StardiveProtocol
@testable import ActionModels

final class ReasoningEffortProfileTests: XCTestCase {
    private let key = "sk-test-0123456789abcdef"

    private let screen = Observation(
        jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
        width: 402,
        height: 874,
        elements: [
            ScreenElement(index: 1, kind: "Button", label: "发送", x: 320, y: 800, width: 60, height: 40),
        ],
        appBundleID: "com.tencent.xin",
        keyboardVisible: false
    )

    private func jsonBody(of request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    // MARK: - Preset Profiles

    func testOpenAIPresetProfilesMatchVerifiedMatrix() {
        XCTAssertEqual(OpenAIActionPreset.gpt6Luna.supportedEfforts, ["none", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(OpenAIActionPreset.gpt6Luna.defaultEffort, "medium")
        XCTAssertEqual(OpenAIActionPreset.gpt6Luna.recommendedFastEffort, "low")
        XCTAssertFalse(OpenAIActionPreset.gpt6Luna.reasoningProfile.mandatory)

        XCTAssertEqual(OpenAIActionPreset.gpt61Terra.supportedEfforts, ["none", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(OpenAIActionPreset.gpt61Terra.defaultEffort, "medium")
        XCTAssertFalse(OpenAIActionPreset.gpt61Terra.reasoningProfile.mandatory)

        XCTAssertEqual(OpenAIActionPreset.gpt62Sol.supportedEfforts, ["low", "medium", "high", "xhigh", "max"])
        XCTAssertTrue(OpenAIActionPreset.gpt62Sol.reasoningProfile.mandatory)

        XCTAssertEqual(OpenAIActionPreset.gpt63Astra.supportedEfforts, ["low", "medium", "high", "xhigh", "max"])
        XCTAssertTrue(OpenAIActionPreset.gpt63Astra.reasoningProfile.mandatory)

        XCTAssertEqual(OpenAIActionPreset.gpt54Mini.supportedEfforts, ["none", "low", "medium", "high", "xhigh"])
        XCTAssertEqual(OpenAIActionPreset.gpt54Mini.defaultEffort, "none")
        XCTAssertEqual(OpenAIActionPreset.gpt54Mini.recommendedFastEffort, "low")
        XCTAssertFalse(OpenAIActionPreset.gpt54Mini.reasoningProfile.mandatory)

        for nonReasoning in [OpenAIActionPreset.gpt41Mini, .gpt4o] {
            XCTAssertEqual(nonReasoning.supportedEfforts, [])
            XCTAssertNil(nonReasoning.defaultEffort)
            XCTAssertNil(nonReasoning.recommendedFastEffort)
            XCTAssertNil(nonReasoning.defaultReasoningEffort)
            XCTAssertFalse(nonReasoning.supportsReasoningEffort)
            XCTAssertFalse(nonReasoning.reasoningProfile.mandatory)
        }

        for preset in OpenAIActionPreset.allCases {
            XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openAI, modelID: preset.rawValue), preset.reasoningProfile)
            XCTAssertEqual(ReasoningEffortProfile.infer(channel: .chatGPT, modelID: preset.rawValue), preset.reasoningProfile)
        }
    }

    func testGeminiPresetProfilesMatchVerifiedMatrix() {
        XCTAssertEqual(GeminiActionPreset.gemini38Flash.supportedEfforts, ["low", "medium", "high"])
        XCTAssertEqual(GeminiActionPreset.gemini38Flash.defaultEffort, "medium")
        XCTAssertFalse(GeminiActionPreset.gemini38Flash.supportsMinimalEffort)
        XCTAssertTrue(GeminiActionPreset.gemini38Flash.reasoningProfile.mandatory)

        XCTAssertEqual(GeminiActionPreset.gemini35FlashLite.supportedEfforts, ["minimal", "low", "medium", "high"])
        XCTAssertEqual(GeminiActionPreset.gemini35FlashLite.defaultEffort, "minimal")
        XCTAssertTrue(GeminiActionPreset.gemini35FlashLite.supportsMinimalEffort)
        XCTAssertEqual(GeminiActionPreset.gemini35FlashLite.recommendedFastEffort, "low")

        XCTAssertEqual(GeminiActionPreset.gemini4Hydrogen.supportedEfforts, ["low", "medium", "high", "xhigh"])
        XCTAssertEqual(GeminiActionPreset.gemini4Hydrogen.defaultEffort, "high")
        XCTAssertFalse(GeminiActionPreset.gemini4Hydrogen.supportsMinimalEffort)

        XCTAssertEqual(GeminiActionPreset.geminiHelium.supportedEfforts, ["minimal", "low", "medium", "high", "xhigh"])
        XCTAssertEqual(GeminiActionPreset.geminiHelium.defaultEffort, "high")
        XCTAssertTrue(GeminiActionPreset.geminiHelium.supportsMinimalEffort)

        XCTAssertEqual(GeminiActionPreset.gemini4Neon.supportedEfforts, ["low", "medium", "high", "xhigh"])
        XCTAssertEqual(GeminiActionPreset.gemini4Neon.defaultEffort, "high")
        XCTAssertFalse(GeminiActionPreset.gemini4Neon.supportsMinimalEffort)

        XCTAssertEqual(GeminiActionPreset.gemini4Carbon.supportedEfforts, ["low", "medium", "high"])
        XCTAssertEqual(GeminiActionPreset.gemini4Carbon.defaultEffort, "medium")
        XCTAssertFalse(GeminiActionPreset.gemini4Carbon.supportsMinimalEffort)
        XCTAssertFalse(GeminiActionPreset.gemini4Carbon.reasoningProfile.supports("xhigh"))

        for preset in GeminiActionPreset.allCases {
            XCTAssertEqual(ReasoningEffortProfile.infer(channel: .gemini, modelID: preset.rawValue), preset.reasoningProfile)
            XCTAssertEqual(preset.defaultReasoningEffort, "low")
        }
    }

    func testOpenRouterActionPresetProfilesMatchLiveCatalogMatrix() {
        XCTAssertEqual(ActionPreset.deepSeek.supportedEfforts, ["none", "low", "high", "max"])
        XCTAssertEqual(ActionPreset.deepSeek.defaultEffort, "high")
        XCTAssertNil(ActionPreset.deepSeek.recommendedFastEffort)
        XCTAssertFalse(ActionPreset.deepSeek.reasoningProfile.mandatory)

        XCTAssertEqual(ActionPreset.qwen4.supportedEfforts, ["none", "low", "high", "xhigh"])
        XCTAssertEqual(ActionPreset.qwen4.defaultEffort, "high")
        XCTAssertEqual(ActionPreset.qwen4.recommendedFastEffort, "low")
        XCTAssertFalse(ActionPreset.qwen4.reasoningProfile.mandatory)

        XCTAssertEqual(ActionPreset.glmFlash.supportedEfforts, ["low", "high", "max"])
        XCTAssertEqual(ActionPreset.glmFlash.defaultEffort, "max")
        XCTAssertTrue(ActionPreset.glmFlash.reasoningProfile.mandatory)

        XCTAssertEqual(ActionPreset.mimoFlash.supportedEfforts, [])
        XCTAssertFalse(ActionPreset.mimoFlash.supportsReasoningEffort)
        XCTAssertNil(ActionPreset.mimoFlash.defaultEffort)
        XCTAssertNil(ActionPreset.mimoFlash.recommendedFastEffort)

        XCTAssertEqual(ActionPreset.gemini38Flash.supportedEfforts, ["low", "medium", "high"])
        XCTAssertEqual(ActionPreset.gemini.supportedEfforts, ["minimal", "low", "medium", "high"])

        XCTAssertEqual(ActionPreset.gpt6Luna.supportedEfforts, ["none", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ActionPreset.terra.supportedEfforts, ["none", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ActionPreset.gpt62Sol.supportedEfforts, ["low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ActionPreset.gpt63Astra.supportedEfforts, ["low", "medium", "high", "xhigh", "max"])

        XCTAssertEqual(ActionPreset.sonnet56.supportedEfforts, ["low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ActionPreset.sonnet56.defaultEffort, "medium")
        XCTAssertEqual(ActionPreset.opus56.supportedEfforts, ["low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ActionPreset.opus56.defaultEffort, "medium")
        XCTAssertEqual(ActionPreset.opus.supportedEfforts, ["low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ActionPreset.opus.defaultEffort, "high")

        for preset in ActionPreset.allCases {
            XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: preset.rawValue), preset.reasoningProfile)
        }
    }

    // MARK: - Custom Model ID Family Inference

    func testCustomOpenAIFamilyInference() {
        // Non-reasoning OpenAI models MUST return empty supportedEfforts.
        for id in [
            "gpt-4o", "gpt-4o-mini", "gpt-4o-2024-11-20", "chatgpt-4o-latest",
            "gpt-4.1", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4.5-preview",
            "gpt-4-turbo", "gpt-3.5-turbo", "gpt-5-chat-latest", "gpt-5.3-chat",
            "gpt-chat-latest", "gpt-audio", "gpt-realtime", "gpt-image-1",
            "o1-mini", "o1-preview",
        ] {
            let profile = ReasoningEffortProfile.infer(channel: .openAI, modelID: id)
            XCTAssertEqual(profile, .unsupported, "Expected unsupported for \(id)")
            XCTAssertEqual(ReasoningEffortProfile.inferIfKnown(channel: .openAI, modelID: id), .unsupported, id)
        }

        // o-series
        for id in ["o1", "o3", "o3-mini", "o3-pro", "o4-mini", "codex-mini-latest"] {
            let profile = ReasoningEffortProfile.infer(channel: .openAI, modelID: id)
            XCTAssertEqual(profile.supportedEfforts, ["low", "medium", "high"], id)
            XCTAssertEqual(profile.defaultEffort, "medium", id)
            XCTAssertEqual(profile.recommendedFastEffort, "low", id)
            XCTAssertTrue(profile.mandatory, id)
        }

        // Original GPT-5 (only OpenAI family accepting `minimal`, rejects `none`)
        for id in ["gpt-5", "gpt-5-mini", "gpt-5-nano"] {
            let profile = ReasoningEffortProfile.infer(channel: .openAI, modelID: id)
            XCTAssertEqual(profile.supportedEfforts, ["minimal", "low", "medium", "high"], id)
            XCTAssertTrue(profile.mandatory, id)
        }

        // GPT-5.1
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openAI, modelID: "gpt-5.1").supportedEfforts,
                       ["none", "low", "medium", "high"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openAI, modelID: "gpt-5.1").defaultEffort, "none")
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openAI, modelID: "gpt-5.1-codex").supportedEfforts,
                       ["low", "medium", "high"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openAI, modelID: "gpt-5.1-codex-max").supportedEfforts,
                       ["low", "medium", "high", "xhigh"])

        // GPT-5.2..5.5 & Pro
        for id in ["gpt-5.2", "gpt-5.3-codex", "gpt-5.4", "gpt-5.4-nano", "gpt-5.5"] {
            let profile = ReasoningEffortProfile.infer(channel: .openAI, modelID: id)
            XCTAssertEqual(profile.supportedEfforts, ["none", "low", "medium", "high", "xhigh"], id)
            XCTAssertEqual(profile.defaultEffort, "none", id)
            XCTAssertFalse(profile.mandatory, id)
        }
        for id in ["gpt-5.2-pro", "gpt-5.4-pro", "gpt-5.5-pro"] {
            let profile = ReasoningEffortProfile.infer(channel: .openAI, modelID: id)
            XCTAssertEqual(profile.supportedEfforts, ["medium", "high", "xhigh"], id)
            XCTAssertEqual(profile.recommendedFastEffort, "medium", id)
            XCTAssertTrue(profile.mandatory, id)
        }
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openAI, modelID: "gpt-5.2-codex").supportedEfforts,
                       ["low", "medium", "high", "xhigh"])

        // GPT-5.6 & GPT-6 variants
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openAI, modelID: "gpt-5.6-mini").supportedEfforts,
                       ["none", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .chatGPT, modelID: "gpt-6-luna-pro").supportedEfforts,
                       ["none", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .chatGPT, modelID: "gpt-6-sol").supportedEfforts,
                       ["none", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .chatGPT, modelID: "gpt-6.1-terra-pro").supportedEfforts,
                       ["low", "medium", "high", "xhigh", "max"])
        XCTAssertTrue(ReasoningEffortProfile.infer(channel: .chatGPT, modelID: "gpt-6.1-terra-pro").mandatory)
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .chatGPT, modelID: "gpt-6.2-astra").supportedEfforts,
                       ["low", "medium", "high", "xhigh", "max"])
    }

    func testCustomGeminiFamilyInference() {
        for id in ["gemini-2.0-flash", "gemini-1.5-pro", "gemma-3-27b-it", "gemini-3.8-flash-image", "gemini-live-2.5"] {
            XCTAssertEqual(ReasoningEffortProfile.infer(channel: .gemini, modelID: id), .unsupported, id)
        }

        let g25Flash = ReasoningEffortProfile.infer(channel: .gemini, modelID: "gemini-2.5-flash")
        XCTAssertEqual(g25Flash.supportedEfforts, ["none", "minimal", "low", "medium", "high"])
        XCTAssertFalse(g25Flash.mandatory)

        let g25Lite = ReasoningEffortProfile.infer(channel: .gemini, modelID: "gemini-2.5-flash-lite")
        XCTAssertEqual(g25Lite.supportedEfforts, ["none", "minimal", "low", "medium", "high"])
        XCTAssertFalse(g25Lite.mandatory)

        let g25Pro = ReasoningEffortProfile.infer(channel: .gemini, modelID: "gemini-2.5-pro")
        XCTAssertEqual(g25Pro.supportedEfforts, ["minimal", "low", "medium", "high"])
        XCTAssertTrue(g25Pro.mandatory)

        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .gemini, modelID: "gemini-3-flash-preview").supportedEfforts,
                       ["minimal", "low", "medium", "high"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .gemini, modelID: "gemini-3.1-flash-lite-preview").defaultEffort,
                       "minimal")
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .gemini, modelID: "gemini-3.7-flash").supportedEfforts,
                       ["low", "medium", "high"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .gemini, modelID: "gemini-3.1-pro").supportedEfforts,
                       ["low", "medium", "high"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .gemini, modelID: "gemini-4-argon").supportedEfforts,
                       ["low", "medium", "high"])
    }

    func testCustomOpenRouterFamilyInference() {
        // Anthropic
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "anthropic/claude-sonnet-4.5"), .unsupported)
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "anthropic/claude-opus-4.1"), .unsupported)
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "anthropic/claude-opus-4.6").supportedEfforts,
                       ["none", "low", "medium", "high", "max"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "anthropic/claude-opus-4.7").supportedEfforts,
                       ["none", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "anthropic/claude-haiku-5.5").supportedEfforts,
                       ["none", "low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "anthropic/claude-fable-5").supportedEfforts,
                       ["low", "medium", "high", "xhigh", "max"])

        // DeepSeek
        let dsCustom = ReasoningEffortProfile.infer(channel: .openRouter, modelID: "deepseek/deepseek-v4-reasoner")
        XCTAssertEqual(dsCustom.supportedEfforts, ["none", "low", "high", "max"])
        XCTAssertEqual(dsCustom.recommendedFastEffort, "low")
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "deepseek/deepseek-v3.2"), .unsupported)

        // Google on OpenRouter (gemini-2.5 is toggle-only on OpenRouter; gemini-4 defaults to medium)
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "google/gemini-2.5-flash"), .unsupported)
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "google/gemini-4-hydrogen").defaultEffort, "medium")

        // Qwen, Z-AI, Mistral, ByteDance, Moonshot, xAI
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "qwen/qwen3.8-max").supportedEfforts,
                       ["minimal", "low", "medium", "high", "xhigh"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "qwen/qwen3.8-27b").supportedEfforts,
                       ["none", "low", "medium", "xhigh"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "qwen/qwen3.5-35b-a3b"), .unsupported)
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "z-ai/glm-5.4").supportedEfforts,
                       ["low", "high", "max"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "z-ai/glm-4.6v"), .unsupported)
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "mistralai/mistral-large-4-0").supportedEfforts,
                       ["none", "high"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "mistralai/mistral-large-4-0").recommendedFastEffort,
                       "none")
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "mistralai/mistral-5-flash").supportedEfforts,
                       ["low", "high", "max"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "bytedance-seed/seed-2.0-lite").supportedEfforts,
                       ["none", "minimal", "low", "medium", "high"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "bytedance/ui-tars-1.5-7b"), .unsupported)
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "moonshotai/kimi-k3").supportedEfforts,
                       ["none", "low", "high", "max"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "moonshotai/kimi-k2.5"), .unsupported)
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "x-ai/grok-4.20"), .unsupported)
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "x-ai/grok-4.20-multi-agent").supportedEfforts,
                       ["low", "medium", "high", "xhigh"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "x-ai/grok-4.3").supportedEfforts,
                       ["none", "low", "medium", "high"])
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "x-ai/grok-4.5").supportedEfforts,
                       ["low", "medium", "high"])

        // Completely unrecognized custom ID
        XCTAssertNil(ReasoningEffortProfile.inferIfKnown(channel: .openRouter, modelID: "acme/unknown-vlm"))
        XCTAssertEqual(ReasoningEffortProfile.infer(channel: .openRouter, modelID: "acme/unknown-vlm"), .unsupported)
    }

    // MARK: - Clamping, Resolution & Channel Adaptation

    func testEffortClampingAndTieBreaking() {
        let terra = OpenAIActionPreset.gpt61Terra.reasoningProfile // none, low, medium, high, xhigh, max
        XCTAssertEqual(terra.clamp("minimal"), "low", "minimal must never clamp down to none")
        XCTAssertEqual(terra.clamp("HIGH"), "high")
        XCTAssertNil(terra.clamp("auto"))
        XCTAssertNil(terra.clamp("  "))
        XCTAssertNil(terra.clamp("unknown-token"))

        let sol = OpenAIActionPreset.gpt62Sol.reasoningProfile // low, medium, high, xhigh, max
        XCTAssertEqual(sol.clamp("none"), "low")
        XCTAssertEqual(sol.clamp("minimal"), "low")

        let gpt54Mini = OpenAIActionPreset.gpt54Mini.reasoningProfile // none, low, medium, high, xhigh
        XCTAssertEqual(gpt54Mini.clamp("max"), "xhigh")
        XCTAssertEqual(gpt54Mini.clamp("minimal"), "low")

        let gpt54Pro = ReasoningEffortProfile.infer(channel: .openAI, modelID: "gpt-5.4-pro") // medium, high, xhigh
        XCTAssertEqual(gpt54Pro.clamp("none"), "medium")
        XCTAssertEqual(gpt54Pro.clamp("low"), "medium")
        XCTAssertEqual(gpt54Pro.clamp("max"), "xhigh")

        let gpt5 = ReasoningEffortProfile.infer(channel: .openAI, modelID: "gpt-5") // minimal, low, medium, high
        XCTAssertEqual(gpt5.clamp("none"), "minimal")
        XCTAssertEqual(gpt5.clamp("xhigh"), "high")

        let deepSeek = ActionPreset.deepSeek.reasoningProfile // none, low, high, max
        XCTAssertEqual(deepSeek.clamp("medium"), "low", "tie between low and high prefers faster low")
        XCTAssertEqual(deepSeek.clamp("xhigh"), "high", "tie between high and max prefers lower high")
        XCTAssertEqual(deepSeek.clamp("minimal"), "low", "minimal never tie-breaks down to none")

        let mistral4 = ReasoningEffortProfile.infer(channel: .openRouter, modelID: "mistralai/mistral-large-4-0") // none, high
        XCTAssertEqual(mistral4.clamp("low"), "high", "reasoning-on request never tie-breaks down to none")
        XCTAssertEqual(mistral4.clamp("none"), "none")

        // Non-reasoning model always clamps to nil
        XCTAssertNil(OpenAIActionPreset.gpt4o.reasoningProfile.clamp("low"))
    }

    func testResolveHandlesAutoFastDefaultAndClampedFlag() {
        let terra = OpenAIActionPreset.gpt61Terra.reasoningProfile
        let fast = terra.resolve(requested: nil, preferFast: true)
        XCTAssertEqual(fast.effectiveEffort, "low")
        XCTAssertFalse(fast.wasClamped)

        let native = terra.resolve(requested: nil, preferFast: false)
        XCTAssertNil(native.effectiveEffort)
        XCTAssertFalse(native.wasClamped)

        let auto = terra.resolve(requested: "auto", preferFast: true)
        XCTAssertNil(auto.effectiveEffort)
        XCTAssertFalse(auto.wasClamped)

        let exact = terra.resolve(requested: "xhigh", preferFast: true)
        XCTAssertEqual(exact.effectiveEffort, "xhigh")
        XCTAssertFalse(exact.wasClamped)

        let clamped = terra.resolve(requested: "minimal", preferFast: true)
        XCTAssertEqual(clamped.effectiveEffort, "low")
        XCTAssertTrue(clamped.wasClamped)

        let garbage = terra.resolve(requested: "turbo", preferFast: true)
        XCTAssertNil(garbage.effectiveEffort)
        XCTAssertTrue(garbage.wasClamped)

        // DeepSeek keeps native fast reasoning when requested is nil
        let deepSeek = ActionPreset.deepSeek.reasoningProfile
        let dsFast = deepSeek.resolve(requested: nil, preferFast: true)
        XCTAssertNil(dsFast.effectiveEffort)
        XCTAssertFalse(dsFast.wasClamped)

        // Non-reasoning model reports wasClamped only when an explicit effort was dropped
        let gpt4o = OpenAIActionPreset.gpt4o.reasoningProfile
        XCTAssertEqual(gpt4o.resolve(requested: nil, preferFast: true).wasClamped, false)
        XCTAssertEqual(gpt4o.resolve(requested: "auto", preferFast: true).wasClamped, false)
        let dropped = gpt4o.resolve(requested: "low", preferFast: true)
        XCTAssertNil(dropped.effectiveEffort)
        XCTAssertTrue(dropped.wasClamped)
    }

    func testFromMetadataAndCrossChannelAdaptation() {
        let meta = ReasoningEffortProfile.fromMetadata(
            supportedEfforts: ["high", "none", "low", "low"],
            defaultEffort: "high",
            mandatory: true
        )
        XCTAssertEqual(meta.supportedEfforts, ["low", "high"])
        XCTAssertEqual(meta.defaultEffort, "high")
        XCTAssertEqual(meta.recommendedFastEffort, "low")
        XCTAssertTrue(meta.mandatory)

        let disabledByDefault = ReasoningEffortProfile.fromMetadata(
            supportedEfforts: ["none", "low", "medium", "high"],
            defaultEffort: "medium",
            mandatory: false,
            defaultEnabled: false
        )
        XCTAssertEqual(disabledByDefault.defaultEffort, "none")

        // Cross-referencing OpenRouter google/gemini-4-hydrogen (which may include "none" & default "medium")
        // into direct `.gemini` MUST strip "none", strip "minimal", and preserve Google direct default "high".
        let orGemini4 = ReasoningEffortProfile.fromMetadata(
            supportedEfforts: ["none", "minimal", "low", "medium", "high", "xhigh"],
            defaultEffort: "medium",
            mandatory: false
        )
        let adaptedGemini4 = orGemini4.adapted(for: .gemini, modelID: "gemini-4-hydrogen")
        XCTAssertEqual(adaptedGemini4.supportedEfforts, ["low", "medium", "high", "xhigh"])
        XCTAssertEqual(adaptedGemini4.defaultEffort, "high")
        XCTAssertTrue(adaptedGemini4.mandatory)

        // OpenRouter toggle-only google/gemini-2.5-flash adapts back to direct Gemini 2.5 capabilities
        let adapted25 = ReasoningEffortProfile.unsupported.adapted(for: .gemini, modelID: "gemini-2.5-flash")
        XCTAssertEqual(adapted25.supportedEfforts, ["none", "minimal", "low", "medium", "high"])
        XCTAssertFalse(adapted25.mandatory)
    }

    // MARK: - Request Payload Encoding Safety

    func testNonReasoningModelsNeverEmitReasoningParametersAcrossAllChannels() throws {
        let req = ModelRequest(instruction: "点发送", observation: screen)

        for openAIModelID in ["gpt-4o", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-5-chat-latest"] {
            let responses = OpenAIResponsesActionModel(apiKey: key, model: openAIModelID, reasoningEffort: "low")
            let responsesJSON = try jsonBody(of: responses.makeURLRequest(for: req, bearerToken: key))
            XCTAssertNil(responsesJSON["reasoning"], "Responses API must omit reasoning for \(openAIModelID)")

            let chat = ChatCompletionsActionModel.openAIModel(id: openAIModelID, apiKey: key, effort: "low")
            let chatJSON = try jsonBody(of: chat.makeURLRequest(for: req))
            XCTAssertNil(chatJSON["reasoning_effort"], "Chat Completions must omit reasoning_effort for \(openAIModelID)")
        }

        for openRouterID in ["openai/gpt-4o", "openai/gpt-4.1-mini", "xiaomi/mimo-v2.6-flash", "qwen/qwen3-vl-235b"] {
            let orModel = ChatCompletionsActionModel.openRouterModel(id: openRouterID, apiKey: key, effort: "low")
            let orJSON = try jsonBody(of: orModel.makeURLRequest(for: req))
            XCTAssertNil(orJSON["reasoning"], "OpenRouter must omit reasoning for \(openRouterID)")
        }

        for geminiID in ["gemini-2.0-flash", "gemma-3-27b-it", "gemini-3.8-flash-image"] {
            let gModel = ChatCompletionsActionModel.geminiModel(id: geminiID, apiKey: key, effort: "low")
            let gJSON = try jsonBody(of: gModel.makeURLRequest(for: req))
            XCTAssertNil(gJSON["reasoning_effort"], "Gemini direct must omit reasoning_effort for \(geminiID)")
        }
    }

    func testRequestBuildersClampUnsupportedEffortsAndRespectExplicitProfile() throws {
        let req = ModelRequest(instruction: "点发送", observation: screen)

        // OpenAI Responses API: gpt-6.2-sol rejects "none" -> clamped to "low"
        let sol = OpenAIResponsesActionModel(apiKey: key, model: "gpt-6.2-sol", reasoningEffort: "none")
        let solJSON = try jsonBody(of: sol.makeURLRequest(for: req, bearerToken: key))
        XCTAssertEqual((solJSON["reasoning"] as? [String: Any])?["effort"] as? String, "low")

        // OpenAI Chat Completions: gpt-5.4-pro rejects "low" -> clamped to "medium"
        let pro = ChatCompletionsActionModel.openAIModel(id: "gpt-5.4-pro", apiKey: key, effort: "low")
        let proJSON = try jsonBody(of: pro.makeURLRequest(for: req))
        XCTAssertEqual(proJSON["reasoning_effort"] as? String, "medium")

        // OpenRouter: glm-5.3-flash rejects "none" -> clamped to "low"
        let glm = ChatCompletionsActionModel.openRouterModel(id: ActionPreset.glmFlash.rawValue, apiKey: key, effort: "none")
        let glmJSON = try jsonBody(of: glm.makeURLRequest(for: req))
        XCTAssertEqual(glmJSON["reasoning"] as? [String: String], ["effort": "low"])

        // Unrecognized future model ID preserves explicit effort when no profile overrides it
        let futureOR = ChatCompletionsActionModel.openRouterModel(id: "newco/future-v1", apiKey: key, effort: "high")
        let futureORJSON = try jsonBody(of: futureOR.makeURLRequest(for: req))
        XCTAssertEqual(futureORJSON["reasoning"] as? [String: String], ["effort": "high"])

        // Explicit live profile overrides static table (e.g. live ChatGPT /v1/models)
        let liveProfile = ReasoningEffortProfile(supportedEfforts: ["medium", "high"], defaultEffort: "medium", mandatory: true)
        let customResponses = OpenAIResponsesActionModel(
            apiKey: key,
            model: "newco-live-model",
            reasoningEffort: "low",
            reasoningProfile: liveProfile
        )
        let customJSON = try jsonBody(of: customResponses.makeURLRequest(for: req, bearerToken: key))
        XCTAssertEqual((customJSON["reasoning"] as? [String: Any])?["effort"] as? String, "medium")
    }
}
