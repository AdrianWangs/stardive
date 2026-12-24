import XCTest
import StardiveProtocol
@testable import ActionModels

final class ActionLineTests: XCTestCase {
    func testCanonicalGrammar() {
        let cases: [(String, Action)] = [
            ("tap 12", .tap(element: 12)),
            ("tap_xy 376 870", .tapPoint(x: 376, y: 870)),
            ("tap_xy 12.5 -3", .tapPoint(x: 12.5, y: -3)),
            (#"type "hello world""#, .type(text: "hello world")),
            ("enter", .enter),
            ("swipe up", .swipe(.up)),
            ("swipe left", .swipe(.left)),
            ("home", .home),
            (#"open "Calculator""#, .open(app: "Calculator")),
            ("wait 2", .wait(seconds: 2)),
            ("wait 0.5", .wait(seconds: 0.5)),
            (#"confirm "Send the message to Sam""#, .confirm(what: "Send the message to Sam")),
            (#"say "It is 56""#, .say(text: "It is 56")),
            (#"done "Calculated 7 x 8""#, .done(summary: "Calculated 7 x 8")),
            ("done", .done(summary: "")),
        ]
        for (line, action) in cases {
            XCTAssertEqual(ActionLine.parse(line), action, line)
        }
    }

    func testBulletsNumberingAndMarkdown() {
        let cases: [(String, Action)] = [
            ("- tap 12", .tap(element: 12)),
            ("* tap 12", .tap(element: 12)),
            ("• tap 12", .tap(element: 12)),
            ("1. tap 12", .tap(element: 12)),
            ("2) tap 12", .tap(element: 12)),
            ("(3) tap 12", .tap(element: 12)),
            ("Step 4: tap 12", .tap(element: 12)),
            ("  - 5. `tap 12`", .tap(element: 12)),
            ("**tap 12**", .tap(element: 12)),
            ("`home`", .home),
            ("> enter", .enter),
            ("TAP 12", .tap(element: 12)),
            ("Swipe Down", .swipe(.down)),
        ]
        for (line, action) in cases {
            XCTAssertEqual(ActionLine.parse(line), action, line)
        }
    }

    func testTapVariants() {
        let cases: [(String, Action)] = [
            ("tap #12", .tap(element: 12)),
            ("tap [12]", .tap(element: 12)),
            ("tap(12)", .tap(element: 12)),
            ("tap <12>", .tap(element: 12)),
            ("tap: 12", .tap(element: 12)),
            ("tap 12.", .tap(element: 12)),
            ("tap 12 (the 7 key)", .tap(element: 12)),
            ("tap 12 - seven", .tap(element: 12)),
            ("tap 12 # Seven", .tap(element: 12)),
            (#"tap 12 "7""#, .tap(element: 12)),
            ("tap 376, 870", .tapPoint(x: 376, y: 870)),
            ("tap_xy 376, 870", .tapPoint(x: 376, y: 870)),
            ("tap_xy 376,870", .tapPoint(x: 376, y: 870)),
            ("tap_xy(376, 870)", .tapPoint(x: 376, y: 870)),
            ("tap_xy (376, 870).", .tapPoint(x: 376, y: 870)),
            ("tap_xy [376, 870]", .tapPoint(x: 376, y: 870)),
            ("tap_xy x=376 y=870", .tapPoint(x: 376, y: 870)),
            ("tap_xy x: 376, y: 870", .tapPoint(x: 376, y: 870)),
            ("tap_xy 376 870 (equals)", .tapPoint(x: 376, y: 870)),
            ("tap-xy 376 870", .tapPoint(x: 376, y: 870)),
            ("TAP_XY 376 870", .tapPoint(x: 376, y: 870)),
        ]
        for (line, action) in cases {
            XCTAssertEqual(ActionLine.parse(line), action, line)
        }
    }

    func testQuotes() {
        let cases: [(String, Action)] = [
            ("type 'hello'", .type(text: "hello")),
            ("type “hello”", .type(text: "hello")),
            ("type ‘hello’", .type(text: "hello")),
            ("type “hello\"", .type(text: "hello")),
            (#"type "say \"hi\" now""#, .type(text: #"say "hi" now"#)),
            (#"type "back\\slash""#, .type(text: #"back\slash"#)),
            (#"type "two\nlines""#, .type(text: "two\nlines")),
            (#"type "C:\temp""#, .type(text: #"C:\temp"#)),
            (#"say "The film "Dune" is on""#, .say(text: #"The film "Dune" is on"#)),
            ("say 'It's 56'", .say(text: "It's 56")),
            ("say ‘It’s 56’", .say(text: "It’s 56")),
            (#"type "she said 'no'""#, .type(text: "she said 'no'")),
            (#"type """#, .type(text: "")),
            (#"type "  spaced  ""#, .type(text: "  spaced  ")),
            (#"type "unterminated"#, .type(text: "unterminated")),
            (#"type("in parens")"#, .type(text: "in parens")),
            (#"type: "after colon""#, .type(text: "after colon")),
            (#"type "hello"."#, .type(text: "hello")),
            (#"type "a (b)""#, .type(text: "a (b)")),
            (#"open "Safari"."#, .open(app: "Safari")),
            (#"confirm """#, .confirm(what: "")),
        ]
        for (line, action) in cases {
            XCTAssertEqual(ActionLine.parse(line), action, line)
        }
    }

    func testBareTextArguments() {
        let cases: [(String, Action)] = [
            ("open Safari", .open(app: "Safari")),
            ("open Safari.", .open(app: "Safari")),
            ("say It is 56.", .say(text: "It is 56")),
            ("done.", .done(summary: "")),
            ("Done!", .done(summary: "")),
            ("done: Calculated", .done(summary: "Calculated")),
            ("confirm", .confirm(what: "")),
            ("confirm Pay 5 dollars", .confirm(what: "Pay 5 dollars")),
            ("wait", .wait(seconds: 1)),
            ("wait 2s", .wait(seconds: 2)),
            ("wait 1.5 seconds.", .wait(seconds: 1.5)),
            ("swipe 'up'", .swipe(.up)),
            ("swipe(up)", .swipe(.up)),
            ("home.", .home),
            ("enter()", .enter),
        ]
        for (line, action) in cases {
            XCTAssertEqual(ActionLine.parse(line), action, line)
        }
    }

    func testLinesThatAreNotActions() {
        let lines = [
            "", "   ", "```", "```text", "Here are the actions:", "Sure!", "<think>",
            "tap 12 would be the 7 key", "tap the 7 key", "Type the number", "type hello",
            "Enter the number", "home screen", "tap 0", "tap", "tap_xy 376", "swipe sideways",
            "swipe up to see more", "wait for the page", "open", "say", "tapped 12", "tap12",
            "12", "7 times 8 is 56", "Thinking: tap 12",
        ]
        for line in lines {
            XCTAssertNil(ActionLine.parse(line), line)
        }
    }

    func testFormatIsCanonicalAndRoundTrips() {
        let actions: [Action] = [
            .tap(element: 3), .tapPoint(x: 376, y: 870), .tapPoint(x: 10.5, y: -2), .type(text: #"a "quoted" \ line"# + "\nnext"),
            .enter, .swipe(.right), .home, .open(app: "Calculator"), .wait(seconds: 1.5),
            .confirm(what: "Delete the alarm"), .say(text: "It's 56"), .done(summary: "Done it"), .done(summary: ""),
        ]
        XCTAssertEqual(ActionLine.format(.tapPoint(x: 376, y: 870)), "tap_xy 376 870")
        XCTAssertEqual(ActionLine.format(.type(text: #"say "hi""#)), #"type "say \"hi\"""#)
        XCTAssertEqual(ActionLine.format(.done(summary: "")), "done")
        for action in actions {
            XCTAssertEqual(ActionLine.parse(ActionLine.format(action)), action, ActionLine.format(action))
        }
    }

    func testCrossModelKwargsAliasesAndJSONActions() {
        let cases: [(String, Action)] = [
            ("tap(element=5)", .tap(element: 5)),
            ("tap(index: 12)", .tap(element: 12)),
            ("click 5", .tap(element: 5)),
            ("press(7)", .tap(element: 7)),
            ("click_xy(120, 340)", .tapPoint(x: 120, y: 340)),
            (#"tap_text(label="外卖")"#, .tapText(label: "外卖")),
            (#"click_text "搜索""#, .tapText(label: "搜索")),
            (#"type(text="麻辣烫")"#, .type(text: "麻辣烫")),
            (#"input "你好""#, .type(text: "你好")),
            (#"input_text(value="牛肉面")"#, .type(text: "牛肉面")),
            (#"open(app="美团")"#, .open(app: "美团")),
            (#"launch "微信""#, .open(app: "微信")),
            (#"open_url(url="weixin://")"#, .openURL(url: "weixin://")),
            ("submit", .enter),
            ("return", .enter),
            ("press_enter", .enter),
            ("go_home", .home),
            ("swipe(direction=\"up\")", .swipe(.up)),
            ("scroll down", .swipe(.up)),
            ("scroll up", .swipe(.down)),
            ("go_back", .swipe(.right)),
            ("wait(seconds=2)", .wait(seconds: 2)),
            (#"say(text="好了")"#, .say(text: "好了")),
            (#"done(summary="完成")"#, .done(summary: "完成")),
            (#"{"action":"tap","element":5}"#, .tap(element: 5)),
            (#"{"action":"tap_xy","x":200,"y":400}"#, .tapPoint(x: 200, y: 400)),
            (#"{"action":"click","coordinate":[120,340]}"#, .tapPoint(x: 120, y: 340)),
            (#"{"name":"type","args":{"text":"麻辣烫"}}"#, .type(text: "麻辣烫")),
            (#"{"action":"scroll","direction":"down"}"#, .swipe(.up)),
            (#"{"action":"open","app":"设置"}"#, .open(app: "设置")),
            (#"{"action":"done","summary":"完成"}"#, .done(summary: "完成")),
        ]
        for (line, expected) in cases {
            XCTAssertEqual(ActionLine.parse(line), expected, line)
        }
        // Unquoted input prose and scroll prose remain rejected.
        XCTAssertNil(ActionLine.parse("input hello"))
        XCTAssertNil(ActionLine.parse("scroll down to see more"))
        XCTAssertNil(ActionLine.parse("return to the previous page"))
    }

    func testModelCoordinatesFamiliesAndFractionalRatioConversion() {
        for id in [
            "google/gemini-2.5-flash", "gemini-2.5-pro",
            "qwen/qwen3.6-plus", "qwen/qwen3-235b-a22b", "qwen/qvq-72b-preview", "qwen3.5-plus",
            "z-ai/glm-5", "glm-4.5v", "glm-5",
            "bytedance-seed/seed-1.6-vision", "bytedance/seed-2.0", "bytedance/ui-tars-1.5",
            "opengvlab/internvl3-78b", "moonshotai/kimi-k2.5", "moonshotai/kimi-vl-a3b", "stepfun-ai/step-1v",
        ] {
            XCTAssertEqual(ModelCoordinates.preferred(forModelID: id), .normalized1000, id)
        }
        for id in ["openai/gpt-5", "gpt-5.4-mini", "anthropic/claude-sonnet-4.6", "deepseek/deepseek-chat-v3"] {
            XCTAssertEqual(ModelCoordinates.preferred(forModelID: id), .points, id)
        }

        // Strict fractional 0..1 ratios convert cleanly to screen points in both modes.
        XCTAssertEqual(
            ModelCoordinates.points.toScreen(.tapPoint(x: 0.5, y: 0.25), width: 402, height: 874),
            .tapPoint(x: 201, y: 219)
        )
        XCTAssertEqual(
            ModelCoordinates.normalized1000.toScreen(.tapPoint(x: 0.5, y: 0.25), width: 402, height: 874),
            .tapPoint(x: 201, y: 219)
        )
        // Integer (0, 0) and (1, 1) are NOT misread as ratios.
        XCTAssertEqual(
            ModelCoordinates.points.toScreen(.tapPoint(x: 1, y: 1), width: 402, height: 874),
            .tapPoint(x: 1, y: 1)
        )
    }
}
