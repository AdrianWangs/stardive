import Foundation
import StardiveProtocol

/// An `ActionModel` backed by OpenAI's official streaming Responses API (`POST /v1/responses`).
///
/// Works with both:
/// - **OpenAI Platform API Keys** (direct to `https://api.openai.com/v1/responses` or a custom base URL)
/// - **Sign in with ChatGPT OAuth access tokens** (using `chatgpt.tokens.use.direct` plan usage,
///   via a dynamic `tokenProvider` that transparently refreshes expired tokens).
///
/// Requests always send `stream: true` and `store: false`, emitting each action line as
/// `response.output_text.delta` arrives.
public struct OpenAIResponsesActionModel: ActionModel {
    /// Recommended lower-latency reasoning effort for responsive per-step UI decisions.
    public static let defaultFastReasoningEffort = "low"

    public struct Configuration: Sendable {
        public var endpoint: URL
        public var model: String
        public var name: String
        public var reasoningEffort: String?
        public var reasoningProfile: ReasoningEffortProfile?
        public var maxOutputTokens: Int
        public var timeout: TimeInterval
        public var sendsScreenshot: Bool
        public var coordinates: ModelCoordinates

        public init(
            baseURL: URL = URL(string: "https://api.openai.com/v1")!,
            model: String,
            name: String? = nil,
            reasoningEffort: String? = nil,
            reasoningProfile: ReasoningEffortProfile? = nil,
            maxOutputTokens: Int = 8192,
            timeout: TimeInterval = 90,
            sendsScreenshot: Bool = true,
            coordinates: ModelCoordinates = .points
        ) {
            self.endpoint = baseURL.appending(path: "responses")
            self.model = model
            self.name = name ?? "openai/\(model)"
            self.reasoningEffort = reasoningEffort
            self.reasoningProfile = reasoningProfile
            self.maxOutputTokens = maxOutputTokens
            self.timeout = timeout
            self.sendsScreenshot = sendsScreenshot
            self.coordinates = coordinates
        }
    }

    public let configuration: Configuration
    private let tokenProvider: @Sendable () async throws -> String
    private let session: URLSession

    public var name: String { configuration.name }

    /// Direct OpenAI API key initializer.
    public init(
        baseURL: URL = URL(string: "https://api.openai.com/v1")!,
        apiKey: String,
        model: String,
        name: String? = nil,
        reasoningEffort: String? = nil,
        reasoningProfile: ReasoningEffortProfile? = nil,
        timeout: TimeInterval = 90
    ) {
        self.init(
            Configuration(
                baseURL: baseURL,
                model: model,
                name: name,
                reasoningEffort: reasoningEffort,
                reasoningProfile: reasoningProfile,
                timeout: timeout
            ),
            tokenProvider: { apiKey }
        )
    }

    /// Dynamic token initializer (used by Sign in with ChatGPT OAuth for automatic token refresh).
    public init(_ configuration: Configuration, tokenProvider: @escaping @Sendable () async throws -> String) {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.timeoutIntervalForRequest = configuration.timeout
        sessionConfiguration.timeoutIntervalForResource = max(configuration.timeout * 2, 180)
        sessionConfiguration.waitsForConnectivity = false
        sessionConfiguration.httpMaximumConnectionsPerHost = 4
        self.init(configuration, tokenProvider: tokenProvider, session: URLSession(configuration: sessionConfiguration))
    }

    init(
        _ configuration: Configuration,
        tokenProvider: @escaping @Sendable () async throws -> String,
        session: URLSession
    ) {
        self.configuration = configuration
        self.tokenProvider = tokenProvider
        self.session = session
    }

    /// Pre-warms TCP and TLS to the endpoint's origin. Best-effort; errors are ignored.
    public func warmUp() async {
        guard var components = URLComponents(url: configuration.endpoint, resolvingAgainstBaseURL: false) else { return }
        components.path = "/"
        components.query = nil
        components.fragment = nil
        guard let origin = components.url else { return }
        var request = URLRequest(url: origin, timeoutInterval: 5)
        request.httpMethod = "HEAD"
        _ = try? await session.data(for: request)
    }

    public func actions(for request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> {
        let session = session
        let configuration = configuration
        let tokenProvider = tokenProvider
        let screen = (width: request.observation.width, height: request.observation.height)
        return AsyncThrowingStream { continuation in
            let task = Task {
                var tokenForRedaction = ""
                do {
                    let token = try await tokenProvider()
                    tokenForRedaction = token
                    let urlRequest = try makeURLRequest(for: request, bearerToken: token)
                    try await Self.stream(urlRequest, session: session) { event in
                        if case .action(let action) = event {
                            continuation.yield(.action(configuration.coordinates.toScreen(action, width: screen.width, height: screen.height)))
                        } else {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.describe(error, configuration: configuration, secret: tokenForRedaction))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Request

    func makeURLRequest(for request: ModelRequest, bearerToken: String) throws -> URLRequest {
        let promptMessages = ActionPrompt.messages(
            for: request,
            coordinates: configuration.coordinates,
            sendsScreenshot: configuration.sendsScreenshot
        )
        var inputItems: [JSONValue] = []
        inputItems.reserveCapacity(promptMessages.count)
        for message in promptMessages {
            switch message.role {
            case .user:
                var contentParts: [JSONValue] = [
                    ["type": "input_text", "text": .string(message.text)],
                ]
                if let jpeg = message.jpeg {
                    contentParts.append([
                        "type": "input_image",
                        "image_url": .string("data:image/jpeg;base64," + jpeg.base64EncodedString()),
                    ])
                }
                inputItems.append([
                    "role": "user",
                    "content": .array(contentParts),
                ])
            case .assistant:
                inputItems.append([
                    "role": "assistant",
                    "content": [
                        ["type": "output_text", "text": .string(message.text)],
                    ],
                ])
            }
        }

        var body: [String: JSONValue] = [
            "model": .string(configuration.model),
            "instructions": .string(ActionPrompt.system(
                coordinates: configuration.coordinates,
                includeScriptGuide: request.includeScriptGuide
            )),
            "input": .array(inputItems),
            "stream": true,
            "store": false,
            "max_output_tokens": .integer(configuration.maxOutputTokens),
        ]
        if let effort = ReasoningEffortProfile.sanitizeForRequest(
            configuration.reasoningEffort,
            channel: .openAI,
            modelID: configuration.model,
            explicitProfile: configuration.reasoningProfile
        ) {
            body["reasoning"] = ["effort": .string(effort)]
        }

        var urlRequest = URLRequest(url: configuration.endpoint, timeoutInterval: configuration.timeout)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        urlRequest.httpBody = try JSONEncoder().encode(JSONValue.object(body))
        return urlRequest
    }

    // MARK: - Response

    private static func stream(_ urlRequest: URLRequest, session: URLSession, emit: (ModelEvent) -> Void) async throws {
        let start = ContinuousClock.now
        let (bytes, response) = try await session.bytes(for: urlRequest)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw await ChatCompletionsActionModel.httpError(http, body: bytes)
        }
        var decoder = ServerSentEventDecoder()
        var reply = OpenAIResponsesReply()
        for try await byte in bytes {
            guard let payload = decoder.push(byte) else { continue }
            for action in try reply.receive(payload, at: .now - start) { emit(.action(action)) }
            if reply.isComplete { break }
        }
        try Task.checkCancellation()
        let (actions, timing) = try reply.finish(at: .now - start)
        for action in actions { emit(.action(action)) }
        emit(.finished(timing))
    }

    private static func describe(_ error: Error, configuration: Configuration, secret: String) -> Error {
        let described: ActionModelError
        switch error {
        case is CancellationError:
            return error
        case let error as ActionModelError:
            described = error
        case let error as URLError where error.code == .cancelled:
            return CancellationError()
        case let error as URLError where error.code == .timedOut:
            return ActionModelError.timedOut(seconds: configuration.timeout)
        case let error as URLError:
            described = .network(error.localizedDescription)
        default:
            described = .network((error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
        return redact(secret, in: described)
    }

    private static func redact(_ secret: String, in error: ActionModelError) -> ActionModelError {
        func scrub(_ text: String) -> String {
            guard !secret.isEmpty else { return text }
            guard secret.count >= 12 else { return text.replacingOccurrences(of: secret, with: "[key]") }
            return [secret, String(secret.prefix(8)), String(secret.suffix(4))].reduce(text) {
                $0.replacingOccurrences(of: $1, with: "[key]")
            }
        }
        switch error {
        case .rateLimited(let retryAfter, let message): return .rateLimited(retryAfter: retryAfter, message: scrub(message))
        case .http(let status, let message): return .http(status: status, message: scrub(message))
        case .network(let reason): return .network(scrub(reason))
        case .badReply(let reason): return .badReply(scrub(reason))
        case .timedOut: return error
        }
    }
}

/// Parses OpenAI Responses API SSE payloads into incremental `Action` lines and final timing.
struct OpenAIResponsesReply {
    private let decoder = JSONDecoder()
    private var parser = ActionLineParser()
    private var receivedPayload = false
    private var firstToken: Duration?
    private var firstAction: Duration?
    private var inputTokens = 0
    private var outputTokens = 0
    private var incompleteReason: String?
    private var answerStart = ""
    private(set) var isComplete = false

    mutating func receive(_ payload: String, at elapsed: Duration) throws -> [Action] {
        receivedPayload = true
        if payload.trimmingCharacters(in: .whitespaces) == "[DONE]" {
            isComplete = true
            return []
        }
        let event: Event
        do {
            event = try decoder.decode(Event.self, from: Data(payload.utf8))
        } catch {
            throw ActionModelError.badReply("the stream sent something that is not a responses event: \(payload.prefix(200))")
        }

        switch event.type {
        case "response.output_text.delta":
            let delta = event.delta ?? ""
            if firstToken == nil, !delta.isEmpty { firstToken = elapsed }
            if answerStart.count < 200 { answerStart += delta.prefix(200 - answerStart.count) }
            let actions = parser.feed(delta)
            if firstAction == nil, !actions.isEmpty { firstAction = elapsed }
            return actions

        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
            if firstToken == nil, let delta = event.delta, !delta.isEmpty { firstToken = elapsed }
            return []

        case "response.completed":
            if let usage = event.response?.usage {
                inputTokens = usage.inputTokens ?? inputTokens
                outputTokens = usage.outputTokens ?? outputTokens
            }
            isComplete = true
            return []

        case "response.incomplete":
            if let usage = event.response?.usage {
                inputTokens = usage.inputTokens ?? inputTokens
                outputTokens = usage.outputTokens ?? outputTokens
            }
            incompleteReason = event.response?.incompleteDetails?.reason ?? "max_output_tokens"
            isComplete = true
            return []

        case "response.failed":
            let message = event.response?.error?.message ?? event.error?.message ?? "response failed"
            let code = event.response?.error?.code ?? event.error?.code ?? ""
            if code == "rate_limit_exceeded" || code == "subscription_sharing_usage_limit_exceeded" {
                throw ActionModelError.rateLimited(retryAfter: nil, message: code.isEmpty ? message : "\(code): \(message)")
            }
            throw ActionModelError.badReply("the endpoint reported an error in the stream: \(message)")

        case "error":
            let message = event.error?.message ?? event.message ?? "stream error"
            let code = event.error?.code ?? event.code ?? ""
            if code == "rate_limit_exceeded" || code == "subscription_sharing_usage_limit_exceeded" {
                throw ActionModelError.rateLimited(retryAfter: nil, message: code.isEmpty ? message : "\(code): \(message)")
            }
            throw ActionModelError.badReply("the endpoint reported an error in the stream: \(message)")

        default:
            return []
        }
    }

    mutating func finish(at elapsed: Duration) throws -> (actions: [Action], timing: ModelTiming) {
        guard receivedPayload else {
            throw ActionModelError.badReply("the endpoint closed the stream without sending any data")
        }
        var actions: [Action] = []
        if incompleteReason == "max_output_tokens" {
            actions = parser.finish()
            if !actions.isEmpty, firstAction == nil { firstAction = elapsed }
            guard firstAction != nil else {
                throw ActionModelError.badReply("the token limit (max_output_tokens) ended the reply before any action")
            }
        } else {
            guard isComplete else {
                throw ActionModelError.badReply("the stream ended before the reply was complete")
            }
            actions = parser.finish()
            if !actions.isEmpty, firstAction == nil { firstAction = elapsed }
            guard firstAction != nil else {
                let answer = answerStart.trimmingCharacters(in: .whitespacesAndNewlines)
                throw ActionModelError.badReply(answer.isEmpty ? "the model's answer was empty" : "the model's answer held no action: \(answer)")
            }
        }
        let timing = ModelTiming(
            firstTokenMs: milliseconds(firstToken ?? elapsed),
            firstActionMs: milliseconds(firstAction ?? elapsed),
            totalMs: milliseconds(elapsed),
            promptTokens: inputTokens,
            completionTokens: outputTokens
        )
        return (actions, timing)
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private struct Event: Decodable {
        var type: String
        var delta: String?
        var message: String?
        var code: String?
        var error: APIError?
        var response: ResponseObject?
    }

    private struct APIError: Decodable {
        var code: String?
        var message: String?
    }

    private struct ResponseObject: Decodable {
        var usage: Usage?
        var error: APIError?
        var incompleteDetails: IncompleteDetails?

        enum CodingKeys: String, CodingKey {
            case usage, error
            case incompleteDetails = "incomplete_details"
        }
    }

    private struct IncompleteDetails: Decodable {
        var reason: String?
    }

    private struct Usage: Decodable {
        var inputTokens: Int?
        var outputTokens: Int?

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
        }
    }
}
