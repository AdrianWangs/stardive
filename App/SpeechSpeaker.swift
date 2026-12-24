import AVFoundation
import Foundation
import UIKit

/// Controls when Siri Auto reads AI `say` replies, `need_help` prompts, and manual approval
/// requests aloud via on-device `AVSpeechSynthesizer` (zero extra API cost).
enum TTSMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case headphonesOnly
    case always

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "关闭"
        case .headphonesOnly: "仅连接耳机时播报（推荐）"
        case .always: "始终播报"
        }
    }

    var footer: String {
        switch self {
        case .off:
            "语音播报已关闭，仅通过灵动岛或通知横幅查看 AI 回复。"
        case .headphonesOnly:
            "连接 AirPods 或蓝牙/有线耳机时自动播报 AI 回复、人工协助与高风险审批提示；播报期间自动静音麦克风并在结束后延迟约 250ms 恢复收音，防止回声误触发。"
        case .always:
            "通过耳机或扬声器自动播报 AI 回复与提醒；播报期间自动静默收音防回声（若你已在灵动岛手动静音，播报结束后仍保持手动静音状态）。"
        }
    }
}

/// Speech rate presets around iOS's `AVSpeechUtteranceDefaultSpeechRate` (`0.5`).
enum TTSRatePreset: String, CaseIterable, Identifiable, Sendable {
    case slow
    case normal
    case slightlyFast
    case fast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slow: "偏慢"
        case .normal: "标准"
        case .slightlyFast: "稍快（推荐）"
        case .fast: "快速"
        }
    }

    var rate: Float {
        switch self {
        case .slow: 0.44
        case .normal: AVSpeechUtteranceDefaultSpeechRate
        case .slightlyFast: 0.54
        case .fast: 0.58
        }
    }
}

/// On-device TTS player with automatic Chinese/English voice selection and a strict half-duplex
/// anti-echo guard that gates microphone capture while speaking and for ~250ms afterwards.
@MainActor
final class SpeechSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    var onWillStartSpeaking: (() -> Void)?
    var onDidFinishSpeaking: (() -> Void)?
    var resumeDelay: TimeInterval = 0.25

    private let synthesizer = AVSpeechSynthesizer()
    private var activeUtterance: AVSpeechUtterance?
    private var speakGeneration = 0
    private var resumeTask: Task<Void, Never>?
    private(set) var isSpeaking = false

    override init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = true
    }

    /// Speaks `text` when `mode` permits playback on the current audio output route.
    func speak(_ text: String, mode: TTSMode, rate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        guard Self.shouldSpeak(mode: mode, headphonesConnected: Self.currentOutputHeadphonesConnected()) else {
            return
        }

        let session = AVAudioSession.sharedInstance()
        if session.category == .record {
            do {
                let options: AVAudioSession.CategoryOptions = UIApplication.shared.applicationState == .active
                    ? [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP]
                    : [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP]
                try session.setCategory(.playAndRecord, mode: .default, options: options)
            } catch {
                try? session.setCategory(.record, mode: .default, options: [.allowBluetoothHFP])
                return
            }
        }

        resumeTask?.cancel()
        resumeTask = nil
        speakGeneration += 1

        let language = Self.detectLanguage(for: cleaned)
        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = Self.preferredVoice(for: language)
        utterance.rate = min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        activeUtterance = utterance

        if !isSpeaking {
            isSpeaking = true
            onWillStartSpeaking?()
        }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        synthesizer.speak(utterance)
    }

    /// Immediately stops playback and releases the half-duplex TTS mute gate.
    func stop() {
        resumeTask?.cancel()
        resumeTask = nil
        speakGeneration += 1
        activeUtterance = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        if isSpeaking {
            isSpeaking = false
            onDidFinishSpeaking?()
        }
    }

    // MARK: - Pure Helpers (Unit Testable)

    /// Detects whether `text` should be spoken with a Mandarin Chinese (`zh-CN`) or English (`en-US`) voice.
    static func detectLanguage(for text: String) -> String {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0xF900...0xFAFF).contains(v) {
                return "zh-CN"
            }
        }
        return "en-US"
    }

    /// Returns true when any active output port is an AirPods, Bluetooth headset, wired headphone, or USB audio device.
    static func isHeadphonesConnected(portTypes: [AVAudioSession.Port]) -> Bool {
        let headphonePorts: Set<AVAudioSession.Port> = [
            .bluetoothA2DP,
            .bluetoothHFP,
            .bluetoothLE,
            .headphones,
            .usbAudio,
        ]
        return portTypes.contains { headphonePorts.contains($0) }
    }

    static func currentOutputHeadphonesConnected() -> Bool {
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        return isHeadphonesConnected(portTypes: ports)
    }

    static func shouldSpeak(mode: TTSMode, headphonesConnected: Bool) -> Bool {
        switch mode {
        case .off: false
        case .headphonesOnly: headphonesConnected
        case .always: true
        }
    }

    /// Combines manual mute, auto-mute while acting, and TTS anti-echo mute so releasing TTS mute
    /// never overrides a user's explicit manual mute.
    static func effectiveMicMuted(manual: Bool, auto: Bool, tts: Bool) -> Bool {
        manual || auto || tts
    }

    /// Selects the highest-quality installed local voice matching `language` (premium > enhanced > default).
    static func preferredVoice(for language: String) -> AVSpeechSynthesisVoice? {
        let normalizedTarget = language.lowercased()
        let langPrefix = normalizedTarget.split(separator: "-").first.map(String.init) ?? normalizedTarget
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter { voice in
            let code = voice.language.lowercased()
            return code == normalizedTarget || code.hasPrefix("\(langPrefix)-") || code == langPrefix
        }
        if let best = candidates.max(by: { lhs, rhs in
            voiceRank(lhs, preferredLanguage: normalizedTarget) < voiceRank(rhs, preferredLanguage: normalizedTarget)
        }) {
            return best
        }
        return AVSpeechSynthesisVoice(language: language)
    }

    private static func voiceRank(_ voice: AVSpeechSynthesisVoice, preferredLanguage: String) -> Int {
        let qualityScore: Int
        switch voice.quality {
        case .premium: qualityScore = 300
        case .enhanced: qualityScore = 200
        default: qualityScore = 100
        }
        let exactBonus = voice.language.lowercased() == preferredLanguage ? 20 : 0
        return qualityScore + exactBonus
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finishedID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.handleUtteranceEnded(id: finishedID)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let cancelledID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.handleUtteranceEnded(id: cancelledID)
        }
    }

    private func handleUtteranceEnded(id: ObjectIdentifier) {
        guard let active = activeUtterance, ObjectIdentifier(active) == id else { return }
        let expectedGeneration = speakGeneration
        let delay = max(0, resumeDelay)
        resumeTask?.cancel()
        resumeTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled, let self, self.speakGeneration == expectedGeneration else { return }
            self.activeUtterance = nil
            if self.isSpeaking {
                self.isSpeaking = false
                self.onDidFinishSpeaking?()
            }
        }
    }
}
