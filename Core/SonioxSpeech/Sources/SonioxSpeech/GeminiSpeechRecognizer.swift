import Foundation
import StardiveProtocol

/// Speech recognition directly against Google's official Gemini API:
/// - **Live mode**: WebSocket `BidiGenerateContent` (`gemini-transcribe-live-1` / `gemini-live-1`)
///   streaming native 16 kHz mono PCM16 audio for real-time partial transcripts and interruption.
/// - **After-pause mode**: REST `generateContent` (`gemini-transcribe-1` / `gemini-3.5-flash-lite`)
///   with inline `audio/wav`.
///
/// Works with both Google AI Studio Free Tier keys and paid / Google AI Ultra monthly credit keys.
public actor GeminiSpeechRecognizer: SpeechRecognizing {
    public enum Model: String, CaseIterable, Sendable {
        case transcribeLive = "live:gemini-transcribe-live-1"
        case live1 = "live:gemini-live-1"
        case transcribe1 = "gemini-transcribe-1"
        case flashLiteAudio = "gemini-3.5-flash-lite"

        public var isLive: Bool { rawValue.hasPrefix("live:") }

        public var apiModelID: String {
            isLive ? String(rawValue.dropFirst("live:".count)) : rawValue
        }
    }

    public struct ActivityDetectionConfig: Sendable, Equatable {
        public enum StartSensitivity: String, Sendable, Equatable {
            case low = "START_SENSITIVITY_LOW"
            case high = "START_SENSITIVITY_HIGH"
        }

        public enum EndSensitivity: String, Sendable, Equatable {
            case low = "END_SENSITIVITY_LOW"
            case high = "END_SENSITIVITY_HIGH"
        }

        public var startOfSpeechSensitivity: StartSensitivity
        public var endOfSpeechSensitivity: EndSensitivity
        public var prefixPaddingMs: Int
        public var silenceDurationMs: Int

        public init(
            startOfSpeechSensitivity: StartSensitivity = .high,
            endOfSpeechSensitivity: EndSensitivity = .low,
            prefixPaddingMs: Int = 240,
            silenceDurationMs: Int = 650
        ) {
            self.startOfSpeechSensitivity = startOfSpeechSensitivity
            self.endOfSpeechSensitivity = endOfSpeechSensitivity
            self.prefixPaddingMs = prefixPaddingMs
            self.silenceDurationMs = silenceDurationMs
        }

        public static let `default` = ActivityDetectionConfig()
    }

    public enum Failure: LocalizedError, Equatable {
        case cannotStart, tooLong, overrun, rejected(Int, String?), invalidReply, disconnected(String?)

        public var errorDescription: String? {
            switch self {
            case .cannotStart:
                return "Start a new Gemini speech session with 16 kHz audio."
            case .tooLong:
                return "No pause detected for 30 seconds. Try a shorter command in a quieter place."
            case .overrun:
                return "Gemini transcription fell behind. Start a new session."
            case .rejected(400, let msg):
                return "Gemini rejected the speech request (HTTP 400)\(msg.map { ": \($0)" } ?? "")."
            case .rejected(401, _), .rejected(403, _):
                return "Gemini rejected the API key or model access. Check your Gemini key in Settings."
            case .rejected(429, _):
                return "Gemini speech rate limit reached (HTTP 429). Try again later or link Ultra credits."
            case .rejected(let code, let msg):
                return "Gemini transcription failed (HTTP \(code))\(msg.map { ": \($0)" } ?? "")."
            case .invalidReply:
                return "Gemini returned an invalid transcription."
            case .disconnected(let msg):
                return "Gemini Live disconnected\(msg.map { ": \($0)" } ?? ""). Check your connection and model access."
            }
        }
    }

    public nonisolated let events: AsyncStream<SpeechEvent>
    private let output: AsyncStream<SpeechEvent>.Continuation
    private nonisolated let input: AsyncStream<Data>.Continuation
    private let audio: AsyncStream<Data>
    private let apiKey: String
    private let model: Model
    private let languageCodes: [String]
    private let customVocabulary: [String]
    private let activityDetection: ActivityDetectionConfig
    private let flushDelay: Duration
    private let makeSocket: @Sendable (URLRequest) -> any SonioxSocket
    private let session: URLSession
    private var socket: (any SonioxSocket)?
    private var workers: [Task<Void, Never>] = []
    private var flushTask: Task<Void, Never>?
    private var started = false
    private var stopped = false
    private var turnCommitted = ""
    private var turnInterim = ""
    private var flushedCharCount = 0

    public init(
        apiKey: String,
        model: Model,
        languageCodes: [String] = [],
        customVocabulary: [String] = [],
        activityDetection: ActivityDetectionConfig = .default
    ) {
        self.init(
            apiKey: apiKey,
            model: model,
            languageCodes: languageCodes,
            customVocabulary: customVocabulary,
            activityDetection: activityDetection,
            flushDelay: .milliseconds(950),
            session: URLSession(configuration: .ephemeral),
            makeSocket: { URLSessionSonioxSocket(request: $0) }
        )
    }

    init(
        apiKey: String,
        model: Model,
        languageCodes: [String] = [],
        customVocabulary: [String] = [],
        activityDetection: ActivityDetectionConfig = .default,
        flushDelay: Duration = .milliseconds(950),
        session: URLSession,
        makeSocket: @escaping @Sendable (URLRequest) -> any SonioxSocket
    ) {
        self.apiKey = apiKey
        self.model = model
        self.languageCodes = languageCodes
        self.customVocabulary = customVocabulary
        self.activityDetection = activityDetection
        self.flushDelay = flushDelay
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
                socket.send(.text(try setupJSON()))
                let first = try await Self.receiveMessage(from: socket)
                guard !stopped else { throw Failure.disconnected(nil) }
                if let err = first.error?.message {
                    throw Failure.disconnected(err)
                }
                guard first.setupComplete != nil else {
                    throw Failure.invalidReply
                }
            } catch {
                stop()
                throw error
            }

            workers.append(Task { [audio] in
                for await chunk in audio {
                    guard !Task.isCancelled else { return }
                    let msg = #"{"realtimeInput":{"audio":{"mimeType":"audio/pcm;rate=16000","data":"\#(chunk.base64EncodedString())"}}}"#
                    socket.send(.text(msg))
                }
            })

            workers.append(Task { [weak self] in
                do {
                    while !Task.isCancelled {
                        let message = try await Self.receiveMessage(from: socket)
                        await self?.deliver(message)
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
        flushTask?.cancel()
        flushTask = nil
        turnCommitted = ""
        turnInterim = ""
        flushedCharCount = 0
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

    // MARK: - Gemini Live WebSocket (BidiGenerateContent)

    nonisolated func liveRequest() -> URLRequest {
        var components = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        var request = URLRequest(url: components.url!, timeoutInterval: 10)
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        return request
    }

    nonisolated func setupJSON() throws -> String {
        var generationConfig: [String: Any] = ["responseModalities": ["TEXT"]]
        var transcriptionConfig: [String: Any] = [:]
        if !languageCodes.isEmpty {
            transcriptionConfig["languageCodes"] = languageCodes
        }
        if model == .transcribeLive && !customVocabulary.isEmpty {
            transcriptionConfig["customVocabulary"] = customVocabulary
        }
        var setup: [String: Any] = [
            "model": "models/\(model.apiModelID)",
            "inputAudioTranscription": transcriptionConfig,
            "realtimeInputConfig": [
                "automaticActivityDetection": [
                    "disabled": false,
                    "startOfSpeechSensitivity": activityDetection.startOfSpeechSensitivity.rawValue,
                    "prefixPaddingMs": activityDetection.prefixPaddingMs,
                    "endOfSpeechSensitivity": activityDetection.endOfSpeechSensitivity.rawValue,
                    "silenceDurationMs": activityDetection.silenceDurationMs,
                ] as [String: Any],
            ],
        ]
        if model == .live1 {
            // Minimize assistant output cost while using inputAudioTranscription for speech-to-text.
            generationConfig["maxOutputTokens"] = 1
            var instruction = "Transcription only. Do not reply."
            if !languageCodes.isEmpty {
                instruction += " Primary language: \(languageCodes.joined(separator: ", "))."
            }
            setup["systemInstruction"] = [
                "parts": [["text": instruction]]
            ]
        }
        setup["generationConfig"] = generationConfig
        let data = try JSONSerialization.data(withJSONObject: ["setup": setup])
        return String(decoding: data, as: UTF8.self)
    }

    private struct LiveMessage: Decodable {
        struct EmptyObject: Decodable {}
        struct ErrorBody: Decodable { let message: String? }
        struct Transcription: Decodable { let text: String? }
        struct ServerContent: Decodable {
            let inputTranscription: Transcription?
            let interimInputTranscription: Transcription?
            let turnComplete: Bool?
            let interrupted: Bool?
        }
        let setupComplete: EmptyObject?
        let serverContent: ServerContent?
        let error: ErrorBody?
    }

    private static func receiveMessage(from socket: any SonioxSocket) async throws -> LiveMessage {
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
        guard let message = try? JSONDecoder().decode(LiveMessage.self, from: data) else {
            throw Failure.invalidReply
        }
        return message
    }

    private func deliver(_ message: LiveMessage) {
        guard !stopped else { return }
        if let err = message.error?.message {
            fail(Failure.disconnected(err))
            return
        }
        guard let content = message.serverContent else { return }

        var changed = false
        if let text = content.inputTranscription?.text, !text.isEmpty {
            turnCommitted = Self.mergeChunk(turnCommitted, incoming: text)
            turnInterim = ""
            changed = true
        }
        if let interim = content.interimInputTranscription?.text, !interim.isEmpty {
            turnInterim = interim
            changed = true
        }

        if changed {
            let unflushed = unflushedTranscript()
            if !unflushed.isEmpty {
                output.yield(.partial(unflushed))
                scheduleSilenceFlush()
            }
        }

        if content.turnComplete == true {
            flushUtterance(endOfTurn: true)
        }
    }

    private func scheduleSilenceFlush() {
        flushTask?.cancel()
        let delay = flushDelay
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.flushUtterance(endOfTurn: false)
        }
    }

    private func flushUtterance(endOfTurn: Bool = false) {
        flushTask?.cancel()
        flushTask = nil
        let full = Self.combined(committed: turnCommitted, interim: turnInterim)
        let toEmit = unflushedTranscript()
        if endOfTurn {
            turnCommitted = ""
            turnInterim = ""
            flushedCharCount = 0
        } else {
            flushedCharCount = full.count
        }
        guard !stopped, !toEmit.isEmpty else { return }
        output.yield(.utterance(toEmit))
    }

    /// Returns only the part of the current server turn that has not yet been emitted as an
    /// `.utterance`, stripping leading punctuation/whitespace left over from a mid-turn pause.
    private func unflushedTranscript() -> String {
        let full = Self.combined(committed: turnCommitted, interim: turnInterim)
        guard flushedCharCount > 0 else { return full }
        guard full.count > flushedCharCount else { return "" }
        let suffix = String(full.dropFirst(flushedCharCount))
        return Self.trimLeadingSeparators(suffix)
    }

    private static func trimLeadingSeparators(_ text: String) -> String {
        var view = text[...]
        while let first = view.first, "，,。.、；;:： \t\n".contains(first) {
            view = view.dropFirst()
        }
        return String(view).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Handles both incremental delta chunks ("打开", "微信") and cumulative chunks ("打开", "打开微信").
    static func mergeChunk(_ current: String, incoming: String) -> String {
        if current.isEmpty { return incoming }
        if incoming.hasPrefix(current) { return incoming }
        return current + incoming
    }

    private static func combined(committed: String, interim: String) -> String {
        let joined = interim.isEmpty ? committed : (committed.isEmpty ? interim : committed + interim)
        return joined.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - REST generateContent (After a pause)

    nonisolated func restRequest(wav: Data) throws -> URLRequest {
        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model.apiModelID):generateContent")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var instruction = "Transcribe the spoken command verbatim. Output only the transcript text, with no commentary or quotes."
        if !languageCodes.isEmpty {
            instruction += " (Language hint: \(languageCodes.joined(separator: ", ")))"
        }
        let body: [String: Any] = [
            "contents": [[
                "role": "user",
                "parts": [
                    ["text": instruction],
                    ["inlineData": ["mimeType": "audio/wav", "data": wav.base64EncodedString()]],
                ],
            ]],
            "generationConfig": ["temperature": 0],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
        return request
    }

    private func transcribe(_ wav: Data) async throws {
        let request = try restRequest(wav: wav)
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidReply }
        guard (200..<300).contains(http.statusCode) else {
            let msg = Self.extractErrorMessage(from: data)
            throw Failure.rejected(http.statusCode, msg)
        }
        struct Response: Decodable {
            struct Candidate: Decodable {
                struct Content: Decodable {
                    struct Part: Decodable { let text: String? }
                    let parts: [Part]?
                }
                let content: Content?
            }
            let candidates: [Candidate]?
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            throw Failure.invalidReply
        }
        let text = (decoded.candidates?.first?.content?.parts?.compactMap(\.text).joined() ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !stopped, !text.isEmpty { output.yield(.utterance(text)) }
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any] else { return nil }
        return error["message"] as? String
    }
}
