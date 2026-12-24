import XCTest
import StardiveProtocol
@testable import SonioxSpeech

final class GeminiSpeechRecognizerTests: XCTestCase {
    private final class ScriptedSocket: SonioxSocket, @unchecked Sendable {
        private let lock = NSLock()
        private var incoming: [Result<SonioxSocketMessage, Error>]
        private var waiters: [CheckedContinuation<SonioxSocketMessage, Error>] = []
        private(set) var sent: [SonioxSocketMessage] = []
        private var closed = false

        init(messages: [String]) {
            self.incoming = messages.map { .success(.text($0)) }
        }

        func send(_ message: SonioxSocketMessage) {
            lock.withLock { sent.append(message) }
        }

        func push(_ text: String) {
            let waiter: CheckedContinuation<SonioxSocketMessage, Error>? = lock.withLock {
                if !waiters.isEmpty { return waiters.removeFirst() }
                incoming.append(.success(.text(text)))
                return nil
            }
            waiter?.resume(returning: .text(text))
        }

        func receive() async throws -> SonioxSocketMessage {
            try await withCheckedThrowingContinuation { cont in
                let immediate: Result<SonioxSocketMessage, Error>? = lock.withLock {
                    if !incoming.isEmpty { return incoming.removeFirst() }
                    if closed { return .failure(SonioxSocketError(httpStatus: nil, description: "closed")) }
                    waiters.append(cont)
                    return nil
                }
                if let immediate { cont.resume(with: immediate) }
            }
        }

        func close() {
            let pending: [CheckedContinuation<SonioxSocketMessage, Error>] = lock.withLock {
                closed = true
                let list = waiters
                waiters = []
                return list
            }
            for w in pending { w.resume(throwing: SonioxSocketError(httpStatus: nil, description: "closed")) }
        }
    }

    func testGeminiLiveConnectsSendsSetupAndStreamsPartialsAndUtterance() async throws {
        let socket = ScriptedSocket(messages: [#"{"setupComplete":{}}"#])
        let captured = Box<URLRequest?>(nil)
        let recognizer = GeminiSpeechRecognizer(
            apiKey: "AIzaTestKey",
            model: .transcribeLive,
            flushDelay: .seconds(5),
            session: URLSession(configuration: .ephemeral),
            makeSocket: { req in
                captured.set(req)
                return socket
            }
        )

        try await recognizer.start(sampleRate: 16_000)

        let req = try XCTUnwrap(captured.get())
        XCTAssertTrue(req.url?.absoluteString.contains("BidiGenerateContent") == true)
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-goog-api-key"), "AIzaTestKey")

        guard case .text(let setupText)? = socket.sent.first else {
            return XCTFail("Expected setup message")
        }
        let setupJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(setupText.utf8)) as? [String: Any])
        let setup = try XCTUnwrap(setupJSON["setup"] as? [String: Any])
        XCTAssertEqual(setup["model"] as? String, "models/gemini-transcribe-live-1")
        XCTAssertNotNil(setup["inputAudioTranscription"])
        let realtimeInputConfig = try XCTUnwrap(setup["realtimeInputConfig"] as? [String: Any])
        let aad = try XCTUnwrap(realtimeInputConfig["automaticActivityDetection"] as? [String: Any])
        XCTAssertEqual(aad["disabled"] as? Bool, false)
        XCTAssertEqual(aad["startOfSpeechSensitivity"] as? String, "START_SENSITIVITY_HIGH")
        XCTAssertEqual(aad["endOfSpeechSensitivity"] as? String, "END_SENSITIVITY_LOW")
        XCTAssertEqual(aad["prefixPaddingMs"] as? Int, 240)
        XCTAssertEqual(aad["silenceDurationMs"] as? Int, 650)

        // Verify audio streaming uses modern `realtimeInput.audio` (not deprecated `mediaChunks`).
        recognizer.append(pcm16: Data([0x01, 0x02, 0x03, 0x04]))
        try await Task.sleep(for: .milliseconds(30))
        let audioFrame = socket.sent.dropFirst().compactMap { msg -> String? in
            if case .text(let s) = msg { return s }
            return nil
        }.first
        XCTAssertNotNil(audioFrame)
        XCTAssertTrue(audioFrame?.contains(#""audio":{"mimeType":"audio/pcm;rate=16000""#) == true)
        XCTAssertFalse(audioFrame?.contains("mediaChunks") == true)

        let collected = Task { () -> [SpeechEvent] in
            var out: [SpeechEvent] = []
            for await event in recognizer.events {
                out.append(event)
                if case .utterance = event { break }
            }
            return out
        }

        socket.push(#"{"serverContent":{"inputTranscription":{"text":"帮我打开"}}}"#)
        socket.push(#"{"serverContent":{"inputTranscription":{"text":"设置"},"turnComplete":true}}"#)

        let events = await collected.value
        await recognizer.stop()

        XCTAssertEqual(events, [.partial("帮我打开"), .partial("帮我打开设置"), .utterance("帮我打开设置")])
    }

    func testGeminiLiveCustomActivityDetectionConfigInSetupJSON() throws {
        let recognizer = GeminiSpeechRecognizer(
            apiKey: "AIzaTestKey",
            model: .live1,
            activityDetection: .init(
                startOfSpeechSensitivity: .high,
                endOfSpeechSensitivity: .low,
                prefixPaddingMs: 200,
                silenceDurationMs: 700
            )
        )
        let setupText = try recognizer.setupJSON()
        let setupJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(setupText.utf8)) as? [String: Any])
        let setup = try XCTUnwrap(setupJSON["setup"] as? [String: Any])
        XCTAssertEqual(setup["model"] as? String, "models/gemini-live-1")
        let realtimeInputConfig = try XCTUnwrap(setup["realtimeInputConfig"] as? [String: Any])
        let aad = try XCTUnwrap(realtimeInputConfig["automaticActivityDetection"] as? [String: Any])
        XCTAssertEqual(aad["disabled"] as? Bool, false)
        XCTAssertEqual(aad["startOfSpeechSensitivity"] as? String, "START_SENSITIVITY_HIGH")
        XCTAssertEqual(aad["endOfSpeechSensitivity"] as? String, "END_SENSITIVITY_LOW")
        XCTAssertEqual(aad["prefixPaddingMs"] as? Int, 200)
        XCTAssertEqual(aad["silenceDurationMs"] as? Int, 700)
    }

    func testGeminiLiveFlushesAfterSilenceDebounceWithoutTurnComplete() async throws {
        let socket = ScriptedSocket(messages: [#"{"setupComplete":{}}"#])
        let recognizer = GeminiSpeechRecognizer(
            apiKey: "AIzaTestKey",
            model: .transcribeLive,
            flushDelay: .milliseconds(80),
            session: URLSession(configuration: .ephemeral),
            makeSocket: { _ in socket }
        )

        try await recognizer.start(sampleRate: 16_000)

        let collected = Task { () -> [SpeechEvent] in
            var out: [SpeechEvent] = []
            for await event in recognizer.events {
                out.append(event)
                if case .utterance = event { break }
            }
            return out
        }

        socket.push(#"{"serverContent":{"inputTranscription":{"text":"返回桌面"}}}"#)
        let events = await collected.value
        await recognizer.stop()

        XCTAssertEqual(events, [.partial("返回桌面"), .utterance("返回桌面")])
    }

    func testMidTurnSilenceFlushNeverDuplicatesFlushedPrefixOnLaterCumulativeChunks() async throws {
        let socket = ScriptedSocket(messages: [#"{"setupComplete":{}}"#])
        let recognizer = GeminiSpeechRecognizer(
            apiKey: "AIzaTestKey",
            model: .transcribeLive,
            flushDelay: .milliseconds(80),
            session: URLSession(configuration: .ephemeral),
            makeSocket: { _ in socket }
        )

        try await recognizer.start(sampleRate: 16_000)

        let collected = Task { () -> [SpeechEvent] in
            var out: [SpeechEvent] = []
            var utterances = 0
            for await event in recognizer.events {
                out.append(event)
                if case .utterance = event {
                    utterances += 1
                    if utterances == 2 { break }
                }
            }
            return out
        }

        // First half of sentence arrives and local silence debounce fires before server turnComplete.
        socket.push(#"{"serverContent":{"inputTranscription":{"text":"帮我打开美团"}}}"#)
        try await Task.sleep(for: .milliseconds(150))

        // Second half arrives in the same server turn with cumulative text containing the first half.
        socket.push(#"{"serverContent":{"inputTranscription":{"text":"帮我打开美团，点一份麻辣烫"},"turnComplete":true}}"#)
        // A trailing turnComplete with no new text must never emit a duplicate utterance.
        socket.push(#"{"serverContent":{"turnComplete":true}}"#)

        let events = await collected.value
        await recognizer.stop()

        let emittedUtterances = events.compactMap { event -> String? in
            if case .utterance(let text) = event { return text }
            return nil
        }
        XCTAssertEqual(emittedUtterances, ["帮我打开美团", "点一份麻辣烫"])
        XCTAssertTrue(events.contains(.partial("帮我打开美团")))
        XCTAssertTrue(events.contains(.partial("点一份麻辣烫")))
        XCTAssertFalse(events.contains(.partial("帮我打开美团，点一份麻辣烫")))
    }

    func testGeminiLiveLanguageCodesAndCustomVocabulary() throws {
        let transcribeLive = GeminiSpeechRecognizer(
            apiKey: "AIzaTestKey",
            model: .transcribeLive,
            languageCodes: ["cmn-Hans-CN", "en-US"],
            customVocabulary: ["微信", "美团外卖"]
        )
        let setupText = try transcribeLive.setupJSON()
        let setupJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(setupText.utf8)) as? [String: Any])
        let setup = try XCTUnwrap(setupJSON["setup"] as? [String: Any])
        let transcription = try XCTUnwrap(setup["inputAudioTranscription"] as? [String: Any])
        XCTAssertEqual(transcription["languageCodes"] as? [String], ["cmn-Hans-CN", "en-US"])
        XCTAssertEqual(transcription["customVocabulary"] as? [String], ["微信", "美团外卖"])

        // `gemini-live-1` keeps languageCodes and omits customVocabulary to preserve strict schema compatibility.
        let live1 = GeminiSpeechRecognizer(
            apiKey: "AIzaTestKey",
            model: .live1,
            languageCodes: ["cmn-Hans-CN"],
            customVocabulary: ["微信"]
        )
        let live1SetupText = try live1.setupJSON()
        let live1JSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(live1SetupText.utf8)) as? [String: Any])
        let live1Setup = try XCTUnwrap(live1JSON["setup"] as? [String: Any])
        let live1Transcription = try XCTUnwrap(live1Setup["inputAudioTranscription"] as? [String: Any])
        XCTAssertEqual(live1Transcription["languageCodes"] as? [String], ["cmn-Hans-CN"])
        XCTAssertNil(live1Transcription["customVocabulary"])
    }

    func testGeminiRESTRequestUsesGoogleAPIKeyHeaderAndInlineWav() throws {
        let recognizer = GeminiSpeechRecognizer(apiKey: "AIzaTestKey", model: .transcribe1)
        let req = try recognizer.restRequest(wav: Data("RIFFdemoWAVE".utf8))
        XCTAssertEqual(req.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models/gemini-transcribe-1:generateContent")
        XCTAssertEqual(req.value(forHTTPHeaderField: "x-goog-api-key"), "AIzaTestKey")
        let body = String(decoding: try XCTUnwrap(req.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("audio/wav"))
    }
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ newValue: T) { lock.withLock { value = newValue } }
}
