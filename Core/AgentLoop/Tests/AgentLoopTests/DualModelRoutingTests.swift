import XCTest
import StardiveProtocol
@testable import AgentLoop

/// Tests for optional Planner ("brain") + Fast Actor ("cerebellum") dual-model routing.
final class DualModelRoutingTests: XCTestCase {
    func testSingleModelBehaviorUnchangedWhenPlannerIsNil() async {
        let h = Harness(screen: Screens.maps)
        h.model.reply(.open(app: "美团"), .done(summary: "已打开"))

        await h.say("帮我对比三家麻辣烫价格并选最划算的下单")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 1)
        XCTAssertEqual(h.metrics.values.last?.modelCalls, 1)
        XCTAssertEqual(h.metrics.values.last?.plannerModelCalls, 0)
    }

    func testSimpleSingleStepInstructionUsesFastActorDirectly() async {
        let planner = FakeModel()
        let h = Harness(screen: Screens.maps) {
            $0.plannerModel = planner
        }
        h.model.reply(.open(app: "微信"), .done(summary: "已打开微信"))

        await h.say("打开微信")
        await h.backToListening()

        XCTAssertEqual(planner.requests.count, 0, "simple command should stay on Fast Actor")
        XCTAssertEqual(h.model.requests.count, 1)
        XCTAssertEqual(h.metrics.values.last?.plannerModelCalls, 0)
        XCTAssertEqual(h.metrics.values.last?.outcome, .done)
    }

    func testComplexFirstRoundUsesPlannerThenRoutineFollowUpUsesFastActor() async {
        let screen1 = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("Button", "外卖", ""),
        ]))
        let screen2 = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("Button", "搜索", ""),
        ]))
        let planner = FakeModel()
        let h = Harness(screen: screen1) {
            $0.plannerModel = planner
        }
        h.phone.react { action in
            if case .tap = action { return screen2 }
            return nil
        }

        // Round 0 (complex multi-step instruction) -> Planner sets plan and taps 外卖.
        planner.reply(
            .plan(steps: "1.进外卖 | 2.搜麻辣烫 | 3.对比三家"),
            .tap(element: 1)
        )
        // Round 1 (routine step with no stuck/recovery and < 2 scratchpad items) -> Fast Actor.
        h.model.reply(.tap(element: 1), .done(summary: "已进入搜索"))

        await h.say("帮我对比三家麻辣烫价格，挑最划算的那家")
        await h.backToListening()

        XCTAssertEqual(planner.requests.count, 1, "complex first call should use Planner")
        XCTAssertEqual(h.model.requests.count, 1, "routine follow-up should use Fast Actor")
        XCTAssertEqual(h.metrics.values.last?.modelCalls, 2)
        XCTAssertEqual(h.metrics.values.last?.plannerModelCalls, 1)
        XCTAssertEqual(h.metrics.values.last?.outcome, .done)
    }

    func testStuckRecoveryRoutesNextTurnToPlannerWithScreenshot() async {
        let frozen = Screens.screen(app: "com.example.shop", Screens.column([
            ("Button", "继续", ""),
            ("Button", "关闭弹窗", ""),
        ]))
        let recovered = Screens.screen(app: "com.example.shop", Screens.column([
            ("StaticText", "首页", ""),
        ]))
        let planner = FakeModel()
        let h = Harness(screen: frozen) {
            $0.plannerModel = planner
            $0.visionPolicy = .onDemand
            $0.stuckDetectionThreshold = 2
        }
        h.phone.react { action in
            if case .tap(element: 2) = action { return recovered }
            return nil // tapping element 1 leaves controls unchanged
        }

        // Two routine Fast Actor taps leave screen unchanged -> triggers stuck recovery -> Planner!
        h.model.reply(.tap(element: 1))
        h.model.reply(.tap(element: 1))
        planner.reply(.tap(element: 2), .done(summary: "已关闭弹窗"))

        await h.say("点继续")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertEqual(planner.requests.count, 1, "stuck recovery must route to Planner")
        XCTAssertNotNil(planner.requests.values[0].observation.jpeg)
        XCTAssertTrue(planner.requests.values[0].recoveryHint.contains("did not change the screen"))
        XCTAssertEqual(h.metrics.values.last?.plannerModelCalls, 1)
        XCTAssertEqual(h.metrics.values.last?.outcome, .done)
    }

    func testScriptAbortAndCrossPageCollectBothRouteTakeoverToPlanner() async {
        let page1 = Screens.screen(app: "com.example.shop", Screens.column([
            ("StaticText", "店铺A ¥28", ""),
        ]))
        let page2 = Screens.screen(app: "com.example.shop", Screens.column([
            ("StaticText", "店铺B ¥22", ""),
        ]))

        // Case A: Script collects 2 pages of data -> Planner synthesizes final answer!
        let plannerA = FakeModel()
        let hA = Harness(screen: page1) {
            $0.plannerModel = plannerA
        }
        hA.phone.react { action in
            if case .swipe(.up) = action { return page2 }
            return nil
        }
        let collectScript = """
        collect "p1"
        swipe up
        collect "p2"
        """
        hA.model.reply(.runScript(collectScript))
        plannerA.reply(.say(text: "店铺B更便宜，只需22元"), .done(summary: "完成对比"))

        await hA.say("看看两页价格")
        await hA.backToListening()

        XCTAssertEqual(hA.model.requests.count, 1)
        XCTAssertEqual(plannerA.requests.count, 1, "cross-page collected scratchpad should route synthesis to Planner")
        XCTAssertEqual(plannerA.requests.values[0].scratchpad.count, 2)

        // Case B: Script aborts on missing target -> Planner takes over recovery!
        let plannerB = FakeModel()
        let hB = Harness(screen: page1) {
            $0.plannerModel = plannerB
        }
        hB.model.reply(.runScript("tap_text \"不存在的按钮\""))
        plannerB.reply(.done(summary: "Planner 接管恢复"))

        await hB.say("点那个按钮")
        await hB.backToListening()

        XCTAssertEqual(hB.model.requests.count, 1)
        XCTAssertEqual(plannerB.requests.count, 1, "script failure must hand over to Planner")
        XCTAssertTrue(plannerB.requests.values[0].recoveryHint.contains("script stopped"))
    }

    func testPlannerTimeoutFallsBackToFastActorAndTriggersCooldown() async {
        let screen1 = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("Button", "外卖", ""),
        ]))
        let screen2 = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("Button", "搜索", ""),
        ]))
        let planner = FakeModel()
        let h = Harness(screen: screen1) {
            $0.plannerModel = planner
        }
        h.phone.react { action in
            if case .tap = action { return screen2 }
            return nil
        }

        // Planner times out before emitting any action -> Fast Actor seamlessly rescues!
        planner.reply(steps: [.fail("No response from the model in 25 seconds")])
        h.model.reply(.tap(element: 1))
        h.model.reply(.done(summary: "已通过日常执行模型完成"))

        await h.say("帮我对比三家外卖并选最划算的")
        await h.backToListening()

        XCTAssertEqual(planner.requests.count, 1, "Planner tried once then cooled down")
        XCTAssertEqual(h.model.requests.count, 2, "Fast Actor rescued round 0 and completed round 1")
        XCTAssertEqual(h.metrics.values.last?.outcome, .done)
    }

    func testEverydayMultiClauseInstructionStartsImmediatelyOnFastActor() async {
        let planner = FakeModel()
        let h = Harness(screen: Screens.home) {
            $0.plannerModel = planner
        }
        h.model.reply(.open(app: "微信"), .done(summary: "已打开微信"))

        await h.say("帮我打开微信，给张三发个消息说我马上到楼下了")
        await h.backToListening()

        XCTAssertEqual(planner.requests.count, 0, "ordinary daily commands should run immediately on Fast Actor")
        XCTAssertEqual(h.model.requests.count, 1)
        XCTAssertEqual(h.metrics.values.last?.outcome, .done)
    }
}
