import Foundation
import StardiveProtocol

/// Restricted declarative Mini-DSL engine for executing bounded local loops, branches,
/// waits, and screen text collection at zero cloud-model latency.
///
/// Strictly bounded & safe:
/// - Only allows declarative control flow (`if_exists`/`else`, `repeat`, `while_exists`,
///   `while_not_exists`, `wait_until`, `collect`) and safe atomic actions (`tap_text`,
///   `scroll_to_text`, `type`, `clear_text`, `enter`, `swipe`, `open`, `open_url`, `wait`, `note`).
/// - Hard caps: `repeat <= 30`, `while_* max <= 25`, `wait_until <= 15s`, total steps <= 60,
///   total wall duration <= 45s.
/// - Every resolved tap or `enter` is checked against `RiskGate` before execution; hitting any
///   risky target immediately interrupts the script for user confirmation/approval.
/// - Two consecutive loop iterations leaving the screen element tree unchanged abort the script
///   immediately so the cloud model can take over with a fresh screenshot.
public enum ScriptEngine {
    public struct Limits: Sendable, Equatable {
        public static let maxRepeat = 30
        public static let maxWhileIterations = 25
        public static let maxWaitUntilSeconds: Double = 15.0
        public static let maxSingleWaitSeconds: Double = 15.0
        public static let maxNestingDepth = 6

        public var maxTotalSteps: Int
        public var maxDurationSeconds: TimeInterval
        public var maxUnchangedLoopIterations: Int
        public var waitUntilPollInterval: TimeInterval

        public init(
            maxTotalSteps: Int = 60,
            maxDurationSeconds: TimeInterval = 45.0,
            maxUnchangedLoopIterations: Int = 2,
            waitUntilPollInterval: TimeInterval = 0.35
        ) {
            self.maxTotalSteps = maxTotalSteps
            self.maxDurationSeconds = maxDurationSeconds
            self.maxUnchangedLoopIterations = maxUnchangedLoopIterations
            self.waitUntilPollInterval = waitUntilPollInterval
        }
    }

    public enum Statement: Sendable, Equatable {
        case action(Action)
        case ifExists(text: String, thenBranch: [Statement], elseBranch: [Statement])
        case repeatCount(times: Int, body: [Statement])
        case whileExists(text: String, maxIterations: Int, body: [Statement])
        case whileNotExists(text: String, maxIterations: Int, body: [Statement])
        case waitUntil(text: String, timeoutSeconds: Double)
        case collect(tag: String)
    }

    public enum ParseError: Error, Equatable, LocalizedError, Sendable {
        case emptyScript
        case unexpectedToken(String)
        case expectedToken(expected: String, found: String)
        case unterminatedString
        case missingMaxClause(String)
        case invalidBound(String)
        case unsupportedStatement(String)
        case nestingTooDeep

        public var errorDescription: String? {
            switch self {
            case .emptyScript:
                return "Script contains no statements"
            case .unexpectedToken(let token):
                return "Unexpected token '\(token)' in script"
            case .expectedToken(let expected, let found):
                return "Expected '\(expected)' but found '\(found)' in script"
            case .unterminatedString:
                return "Unterminated string literal in script"
            case .missingMaxClause(let loopKind):
                return "\(loopKind) requires an explicit 'max <N>' bound"
            case .invalidBound(let detail):
                return "Invalid numeric bound in script: \(detail)"
            case .unsupportedStatement(let keyword):
                return "Unsupported or disallowed script statement '\(keyword)'"
            case .nestingTooDeep:
                return "Script nesting depth exceeds maximum (\(Limits.maxNestingDepth))"
            }
        }
    }

    public enum Outcome: Sendable, Equatable {
        case completed(stepsExecuted: Int)
        case interruptedByRisk(
            description: String,
            pendingAction: Action,
            originalAction: Action,
            targetLabel: String,
            observation: Observation
        )
        case abortedStuck(reason: String)
        case abortedLimit(reason: String)
        case failed(reason: String)
    }

    public struct ExecutionResult: Sendable, Equatable {
        public var outcome: Outcome
        public var stepsExecuted: Int
        public var collectedNotes: [String]
        public var completedSteps: [CompletedStep]
        public var lastObservation: Observation
    }

    // MARK: - Public API

    /// Parses a Mini-DSL script source into validated AST statements.
    public static func parse(_ source: String) throws -> [Statement] {
        let tokens = try tokenize(source)
        var parser = Parser(tokens: tokens)
        let statements = try parser.parseBlock(untilClosingBrace: false, depth: 0)
        guard !statements.isEmpty else { throw ParseError.emptyScript }
        return statements
    }

    /// Generates clean, human-readable Simplified Chinese step descriptions for read-only display
    /// (e.g., in the Saved Skills detail screen).
    public static func describeSteps(_ source: String) -> [String] {
        guard let statements = try? parse(source) else {
            return source
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        var lines: [String] = []
        renderDescription(statements, indent: 0, into: &lines)
        return lines
    }

    /// Synthesizes a portable Mini-DSL script from completed workflow steps (e.g. for one-tap
    /// "Save as Skill" after a multi-step task succeeds). Returns `nil` when fewer than 2
    /// portable actions were completed or the resulting script fails validation.
    public static func synthesizeScript(from steps: [CompletedStep]) -> String? {
        var lines: [String] = []
        for step in steps {
            guard step.outcome.isEmpty || step.outcome == "ok" else { continue }
            switch step.action {
            case .open(let app):
                let trimmed = app.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { lines.append("open \"\(escapeString(trimmed))\"") }
            case .openURL(let url):
                let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { lines.append("open_url \"\(escapeString(trimmed))\"") }
            case .tapText(let label):
                let trimmed = (step.target.isEmpty ? label : step.target).trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { lines.append("tap_text \"\(escapeString(trimmed))\"") }
            case .scrollToText(let label):
                let trimmed = (step.target.isEmpty ? label : step.target).trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { lines.append("scroll_to_text \"\(escapeString(trimmed))\"") }
            case .tap, .tapPoint, .doubleTap, .longPress:
                let target = step.target.trimmingCharacters(in: .whitespacesAndNewlines)
                if !target.isEmpty, target != "unlabelled key" {
                    lines.append("tap_text \"\(escapeString(target))\"")
                }
            case .type(let text):
                lines.append("type \"\(escapeString(text))\"")
            case .clearText:
                lines.append("clear_text")
            case .enter:
                lines.append("enter")
            case .swipe(let direction):
                lines.append("swipe \(direction.rawValue)")
            case .wait(let seconds):
                let clamped = max(0, min(seconds, Limits.maxSingleWaitSeconds))
                lines.append("wait \(formatNumber(clamped))")
            case .note(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { lines.append("note \"\(escapeString(trimmed))\"") }
            default:
                break
            }
        }
        guard lines.count >= 2 else { return nil }
        let source = lines.joined(separator: "\n")
        guard (try? parse(source)) != nil else { return nil }
        return source
    }

    private static func escapeString(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
    }

    /// Executes a parsed Mini-DSL script against `phone` using `clock` under strict safety bounds.
    public static func execute(
        _ statements: [Statement],
        phone: any PhoneControl,
        clock: any AgentClock,
        initialObservation: Observation,
        limits: Limits = Limits(),
        onStatus: (@Sendable (Action) -> Void)? = nil
    ) async throws -> ExecutionResult {
        var runner = Runner(
            phone: phone,
            clock: clock,
            observation: initialObservation,
            limits: limits,
            startedAt: clock.now(),
            onStatus: onStatus
        )
        let stopOutcome = try await runner.run(statements)
        return ExecutionResult(
            outcome: stopOutcome ?? .completed(stepsExecuted: runner.stepsExecuted),
            stepsExecuted: runner.stepsExecuted,
            collectedNotes: runner.collectedNotes,
            completedSteps: runner.completedSteps,
            lastObservation: runner.observation
        )
    }

    /// Convenience helper that parses and executes a script string.
    public static func execute(
        source: String,
        phone: any PhoneControl,
        clock: any AgentClock,
        initialObservation: Observation,
        limits: Limits = Limits(),
        onStatus: (@Sendable (Action) -> Void)? = nil
    ) async throws -> ExecutionResult {
        let statements = try parse(source)
        return try await execute(
            statements,
            phone: phone,
            clock: clock,
            initialObservation: initialObservation,
            limits: limits,
            onStatus: onStatus
        )
    }

    // MARK: - Human-readable description

    private static func renderDescription(_ statements: [Statement], indent: Int, into lines: inout [String]) {
        let prefix = String(repeating: "  ", count: indent)
        for statement in statements {
            switch statement {
            case .action(let action):
                lines.append("\(prefix)\(describeAction(action))")
            case .ifExists(let text, let thenBranch, let elseBranch):
                lines.append("\(prefix)若屏幕出现「\(text)」则执行：")
                renderDescription(thenBranch, indent: indent + 1, into: &lines)
                if !elseBranch.isEmpty {
                    lines.append("\(prefix)否则执行：")
                    renderDescription(elseBranch, indent: indent + 1, into: &lines)
                }
            case .repeatCount(let times, let body):
                lines.append("\(prefix)重复 \(times) 次：")
                renderDescription(body, indent: indent + 1, into: &lines)
            case .whileExists(let text, let maxIterations, let body):
                lines.append("\(prefix)当「\(text)」存在时循环（最多 \(maxIterations) 次）：")
                renderDescription(body, indent: indent + 1, into: &lines)
            case .whileNotExists(let text, let maxIterations, let body):
                lines.append("\(prefix)在「\(text)」出现前循环（最多 \(maxIterations) 次）：")
                renderDescription(body, indent: indent + 1, into: &lines)
            case .waitUntil(let text, let timeout):
                lines.append("\(prefix)等待「\(text)」出现（最长 \(formatNumber(timeout)) 秒）")
            case .collect(let tag):
                lines.append("\(prefix)采集当前屏幕可见文本并标记「\(tag)」")
            }
        }
    }

    private static func describeAction(_ action: Action) -> String {
        switch action {
        case .open(let app): "打开应用「\(app)」"
        case .openURL(let url): "打开链接 \(url)"
        case .tapText(let label): "点击「\(label)」"
        case .scrollToText(let label): "向下查找并点击「\(label)」"
        case .type(let text): "输入「\(text)」"
        case .clearText: "清空当前输入框"
        case .enter: "按回车 / 搜索键提交"
        case .swipe(.up): "向上滑动翻页"
        case .swipe(.down): "向下滑动翻页"
        case .swipe(.left): "向左滑动"
        case .swipe(.right): "向右滑动"
        case .wait(let seconds): "等待 \(formatNumber(seconds)) 秒"
        case .note(let text): "记录便签：\(text)"
        default: "\(action)"
        }
    }

    private static func formatNumber(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    // MARK: - Tokenizer

    private enum Token: Equatable {
        case word(String)
        case string(String)
        case number(Double)
        case leftBrace
        case rightBrace
        case separator
    }

    private static let doubleQuotes: Set<Character> = ["\"", "\u{201C}", "\u{201D}"]
    private static let singleQuotes: Set<Character> = ["'", "\u{2018}", "\u{2019}"]

    private static func tokenize(_ source: String) throws -> [Token] {
        var tokens: [Token] = []
        var index = source.startIndex
        let end = source.endIndex

        while index < end {
            let ch = source[index]
            if ch == "\n" || ch == "\r" || ch == ";" {
                if tokens.last != .separator { tokens.append(.separator) }
                index = source.index(after: index)
                continue
            }
            if ch.isWhitespace {
                index = source.index(after: index)
                continue
            }
            // Comments: `# ...` or `// ...`
            if ch == "#" {
                while index < end, !source[index].isNewline { index = source.index(after: index) }
                continue
            }
            if ch == "/" {
                let next = source.index(after: index)
                if next < end, source[next] == "/" {
                    while index < end, !source[index].isNewline { index = source.index(after: index) }
                    continue
                }
            }
            if ch == "{" {
                tokens.append(.leftBrace)
                index = source.index(after: index)
                continue
            }
            if ch == "}" {
                tokens.append(.rightBrace)
                index = source.index(after: index)
                continue
            }
            if doubleQuotes.contains(ch) || singleQuotes.contains(ch) {
                let closers = doubleQuotes.contains(ch) ? doubleQuotes : singleQuotes
                index = source.index(after: index)
                var value = ""
                var escaped = false
                var closed = false
                while index < end {
                    let c = source[index]
                    index = source.index(after: index)
                    if escaped {
                        escaped = false
                        switch c {
                        case "n": value.append("\n")
                        case "\\": value.append("\\")
                        case _ where doubleQuotes.contains(c) || singleQuotes.contains(c): value.append(c)
                        default: value += "\\\(c)"
                        }
                        continue
                    }
                    if c == "\\" {
                        escaped = true
                    } else if closers.contains(c) {
                        closed = true
                        break
                    } else {
                        value.append(c)
                    }
                }
                guard closed else { throw ParseError.unterminatedString }
                tokens.append(.string(value))
                continue
            }
            if ch.isNumber || (ch == "." && source.index(after: index) < end && source[source.index(after: index)].isNumber) {
                let start = index
                var sawDot = false
                while index < end {
                    let c = source[index]
                    if c.isNumber {
                        index = source.index(after: index)
                    } else if c == ".", !sawDot {
                        sawDot = true
                        index = source.index(after: index)
                    } else {
                        break
                    }
                }
                let raw = String(source[start..<index])
                // Consume optional trailing `s` / `sec` / `seconds` unit right after a number (e.g. `10s`).
                if index < end, source[index].isLetter {
                    let unitStart = index
                    while index < end, source[index].isLetter { index = source.index(after: index) }
                    let unit = source[unitStart..<index].lowercased()
                    guard ["s", "sec", "secs", "second", "seconds"].contains(unit) else {
                        throw ParseError.unexpectedToken(raw + String(source[unitStart..<index]))
                    }
                }
                guard let number = Double(raw), number.isFinite else {
                    throw ParseError.invalidBound(raw)
                }
                tokens.append(.number(number))
                continue
            }
            if ch.isASCII && (ch.isLetter || ch == "_") {
                let start = index
                while index < end {
                    let c = source[index]
                    if c.isASCII && (c.isLetter || c.isNumber || c == "_" || c == "-") {
                        index = source.index(after: index)
                    } else {
                        break
                    }
                }
                tokens.append(.word(String(source[start..<index])))
                continue
            }
            throw ParseError.unexpectedToken(String(ch))
        }
        return tokens
    }

    // MARK: - Recursive Descent Parser

    private struct Parser {
        let tokens: [Token]
        var cursor = 0

        mutating func parseBlock(untilClosingBrace: Bool, depth: Int) throws -> [Statement] {
            guard depth <= Limits.maxNestingDepth else { throw ParseError.nestingTooDeep }
            var statements: [Statement] = []
            while true {
                skipSeparators()
                guard let token = peek() else {
                    if untilClosingBrace {
                        throw ParseError.expectedToken(expected: "}", found: "end of script")
                    }
                    break
                }
                if token == .rightBrace {
                    if untilClosingBrace {
                        advance()
                        break
                    }
                    throw ParseError.unexpectedToken("}")
                }
                statements.append(try parseStatement(depth: depth))
            }
            return statements
        }

        private mutating func parseStatement(depth: Int) throws -> Statement {
            guard let token = advance() else {
                throw ParseError.expectedToken(expected: "statement", found: "end of script")
            }
            guard case .word(let rawKeyword) = token else {
                throw ParseError.unexpectedToken(describe(token))
            }
            let keyword = rawKeyword.lowercased().replacingOccurrences(of: "-", with: "_")
            switch keyword {
            case "if_exists":
                return try parseIfExists(depth: depth)
            case "repeat":
                return try parseRepeat(depth: depth)
            case "while_exists":
                return try parseWhile(exists: true, keyword: "while_exists", depth: depth)
            case "while_not_exists":
                return try parseWhile(exists: false, keyword: "while_not_exists", depth: depth)
            case "wait_until":
                return try parseWaitUntil()
            case "collect":
                let tag = try expectString(after: "collect")
                return .collect(tag: tag)
            case "tap_text":
                let label = try expectNonEmptyString(after: "tap_text")
                return .action(.tapText(label: label))
            case "scroll_to_text":
                let label = try expectNonEmptyString(after: "scroll_to_text")
                return .action(.scrollToText(label: label))
            case "type":
                let text = try expectString(after: "type")
                return .action(.type(text: text))
            case "clear_text":
                return .action(.clearText)
            case "enter":
                return .action(.enter)
            case "swipe":
                let direction = try expectSwipeDirection()
                return .action(.swipe(direction))
            case "open":
                let app = try expectNonEmptyString(after: "open")
                return .action(.open(app: app))
            case "open_url":
                let url = try expectNonEmptyString(after: "open_url")
                return .action(.openURL(url: url))
            case "wait":
                let seconds = try parseOptionalWaitSeconds()
                return .action(.wait(seconds: min(seconds, Limits.maxSingleWaitSeconds)))
            case "note":
                let text = try expectNonEmptyString(after: "note")
                return .action(.note(text: text))
            default:
                throw ParseError.unsupportedStatement(rawKeyword)
            }
        }

        private mutating func parseIfExists(depth: Int) throws -> Statement {
            let text = try expectNonEmptyString(after: "if_exists")
            try expect(.leftBrace, label: "{")
            let thenBranch = try parseBlock(untilClosingBrace: true, depth: depth + 1)
            skipSeparators()
            var elseBranch: [Statement] = []
            if case .word(let next)? = peek(), next.lowercased() == "else" {
                advance()
                skipSeparators()
                if case .word(let chained)? = peek(),
                   chained.lowercased().replacingOccurrences(of: "-", with: "_") == "if_exists" {
                    advance()
                    elseBranch = [try parseIfExists(depth: depth + 1)]
                } else {
                    try expect(.leftBrace, label: "{")
                    elseBranch = try parseBlock(untilClosingBrace: true, depth: depth + 1)
                }
            }
            return .ifExists(text: text, thenBranch: thenBranch, elseBranch: elseBranch)
        }

        private mutating func parseRepeat(depth: Int) throws -> Statement {
            let rawCount = try expectNumber(after: "repeat")
            let count = Int(rawCount)
            guard Double(count) == rawCount, count >= 1 else {
                throw ParseError.invalidBound("repeat count must be a positive integer")
            }
            let bounded = min(count, Limits.maxRepeat)
            skipSeparators()
            try expect(.leftBrace, label: "{")
            let body = try parseBlock(untilClosingBrace: true, depth: depth + 1)
            return .repeatCount(times: bounded, body: body)
        }

        private mutating func parseWhile(exists: Bool, keyword: String, depth: Int) throws -> Statement {
            let text = try expectNonEmptyString(after: keyword)
            guard case .word(let maxWord)? = peek(), maxWord.lowercased() == "max" else {
                throw ParseError.missingMaxClause(keyword)
            }
            advance()
            let rawMax = try expectNumber(after: "max")
            let maxCount = Int(rawMax)
            guard Double(maxCount) == rawMax, maxCount >= 1 else {
                throw ParseError.invalidBound("\(keyword) max must be a positive integer")
            }
            let bounded = min(maxCount, Limits.maxWhileIterations)
            skipSeparators()
            try expect(.leftBrace, label: "{")
            let body = try parseBlock(untilClosingBrace: true, depth: depth + 1)
            return exists
                ? .whileExists(text: text, maxIterations: bounded, body: body)
                : .whileNotExists(text: text, maxIterations: bounded, body: body)
        }

        private mutating func parseWaitUntil() throws -> Statement {
            let text = try expectNonEmptyString(after: "wait_until")
            var timeout = 5.0
            if case .word(let kw)? = peek(), kw.lowercased() == "timeout" {
                advance()
                let value = try expectNumber(after: "timeout")
                guard value > 0 else { throw ParseError.invalidBound("wait_until timeout must be > 0") }
                timeout = min(value, Limits.maxWaitUntilSeconds)
            } else if case .number(let value)? = peek() {
                advance()
                guard value > 0 else { throw ParseError.invalidBound("wait_until timeout must be > 0") }
                timeout = min(value, Limits.maxWaitUntilSeconds)
            }
            return .waitUntil(text: text, timeoutSeconds: timeout)
        }

        private mutating func parseOptionalWaitSeconds() throws -> Double {
            if case .number(let value)? = peek() {
                advance()
                guard value >= 0 else { throw ParseError.invalidBound("wait seconds must be >= 0") }
                return value
            }
            return 1.0
        }

        private mutating func expectSwipeDirection() throws -> SwipeDirection {
            guard let token = advance() else {
                throw ParseError.expectedToken(expected: "up|down|left|right", found: "end of script")
            }
            let raw: String
            switch token {
            case .word(let w), .string(let w): raw = w.lowercased()
            default: throw ParseError.expectedToken(expected: "up|down|left|right", found: describe(token))
            }
            guard let direction = SwipeDirection(rawValue: raw) else {
                throw ParseError.expectedToken(expected: "up|down|left|right", found: raw)
            }
            return direction
        }

        private mutating func expectString(after context: String) throws -> String {
            guard let token = advance() else {
                throw ParseError.expectedToken(expected: "quoted string after \(context)", found: "end of script")
            }
            guard case .string(let value) = token else {
                throw ParseError.expectedToken(expected: "quoted string after \(context)", found: describe(token))
            }
            return value
        }

        private mutating func expectNonEmptyString(after context: String) throws -> String {
            let value = try expectString(after: context).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else {
                throw ParseError.expectedToken(expected: "non-empty string after \(context)", found: "\"\"")
            }
            return value
        }

        private mutating func expectNumber(after context: String) throws -> Double {
            guard let token = advance() else {
                throw ParseError.expectedToken(expected: "number after \(context)", found: "end of script")
            }
            guard case .number(let value) = token else {
                throw ParseError.expectedToken(expected: "number after \(context)", found: describe(token))
            }
            return value
        }

        private mutating func expect(_ expected: Token, label: String) throws {
            guard let token = advance() else {
                throw ParseError.expectedToken(expected: label, found: "end of script")
            }
            guard token == expected else {
                throw ParseError.expectedToken(expected: label, found: describe(token))
            }
        }

        private mutating func skipSeparators() {
            while peek() == .separator { advance() }
        }

        private func peek() -> Token? {
            cursor < tokens.count ? tokens[cursor] : nil
        }

        @discardableResult
        private mutating func advance() -> Token? {
            guard cursor < tokens.count else { return nil }
            defer { cursor += 1 }
            return tokens[cursor]
        }

        private func describe(_ token: Token) -> String {
            switch token {
            case .word(let w): w
            case .string(let s): "\"\(s)\""
            case .number(let n): "\(n)"
            case .leftBrace: "{"
            case .rightBrace: "}"
            case .separator: "newline"
            }
        }
    }

    // MARK: - Executor

    private struct Runner {
        let phone: any PhoneControl
        let clock: any AgentClock
        var observation: Observation
        let limits: Limits
        let startedAt: Date
        let onStatus: (@Sendable (Action) -> Void)?

        var stepsExecuted = 0
        var collectedNotes: [String] = []
        var completedSteps: [CompletedStep] = []
        var screenDirty = false
        var lastActionDrewScreen = false

        mutating func run(_ statements: [Statement]) async throws -> Outcome? {
            for statement in statements {
                try Task.checkCancellation()
                if let limitHit = checkLimits() { return limitHit }
                if let stop = try await execute(statement) {
                    return stop
                }
            }
            return nil
        }

        private mutating func execute(_ statement: Statement) async throws -> Outcome? {
            switch statement {
            case .action(let action):
                return try await executeAtomic(action)

            case .ifExists(let text, let thenBranch, let elseBranch):
                let fresh = try await freshObservation()
                if fresh.bestMatch(forText: text) != nil {
                    return try await run(thenBranch)
                } else if !elseBranch.isEmpty {
                    return try await run(elseBranch)
                }
                return nil

            case .repeatCount(let times, let body):
                var unchangedStreak = 0
                for _ in 0..<times {
                    try Task.checkCancellation()
                    if let limitHit = checkLimits() { return limitHit }
                    let beforeObs = try await freshObservation()
                    let stepsBefore = stepsExecuted
                    if let stop = try await run(body) { return stop }
                    if stepsExecuted > stepsBefore {
                        let afterObs = try await freshObservation()
                        if beforeObs.sameScrollContent(as: afterObs) {
                            unchangedStreak += 1
                            if limits.maxUnchangedLoopIterations > 0,
                               unchangedStreak >= limits.maxUnchangedLoopIterations {
                                return .abortedStuck(reason: "repeat loop left screen unchanged for \(unchangedStreak) consecutive iterations (end of scrollable content reached)")
                            }
                        } else {
                            unchangedStreak = 0
                        }
                    }
                }
                return nil

            case .whileExists(let text, let maxIterations, let body):
                return try await runWhile(text: text, expectExists: true, maxIterations: maxIterations, body: body)

            case .whileNotExists(let text, let maxIterations, let body):
                return try await runWhile(text: text, expectExists: false, maxIterations: maxIterations, body: body)

            case .waitUntil(let text, let timeoutSeconds):
                let deadline = clock.now().addingTimeInterval(min(timeoutSeconds, Limits.maxWaitUntilSeconds))
                while true {
                    try Task.checkCancellation()
                    if let limitHit = checkLimits() { return limitHit }
                    let fresh = try await freshObservation(forceRefresh: true)
                    if fresh.bestMatch(forText: text) != nil {
                        return nil
                    }
                    let remaining = deadline.timeIntervalSince(clock.now())
                    if remaining <= 0 {
                        return nil
                    }
                    try await clock.sleep(seconds: min(limits.waitUntilPollInterval, remaining))
                }

            case .collect(let tag):
                let fresh = try await freshObservation()
                let summary = Self.summarizeVisibleText(in: fresh)
                let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                let entry = cleanTag.isEmpty ? summary : "[\(cleanTag)] \(summary)"
                if !entry.isEmpty {
                    collectedNotes.append(entry)
                }
                return nil
            }
        }

        private mutating func runWhile(
            text: String,
            expectExists: Bool,
            maxIterations: Int,
            body: [Statement]
        ) async throws -> Outcome? {
            var unchangedStreak = 0
            for _ in 0..<maxIterations {
                try Task.checkCancellation()
                if let limitHit = checkLimits() { return limitHit }
                let beforeObs = try await freshObservation()
                let exists = beforeObs.bestMatch(forText: text) != nil
                guard exists == expectExists else { return nil }

                let stepsBefore = stepsExecuted
                if let stop = try await run(body) { return stop }
                if stepsExecuted > stepsBefore {
                    let afterObs = try await freshObservation()
                    if beforeObs.sameScrollContent(as: afterObs) {
                        unchangedStreak += 1
                        if limits.maxUnchangedLoopIterations > 0,
                           unchangedStreak >= limits.maxUnchangedLoopIterations {
                            let kind = expectExists ? "while_exists" : "while_not_exists"
                            return .abortedStuck(reason: "\(kind) \"\(text)\" loop left screen unchanged for \(unchangedStreak) consecutive iterations (end of scrollable content reached)")
                        }
                    } else {
                        unchangedStreak = 0
                    }
                }
            }
            return nil
        }

        private mutating func executeAtomic(_ action: Action) async throws -> Outcome? {
            if case .note(let text) = action {
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { collectedNotes.append(cleaned) }
                completedSteps.append(CompletedStep(action: action))
                return nil
            }

            if let limitHit = checkLimits() { return limitHit }
            onStatus?(action)

            switch action {
            case .tapText(let label):
                guard let hit = try await findTarget(label: label) else {
                    completedSteps.append(CompletedStep(action: action, outcome: "not found on screen"))
                    return .failed(reason: "tap_text \"\(label)\" not found on current screen")
                }
                let resolvedTap = Action.tap(element: hit.element.index)
                if let risk = RiskGate.risk(of: resolvedTap, in: hit.observation) {
                    return .interruptedByRisk(
                        description: risk,
                        pendingAction: resolvedTap,
                        originalAction: action,
                        targetLabel: hit.element.label.isEmpty ? label : hit.element.label,
                        observation: hit.observation
                    )
                }
                try await performPhone(resolvedTap, recordingAs: action, target: hit.element.label.isEmpty ? label : hit.element.label, on: hit.observation)
                return nil

            case .scrollToText(let label):
                let maxScrolls = 5
                var latest = try await freshObservation()
                if let hit = latest.bestMatch(forText: label) {
                    return try await performMatchedTap(element: hit, originalAction: action, label: label, on: latest)
                }
                for _ in 0..<maxScrolls {
                    try Task.checkCancellation()
                    if let limitHit = checkLimits() { return limitHit }
                    try await performPhone(.swipe(.up), recordingAs: .swipe(.up), target: "", on: latest)
                    let next = try await freshObservation(forceRefresh: true)
                    if let hit = next.bestMatch(forText: label) {
                        return try await performMatchedTap(element: hit, originalAction: action, label: label, on: next)
                    }
                    if next.sameScrollContent(as: latest) {
                        break
                    }
                    latest = next
                }
                completedSteps.append(CompletedStep(action: action, outcome: "not found after scrolling"))
                return .failed(reason: "scroll_to_text \"\(label)\" not found after scrolling")

            case .enter:
                let current = try await freshObservation()
                if let risk = RiskGate.risk(of: .enter, in: current) {
                    return .interruptedByRisk(
                        description: risk,
                        pendingAction: .enter,
                        originalAction: .enter,
                        targetLabel: "",
                        observation: current
                    )
                }
                try await performPhone(.enter, recordingAs: .enter, target: "", on: current)
                return nil

            case .type, .clearText:
                let current = observation
                try await performPhone(action, recordingAs: action, target: "", on: current)
                return nil

            case .swipe:
                let current = observation
                try await performPhone(action, recordingAs: action, target: "", on: current)
                return nil

            case .open, .openURL:
                let current = observation
                try await performPhone(action, recordingAs: action, target: "", on: current, drewScreen: true)
                return nil

            case .wait(let seconds):
                let clamped = max(0, min(seconds, Limits.maxSingleWaitSeconds))
                try await clock.sleep(seconds: clamped)
                try Task.checkCancellation()
                completedSteps.append(CompletedStep(action: .wait(seconds: clamped)))
                screenDirty = true
                return nil

            default:
                return .failed(reason: "disallowed script action \(action)")
            }
        }

        private mutating func performMatchedTap(
            element: ScreenElement,
            originalAction: Action,
            label: String,
            on screen: Observation
        ) async throws -> Outcome? {
            let resolvedTap = Action.tap(element: element.index)
            let name = element.label.isEmpty ? label : element.label
            if let risk = RiskGate.risk(of: resolvedTap, in: screen) {
                return .interruptedByRisk(
                    description: risk,
                    pendingAction: resolvedTap,
                    originalAction: originalAction,
                    targetLabel: name,
                    observation: screen
                )
            }
            try await performPhone(resolvedTap, recordingAs: originalAction, target: name, on: screen)
            return nil
        }

        private mutating func performPhone(
            _ phoneAction: Action,
            recordingAs recordedAction: Action,
            target: String,
            on screen: Observation,
            drewScreen: Bool = false
        ) async throws {
            try await phone.perform(phoneAction, decidedFrom: screen)
            stepsExecuted += 1
            completedSteps.append(CompletedStep(action: recordedAction, target: target))
            screenDirty = true
            lastActionDrewScreen = drewScreen
        }

        private mutating func findTarget(label: String) async throws -> (element: ScreenElement, observation: Observation)? {
            let current = try await freshObservation()
            if let hit = current.bestMatch(forText: label) {
                return (hit, current)
            }
            for _ in 0..<2 {
                try await clock.sleep(seconds: 0.22)
                try Task.checkCancellation()
                let retry = try await freshObservation(forceRefresh: true)
                if let hit = retry.bestMatch(forText: label) {
                    return (hit, retry)
                }
            }
            return nil
        }

        private mutating func freshObservation(forceRefresh: Bool = false) async throws -> Observation {
            guard screenDirty || forceRefresh else { return observation }
            if screenDirty && !lastActionDrewScreen {
                try await clock.sleep(seconds: 0.18)
                try Task.checkCancellation()
            }
            let fresh = try await phone.observe(includeImage: false)
            observation = fresh
            screenDirty = false
            lastActionDrewScreen = false
            return fresh
        }

        private func checkLimits() -> Outcome? {
            if limits.maxTotalSteps > 0, stepsExecuted >= limits.maxTotalSteps {
                return .abortedLimit(reason: "reached script step limit (\(limits.maxTotalSteps) steps)")
            }
            if limits.maxDurationSeconds > 0, clock.now().timeIntervalSince(startedAt) >= limits.maxDurationSeconds {
                return .abortedLimit(reason: "reached script duration limit (\(Int(limits.maxDurationSeconds))s)")
            }
            return nil
        }

        private static func summarizeVisibleText(in observation: Observation, maxChars: Int = 320) -> String {
            var seen = Set<String>()
            var parts: [String] = []
            for element in observation.elements {
                let text = element.label
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                guard !text.isEmpty, text != "unlabelled key", seen.insert(text).inserted else { continue }
                parts.append(text)
            }
            let joined = parts.joined(separator: " | ")
            if joined.count <= maxChars { return joined }
            return String(joined.prefix(maxChars - 1)) + "\u{2026}"
        }
    }
}
