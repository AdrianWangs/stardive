import Foundation

/// Comparisons between transcripts of the same sentence at different moments. Case and
/// punctuation are ignored, since a recogniser revises both as it hears more.
enum Transcript {
    /// The words of `text` in lower case, without punctuation.
    static func words(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    static func sameWords(_ one: String, _ other: String) -> Bool {
        words(one) == words(other)
    }

    /// Whether `later` says everything `earlier` did and possibly more. The last word of
    /// `earlier` may have been cut off: "open Google Trans" is extended by "open Google Translate".
    static func extends(_ later: String, _ earlier: String) -> Bool {
        let earlier = words(earlier), later = words(later)
        guard let cutOff = earlier.last else { return true }
        guard later.count >= earlier.count, later[earlier.count - 1].hasPrefix(cutOff) else { return false }
        return Array(later.prefix(earlier.count - 1)) == Array(earlier.dropLast())
    }

    /// Whether `text` has enough spoken content to start a turn before the sentence ends:
    /// at least two space-separated words, or at least four CJK characters (scripts that do
    /// not separate words with spaces).
    static func hasEnoughForEarlyStart(_ text: String) -> Bool {
        if words(text).count >= 2 { return true }
        let cjkCount = text.unicodeScalars.filter(isCJK).count
        return cjkCount >= 4
    }

    /// Whether the last word of `transcript`, which may be cut off or about to be followed by
    /// more of a name, could be part of `name`: "open Google" ends inside "Google Translate",
    /// "open the calc" inside "Calculator", and "打开谷歌" inside "谷歌翻译".
    static func endsInside(_ transcript: String, name: String) -> Bool {
        guard let last = words(transcript).last else { return false }
        let nameWords = words(name)
        if nameWords.contains(where: { $0.hasPrefix(last) || last.hasPrefix($0) }) { return true }
        // In unspaced CJK text, a partial transcript ending with a prefix of the target name
        // (e.g. "打开谷歌" for "谷歌翻译") may still be waiting for the rest of the name.
        if last.unicodeScalars.contains(where: isCJK) {
            let trimmedName = nameWords.joined()
            guard !trimmedName.isEmpty else { return false }
            for count in 1...min(last.count, trimmedName.count) {
                if trimmedName.hasPrefix(String(last.suffix(count))) { return true }
            }
        }
        return false
    }

    /// Well-known complete Chinese app names that are unambiguous once spoken in full (unlike
    /// partial prefixes such as "谷歌" which may continue into "谷歌翻译"). Allows `open "微信"`
    /// etc. to launch immediately mid-sentence without waiting for trailing words.
    static func isCompleteUnambiguousChineseApp(_ app: String, in transcript: String) -> Bool {
        let trimmed = app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard completeChineseApps.contains(trimmed) else { return false }
        return transcript.contains(trimmed)
    }

    private static let completeChineseApps: Set<String> = [
        "微信", "支付宝", "小红书", "抖音", "淘宝", "京东", "拼多多",
        "高德地图", "滴滴出行", "大众点评", "瑞幸咖啡", "携程", "携程旅行",
        "哔哩哔哩", "美团外卖", "饿了么", "设置", "相机", "相册",
        "备忘录", "日历", "时钟", "天气", "计算器",
    ]

    /// Whether `text` is meaningless short filler/backchannel noise (e.g. "嗯", "好的", "uh",
    /// "hmm") that should be ignored ONLY while a background task is actively running in parallel
    /// non-interrupting mode.
    static func isActiveTaskFiller(_ text: String) -> Bool {
        let tokens = words(text)
        guard !tokens.isEmpty else { return true }
        let collapsed = tokens.map(collapseRepeatedCharacters)
        if collapsed.count == 2, collapsed[0] == "uh", collapsed[1] == "huh" { return true }
        return collapsed.allSatisfy { token in
            if activeTaskFillers.contains(token) { return true }
            if token.count == 1, let scalar = token.unicodeScalars.first, scalar.isASCII,
               CharacterSet.letters.contains(scalar) {
                return true
            }
            return false
        }
    }

    /// Whether a mid-task partial transcript begins with an urgent correction or halt cue
    /// (e.g. "不对", "别点", "等等", "换", "stop", "wait", "no") so smart-steering mode can freeze
    /// stale in-flight actions immediately before the user even finishes the sentence.
    static func isUrgentCorrectionCue(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isActiveTaskFiller(trimmed) else { return false }
        let lowered = trimmed.lowercased()
        if urgentChinesePrefixes.contains(where: { lowered.hasPrefix($0) }) {
            return true
        }
        if let first = words(lowered).first, urgentEnglishFirstWords.contains(first) {
            return true
        }
        return false
    }

    private static let urgentChinesePrefixes: [String] = [
        "停止", "停下", "停", "别", "不要", "不对", "不是", "错了", "搞错了",
        "等等", "等一下", "先别", "先等", "慢着", "换", "取消", "算了",
    ]

    private static let urgentEnglishFirstWords: Set<String> = [
        "stop", "wait", "no", "nope", "wrong", "cancel", "dont", "hold", "actually", "instead", "change",
    ]

    private static let activeTaskFillers: Set<String> = [
        // Chinese short fillers & backchannels
        "嗯", "啊", "哦", "噢", "呃", "额", "诶", "哎", "唉", "嘿", "喂",
        "哈", "呵", "嗯哼", "好", "好的", "好吧", "好呀", "好哦", "行", "行吧",
        // English short fillers & backchannels (after collapsing repeated letters)
        "uh", "um", "m", "hm", "mhm", "er", "erm", "ah", "oh", "ok", "okay", "ha", "haha", "hahaha",
    ]

    private static func collapseRepeatedCharacters(_ word: String) -> String {
        var result = ""
        result.reserveCapacity(word.count)
        for char in word where char != result.last {
            result.append(char)
        }
        return result
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
            true
        default:
            false
        }
    }
}
