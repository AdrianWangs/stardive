import AVFoundation
import XCTest
@testable import Stardive

@MainActor
final class SpeechSpeakerTests: XCTestCase {
    func testDetectsChineseAndEnglishLanguages() {
        XCTAssertEqual(SpeechSpeaker.detectLanguage(for: "已为你找到 3 家评分最高的麻辣烫店"), "zh-CN")
        XCTAssertEqual(SpeechSpeaker.detectLanguage(for: "AirPods 已连接，可以继续"), "zh-CN")
        XCTAssertEqual(SpeechSpeaker.detectLanguage(for: "Your coffee order is ready for checkout."), "en-US")
        XCTAssertEqual(SpeechSpeaker.detectLanguage(for: "25"), "en-US")
    }

    func testHeadphonesRouteDetectionAndShouldSpeakPolicy() {
        XCTAssertTrue(SpeechSpeaker.isHeadphonesConnected(portTypes: [.bluetoothA2DP]))
        XCTAssertTrue(SpeechSpeaker.isHeadphonesConnected(portTypes: [.bluetoothHFP]))
        XCTAssertTrue(SpeechSpeaker.isHeadphonesConnected(portTypes: [.bluetoothLE]))
        XCTAssertTrue(SpeechSpeaker.isHeadphonesConnected(portTypes: [.headphones]))
        XCTAssertTrue(SpeechSpeaker.isHeadphonesConnected(portTypes: [.usbAudio]))
        XCTAssertFalse(SpeechSpeaker.isHeadphonesConnected(portTypes: [.builtInSpeaker]))
        XCTAssertFalse(SpeechSpeaker.isHeadphonesConnected(portTypes: [.builtInReceiver]))
        XCTAssertFalse(SpeechSpeaker.isHeadphonesConnected(portTypes: []))

        XCTAssertFalse(SpeechSpeaker.shouldSpeak(mode: .off, headphonesConnected: true))
        XCTAssertFalse(SpeechSpeaker.shouldSpeak(mode: .off, headphonesConnected: false))
        XCTAssertTrue(SpeechSpeaker.shouldSpeak(mode: .headphonesOnly, headphonesConnected: true))
        XCTAssertFalse(SpeechSpeaker.shouldSpeak(mode: .headphonesOnly, headphonesConnected: false))
        XCTAssertTrue(SpeechSpeaker.shouldSpeak(mode: .always, headphonesConnected: true))
        XCTAssertTrue(SpeechSpeaker.shouldSpeak(mode: .always, headphonesConnected: false))
    }

    func testHalfDuplexAntiEchoGuardPreservesManualMuteAfterTTSFinishes() {
        // TTS starts while unmuted -> muted.
        XCTAssertTrue(SpeechSpeaker.effectiveMicMuted(manual: false, auto: false, tts: true))
        // TTS finishes while unmuted -> unmuted.
        XCTAssertFalse(SpeechSpeaker.effectiveMicMuted(manual: false, auto: false, tts: false))
        // User manually muted in Dynamic Island before/during TTS -> stays muted after TTS ends!
        XCTAssertTrue(SpeechSpeaker.effectiveMicMuted(manual: true, auto: false, tts: true))
        XCTAssertTrue(SpeechSpeaker.effectiveMicMuted(manual: true, auto: false, tts: false))
        // Auto-mute while acting stays active after TTS finishes.
        XCTAssertTrue(SpeechSpeaker.effectiveMicMuted(manual: false, auto: true, tts: false))
    }

    func testTTSPreferencesDefaultOffAndPersist() {
        let suite = "SpeechSpeakerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(SessionController.loadTTSMode(from: defaults), .off)
        XCTAssertEqual(SessionController.loadTTSRatePreset(from: defaults), .normal)

        for mode in TTSMode.allCases {
            SessionController.saveTTSMode(mode, to: defaults)
            XCTAssertEqual(SessionController.loadTTSMode(from: defaults), mode)
        }
        for preset in TTSRatePreset.allCases {
            SessionController.saveTTSRatePreset(preset, to: defaults)
            XCTAssertEqual(SessionController.loadTTSRatePreset(from: defaults), preset)
        }
    }
}
