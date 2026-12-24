import StardiveProtocol
import XCTest
@testable import Stardive

@MainActor
final class ReplyAlertTests: XCTestCase {
    func testReplyAlertModeDefaultsToDynamicIslandAndRoundTrips() {
        let suite = "ReplyAlertTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(SessionController.loadReplyAlertMode(from: defaults), .dynamicIsland)

        for mode in ReplyAlertMode.allCases {
            SessionController.saveReplyAlertMode(mode, to: defaults)
            XCTAssertEqual(SessionController.loadReplyAlertMode(from: defaults), mode)
        }

        XCTAssertTrue(ReplyAlertMode.dynamicIsland.alertsDynamicIsland)
        XCTAssertFalse(ReplyAlertMode.dynamicIsland.postsNotificationBanner)
        XCTAssertFalse(ReplyAlertMode.banner.alertsDynamicIsland)
        XCTAssertTrue(ReplyAlertMode.banner.postsNotificationBanner)
        XCTAssertTrue(ReplyAlertMode.both.alertsDynamicIsland)
        XCTAssertTrue(ReplyAlertMode.both.postsNotificationBanner)
        XCTAssertFalse(ReplyAlertMode.silent.alertsDynamicIsland)
        XCTAssertFalse(ReplyAlertMode.silent.postsNotificationBanner)
    }

    func testIslandAlertFiresForNewReplyAndSurvivesCoalescing() {
        let initial = StardiveActivityAttributes.ContentState(
            phase: .thinking,
            label: "思考中",
            heard: "今天天气怎么样"
        )
        let replyState = StardiveActivityAttributes.ContentState(
            phase: .done,
            label: "AI 回复",
            heard: "北京今天晴，最高 24 度。",
            countdown: nil,
            isReply: true,
            replySequence: 1
        )

        // Direct say reply triggers Dynamic Island AlertConfiguration.
        let direct = IslandController.resolveAlert(
            wanted: replyState,
            shown: initial,
            pendingReply: .init(sequence: 1, text: "北京今天晴，最高 24 度。"),
            lastAlertedReplySequence: 0,
            alertsOnReply: true
        )
        XCTAssertEqual(direct.decision, .init(kind: .reply, title: "AI 回复", body: "北京今天晴，最高 24 度。"))
        XCTAssertEqual(direct.consumedReplySequence, 1)

        // Coalesced follow-up action before throttle fires STILL triggers the pending reply alert.
        let tappedImmediately = StardiveActivityAttributes.ContentState(
            phase: .acting,
            label: "点击中",
            heard: "打开设置",
            countdown: nil,
            isReply: false,
            replySequence: 1
        )
        let coalesced = IslandController.resolveAlert(
            wanted: tappedImmediately,
            shown: initial,
            pendingReply: .init(sequence: 1, text: "好的，我帮你打开设置。"),
            lastAlertedReplySequence: 0,
            alertsOnReply: true
        )
        XCTAssertEqual(coalesced.decision, .init(kind: .reply, title: "AI 回复", body: "好的，我帮你打开设置。"))
        XCTAssertEqual(coalesced.consumedReplySequence, 1)

        // Subsequent transition to listening with the same replySequence does NOT alert twice.
        let listeningAfterReply = StardiveActivityAttributes.ContentState(
            phase: .listening,
            label: "聆听中",
            heard: "北京今天晴，最高 24 度。",
            countdown: nil,
            isReply: true,
            replySequence: 1
        )
        let repeated = IslandController.resolveAlert(
            wanted: listeningAfterReply,
            shown: replyState,
            pendingReply: nil,
            lastAlertedReplySequence: 1,
            alertsOnReply: true
        )
        XCTAssertNil(repeated.decision)
        XCTAssertNil(repeated.consumedReplySequence)

        // Identical text with incremented replySequence alerts again.
        let secondSameText = StardiveActivityAttributes.ContentState(
            phase: .done,
            label: "AI 回复",
            heard: "北京今天晴，最高 24 度。",
            countdown: nil,
            isReply: true,
            replySequence: 2
        )
        let second = IslandController.resolveAlert(
            wanted: secondSameText,
            shown: listeningAfterReply,
            pendingReply: .init(sequence: 2, text: "北京今天晴，最高 24 度。"),
            lastAlertedReplySequence: 1,
            alertsOnReply: true
        )
        XCTAssertEqual(second.decision, .init(kind: .reply, title: "AI 回复", body: "北京今天晴，最高 24 度。"))
        XCTAssertEqual(second.consumedReplySequence, 2)
    }

    func testIslandAlertRespectsDisabledReplyModeAndCountdownPriority() {
        let initial = StardiveActivityAttributes.ContentState(phase: .thinking, label: "思考中", heard: "发消息")
        let replyState = StardiveActivityAttributes.ContentState(
            phase: .done,
            label: "AI 回复",
            heard: "已为你准备好消息。",
            isReply: true,
            replySequence: 1
        )

        // When alertsOnReply is false (.banner or .silent), reply does not alert Dynamic Island.
        let suppressed = IslandController.resolveAlert(
            wanted: replyState,
            shown: initial,
            pendingReply: .init(sequence: 1, text: "已为你准备好消息。"),
            lastAlertedReplySequence: 0,
            alertsOnReply: false
        )
        XCTAssertNil(suppressed.decision)
        XCTAssertEqual(suppressed.consumedReplySequence, 1)

        // Countdown always takes priority over reply alerts, even when alertsOnReply is false.
        let countdownState = StardiveActivityAttributes.ContentState(
            phase: .confirming,
            label: "待确认",
            heard: "点击 发送",
            countdown: 3,
            isReply: false,
            replySequence: 1
        )
        let countdown = IslandController.resolveAlert(
            wanted: countdownState,
            shown: initial,
            pendingReply: .init(sequence: 1, text: "我来发送"),
            lastAlertedReplySequence: 0,
            alertsOnReply: false
        )
        XCTAssertEqual(countdown.decision, .init(kind: .countdown, title: "Siri Auto", body: "点击 发送"))
        XCTAssertEqual(countdown.consumedReplySequence, 1)
    }

    func testStatusReducerPreservesReplyThroughDoneAndListeningUntilNextSpeechOrRisk() {
        var state = SessionController.ReplyPresentationState()

        // 1. Model emits say(...)
        let answering = SessionController.reduceStatus(
            AgentStatus(phase: .acting, label: "Answering", detail: "找到 3 个结果，要打开第一个吗？"),
            lastUtterance: "帮我搜一下咖啡店",
            state: &state
        )
        XCTAssertEqual(answering.phase, .done)
        XCTAssertEqual(answering.label, "AI 回复")
        XCTAssertEqual(answering.heard, "找到 3 个结果，要打开第一个吗？")
        XCTAssertTrue(answering.isReply)
        XCTAssertEqual(answering.replySequence, 1)
        XCTAssertEqual(answering.newReplyText, "找到 3 个结果，要打开第一个吗？")

        // 2. Model immediately emits done(turn.answer) — keeps AI 回复 and does not double-trigger.
        let done = SessionController.reduceStatus(
            AgentStatus(phase: .done, label: "Done", detail: "找到 3 个结果，要打开第一个吗？"),
            lastUtterance: "帮我搜一下咖啡店",
            state: &state
        )
        XCTAssertEqual(done.phase, .done)
        XCTAssertEqual(done.label, "AI 回复")
        XCTAssertEqual(done.heard, "找到 3 个结果，要打开第一个吗？")
        XCTAssertTrue(done.isReply)
        XCTAssertEqual(done.replySequence, 1)
        XCTAssertNil(done.newReplyText)

        // 3. After outcomePause (1.2s), loop emits .listening — compact switches to 聆听中, reply stays visible!
        let listening = SessionController.reduceStatus(
            AgentStatus(phase: .listening, label: "Listening", detail: ""),
            lastUtterance: "帮我搜一下咖啡店",
            state: &state
        )
        XCTAssertEqual(listening.phase, .listening)
        XCTAssertEqual(listening.label, "聆听中")
        XCTAssertEqual(listening.heard, "找到 3 个结果，要打开第一个吗？")
        XCTAssertTrue(listening.isReply)
        XCTAssertEqual(listening.replySequence, 1)
        XCTAssertNil(listening.newReplyText)

        // 4. Risky confirmation overrides reply immediately.
        let confirming = SessionController.reduceStatus(
            AgentStatus(phase: .confirming, label: "Confirming", detail: "Tap 发送", countdown: 3),
            lastUtterance: "打开第一个",
            state: &state
        )
        XCTAssertEqual(confirming.phase, .confirming)
        XCTAssertEqual(confirming.label, "待确认")
        XCTAssertEqual(confirming.heard, "点击 发送")
        XCTAssertEqual(confirming.countdown, 3)
        XCTAssertFalse(confirming.isReply)
        XCTAssertNil(state.activeReply)
    }

    func testIslandReplyHoldKeepsReplyVisibleForAtLeastFiveSecondsUnlessPreempted() throws {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let holdUntil = t0.addingTimeInterval(IslandController.minimumReplyHoldDuration)
        XCTAssertEqual(IslandController.minimumReplyHoldDuration, 5.0)

        let shownReply = StardiveActivityAttributes.ContentState(
            phase: .done,
            label: "AI 回复",
            heard: "已为你打开美团",
            isReply: true,
            replySequence: 1
        )
        let routineListening = StardiveActivityAttributes.ContentState(
            phase: .listening,
            label: "聆听中",
            heard: "已为你打开美团",
            isReply: true,
            replySequence: 1
        )

        // 1.2s after reply: routine update MUST wait out the remaining ~3.8s of the 5s hold!
        let waitAt1_2s = IslandController.delayBeforeSending(
            wanted: routineListening,
            shown: shownReply,
            pendingReply: nil,
            lastAlertedReplySequence: 1,
            lastUpdate: t0,
            replyHoldUntil: holdUntil,
            now: t0.addingTimeInterval(1.2)
        )
        XCTAssertEqual(waitAt1_2s, 3.8, accuracy: 0.01)

        // Urgent countdown preempts the 5s hold immediately.
        let countdown = StardiveActivityAttributes.ContentState(
            phase: .confirming,
            label: "待确认",
            heard: "点击 提交订单",
            countdown: 3,
            isReply: false,
            replySequence: 1
        )
        let countdownWait = IslandController.delayBeforeSending(
            wanted: countdown,
            shown: shownReply,
            pendingReply: nil,
            lastAlertedReplySequence: 1,
            lastUpdate: t0,
            replyHoldUntil: holdUntil,
            now: t0.addingTimeInterval(1.2)
        )
        XCTAssertEqual(countdownWait, 0, accuracy: 0.01)

        // Brand-new reply (replySequence = 2) also preempts the previous hold immediately.
        let secondReply = StardiveActivityAttributes.ContentState(
            phase: .done,
            label: "AI 回复",
            heard: "第二条回复",
            isReply: true,
            replySequence: 2
        )
        let secondWait = IslandController.delayBeforeSending(
            wanted: secondReply,
            shown: shownReply,
            pendingReply: .init(sequence: 2, text: "第二条回复"),
            lastAlertedReplySequence: 1,
            lastUpdate: t0,
            replyHoldUntil: holdUntil,
            now: t0.addingTimeInterval(1.2)
        )
        XCTAssertEqual(secondWait, 0, accuracy: 0.01)

        // Legacy ContentState JSON without isReply/replySequence/isMicMuted still decodes cleanly.
        let legacyJSON = Data(#"{"phase":"listening","label":"聆听中","heard":"你好"}"#.utf8)
        let decoded = try JSONDecoder().decode(StardiveActivityAttributes.ContentState.self, from: legacyJSON)
        XCTAssertEqual(decoded.phase, .listening)
        XCTAssertFalse(decoded.isReply)
        XCTAssertEqual(decoded.replySequence, 0)
        XCTAssertFalse(decoded.isMicMuted)
        XCTAssertFalse(decoded.needsHelp)

        let muted = StardiveActivityAttributes.ContentState(
            phase: .acting,
            label: "点击中",
            heard: "打开美团",
            isMicMuted: true,
            needsHelp: true
        )
        let roundTripped = try JSONDecoder().decode(
            StardiveActivityAttributes.ContentState.self,
            from: JSONEncoder().encode(muted)
        )
        XCTAssertTrue(roundTripped.isMicMuted)
        XCTAssertTrue(roundTripped.needsHelp)

        let helpAlert = IslandController.resolveAlert(
            wanted: muted,
            shown: decoded,
            pendingReply: nil,
            lastAlertedReplySequence: 0,
            alertsOnReply: false
        )
        XCTAssertEqual(helpAlert.decision?.kind, .help)
    }

    func testAutoMuteWhileActingDefaultsOffAndPersists() {
        let suite = "AutoMuteTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertFalse(SessionController.loadAutoMuteWhileActing(from: defaults))
        SessionController.saveAutoMuteWhileActing(true, to: defaults)
        XCTAssertTrue(SessionController.loadAutoMuteWhileActing(from: defaults))
        SessionController.saveAutoMuteWhileActing(false, to: defaults)
        XCTAssertFalse(SessionController.loadAutoMuteWhileActing(from: defaults))
    }

    func testManualApprovalStateDecodingAlertAndPreferenceMigration() throws {
        // Legacy payload missing requiresManualApproval decodes cleanly to false.
        let legacyJSON = Data(#"{"phase":"confirming","label":"待确认","heard":"点击 提交订单"}"#.utf8)
        let decoded = try JSONDecoder().decode(StardiveActivityAttributes.ContentState.self, from: legacyJSON)
        XCTAssertFalse(decoded.requiresManualApproval)

        let approvalState = StardiveActivityAttributes.ContentState(
            phase: .confirming,
            label: "待审批",
            heard: "提交订单 · ¥38.5",
            requiresManualApproval: true
        )
        let roundTripped = try JSONDecoder().decode(
            StardiveActivityAttributes.ContentState.self,
            from: JSONEncoder().encode(approvalState)
        )
        XCTAssertTrue(roundTripped.requiresManualApproval)

        let alert = IslandController.resolveAlert(
            wanted: approvalState,
            shown: decoded,
            pendingReply: nil,
            lastAlertedReplySequence: 0,
            alertsOnReply: false
        )
        XCTAssertEqual(alert.decision?.kind, .approval)

        var reducerState = SessionController.ReplyPresentationState()
        let presented = SessionController.reduceStatus(
            AgentStatus(phase: .confirming, label: "Approval Required", detail: "提交订单 · ¥38.5", requiresApproval: true),
            lastUtterance: "帮我下单",
            state: &reducerState
        )
        XCTAssertTrue(presented.requiresManualApproval)
        XCTAssertEqual(presented.label, "待审批")

        let suite = "RiskModeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SessionController.loadRiskConfirmationPreference(from: defaults), .countdown)
        defaults.set(true, forKey: SessionController.PreferenceKey.skipActionCountdowns)
        XCTAssertEqual(SessionController.loadRiskConfirmationPreference(from: defaults), .skip)
        SessionController.saveRiskConfirmationPreference(.manualApproval, to: defaults)
        XCTAssertEqual(SessionController.loadRiskConfirmationPreference(from: defaults), .manualApproval)
        XCTAssertFalse(defaults.bool(forKey: SessionController.PreferenceKey.skipActionCountdowns))
    }

    func testVoiceProcessingPreferenceDefaultsOnAndPersists() {
        let suite = "VoiceProcessingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(SessionController.loadVoiceProcessingEnabled(from: defaults))
        SessionController.saveVoiceProcessingEnabled(false, to: defaults)
        XCTAssertFalse(SessionController.loadVoiceProcessingEnabled(from: defaults))
        SessionController.saveVoiceProcessingEnabled(true, to: defaults)
        XCTAssertTrue(SessionController.loadVoiceProcessingEnabled(from: defaults))
    }
}
