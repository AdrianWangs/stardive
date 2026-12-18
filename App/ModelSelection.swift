import ActionModels
import Foundation
import SonioxSpeech

extension ActionPreset {
    var title: String {
        switch self {
        case .deepSeek: "DeepSeek V4.1 Flash"
        case .terra: "GPT-6.1 Terra"
        case .gemini: "Gemini 3.5 Flash"
        case .opus: "Claude Opus 5.5"
        }
    }
}

extension OpenRouterRouting {
    var title: String {
        switch self {
        case .recommended: "Recommended"
        case .ultrafast: "Ultra Fast"
        case .latency: "Fastest response"
        case .throughput: "Fastest generation"
        case .price: "Cheapest"
        }
    }
}

enum ActionChoice: Equatable, RawRepresentable {
    case automatic
    case model(String)

    var primaryID: String {
        self == .automatic ? ActionPreset.deepSeek.rawValue : rawValue
    }

    init?(rawValue: String) {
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
        }
    }
}

enum VoiceChoice: Hashable, RawRepresentable {
    case automatic, soniox, apple
    case openRouter(OpenRouterSpeechRecognizer.Model)

    init?(rawValue: String) {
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
        }
    }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .soniox: "Soniox Realtime"
        case .apple: "Apple Speech"
        case .openRouter(.scribeLive): "Scribe v3 Live"
        case .openRouter(.scribeRealtime): "Scribe v2 Realtime"
        case .openRouter(.whisperTurbo): "Whisper v3 Turbo"
        case .openRouter(.transcribeMini): "GPT-4o Mini Transcribe"
        case .openRouter(.nova): "Nova-3"
        case .openRouter(.scribe): "Scribe v2"
        }
    }
}
