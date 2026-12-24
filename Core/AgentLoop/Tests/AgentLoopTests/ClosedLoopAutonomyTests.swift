import XCTest
import StardiveProtocol
@testable import AgentLoop

/// Tests for v0.3 closed-loop autonomy: plan checklist, working scratchpad notes,
/// simplified marathon history folding, pre-done verification gate, stuck detector, and need_help resume.
final class ClosedLoopAutonomyTests: XCTestCase {
    func testPlanAndScratchpadNotesPersistAcrossBatchesAndSessionMemory() async {
        let h = Harness(screen: Screens.home) {
            $0.correctionWindow = 5
            $0.sessionMemoryMaxTurns = 12
        }
        h.phone.react { $0 == .open(app: "Meituan") ? Screens.maps : nil }
        h.model.reply(
            .plan(steps: "1.开美团 | 2.记两家价格 | 3.汇总"),
            .note(text: "A店麻辣烫 ¥28"),
            .open(app: "Meituan")
        )
        h.model.reply(
            .note(text: "B店麻辣烫 ¥24"),
            .say(text: "B店更划算，只要24元"),
            .done(summary: "对比完成")
        )
        h.model.reply(.done(summary: "用到了便签价格"))

        await h.say("帮我对比两家麻辣烫价格")
        await h.backToListening()

        let requests = h.model.requests.values
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[1].activePlan, "1.开美团 | 2.记两家价格 | 3.汇总")
        XCTAssertEqual(requests[1].scratchpad, ["A店麻辣烫 ¥28"])

        // Advance past correctionWindow so Turn 2 is a brand-new task reading SessionMemory.
        h.clock.advance(by: 120)
        await h.say("帮我点刚才最便宜那家")
        await h.backToListening(2)

        let turn2Request = h.model.requests.values[2]
        XCTAssertEqual(turn2Request.sessionMemory.count, 1)
        XCTAssertTrue(turn2Request.sessionMemory[0].contains("A店麻辣烫 ¥28"))
        XCTAssertTrue(turn2Request.sessionMemory[0].contains("B店麻辣烫 ¥24"))
    }

    func testLongTaskHistoryDoesNotAggressivelyTruncateBelow60StepsAndLightlyFoldsSwipesBeyond60() {
        var shortSteps: [CompletedStep] = []
        for i in 1...35 {
            shortSteps.append(CompletedStep(action: .tap(element: i), target: "Row \(i)"))
        }
        let untouched = SessionMemory.lightlyFoldLongTaskHistory(shortSteps)
        XCTAssertEqual(untouched.count, 35, "tasks <= 60 steps must keep raw history without aggressive 16-step truncation")

        var marathonSteps: [CompletedStep] = [CompletedStep(action: .open(app: "Shop"))]
        for _ in 0..<50 { marathonSteps.append(CompletedStep(action: .swipe(.up))) }
        for _ in 0..<15 { marathonSteps.append(CompletedStep(action: .wait(seconds: 1))) }
        marathonSteps.append(CompletedStep(action: .note(text: "Shop C ¥19")))

        let folded = SessionMemory.lightlyFoldLongTaskHistory(marathonSteps)
        XCTAssertEqual(folded.count, 4, "marathon > 60 steps lightly folds consecutive swipes and waits while keeping all real steps")
        XCTAssertEqual(folded[0].action, .open(app: "Shop"))
        XCTAssertEqual(folded[1].outcome, "ok (x50)")
        XCTAssertEqual(folded[2].outcome, "ok (x15)")
        XCTAssertEqual(folded[3].action, .note(text: "Shop C ¥19"))
    }

    func testVerificationGateAcceptsDoneWhenMutationChangedScreenAndSkipsReadOnlyDone() async {
        // 1) Read-only Q&A: zero extra verification look.
        let hReadOnly = Harness(screen: Screens.home) { $0.verifiesBeforeDone = true }
        hReadOnly.model.reply(.say(text: "主屏幕有地图和Safari"), .done(summary: "Answered"))
        await hReadOnly.say("屏幕上有什么")
        await hReadOnly.backToListening()
        XCTAssertEqual(hReadOnly.phone.looks.values, [true], "read-only done does not trigger extra verification look")

        // 2) Mutating tap that changes screen -> lightweight tree check passes and finishes in 1 model call.
        let hChanged = Harness(screen: Screens.home) { $0.verifiesBeforeDone = true }
        hChanged.phone.react { $0 == .tap(element: 1) ? Screens.maps : nil }
        hChanged.model.reply(.tap(element: 1), .done(summary: "Opened Maps"))
        await hChanged.say("tap Maps")
        await hChanged.backToListening()
        XCTAssertEqual(hChanged.model.requests.count, 1, "verified state change finishes without extra cloud model call")
        XCTAssertEqual(hChanged.phone.looks.values, [true, false], "uses lightweight tree-only verification look")
    }

    func testVerificationGateRejectsPrematureDoneWhenScreenDidNotChange() async {
        let h = Harness(screen: Screens.home) {
            $0.verifiesBeforeDone = true
            $0.visionPolicy = .onDemand
        }
        // First tap does NOT change the screen; model prematurely claims done.
        h.model.reply(.tap(element: 1), .done(summary: "Opened Maps"))
        // Verification gate rejects done and gives model a fresh screenshot + notice.
        h.model.reply(.say(text: "刚才没点开，重试中"), .done(summary: "Checked"))

        await h.say("打开地图")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 2, "premature done on unchanged screen must loop back for model review")
        XCTAssertNotNil(h.model.requests.values[1].observation.jpeg, "retry after failed verification forces screenshot")
        XCTAssertTrue(h.model.requests.values[1].recoveryHint.contains("verification check"))
        XCTAssertFalse(h.statusLines.contains("done Done|Opened Maps"))
    }

    func testStuckDetectorForcesScreenshotAndRecoveryHintAfterTwoUnchangedBatches() async {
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
            $0.stuckDetectionThreshold = 2
        }
        // Two consecutive batches where swipe leaves screen unchanged.
        h.model.reply(.swipe(.up))
        h.model.reply(.swipe(.up))
        h.model.reply(.done(summary: "Recovered"))

        await h.say("往下找店铺")
        await h.backToListening()

        let requests = h.model.requests.values
        XCTAssertEqual(requests.count, 3)
        XCTAssertNil(requests[0].observation.jpeg, "initial rich screen uses text-only in onDemand mode")
        XCTAssertEqual(requests[1].recoveryHint, "", "1 unchanged batch does not trigger stuck notice yet")
        XCTAssertNotNil(requests[2].observation.jpeg, "2 unchanged batches force screenshot for recovery")
        XCTAssertTrue(requests[2].recoveryHint.contains("did not change the screen"))
        XCTAssertTrue(requests[2].recoveryHint.contains("need_help"))
    }

    func testNeedHelpPausesAndResumesSeamlesslyKeepingPlanAndScratchpad() async {
        let h = Harness(screen: Screens.home) {
            $0.visionPolicy = .onDemand
        }
        h.model.reply(
            .plan(steps: "1.解锁微信 | 2.查看消息"),
            .note(text: "目标联系人：张三"),
            .needHelp(reason: "请完成面容 ID 解锁微信后点击继续")
        )
        h.model.reply(.done(summary: "已继续完成任务"))

        await h.say("打开微信看张三消息")
        await h.status("waiting for help") { $0.waitingForHelp && $0.phase == .confirming }

        XCTAssertEqual(h.statuses.values.last?.detail, "请完成面容 ID 解锁微信后点击继续")
        XCTAssertEqual(h.model.requests.count, 1, "loop remains paused until user resumes")

        // User resolves Face ID on screen and taps Continue.
        h.phone.screen = Screens.compose
        await h.loop.resumeFromHelp()
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 2)
        let resumedReq = h.model.requests.values[1]
        XCTAssertEqual(resumedReq.activePlan, "1.解锁微信 | 2.查看消息", "activePlan survives need_help pause")
        XCTAssertEqual(resumedReq.scratchpad, ["目标联系人：张三"], "scratchpad survives need_help pause")
        XCTAssertNotNil(resumedReq.observation.jpeg, "resuming after need_help forces fresh screenshot")
        XCTAssertEqual(resumedReq.observation.appBundleID, Screens.compose.appBundleID)
        XCTAssertEqual(h.statusLines.suffix(2), ["done Done|已继续完成任务", "listening Listening"])
    }
}
