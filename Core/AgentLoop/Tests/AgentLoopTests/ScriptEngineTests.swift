import XCTest
import StardiveProtocol
@testable import AgentLoop

/// Tests for the bounded local Mini-DSL ScriptEngine and its AgentLoop integration.
final class ScriptEngineTests: XCTestCase {
    func testParsesBranchesLoopsWaitUntilCollectAndEnforcesHardBounds() throws {
        let source = """
        # Dismiss optional ad then scan pages
        if_exists "跳过" {
            tap_text "跳过"
        } else {
            note "no splash ad"
        }
        repeat 50 {
            collect "page"
            swipe up
        }
        while_exists "加载中" max 40 {
            wait 1
        }
        while_not_exists "结算" max 3 {
            swipe up
        }
        wait_until "完成" timeout 25s
        """
        let statements = try ScriptEngine.parse(source)
        XCTAssertEqual(statements.count, 5)
        XCTAssertEqual(
            statements[0],
            .ifExists(
                text: "跳过",
                thenBranch: [.action(.tapText(label: "跳过"))],
                elseBranch: [.action(.note(text: "no splash ad"))]
            )
        )
        // Hard caps enforced structurally in AST: repeat <= 30, while <= 25, wait_until <= 15s.
        XCTAssertEqual(
            statements[1],
            .repeatCount(times: 30, body: [.collect(tag: "page"), .action(.swipe(.up))])
        )
        XCTAssertEqual(
            statements[2],
            .whileExists(text: "加载中", maxIterations: 25, body: [.action(.wait(seconds: 1))])
        )
        XCTAssertEqual(
            statements[3],
            .whileNotExists(text: "结算", maxIterations: 3, body: [.action(.swipe(.up))])
        )
        XCTAssertEqual(statements[4], .waitUntil(text: "完成", timeoutSeconds: 15.0))

        // Human-readable Chinese preview works for read-only SkillsView display.
        let preview = ScriptEngine.describeSteps(source)
        XCTAssertTrue(preview.contains { $0.contains("若屏幕出现「跳过」") })
        XCTAssertTrue(preview.contains { $0.contains("重复 30 次") })
        XCTAssertTrue(preview.contains { $0.contains("采集当前屏幕可见文本并标记「page」") })
    }

    func testRejectsMissingMaxOnWhileAndDisallowedArbitraryStatements() {
        XCTAssertThrowsError(try ScriptEngine.parse("while_exists \"加载中\" { wait 1 }")) { error in
            XCTAssertEqual(error as? ScriptEngine.ParseError, .missingMaxClause("while_exists"))
        }
        XCTAssertThrowsError(try ScriptEngine.parse("while_not_exists \"到底\" { swipe up }")) { error in
            XCTAssertEqual(error as? ScriptEngine.ParseError, .missingMaxClause("while_not_exists"))
        }
        XCTAssertThrowsError(try ScriptEngine.parse("tap 12")) { error in
            XCTAssertEqual(error as? ScriptEngine.ParseError, .unsupportedStatement("tap"))
        }
        XCTAssertThrowsError(try ScriptEngine.parse("eval \"alert(1)\"")) { error in
            XCTAssertEqual(error as? ScriptEngine.ParseError, .unsupportedStatement("eval"))
        }
        XCTAssertThrowsError(try ScriptEngine.parse("repeat 0 { swipe up }")) { error in
            if case .invalidBound? = error as? ScriptEngine.ParseError { } else {
                XCTFail("expected invalidBound, got \(error)")
            }
        }
    }

    func testExecutesIfExistsRepeatAndCollectIntoScratchpadAcrossScreens() async throws {
        let page1 = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("Button", "跳过", ""),
            ("StaticText", "A店骨汤麻辣烫 ¥28", ""),
        ]))
        let page2 = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("StaticText", "B店老式麻辣烫 ¥24", ""),
        ]))
        let page3 = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("StaticText", "C店川味麻辣烫 ¥31", ""),
        ]))

        let h = Harness(screen: page1) {
            $0.visionPolicy = .onDemand
        }
        let stepCounter = Log<Int>()
        h.phone.react { action in
            switch action {
            case .tap(element: 1):
                return page2
            case .swipe(.up):
                stepCounter.append(1)
                return stepCounter.count == 1 ? page3 : page3
            default:
                return nil
            }
        }

        let script = """
        if_exists "跳过" {
            tap_text "跳过"
        }
        collect "shop1"
        swipe up
        collect "shop2"
        """
        // Call 0 runs the local script; Call 1 receives all collected notes in scratchpad to summarize!
        h.model.reply(.runScript(script))
        h.model.reply(.say(text: "B店24元最便宜"), .done(summary: "汇总完成"))

        await h.say("帮我对比前两家店的价格")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 2)
        let summaryReq = h.model.requests.values[1]
        XCTAssertTrue(summaryReq.scratchpad.contains { $0.contains("[shop1]") && $0.contains("B店老式麻辣烫 ¥24") })
        XCTAssertTrue(summaryReq.scratchpad.contains { $0.contains("[shop2]") && $0.contains("C店川味麻辣烫 ¥31") })
        XCTAssertEqual(h.phone.performed.values, [.tap(element: 1), .swipe(.up)])
    }

    func testScriptInterruptsImmediatelyWhenHittingRiskGateAndEntersConfirmation() async {
        let checkoutPage = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("Button", "去结算", ""),
            ("Button", "提交订单", ""),
        ]))
        let h = Harness(screen: checkoutPage) {
            $0.confirmationSeconds = 2
        }
        h.model.reply(.runScript("""
        tap_text "去结算"
        tap_text "提交订单"
        """))
        h.model.reply(.done(summary: "订单已提交"))

        await h.say("结算并下单")
        await h.backToListening()

        // First tap ("去结算") runs without confirmation; second tap ("提交订单") interrupts script for RiskGate countdown!
        let confirming = h.statuses.values.filter { $0.phase == .confirming }
        XCTAssertEqual(confirming.map(\.countdown), [2, 1])
        XCTAssertTrue(confirming.first?.detail.contains("提交订单") == true)
        XCTAssertEqual(h.phone.performed.values, [.tap(element: 1), .tap(element: 2)])
    }

    func testScriptAbortsAfterTwoUnchangedLoopIterationsAndForcesScreenshotForModel() async {
        let richStatic = Screens.screen(app: "com.example.shop", Screens.column([
            ("Button", "筛选", ""),
            ("Button", "销量", ""),
            ("Button", "价格", ""),
            ("StaticText", "商品1", ""),
            ("StaticText", "商品2", ""),
            ("StaticText", "已经到底了", ""),
        ]))
        let h = Harness(screen: richStatic) {
            $0.visionPolicy = .onDemand
        }
        h.model.reply(.runScript("""
        repeat 10 {
            swipe up
        }
        """))
        h.model.reply(.done(summary: "已到底停止"))

        await h.say("一直往下滑")
        await h.backToListening()

        // Stopped after exactly 2 unchanged loop iterations instead of running all 10!
        XCTAssertEqual(h.phone.performed.values, [.swipe(.up), .swipe(.up)])
        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertNotNil(h.model.requests.values[1].observation.jpeg, "stuck script abort forces screenshot")
        XCTAssertTrue(h.model.requests.values[1].recoveryHint.contains("unchanged"))
    }

    func testWaitUntilStopsWhenTargetAppearsOrOnTimeout() async throws {
        let loading = Screens.screen(app: "com.example.app", Screens.column([("StaticText", "加载中", "")]))
        let ready = Screens.screen(app: "com.example.app", Screens.column([("Button", "去结算", "")]))
        let clock = TestClock()
        let phone = FakePhone(screen: loading, captureClock: clock)
        phone.queue(elements: [loading.elements, ready.elements])

        let statements = try ScriptEngine.parse("wait_until \"去结算\" timeout 10")
        let result = try await ScriptEngine.execute(
            statements,
            phone: phone,
            clock: clock,
            initialObservation: loading
        )
        XCTAssertEqual(result.outcome, .completed(stepsExecuted: 0))
        XCTAssertNotNil(result.lastObservation.bestMatch(forText: "去结算"))

        // Duration limit circuit breaker (45s) aborts long script cleanly.
        let slowClock = TestClock()
        let slowPhone = FakePhone(screen: loading, captureClock: slowClock)
        slowPhone.spend(25, perPerformOn: slowClock)
        slowPhone.react { _ in
            // Change controls each time so stuck detector does not fire before duration limit.
            Screens.screen(app: "com.example.app", Screens.column([("StaticText", UUID().uuidString, "")]))
        }
        let longStatements = try ScriptEngine.parse("repeat 5 { swipe up }")
        let limited = try await ScriptEngine.execute(
            longStatements,
            phone: slowPhone,
            clock: slowClock,
            initialObservation: loading,
            limits: ScriptEngine.Limits(maxTotalSteps: 60, maxDurationSeconds: 45)
        )
        if case .abortedLimit(let reason) = limited.outcome {
            XCTAssertTrue(reason.contains("duration"))
        } else {
            XCTFail("expected abortedLimit, got \(limited.outcome)")
        }
    }
}
