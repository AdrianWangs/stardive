import XCTest
import StardiveProtocol
@testable import ActionModels

final class OpenAIResponsesActionModelTests: XCTestCase {
    private let key = "sk-proj-test-0123456789abcdef"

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

    func testResponsesRequestShapeUsesStoreFalseAndInputImage() throws {
        let model = OpenAIResponsesActionModel(
            .init(model: "gpt-6.1-terra", reasoningEffort: "low"),
            tokenProvider: { self.key },
            session: StubURLProtocol.session()
        )
        let req = try model.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen), bearerToken: key)
        XCTAssertEqual(req.url?.absoluteString, "https://api.openai.com/v1/responses")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer \(key)")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Accept"), "text/event-stream")

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gpt-6.1-terra")
        XCTAssertEqual(json["stream"] as? Bool, true)
        XCTAssertEqual(json["store"] as? Bool, false)
        XCTAssertEqual(json["max_output_tokens"] as? Int, 8192)
        XCTAssertEqual((json["reasoning"] as? [String: Any])?["effort"] as? String, "low")
        XCTAssertEqual(json["instructions"] as? String, ActionPrompt.system(coordinates: .points))

        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        let content = try XCTUnwrap(input.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 2)
        XCTAssertEqual(content[0]["type"] as? String, "input_text")
        XCTAssertEqual(content[1]["type"] as? String, "input_image")
        XCTAssertEqual(content[1]["image_url"] as? String, "data:image/jpeg;base64,/9j/2Q==")
    }

    func testResponsesMultiTurnSerializesAlternatingUserAndAssistantOutputText() throws {
        let model = OpenAIResponsesActionModel(
            .init(model: "gpt-6.1-terra", reasoningEffort: "low"),
            tokenProvider: { self.key },
            session: StubURLProtocol.session()
        )
        let req = try model.makeURLRequest(
            for: ModelRequest(
                instruction: "汇总订单",
                observation: screen,
                conversationTurns: [
                    ConversationTurn(
                        turnIndex: 1,
                        appBundleID: "com.meituan.imeituan",
                        screenWidth: 402,
                        screenHeight: 874,
                        screenSummary: "瑞幸生椰拿铁",
                        jpeg: Data([0xFF, 0xD8, 0x05, 0xFF, 0xD9]),
                        assistantActions: [.swipe(.up)],
                        outcomes: [CompletedStep(action: .swipe(.up))]
                    ),
                ]
            ),
            bearerToken: key
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any])
        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        XCTAssertEqual(input.count, 3)
        XCTAssertEqual(input.map { $0["role"] as? String }, ["user", "assistant", "user"])
        let assistantContent = try XCTUnwrap(input[1]["content"] as? [[String: Any]])
        XCTAssertEqual(assistantContent.first?["type"] as? String, "output_text")
        XCTAssertEqual(assistantContent.first?["text"] as? String, "swipe up")
        let turn1Content = try XCTUnwrap(input[0]["content"] as? [[String: Any]])
        XCTAssertEqual(turn1Content.count, 2)
        XCTAssertEqual(turn1Content[1]["type"] as? String, "input_image")
    }

    func testStreamsActionsFromResponsesSSEAndCapturesUsage() async throws {
        StubURLProtocol.script(.init(chunks: [
            RecordedStreamTests.stream([
                #"{"type":"response.created","response":{"id":"resp_1"}}"#,
                #"{"type":"response.reasoning_summary_text.delta","delta":"thinking"}"#,
                #"{"type":"response.output_text.delta","delta":"tap 1\n"}"#,
            ]),
            RecordedStreamTests.stream([
                #"{"type":"response.output_text.delta","delta":"done 已发送\n"}"#,
                #"{"type":"response.completed","response":{"status":"completed","usage":{"input_tokens":512,"output_tokens":24}}}"#,
            ]),
        ]))
        let model = OpenAIResponsesActionModel(
            .init(model: "gpt-6.1-terra"),
            tokenProvider: { self.key },
            session: StubURLProtocol.session()
        )
        var events: [ModelEvent] = []
        for try await event in model.actions(for: ModelRequest(instruction: "点发送", observation: screen)) {
            events.append(event)
        }
        XCTAssertEqual(RecordedStreamTests.actions(in: events), [.tap(element: 1), .done(summary: "已发送")])
        let timing = try XCTUnwrap(RecordedStreamTests.timing(in: events))
        XCTAssertEqual(timing.promptTokens, 512)
        XCTAssertEqual(timing.completionTokens, 24)
    }

    func testSubscriptionUsageLimitReturnsRateLimitedError() async {
        StubURLProtocol.script(.init(status: 429, chunks: [
            Data(#"{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"ChatGPT plan limit reached"}}"#.utf8),
        ]))
        let model = OpenAIResponsesActionModel(
            .init(model: "gpt-6.1-terra"),
            tokenProvider: { self.key },
            session: StubURLProtocol.session()
        )
        do {
            for try await _ in model.actions(for: ModelRequest(instruction: "点发送", observation: screen)) {}
            XCTFail("Expected rateLimited error")
        } catch let error as ActionModelError {
            guard case .rateLimited(_, let message) = error else {
                return XCTFail("Expected rateLimited, got \(error)")
            }
            XCTAssertTrue(message.contains("ChatGPT plan limit reached"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testOpenAIChatCompletionsPresetUsesOfficialParameters() throws {
        let model = ChatCompletionsActionModel.openAIModel(id: "gpt-6-luna", apiKey: key, effort: "low")
        let req = try model.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen))
        XCTAssertEqual(req.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gpt-6-luna")
        XCTAssertEqual(json["max_completion_tokens"] as? Int, 8192)
        XCTAssertNil(json["max_tokens"])
        XCTAssertEqual(json["reasoning_effort"] as? String, "low")
    }

    func testGeminiDirectPresetUsesNormalized1000AndClampsUnsupportedEfforts() throws {
        let g4 = ChatCompletionsActionModel.geminiModel(id: "gemini-4-hydrogen", apiKey: key, effort: "minimal")
        XCTAssertEqual(g4.configuration.coordinates, .normalized1000)
        let req4 = try g4.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen))
        XCTAssertEqual(req4.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
        let json4 = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req4.httpBody)) as? [String: Any])
        XCTAssertEqual(json4["reasoning_effort"] as? String, "low")

        let g38Minimal = ChatCompletionsActionModel.geminiModel(id: "gemini-3.8-flash", apiKey: key, effort: "minimal")
        let req38Minimal = try g38Minimal.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen))
        let json38Minimal = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req38Minimal.httpBody)) as? [String: Any])
        XCTAssertEqual(json38Minimal["reasoning_effort"] as? String, "low")

        let gHeliumMinimal = ChatCompletionsActionModel.geminiModel(id: "gemini-helium", apiKey: key, effort: "minimal")
        let reqHelium = try gHeliumMinimal.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen))
        let jsonHelium = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(reqHelium.httpBody)) as? [String: Any])
        XCTAssertEqual(jsonHelium["reasoning_effort"] as? String, "minimal")

        let g4CarbonXHigh = ChatCompletionsActionModel.geminiModel(id: "gemini-4-carbon", apiKey: key, effort: "xhigh")
        let reqCarbon = try g4CarbonXHigh.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen))
        let jsonCarbon = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(reqCarbon.httpBody)) as? [String: Any])
        XCTAssertEqual(jsonCarbon["reasoning_effort"] as? String, "high")

        let g4Low = ChatCompletionsActionModel.geminiModel(id: "gemini-4-hydrogen", apiKey: key, effort: ChatCompletionsActionModel.defaultFastReasoningEffort)
        let req4Low = try g4Low.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen))
        let json4Low = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req4Low.httpBody)) as? [String: Any])
        XCTAssertEqual(json4Low["reasoning_effort"] as? String, "low")

        let g4Auto = ChatCompletionsActionModel.geminiModel(id: "gemini-4-neon", apiKey: key, effort: "auto")
        let req4Auto = try g4Auto.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen))
        let json4Auto = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req4Auto.httpBody)) as? [String: Any])
        XCTAssertNil(json4Auto["reasoning_effort"])

        let g20 = ChatCompletionsActionModel.geminiModel(id: "gemini-2.0-flash", apiKey: key, effort: "low")
        let req20 = try g20.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen))
        let json20 = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(req20.httpBody)) as? [String: Any])
        XCTAssertNil(json20["reasoning_effort"])
    }

    func testDefaultFastReasoningEffortAndNonReasoningModelGuards() throws {
        XCTAssertEqual(OpenAIResponsesActionModel.defaultFastReasoningEffort, "low")
        XCTAssertEqual(ChatCompletionsActionModel.defaultFastReasoningEffort, "low")
        XCTAssertEqual(OpenAIActionPreset.gpt61Terra.defaultReasoningEffort, "low")
        XCTAssertNil(OpenAIActionPreset.gpt4o.defaultReasoningEffort)
        XCTAssertEqual(GeminiActionPreset.gemini4Hydrogen.defaultReasoningEffort, "low")

        let responsesAuto = OpenAIResponsesActionModel(apiKey: key, model: "gpt-6.1-terra", reasoningEffort: "auto")
        let responsesAutoReq = try responsesAuto.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen), bearerToken: key)
        let responsesAutoJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(responsesAutoReq.httpBody)) as? [String: Any])
        XCTAssertNil(responsesAutoJSON["reasoning"])

        let responsesGpt4o = OpenAIResponsesActionModel(apiKey: key, model: "gpt-4o", reasoningEffort: "low")
        let responsesGpt4oReq = try responsesGpt4o.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen), bearerToken: key)
        let responsesGpt4oJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(responsesGpt4oReq.httpBody)) as? [String: Any])
        XCTAssertNil(responsesGpt4oJSON["reasoning"])

        let chatGpt4o = ChatCompletionsActionModel.openAIModel(id: "gpt-4o", apiKey: key, effort: "low")
        let chatGpt4oReq = try chatGpt4o.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen))
        let chatGpt4oJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(chatGpt4oReq.httpBody)) as? [String: Any])
        XCTAssertNil(chatGpt4oJSON["reasoning_effort"])

        let chatAuto = ChatCompletionsActionModel.openAIModel(id: "gpt-6-luna", apiKey: key, effort: "auto")
        let chatAutoReq = try chatAuto.makeURLRequest(for: ModelRequest(instruction: "点发送", observation: screen))
        let chatAutoJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(chatAutoReq.httpBody)) as? [String: Any])
        XCTAssertNil(chatAutoJSON["reasoning_effort"])
    }
}
