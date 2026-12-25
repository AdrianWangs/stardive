import XCTest
import StardiveProtocol
@testable import ActionModels

final class ActionPromptTests: XCTestCase {
    private let screen = Observation(
        jpeg: nil,
        width: 440,
        height: 956,
        elements: [
            ScreenElement(index: 1, kind: "Button", label: "Send", x: 320, y: 800, width: 60, height: 40),
        ],
        appBundleID: "com.apple.MobileSMS",
        keyboardVisible: false
    )

    func testEmptySessionMemoryAndPendingMessagesProduceIdenticalOutput() {
        let request = ModelRequest(instruction: "Go home", observation: Observation(jpeg: nil, width: 440, height: 956, elements: []))
        let expected = """
        Instruction: Go home
        Steps already taken: none
        Screen: 440x956 points
        Elements: none
        """
        XCTAssertEqual(ActionPrompt.userText(for: request), expected)
        XCTAssertFalse(ActionPrompt.userText(for: request).contains("Session memory:"))
        XCTAssertFalse(ActionPrompt.userText(for: request).contains("New user message(s) while working:"))

        let blankEntries = ModelRequest(
            instruction: "Go home",
            observation: Observation(jpeg: nil, width: 440, height: 956, elements: []),
            sessionMemory: ["", "   \n "],
            pendingUserMessages: ["", "\t"]
        )
        XCTAssertEqual(ActionPrompt.userText(for: blankEntries), expected)
    }

    func testSessionMemoryRendersBeforeInstruction() {
        let request = ModelRequest(
            instruction: "Send the price to Alice",
            observation: screen,
            sessionMemory: [
                "[Earlier] Opened Amazon, searched \"AirPods Pro\" -> Found $249",
                "Turn 2: Opened Messages -> Selected Alice",
            ]
        )
        XCTAssertEqual(ActionPrompt.userText(for: request), """
        Session memory:
        [Earlier] Opened Amazon, searched "AirPods Pro" -> Found $249
        Turn 2: Opened Messages -> Selected Alice
        Instruction: Send the price to Alice
        Steps already taken: none
        Screen: 440x956 points, app com.apple.MobileSMS
        Elements:
        1 Button "Send" at 350,820 [bottom right]
        """)
    }

    func testPendingUserMessagesRenderRightAfterInstruction() {
        let request = ModelRequest(
            instruction: "Reply to Alice",
            observation: screen,
            history: [CompletedStep(action: .type(text: "$249"))],
            pendingUserMessages: [
                "Actually mention plus tax",
                "And ask if she wants two",
            ]
        )
        XCTAssertEqual(ActionPrompt.userText(for: request), """
        Instruction: Reply to Alice
        New user message(s) while working:
        - Actually mention plus tax
        - And ask if she wants two
        Steps already taken:
        type "$249" -> ok
        Screen: 440x956 points, app com.apple.MobileSMS
        Elements:
        1 Button "Send" at 350,820 [bottom right]
        """)
    }

    func testSessionMemoryAndPendingUserMessagesTogetherPreserveSectionOrder() {
        let request = ModelRequest(
            instruction: "Reply with the price",
            observation: screen,
            history: [CompletedStep(action: .tap(element: 1), target: "Send")],
            sentenceUnfinished: false,
            sessionMemory: ["[Earlier] Checked AirPods Pro price -> $249"],
            pendingUserMessages: ["Wait, send to Bob instead"]
        )
        XCTAssertEqual(ActionPrompt.userText(for: request), """
        Session memory:
        [Earlier] Checked AirPods Pro price -> $249
        Instruction: Reply with the price
        New user message(s) while working:
        - Wait, send to Bob instead
        Steps already taken:
        tap 1 (Send) -> ok
        Screen: 440x956 points, app com.apple.MobileSMS
        Elements:
        1 Button "Send" at 350,820 [bottom right]
        """)
    }

    func testSystemPromptDocumentsSessionMemoryAndParallelMessages() {
        for coordinates in [ModelCoordinates.points, .normalized1000] {
            let system = ActionPrompt.system(coordinates: coordinates)
            XCTAssertTrue(system.contains("Session memory"), "Missing Session memory guidance for \(coordinates)")
            XCTAssertTrue(system.contains("New user message(s) while working"), "Missing parallel message guidance for \(coordinates)")
            XCTAssertTrue(system.contains("User profile & preferences"), "Missing user profile guidance for \(coordinates)")
            XCTAssertTrue(system.contains("NEVER refuse"), "Missing non-refusal authorization for \(coordinates)")
            XCTAssertTrue(system.contains("Face ID App Lock"), "Missing black-screen / Face ID lock guidance for \(coordinates)")
        }
    }

    func testUserContextRendersBeforeSessionMemoryAndInstruction() {
        let request = ModelRequest(
            instruction: "帮我点一份美团外卖",
            observation: screen,
            sessionMemory: ["Turn 1: Opened Meituan"],
            userContext: "常用地址：公司\n忌口：不吃香菜"
        )
        let rendered = ActionPrompt.userText(for: request)
        XCTAssertTrue(rendered.hasPrefix("User profile & preferences:\n常用地址：公司\n忌口：不吃香菜\nSession memory:\n"))

        let blankContext = ModelRequest(instruction: "Go home", observation: screen, userContext: "  \n ")
        XCTAssertFalse(ActionPrompt.userText(for: blankContext).contains("User profile & preferences:"))
    }

    func testCompressedHistorySummaryRendersBeforeStepsAlreadyTaken() {
        let request = ModelRequest(
            instruction: "继续结算",
            observation: screen,
            history: [CompletedStep(action: .tap(element: 1), target: "去结算")],
            compressedHistorySummary: "18 earlier steps (opened 美团; typed \"麻辣烫\")"
        )
        let rendered = ActionPrompt.userText(for: request)
        XCTAssertTrue(rendered.contains("Earlier in this task (auto-compressed): 18 earlier steps (opened 美团; typed \"麻辣烫\")\nSteps already taken:"))
    }

    func testTapTextActionLineParsingAndElementListTrimming() {
        XCTAssertEqual(ActionLine.parse(#"tap_text "外卖""#), .tapText(label: "外卖"))
        XCTAssertEqual(ActionLine.parse(#"tap-text "搜索""#), .tapText(label: "搜索"))
        XCTAssertEqual(ActionLine.format(.tapText(label: "外卖")), #"tap_text "外卖""#)
        XCTAssertEqual(ActionLine.parse(#"scroll_to_text "招牌麻辣烫""#), .scrollToText(label: "招牌麻辣烫"))
        XCTAssertEqual(ActionLine.format(.scrollToText(label: "招牌麻辣烫")), #"scroll_to_text "招牌麻辣烫""#)
        XCTAssertEqual(ActionLine.parse("clear_text"), .clearText)
        XCTAssertEqual(ActionLine.format(.clearText), "clear_text")
        XCTAssertEqual(ActionLine.parse(#"open_url "weixin://""#), .openURL(url: "weixin://"))
        XCTAssertEqual(ActionLine.format(.openURL(url: "weixin://")), #"open_url "weixin://""#)
        XCTAssertEqual(ActionLine.parse("double_tap 5"), .doubleTap(element: 5))
        XCTAssertEqual(ActionLine.format(.doubleTap(element: 5)), "double_tap 5")
        XCTAssertEqual(ActionLine.parse("long_press 7"), .longPress(element: 7))
        XCTAssertEqual(ActionLine.format(.longPress(element: 7)), "long_press 7")

        let system = ActionPrompt.system()
        XCTAssertTrue(system.contains("tap_text"))
        XCTAssertTrue(system.contains("clear_text"))
        XCTAssertTrue(system.contains("open_url"))
        XCTAssertTrue(system.contains("double_tap"))
        XCTAssertTrue(system.contains("long_press"))
        XCTAssertTrue(system.contains("load_script_guide"))
        // Heavy scripting DSL & skill syntax must stay out of the base prompt until loaded on demand.
        XCTAssertFalse(system.contains("script {"))
        XCTAssertFalse(system.contains("if_exists"))
        XCTAssertFalse(system.contains("save_skill"))
        XCTAssertFalse(system.contains("scroll_to_text"))

        let withScriptGuide = ActionPrompt.system(includeScriptGuide: true)
        XCTAssertTrue(withScriptGuide.contains("script {"))
        XCTAssertTrue(withScriptGuide.contains("if_exists"))
        XCTAssertTrue(withScriptGuide.contains("scroll_to_text"))
        XCTAssertTrue(withScriptGuide.contains("save_skill"))
        XCTAssertTrue(withScriptGuide.contains("note \"<fact>\""))

        XCTAssertEqual(ActionLine.parse("load_script_guide"), .loadScriptGuide)
        XCTAssertEqual(ActionLine.parse("load_script"), .loadScriptGuide)
        XCTAssertEqual(ActionLine.format(.loadScriptGuide), "load_script_guide")

        let textOnlyReq = ModelRequest(instruction: "点外卖", observation: screen, textOnlyMode: true)
        XCTAssertTrue(ActionPrompt.userText(for: textOnlyReq).contains(", no screenshot"))

        // Build 120 elements (20 buttons + 100 StaticText) -> trims to 90 preserving all buttons and original indices.
        var elements: [ScreenElement] = []
        for i in 1...120 {
            let isButton = i % 6 == 0
            elements.append(ScreenElement(
                index: i,
                kind: isButton ? "Button" : "StaticText",
                label: isButton ? "按钮\(i)" : "文本\(i)",
                x: 20, y: Double(i * 5), width: 100, height: 20
            ))
        }
        let selected = ActionPrompt.selectElements(from: elements, limit: 90)
        XCTAssertEqual(selected.count, 90)
        // Every button (including index 120!) is preserved with its original 1-based index.
        let buttonIndices = Set(selected.filter { $0.kind == "Button" }.map(\.index))
        XCTAssertTrue(buttonIndices.contains(120))
        XCTAssertEqual(buttonIndices.count, 20)
    }

    func testClosedLoopMetaActionsAndPromptSections() {
        XCTAssertEqual(
            ActionLine.parse(#"plan "1.搜3家店 | 2.记价格 | 3.加购""#),
            .plan(steps: "1.搜3家店 | 2.记价格 | 3.加购")
        )
        XCTAssertEqual(
            ActionLine.format(.plan(steps: "1.搜3家店 | 2.记价格")),
            #"plan "1.搜3家店 | 2.记价格""#
        )
        XCTAssertEqual(
            ActionLine.parse(#"note "A店: ¥28, 免配送费""#),
            .note(text: "A店: ¥28, 免配送费")
        )
        XCTAssertEqual(
            ActionLine.parse(#"need_help "请完成图形验证码""#),
            .needHelp(reason: "请完成图形验证码")
        )

        var parser = ActionLineParser()
        let streamed = parser.feed("plan \"1.A, 2.B; 3.C\"\nnote \"Shop 1: ¥20, tap 3\"\nneed_help \"Face ID\"\n") + parser.finish()
        XCTAssertEqual(streamed, [
            .plan(steps: "1.A, 2.B; 3.C"),
            .note(text: "Shop 1: ¥20, tap 3"),
            .needHelp(reason: "Face ID"),
        ])

        let request = ModelRequest(
            instruction: "对比价格",
            observation: screen,
            activePlan: "1.看A店 | 2.看B店",
            scratchpad: ["A店 ¥28", "B店 ¥24"],
            recoveryHint: "last 2 actions did not change the screen"
        )
        let rendered = ActionPrompt.userText(for: request)
        XCTAssertTrue(rendered.contains("Current plan: 1.看A店 | 2.看B店\n"))
        XCTAssertTrue(rendered.contains("Scratchpad notes:\n- A店 ¥28\n- B店 ¥24\n"))
        XCTAssertTrue(rendered.contains("Notice: last 2 actions did not change the screen\n"))
    }

    func testMultiLineScriptBlockParsingAndRoundTrip() {
        let block = """
        plan "1.去弹窗 | 2.采集三页"
        script {
          if_exists "跳过" {
            tap_text "跳过"
          }
          repeat 3 {
            collect "shop"
            swipe up
          }
        }
        done "采集完毕"
        """
        var parser = ActionLineParser()
        var parsed: [Action] = []
        for ch in block {
            parsed += parser.feed(String(ch))
        }
        parsed += parser.finish()
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0], .plan(steps: "1.去弹窗 | 2.采集三页"))
        if case .runScript(let body) = parsed[1] {
            XCTAssertTrue(body.contains("if_exists \"跳过\""))
            XCTAssertTrue(body.contains("repeat 3"))
            XCTAssertTrue(body.contains("collect \"shop\""))
            let formatted = ActionLine.format(.runScript(body))
            XCTAssertEqual(ActionLine.parse(formatted), .runScript(body))
        } else {
            XCTFail("expected .runScript, got \(parsed[1])")
        }
        XCTAssertEqual(parsed[2], .done(summary: "采集完毕"))
    }

    func testSaveSkillParsingAndRoundTrip() {
        let action = ActionLine.parse("save_skill \"每日签到\" \"每日签到|帮我签到\"")
        XCTAssertEqual(action, .saveSkill(name: "每日签到", triggers: ["每日签到", "帮我签到"]))
        XCTAssertEqual(ActionLine.format(.saveSkill(name: "每日签到", triggers: ["每日签到", "帮我签到"])), "save_skill \"每日签到\" \"每日签到|帮我签到\"")
        XCTAssertEqual(ActionLine.parse("save_skill \"瑞幸拿铁\""), .saveSkill(name: "瑞幸拿铁", triggers: ["瑞幸拿铁"]))
    }

    func testBasePromptIncludesNoteAndSelectElementsPreservesBottomFooter() {
        let base = ActionPrompt.system()
        XCTAssertTrue(base.contains("note \"<fact>\""))
        XCTAssertTrue(base.contains("STOP scrolling"))
        XCTAssertTrue(base.contains("Voice-transcript tolerance"))

        var dense: [ScreenElement] = []
        for i in 1...199 {
            let isButton = i <= 140
            dense.append(ScreenElement(
                index: i,
                kind: isButton ? "Button" : "StaticText",
                label: isButton ? "再来一单\(i)" : "订单明细\(i)",
                x: 16, y: Double(i * 4), width: 300, height: 24
            ))
        }
        dense.append(ScreenElement(index: 200, kind: "StaticText", label: "没有更多订单了", x: 100, y: 830, width: 200, height: 20))
        let selected = ActionPrompt.selectElements(from: dense, limit: 160)
        XCTAssertEqual(selected.count, 160)
        XCTAssertTrue(selected.contains(where: { $0.index == 200 && $0.label == "没有更多订单了" }))
    }

    func testMultiTurnMessagesPreserveWarmTextAndHotImagesAndModelContextBudgets() {
        let img2 = Data([0xFF, 0xD8, 0x02, 0xFF, 0xD9])
        let img3 = Data([0xFF, 0xD8, 0x03, 0xFF, 0xD9])
        let request = ModelRequest(
            instruction: "汇总美团最近一个月的饮品订单",
            observation: Observation(
                jpeg: img3,
                width: 402,
                height: 874,
                elements: [
                    ScreenElement(index: 1, kind: "StaticText", label: "霸王茶姬 伯牙绝弦", x: 16, y: 200, width: 300, height: 30),
                    ScreenElement(index: 2, kind: "StaticText", label: "没有更多订单了", x: 120, y: 800, width: 160, height: 24),
                ],
                appBundleID: "com.meituan.imeituan"
            ),
            userContext: "记录到苹果备忘录",
            scratchpad: ["12-22 瑞幸生椰拿铁"],
            conversationTurns: [
                ConversationTurn(
                    turnIndex: 1,
                    appBundleID: "com.meituan.imeituan",
                    screenWidth: 402,
                    screenHeight: 874,
                    screenSummary: "瑞幸咖啡 生椰拿铁 12-22 ¥16 | 喜茶 多肉葡萄 12-19 ¥19",
                    jpeg: nil,
                    assistantActions: [.note(text: "12-22 瑞幸生椰拿铁"), .swipe(.up)],
                    outcomes: [CompletedStep(action: .note(text: "12-22 瑞幸生椰拿铁")), CompletedStep(action: .swipe(.up))]
                ),
                ConversationTurn(
                    turnIndex: 2,
                    appBundleID: "com.meituan.imeituan",
                    screenWidth: 402,
                    screenHeight: 874,
                    screenSummary: "霸王茶姬 伯牙绝弦 12-15 ¥18 | 没有更多订单了",
                    jpeg: img2,
                    assistantActions: [.swipe(.up)],
                    outcomes: [CompletedStep(action: .swipe(.up), outcome: "swipe sent, screen content unchanged (possible end of list)")]
                ),
            ],
            compactedContextSummary: "[Turns 0] opened 美团"
        )

        let msgs = ActionPrompt.messages(for: request, coordinates: .points, sendsScreenshot: true)
        XCTAssertEqual(msgs.map(\.role), [.user, .assistant, .user, .assistant, .user])
        XCTAssertTrue(msgs[0].text.contains("User profile & preferences:\n记录到苹果备忘录"))
        XCTAssertTrue(msgs[0].text.contains("Earlier compacted task context:\n[Turns 0] opened 美团"))
        XCTAssertTrue(msgs[0].text.contains("瑞幸咖啡 生椰拿铁"))
        XCTAssertNil(msgs[0].jpeg, "Warm turn 1 has its JPEG stripped")
        XCTAssertEqual(msgs[1].text, "note \"12-22 瑞幸生椰拿铁\"\nswipe up")
        XCTAssertEqual(msgs[2].jpeg, img2, "Hot turn 2 keeps its JPEG")
        XCTAssertEqual(msgs[3].text, "swipe up")
        XCTAssertTrue(msgs[4].text.contains("swipe up -> swipe sent, screen content unchanged"))
        XCTAssertTrue(msgs[4].text.contains("Scratchpad notes:\n- 12-22 瑞幸生椰拿铁"))
        XCTAssertEqual(msgs[4].jpeg, img3, "Current turn keeps its JPEG")

        // Model context budget resolution
        XCTAssertEqual(ModelContextBudget.defaultContextTokens(forModelID: "gemini-4-neon"), 1_000_000)
        XCTAssertEqual(ModelContextBudget.defaultContextTokens(forModelID: "openai/gpt-6.1-terra"), 1_000_000)
        XCTAssertEqual(ModelContextBudget.defaultContextTokens(forModelID: "gpt-5.4-mini"), 1_000_000)
        XCTAssertEqual(ModelContextBudget.defaultContextTokens(forModelID: "gpt-5"), 272_000)
        XCTAssertEqual(ModelContextBudget.defaultContextTokens(forModelID: "anthropic/claude-sonnet-4.6"), 200_000)
        XCTAssertEqual(ModelContextBudget.defaultContextTokens(forModelID: "deepseek/deepseek-v4.1-flash-1214"), 128_000)
        XCTAssertEqual(ModelContextBudget.effectiveBudgetTokens(requested: 272_000, modelID: "gemini-4-neon"), 272_000)
        XCTAssertEqual(ModelContextBudget.effectiveBudgetTokens(requested: 1_000_000, modelID: "gpt-5"), 1_000_000)
        XCTAssertEqual(ModelContextBudget.effectiveBudgetTokens(requested: 0, modelID: "gpt-5"), 272_000)
    }
}
