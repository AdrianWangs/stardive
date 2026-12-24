import XCTest
import StardiveProtocol
@testable import AgentLoop

/// Parallel non-interrupting foreground listening (`interruptsOnSpeech == false`) and
/// model-decided steering via `pendingUserMessages`.
final class ParallelListeningTests: XCTestCase {
    private func parallelHarness(
        screen: Observation = Screens.calculator,
        manualClock: Bool = false,
        configure: @escaping (inout AgentLoopConfig) -> Void = { _ in }
    ) -> Harness {
        Harness(screen: screen, manualClock: manualClock) { config in
            config.interruptsOnSpeech = false
            config.startsWhileSpeaking = false
            config.preservesMemoryOnScroll = true
            config.sessionMemoryMaxTurns = 12
            config.sessionMemoryMaxChars = 3200
            configure(&config)
        }
    }

    private func pause() async {
        try? await Task.sleep(nanoseconds: 25_000_000)
    }

    func testPartialsDoNotCancelRunningWorkAndIdlePartialsStillGlance() async {
        let h = parallelHarness(screen: Screens.home)
        let gate = Gate()
        h.phone.holdPerforms(at: gate)
        h.model.reply(.open(app: "Maps"), .done(summary: "Opened Maps"))

        // While idle, partial takes a fresh glance and the turn reuses it.
        await h.hear("open")
        await eventually("idle glance") { h.phone.looks.count == 1 }
        await h.say("open Maps")
        await eventually("open Maps started") { h.phone.started.values == [.open(app: "Maps")] }
        XCTAssertEqual(h.phone.looks.count, 1, "turn reused the idle glance")

        // Partials while active do NOT cancel the running action or model call or take another glance.
        await h.hear("actually wait")
        await h.hear("actually wait open Safari instead")
        await pause()
        XCTAssertEqual(h.model.cancelledCalls.values, [])
        XCTAssertEqual(h.phone.looks.count, 1)

        gate.open()
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [.open(app: "Maps")])
        XCTAssertEqual(h.metrics.values.map(\.outcome), [.done])
    }

    func testFinishedUtteranceDuringActiveTapDeliversPendingMessagesAndModelCanPivot() async {
        let h = parallelHarness(screen: Screens.calculator)
        let gate = Gate()
        h.phone.holdPerforms(at: gate)
        // Call 0 emits tap(2) and tap(3); tap(2) is held while user speaks.
        h.model.reply(.tap(element: 2), .tap(element: 3), .done(summary: "Pressed 7 8"))
        // Call 1 receives pendingUserMessages and pivots to pressing 0 (element 7).
        h.model.reply(.tap(element: 7), .done(summary: "Switched to 0"))

        await h.say("press seven eight")
        await eventually("first tap in flight") { h.phone.started.values == [.tap(element: 2)] }

        // User finishes a new utterance while tap(2) is in flight: MUST NOT cancel tap(2)!
        await h.say("actually press zero instead")
        await pause()
        XCTAssertEqual(h.model.cancelledCalls.values, [], "running model call was not cancelled")
        XCTAssertEqual(h.metrics.count, 0, "active turn was not interrupted")

        gate.open()
        await h.backToListening()

        // Active tap(2) finished; stale tap(3) did NOT run; model pivoted to tap(7).
        XCTAssertEqual(h.phone.performed.values, [.tap(element: 2), .tap(element: 7)])
        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertEqual(h.model.requests.values[0].pendingUserMessages, [])
        XCTAssertEqual(h.model.requests.values[1].instruction, "press seven eight")
        XCTAssertEqual(h.model.requests.values[1].pendingUserMessages, ["actually press zero instead"])
        XCTAssertEqual(h.model.requests.values[1].history, [CompletedStep(action: .tap(element: 2), target: "7")])
        XCTAssertEqual(h.metrics.values.map(\.outcome), [.done])
        assertNoRepeatedStatuses(h)
    }

    func testModelCanContinueCurrentTaskAfterSeeingPendingUserMessageAndFoldsContext() async {
        let h = parallelHarness(screen: Screens.calculator)
        let gate = Gate()
        h.phone.holdPerforms(at: gate)
        // Call 0 taps 7.
        h.model.reply(.tap(element: 2))
        // Call 1 sees pending message ("make sure it's right") and decides to continue by tapping 8.
        h.model.reply(.tap(element: 3))
        // Call 2 finishes and sees the delivered message folded into instruction (and empty pendingUserMessages).
        h.model.reply(.done(summary: "Entered 78"))

        await h.say("press seven eight")
        await eventually("tap 7 started") { h.phone.started.values == [.tap(element: 2)] }
        await h.say("take your time")
        gate.open()
        await h.backToListening()

        XCTAssertEqual(h.phone.performed.values, [.tap(element: 2), .tap(element: 3)])
        XCTAssertEqual(h.model.requests.count, 3)
        XCTAssertEqual(h.model.requests.values[1].pendingUserMessages, ["take your time"])
        XCTAssertEqual(h.model.requests.values[2].pendingUserMessages, [], "already delivered on call 1")
        XCTAssertEqual(h.model.requests.values[2].instruction, "press seven eight\ntake your time",
                       "delivered message folded into turn context for subsequent calls")
        XCTAssertEqual(h.metrics.values.map(\.outcome), [.done])
    }

    func testUtteranceWhileModelIsThinkingDoesNotCancelModelCall() async {
        let h = parallelHarness(screen: Screens.calculator)
        let modelGate = Gate()
        h.model.reply(steps: [.hold(modelGate), .emit(.tap(element: 2))])
        h.model.reply(.tap(element: 7), .done(summary: "Done with adjustment"))

        await h.say("press seven")
        await eventually("call 0 started") { h.model.requests.count == 1 }

        await h.say("also press zero after")
        await pause()
        XCTAssertEqual(h.model.cancelledCalls.values, [], "in-flight model call must not be cancelled")

        modelGate.open()
        await h.backToListening()

        XCTAssertEqual(h.model.cancelledCalls.values, [])
        XCTAssertEqual(h.phone.performed.values, [.tap(element: 2), .tap(element: 7)])
        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertEqual(h.model.requests.values[1].pendingUserMessages, ["also press zero after"])
    }

    func testUtteranceArrivingRightAtDoneIsNeverLostAndStartsFollowUpWithSessionMemory() async {
        let h = parallelHarness(screen: Screens.home)
        h.phone.react { $0 == .open(app: "Maps") ? Screens.maps : nil }
        let finishGate = Gate()
        // Turn 1 opens Maps, emits done, then pauses briefly before stream closes while user speaks.
        h.model.reply(steps: [
            .emit(.open(app: "Maps")),
            .emit(.done(summary: "Opened Maps")),
            .hold(finishGate),
        ])
        // Follow-up Turn 2 runs on the updated Maps screen with Turn 1 in SessionMemory!
        h.model.reply(.tap(element: 1), .type(text: "coffee"), .enter, .done(summary: "Searched coffee"))

        await h.say("open Maps")
        await h.status("first turn done") { $0.phase == .done && $0.detail == "Opened Maps" }

        // User speaks right at done, before Turn 1's stream finishes and releases activeTurn.
        await h.say("search for coffee")
        finishGate.open()
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 2)
        let followUp = h.model.requests.values[1]
        XCTAssertEqual(followUp.instruction, "search for coffee")
        XCTAssertEqual(followUp.observation.appBundleID, "com.apple.Maps", "runs on updated screen")
        XCTAssertEqual(followUp.sessionMemory.count, 1, "includes completed Turn 1 in SessionMemory")
        XCTAssertTrue(followUp.sessionMemory[0].contains("open Maps"))
        XCTAssertTrue(followUp.sessionMemory[0].contains("Opened Maps"))
        XCTAssertEqual(h.phone.performed.values, [.open(app: "Maps"), .tap(element: 1), .type(text: "coffee"), .enter])
        XCTAssertEqual(h.metrics.values.map(\.outcome), [.done, .done])
        assertNoRepeatedStatuses(h)
    }

    func testUtteranceWhileModelThinkingBeforeDoneWithNoActionsStartsFollowUp() async {
        let h = parallelHarness(screen: Screens.home)
        let modelGate = Gate()
        h.model.reply(steps: [
            .hold(modelGate),
            .emit(.say(text: "You are on the home screen")),
            .emit(.done(summary: "Described screen")),
        ])
        h.model.reply(.open(app: "Safari"), .done(summary: "Opened Safari"))

        await h.say("what is on screen")
        await eventually("model called") { h.model.requests.count == 1 }
        await h.say("open Safari")
        modelGate.open()
        await h.backToListening()

        XCTAssertEqual(h.model.cancelledCalls.values, [])
        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertEqual(h.model.requests.values[1].instruction, "open Safari")
        XCTAssertTrue(h.model.requests.values[1].sessionMemory.joined(separator: "\n").contains("You are on the home screen"))
        XCTAssertEqual(h.phone.performed.values, [.open(app: "Safari")])
        XCTAssertEqual(h.metrics.values.map(\.outcome), [.done, .done])
    }

    func testFillerUtterancesDuringActiveWorkAreIgnored() async {
        let h = parallelHarness(screen: Screens.calculator)
        let gate = Gate()
        h.phone.holdPerforms(at: gate)
        h.model.reply(.tap(element: 2), .tap(element: 3), .done(summary: "Pressed 78"))

        await h.say("press seven eight")
        await eventually("first tap in flight") { h.phone.started.values == [.tap(element: 2)] }

        for filler in ["嗯", "啊", "哦", "呃", "嗯嗯", "好", "好的", "哈哈", "uh", "um", "mm", "hmm", "嗯。", "Hmm..."] {
            await h.say(filler)
        }
        gate.open()
        await h.backToListening()

        // Fillers did NOT interrupt or trigger an extra model call: batch completed normally in 1 call!
        XCTAssertEqual(h.model.requests.count, 1)
        XCTAssertEqual(h.phone.performed.values, [.tap(element: 2), .tap(element: 3)])
        XCTAssertEqual(h.metrics.values.map(\.outcome), [.done])
    }

    func testFillerFilterOnlyAppliesWhileTaskIsActivelyRunning() async {
        let h = parallelHarness(screen: Screens.home)
        h.model.reply(.done(summary: "Acknowledged"))

        // When idle, "好的" is not dropped by the active-task filler filter.
        await h.say("好的")
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 1)
        XCTAssertEqual(h.model.requests.values[0].instruction, "好的")
    }

    func testExplicitStopStillCancelsImmediatelyInParallelMode() async {
        for stopWord in ["停止", "stop", "取消"] {
            let h = parallelHarness(screen: Screens.calculator)
            let gate = Gate()
            h.phone.holdPerforms(at: gate)
            h.model.reply(steps: [.emit(.tap(element: 2)), .emit(.tap(element: 3)), .stayOpen])

            await h.say("press seven eight")
            await eventually("first tap started") { h.phone.started.values == [.tap(element: 2)] }

            await h.say(stopWord)
            await eventually("model call cancelled") { h.model.cancelledCalls.values == [0] }
            gate.open()
            await h.backToListening()

            XCTAssertEqual(h.phone.performed.values, [.tap(element: 2)], "\(stopWord) stops queued tap")
            XCTAssertEqual(h.metrics.values.map(\.outcome), [.interrupted])
            XCTAssertTrue(h.statusLines.contains("done Stopped|\(stopWord)"))
        }
    }

    func testSpeakingPartialStillCancelsRiskyCountdownInParallelMode() async {
        let h = parallelHarness(screen: Screens.compose, manualClock: true)
        h.model.reply(.tap(element: 2), .done(summary: "Sent"))
        h.model.reply(.done(summary: "Kept as draft"))

        await h.say("send it")
        await h.status("countdown started") { $0.countdown == 3 }

        // Even in parallel mode, speaking a partial during a risky countdown cancels it for safety!
        await h.hear("wait")
        await h.backToListening()
        await eventually("interrupted turn reported") { h.metrics.values.map(\.outcome) == [.interrupted] }
        h.clock.advance(by: 5)
        XCTAssertEqual(h.phone.started.values, [], "Send must never be tapped after partial cancels countdown")

        await h.say("wait, don't send it")
        await h.status("done") { $0.phase == .done }
        await h.clock.advanceSleeper(by: 1.2)
        await h.backToListening(2)
        XCTAssertEqual(h.phone.started.values, [])
        XCTAssertEqual(h.instructions, ["send it", "send it\nwait, don't send it"])
    }

    func testQueuedPendingMessagePreventsRiskyActionUntilModelReconsiders() async {
        let h = parallelHarness(screen: Screens.compose)
        let modelGate = Gate()
        // Model was thinking and decides to tap Send (risky), while user already said "don't send".
        h.model.reply(steps: [.hold(modelGate), .emit(.tap(element: 2)), .emit(.done(summary: "Sent"))])
        // Model reconsiders with pendingUserMessages and leaves it unsent.
        h.model.reply(.done(summary: "Left unsent"))

        await h.say("send the message")
        await eventually("call 0 in flight") { h.model.requests.count == 1 }
        await h.say("actually don't send it")
        modelGate.open()
        await h.backToListening()

        XCTAssertEqual(h.phone.started.values, [], "risky Send must not run when an unseen user message is pending")
        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertEqual(h.model.requests.values[1].pendingUserMessages, ["actually don't send it"])
        XCTAssertEqual(h.metrics.values.map(\.outcome), [.done])
    }

    func testMultipleUtterancesWhileActiveAreAllQueuedInOrder() async {
        let h = parallelHarness(screen: Screens.calculator)
        let gate = Gate()
        h.phone.holdPerforms(at: gate)
        h.model.reply(.tap(element: 2))
        h.model.reply(.tap(element: 7), .done(summary: "Handled both"))

        await h.say("press seven")
        await eventually("tap in flight") { h.phone.started.values == [.tap(element: 2)] }

        await h.say("wait no")
        await h.say("press zero instead")
        gate.open()
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertEqual(h.model.requests.values[1].pendingUserMessages, ["wait no", "press zero instead"])
        XCTAssertEqual(h.phone.performed.values, [.tap(element: 2), .tap(element: 7)])
    }

    // MARK: - Smart Live Steering (`steersImmediatelyOnSpeech`)

    func testSmartSteerCancelsStaleModelCallImmediatelyWhilePreservingTaskHistory() async {
        let h = parallelHarness(screen: Screens.calculator) { config in
            config.steersImmediatelyOnSpeech = true
        }
        let thinkGate = Gate()
        // Call 0 taps 7, then call 1 hangs thinking about the old direction.
        h.model.reply(.tap(element: 2))
        h.model.reply(steps: [.hold(thinkGate), .emit(.tap(element: 3)), .emit(.done(summary: "Old direction"))])
        // Call 2 receives the user's immediate correction with tap(2) still in history!
        h.model.reply(.tap(element: 7), .done(summary: "Steered to 0"))

        await h.say("按七再按八")
        await eventually("second model call in flight") { h.model.requests.count == 2 }

        // User corrects mid-thinking: stale call 1 is cancelled IMMEDIATELY without waiting for thinkGate!
        await h.say("不对，改成按零")
        await eventually("stale call cancelled") { h.model.cancelledCalls.values.contains(1) }
        await h.backToListening()
        thinkGate.open()

        XCTAssertEqual(h.phone.performed.values, [.tap(element: 2), .tap(element: 7)])
        XCTAssertEqual(h.model.requests.count, 3)
        XCTAssertEqual(h.model.requests.values[2].instruction, "按七再按八\n不对，改成按零")
        XCTAssertEqual(h.model.requests.values[2].history, [CompletedStep(action: .tap(element: 2), target: "7")])
        XCTAssertEqual(h.metrics.values.last?.outcome, .done)
    }

    func testSmartSteerFreezesOnUrgentPartialCueAndIgnoresFiller() async {
        let h = parallelHarness(screen: Screens.calculator) { config in
            config.steersImmediatelyOnSpeech = true
        }
        let thinkGate = Gate()
        h.model.reply(steps: [.hold(thinkGate), .emit(.tap(element: 2)), .emit(.done(summary: "Wrong tap"))])
        h.model.reply(.tap(element: 7), .done(summary: "Corrected"))

        await h.say("帮我点七")
        await eventually("call 0 thinking") { h.model.requests.count == 1 }

        // Short filler while active does NOT interrupt.
        await h.say("嗯")
        await h.hear("嗯")
        await pause()
        XCTAssertEqual(h.model.cancelledCalls.values, [])

        // Urgent partial cue ("不对") immediately cancels the stale call before user finishes the sentence!
        await h.hear("不对")
        await eventually("urgent partial cancelled stale call") { h.model.cancelledCalls.values == [0] }
        await h.backToListening()
        thinkGate.open()

        // User finishes the correction sentence: steers immediately with preserved instruction chain.
        await h.say("不对，帮我点零")
        await h.backToListening(2)

        XCTAssertEqual(h.phone.performed.values, [.tap(element: 7)])
        XCTAssertEqual(h.model.requests.count, 2)
        XCTAssertEqual(h.model.requests.values[1].instruction, "帮我点七\n不对，帮我点零")
    }
}
