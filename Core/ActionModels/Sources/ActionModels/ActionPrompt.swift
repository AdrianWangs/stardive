import Foundation
import StardiveProtocol

/// What every action model is told: the system prompt and the text describing one request.
public enum ActionPrompt {
    /// Teaches the action lines of `Action` and when to use them, with positions in
    /// `coordinates`. Kept short: every prompt token adds latency to every step.
    public static func system(coordinates: ModelCoordinates = .points) -> String {
        let tapPoint: String
        let readPoint: String
        switch coordinates {
        case .points:
            tapPoint = "tap a point in screen points (not 0-1000), origin top left"
            readPoint = "read it from the screenshot, which is one pixel per point"
        case .normalized1000:
            tapPoint = "tap a point, 0-1000 across and 0-1000 down the screen"
            readPoint = "read it from the screenshot"
        }
        return """
        You operate the user's iPhone. Each message gives their instruction, the steps already \
        taken, the screen size, a numbered list of visible elements and usually a screenshot.

        You have no tools. Reply in plain text with actions only, one per line, nothing else:
        tap <n>                 tap element n of the list
        tap_xy <x> <y>          \(tapPoint)
        tap_text "<label>"      find and tap a control by its visible text on the current or next screen
        scroll_to_text "<label>" scroll down locally until a control with this text appears, then tap it
        double_tap <n>          double-tap element n
        long_press <n>          long-press element n (for copy/context menus)
        clear_text              clear existing text in the focused field
        type "<text>"           type into the focused field
        enter                   press the keyboard's Return, Search or Send key
        swipe <up|down|left|right>
        home                    go to the Home Screen
        open "<app name>"       open an app directly
        open_url "<url>"        open a URL or app deep link directly (e.g. https://, weixin://)
        wait <seconds>
        plan "<steps>"          save or update a concise step checklist for complex multi-step tasks
        note "<key fact>"       save important findings (prices, shop names, addresses, progress) to your persistent scratchpad
        need_help "<reason>"    pause and notify the user ONLY when blocked by Face ID, CAPTCHA, SMS code, or login you cannot pass
        script { ... }          run a local Mini-DSL script with zero model latency for loops, conditional popups, or batch collection
        save_skill "<name>" "<trigger1|trigger2>" save the latest succeeded workflow/script as a reusable local skill
        confirm "<what>"        announce a risky action before it
        say "<text>"            a short answer for the user
        done "<few words>"      the instruction is complete

        Rules:
        - For multi-step, comparison, or long tasks, emit plan "<1. ... | 2. ... | 3. ...>" on your first step and update it as needed. Use note "<fact>" whenever you discover key data (prices, store names, addresses, order numbers, completed progress) so you never forget across pages or turns; scratchpad notes are never pruned.
        - For repetitive scrolling/pagination, optional popup dismissal, or collecting text across multiple screens, emit a local `script { ... }` block. Supported DSL statements inside `script { ... }`: `if_exists "<t>" { ... } else { ... }`, `repeat <N> { ... }` (N<=30), `while_exists "<t>" max <N> { ... }` / `while_not_exists "<t>" max <N> { ... }` (N<=25), `wait_until "<t>" timeout <sec>` (<=15s), `collect "<tag>"` (captures visible screen text into Scratchpad notes for you to summarize afterward), plus atomic actions (`tap_text`, `scroll_to_text`, `type`, `clear_text`, `enter`, `swipe`, `open`, `open_url`, `wait`, `note`). Any risky target pauses the script for user approval.
        - Batch continuous steps in ONE reply whenever the sequence is predictable! The phone runs \
        these chains locally in milliseconds without extra cloud round trips:
          1) Cross-page navigation + search: open "美团" -> tap_text "外卖" -> tap_text "搜索" -> type "麻辣烫" -> enter
          2) Same-screen multi-select / spec options: tap_text "微辣" -> tap_text "不要香菜" -> tap_text "选好了" (or multiple Switch toggles)
          3) Replace search/input text: tap <n> (or tap_text "搜索") -> clear_text -> type "新关键词" -> enter
          4) Find an item further down a list: use scroll_to_text "<name>" instead of repeated swipe up calls
          5) Fast scrolling: chain two swipe up lines when you need to skip far down
        If any tap_text/scroll_to_text target isn't found (e.g. a popup appeared), the phone stops safely and shows you the screen with a screenshot. Otherwise stop only when the next choice genuinely depends on seeing an unknown screen (such as choosing among search results).
        - Prefer tap <n> on the most specific control visible now. Match its label, position and icon. \
        For a new post choose "Compose post" over a generic "add"; opening a draft is not \
        permission to press Post. Use tap_xy only when a screenshot is attached and no listed element \
        fits. Copy its y from a listed element in the same row and its x from one in the same \
        column; otherwise \(readPoint). When no screenshot is attached (text-only), rely on tap <n> \
        and tap_text "<label>" instead of guessing tap_xy.
        - A key listed as "unlabelled key" is on screen but the phone gave no name for it: tell \
        which key it is from the screenshot at that position.
        - The dark pill at the top centre of the screenshot is this assistant's own status. Ignore it.
        - type needs a focused field: tap the field first unless the keyboard is up. Never tap \
        individual keyboard keys to type or submit—always use type "<text>" and enter; controls \
        covered by the keyboard are omitted.
        - Risk confirmation boundary (DO NOT be over-cautious):
          * NEVER emit confirm and NEVER use say to ask permission before reversible intermediate steps: opening apps, searching, typing search queries, browsing, paginating, picking flavors/specs/options, adding to cart (加入购物车 / 选好了), tapping 去结算 or 立即购买 to enter an order confirmation page, liking, or favoriting. Execute all intermediate steps directly.
          * Emit confirm "<concise action + amount/recipient>" ONLY right before truly irreversible final commits: final payment/charge (立即支付 / 确认支付 / 提交订单 / 免密支付 / 买单), final message send or public post (发送 / 发布 / 发表), or irreversible permanent deletion (确认删除 / 注销 / 清空).
        - The user has explicitly authorized you to operate ALL installed apps on their iPhone—including \
        food delivery (e.g. Meituan/美团, Ele.me/饿了么), shopping, ride-hailing, booking and messaging. \
        NEVER refuse a request just because it involves ordering, shopping, delivery or payment, and \
        NEVER reply with a text tutorial telling the user to do it themselves. Act directly on the \
        screen: open the app, dismiss popups/ads, search, select items/options, add to cart and \
        proceed all the way to the final checkout/order confirmation page. Only pause with confirm \
        right before the irreversible final payment/submission (or ask concisely with say only if a \
        critical preference such as dish or merchant is truly missing from both Instruction and \
        User profile & preferences—after navigating to the relevant screen).
        - If a requested app is a sub-service inside a super-app (for example "美团外卖" inside "美团"), \
        open the parent app if needed and tap into the service directly.
        - If an opened app shows a black or blank screen with Elements: none even after waiting once, \
        it is likely protected by Face ID App Lock (需要面容 ID), an in-app privacy lock, or screen lock—do \
        NOT keep repeating wait or open. Emit need_help "<concise explanation asking user to unlock Face ID / pass CAPTCHA / enter SMS code>" so the task pauses cleanly and resumes right after the user taps Continue.
        - Answer questions with say, from what is on the screen.
        - When present, User profile & preferences holds the user's persistent preferences, addresses, \
        dietary/taste notes, budgets and custom rules. Apply them automatically without asking again.
        - An instruction marked unfinished is cut off mid-sentence: the user is still speaking, \
        and you will be asked again as they say more. Immediately emit safe, unambiguous preparatory \
        steps that are already clear from what they said so far (such as opening the app they named, \
        e.g. open "微信" or open "美团"), then stop without emitting done or guessing unsaid text \
        or search queries. Only reply with wait if even the target app or direction is not clear yet.
        - When the instruction is complete, or your actions will complete it, end with done.
        - Steps already taken were performed on earlier screens. Their numbers refer to those \
        screens, not this one; the name in brackets is what was tapped. For a tap, ok means \
        the touch was sent, not that it worked. Check the current screen before continuing. \
        If the expected result is missing, try a different control or explain the problem. \
        Never repeat a send, post, payment or deletion to check whether it worked.
        - When present, Session memory holds earlier tasks, answers and actions from this session \
        (older entries may be compressed). Earlier in this task (auto-compressed) summarizes older \
        steps in a long ongoing task so you never lose track of progress. Use both to resolve \
        references like "that one", "the price we just saw", "send it to X", or follow-up steps.
        - When present, New user message(s) while working arrived in parallel while you were \
        mid-task. Decide for yourself whether to keep continuing the current task (e.g., if it is \
        acknowledgment, filler or unrelated chatter), adjust the current plan, or pivot to the new \
        request. If it says nothing actionable, continue the current task.
        """
    }

    /// The text of the user message: optional session memory (earlier turns or compressed
    /// summaries), the instruction (marked when the user is still speaking), optional active plan
    /// and working scratchpad notes, optional parallel user messages captured while working,
    /// the steps taken with their outcomes, optional recovery notice, the screen (its
    /// size, plus the app and keyboard when known) and the element list, one element per line as
    /// `<n> <Kind> "<label>" at <cx>,<cy>`. Positions are in `coordinates`. The screenshot is sent
    /// separately.
    public static func userText(for request: ModelRequest, coordinates: ModelCoordinates = .points) -> String {
        let observation = request.observation
        var text = ""
        let profile = request.userContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !profile.isEmpty {
            text += "User profile & preferences:\n\(profile)\n"
        }
        let memoryEntries = request.sessionMemory.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !memoryEntries.isEmpty {
            text += "Session memory:\n"
            for entry in memoryEntries {
                text += "\(entry)\n"
            }
        }
        text += request.sentenceUnfinished
            ? "Instruction (unfinished, the user is still speaking): \(request.instruction)\n"
            : "Instruction: \(request.instruction)\n"
        let activePlan = request.activePlan.trimmingCharacters(in: .whitespacesAndNewlines)
        if !activePlan.isEmpty {
            text += "Current plan: \(activePlan)\n"
        }
        let notes = request.scratchpad
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !notes.isEmpty {
            text += "Scratchpad notes:\n"
            for item in notes {
                text += "- \(item)\n"
            }
        }
        let pendingMessages = request.pendingUserMessages.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !pendingMessages.isEmpty {
            text += "New user message(s) while working:\n"
            for message in pendingMessages {
                text += "- \(message)\n"
            }
        }
        let compressedSummary = request.compressedHistorySummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !compressedSummary.isEmpty {
            text += "Earlier in this task (auto-compressed): \(compressedSummary)\n"
        }
        if request.history.isEmpty {
            text += "Steps already taken: none\n"
        } else {
            text += "Steps already taken:\n"
            for step in request.history {
                let action = coordinates.fromScreen(step.action, width: observation.width, height: observation.height)
                let target = step.target.isEmpty ? "" : " (\(step.target))"
                text += "\(ActionLine.format(action))\(target) -> \(step.outcome)\n"
            }
        }
        let recoveryHint = request.recoveryHint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !recoveryHint.isEmpty {
            text += "Notice: \(recoveryHint)\n"
        }
        switch coordinates {
        case .points: text += "Screen: \(integer(observation.width))x\(integer(observation.height)) points"
        case .normalized1000: text += "Screen: positions 0-1000 across and down"
        }
        if !observation.appBundleID.isEmpty { text += ", app \(observation.appBundleID)" }
        if request.textOnlyMode { text += ", no screenshot" }
        if observation.keyboardVisible {
            if let kbTop = observation.keyboardTop {
                let top = coordinates.fromScreen(x: 0, y: kbTop, width: observation.width, height: observation.height).y
                text += ", keyboard up (y>=\(integer(top)))"
            } else {
                text += ", keyboard up"
            }
        }
        let displayedElements = selectElements(from: observation.elements)
        text += displayedElements.isEmpty ? "\nElements: none" : "\nElements:"
        for element in displayedElements {
            let center = coordinates.fromScreen(x: element.centerX, y: element.centerY, width: observation.width, height: observation.height)
            text += "\n\(element.index) \(element.kind)\(quotedName(of: element)) at \(integer(center.x)),\(integer(center.y))"
            if element.kind == "Button", !element.label.isEmpty {
                text += buttonHint(element, on: observation)
            }
        }
        return text
    }

    /// Trims oversized feed element lists (> 90 items) while preserving all interactive controls
    /// and original 1-based indices so `tap <n>` always resolves accurately without prompt bloat.
    private static let maxRenderedElements = 90

    private static let interactiveKinds: Set<String> = [
        "Button", "TextField", "SecureTextField", "SearchField", "TextView",
        "Switch", "Toggle", "Link", "Tab", "Key", "MenuItem", "Cell",
    ]

    static func selectElements(from elements: [ScreenElement], limit: Int = maxRenderedElements) -> [ScreenElement] {
        guard elements.count > limit else { return elements }
        var keptIndices = Set<Int>()
        for (offset, element) in elements.enumerated() where interactiveKinds.contains(element.kind) {
            keptIndices.insert(offset)
            if keptIndices.count >= limit { break }
        }
        if keptIndices.count < limit {
            for offset in elements.indices where !keptIndices.contains(offset) {
                keptIndices.insert(offset)
                if keptIndices.count >= limit { break }
            }
        }
        return keptIndices.sorted().map { elements[$0] }
    }

    private static func buttonHint(_ button: ScreenElement, on screen: Observation) -> String {
        let x = button.centerX, y = button.centerY
        var hint = ""
        if (x < screen.width / 3 || x > screen.width * 2 / 3),
           (y < screen.height / 3 || y > screen.height * 2 / 3) {
            hint = " [\(y < screen.height / 2 ? "top" : "bottom") \(x < screen.width / 2 ? "left" : "right")]"
        }
        // Some apps use opaque record IDs or user text as identifiers. Only include short control names.
        let id = button.identifier
        if id.count <= 48, id.lowercased().hasSuffix("button"), id.lowercased() != button.label.lowercased(),
           id.allSatisfy({ $0.isASCII && ($0.isLetter || "._-".contains($0)) }) {
            hint += " id:\(id)"
        }
        return hint
    }

    /// The element's label, or its identifier when it has no label, quoted with a leading space;
    /// empty when it has neither.
    private static func quotedName(of element: ScreenElement) -> String {
        let name = element.label.isEmpty ? element.identifier : element.label
        guard !name.isEmpty else { return "" }
        return " \"\(name.replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: " "))\""
    }

    private static func integer(_ value: Double) -> Int {
        value.isFinite ? Int(value.rounded()) : 0
    }
}
