import Foundation
import StardiveProtocol

/// Reads and writes one action in the line format documented on `Action`.
///
/// Parsing is tolerant of how models actually write: it ignores case, leading bullets and
/// numbering ("- ", "1. ", "2) "), Markdown backticks and asterisks, trailing punctuation,
/// "tap #12", "tap(12)", "tap <12>", "tap_xy 376, 870", "tap_xy(376, 870)", "type: ...", straight or
/// typographic quotes and backslash escapes inside them. A short note after an action, such as
/// "tap 12 (the 7 key)", is ignored, but prose that merely starts with a keyword, such as
/// "tap 12 would be the 7 key" or "Type the number", is not an action.
public enum ActionLine {
    /// Parses one line of model output, or returns nil when the line is not an action.
    ///
    /// Arguments: `tap` takes an element number of at least 1, or two numbers, which make it a
    /// point tap; `type` requires quoted text; `open`, `confirm`, `say` and `done` take quoted or
    /// bare text; `done` and `confirm` may have none; `wait` takes seconds, optionally followed by
    /// "s" or "seconds", and means 1 second when bare.
    public static func parse(_ line: String) -> Action? {
        var text = stripDecorations(Substring(line))
        if text.first == "{", text.last == "}" {
            return parseJSONAction(text)
        }
        let keyword = text.prefix { $0.isASCII && ($0.isLetter || $0 == "_" || $0 == "-") }
        text = text.dropFirst(keyword.count)
        guard !keyword.isEmpty, startsWithSeparator(text) else { return nil }
        var argument = text.drop { $0.isWhitespace }
        if argument.first == ":" { argument = argument.dropFirst().drop { $0.isWhitespace } }
        argument = unwrapParentheses(argument)

        switch keyword.lowercased() {
        case "tap", "click", "press":
            return tap(stripNamedParameter(argument, names: ["element", "index", "id", "n", "target"]))
        case "tap_xy", "tap-xy", "tapxy", "click_xy", "click-xy", "clickxy":
            return point(argument).map { .tapPoint(x: $0.x, y: $0.y) }
        case "tap_text", "tap-text", "taptext", "click_text", "click-text", "clicktext":
            let value = stripNamedParameter(argument, names: ["label", "text", "name", "target"])
            return textArgument(value).flatMap { $0.isEmpty ? nil : .tapText(label: $0) }
        case "scroll_to_text", "scroll-to-text", "scrolltotext":
            let value = stripNamedParameter(argument, names: ["label", "text", "name", "target", "query"])
            return textArgument(value).flatMap { $0.isEmpty ? nil : .scrollToText(label: $0) }
        case "double_tap", "double-tap", "doubletap":
            let value = stripNamedParameter(argument, names: ["element", "index", "id", "n", "target"])
            return elementIndex(value).map { .doubleTap(element: $0) }
        case "long_press", "long-press", "longpress":
            let value = stripNamedParameter(argument, names: ["element", "index", "id", "n", "target"])
            return elementIndex(value).map { .longPress(element: $0) }
        case "clear_text", "clear-text", "cleartext", "clear":
            return isNote(argument) ? .clearText : nil
        case "type", "input", "input_text", "input-text", "enter_text", "enter-text":
            let value = stripNamedParameter(argument, names: ["text", "value", "content"])
            return quoted(value).map { .type(text: $0) }
        case "enter", "press_enter", "press-enter", "return", "submit":
            return isNote(argument) ? .enter : nil
        case "home", "go_home", "go-home", "press_home", "press-home":
            return isNote(argument) ? .home : nil
        case "swipe":
            return swipe(stripNamedParameter(argument, names: ["direction", "dir"]))
        case "scroll":
            return scroll(stripNamedParameter(argument, names: ["direction", "dir"]))
        case "go_back", "go-back", "navigate_back", "navigate-back":
            return isNote(argument) ? .swipe(.right) : nil
        case "open", "launch", "launch_app", "launch-app", "open_app", "open-app":
            let value = stripNamedParameter(argument, names: ["app", "name", "app_name", "target"])
            return textArgument(value).flatMap { $0.isEmpty ? nil : .open(app: $0) }
        case "open_url", "open-url", "openurl":
            let value = stripNamedParameter(argument, names: ["url", "uri", "link"])
            return textArgument(value).flatMap { $0.isEmpty ? nil : .openURL(url: $0) }
        case "wait":
            return wait(stripNamedParameter(argument, names: ["seconds", "duration", "time", "sec"]))
        case "plan":
            let value = stripNamedParameter(argument, names: ["steps", "plan", "text"])
            return textArgument(value).flatMap { $0.isEmpty ? nil : .plan(steps: $0) }
        case "note":
            let value = stripNamedParameter(argument, names: ["text", "fact", "note", "content"])
            return textArgument(value).flatMap { $0.isEmpty ? nil : .note(text: $0) }
        case "need_help", "need-help", "needhelp":
            let value = stripNamedParameter(argument, names: ["reason", "message", "text"])
            return textArgument(value).flatMap { $0.isEmpty ? nil : .needHelp(reason: $0) }
        case "load_script_guide", "load-script-guide", "load_script", "load-script":
            return isNote(argument) ? .loadScriptGuide : nil
        case "run_script", "run-script", "runscript":
            let value = stripNamedParameter(argument, names: ["script", "source", "code"])
            return quoted(value).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .runScript($0) }
        case "script":
            return inlineScriptBlock(argument).map { .runScript($0) }
        case "save_skill", "save-skill", "saveskill":
            return saveSkill(argument)
        case "confirm":
            let value = stripNamedParameter(argument, names: ["what", "action", "message", "text"])
            return textArgument(value).map { .confirm(what: $0) }
        case "say":
            let value = stripNamedParameter(argument, names: ["text", "message", "content"])
            return textArgument(value).flatMap { $0.isEmpty ? nil : .say(text: $0) }
        case "done":
            let value = stripNamedParameter(argument, names: ["summary", "text", "message"])
            return textArgument(value).map { .done(summary: $0) }
        default: return nil
        }
    }

    /// Writes `action` the way the prompt teaches it. `parse` reads the result back unchanged.
    public static func format(_ action: Action) -> String {
        switch action {
        case .tap(let element): "tap \(element)"
        case .tapPoint(let x, let y): "tap_xy \(number(x)) \(number(y))"
        case .tapText(let label): "tap_text \(quote(label))"
        case .scrollToText(let label): "scroll_to_text \(quote(label))"
        case .doubleTap(let element): "double_tap \(element)"
        case .longPress(let element): "long_press \(element)"
        case .clearText: "clear_text"
        case .type(let text): "type \(quote(text))"
        case .enter: "enter"
        case .swipe(let direction): "swipe \(direction.rawValue)"
        case .home: "home"
        case .open(let app): "open \(quote(app))"
        case .openURL(let url): "open_url \(quote(url))"
        case .wait(let seconds): "wait \(number(seconds))"
        case .plan(let steps): "plan \(quote(steps))"
        case .note(let text): "note \(quote(text))"
        case .needHelp(let reason): "need_help \(quote(reason))"
        case .loadScriptGuide: "load_script_guide"
        case .runScript(let source): "run_script \(quote(source))"
        case .saveSkill(let name, let triggers):
            "save_skill \(quote(name)) \(quote(triggers.joined(separator: "|")))"
        case .confirm(let what): "confirm \(quote(what))"
        case .say(let text): "say \(quote(text))"
        case .done(let summary): summary.isEmpty ? "done" : "done \(quote(summary))"
        }
    }

    // MARK: - Arguments

    private static let elementPattern = #/^[#\[<]?\s*(\d+)\s*[\]>]?(.*)$/#
    private static let pointPattern = #/^\[?\s*(?:x\s*[:=]\s*)?(-?\d+(?:\.\d+)?)\s*(?:,\s*|\s+)(?:y\s*[:=]\s*)?(-?\d+(?:\.\d+)?)\s*[\])]?(.*)$/#
        .ignoresCase()
    private static let secondsPattern = #/^(\d+(?:\.\d+)?)\s*(?:seconds|second|secs|sec|s)?(.*)$/#
        .ignoresCase()

    private static func tap(_ argument: Substring) -> Action? {
        if let point = point(argument) { return .tapPoint(x: point.x, y: point.y) }
        return elementIndex(argument).map { .tap(element: $0) }
    }

    private static func elementIndex(_ argument: Substring) -> Int? {
        guard let match = argument.wholeMatch(of: elementPattern), isNote(match.2),
              let element = Int(match.1), element >= 1 else { return nil }
        return element
    }

    private static func point(_ argument: Substring) -> (x: Double, y: Double)? {
        guard let match = argument.wholeMatch(of: pointPattern), isNote(match.3),
              let x = Double(match.1), let y = Double(match.2) else { return nil }
        return (x, y)
    }

    private static func swipe(_ argument: Substring) -> Action? {
        let word = argument.drop { isQuote($0) }.prefix { $0.isLetter }
        guard let direction = SwipeDirection(rawValue: word.lowercased()),
              isNote(argument.drop { isQuote($0) }.dropFirst(word.count).drop { isQuote($0) }) else { return nil }
        return .swipe(direction)
    }

    /// Interprets content-scroll verbs (`scroll down` -> finger swipes `.up` to reveal lower items;
    /// `scroll up` -> finger swipes `.down`).
    private static func scroll(_ argument: Substring) -> Action? {
        let word = argument.drop { isQuote($0) }.prefix { $0.isLetter }
        guard isNote(argument.drop { isQuote($0) }.dropFirst(word.count).drop { isQuote($0) }) else { return nil }
        switch word.lowercased() {
        case "down": return .swipe(.up)
        case "up": return .swipe(.down)
        case "left": return .swipe(.left)
        case "right": return .swipe(.right)
        default: return nil
        }
    }

    /// Strips a leading keyword-argument prefix like `element=5`, `label: "外卖"`, or `text="hello"`.
    private static func stripNamedParameter(_ argument: Substring, names: [String]) -> Substring {
        let trimmed = argument.drop { $0.isWhitespace }
        let name = trimmed.prefix { $0.isASCII && ($0.isLetter || $0 == "_") }
        guard !name.isEmpty, names.contains(name.lowercased()) else { return argument }
        let afterName = trimmed.dropFirst(name.count).drop { $0.isWhitespace }
        guard let sep = afterName.first, sep == "=" || sep == ":" else { return argument }
        return afterName.dropFirst().drop { $0.isWhitespace }
    }

    /// Fallback parser for single-line JSON action objects emitted by models trained on JSON tool calls
    /// (e.g. `{"action":"tap","element":5}` or `{"name":"tap_xy","args":{"x":200,"y":400}}`).
    private static func parseJSONAction(_ text: Substring) -> Action? {
        guard let data = String(text).data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let verbKeys = ["action", "type", "tool", "name", "command"]
        guard let rawVerb = verbKeys.compactMap({ root[$0] as? String }).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(), !rawVerb.isEmpty else {
            return nil
        }
        var payload = root
        for nestedKey in ["args", "arguments", "parameters", "params"] {
            if let nested = root[nestedKey] as? [String: Any] {
                for (k, v) in nested { payload[k] = v }
            }
        }
        func intValue(_ keys: [String]) -> Int? {
            for key in keys {
                if let n = payload[key] as? Int { return n }
                if let d = payload[key] as? Double, d == d.rounded() { return Int(d) }
                if let s = payload[key] as? String, let n = Int(s.trimmingCharacters(in: .whitespaces)) { return n }
            }
            return nil
        }
        func doubleValue(_ keys: [String]) -> Double? {
            for key in keys {
                if let d = payload[key] as? Double { return d }
                if let n = payload[key] as? Int { return Double(n) }
                if let s = payload[key] as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)) { return d }
            }
            return nil
        }
        func stringValue(_ keys: [String]) -> String? {
            for key in keys {
                if let s = payload[key] as? String { return s }
            }
            return nil
        }
        func pointValue() -> (x: Double, y: Double)? {
            if let x = doubleValue(["x"]), let y = doubleValue(["y"]) { return (x, y) }
            for key in ["coordinate", "coordinates", "point", "pos", "position"] {
                if let arr = payload[key] as? [Any], arr.count >= 2 {
                    let x = (arr[0] as? Double) ?? (arr[0] as? Int).map(Double.init)
                    let y = (arr[1] as? Double) ?? (arr[1] as? Int).map(Double.init)
                    if let x, let y { return (x, y) }
                }
            }
            return nil
        }

        switch rawVerb {
        case "tap", "click", "press":
            if let n = intValue(["element", "index", "id", "n", "target"]), n >= 1 { return .tap(element: n) }
            if let p = pointValue() { return .tapPoint(x: p.x, y: p.y) }
            return nil
        case "tap_xy", "tap-xy", "tapxy", "click_xy", "click-xy", "clickxy":
            return pointValue().map { .tapPoint(x: $0.x, y: $0.y) }
        case "tap_text", "tap-text", "taptext", "click_text", "click-text", "clicktext":
            guard let label = stringValue(["label", "text", "name", "target"]), !label.isEmpty else { return nil }
            return .tapText(label: label)
        case "scroll_to_text", "scroll-to-text", "scrolltotext":
            guard let label = stringValue(["label", "text", "name", "target", "query"]), !label.isEmpty else { return nil }
            return .scrollToText(label: label)
        case "double_tap", "double-tap", "doubletap":
            guard let n = intValue(["element", "index", "id", "n", "target"]), n >= 1 else { return nil }
            return .doubleTap(element: n)
        case "long_press", "long-press", "longpress":
            guard let n = intValue(["element", "index", "id", "n", "target"]), n >= 1 else { return nil }
            return .longPress(element: n)
        case "clear_text", "clear-text", "cleartext", "clear":
            return .clearText
        case "type", "input", "input_text", "input-text", "enter_text", "enter-text":
            guard let text = stringValue(["text", "value", "content"]) else { return nil }
            return .type(text: text)
        case "enter", "press_enter", "press-enter", "return", "submit":
            return .enter
        case "home", "go_home", "go-home", "press_home", "press-home":
            return .home
        case "swipe":
            guard let dir = stringValue(["direction", "dir"])?.lowercased(),
                  let direction = SwipeDirection(rawValue: dir) else { return nil }
            return .swipe(direction)
        case "scroll":
            guard let dir = stringValue(["direction", "dir"])?.lowercased() else { return nil }
            return scroll(dir[...])
        case "go_back", "go-back", "navigate_back", "navigate-back":
            return .swipe(.right)
        case "open", "launch", "launch_app", "launch-app", "open_app", "open-app":
            guard let app = stringValue(["app", "name", "app_name", "target"]), !app.isEmpty else { return nil }
            return .open(app: app)
        case "open_url", "open-url", "openurl":
            guard let url = stringValue(["url", "uri", "link"]), !url.isEmpty else { return nil }
            return .openURL(url: url)
        case "wait":
            return .wait(seconds: doubleValue(["seconds", "duration", "time", "sec"]) ?? 1)
        case "plan":
            guard let steps = stringValue(["steps", "plan", "text"]), !steps.isEmpty else { return nil }
            return .plan(steps: steps)
        case "note":
            guard let note = stringValue(["text", "fact", "note", "content"]), !note.isEmpty else { return nil }
            return .note(text: note)
        case "need_help", "need-help", "needhelp":
            guard let reason = stringValue(["reason", "message", "text"]), !reason.isEmpty else { return nil }
            return .needHelp(reason: reason)
        case "load_script_guide", "load-script-guide", "load_script", "load-script":
            return .loadScriptGuide
        case "confirm":
            return .confirm(what: stringValue(["what", "action", "message", "text"]) ?? "")
        case "say":
            guard let text = stringValue(["text", "message", "content"]), !text.isEmpty else { return nil }
            return .say(text: text)
        case "done":
            return .done(summary: stringValue(["summary", "text", "message"]) ?? "")
        default:
            return nil
        }
    }

    private static func wait(_ argument: Substring) -> Action? {
        if isNote(argument) { return .wait(seconds: 1) }
        guard let match = argument.wholeMatch(of: secondsPattern), isNote(match.2),
              let seconds = Double(match.1) else { return nil }
        return .wait(seconds: seconds)
    }

    /// Parses a single-line `{ ... }` script block body when braces are balanced.
    private static func inlineScriptBlock(_ argument: Substring) -> String? {
        let trimmed = argument.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "{", trimmed.last == "}", trimmed.count >= 2 else { return nil }
        let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        return inner.isEmpty ? nil : inner
    }

    /// Parses `save_skill "<name>" "<trigger1|trigger2>"` (second arg optional; defaults to `[name]`).
    private static func saveSkill(_ argument: Substring) -> Action? {
        var remaining = argument.drop { $0.isWhitespace }
        guard let (rawName, afterName) = consumeQuoted(remaining) else {
            guard let bare = textArgument(remaining)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !bare.isEmpty else { return nil }
            return .saveSkill(name: bare, triggers: [bare])
        }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        remaining = afterName.drop { $0.isWhitespace || $0 == "," || $0 == ":" }
        var triggers: [String] = []
        if let (rawTriggers, _) = consumeQuoted(remaining) {
            triggers = rawTriggers
                .split(whereSeparator: { "|｜,，".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if triggers.isEmpty { triggers = [name] }
        return .saveSkill(name: name, triggers: triggers)
    }

    private static func consumeQuoted(_ text: Substring) -> (value: String, rest: Substring)? {
        guard let opening = text.first, isQuote(opening) else { return nil }
        let closers = isDoubleQuote(opening) ? doubleQuotes : singleQuotes
        let body = text.dropFirst()
        var index = body.startIndex
        var escaped = false
        while index < body.endIndex {
            let ch = body[index]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if closers.contains(ch) {
                let value = unescape(body[..<index])
                return (value, body[body.index(after: index)...])
            }
            index = body.index(after: index)
        }
        return nil
    }

    /// Quoted text, or the bare argument without trailing punctuation.
    private static func textArgument(_ argument: Substring) -> String? {
        if let first = argument.first, isQuote(first) { return quoted(argument) }
        return String(argument.trimmingTrailing { $0.isWhitespace || ".,;:!".contains($0) })
    }

    /// The text inside a quoted argument, unescaped. The string ends at the last matching
    /// closing quote on the line, so unescaped inner quotes and apostrophes survive; without a
    /// closing quote it runs to the end of the line.
    private static func quoted(_ argument: Substring) -> String? {
        guard let opening = argument.first, isQuote(opening) else { return nil }
        let closers = isDoubleQuote(opening) ? doubleQuotes : singleQuotes
        let body = argument.dropFirst()
        var end = body.endIndex
        var escaped = false
        for index in body.indices {
            if escaped { escaped = false; continue }
            if body[index] == "\\" { escaped = true } else if closers.contains(body[index]) { end = index }
        }
        if end == body.endIndex { end = body.lastIndex { !$0.isWhitespace }.map(body.index(after:)) ?? end }
        return unescape(body[..<end])
    }

    /// Resolves `\"`, `\'` (and typographic quotes), `\\` and `\n`; any other backslash is kept,
    /// so a Windows path or a stray backslash types as written.
    private static func unescape(_ text: Substring) -> String {
        var result = ""
        var escaped = false
        for character in text {
            guard escaped else {
                if character == "\\" { escaped = true } else { result.append(character) }
                continue
            }
            escaped = false
            switch character {
            case "n": result.append("\n")
            case "\\": result.append("\\")
            case _ where isQuote(character): result.append(character)
            default: result += "\\\(character)"
            }
        }
        if escaped { result.append("\\") }
        return result
    }

    // MARK: - Line shape

    private static let doubleQuotes: Set<Character> = ["\"", "\u{201C}", "\u{201D}", "\u{201E}"]
    private static let singleQuotes: Set<Character> = ["'", "\u{2018}", "\u{2019}"]
    private static func isDoubleQuote(_ character: Character) -> Bool { doubleQuotes.contains(character) }
    private static func isQuote(_ character: Character) -> Bool { doubleQuotes.contains(character) || singleQuotes.contains(character) }

    private static let bulletPattern = #/^(?:[-*•‣◦·–—>]+|(?:step\s*)?\(?\d{1,3}\s*[.):]\)?)\s*/#.ignoresCase()

    /// Removes surrounding whitespace, list bullets, numbering and Markdown emphasis.
    private static func stripDecorations(_ line: Substring) -> Substring {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        while true {
            let before = text.count
            if let bullet = text.prefixMatch(of: bulletPattern) { text = text[bullet.range.upperBound...] }
            text = text.drop { $0 == "`" || $0 == "*" || $0.isWhitespace }
            text = text.trimmingTrailing { $0 == "`" || $0 == "*" || $0.isWhitespace }
            if text.count == before { return text }
        }
    }

    /// Whether the text after a keyword can start an argument: "tap 3", "tap(3)", "say:", "done.".
    private static func startsWithSeparator(_ text: Substring) -> Bool {
        guard let first = text.first else { return true }
        return !(first.isLetter || first.isNumber || first == "_")
    }

    /// Removes one pair of parentheses around the whole argument, as in "tap_xy(376, 870)".
    private static func unwrapParentheses(_ argument: Substring) -> Substring {
        guard argument.first == "(", let close = argument.lastIndex(of: ")") else { return argument }
        return argument[argument.index(after: argument.startIndex)..<close].trimmingCharacters(in: .whitespaces)[...]
    }

    /// Whether what follows an action's arguments is empty or a note like "(the 7 key)" or
    /// "- equals", rather than more words.
    private static func isNote(_ rest: Substring) -> Bool {
        guard let first = rest.first(where: { !$0.isWhitespace }) else { return true }
        return !(first.isLetter || first.isNumber)
    }

    // MARK: - Formatting

    private static func number(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }

    private static func quote(_ text: String) -> String {
        var escaped = ""
        for character in text {
            switch character {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            default: escaped.append(character)
            }
        }
        return "\"\(escaped)\""
    }
}

private extension Substring {
    func trimmingTrailing(while predicate: (Character) -> Bool) -> Substring {
        var end = endIndex
        while end > startIndex, predicate(self[index(before: end)]) { end = index(before: end) }
        return self[..<end]
    }
}
