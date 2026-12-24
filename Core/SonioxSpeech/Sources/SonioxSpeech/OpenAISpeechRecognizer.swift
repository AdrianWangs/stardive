import Foundation
import StardiveProtocol

/// Speech recognition directly against OpenAI's official Audio Transcriptions API
/// (`POST /v1/audio/transcriptions`) and Realtime Transcription API
/// (`wss://api.openai.com/v1/realtime?intent=transcription`).
public actor OpenAISpeechRecognizer: SpeechRecognizing {
    public enum Model: String, CaseIterable, Sendable {
        case gptLiveTranscribe = "live:gpt-live-transcribe"
        case gpt4oMiniLive = "live:gpt-4o-mini-transcribe"
        case gpt4oLive = "live:gpt-4o-transcribe"
        case gptTranscribe = "gpt-transcribe"
        case gpt4oMini = "gpt-4o-mini-transcribe"
        case gpt4o = "gpt-4o-transcribe"
        case whisper1 = "whisper-1"

        public var isLive: Bool { rawValue.hasPrefix("live:") }

        public var apiModelID: String {
            isLive ? String(rawValue.dropFirst("live:".count)) : rawValue
        }

        /// `gpt-live-transcribe` requires `turn_detection: null` and must omit `noise_reduction`;
        /// `gpt-4o*-transcribe` supports server-side VAD (`semantic_vad` / `server_vad`) and `noise_reduction`.
        var usesServerVAD: Bool {
            self == .gpt4oMiniLive || self == .gpt4oLive
        }
    }

    public enum NoiseReduction: String, Sendable, Equatable {
        case nearField = "near_field"
        case farField = "far_field"
    }

    public enum SemanticVADEagerness: String, Sendable, Equatable {
        case low
        case medium
        case high
        case auto
    }

    public enum TurnDetection: Sendable, Equatable {
        case semantic(eagerness: SemanticVADEagerness = .auto)
        case server(threshold: Double = 0.5, prefixPaddingMs: Int = 300, silenceDurationMs: Int = 500)
    }

    public enum Failure: LocalizedError, Equatable {
        case cannotStart, tooLong, overrun, rejected(Int, String?), invalidReply, disconnected(String?)

        public var errorDescription: String? {
            switch self {
            case .cannotStart:
                return "Start a new OpenAI speech session with 16 kHz audio."
            case .tooLong:
                return "No pause detected for 30 seconds. Try a shorter command in a quieter place."
            case .overrun:
                return "OpenAI transcription fell behind. Start a new session."
            case .rejected(401, _):
                return "OpenAI rejected the API key (HTTP 401). Check your OpenAI key in Settings."
            case .rejected(403, let msg):
                return "OpenAI denied speech access (HTTP 403)\(msg.map { ": \($0)" } ?? ""). Check your model permissions."
            case .rejected(let code, let msg):
                return "OpenAI transcription failed (HTTP \(code))\(msg.map { ": \($0)" } ?? "")."
            case .invalidReply:
                return "OpenAI returned an invalid transcription."
            case .disconnected(let msg):
                return "OpenAI speech disconnected\(msg.map { ": \($0)" } ?? ""). Check your connection and model access."
            }
        }
    }

    public nonisolated let events: AsyncStream<SpeechEvent>
    private let output: AsyncStream<SpeechEvent>.Continuation
    private nonisolated let input: AsyncStream<Data>.Continuation
    private let audio: AsyncStream<Data>
    private let apiKey: String
    private let model: Model
    private let baseURL: URL
    private let language: String?
    private let prompt: String?
    private let noiseReduction: NoiseReduction?
    private let turnDetection: TurnDetection
    private let makeSocket: @Sendable (URLRequest) -> any SonioxSocket
    private let session: URLSession
    private var socket: (any SonioxSocket)?
    private var workers: [Task<Void, Never>] = []
    private var started = false
    private var stopped = false
    private var partialBuffer = ""

    public init(
        apiKey: String,
        model: Model,
        baseURL: URL = URL(string: "https://api.openai.com/v1")!,
        language: String? = nil,
        prompt: String? = nil,
        noiseReduction: NoiseReduction? = .nearField,
        turnDetection: TurnDetection = .semantic(eagerness: .auto)
    ) {
        self.init(
            apiKey: apiKey,
            model: model,
            baseURL: baseURL,
            language: language,
            prompt: prompt,
            noiseReduction: noiseReduction,
            turnDetection: turnDetection,
            session: URLSession(configuration: .ephemeral),
            makeSocket: { URLSessionSonioxSocket(request: $0) }
        )
    }

    init(
        apiKey: String,
        model: Model,
        baseURL: URL = URL(string: "https://api.openai.com/v1")!,
        language: String? = nil,
        prompt: String? = nil,
        noiseReduction: NoiseReduction? = .nearField,
        turnDetection: TurnDetection = .semantic(eagerness: .auto),
        session: URLSession,
        makeSocket: @escaping @Sendable (URLRequest) -> any SonioxSocket
    ) {
        self.apiKey = apiKey
        self.model = model
        self.baseURL = baseURL
        self.language = language
        self.prompt = prompt
        self.noiseReduction = noiseReduction
        self.turnDetection = turnDetection
        self.session = session
        self.makeSocket = makeSocket
        (events, output) = AsyncStream.makeStream()
        (audio, input) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(128))
    }

    public func start(sampleRate: Double) async throws {
        guard !started, !stopped, sampleRate == 16_000 else { throw Failure.cannotStart }
        started = true
        if model.isLive {
            let socket = makeSocket(liveRequest())
            self.socket = socket
            do {
                let first = try await Self.receiveEvent(from: socket)
                guard !stopped else { throw Failure.disconnected(nil) }
                if first.type == "error" {
                    throw Failure.disconnected(first.error?.message)
                }
                guard first.type == "session.created" || first.type == "transcription_session.created" else {
                    throw Failure.invalidReply
                }
                socket.send(.text(try sessionUpdateJSON()))
            } catch {
                stop()
                throw error
            }

            let usesServerVAD = model.usesServerVAD
            workers.append(Task { [audio] in
                var upsampler = PCM16Converter(inputSampleRate: 16_000, outputSampleRate: 24_000)
                var vad = LocalSilenceDetector()
                for await chunk in audio {
                    guard !Task.isCancelled else { return }
                    let pcm24 = Self.upsample16To24(chunk, using: &upsampler)
                    if !pcm24.isEmpty {
                        socket.send(.text(#"{"type":"input_audio_buffer.append","audio":"\#(pcm24.base64EncodedString())"}"#))
                    }
                    if !usesServerVAD, vad.shouldCommit(after: chunk) {
                        socket.send(.text(#"{"type":"input_audio_buffer.commit"}"#))
                    }
                }
            })

            workers.append(Task { [weak self] in
                do {
                    while !Task.isCancelled {
                        let event = try await Self.receiveEvent(from: socket)
                        await self?.deliver(event)
                    }
                } catch {
                    await self?.fail(error)
                }
            })
        } else {
            workers.append(Task { [weak self, audio] in
                var recording = CommandAudio()
                do {
                    for await data in audio {
                        try Task.checkCancellation()
                        for clip in try recording.append(data) {
                            try await self?.transcribe(clip)
                        }
                    }
                } catch is OpenRouterSpeechRecognizer.Failure {
                    await self?.fail(Failure.tooLong)
                } catch {
                    await self?.fail(error)
                }
            })
        }
    }

    public nonisolated func append(pcm16 audio: Data) {
        guard !audio.isEmpty else { return }
        if case .dropped = input.yield(audio) {
            input.finish()
            Task { await fail(Failure.overrun) }
        }
    }

    public func stop() {
        guard !stopped else { return }
        stopped = true
        input.finish()
        workers.forEach { $0.cancel() }
        workers = []
        socket?.close()
        socket = nil
        output.finish()
    }

    private func fail(_ error: Error) {
        guard !stopped else { return }
        output.yield(.failed(error.localizedDescription))
        stop()
    }

    // MARK: - Realtime WebSocket

    func liveRequest() -> URLRequest {
        var components = URLComponents(url: baseURL.appending(path: "realtime"), resolvingAgainstBaseURL: false)!
        components.scheme = (components.scheme == "http" || components.scheme == "ws") ? "ws" : "wss"
        components.queryItems = [URLQueryItem(name: "intent", value: "transcription")]
        var request = URLRequest(url: components.url!, timeoutInterval: 10)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")
        return request
    }

    func sessionUpdateJSON() throws -> String {
        var transcription: [String: Any] = ["model": model.apiModelID]
        if let language, !language.isEmpty {
            transcription["language"] = language
        }
        if model.usesServerVAD, let prompt, !prompt.isEmpty {
            transcription["prompt"] = prompt
        }
        var inputConfig: [String: Any] = [
            "format": ["type": "audio/pcm", "rate": 24_000],
            "transcription": transcription,
        ]
        if model.usesServerVAD {
            if let noiseReduction {
                inputConfig["noise_reduction"] = ["type": noiseReduction.rawValue]
            }
            switch turnDetection {
            case .semantic(let eagerness):
                inputConfig["turn_detection"] = [
                    "type": "semantic_vad",
                    "eagerness": eagerness.rawValue,
                ]
            case .server(let threshold, let prefixPaddingMs, let silenceDurationMs):
                inputConfig["turn_detection"] = [
                    "type": "server_vad",
                    "threshold": threshold,
                    "prefix_padding_ms": prefixPaddingMs,
                    "silence_duration_ms": silenceDurationMs,
                ]
            }
        } else {
            // OpenAI requires `turn_detection: null` and omitting `noise_reduction` for `gpt-live-transcribe`.
            inputConfig["turn_detection"] = NSNull()
        }
        let payload: [String: Any] = [
            "type": "session.update",
            "session": [
                "type": "transcription",
                "audio": ["input": inputConfig],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return String(decoding: data, as: UTF8.self)
    }

    private struct RealtimeEvent: Decodable {
        struct ErrorBody: Decodable { let message: String? }
        let type: String
        let delta: String?
        let transcript: String?
        let error: ErrorBody?
    }

    private static func receiveEvent(from socket: any SonioxSocket) async throws -> RealtimeEvent {
        let data: Data
        do {
            switch try await socket.receive() {
            case .text(let text): data = Data(text.utf8)
            case .binary(let bytes): data = bytes
            }
        } catch let error as SonioxSocketError {
            if let code = error.httpStatus { throw Failure.rejected(code, nil) }
            throw Failure.disconnected(nil)
        }
        guard let event = try? JSONDecoder().decode(RealtimeEvent.self, from: data) else {
            throw Failure.invalidReply
        }
        return event
    }

    private func deliver(_ event: RealtimeEvent) {
        guard !stopped else { return }
        switch event.type {
        case "input_audio_buffer.speech_started":
            partialBuffer = ""
        case "conversation.item.input_audio_transcription.delta":
            guard let delta = event.delta, !delta.isEmpty else { return }
            partialBuffer += delta
            let trimmed = partialBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { output.yield(.partial(trimmed)) }
        case "conversation.item.input_audio_transcription.completed":
            partialBuffer = ""
            guard let text = event.transcript?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            output.yield(.utterance(text))
        case "conversation.item.input_audio_transcription.failed", "error":
            fail(Failure.disconnected(event.error?.message))
        default:
            break
        }
    }

    /// Converts 16 kHz mono Int16 PCM into 24 kHz mono Int16 PCM using `PCM16Converter`.
    static func upsample16To24(_ pcm16: Data, using converter: inout PCM16Converter) -> Data {
        let count = pcm16.count / 2
        guard count > 0 else { return Data() }
        var floats = [Float](repeating: 0, count: count)
        pcm16.withUnsafeBytes { raw in
            for i in 0..<count {
                let sample = raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                floats[i] = Float(sample) / 32768.0
            }
        }
        return converter.convert(floats)
    }

    // MARK: - Multipart Transcriptions API (After a pause)

    func transcriptionRequest(wav: Data, boundary: String = "Stardive-\(UUID().uuidString)") -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: "audio/transcriptions"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(_ name: String, value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        appendField("model", value: model.apiModelID)
        appendField("response_format", value: "json")
        if let language, !language.isEmpty {
            appendField("language", value: language)
        }
        if let prompt, !prompt.isEmpty {
            appendField("prompt", value: prompt)
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"command.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        return request
    }

    private func transcribe(_ wav: Data) async throws {
        let request = transcriptionRequest(wav: wav)
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidReply }
        guard (200..<300).contains(http.statusCode) else {
            let serverMsg = Self.errorMessage(in: data)
            throw Failure.rejected(http.statusCode, serverMsg)
        }
        struct Transcript: Decodable { let text: String }
        guard let result = try? JSONDecoder().decode(Transcript.self, from: data) else { throw Failure.invalidReply }
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stopped, !text.isEmpty { output.yield(.utterance(text)) }
    }

    private static func errorMessage(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any],
              let message = error["message"] as? String else { return nil }
        return message
    }
}

/// Simple energy-based silence tracker for `gpt-live-transcribe`, which requires client-side commits.
private struct LocalSilenceDetector {
    private static let frameSize = 640 // 20 ms at 16 kHz mono Int16
    private var pending = Data()
    private var voicedFrames = 0
    private var quietFrames = 0
    private var noiseFloor = 60.0

    mutating func shouldCommit(after chunk: Data) -> Bool {
        pending.append(chunk)
        var commit = false
        while pending.count >= Self.frameSize {
            let frame = pending.prefix(Self.frameSize)
            let energy = frame.withUnsafeBytes { bytes -> Double in
                var total = 0.0
                for i in stride(from: 0, to: bytes.count, by: 2) {
                    let value = Double(bytes.loadUnaligned(fromByteOffset: i, as: Int16.self))
                    total += value * value
                }
                return (total / 320).squareRoot()
            }
            pending.removeFirst(Self.frameSize)
            if energy > max(160, noiseFloor * 3) {
                voicedFrames += 1
                quietFrames = 0
            } else if voicedFrames == 0 {
                noiseFloor += (energy - noiseFloor) * 0.05
            } else {
                quietFrames += 1
                if quietFrames == 25 { // 500 ms silence
                    if voicedFrames >= 5 { commit = true }
                    voicedFrames = 0
                    quietFrames = 0
                }
            }
        }
        return commit
    }
}
