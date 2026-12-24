import XCTest
@testable import AgentLoop

final class LocalCommandTests: XCTestCase {
    func testStopCommands() {
        for utterance in ["stop", "Stop.", "STOP!", "cancel", "Cancel that", "never mind", "Nevermind.", "stop it", "Okay, stop please", "stop stop stop"] {
            XCTAssertEqual(LocalCommand(utterance: utterance), .stop, utterance)
        }
    }

    func testNavigationCommands() {
        XCTAssertEqual(LocalCommand(utterance: "Go home."), .home)
        XCTAssertEqual(LocalCommand(utterance: "home"), .home)
        XCTAssertEqual(LocalCommand(utterance: "Please go home now"), .home)
        XCTAssertEqual(LocalCommand(utterance: "Scroll down."), .scrollDown)
        XCTAssertEqual(LocalCommand(utterance: "scroll up, please"), .scrollUp)
    }

    func testChineseLocalCommands() {
        for stop in ["停止", "停下", "取消", "算了", "别动"] {
            XCTAssertEqual(LocalCommand(utterance: stop), .stop, stop)
        }
        for home in ["回桌面", "返回桌面", "回到桌面"] {
            XCTAssertEqual(LocalCommand(utterance: home), .home, home)
        }
        XCTAssertEqual(LocalCommand(utterance: "往下滑"), .scrollDown)
        XCTAssertEqual(LocalCommand(utterance: "往上滑"), .scrollUp)
    }

    func testClearMemoryCommands() {
        for phrase in [
            "清除记忆", "清空记忆", "重置记忆", "忘记刚才", "新任务", "重新开始",
            "清除记忆。", "清空记忆！",
            "clear memory", "Clear memory!", "please clear memory",
            "reset memory", "Reset memory.",
            "new task", "Okay, new task please",
        ] {
            XCTAssertEqual(LocalCommand(utterance: phrase), .clearMemory, phrase)
        }
    }

    func testACommandInsideALongerInstructionIsNotLocal() {
        for utterance in ["stop the timer", "cancel my alarm for tomorrow", "scroll down and tap Save", "go home and open Maps",
                          "open the Home app", "don't stop", "go back", "back", "please", "",
                          "create a new task in Reminders", "clear memory cache in Settings", "帮我建一个新任务提醒"] {
            XCTAssertNil(LocalCommand(utterance: utterance), utterance)
        }
    }
}
