import XCTest
import StardiveProtocol
@testable import AgentLoop

/// Tests for Saved Skills synthesis, `save_skill` proposals, zero-cloud-latency local skill
/// execution, and smooth AI fallback when a saved skill encounters unexpected UI changes.
final class SavedSkillsTests: XCTestCase {
    func testSynthesizeScriptProducesValidMiniDSLFromMultiStepHistory() throws {
        let steps: [CompletedStep] = [
            CompletedStep(action: .open(app: "美团")),
            CompletedStep(action: .tap(element: 3), target: "搜索"),
            CompletedStep(action: .type(text: "麻辣烫")),
            CompletedStep(action: .enter),
            CompletedStep(action: .tapText(label: "跳过"), outcome: "not found on current screen"),
            CompletedStep(action: .scrollToText(label: "老式麻辣烫"), target: "老式麻辣烫"),
        ]

        let script = try XCTUnwrap(ScriptEngine.synthesizeScript(from: steps))
        XCTAssertTrue(script.contains("open \"美团\""))
        XCTAssertTrue(script.contains("tap_text \"搜索\""))
        XCTAssertTrue(script.contains("type \"麻辣烫\""))
        XCTAssertTrue(script.contains("enter"))
        XCTAssertTrue(script.contains("scroll_to_text \"老式麻辣烫\""))
        // Failed steps must not be included in the synthesized reusable skill.
        XCTAssertFalse(script.contains("跳过"))

        let parsed = try ScriptEngine.parse(script)
        XCTAssertEqual(parsed.count, 5)
    }

    func testModelSaveSkillPopulatesTaskMetricsProposal() async {
        let screen1 = Screens.screen(app: "com.example.shop", Screens.column([
            ("Button", "签到", ""),
        ]))
        let screen2 = Screens.screen(app: "com.example.shop", Screens.column([
            ("StaticText", "签到成功 +10 积分", ""),
        ]))
        let h = Harness(screen: screen1)
        h.phone.react { action in
            if case .tap = action { return screen2 }
            return nil
        }

        let script = """
        if_exists "签到" {
            tap_text "签到"
        }
        collect "result"
        """
        h.model.reply(
            .runScript(script),
            .saveSkill(name: "每日签到", triggers: ["每日签到", "帮我签到"]),
            .done(summary: "已完成签到并保存技能")
        )

        await h.say("帮我签到并记住这个流程")
        await h.backToListening()

        let metrics = h.metrics.values.last
        XCTAssertEqual(metrics?.outcome, .done)
        XCTAssertEqual(metrics?.savedSkillProposal?.name, "每日签到")
        XCTAssertEqual(metrics?.savedSkillProposal?.triggers, ["每日签到", "帮我签到"])
        XCTAssertEqual(metrics?.savedSkillProposal?.dslScript, script)
        XCTAssertEqual(metrics?.reusableScript, script)
    }

    func testRunSkillExecutesLocallyWithZeroCloudModelCalls() async {
        let screen1 = Screens.screen(app: "com.example.checkin", Screens.column([
            ("Button", "签到", ""),
        ]))
        let screen2 = Screens.screen(app: "com.example.checkin", Screens.column([
            ("Button", "领取奖励", ""),
        ]))
        let screen3 = Screens.screen(app: "com.example.checkin", Screens.column([
            ("StaticText", "今日奖励已领取", ""),
        ]))

        let h = Harness(screen: screen1)
        let tapCount = Log<Int>()
        h.phone.react { action in
            guard case .tap = action else { return nil }
            tapCount.append(1)
            return tapCount.count == 1 ? screen2 : screen3
        }

        let script = """
        tap_text "签到"
        tap_text "领取奖励"
        """
        await h.loop.runSkill(name: "每日签到", script: script, fallbackInstruction: "每日签到")
        await h.backToListening()

        // Zero cloud model calls!
        XCTAssertEqual(h.model.requests.count, 0)
        XCTAssertEqual(h.metrics.values.last?.modelCalls, 0)
        XCTAssertEqual(h.metrics.values.last?.outcome, .done)
        XCTAssertEqual(h.metrics.values.last?.actions, 2)
        XCTAssertTrue(h.statuses.values.contains { $0.phase == .done && $0.detail == "已完成技能：每日签到" })
    }

    func testRunSkillFallsBackSmoothlyToAIAgentWhenScriptFails() async {
        let screen = Screens.screen(app: "com.example.checkin", Screens.column([
            ("Button", "新版本立即打卡", ""),
        ]))
        let doneScreen = Screens.screen(app: "com.example.checkin", Screens.column([
            ("StaticText", "打卡完成", ""),
        ]))

        let h = Harness(screen: screen) {
            $0.visionPolicy = .onDemand
        }
        h.phone.react { action in
            if case .tap = action { return doneScreen }
            return nil
        }
        // Fallback AI model call takes over after the saved skill misses the old "签到" button.
        h.model.reply(.tapText(label: "新版本立即打卡"), .done(summary: "已改用新按钮打卡"))

        await h.loop.runSkill(
            name: "每日签到",
            script: "tap_text \"签到\"",
            fallbackInstruction: "帮我每日签到"
        )
        await h.backToListening()

        XCTAssertEqual(h.model.requests.count, 1)
        let fallbackRequest = h.model.requests.values[0]
        XCTAssertEqual(fallbackRequest.instruction, "帮我每日签到")
        XCTAssertNotNil(fallbackRequest.observation.jpeg, "Fallback after skill failure should attach fresh screenshot")
        XCTAssertTrue(fallbackRequest.recoveryHint.contains("saved skill '每日签到'"))
        XCTAssertEqual(h.metrics.values.last?.outcome, .done)
    }
}
