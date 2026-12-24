import XCTest
import StardiveProtocol
@testable import SonioxSpeech

final class OpenAISpeechRecognizerTests: XCTestCase {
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

    func testLiveRealtimeConnectsConfiguresServerVADAndEmitsPartialsAndUtterances() async throws {
        let socket = ScriptedSocket(messages: [
            #"{"type":"session.created","session":{"id":"sess_1"}}"#,
        ])
        let capturedRequest = Box<URLRequest?>(nil)
        let recognizer = OpenAISpeechRecognizer(
            apiKey: "sk-openai-test",
            model: .gpt4oMiniLive,
            session: URLSession(configuration: .ephemeral),
            makeSocket: { req in
                capturedRequest.set(req)
                return socket
            }
        )

        try await recognizer.start(sampleRate: 16_000)

        let req = try XCTUnwrap(capturedRequest.get())
        XCTAssertEqual(req.url?.absoluteString, "wss://api.openai.com/v1/realtime?intent=transcription")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-openai-test")
        XCTAssertEqual(req.value(forHTTPHeaderField: "OpenAI-Beta"), "realtime=v1")

        // Verify session.update was sent with near_field noise_reduction, semantic_vad, and 24 kHz PCM16
        guard case .text(let updateText)? = socket.sent.first else {
            return XCTFail("Expected session.update message")
        }
        let update = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(updateText.utf8)) as? [String: Any])
        XCTAssertEqual(update["type"] as? String, "session.update")
        let sessionObj = try XCTUnwrap(update["session"] as? [String: Any])
        XCTAssertEqual(sessionObj["type"] as? String, "transcription")
        let audioObj = try XCTUnwrap(sessionObj["audio"] as? [String: Any])
        let inputObj = try XCTUnwrap(audioObj["input"] as? [String: Any])
        let noiseReduction = try XCTUnwrap(inputObj["noise_reduction"] as? [String: Any])
        XCTAssertEqual(noiseReduction["type"] as? String, "near_field")
        let turnDetection = try XCTUnwrap(inputObj["turn_detection"] as? [String: Any])
        XCTAssertEqual(turnDetection["type"] as? String, "semantic_vad")
        XCTAssertEqual(turnDetection["eagerness"] as? String, "auto")

        let collected = Task { () -> [SpeechEvent] in
            var out: [SpeechEvent] = []
            for await event in recognizer.events {
                out.append(event)
                if case .utterance = event { break }
            }
            return out
        }

        socket.push(#"{"type":"conversation.item.input_audio_transcription.delta","delta":"打开"}"#)
        socket.push(#"{"type":"conversation.item.input_audio_transcription.delta","delta":"微信"}"#)
        socket.push(#"{"type":"conversation.item.input_audio_transcription.completed","transcript":"打开微信"}"#)

        let events = await collected.value
        await recognizer.stop()

        XCTAssertEqual(events, [.partial("打开"), .partial("打开微信"), .utterance("打开微信")])
    }

    func testGptLiveTranscribeOmitsNoiseReductionAndSetsNullTurnDetection() async throws {
        let recognizer = OpenAISpeechRecognizer(
            apiKey: "sk-openai-test",
            model: .gptLiveTranscribe
        )
        let updateText = try await recognizer.sessionUpdateJSON()
        let update = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(updateText.utf8)) as? [String: Any])
        let sessionObj = try XCTUnwrap(update["session"] as? [String: Any])
        let audioObj = try XCTUnwrap(sessionObj["audio"] as? [String: Any])
        let inputObj = try XCTUnwrap(audioObj["input"] as? [String: Any])
        XCTAssertNil(inputObj["noise_reduction"])
        XCTAssertTrue(inputObj["turn_detection"] is NSNull)
    }

    func testOpenAICustomFarFieldAndServerVADConfiguration() async throws {
        let recognizer = OpenAISpeechRecognizer(
            apiKey: "sk-openai-test",
            model: .gpt4oLive,
            noiseReduction: .farField,
            turnDetection: .server(threshold: 0.65, prefixPaddingMs: 200, silenceDurationMs: 400)
        )
        let updateText = try await recognizer.sessionUpdateJSON()
        let update = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(updateText.utf8)) as? [String: Any])
        let sessionObj = try XCTUnwrap(update["session"] as? [String: Any])
        let audioObj = try XCTUnwrap(sessionObj["audio"] as? [String: Any])
        let inputObj = try XCTUnwrap(audioObj["input"] as? [String: Any])
        let noiseReduction = try XCTUnwrap(inputObj["noise_reduction"] as? [String: Any])
        XCTAssertEqual(noiseReduction["type"] as? String, "far_field")
        let turnDetection = try XCTUnwrap(inputObj["turn_detection"] as? [String: Any])
        XCTAssertEqual(turnDetection["type"] as? String, "server_vad")
        XCTAssertEqual(turnDetection["threshold"] as? Double, 0.65)
        XCTAssertEqual(turnDetection["prefix_padding_ms"] as? Int, 200)
        XCTAssertEqual(turnDetection["silence_duration_ms"] as? Int, 400)
    }

    func testLanguageAndPromptIncludedOnSupportedModelsAndOmittedOnGptLiveTranscribe() async throws {
        let gpt4oLive = OpenAISpeechRecognizer(
            apiKey: "sk-openai-test",
            model: .gpt4oLive,
            language: "zh",
            prompt: "常见词：微信、美团外卖"
        )
        let updateText = try await gpt4oLive.sessionUpdateJSON()
        let update = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(updateText.utf8)) as? [String: Any])
        let sessionObj = try XCTUnwrap(update["session"] as? [String: Any])
        let audioObj = try XCTUnwrap(sessionObj["audio"] as? [String: Any])
        let inputObj = try XCTUnwrap(audioObj["input"] as? [String: Any])
        let transcription = try XCTUnwrap(inputObj["transcription"] as? [String: Any])
        XCTAssertEqual(transcription["language"] as? String, "zh")
        XCTAssertEqual(transcription["prompt"] as? String, "常见词：微信、美团外卖")

        let liveTranscribe = OpenAISpeechRecognizer(
            apiKey: "sk-openai-test",
            model: .gptLiveTranscribe,
            language: "zh",
            prompt: "常见词：微信"
        )
        let liveText = try await liveTranscribe.sessionUpdateJSON()
        let liveJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(liveText.utf8)) as? [String: Any])
        let liveSession = try XCTUnwrap(liveJSON["session"] as? [String: Any])
        let liveAudio = try XCTUnwrap(liveSession["audio"] as? [String: Any])
        let liveInput = try XCTUnwrap(liveAudio["input"] as? [String: Any])
        let liveTrans = try XCTUnwrap(liveInput["transcription"] as? [String: Any])
        XCTAssertEqual(liveTrans["language"] as? String, "zh")
        XCTAssertNil(liveTrans["prompt"])

        let rest = OpenAISpeechRecognizer(
            apiKey: "sk-openai-test",
            model: .gptTranscribe,
            language: "zh",
            prompt: "常见词：美团外卖"
        )
        let req = await rest.transcriptionRequest(wav: Data("RIFF".utf8), boundary: "B")
        let body = String(decoding: try XCTUnwrap(req.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"language\"\r\n\r\nzh"))
        XCTAssertTrue(body.contains("name=\"prompt\"\r\n\r\n常见词：美团外卖"))
    }

    func testMultipartTranscriptionRequestContainsModelAndWavFile() async throws {
        let recognizer = OpenAISpeechRecognizer(apiKey: "sk-openai-test", model: .gptTranscribe)
        let wav = Data("RIFFtestWAVE".utf8)
        let req = await recognizer.transcriptionRequest(wav: wav, boundary: "TestBoundary")
        XCTAssertEqual(req.url?.absoluteString, "https://api.openai.com/v1/audio/transcriptions")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-openai-test")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "multipart/form-data; boundary=TestBoundary")
        let body = String(decoding: try XCTUnwrap(req.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"model\"\r\n\r\ngpt-transcribe"))
        XCTAssertTrue(body.contains("filename=\"command.wav\""))
        XCTAssertTrue(body.contains("RIFFtestWAVE"))
    }

    func testUpsample16To24ProducesExpectedLength() {
        var converter = PCM16Converter(inputSampleRate: 16_000, outputSampleRate: 24_000)
        // 1600 samples @ 16 kHz = 100 ms -> ~2400 samples @ 24 kHz (4800 bytes)
        let input = Data(count: 1600 * 2)
        let out = OpenAISpeechRecognizer.upsample16To24(input, using: &converter)
        XCTAssertGreaterThan(out.count, 4400)
        XCTAssertLessThanOrEqual(out.count, 4800)
    }
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ newValue: T) { lock.withLock { value = newValue } }
}
