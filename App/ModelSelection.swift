import ActionModels
import Foundation
import SonioxSpeech

extension ActionPreset {
    var title: String {
        switch self {
        case .deepSeek: "DeepSeek V4.1 Flash"
        case .qwen4: "Qwen4 35B A3B（超低价）"
        case .glmFlash: "GLM 5.3 Flash（低价高速）"
        case .gpt6Luna: "GPT-6 Luna（轻量极速）"
        case .mimoFlash: "MiMo V2.6 Flash"
        case .gemini38Flash: "Gemini 3.8 Flash"
        case .terra: "GPT-6.1 Terra"
        case .gpt62Sol: "GPT-6.2 Sol"
        case .sonnet56: "Claude Sonnet 5.6"
        case .gemini: "Gemini 3.5 Flash"
        case .opus56: "Claude Opus 5.6"
        case .gpt63Astra: "GPT-6.3 Astra（旗舰）"
        case .opus: "Claude Opus 5.5"
        }
    }
}

extension OpenAIActionPreset {
    var title: String {
        switch self {
        case .gpt6Luna: "GPT-6 Luna（轻量极速）"
        case .gpt61Terra: "GPT-6.1 Terra（操作均衡）"
        case .gpt62Sol: "GPT-6.2 Sol（高智能）"
        case .gpt63Astra: "GPT-6.3 Astra（顶级旗舰）"
        case .gpt54Mini: "GPT-5.4 Mini"
        case .gpt41Mini: "GPT-4.1 Mini"
        case .gpt4o: "GPT-4o"
        }
    }
}

extension GeminiActionPreset {
    var title: String {
        switch self {
        case .gemini38Flash: "Gemini 3.8 Flash（免费档/Ultra）"
        case .gemini35FlashLite: "Gemini 3.5 Flash-Lite（极速轻量）"
        case .gemini4Hydrogen: "Gemini 4 Hydrogen（免费档/Ultra）"
        case .geminiHelium: "Gemini Helium（高并发高速）"
        case .gemini4Neon: "Gemini 4 Neon（高智能旗舰）"
        case .gemini4Carbon: "Gemini 4 Carbon（深度推理旗舰）"
        }
    }
}

extension OpenRouterRouting {
    var title: String {
        switch self {
        case .recommended: "推荐"
        case .ultrafast: "极速"
        case .latency: "最低延迟"
        case .throughput: "最高吞吐"
        case .price: "最便宜"
        }
    }
}

enum ActionChoice: Equatable, RawRepresentable {
    case automatic
    case model(String)
    /// Direct OpenAI API (`https://api.openai.com/v1/responses`), using user's OpenAI API key.
    case openAI(String)
    /// Official "Sign in with ChatGPT" Plus/Pro plan sharing (`https://api.openai.com/v1/responses`).
    case chatGPT(String)
    /// Direct Google Gemini API (AI Studio Free Tier or Google AI Ultra monthly credits).
    case gemini(String)

    private static let openAIPrefix = "openai-direct:"
    private static let chatGPTPrefix = "chatgpt-plan:"
    private static let geminiPrefix = "gemini-direct:"

    var primaryID: String {
        switch self {
        case .automatic: ActionPreset.deepSeek.rawValue
        case .model(let id): id
        case .openAI(let id), .chatGPT(let id), .gemini(let id): id
        }
    }

    var isDirectProvider: Bool {
        switch self {
        case .openAI, .chatGPT, .gemini: true
        case .automatic, .model: false
        }
    }

    init?(rawValue: String) {
        if rawValue.hasPrefix(Self.openAIPrefix) {
            let id = String(rawValue.dropFirst(Self.openAIPrefix.count))
            guard !id.isEmpty else { return nil }
            self = .openAI(id)
            return
        }
        if rawValue.hasPrefix(Self.chatGPTPrefix) {
            let id = String(rawValue.dropFirst(Self.chatGPTPrefix.count))
            guard !id.isEmpty else { return nil }
            self = .chatGPT(id)
            return
        }
        if rawValue.hasPrefix(Self.geminiPrefix) {
            let id = String(rawValue.dropFirst(Self.geminiPrefix.count))
            guard !id.isEmpty else { return nil }
            self = .gemini(id)
            return
        }
        switch rawValue {
        case "automatic": self = .automatic
        case "deepSeek": self = .model(ActionPreset.deepSeek.rawValue)
        case "terra": self = .model(ActionPreset.terra.rawValue)
        case "gemini": self = .model(ActionPreset.gemini.rawValue)
        case "opus": self = .model(ActionPreset.opus.rawValue)
        default:
            guard rawValue.contains("/") else { return nil }
            self = .model(rawValue)
        }
    }

    var rawValue: String {
        switch self {
        case .automatic: "automatic"
        case .model(let id): id
        case .openAI(let id): Self.openAIPrefix + id
        case .chatGPT(let id): Self.chatGPTPrefix + id
        case .gemini(let id): Self.geminiPrefix + id
        }
    }
}

enum VoiceChoice: Hashable, RawRepresentable {
    case automatic, soniox, apple
    case openRouter(OpenRouterSpeechRecognizer.Model)
    case openAI(OpenAISpeechRecognizer.Model)
    case gemini(GeminiSpeechRecognizer.Model)

    private static let openAIPrefix = "openai-speech:"
    private static let geminiPrefix = "gemini-speech:"

    init?(rawValue: String) {
        if rawValue.hasPrefix(Self.openAIPrefix) {
            let sub = String(rawValue.dropFirst(Self.openAIPrefix.count))
            guard let model = OpenAISpeechRecognizer.Model(rawValue: sub) else { return nil }
            self = .openAI(model)
            return
        }
        if rawValue.hasPrefix(Self.geminiPrefix) {
            let sub = String(rawValue.dropFirst(Self.geminiPrefix.count))
            guard let model = GeminiSpeechRecognizer.Model(rawValue: sub) else { return nil }
            self = .gemini(model)
            return
        }
        switch rawValue {
        case "automatic": self = .automatic
        case "soniox": self = .soniox
        case "apple": self = .apple
        default:
            guard let model = OpenRouterSpeechRecognizer.Model(rawValue: rawValue) else { return nil }
            self = .openRouter(model)
        }
    }

    var rawValue: String {
        switch self {
        case .automatic: "automatic"
        case .soniox: "soniox"
        case .apple: "apple"
        case .openRouter(let model): model.rawValue
        case .openAI(let model): Self.openAIPrefix + model.rawValue
        case .gemini(let model): Self.geminiPrefix + model.rawValue
        }
    }

    var title: String {
        switch self {
        case .automatic: "自动"
        case .soniox: "Soniox 实时"
        case .apple: "Apple 语音"
        case .openRouter(.scribeLive): "Scribe v3 实时"
        case .openRouter(.scribeRealtime): "Scribe v2 实时"
        case .openRouter(.whisperTurbo): "Whisper v3 Turbo（极省）"
        case .openRouter(.gptTranscribe): "GPT Transcribe（高准）"
        case .openRouter(.transcribeMini): "GPT-4o Mini Transcribe"
        case .openRouter(.gpt4oTranscribe): "GPT-4o Transcribe"
        case .openRouter(.qwenAsrFlash): "Qwen Audio 3.1 ASR（中文优）"
        case .openRouter(.stepAudioAsr): "StepAudio 3 ASR Max"
        case .openRouter(.scribeV3): "Scribe v3"
        case .openRouter(.scribe): "Scribe v2"
        case .openRouter(.voxtralMini31): "Voxtral Mini 3.1（含粤语）"
        case .openRouter(.nova): "Nova-3"
        case .openRouter(.geminiTranscribe): "Gemini 3.5 Transcribe"
        case .openRouter(.maiTranscribe): "MAI-Transcribe 2.5"
        case .openAI(.gptLiveTranscribe): "GPT Live Transcribe（官方实时）"
        case .openAI(.gpt4oMiniLive): "GPT-4o Mini 实时（官方 VAD）"
        case .openAI(.gpt4oLive): "GPT-4o 实时（官方 VAD）"
        case .openAI(.gptTranscribe): "GPT Transcribe（官方）"
        case .openAI(.gpt4oMini): "GPT-4o Mini Transcribe（官方）"
        case .openAI(.gpt4o): "GPT-4o Transcribe（官方）"
        case .openAI(.whisper1): "Whisper 1（官方）"
        case .gemini(.transcribeLive): "Gemini Transcribe Live（官方实时 · 推荐）"
        case .gemini(.live1): "Gemini Live 1（对话模型转写）"
        case .gemini(.transcribe1): "Gemini Transcribe 1（官方）"
        case .gemini(.flashLiteAudio): "Gemini 3.5 Flash-Lite 语音（免费档）"
        }
    }
}

/// User-selected primary speech recognition language, mapped cleanly to each provider's native
/// language codes plus optional Chinese iPhone command vocabulary biasing.
enum SpeechLanguage: String, CaseIterable, Identifiable, Sendable {
    case chineseEnglish = "zh-en"
    case chineseSimplified = "zh-Hans"
    case cantonese = "yue"
    case english = "en"
    case automatic = "auto"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chineseEnglish: "中文优先（支持中英混说，推荐）"
        case .chineseSimplified: "仅简体中文（普通话）"
        case .cantonese: "粤语（广东话）"
        case .english: "English（英语）"
        case .automatic: "自动检测多语言"
        }
    }

    var shortTitle: String {
        switch self {
        case .chineseEnglish: "中英混说"
        case .chineseSimplified: "简体中文"
        case .cantonese: "粤语"
        case .english: "English"
        case .automatic: "自动语言"
        }
    }

    var geminiLanguageCodes: [String] {
        switch self {
        case .chineseEnglish: ["cmn-Hans-CN", "en-US"]
        case .chineseSimplified: ["cmn-Hans-CN"]
        case .cantonese: ["yue-Hant-HK", "cmn-Hans-CN"]
        case .english: ["en-US"]
        case .automatic: []
        }
    }

    /// Strictly valid ISO-639-1 code for OpenAI Realtime / Transcriptions API.
    var openAILanguageCode: String? {
        switch self {
        case .chineseEnglish, .chineseSimplified, .cantonese: "zh"
        case .english: "en"
        case .automatic: nil
        }
    }

    var openRouterLanguageCode: String? {
        switch self {
        case .chineseEnglish, .chineseSimplified: "zh"
        case .cantonese: "yue"
        case .english: "en"
        case .automatic: nil
        }
    }

    var appleLocaleIdentifier: String? {
        switch self {
        case .chineseEnglish, .chineseSimplified: "zh-CN"
        case .cantonese: "yue-CN"
        case .english: "en-US"
        case .automatic: nil
        }
    }

    func sonioxLanguageHints(devicePreferred: [String]) -> [String] {
        switch self {
        case .chineseEnglish: ["zh", "en"]
        case .chineseSimplified: ["zh"]
        case .cantonese: ["yue", "zh", "en"]
        case .english: ["en"]
        case .automatic: devicePreferred
        }
    }

    var geminiCustomVocabulary: [String] {
        switch self {
        case .chineseEnglish, .chineseSimplified, .cantonese:
            Self.defaultChineseHotwords
        case .english, .automatic:
            []
        }
    }

    var openAIPrompt: String? {
        switch self {
        case .chineseEnglish, .chineseSimplified:
            "简体中文手机语音操控指令，常见词汇：微信、美团、美团外卖、饿了么、支付宝、淘宝、小红书、抖音、高德地图、滴滴出行、京东、拼多多、瑞幸咖啡、Safari、设置、去结算、加入购物车、立即购买、搜索、返回桌面。"
        case .cantonese:
            "粤语与中文手机语音操控指令，常见词汇：微信、美团外卖、支付宝、淘宝、小红书、抖音、高德地图、去结算、搜索。"
        case .english, .automatic:
            nil
        }
    }

    private static let defaultChineseHotwords: [String] = [
        "微信", "美团", "美团外卖", "饿了么", "支付宝", "淘宝", "小红书", "抖音",
        "高德地图", "滴滴出行", "京东", "拼多多", "大众点评", "瑞幸咖啡", "携程",
        "哔哩哔哩", "Safari", "设置", "备忘录", "相册", "日历", "天气",
        "去结算", "加入购物车", "立即购买", "搜索", "返回桌面", "向下滑", "向上滑",
        "发送", "取消", "停止",
    ]
}
