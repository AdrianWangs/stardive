import ActionModels
import RunnerClient
import SonioxSpeech
import XCTest
@testable import Stardive

final class LocalizationTests: XCTestCase {
    func testStatusLabelsTranslateCoreStatuses() {
        XCTAssertEqual(L10n.statusLabel("Listening"), "聆听中")
        XCTAssertEqual(L10n.statusLabel("Thinking"), "思考中")
        XCTAssertEqual(L10n.statusLabel("Tapping"), "点击中")
        XCTAssertEqual(L10n.statusLabel("Typing"), "输入中")
        XCTAssertEqual(L10n.statusLabel("Entering"), "提交中")
        XCTAssertEqual(L10n.statusLabel("Scrolling"), "滑动中")
        XCTAssertEqual(L10n.statusLabel("Going Home"), "返回桌面")
        XCTAssertEqual(L10n.statusLabel("Planning"), "规划中")
        XCTAssertEqual(L10n.statusLabel("Noting"), "记录中")
        XCTAssertEqual(L10n.statusLabel("Needs Help"), "需要协助")
        XCTAssertEqual(L10n.statusLabel("Running Script"), "执行脚本中")
        XCTAssertEqual(L10n.statusLabel("Saving Skill"), "保存技能中")
        XCTAssertEqual(L10n.statusLabel("Confirming"), "待确认")
        XCTAssertEqual(L10n.statusLabel("Approval Required"), "待审批")
        XCTAssertEqual(L10n.statusLabel("Done"), "已完成")
        XCTAssertEqual(L10n.statusLabel("Stopped"), "已停止")
        XCTAssertEqual(L10n.statusLabel("Cancelled"), "已取消")
        XCTAssertEqual(L10n.statusLabel("Memory Cleared"), "已清除记忆")
        XCTAssertEqual(L10n.statusLabel("Model Error"), "模型错误")
        XCTAssertEqual(L10n.statusLabel("Phone Error"), "设备错误")
        XCTAssertEqual(L10n.statusLabel("Step Limit"), "步骤已达上限")
        XCTAssertEqual(L10n.statusLabel("Opening 微信"), "正在打开 微信")
    }

    func testSystemDetailsAndErrorsTranslateToChinese() {
        XCTAssertEqual(L10n.statusDetail("Send with the Return key"), "按回车键发送")
        XCTAssertEqual(L10n.statusDetail("Tap 发送"), "点击 发送")
        XCTAssertEqual(L10n.statusDetail("Stopped after 15 model calls without finishing"), "已调用模型 15 次仍未完成，已自动停止")
        XCTAssertEqual(L10n.statusDetail("Stopped after 40 actions without finishing"), "已执行 40 步操作仍未完成，已自动停止")
        XCTAssertEqual(L10n.statusDetail("帮我打开微信"), "帮我打开微信")

        XCTAssertTrue(L10n.describe(RunnerError.notPaired).contains("配对"))
        XCTAssertTrue(L10n.describe(RunnerError.phoneLocked).contains("锁屏"))
        XCTAssertTrue(L10n.describe(ActionModelError.timedOut(seconds: 30)).contains("30 秒"))
        XCTAssertTrue(L10n.describe(SonioxError.unreachable(bufferedSeconds: 10)).contains("10 秒"))
    }

    func testPriceAndTierDisplayLocalization() {
        XCTAssertEqual(L10n.displayPrice("Varies"), "按量浮动")
        XCTAssertEqual(L10n.displayPrice("$0.25"), "$0.25")
        XCTAssertEqual(L10n.displayTier("priority"), "优先")
        XCTAssertEqual(L10n.displayTier("ultrafast"), "极速")
    }

    func testEffortLocalizationCoversAllCanonicalLevels() {
        XCTAssertEqual(L10n.effortShortTitle("none"), "关闭")
        XCTAssertEqual(L10n.effortShortTitle("minimal"), "极低")
        XCTAssertEqual(L10n.effortShortTitle("low"), "低")
        XCTAssertEqual(L10n.effortShortTitle("medium"), "中")
        XCTAssertEqual(L10n.effortShortTitle("high"), "高")
        XCTAssertEqual(L10n.effortShortTitle("xhigh"), "超高")
        XCTAssertEqual(L10n.effortShortTitle("max"), "最高")

        XCTAssertEqual(L10n.effortOptionTitle("none"), "关闭（不思考 · 最快）")
        XCTAssertEqual(L10n.effortOptionTitle("minimal"), "极低（极速 · 浅思考）")
        XCTAssertEqual(L10n.effortOptionTitle("low"), "低（较快 · 常规推荐）")
        XCTAssertEqual(L10n.effortOptionTitle("medium"), "中（均衡）")
        XCTAssertEqual(L10n.effortOptionTitle("high"), "高（深度推理 · 较慢）")
        XCTAssertEqual(L10n.effortOptionTitle("xhigh"), "超高（极深推理 · 很慢）")
        XCTAssertEqual(L10n.effortOptionTitle("max"), "最高（极限推理 · 最慢）")

        XCTAssertEqual(L10n.effortSourceTitle(.chatGPTLive), "ChatGPT 实时目录")
        XCTAssertEqual(L10n.effortSourceTitle(.openRouterLive), "OpenRouter 实时目录")
        XCTAssertEqual(L10n.effortSourceTitle(.openRouterCrossReference), "OpenRouter 目录同步")
        XCTAssertEqual(L10n.effortSourceTitle(.builtInProfile), "内置模型规格")
        XCTAssertNil(L10n.effortSourceTitle(.unsupported))
    }
}
