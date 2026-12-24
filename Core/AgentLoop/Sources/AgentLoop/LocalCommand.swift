import Foundation

/// An utterance the loop acts on itself, at once, without asking the model.
///
/// A command is recognised only when it is the whole utterance after normalising: case and
/// punctuation are ignored, filler words ("please", "okay", "now", "just", "um", "uh") are
/// dropped and an immediately repeated word counts once, so "Stop!", "please stop" and
/// "stop stop stop" all stop. A longer instruction that merely contains a command, such as
/// "stop the timer" or "scroll down and tap Save", goes to the model.
///
/// "Go back" is deliberately absent: iOS has no universal back, so the model handles it.
enum LocalCommand: Equatable {
    /// Halt the current task and any countdown.
    case stop
    /// Press Home.
    case home
    /// Reveal content further down the page.
    case scrollDown
    /// Reveal content further up the page.
    case scrollUp
    /// Clear session memory and reset task context.
    case clearMemory

    init?(utterance: String) {
        switch Self.normalised(utterance) {
        case "stop", "stop it", "cancel", "cancel it", "cancel that", "never mind", "nevermind",
             "停止", "停", "停下", "取消", "算了", "别动":
            self = .stop
        case "home", "go home", "回桌面", "返回桌面", "回到桌面", "主屏幕", "回主页":
            self = .home
        case "scroll down", "往下滑", "向下滑", "下滑", "往下滚":
            self = .scrollDown
        case "scroll up", "往上滑", "向上滑", "上滑", "往上滚":
            self = .scrollUp
        case "clear memory", "reset memory", "new task",
             "清除记忆", "清空记忆", "重置记忆", "忘记刚才", "新任务", "重新开始":
            self = .clearMemory
        default:
            return nil
        }
    }

    private static let filler: Set<String> = ["please", "ok", "okay", "now", "just", "um", "uh"]

    /// Lower-case words joined by single spaces, without punctuation, filler or stutters.
    static func normalised(_ utterance: String) -> String {
        var words: [String] = []
        let spoken = utterance.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        for word in spoken.map(String.init) where !filler.contains(word) && word != words.last {
            words.append(word)
        }
        return words.joined(separator: " ")
    }
}
