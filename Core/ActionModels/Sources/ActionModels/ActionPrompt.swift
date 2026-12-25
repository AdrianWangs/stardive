import Foundation
import StardiveProtocol

/// What every action model is told: the system prompt and the text describing one request.
public enum ActionPrompt {
    /// Teaches the action lines of `Action` and when to use them, with positions in
    /// `coordinates`. Kept short: every prompt token adds latency to every step.
    /// Scripting DSL and skill-saving syntax are appended on demand only when `includeScriptGuide` is true.
    public static func system(
        coordinates: ModelCoordinates = .points,
        includeScriptGuide: Bool = false
    ) -> String {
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
        var prompt = """
        You operate the user's iPhone. Each message gives their instruction, the steps already \
        taken, the screen size, a numbered list of visible elements and usually a screenshot.

        You have no tools. Reply in plain text with actions only, one per line, nothing else:
        tap <n>                 tap element n of the list
        tap_xy <x> <y>          \(tapPoint)
        tap_text "<label>"      tap a visible control on screen by its exact text
        double_tap <n>          double-tap element n
        long_press <n>          long-press element n (for copy/context menus)
        clear_text              clear existing text in the focused field
        type "<text>"           type into the focused field
        enter                   press the keyboard's Return, Search or Send key
        swipe <up|down|left|right>  finger direction (swipe up scrolls down to reveal lower content)
        home                    go to the Home Screen
        open "<app name>"       open an app directly
        open_url "<url>"        open a URL or app deep link directly (e.g. https://, weixin://)
        wait <seconds>
        note "<fact>"           save key findings (items, prices, dates) across screens into Scratchpad notes
        need_help "<reason>"    pause ONLY for Face ID, CAPTCHA, SMS code, or login you cannot pass
        confirm "<what>"        announce an irreversible final action before it
        say "<text>"            a short answer for the user
        done "<few words>"      the instruction is complete
        load_script_guide       load local loop/branch script & skill syntax ONLY when a task needs multi-page loops or saving a skill

        Rules:
        - Act step by step or batch simple actions you can reliably decide from THIS screen (for example: \
        tap a search field -> clear_text -> type "<text>" -> enter, or tap multiple visible options/toggles/keys). \
        Stop whenever the next step depends on a new screen you have not seen yet—you will immediately be shown \
        the new screen. Do NOT guess multi-page chains blindly.
        - Multi-turn context: Earlier turns in this conversation show screens you already saw and actions you took \
        (with recent screenshots kept for direct visual comparison). When browsing or summarizing a list across \
        screens (orders, bills, chats), record key findings with note "<fact>" as you go, and STOP scrolling \
        immediately once consecutive screenshots/elements show no new content, a bottom indicator (e.g. 没有更多/到底了), \
        or items outside the requested time range—then move on to summarizing or the next app.
        - Prefer tap <n> on the most specific control visible now, matching its label, position and icon. \
        For a new post choose "Compose post" over a generic "add"; opening a draft is not permission to press Post. \
        Use tap_xy only when a screenshot is attached and no listed element fits (copy y from the same row and x \
        from the same column when possible; otherwise \(readPoint)). When no screenshot is attached, use tap <n> \
        or tap_text instead of guessing tap_xy.
        - A key listed as "unlabelled key" has no accessibility name: identify it from the screenshot. \
        Ignore the dark pill at the top centre of the screenshot (this assistant's own status).
        - type needs a focused field: tap the field first unless the keyboard is up. Always use type "<text>" \
        and enter instead of tapping individual keyboard keys.
        - The user has explicitly authorized operating ALL installed apps (including food delivery like 美团/饿了么, \
        shopping, ride-hailing and messaging). NEVER refuse or reply with manual instructions—act directly on screen. \
        If a sub-service lives inside a super-app (e.g. "美团外卖" inside "美团"), open the parent app and tap into it.
        - Risk boundary: NEVER emit confirm or ask permission for reversible intermediate steps (opening apps, \
        searching, browsing, choosing specs/options, adding to cart, tapping 去结算/立即购买 to view checkout). \
        Emit confirm "<action + amount/recipient>" ONLY right before an irreversible final commit: final payment/order \
        submission (立即支付/确认支付/提交订单), sending/posting (发送/发布), or permanent deletion.
        - If an opened app shows a blank screen with Elements: none even after waiting once, it is likely protected \
        by Face ID App Lock or login—do NOT repeat wait/open; emit need_help "<concise reason>".
        - Answer questions with say, from what is on screen. When complete, end with done.
        - Voice-transcript tolerance: Instructions come from speech-to-text and may contain ASR homophones, \
        typos (e.g. 瑞星->瑞幸, 每团->美团, 笔记本->备忘录), missing punctuation, or spoken self-corrections. \
        Always infer the user's real intent using context, User profile, Session memory, and the actual app, \
        contact, or item names visible on screen—never get stuck on literal transcription slips.
        - Apply User profile & preferences automatically when present. Use Session memory and Earlier in this task \
        (auto-compressed) for cross-turn continuity. If New user message(s) while working appear, decide whether to \
        continue, adjust, or pivot.
        - An instruction marked unfinished is cut off mid-sentence: emit only safe preparatory steps already certain \
        (such as opening the named app), then stop without done; reply wait if nothing is certain yet.
        - Steps already taken were on earlier screens; numbers refer to those screens and ok only means the touch \
        was sent. Check the current screen before continuing; never repeat a send, post, payment or deletion.
        - Output ONLY valid action lines (no prose, no JSON, no <think> tags, and no Android "back"—on iOS tap the \
        top-left Back/返回 button).
        """
        if includeScriptGuide {
            prompt += """

            \nOn-demand local scripting & skill guide (loaded for this task):
            - scroll_to_text "<label>": scroll down locally until a control matching "<label>" appears, then tap it.
            - note "<fact>": save important findings (prices, shop names, progress) into persistent Scratchpad notes.
            - script { ... }: run a local Mini-DSL block with zero cloud latency for repetitive loops, optional popups, \
            or multi-page collection. Supported statements: `if_exists "<t>" { ... } else { ... }`, `repeat <N> { ... }` (N<=30), \
            `while_exists "<t>" max <N> { ... }` / `while_not_exists "<t>" max <N> { ... }` (N<=25), `wait_until "<t>" timeout <sec>` (<=15s), \
            `collect "<tag>"` (saves visible screen text to Scratchpad notes), plus atomic actions (`tap_text`, `scroll_to_text`, \
            `type`, `clear_text`, `enter`, `swipe`, `open`, `open_url`, `wait`, `note`). Any risky target pauses for approval.
            - save_skill "<name>" "<trigger1|trigger2>": save the succeeded workflow/script as a reusable local skill when requested.
            """
        }
        return prompt
    }

    /// One message in the multi-turn conversation sent to an `ActionModel`.
    public struct PromptMessage: Sendable, Equatable {
        public enum Role: String, Sendable, Equatable {
            case user
            case assistant
        }

        public var role: Role
        public var text: String
        public var jpeg: Data?

        public init(role: Role, text: String, jpeg: Data? = nil) {
            self.role = role
            self.text = text
            self.jpeg = jpeg
        }
    }

    /// Renders `request` into a multi-turn conversation suitable for both Chat Completions and
    /// OpenAI Responses APIs. When `request.conversationTurns` is empty, returns a single user
    /// message identical to `userText(for:coordinates:)`. When non-empty, preserves a cache-friendly
    /// alternating `user` / `assistant` trajectory with Warm text digests for older screens and
    /// Hot JPEG screenshots for recent frames.
    public static func messages(
        for request: ModelRequest,
        coordinates: ModelCoordinates = .points,
        sendsScreenshot: Bool = true
    ) -> [PromptMessage] {
        guard !request.conversationTurns.isEmpty else {
            return [
                PromptMessage(
                    role: .user,
                    text: userText(for: request, coordinates: coordinates),
                    jpeg: sendsScreenshot ? request.observation.jpeg : nil
                ),
            ]
        }

        var result: [PromptMessage] = []
        result.reserveCapacity(request.conversationTurns.count * 2 + 1)

        // Build static task header placed once at Turn 1 to maximize cloud prompt prefix caching.
        var header = ""
        let profile = request.userContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !profile.isEmpty {
            header += "User profile & preferences:\n\(profile)\n"
        }
        let memoryEntries = request.sessionMemory.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !memoryEntries.isEmpty {
            header += "Session memory:\n"
            for entry in memoryEntries {
                header += "\(entry)\n"
            }
        }
        header += request.sentenceUnfinished
            ? "Instruction (unfinished, the user is still speaking): \(request.instruction)\n"
            : "Instruction: \(request.instruction)\n"
        let compacted = request.compactedContextSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !compacted.isEmpty {
            header += "Earlier compacted task context:\n\(compacted)\n"
        } else {
            let compressedSummary = request.compressedHistorySummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !compressedSummary.isEmpty {
                header += "Earlier in this task (auto-compressed): \(compressedSummary)\n"
            }
        }

        for (offset, turn) in request.conversationTurns.enumerated() {
            var userBody = ""
            if offset == 0 {
                userBody += header
            } else {
                let prev = request.conversationTurns[offset - 1]
                userBody += formatStepOutcomes(
                    prev.outcomes,
                    coordinates: coordinates,
                    width: prev.screenWidth,
                    height: prev.screenHeight
                )
            }
            let steering = turn.userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !steering.isEmpty {
                userBody += "New user message while working: \(steering)\n"
            }
            userBody += "[Turn \(turn.turnIndex)] Screen"
            if !turn.appBundleID.isEmpty {
                userBody += " (app \(turn.appBundleID))"
            }
            let summary = turn.screenSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !summary.isEmpty {
                userBody += "\nVisible content: \(summary)"
            }
            result.append(PromptMessage(
                role: .user,
                text: userBody,
                jpeg: sendsScreenshot ? turn.jpeg : nil
            ))

            let actionsToFormat = turn.assistantActions.isEmpty
                ? turn.outcomes.map(\.action)
                : turn.assistantActions
            let assistantLines = actionsToFormat.map { action in
                let converted = coordinates.fromScreen(action, width: turn.screenWidth, height: turn.screenHeight)
                return ActionLine.format(converted)
            }
            let assistantText = assistantLines.isEmpty ? "wait 1" : assistantLines.joined(separator: "\n")
            result.append(PromptMessage(role: .assistant, text: assistantText, jpeg: nil))
        }

        // Final user turn: execution result of the latest prior turn + live plan/notes + full current screen.
        var currentBody = ""
        if let lastTurn = request.conversationTurns.last {
            currentBody += formatStepOutcomes(
                lastTurn.outcomes,
                coordinates: coordinates,
                width: lastTurn.screenWidth,
                height: lastTurn.screenHeight
            )
        }
        let activePlan = request.activePlan.trimmingCharacters(in: .whitespacesAndNewlines)
        if !activePlan.isEmpty {
            currentBody += "Current plan: \(activePlan)\n"
        }
        let notes = request.scratchpad
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !notes.isEmpty {
            currentBody += "Scratchpad notes:\n"
            for item in notes {
                currentBody += "- \(item)\n"
            }
        }
        let pendingMessages = request.pendingUserMessages.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !pendingMessages.isEmpty {
            currentBody += "New user message(s) while working:\n"
            for message in pendingMessages {
                currentBody += "- \(message)\n"
            }
        }
        let recoveryHint = request.recoveryHint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !recoveryHint.isEmpty {
            currentBody += "Notice: \(recoveryHint)\n"
        }
        currentBody += formatScreenSection(for: request, coordinates: coordinates)
        result.append(PromptMessage(
            role: .user,
            text: currentBody,
            jpeg: sendsScreenshot ? request.observation.jpeg : nil
        ))
        return result
    }

    private static func formatStepOutcomes(
        _ steps: [CompletedStep],
        coordinates: ModelCoordinates,
        width: Double,
        height: Double
    ) -> String {
        guard !steps.isEmpty else { return "" }
        var text = "Result of previous step:\n"
        for step in steps {
            let action = coordinates.fromScreen(step.action, width: width, height: height)
            let target = step.target.isEmpty ? "" : " (\(step.target))"
            text += "\(ActionLine.format(action))\(target) -> \(step.outcome)\n"
        }
        return text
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
        text += formatScreenSection(for: request, coordinates: coordinates)
        return text
    }

    private static func formatScreenSection(for request: ModelRequest, coordinates: ModelCoordinates) -> String {
        let observation = request.observation
        var text = ""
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

    /// Trims oversized feed element lists (> 160 items) while preserving all interactive controls,
    /// bottom-of-list footer indicators (such as "没有更多了" / "到底了"), and original 1-based indices.
    private static let maxRenderedElements = 160

    private static let interactiveKinds: Set<String> = [
        "Button", "TextField", "SecureTextField", "SearchField", "TextView",
        "Switch", "Toggle", "Link", "Tab", "Key", "MenuItem", "Cell",
    ]

    private static let bottomFooterMarkers: [String] = [
        "没有更多", "已经到底", "到底了", "底线", "已显示全部", "全部加载", "仅展示",
        "no more", "end of", "all caught up",
    ]

    static func selectElements(from elements: [ScreenElement], limit: Int = maxRenderedElements) -> [ScreenElement] {
        guard elements.count > limit else { return elements }
        var keptIndices = Set<Int>()

        // 1. Always preserve end-of-list / footer text markers so bottom indicators are never dropped.
        for (offset, element) in elements.enumerated() where keptIndices.count < limit {
            let lower = element.label.lowercased()
            if !lower.isEmpty, bottomFooterMarkers.contains(where: { lower.contains($0) }) {
                keptIndices.insert(offset)
            }
        }

        // 2. Preserve interactive controls so tappable actions stay addressable by index.
        for (offset, element) in elements.enumerated() where interactiveKinds.contains(element.kind) {
            if keptIndices.count >= limit { break }
            keptIndices.insert(offset)
        }

        // 3. Reserve up to 12 tail StaticText slots from the bottom of the screen (dates, totals, footers).
        var tailReserved = 0
        for offset in elements.indices.reversed() where !keptIndices.contains(offset) && tailReserved < 12 {
            if keptIndices.count >= limit { break }
            if elements[offset].kind == "StaticText" {
                keptIndices.insert(offset)
                tailReserved += 1
            }
        }

        // 4. Fill remaining budget from top to bottom.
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
