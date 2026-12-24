import XCTest
import StardiveProtocol
@testable import AgentLoop

/// A task from utterance to outcome: turns, stale batches, limits, failures and status.
final class TaskTests: XCTestCase {
    private let ok = "ok"

    // MARK: Turns

    func testASingleBatchRunsInOrderFromOneLook() async {
        let h = Harness(screen: Screens.calculator)
        h.model.reply(.tap(element: 2), .tap(element: 5), .tap(element: 3), Screens.equalsKey, .done(summary: "Multiplied"))

        await h.say("what is seven times eight")
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [.tap(element: 2), .tap(element: 5), .tap(element: 3), Screens.equalsKey])
        XCTAssertEqual(h.model.requests.count, 1)
        let request = h.model.requests.values[0]
        XCTAssertEqual(request.instruction, "what is seven times eight")
        XCTAssertNotNil(request.observation.jpeg)
        XCTAssertEqual(request.history, [])
        XCTAssertEqual(h.phone.decidedFrom.values, Array(repeating: request.observation, count: 4))
        XCTAssertEqual(h.phone.looks.values, [true], "keypad taps need no second look")
        XCTAssertEqual(h.settling.calls.count, 0)
        XCTAssertEqual(h.statusLines, [
            "listening Listening",
            "thinking Thinking|what is seven times eight",
            "acting Tapping|what is seven times eight",
            "done Done|Multiplied",
            "listening Listening",
        ])
    }

    func testAReplyWithoutDoneSettlesLooksAgainAndPassesTheHistory() async {
        let h = Harness()
        h.phone.react { $0 == .open(app: "Maps") ? Screens.maps : nil }
        h.model.reply(.open(app: "Maps"))
        h.model.reply(.tap(element: 1), .type(text: "coffee"), .enter)
        h.model.reply(.done(summary: "Searched for coffee"))

        await h.say("find coffee in Maps")
        await h.backToListening()

        let requests = h.model.requests.values
        XCTAssertEqual(requests.map(\.instruction), Array(repeating: "find coffee in Maps", count: 3))
        XCTAssertEqual(requests.map(\.observation.appBundleID), ["com.apple.springboard", "com.apple.Maps", "com.apple.Maps"])
        XCTAssertTrue(requests.allSatisfy { $0.observation.jpeg != nil })
        XCTAssertEqual(requests[0].history, [])
        XCTAssertEqual(requests[1].history, [CompletedStep(action: .open(app: "Maps"))])
        XCTAssertEqual(requests[2].history.map(\.action), [.open(app: "Maps"), .tap(element: 1), .type(text: "coffee"), .enter])
        XCTAssertTrue(requests[2].history.allSatisfy { $0.outcome == ok })
        XCTAssertEqual(h.phone.decidedFrom.values.map(\.appBundleID), ["com.apple.springboard", "com.apple.Maps", "com.apple.Maps", "com.apple.Maps"])
        XCTAssertEqual(h.phone.looks.values, [true, true, true])
        XCTAssertEqual(h.settling.calls.count, 1, "not after open, which returns with the app drawn")
        XCTAssertEqual(h.statusLines, [
            "listening Listening",
            "thinking Thinking|find coffee in Maps",
            "acting Opening Maps|find coffee in Maps",
            "thinking Thinking|find coffee in Maps",
            "acting Tapping|find coffee in Maps",
            "acting Typing|find coffee in Maps",
            "thinking Thinking|find coffee in Maps",
            "done Done|Searched for coffee",
            "listening Listening",
        ])
    }

    func testAnAnswerIsShownAndKeptWhenTheTaskIsDone() async {
        let h = Harness(screen: Screens.calculator)
        h.model.reply(.say(text: "It is 56"), .done(summary: "Answered"))

        await h.say("what does it say")
        await h.backToListening()

        XCTAssertEqual(h.statusLines, [
            "listening Listening",
            "thinking Thinking|what does it say",
            "acting Answering|It is 56",
            "done Done|It is 56",
            "listening Listening",
        ])
        XCTAssertEqual(h.phone.performed.values, [])
    }

    // MARK: Stale batches

    func testActionsWrittenForAScreenThatATapChangedAreDropped() async {
        let h = Harness()
        h.phone.react { $0 == .tap(element: 1) ? Screens.maps : nil }
        h.model.reply(steps: [.emit(.tap(element: 1)), .emit(.tap(element: 2)), .emit(.done(summary: "Too early")), .stayOpen])
        h.model.reply(.done(summary: "Opened Maps"))

        await h.say("open Maps")
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [.tap(element: 1)])
        XCTAssertEqual(h.model.cancelledCalls.values, [0], "the loop stops reading a stale reply")
        XCTAssertEqual(h.model.requests.values[1].history, [CompletedStep(action: .tap(element: 1), target: "Maps")])
        XCTAssertEqual(h.model.requests.values[1].observation.appBundleID, "com.apple.Maps")
        XCTAssertEqual(h.settling.calls.count, 1)
        XCTAssertEqual(h.statusLines.suffix(2), ["done Done|Opened Maps", "listening Listening"])
    }

    func testFocusingAFieldTypingAndEnterRunFromOneLook() async {
        let h = Harness(screen: Screens.search)
        h.model.reply(.tap(element: 1), .type(text: "coffee"), .enter, .tap(element: 2))
        h.model.reply(.done(summary: "Searched"))

        await h.say("search for coffee")
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [.tap(element: 1), .type(text: "coffee"), .enter])
        XCTAssertEqual(h.phone.looks.values, [true, true])
        XCTAssertEqual(h.model.requests.count, 2)
    }

    func testATapAfterTypingWaitsForANewLook() async {
        let h = Harness(screen: Screens.search)
        h.model.reply(.type(text: "coffee"), .tap(element: 2))
        h.model.reply(.done(summary: "Typed"))

        await h.say("type coffee and pick the first result")
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [.type(text: "coffee")])
        XCTAssertEqual(h.model.requests.count, 2)
    }

    func testDoneRightAfterAScreenChangeNeedsNoSecondCall() async {
        let h = Harness()
        h.model.reply(.open(app: "Maps"), .done(summary: "Opened Maps"))

        await h.say("open Maps")
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [.open(app: "Maps")])
        XCTAssertEqual(h.model.requests.count, 1)
        XCTAssertEqual(h.phone.looks.values, [true])
        XCTAssertEqual(h.settling.calls.count, 0)
    }

    // MARK: Bad targets

    func testAnUnknownElementIsRecordedAsAFailedStepAndTheLoopLooksAgain() async {
        let h = Harness()
        h.model.reply(.tap(element: 99), .tap(element: 1))
        h.model.reply(.done(summary: "Gave up"))

        await h.say("tap the thing")
        await h.backToListening()

        XCTAssertEqual(h.phone.started.values, [], "neither the bad tap nor the one after it reaches the phone")
        XCTAssertEqual(h.model.requests.values[1].history, [
            CompletedStep(action: .tap(element: 99), outcome: "failed: there is no element 99 on the screen"),
        ])
        XCTAssertEqual(h.phone.looks.values, [true, true])
        XCTAssertEqual(h.settling.calls.count, 0, "nothing was touched, so there is nothing to wait out")
        XCTAssertEqual(h.statusLines.suffix(2), ["done Done|Gave up", "listening Listening"])
    }

    func testAPointOffTheScreenIsAFailedStep() async {
        let h = Harness()
        h.model.reply(.tapPoint(x: 500, y: 100))
        h.model.reply(.done(summary: "Gave up"))

        await h.say("tap over there")
        await h.backToListening()

        XCTAssertEqual(h.phone.started.values, [])
        XCTAssertEqual(h.model.requests.values[1].history.map(\.outcome), ["failed: the point is off the screen"])
    }

    // MARK: Limits

    func testTheActionLimitEndsTheTask() async {
        let h = Harness(screen: Screens.calculator) { $0.maxActions = 3 }
        h.model.reply(.tap(element: 2), .tap(element: 3), .tap(element: 4), .tap(element: 2), .tap(element: 3))

        await h.say("type a long number")
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [.tap(element: 2), .tap(element: 3), .tap(element: 4)])
        XCTAssertEqual(h.statusLines.suffix(2), ["error Step Limit|Stopped after 3 actions without finishing", "listening Listening"])
        XCTAssertEqual(h.metrics.values.map(\.outcome), [.failed("Stopped after 3 actions without finishing")])
    }

    func testTheModelCallLimitEndsTheTask() async {
        let h = Harness { $0.maxModelCalls = 2 }
        h.model.reply(.say(text: "Looking"))
        h.model.reply(.say(text: "Still looking"))

        await h.say("find it")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertEqual(h.statusLines.suffix(2), ["error Step Limit|Stopped after 2 model calls without finishing", "listening Listening"])
    }

    func testTheModelCallLimitIsReportedWithoutLookingAgain() async {
        let h = Harness { $0.maxModelCalls = 2 }
        h.model.reply(.swipe(.up))
        h.model.reply(.swipe(.up))

        await h.say("find it")
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [.swipe(.up), .swipe(.up)])
        XCTAssertEqual(h.statusLines.suffix(2), ["error Step Limit|Stopped after 2 model calls without finishing", "listening Listening"])
        XCTAssertEqual(h.settling.calls.count, 1, "no settling for a look nobody will use")
        XCTAssertEqual(h.phone.looks.values, [true, true])
    }

    func testTheDefaultLimitsAre25ActionsAnd12ModelCalls() {
        XCTAssertEqual(AgentLoopConfig().maxActions, 25)
        XCTAssertEqual(AgentLoopConfig().maxModelCalls, 12)
    }

    func testZeroLimitsAllowUnlimitedActionsAndModelCallsAndForwardUserContext() async {
        let h = Harness(screen: Screens.calculator) {
            $0.maxActions = 0
            $0.maxModelCalls = 0
            $0.userContext = "口味：微辣，不吃香菜"
        }
        // Exceed default limits (15 calls, 30 taps) — must finish cleanly without Step Limit.
        for _ in 0..<14 {
            h.model.reply(.tap(element: 2), .tap(element: 3))
        }
        h.model.reply(.tap(element: 2), .tap(element: 3), .done(summary: "All done"))

        await h.say("run long workflow")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 15)
        XCTAssertEqual(h.phone.performed.values.count, 30)
        XCTAssertEqual(h.model.requests.values.first?.userContext, "口味：微辣，不吃香菜")
        XCTAssertEqual(h.statusLines.suffix(2), ["done Done|All done", "listening Listening"])
    }

    func testCrossPageTapTextBatchRunsLocallyInOneModelCall() async {
        let meituanHome = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("Button", "外卖", ""),
            ("Button", "酒店", ""),
            ("Button", "电影", ""),
            ("Button", "团购", ""),
            ("StaticText", "推荐", ""),
            ("StaticText", "附近好店", ""),
        ]))
        let waimaiPage = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("SearchField", "搜索商家或美食", ""),
            ("Button", "美食", ""),
            ("Button", "饮品", ""),
            ("Button", "超市", ""),
            ("StaticText", "满减优惠", ""),
            ("StaticText", "附近热销", ""),
        ]))
        let h = Harness(screen: Screens.home) {
            $0.visionPolicy = .onDemand
            $0.settling = SinglePassSettling(delay: 0.05)
        }
        h.phone.react { action in
            switch action {
            case .open(let app) where app == "美团": return meituanHome
            case .tap(element: 1): return waimaiPage
            default: return nil
            }
        }
        // ONE single cloud model reply chains open -> tap_text "外卖" -> tap_text "搜索" -> type -> enter -> done!
        h.model.reply(
            .open(app: "美团"),
            .tapText(label: "外卖"),
            .tapText(label: "搜索"),
            .type(text: "麻辣烫"),
            .enter,
            .done(summary: "已搜索麻辣烫")
        )

        await h.say("帮我打开美团搜麻辣烫")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 1, "entire multi-page flow completed in 1 cloud model call")
        XCTAssertEqual(h.phone.performed.values, [
            .open(app: "美团"),
            .tap(element: 1),
            .tap(element: 1),
            .type(text: "麻辣烫"),
            .enter,
        ])
        XCTAssertEqual(h.statusLines.suffix(2), ["done Done|已搜索麻辣烫", "listening Listening"])
    }

    func testTapTextNotFoundForcesScreenshotOnRecoveryAndOnDemandVisionSkipsRichScreens() async {
        let richHome = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("Button", "外卖", ""),
            ("Button", "酒店", ""),
            ("Button", "电影", ""),
            ("Button", "团购", ""),
            ("StaticText", "推荐", ""),
            ("StaticText", "附近好店", ""),
        ]))
        let h = Harness(screen: richHome) {
            $0.visionPolicy = .onDemand
            $0.settling = SinglePassSettling(delay: 0.05)
        }
        // Call 0 runs on richHome (text-only: jpeg == nil!) and tries tap_text for a missing popup/label.
        h.model.reply(.tapText(label: "不存在的按钮"))
        // Call 1 MUST receive screenshot (jpeg != nil) because tap_text missed!
        h.model.reply(.done(summary: "看到了弹窗"))

        await h.say("点进去")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertNil(h.model.requests.values[0].observation.jpeg, "rich screen omits screenshot in onDemand mode")
        XCTAssertNotNil(h.model.requests.values[1].observation.jpeg, "failed tap_text forces screenshot on recovery")
        XCTAssertTrue(h.model.requests.values[1].history.last?.outcome.contains("not found") == true)
    }

    func testOnDemandVisionAlwaysAttachesScreenshotForBrowsersAndVisualQuestions() async {
        let safariScreen = Screens.screen(app: "com.apple.mobilesafari", Screens.column([
            ("Button", "Back", ""),
            ("Button", "Forward", ""),
            ("Button", "Share", ""),
            ("TextField", "Address", ""),
            ("StaticText", "Page", ""),
            ("StaticText", "Info", ""),
        ]))
        let hSafari = Harness(screen: safariScreen) { $0.visionPolicy = .onDemand }
        hSafari.model.reply(.done(summary: "Looked"))
        await hSafari.say("点登录")
        await hSafari.backToListening()
        XCTAssertNotNil(hSafari.model.requests.values[0].observation.jpeg, "browsers always include screenshot")

        let richApp = Screens.screen(app: "com.example.shop", Screens.column([
            ("Button", "A", ""), ("Button", "B", ""), ("Button", "C", ""),
            ("StaticText", "D", ""), ("StaticText", "E", ""), ("StaticText", "F", ""),
        ]))
        let hVisual = Harness(screen: richApp) { $0.visionPolicy = .onDemand }
        hVisual.model.reply(.done(summary: "Red"))
        await hVisual.say("这张图片是什么颜色")
        await hVisual.backToListening()
        XCTAssertNotNil(hVisual.model.requests.values[0].observation.jpeg, "visual questions always include screenshot")
    }

    func testFakeSearchBarAutoFocusAllowsContinuousSearchBatchInOneModelCall() async {
        // Real Chinese app pattern: tapping Button "搜索商家" navigates to a search screen with keyboard up!
        let fakeSearchHome = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("Button", "搜索商家或美食", ""),
            ("Button", "外卖", ""),
            ("Button", "酒店", ""),
            ("StaticText", "推荐", ""),
            ("StaticText", "美食", ""),
            ("StaticText", "优惠", ""),
        ]))
        let searchInputPage = Screens.screen(app: "com.meituan.imeituan", keyboardVisible: true, Screens.column([
            ("TextField", "麻辣烫", ""),
            ("Button", "搜索", ""),
        ]))
        let h = Harness(screen: Screens.home) {
            $0.visionPolicy = .onDemand
            $0.settling = SinglePassSettling(delay: 0.05)
        }
        h.phone.react { action in
            switch action {
            case .open(let app) where app == "美团": return fakeSearchHome
            case .tap(element: 1): return searchInputPage
            default: return nil
            }
        }
        h.model.reply(
            .open(app: "美团"),
            .tapText(label: "搜索"),
            .clearText,
            .type(text: "汉堡"),
            .enter,
            .done(summary: "已搜索汉堡")
        )

        await h.say("美团重新搜汉堡")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 1, "fake search button -> clear_text -> type -> enter ran in 1 model call")
        XCTAssertEqual(h.phone.performed.values, [
            .open(app: "美团"),
            .tap(element: 1),
            .clearText,
            .type(text: "汉堡"),
            .enter,
        ])
    }

    func testScrollToTextAndMultiSpecBatchRunLocallyInOneModelCall() async {
        let page1 = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("StaticText", "店铺首页", ""),
            ("Button", "热门套餐", ""),
            ("Button", "配菜", ""),
            ("Button", "饮料", ""),
            ("StaticText", "满减", ""),
            ("StaticText", "月售999", ""),
        ]))
        let page2 = Screens.screen(app: "com.meituan.imeituan", Screens.column([
            ("Button", "番茄锅", ""),
            ("Button", "招牌骨汤麻辣烫", ""),
            ("Button", "微辣", ""),
            ("Button", "不要香菜", ""),
            ("Button", "选好了", ""),
            ("StaticText", "¥28", ""),
        ]))
        let h = Harness(screen: page1) {
            $0.visionPolicy = .onDemand
            $0.settling = SinglePassSettling(delay: 0.05)
        }
        h.phone.react { action in
            if case .swipe(.up) = action { return page2 }
            return nil
        }
        // Single cloud reply: locally scrolls to find "招牌骨汤麻辣烫", then taps "微辣" -> "不要香菜" -> "选好了"!
        h.model.reply(
            .scrollToText(label: "招牌骨汤麻辣烫"),
            .tapText(label: "微辣"),
            .tapText(label: "不要香菜"),
            .tapText(label: "选好了"),
            .done(summary: "已选好规格")
        )

        await h.say("帮我找到招牌骨汤麻辣烫选微辣不要香菜")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 1, "scroll_to_text + 3 spec taps all completed in 1 cloud model call")
        XCTAssertEqual(h.phone.performed.values, [
            .swipe(.up),
            .tap(element: 2),
            .tap(element: 3),
            .tap(element: 4),
            .tap(element: 5),
        ])
        XCTAssertTrue(h.model.requests.values[0].textOnlyMode, "rich screen flagged textOnlyMode = true")
    }

    // MARK: Failures

    func testAModelErrorEndsTheTaskAndTheLoopStaysUsable() async {
        let h = Harness()
        h.model.reply(steps: [.fail("The model is overloaded")])
        h.model.reply(.open(app: "Maps"), .done(summary: "Opened Maps"))

        await h.say("open Maps")
        await h.backToListening()
        XCTAssertEqual(h.statusLines, [
            "listening Listening",
            "thinking Thinking|open Maps",
            "error Model Error|The model is overloaded",
            "listening Listening",
        ])
        XCTAssertEqual(h.metrics.values.map(\.outcome), [.failed("The model is overloaded")])

        await h.say("try again")
        await h.backToListening(2)
        XCTAssertEqual(h.instructions, ["open Maps", "open Maps\ntry again"])
        XCTAssertEqual(h.phone.performed.values, [.open(app: "Maps")])
        XCTAssertEqual(h.statusLines.suffix(2), ["done Done|Opened Maps", "listening Listening"])
    }

    func testAModelErrorAfterAnActionEndsTheTask() async {
        let h = Harness(screen: Screens.calculator)
        h.model.reply(steps: [.emit(.tap(element: 2)), .fail("Connection lost")])

        await h.say("press seven")
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [.tap(element: 2)])
        XCTAssertEqual(h.statusLines.suffix(2), ["error Model Error|Connection lost", "listening Listening"])
    }

    func testAnEmptyReplyIsAModelError() async {
        let h = Harness()
        h.model.reply()

        await h.say("do something")
        await h.backToListening()

        XCTAssertEqual(h.statusLines.suffix(2), ["error Model Error|The model returned no actions", "listening Listening"])
    }

    func testAPhoneErrorEndsTheTaskAndTheLoopStaysUsable() async {
        let h = Harness(screen: Screens.calculator)
        h.phone.failNextPerform("The runner stopped responding")
        h.model.reply(.tap(element: 2), .tap(element: 3))
        h.model.reply(.tap(element: 2), .done(summary: "Pressed 7"))

        await h.say("press seven")
        await h.backToListening()
        XCTAssertEqual(h.phone.performed.values, [])
        XCTAssertEqual(h.phone.started.values, [.tap(element: 2)], "nothing runs after the failed action")
        XCTAssertEqual(h.statusLines.suffix(2), ["error Phone Error|The runner stopped responding", "listening Listening"])

        await h.say("again")
        await h.backToListening(2)
        XCTAssertEqual(h.phone.performed.values, [.tap(element: 2)])
        XCTAssertEqual(h.model.requests.values[1].history, [
            CompletedStep(action: .tap(element: 2), target: "7", outcome: "failed: The runner stopped responding"),
        ])
        XCTAssertEqual(h.statusLines.suffix(2), ["done Done|Pressed 7", "listening Listening"])
    }

    func testRecoverablePhoneActionErrorReobservesAndRecoversWithoutAbortingTask() async {
        struct RecoverableRPCError: RecoverablePhoneActionError {
            let recoverableActionOutcome: String?
        }
        let h = Harness(screen: Screens.calculator)
        h.phone.failNextPerform(error: RecoverableRPCError(recoverableActionOutcome: "No input field focused"))
        h.model.reply(.type(text: "123"))
        h.model.reply(.tap(element: 2), .done(summary: "Recovered"))

        await h.say("输入123")
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [.tap(element: 2)])
        XCTAssertFalse(h.statuses.values.contains { $0.phase == .error }, "recoverable action failure must not abort with Phone Error")
        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertEqual(h.model.requests.values[1].history, [
            CompletedStep(action: .type(text: "123"), outcome: "failed: No input field focused"),
        ])
        XCTAssertTrue(h.model.requests.values[1].recoveryHint.contains("No input field focused"))
        XCTAssertEqual(h.statusLines.suffix(2), ["done Done|Recovered", "listening Listening"])
    }

    func testRepeatedMissedPointWarnsModelOnceAndAllowsRecoveryWithoutPhoneError() async {
        let h = Harness(screen: Screens.screen(app: "com.example.shop", [
            ScreenElement(index: 1, kind: "Button", label: "确认", x: 100, y: 700, width: 100, height: 44),
        ]))
        let deadPoint = Action.tapPoint(x: 200, y: 300)
        h.model.reply(deadPoint)
        h.model.reply(deadPoint)
        h.model.reply(deadPoint) // 3rd tap at same dead point triggers non-fatal warning
        h.model.reply(.tap(element: 1), .done(summary: "已确认"))

        await h.say("点确认")
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [deadPoint, deadPoint, .tap(element: 1)])
        XCTAssertFalse(h.statuses.values.contains { $0.phase == .error })
        XCTAssertEqual(h.statusLines.suffix(2), ["done Done|已确认", "listening Listening"])
    }

    func testAFailedLookEndsTheTaskBeforeTheModelIsAsked() async {
        let h = Harness()
        h.phone.failNextObserve("The runner is not reachable")
        h.model.reply(.done(summary: "Nothing to do"))

        await h.say("open Maps")
        await h.backToListening()
        XCTAssertEqual(h.model.requests.count, 0)
        XCTAssertEqual(h.statusLines.suffix(2), ["error Phone Error|The runner is not reachable", "listening Listening"])

        await h.say("open Maps")
        await h.backToListening(2)
        XCTAssertEqual(h.statusLines.suffix(2), ["done Done|Nothing to do", "listening Listening"])
    }

    func testALongErrorIsCutToOneShortLine() {
        let text = TaskFailure.describe(FakeFailure(String(repeating: "x", count: 300) + "\nsecond line"))
        XCTAssertEqual(text.count, 120)
        XCTAssertTrue(text.hasSuffix("\u{2026}"))
        XCTAssertEqual(TaskFailure.describe(URLError(.timedOut)), URLError(.timedOut).localizedDescription)
    }

    // MARK: Status and metrics

    func testNoStatusIsEmittedTwiceInARow() async {
        let h = Harness(screen: Screens.calculator)
        h.model.reply(.tap(element: 2), .tap(element: 3), .tap(element: 4), .tap(element: 1))
        h.model.reply(.say(text: "Opened history"), .say(text: "Opened history"), .done(summary: "Done"))

        await h.say("press some keys")
        await h.backToListening()

        assertNoRepeatedStatuses(h)
        XCTAssertEqual(h.statusLines, [
            "listening Listening",
            "thinking Thinking|press some keys",
            "acting Tapping|press some keys",
            "thinking Thinking|press some keys",
            "acting Answering|Opened history",
            "done Done|Opened history",
            "listening Listening",
        ])
    }

    func testMetricsRecordTheSpeedOfATask() async {
        let h = Harness(screen: Screens.calculator)
        let start = h.clock.now()
        h.phone.spend(0.4, perPerformOn: h.clock)
        h.model.reply(steps: [.spend(1.3, on: h.clock), .emit(.tap(element: 2)), .emit(.tap(element: 1))])
        h.model.reply(steps: [.spend(1.0, on: h.clock), .emit(.done(summary: "Opened history"))])

        await h.say("press seven then open history")
        await h.backToListening()

        XCTAssertEqual(h.metrics.count, 1)
        let metrics = h.metrics.values[0]
        XCTAssertEqual(metrics.instruction, "press seven then open history")
        XCTAssertEqual(metrics.outcome, .done)
        XCTAssertEqual(metrics.utteranceReceivedAt, start)
        XCTAssertEqual(metrics.firstActionEmittedAfter ?? 0, 1.3, accuracy: 0.001)
        XCTAssertEqual(metrics.firstActionPerformedAfter ?? 0, 1.7, accuracy: 0.001)
        XCTAssertEqual(metrics.modelCalls, 2)
        XCTAssertEqual(metrics.actions, 2)
        XCTAssertEqual(metrics.totalTime, 3.1, accuracy: 0.001)
        XCTAssertEqual(metrics.modelTimings, [FakeModel.timing, FakeModel.timing])
    }

    func testOpenRetriesWhenFreshlyLaunchedAppStartsWithBlankSplashFrame() async {
        let h = Harness()
        let wechat = Observation(
            jpeg: Data([0xFF, 0xD8]),
            width: 402,
            height: 874,
            elements: [
                ScreenElement(index: 1, kind: "Button", label: "搜索", x: 320, y: 60, width: 44, height: 44),
            ],
            appBundleID: "com.tencent.xin"
        )
        h.phone.react { action in
            guard action == .open(app: "微信") else { return nil }
            h.phone.queue(elements: [[]])
            return wechat
        }
        h.model.reply(.open(app: "微信"))
        h.model.reply(.done(summary: "微信已打开"))

        await h.say("打开微信")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertEqual(h.model.requests.values[1].observation.appBundleID, "com.tencent.xin")
        XCTAssertEqual(h.model.requests.values[1].observation.elements.map(\.label), ["搜索"],
                       "retries past the blank cold-launch frame so the model receives real elements")
        XCTAssertEqual(h.phone.looks.values, [true, true, true])
    }
}
