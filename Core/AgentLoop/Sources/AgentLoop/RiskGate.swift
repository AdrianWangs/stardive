import StardiveProtocol

/// The deterministic check, outside the model, for actions that send, post, pay, buy or delete.
/// The loop runs a cancellable countdown before any action this gate flags, whether or not the
/// model asked for one with `confirm`.
///
/// Taps are judged by every listed element under the point touched (the centre of the element
/// for `tap`), because a tap on the price text inside a "Pay" button presses the button. An
/// element's label and identifier are split into words, so "sendButton" and "Place Order" match
/// and "Posts" or "Payments" do not. Three kinds of element are never flagged, and a tap aimed
/// at one is never risky: keys (the keyboard's and Calculator's "Delete" erase a character),
/// text fields (tapping "Reply" or "Message" only focuses it) and switches. A label longer than
/// `longestControlName` words is content, such as a mail preview that happens to say "confirm",
/// and only its identifier is checked.
///
/// `enter` has no target element, and whether Return sends depends on the app. It is flagged
/// when the observed screen looks like a place where Return commits something: a control named
/// for sending or paying is visible (including a keyboard Return key that reads "Send"), or a
/// text field is named like a message box ("Message", "iMessage", "Reply", "Add a comment").
/// A text field's label is read whatever its length, because a phone client may append the
/// field's contents to its name ("Message (the draft so far)").
/// A search field on a screen with none of those is not flagged, so ordinary searches run
/// without a countdown. Where Return only adds a line (iMessage) the countdown is a false alarm
/// that costs three seconds; that is the side this gate errs on.
enum RiskGate {
    /// What is about to happen, when `action` needs a countdown; nil when it does not.
    static func risk(of action: Action, in observation: Observation) -> String? {
        switch action {
        case .tap, .tapPoint, .doubleTap, .longPress:
            guard let target = observation.target(of: action), !isNeverRisky(target),
                  !isSafeIntermediate(target),
                  let point = observation.point(of: action),
                  let risky = observation.elements(atX: point.x, y: point.y).first(where: { element in
                      !isNeverRisky(element)
                          && !isSafeIntermediate(element)
                          && (names(of: element).contains { mentions($0, committing) || mentions($0, deleting) }
                              || matchesChinese(element, keywords: chineseCommitting + chineseDeleting))
                  })
            else { return nil }
            return "Tap \(risky.label.isEmpty ? risky.identifier : risky.label)"
        case .enter:
            return commitsOnReturn(observation) ? "Send with the Return key" : nil
        default:
            return nil
        }
    }

    static let longestControlName = 6

    /// Words and phrases that name sending, posting, paying or buying.
    private static let committing: [[String]] = [
        ["send"], ["resend"], ["post"], ["repost"], ["reply"], ["tweet"], ["retweet"], ["publish"], ["submit"],
        ["pay"], ["buy"], ["purchase"], ["subscribe"], ["donate"], ["checkout"], ["transfer"], ["confirm"],
        ["place", "order"], ["order", "now"], ["complete", "order"],
    ]

    /// Words that name destroying something.
    private static let deleting: [[String]] = [["delete"], ["remove"], ["erase"], ["trash"]]

    /// Words in a text field's name that mark it as a message or comment box.
    private static let messaging: [[String]] = [
        ["message"], ["imessage"], ["reply"], ["comment"], ["chat"], ["send"], ["post"], ["tweet"],
    ]

    /// Maximum character length for a Chinese button label to be treated as a control name rather
    /// than body content (such as a restaurant title or order history preview).
    private static let maxChineseControlLength = 16

    /// Reversible intermediate Chinese buttons that MUST NOT trigger confirmation (entering cart,
    /// picking options, navigating into checkout/order-review page, searching, filtering, liking).
    private static let safeChineseIntermediate: [String] = [
        "加入购物车", "加购", "选好了", "去结算", "立即购买", "领券购买", "去下单",
        "搜索", "筛选", "收藏", "点赞", "关注", "浏览", "下一步",
    ]

    /// Multi-word English intermediate shopping buttons that enter cart/checkout without charging.
    private static let safeEnglishIntermediate: [[String]] = [
        ["add", "to", "cart"], ["add", "to", "bag"], ["go", "to", "cart"], ["view", "cart"],
    ]

    /// Chinese verbs for final irreversible commits (sending, posting, final payment, placing order).
    /// Intentionally excludes intermediate steps like "去结算", "选好了", "加入购物车", "立即购买".
    private static let chineseCommitting: [String] = [
        "提交订单", "确认订单", "立即支付", "确认支付", "去支付", "立即付款", "确认付款", "去付款",
        "免密支付", "买单", "确认购买", "立即下单", "确认下单", "确认提交",
        "发送", "发布", "发表", "确认发送", "转账", "确认转账",
    ]

    /// Chinese verbs for destructive actions.
    private static let chineseDeleting: [String] = [
        "删除", "确认删除", "清空", "移除", "注销",
    ]

    /// Chinese text-field hints that indicate Return/Enter sends a message or comment.
    private static let chineseMessaging: [String] = [
        "发消息", "发送消息", "评论", "回复", "发私信",
    ]

    private static func isNeverRisky(_ element: ScreenElement) -> Bool {
        element.isKey || element.isTextInput || element.isToggle
    }

    private static func isSafeIntermediate(_ element: ScreenElement) -> Bool {
        let label = element.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return false }
        // Never exempt an element whose visible label contains an explicit final commit or delete verb.
        if (chineseCommitting + chineseDeleting).contains(where: { label.contains($0) }) {
            return false
        }
        if label.count <= maxChineseControlLength,
           safeChineseIntermediate.contains(where: { label == $0 || label.hasPrefix($0) }) {
            return true
        }
        let labelWords = words(in: label)
        if labelWords.count <= longestControlName, mentions(labelWords, safeEnglishIntermediate) {
            return true
        }
        return false
    }

    private static func commitsOnReturn(_ observation: Observation) -> Bool {
        observation.elements.contains { element in
            let vocabulary = element.isTextInput ? messaging : committing
            let chinese = element.isTextInput ? chineseMessaging : chineseCommitting
            return !element.isToggle
                && !isSafeIntermediate(element)
                && (names(of: element).contains { mentions($0, vocabulary) }
                    || matchesChinese(element, keywords: chinese))
        }
    }

    private static func matchesChinese(_ element: ScreenElement, keywords: [String]) -> Bool {
        let label = element.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let labelIsControlName = !label.isEmpty && (element.isTextInput || label.count <= maxChineseControlLength)
        let candidates = [labelIsControlName ? label : "", element.identifier]
        return candidates.contains { text in
            !text.isEmpty && keywords.contains { text.contains($0) }
        }
    }

    /// The word lists that name an element: its label, unless that is long enough to be
    /// content and the element is not a text field, and its identifier.
    private static func names(of element: ScreenElement) -> [[String]] {
        let label = words(in: element.label)
        let labelIsAName = label.count <= longestControlName || element.isTextInput
        return [labelIsAName ? label : [], words(in: element.identifier)]
    }

    /// Whether `words` contains one of `phrases` as consecutive whole words.
    private static func mentions(_ words: [String], _ phrases: [[String]]) -> Bool {
        phrases.contains { phrase in
            guard words.count >= phrase.count else { return false }
            return (0...(words.count - phrase.count)).contains { Array(words[$0..<($0 + phrase.count)]) == phrase }
        }
    }

    /// Lower-case words of a label or identifier, split at punctuation, spaces and camel-case
    /// humps: "sendButton" gives ["send", "button"].
    static func words(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previousWasLowercase = false
        for character in text {
            let isWordCharacter = character.isLetter || character.isNumber
            if !current.isEmpty, !isWordCharacter || (character.isUppercase && previousWasLowercase) {
                words.append(current)
                current = ""
            }
            if isWordCharacter { current += character.lowercased() }
            previousWasLowercase = character.isLowercase
        }
        if !current.isEmpty { words.append(current) }
        return words
    }
}
