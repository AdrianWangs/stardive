import StardiveProtocol

/// Turns streamed model text into actions as soon as each line is complete.
///
/// Feed it the text deltas in order. A line ends at any newline ("\n", "\r\n" or "\r"); lines
/// that are not actions are skipped (see `ActionLine.parse`). A line holding several actions is
/// read as all of them when they are run together after a number, as in "tap 38tap_xy 376 905"
/// (Cerebras sometimes drops the newline between them), or separated by "," or ";", as in
/// "tap 37, tap 40". The text of `type`, `say`, `open`, `confirm` and `done` is never split.
public struct ActionLineParser: Sendable {
    private var pending = ""
    private var inThinkBlock = false
    private var inScriptBlock = false
    private var scriptBraceDepth = 0
    private var scriptBuffer: [String] = []

    public init() {}

    /// Adds a text delta and returns the actions on the lines it completed, in order.
    public mutating func feed(_ delta: String) -> [Action] {
        pending += delta
        var actions: [Action] = []
        while let newline = pending.firstIndex(where: \.isNewline) {
            actions += processLine(pending[..<newline])
            pending.removeSubrange(...newline)
        }
        return actions
    }

    /// Parses the final line, which the stream ended without terminating, and clears it.
    public mutating func finish() -> [Action] {
        defer {
            pending = ""
            inThinkBlock = false
            inScriptBlock = false
            scriptBraceDepth = 0
            scriptBuffer = []
        }
        var actions = processLine(pending[...])
        if inScriptBlock {
            let body = scriptBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                actions.append(.runScript(body))
            }
        }
        return actions
    }

    private mutating func processLine(_ rawLine: Substring) -> [Action] {
        let visible = stripThinkBlocks(from: rawLine)
        guard !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        let visibleSlice = visible[...]
        if inScriptBlock {
            return consumeScriptLine(visible)
        }
        if let start = Self.scriptBlockStart(onLine: visibleSlice) {
            if let closed = start.closedInline {
                return closed.isEmpty ? [] : [.runScript(closed)]
            }
            inScriptBlock = true
            scriptBraceDepth = start.openDepth
            scriptBuffer = start.initialBody.isEmpty ? [] : [start.initialBody]
            return []
        }
        return Self.actions(onLine: visibleSlice)
    }

    /// Removes `<think>...</think>` reasoning blocks (both inline and multi-line, case-insensitive)
    /// so models that leak chain-of-thought into `delta.content` never execute stray actions inside
    /// their thinking block.
    private mutating func stripThinkBlocks(from rawLine: Substring) -> String {
        let text = String(rawLine)
        var cursor = text.startIndex
        var kept = ""
        while cursor < text.endIndex {
            if inThinkBlock {
                if let closeRange = text.range(of: "</think>", options: .caseInsensitive, range: cursor..<text.endIndex) {
                    inThinkBlock = false
                    cursor = closeRange.upperBound
                } else {
                    return kept
                }
            } else {
                if let openRange = text.range(of: "<think>", options: .caseInsensitive, range: cursor..<text.endIndex) {
                    kept += text[cursor..<openRange.lowerBound]
                    inThinkBlock = true
                    cursor = openRange.upperBound
                } else {
                    kept += text[cursor..<text.endIndex]
                    return kept
                }
            }
        }
        return kept
    }

    private mutating func consumeScriptLine(_ line: String) -> [Action] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            return []
        }
        let scan = Self.scanBraces(in: line, initialDepth: scriptBraceDepth)
        if let closingIndex = scan.closedAt {
            let beforeClose = String(line[..<closingIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !beforeClose.isEmpty {
                scriptBuffer.append(beforeClose)
            }
            let body = scriptBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            inScriptBlock = false
            scriptBraceDepth = 0
            scriptBuffer = []
            var emitted: [Action] = body.isEmpty ? [] : [.runScript(body)]
            let trailing = line[line.index(after: closingIndex)...]
            if !trailing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emitted += Self.actions(onLine: trailing)
            }
            return emitted
        }
        scriptBraceDepth = scan.depth
        scriptBuffer.append(line)
        return []
    }

    private struct ScriptStart {
        let openDepth: Int
        let initialBody: String
        let closedInline: String?
    }

    private static func scriptBlockStart(onLine rawLine: Substring) -> ScriptStart? {
        var text = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        // Strip leading list bullets/numbering and markdown backticks/asterisks before checking `script {`.
        while let first = text.first, "-*•‣◦·–—>` ".contains(first) {
            text = text.dropFirst()
        }
        if let digits = text.prefixMatch(of: #/^\d{1,3}[.):]\s*/#) {
            text = text[digits.range.upperBound...]
        }
        let keyword = text.prefix { $0.isASCII && ($0.isLetter || $0 == "_" || $0 == "-") }
        guard keyword.lowercased() == "script" else { return nil }
        var rest = text.dropFirst(keyword.count).drop { $0.isWhitespace }
        if rest.first == ":" { rest = rest.dropFirst().drop { $0.isWhitespace } }
        guard rest.first == "{" else { return nil }
        let afterBrace = String(rest.dropFirst())
        let scan = scanBraces(in: afterBrace, initialDepth: 1)
        if let closingIndex = scan.closedAt {
            let inline = String(afterBrace[..<closingIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            return ScriptStart(openDepth: 0, initialBody: "", closedInline: inline)
        }
        return ScriptStart(
            openDepth: scan.depth,
            initialBody: afterBrace.trimmingCharacters(in: .whitespacesAndNewlines),
            closedInline: nil
        )
    }

    private static func scanBraces(in line: String, initialDepth: Int) -> (depth: Int, closedAt: String.Index?) {
        var depth = initialDepth
        var inQuote: Character?
        var escaped = false
        for index in line.indices {
            let ch = line[index]
            if let q = inQuote {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == q || (q == "\u{201C}" && ch == "\u{201D}") || (q == "\u{2018}" && ch == "\u{2019}") {
                    inQuote = nil
                }
                continue
            }
            if ch == "\"" || ch == "'" || ch == "\u{201C}" || ch == "\u{2018}" {
                inQuote = ch
                continue
            }
            if ch == "#" { break }
            if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth <= 0 {
                    return (0, index)
                }
            }
        }
        return (depth, nil)
    }

    private static let keywords: Set<String> = [
        "tap", "tap_xy", "tap_text", "scroll_to_text", "double_tap", "long_press",
        "clear_text", "type", "enter", "swipe", "home", "open", "open_url", "wait",
        "plan", "note", "need_help", "load_script_guide", "load_script",
        "run_script", "script", "save_skill", "confirm", "say", "done",
        "click", "click_xy", "click_text", "press", "input", "input_text", "enter_text",
        "launch", "launch_app", "open_app", "press_enter", "return", "submit",
        "go_home", "press_home", "scroll", "go_back", "navigate_back",
    ]

    /// The actions on `line`: the pieces of a split line when there are two or more and every
    /// one parses, or else the line read as one action, or none.
    ///
    /// A line that reads as one action carrying text is kept whole. Any other single action is
    /// still tried as a split, since `ActionLine.parse` takes ", tap 40" after "tap 37" for a note.
    private static func actions(onLine line: Substring) -> [Action] {
        let whole = ActionLine.parse(String(line))
        if let whole, carriesText(whole) { return [whole] }
        let pieces = split(line)
        if pieces.count > 1 {
            let actions = pieces.compactMap { ActionLine.parse(String($0)) }
            if actions.count == pieces.count { return actions }
        }
        return whole.map { [$0] } ?? []
    }

    /// `line` cut before each keyword that directly follows a digit, or follows "," or ";" and
    /// any spaces.
    private static func split(_ line: Substring) -> [Substring] {
        var pieces: [Substring] = []
        var start = line.startIndex
        var index = line.startIndex
        while index < line.endIndex {
            var next = line.index(after: index)
            if line[index] == "," || line[index] == ";" {
                next = line[next...].firstIndex { !$0.isWhitespace } ?? line.endIndex
            } else if !line[index].isNumber {
                index = next
                continue
            }
            if next < line.endIndex, startsWithKeyword(line[next...]) {
                pieces.append(line[start..<next])
                start = next
            }
            index = next
        }
        pieces.append(line[start...])
        return pieces
    }

    private static func carriesText(_ action: Action) -> Bool {
        switch action {
        case .type, .say, .open, .openURL, .tapText, .scrollToText, .plan, .note, .needHelp, .runScript, .saveSkill, .confirm, .done: true
        default: false
        }
    }

    private static func startsWithKeyword(_ text: Substring) -> Bool {
        let word = text.prefix { $0.isLetter || $0 == "_" }.lowercased()
        return keywords.contains(word)
    }
}
