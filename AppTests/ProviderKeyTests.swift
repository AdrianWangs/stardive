import XCTest
@testable import Stardive

final class ProviderKeyTests: XCTestCase {
    func testKeyInput() {
        XCTAssertEqual(KeyProvider.cleaned("  example-key\n"), "example-key")
        for input in ["", " \n", "two words", "value\r\nHeader: other", "bad\u{0}key"] {
            XCTAssertNil(KeyProvider.cleaned(input))
        }
    }

    func testConnectionRequestsOnlySendTheKeyToItsProvider() {
        for (provider, endpoint) in [
            (KeyProvider.openRouter, "https://openrouter.ai/api/v1/key"),
            (.openAI, "https://api.openai.com/v1/models"),
            (.soniox, "https://api.soniox.com/v1/models")
        ] {
            let request = provider.request(key: "example-key")
            XCTAssertEqual(request.url?.absoluteString, endpoint)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer example-key")
        }
        let customReq = KeyProvider.openAI.request(key: "example-key", baseURLOverride: "https://gateway.example.com/v1/")
        XCTAssertEqual(customReq.url?.absoluteString, "https://gateway.example.com/v1/models")

        let geminiReq = KeyProvider.gemini.request(key: "AIza-example")
        XCTAssertEqual(geminiReq.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models?pageSize=5")
        XCTAssertEqual(geminiReq.value(forHTTPHeaderField: "x-goog-api-key"), "AIza-example")
        XCTAssertNil(geminiReq.value(forHTTPHeaderField: "Authorization"))
    }

    func testChecksRequireAnAuthenticatedProviderReply() {
        let router = Data(#"{"data":{"label":"example"}}"#.utf8)
        let openai = Data(#"{"data":[{"id":"gpt-6.1-terra"}]}"#.utf8)
        let speech = Data(#"{"models":[{"id":"stt"}]}"#.utf8)
        XCTAssertEqual(KeyProvider.openRouter.result(status: 200, data: router), .accepted)
        XCTAssertEqual(KeyProvider.openAI.result(status: 200, data: openai), .accepted)
        XCTAssertEqual(KeyProvider.gemini.result(status: 200, data: speech), .accepted)
        XCTAssertEqual(KeyProvider.soniox.result(status: 200, data: speech), .accepted)
        XCTAssertNotEqual(KeyProvider.openRouter.result(status: 200, data: speech), .accepted)
        XCTAssertNotEqual(KeyProvider.openAI.result(status: 200, data: router), .accepted)
        XCTAssertNotEqual(KeyProvider.gemini.result(status: 200, data: router), .accepted)
        XCTAssertNotEqual(KeyProvider.soniox.result(status: 200, data: router), .accepted)
        for provider in KeyProvider.allCases {
            XCTAssertNotEqual(provider.result(status: 200, data: Data("Login".utf8)), .accepted)
            for code in [301, 401, 403, 429, 500] {
                let result = provider.result(status: code, data: Data("sensitive response".utf8))
                XCTAssertNotEqual(result, .accepted)
                XCTAssertFalse(result.message.contains("sensitive"))
            }
        }
    }

    func testChatGPTAuthorizeURLUsesURNUUIDHostID() throws {
        XCTAssertEqual(ChatGPTAuth.normalizeHostID("12345678-1234-1234-1234-123456789abc"),
                       "urn:uuid:12345678-1234-1234-1234-123456789abc")
        XCTAssertEqual(ChatGPTAuth.normalizeHostID("urn:uuid:12345678-1234-1234-1234-123456789abc"),
                       "urn:uuid:12345678-1234-1234-1234-123456789abc")
        let url = try XCTUnwrap(ChatGPTAuth.buildAuthorizeURL(
            clientID: "dynamic_agent_client",
            hostID: "12345678-1234-1234-1234-123456789abc",
            redirectURI: "http://127.0.0.1:54321/auth/callback",
            state: "st",
            nonce: "nn",
            codeChallenge: "cc"
        ))
        XCTAssertTrue(url.absoluteString.contains("ext_agent_host_id=urn%3Auuid%3A12345678-1234-1234-1234-123456789abc"),
                      url.absoluteString)
        XCTAssertTrue(url.absoluteString.contains("agent_name_hint=Stardive"))
        XCTAssertTrue(url.absoluteString.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A54321%2Fauth%2Fcallback"))
    }

    func testChatGPTModelsParserSupportsVisibilityListAndStandardDataShapes() throws {
        let planJSON = Data(#"""
        {"models":[
          {"slug":"gpt-6.1-terra","display_name":"GPT-6.1 Terra","visibility":"list"},
          {"slug":"hidden-internal","display_name":"Hidden","visibility":"hide"},
          {"slug":"gpt-6-luna","display_name":"GPT-6 Luna","visibility":"list"}
        ]}
        """#.utf8)
        let parsed = try XCTUnwrap(ChatGPTAuth.parseModels(from: planJSON))
        XCTAssertEqual(parsed, [
            ChatGPTModel(id: "gpt-6.1-terra", name: "GPT-6.1 Terra"),
            ChatGPTModel(id: "gpt-6-luna", name: "GPT-6 Luna"),
        ])
        XCTAssertEqual(KeyProvider.openAI.result(status: 200, data: planJSON), .accepted)

        let dataJSON = Data(#"{"data":[{"id":"gpt-6-luna"}]}"#.utf8)
        XCTAssertEqual(ChatGPTAuth.parseModels(from: dataJSON), [ChatGPTModel(id: "gpt-6-luna", name: "gpt-6-luna")])
    }

    func testChatGPTModelsParserExtractsReasoningMetadataAndStaysCodableBackwardsCompatible() throws {
        let richJSON = Data(#"""
        {"models":[
          {
            "slug":"gpt-6.1-terra",
            "display_name":"GPT-6.1 Terra",
            "visibility":"list",
            "default_reasoning_level":"medium",
            "supported_reasoning_levels":[
              {"effort":"high","description":"Deep"},
              {"effort":"low","description":"Fast"},
              {"level":"medium","description":"Balanced"},
              {"id":"none","description":"Off"}
            ]
          },
          {
            "slug":"gpt-6.2-sol",
            "display_name":"GPT-6.2 Sol",
            "visibility":"list",
            "default_reasoning_effort":"high",
            "supported_efforts":["xhigh","low","high"]
          },
          {
            "slug":"gpt-4o",
            "display_name":"GPT-4o",
            "visibility":"list",
            "supported_reasoning_levels":[]
          }
        ]}
        """#.utf8)
        let parsed = try XCTUnwrap(ChatGPTAuth.parseModels(from: richJSON))
        XCTAssertEqual(parsed, [
            ChatGPTModel(
                id: "gpt-6.1-terra",
                name: "GPT-6.1 Terra",
                supportedReasoningLevels: ["none", "low", "medium", "high"],
                defaultReasoningLevel: "medium"
            ),
            ChatGPTModel(
                id: "gpt-6.2-sol",
                name: "GPT-6.2 Sol",
                supportedReasoningLevels: ["low", "high", "xhigh"],
                defaultReasoningLevel: "high"
            ),
            ChatGPTModel(
                id: "gpt-4o",
                name: "GPT-4o",
                supportedReasoningLevels: [],
                defaultReasoningLevel: nil
            ),
        ])

        // Previously persisted legacy JSON (without reasoning keys) still decodes cleanly.
        let legacyJSON = Data(#"[{"id":"gpt-6.1-terra","name":"GPT-6.1 Terra"}]"#.utf8)
        let decodedLegacy = try JSONDecoder().decode([ChatGPTModel].self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy, [ChatGPTModel(id: "gpt-6.1-terra", name: "GPT-6.1 Terra")])
        XCTAssertNil(decodedLegacy[0].supportedReasoningLevels)
        XCTAssertNil(decodedLegacy[0].defaultReasoningLevel)

        // Round-tripping new metadata preserves both fields.
        let roundTripped = try JSONDecoder().decode([ChatGPTModel].self, from: JSONEncoder().encode(parsed))
        XCTAssertEqual(roundTripped, parsed)
    }

    func testGemini400And403DiagnosticsAreClassifiedSafely() {
        let invalidKey = Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","details":[{"reason":"API_KEY_INVALID"}]}}"#.utf8)
        XCTAssertEqual(KeyProvider.gemini.result(status: 400, data: invalidKey), .invalidKeyFormat)

        let region = Data(#"{"error":{"code":400,"message":"User location is not supported for the API use."}}"#.utf8)
        XCTAssertEqual(KeyProvider.gemini.result(status: 400, data: region), .regionBlocked)

        let disabled = Data(#"{"error":{"code":403,"message":"Generative Language API has not been used in project 123","details":[{"reason":"SERVICE_DISABLED"}]}}"#.utf8)
        XCTAssertEqual(KeyProvider.gemini.result(status: 403, data: disabled), .serviceDisabled)

        XCTAssertEqual(KeyProvider.openAI.result(status: 404, data: Data()), .notFound)
        XCTAssertEqual(KeyProvider.gemini.result(status: 302, data: Data()), .redirected(302))
    }
}
