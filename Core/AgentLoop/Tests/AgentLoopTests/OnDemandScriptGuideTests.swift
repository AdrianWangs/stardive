import XCTest
import StardiveProtocol
@testable import AgentLoop

/// Tests for on-demand loading of the local Mini-DSL scripting & skill-saving guide so normal
/// tasks stay lean while automation/loop tasks load scripting capabilities cleanly when needed.
final class OnDemandScriptGuideTests: XCTestCase {
    func testNormalInstructionDoesNotLoadScriptGuide() async {
        let h = Harness(screen: Screens.home)
        h.model.reply(.open(app: "微信"), .done(summary: "已打开微信"))

        await h.say("打开微信")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 1)
        XCTAssertFalse(h.model.requests.values[0].includeScriptGuide)
        XCTAssertEqual(h.metrics.values.last?.outcome, .done)
    }

    func testModelCanLoadScriptGuideOnDemandWithoutReObservingPhone() async {
        let page1 = Screens.screen(app: "com.example.shop", Screens.column([
            ("Button", "跳过", ""),
            ("StaticText", "店铺A ¥28", ""),
        ]))
        let page2 = Screens.screen(app: "com.example.shop", Screens.column([
            ("StaticText", "店铺B ¥22", ""),
        ]))
        let h = Harness(screen: page1)
        h.phone.react { action in
            if case .swipe(.up) = action { return page2 }
            return nil
        }

        // Round 1: model decides it needs scripting and emits `load_script_guide`.
        h.model.reply(.loadScriptGuide)
        // Round 2: with script guide loaded, model runs a local Mini-DSL script.
        h.model.reply(.runScript("""
        collect "p1"
        swipe up
        collect "p2"
        """))
        // Round 3: model answers using collected scratchpad notes.
        h.model.reply(.say(text: "店铺B更便宜"), .done(summary: "完成对比"))

        await h.say("帮我看看下面两页的价格")
        await h.backToListening()

        let requests = h.model.requests.values
        XCTAssertEqual(requests.count, 3)
        XCTAssertFalse(requests[0].includeScriptGuide, "initial call stays lean")
        XCTAssertTrue(requests[1].includeScriptGuide, "second call loads script guide on demand")
        XCTAssertTrue(requests[2].includeScriptGuide, "script guide stays loaded for the same assignment")
        XCTAssertEqual(requests[1].history.last?.action, .loadScriptGuide)
        XCTAssertEqual(requests[2].scratchpad.count, 2)
        XCTAssertEqual(h.metrics.values.last?.outcome, .done)
    }

    func testExplicitScriptOrSkillInstructionPreloadsScriptGuideOnFirstCall() async {
        let h = Harness(screen: Screens.home)
        h.model.reply(.done(summary: "完成"))

        await h.say("帮我写个脚本循环翻三页并记住这个流程")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 1)
        XCTAssertTrue(h.model.requests.values[0].includeScriptGuide)
    }

    func testTextOnlyPolicySkipsImageCaptureWhenElementsExist() async {
        let rich = Screens.screen(app: "com.example.shop", Screens.column([
            ("Button", "搜索", ""),
            ("Button", "外卖", ""),
            ("StaticText", "首页", ""),
        ]))
        let h = Harness(screen: rich) {
            $0.visionPolicy = .textOnly
        }
        h.model.reply(.tap(element: 1), .done(summary: "已点击"))

        await h.say("点搜索")
        await h.backToListening()

        XCTAssertEqual(h.phone.looks.values, [false], "textOnly mode should skip JPEG capture when controls exist")
        XCTAssertNil(h.model.requests.values[0].observation.jpeg)
        XCTAssertEqual(h.metrics.values.last?.outcome, .done)
    }
}
