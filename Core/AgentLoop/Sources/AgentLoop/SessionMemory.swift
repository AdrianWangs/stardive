import Foundation
import StardiveProtocol

/// Cross-turn memory for a voice session.
///
/// Recent turns are rendered in rich detail (instruction, foreground app, condensed key actions,
/// spoken answer and outcome). Whenever the number of turns exceeds `recentDetailLimit` or the
/// total rendered character count exceeds `maxCharacters`, older turns are automatically
/// compressed into compact `[Earlier] ...` rolling summary lines that preserve apps opened,
/// text typed, facts/answers stated and outcomes while stripping repetitive low-level tap noise.
public struct SessionMemory: Sendable, Equatable {
    /// One completed or halted task turn recorded in session memory.
    public struct Entry: Sendable, Equatable {
        /// What the user asked for during this turn.
        public var instruction: String
        /// Foreground app bundle identifier when known; empty when unknown.
        public var appBundleID: String
        /// Steps performed during this turn, oldest first.
        public var steps: [CompletedStep]
        /// Answer spoken via `say`, if any.
        public var answer: String?
        /// Summary from `done` or short error/halt outcome.
        public var outcome: String
        /// Scratchpad notes captured during this turn via `note "..."` or script `collect`.
        public var notes: [String]

        public init(
            instruction: String,
            appBundleID: String = "",
            steps: [CompletedStep] = [],
            answer: String? = nil,
            outcome: String = "",
            notes: [String] = []
        ) {
            self.instruction = instruction
            self.appBundleID = appBundleID
            self.steps = steps
            self.answer = answer
            self.outcome = outcome
            self.notes = notes
        }
    }

    public static let defaultRecentDetailLimit = 5
    public static let defaultMaxHistorySteps = 16
    public static let marathonFoldThreshold = 60

    public var maxTurns: Int
    public var maxCharacters: Int
    public var recentDetailLimit: Int
    public private(set) var entries: [Entry] = []

    public init(
        maxTurns: Int = 0,
        maxCharacters: Int = 3200,
        recentDetailLimit: Int = SessionMemory.defaultRecentDetailLimit
    ) {
        self.maxTurns = max(0, maxTurns)
        self.maxCharacters = max(0, maxCharacters)
        self.recentDetailLimit = max(0, recentDetailLimit)
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    /// Records a completed or halted turn, evicting the oldest entries beyond `maxTurns`.
    public mutating func record(_ entry: Entry) {
        guard maxTurns > 0 else { return }
        let cleanedInstruction = entry.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedAnswer = (entry.answer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedOutcome = entry.outcome.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasNotes = entry.notes.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !cleanedInstruction.isEmpty || !entry.steps.isEmpty || !cleanedAnswer.isEmpty || !cleanedOutcome.isEmpty || hasNotes else {
            return
        }
        entries.append(entry)
        if entries.count > maxTurns {
            entries.removeFirst(entries.count - maxTurns)
        }
    }

    /// Resets all stored session memory.
    public mutating func clear() {
        entries.removeAll()
    }

    /// Renders session memory lines ready for `ModelRequest.sessionMemory`, always bounded by
    /// `maxTurns` and `maxCharacters`.
    public func render() -> [String] {
        guard maxTurns > 0, maxCharacters > 0, !entries.isEmpty else { return [] }

        let detailCount = min(entries.count, recentDetailLimit)
        var older = Array(entries.prefix(entries.count - detailCount))
        var recent = Array(entries.suffix(detailCount))

        var lines = compose(older: older, recent: recent, tightRecent: false)
        while Self.totalLength(lines) > maxCharacters, recent.count > 1 {
            older.append(recent.removeFirst())
            lines = compose(older: older, recent: recent, tightRecent: false)
        }

        if Self.totalLength(lines) <= maxCharacters {
            return lines
        }

        // At most one recent entry remains; try compacting its step details first.
        if recent.count == 1 {
            lines = compose(older: older, recent: recent, tightRecent: true)
            if Self.totalLength(lines) <= maxCharacters {
                return lines
            }
        }

        return fitWithinBudget(older: older, recent: recent)
    }

    /// Compresses an overly long single-task step history so context stays rich and accurate
    /// without bloating latency. Preserves recent steps verbatim and retains high-signal earlier
    /// milestones (`open`, `type`, `enter`, `say`, `done`, failures) while collapsing repetitive
    /// low-level tap/swipe noise.
    public static func compressSteps(
        _ steps: [CompletedStep],
        limit: Int = SessionMemory.defaultMaxHistorySteps
    ) -> [CompletedStep] {
        guard limit > 0 else { return [] }
        guard steps.count > limit else { return steps }
        if limit == 1 { return [steps[steps.count - 1]] }

        let recentKeep = max(1, min(limit - 1, max(4, (limit * 2) / 3)))
        let splitIndex = max(0, steps.count - recentKeep)
        let recentSlice = Array(steps[splitIndex...])
        let earlierSlice = collapseConsecutiveSwipes(Array(steps[..<splitIndex]))
        let earlierBudget = limit - recentSlice.count

        guard earlierSlice.count > earlierBudget else {
            return earlierSlice + recentSlice
        }

        // Select up to `earlierBudget` steps from `earlierSlice` by signal priority, preserving order.
        let indexed = earlierSlice.enumerated().map { ($0.offset, $0.element, stepPriority($0.element)) }
        var chosenIndices: Set<Int> = []

        for priority in [2, 1, 0] where chosenIndices.count < earlierBudget {
            let matching = indexed.filter { $0.2 == priority }
            let remaining = earlierBudget - chosenIndices.count
            if matching.count <= remaining {
                for item in matching { chosenIndices.insert(item.0) }
            } else {
                // Keep the earliest milestone and the newest ones that fit.
                if remaining == 1 {
                    chosenIndices.insert(matching[matching.count - 1].0)
                } else {
                    chosenIndices.insert(matching[0].0)
                    for item in matching.suffix(remaining - 1) {
                        chosenIndices.insert(item.0)
                    }
                }
            }
        }

        let keptEarlier = earlierSlice.enumerated()
            .filter { chosenIndices.contains($0.offset) }
            .map(\.element)
        return keptEarlier + recentSlice
    }

    /// Compresses a single task's step history when it exceeds `limit`, returning both the bounded
    /// step list AND a compact natural-language summary of all dropped earlier steps so unlimited
    /// long tasks stay fast without forgetting earlier progress.
    public static func compressTaskHistory(
        _ steps: [CompletedStep],
        limit: Int = SessionMemory.defaultMaxHistorySteps
    ) -> (summary: String?, keptSteps: [CompletedStep]) {
        guard limit > 0, steps.count > limit else { return (nil, steps) }
        let kept = compressSteps(steps, limit: limit)
        let omittedCount = max(0, steps.count - kept.count)
        guard omittedCount > 0 else { return (nil, kept) }

        // Summarize the earlier prefix that had steps dropped.
        let recentKeep = max(1, min(limit - 1, max(4, (limit * 2) / 3)))
        let earlierPrefix = Array(steps.prefix(max(0, steps.count - recentKeep)))
        let summary = summarizeDroppedSteps(earlierPrefix, omittedCount: omittedCount)
        return (summary, kept)
    }

    /// Summarizes a chunk of older steps into one compact rolling line (used both for live
    /// prompt compression and for compacting very long in-memory task histories).
    public static func summarizeDroppedSteps(_ steps: [CompletedStep], omittedCount: Int? = nil) -> String? {
        guard !steps.isEmpty else { return nil }
        var apps: [String] = []
        var typed: [String] = []
        var answers: [String] = []
        var tapped: [String] = []
        var failures = 0

        for step in steps {
            if step.outcome != "ok" && !step.outcome.isEmpty { failures += 1 }
            switch step.action {
            case .open(let app):
                let clean = singleLine(app)
                if !clean.isEmpty, !apps.contains(clean) { apps.append(clean) }
            case .openURL(let url):
                let clean = clip(singleLine(url), max: 40)
                if !clean.isEmpty, !apps.contains(clean) { apps.append(clean) }
            case .type(let text):
                let clean = clip(singleLine(text), max: 32)
                if !clean.isEmpty, !typed.contains(clean) { typed.append(clean) }
            case .say(let text):
                let clean = clip(singleLine(text), max: 60)
                if !clean.isEmpty, !answers.contains(clean) { answers.append(clean) }
            case .tap, .tapPoint, .doubleTap, .longPress:
                let clean = clip(singleLine(step.target), max: 24)
                if !clean.isEmpty, !tapped.contains(clean) { tapped.append(clean) }
            case .tapText(let label), .scrollToText(let label):
                let clean = clip(singleLine(step.target.isEmpty ? label : step.target), max: 24)
                if !clean.isEmpty, !tapped.contains(clean) { tapped.append(clean) }
            default:
                break
            }
        }

        var parts: [String] = []
        if !apps.isEmpty { parts.append("opened \(apps.prefix(4).joined(separator: ", "))") }
        if !typed.isEmpty { parts.append("typed \(typed.prefix(4).map { "\"\($0)\"" }.joined(separator: ", "))") }
        if !tapped.isEmpty { parts.append("tapped \(tapped.prefix(5).map { "\"\($0)\"" }.joined(separator: ", "))") }
        if !answers.isEmpty { parts.append("said \(answers.prefix(2).map { "\"\($0)\"" }.joined(separator: ", "))") }
        if failures > 0 { parts.append("\(failures) failed attempts") }

        let countLabel = omittedCount ?? steps.count
        if parts.isEmpty {
            return "\(countLabel) earlier actions completed"
        }
        return clip("\(countLabel) earlier steps (\(parts.joined(separator: "; ")))", max: 320)
    }

    /// Bounds accumulated mid-task steering/correction lines in `assignment.earlier` so unlimited
    /// interactive tasks never blow up the instruction header.
    public static func compactInstructionHistory(_ earlier: String, maxCharacters: Int = 600) -> String {
        let lines = earlier
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "" }
        let joined = lines.joined(separator: "\n")
        guard joined.count > maxCharacters else { return joined }
        if lines.count == 1 { return clip(lines[0], max: maxCharacters) }

        let first = clip(lines[0], max: max(80, maxCharacters / 3))
        var tail: [String] = []
        var used = first.count + 48 // room for compressed marker
        for line in lines.dropFirst().reversed() {
            let clipped = clip(line, max: 140)
            if used + clipped.count + 1 <= maxCharacters {
                tail.append(clipped)
                used += clipped.count + 1
            } else {
                break
            }
        }
        let droppedCount = max(0, lines.count - 1 - tail.count)
        var result = [first]
        if droppedCount > 0 {
            result.append("[Earlier \(droppedCount) steering updates compressed]")
        }
        result.append(contentsOf: tail.reversed())
        return result.joined(separator: "\n")
    }

    /// For marathon single tasks (> 60 steps), lightly folds consecutive successful `swipe` and `wait`
    /// steps without discarding earlier meaningful steps. Shorter tasks keep full raw history verbatim;
    /// core findings are maintained by the AI itself via `plan` and `note`.
    public static func lightlyFoldLongTaskHistory(
        _ steps: [CompletedStep],
        threshold: Int = SessionMemory.marathonFoldThreshold
    ) -> [CompletedStep] {
        guard threshold > 0, steps.count > threshold else { return steps }
        var result: [CompletedStep] = []
        result.reserveCapacity(steps.count)
        var i = 0
        while i < steps.count {
            let step = steps[i]
            if case .swipe(let dir) = step.action, step.outcome == "ok" {
                var count = 1
                while i + count < steps.count,
                      steps[i + count].action == .swipe(dir),
                      steps[i + count].outcome == "ok" {
                    count += 1
                }
                if count > 1 {
                    result.append(CompletedStep(action: .swipe(dir), target: step.target, outcome: "ok (x\(count))"))
                } else {
                    result.append(step)
                }
                i += count
            } else if case .wait = step.action, step.outcome == "ok" {
                var count = 1
                while i + count < steps.count,
                      case .wait = steps[i + count].action,
                      steps[i + count].outcome == "ok" {
                    count += 1
                }
                if count > 1 {
                    result.append(CompletedStep(action: step.action, target: step.target, outcome: "ok (x\(count))"))
                } else {
                    result.append(step)
                }
                i += count
            } else {
                result.append(step)
                i += 1
            }
        }
        return result
    }

    // MARK: - Rendering helpers

    private static let earlierPrefix = "[Earlier] "
    private static let earlierLineTarget = 420

    private func compose(older: [Entry], recent: [Entry], tightRecent: Bool) -> [String] {
        var result = buildEarlierLines(older)
        for (index, entry) in recent.enumerated() {
            let tight = tightRecent && index == recent.count - 1
            result.append(tight ? formatTightDetailed(entry) : formatDetailed(entry))
        }
        return result
    }

    private func fitWithinBudget(older: [Entry], recent: [Entry]) -> [String] {
        guard let last = recent.first else {
            let packed = packEarlierLine(older, maxLength: maxCharacters)
            return packed.isEmpty ? [] : [packed]
        }

        let tightLast = formatTightDetailed(last)
        if older.isEmpty {
            return [Self.clip(tightLast, max: maxCharacters)]
        }

        // Reserve room for both `[Earlier] ...` and the latest turn when budget allows.
        let minEarlierWidth = Self.earlierPrefix.count + 12
        let recentMax: Int
        if maxCharacters >= minEarlierWidth + 40 {
            recentMax = min(tightLast.count, max(40, (maxCharacters * 2) / 3))
        } else {
            recentMax = maxCharacters
        }
        let recentLine = Self.clip(tightLast, max: recentMax)
        let earlierBudget = maxCharacters - recentLine.count - 1
        if earlierBudget >= minEarlierWidth {
            let earlierLine = packEarlierLine(older, maxLength: earlierBudget)
            if !earlierLine.isEmpty {
                return [earlierLine, recentLine]
            }
        }
        return [Self.clip(tightLast, max: maxCharacters)]
    }

    private func buildEarlierLines(_ older: [Entry]) -> [String] {
        guard !older.isEmpty else { return [] }
        let fragments = older.map(formatCompactFragment).filter { !$0.isEmpty }
        guard !fragments.isEmpty else { return [] }

        var lines: [String] = []
        var current = Self.earlierPrefix
        for fragment in fragments {
            let separator = current == Self.earlierPrefix ? "" : "; "
            if current != Self.earlierPrefix,
               current.count + separator.count + fragment.count > Self.earlierLineTarget {
                lines.append(current)
                current = Self.earlierPrefix + fragment
            } else {
                current += separator + fragment
            }
        }
        if current != Self.earlierPrefix {
            lines.append(current)
        }
        return lines
    }

    /// Packs the newest compressed fragments into a single `[Earlier] ...` line within `maxLength`.
    private func packEarlierLine(_ older: [Entry], maxLength: Int) -> String {
        guard maxLength > Self.earlierPrefix.count else { return "" }
        let fragments = older.map(formatCompactFragment).filter { !$0.isEmpty }
        guard !fragments.isEmpty else { return "" }

        let bodyBudget = maxLength - Self.earlierPrefix.count
        var chosen: [String] = []
        var used = 0
        for fragment in fragments.reversed() {
            let sep = chosen.isEmpty ? 0 : 2 // "; "
            if used + sep + fragment.count <= bodyBudget {
                chosen.append(fragment)
                used += sep + fragment.count
            } else if chosen.isEmpty {
                chosen.append(Self.clip(fragment, max: bodyBudget))
                break
            } else {
                break
            }
        }
        guard !chosen.isEmpty else { return "" }
        return Self.earlierPrefix + chosen.reversed().joined(separator: "; ")
    }

    private func formatDetailed(_ entry: Entry) -> String {
        var header = "-"
        let instruction = Self.singleLine(entry.instruction)
        if !instruction.isEmpty {
            header += " \"\(Self.clip(instruction, max: 160))\""
        }
        if !entry.appBundleID.isEmpty {
            header += " [\(entry.appBundleID)]"
        }

        var parts = [header]
        let stepsSummary = formatCondensedSteps(entry.steps)
        if !stepsSummary.isEmpty {
            parts.append("steps: \(stepsSummary)")
        }
        let notesList = effectiveNotes(for: entry)
        if !notesList.isEmpty {
            let renderedNotes = notesList.prefix(4).map { Self.clip($0, max: 90) }.joined(separator: "; ")
            parts.append("notes: \(renderedNotes)")
        }
        if let answer = effectiveAnswer(for: entry) {
            parts.append("said: \"\(Self.clip(answer, max: 180))\"")
        }
        if let outcome = effectiveOutcome(for: entry) {
            parts.append("outcome: \(Self.clip(outcome, max: 120))")
        }
        return parts.joined(separator: " | ")
    }

    private func formatTightDetailed(_ entry: Entry) -> String {
        var header = "-"
        let instruction = Self.singleLine(entry.instruction)
        if !instruction.isEmpty {
            header += " \"\(Self.clip(instruction, max: 100))\""
        }
        if !entry.appBundleID.isEmpty {
            header += " [\(entry.appBundleID)]"
        }

        var parts = [header]
        let notesList = effectiveNotes(for: entry)
        if !notesList.isEmpty {
            let renderedNotes = notesList.prefix(2).map { Self.clip($0, max: 60) }.joined(separator: "; ")
            parts.append("notes: \(renderedNotes)")
        }
        if let answer = effectiveAnswer(for: entry) {
            parts.append("said: \"\(Self.clip(answer, max: 120))\"")
        }
        if let outcome = effectiveOutcome(for: entry) {
            parts.append("outcome: \(Self.clip(outcome, max: 80))")
        }
        return parts.joined(separator: " | ")
    }

    /// Compact rolling summary fragment for older turns: preserves apps opened, text typed,
    /// scratchpad notes, facts/answers stated and outcomes while stripping repetitive low-level tap noise.
    private func formatCompactFragment(_ entry: Entry) -> String {
        var appsOpened: [String] = []
        var typedTexts: [String] = []
        var answers: [String] = []
        var notes: [String] = []

        for step in entry.steps {
            switch step.action {
            case .open(let app):
                let clean = Self.singleLine(app)
                if !clean.isEmpty, !appsOpened.contains(clean) { appsOpened.append(clean) }
            case .type(let text):
                let clean = Self.clip(Self.singleLine(text), max: 40)
                if !clean.isEmpty, !typedTexts.contains(clean) { typedTexts.append(clean) }
            case .note(let text):
                let clean = Self.clip(Self.singleLine(text), max: 60)
                if !clean.isEmpty, !notes.contains(clean) { notes.append(clean) }
            case .say(let text):
                let clean = Self.clip(Self.singleLine(text), max: 80)
                if !clean.isEmpty, !answers.contains(clean) { answers.append(clean) }
            default:
                break
            }
        }

        for note in entry.notes {
            let clean = Self.clip(Self.singleLine(note), max: 60)
            if !clean.isEmpty, !notes.contains(clean) { notes.append(clean) }
        }

        if let explicitAnswer = entry.answer {
            let clean = Self.clip(Self.singleLine(explicitAnswer), max: 80)
            if !clean.isEmpty, !answers.contains(clean) { answers.append(clean) }
        }

        let appPrefix: String
        if !appsOpened.isEmpty {
            appPrefix = appsOpened.prefix(3).joined(separator: ", ")
        } else if !entry.appBundleID.isEmpty, entry.appBundleID != "com.apple.springboard" {
            appPrefix = Self.shortAppName(from: entry.appBundleID)
        } else {
            appPrefix = ""
        }

        var details: [String] = []
        if !typedTexts.isEmpty {
            let joined = typedTexts.prefix(3).map { "\"\($0)\"" }.joined(separator: ", ")
            details.append("typed \(joined)")
        }
        if !notes.isEmpty {
            let joined = notes.prefix(2).joined(separator: "; ")
            details.append("notes: \(joined)")
        }
        if !answers.isEmpty {
            let joined = answers.prefix(2).map { "\"\($0)\"" }.joined(separator: ", ")
            details.append("said \(joined)")
        }

        let outcome = effectiveOutcome(for: entry).map { Self.clip($0, max: 60) }
        let instruction = Self.clip(Self.singleLine(entry.instruction), max: 50)

        var summary: String
        if !appPrefix.isEmpty, !details.isEmpty {
            summary = "\(appPrefix): \(details.joined(separator: ", "))"
        } else if !appPrefix.isEmpty {
            summary = "opened \(appPrefix)"
            if !instruction.isEmpty, appsOpened.isEmpty {
                summary = "\(appPrefix): \"\(instruction)\""
            }
        } else if !details.isEmpty {
            summary = details.joined(separator: ", ")
        } else if !instruction.isEmpty {
            summary = "\"\(instruction)\""
        } else {
            summary = ""
        }

        if let outcome, !outcome.isEmpty {
            if summary.isEmpty {
                summary = outcome
            } else if !summary.localizedCaseInsensitiveContains(outcome) {
                summary += " -> \(outcome)"
            }
        }
        return summary
    }

    private func formatCondensedSteps(_ steps: [CompletedStep]) -> String {
        guard !steps.isEmpty else { return "" }
        struct Token {
            let text: String
            let highSignal: Bool
        }

        var tokens: [Token] = []
        var index = 0
        while index < steps.count {
            let step = steps[index]
            let isFailure = step.outcome != "ok" && !step.outcome.isEmpty

            switch step.action {
            case .wait, .plan, .note, .needHelp, .loadScriptGuide, .saveSkill, .confirm, .say, .done:
                index += 1
                continue
            case .swipe(let direction):
                if !isFailure {
                    var count = 1
                    while index + count < steps.count,
                          steps[index + count].action == .swipe(direction),
                          steps[index + count].outcome == "ok" {
                        count += 1
                    }
                    let label = count > 1 ? "swipe \(direction.rawValue) x\(count)" : "swipe \(direction.rawValue)"
                    tokens.append(Token(text: label, highSignal: false))
                    index += count
                    continue
                }
                tokens.append(Token(text: "swipe \(direction.rawValue) [\(Self.clip(step.outcome, max: 40))]", highSignal: true))
            case .open(let app):
                let suffix = isFailure ? " [\(Self.clip(step.outcome, max: 40))]" : ""
                tokens.append(Token(text: "open \"\(Self.clip(Self.singleLine(app), max: 40))\"\(suffix)", highSignal: true))
            case .openURL(let url):
                let suffix = isFailure ? " [\(Self.clip(step.outcome, max: 40))]" : ""
                tokens.append(Token(text: "open_url \"\(Self.clip(Self.singleLine(url), max: 40))\"\(suffix)", highSignal: true))
            case .clearText:
                let suffix = isFailure ? " [\(Self.clip(step.outcome, max: 40))]" : ""
                tokens.append(Token(text: "clear_text\(suffix)", highSignal: isFailure))
            case .type(let text):
                let suffix = isFailure ? " [\(Self.clip(step.outcome, max: 40))]" : ""
                tokens.append(Token(text: "type \"\(Self.clip(Self.singleLine(text), max: 50))\"\(suffix)", highSignal: true))
            case .enter:
                let suffix = isFailure ? " [\(Self.clip(step.outcome, max: 40))]" : ""
                tokens.append(Token(text: "enter\(suffix)", highSignal: true))
            case .home:
                let suffix = isFailure ? " [\(Self.clip(step.outcome, max: 40))]" : ""
                tokens.append(Token(text: "home\(suffix)", highSignal: true))
            case .tap, .tapPoint, .doubleTap, .longPress:
                let target = Self.singleLine(step.target)
                let suffix = isFailure ? " [\(Self.clip(step.outcome, max: 40))]" : ""
                if !target.isEmpty {
                    tokens.append(Token(text: "tap \"\(Self.clip(target, max: 35))\"\(suffix)", highSignal: isFailure))
                } else if isFailure {
                    tokens.append(Token(text: "tap\(suffix)", highSignal: true))
                }
            case .tapText(let label), .scrollToText(let label):
                let target = Self.singleLine(step.target.isEmpty ? label : step.target)
                let suffix = isFailure ? " [\(Self.clip(step.outcome, max: 40))]" : ""
                tokens.append(Token(text: "tap \"\(Self.clip(target, max: 35))\"\(suffix)", highSignal: isFailure))
            case .runScript:
                let suffix = isFailure ? " [\(Self.clip(step.outcome, max: 40))]" : ""
                tokens.append(Token(text: "script\(suffix)", highSignal: true))
            }
            index += 1
        }

        let maxTokens = 6
        guard tokens.count > maxTokens else {
            return tokens.map(\.text).joined(separator: ", ")
        }

        var keptIndices: Set<Int> = []
        for (i, token) in tokens.enumerated() where token.highSignal && keptIndices.count < maxTokens {
            keptIndices.insert(i)
        }
        // Fill remaining slots with the newest tokens so recent actions remain visible.
        for i in stride(from: tokens.count - 1, through: 0, by: -1) where keptIndices.count < maxTokens {
            keptIndices.insert(i)
        }
        let ordered = keptIndices.sorted().map { tokens[$0].text }
        let omitted = tokens.count - ordered.count
        return ordered.joined(separator: ", ") + " (+\(omitted) more)"
    }

    private func effectiveNotes(for entry: Entry) -> [String] {
        var result: [String] = []
        for note in entry.notes {
            let clean = Self.singleLine(note)
            if !clean.isEmpty, !result.contains(clean) { result.append(clean) }
        }
        for step in entry.steps {
            if case .note(let text) = step.action {
                let clean = Self.singleLine(text)
                if !clean.isEmpty, !result.contains(clean) { result.append(clean) }
            }
        }
        return result
    }

    private func effectiveAnswer(for entry: Entry) -> String? {
        if let explicit = entry.answer {
            let clean = Self.singleLine(explicit)
            if !clean.isEmpty { return clean }
        }
        for step in entry.steps.reversed() {
            if case .say(let text) = step.action {
                let clean = Self.singleLine(text)
                if !clean.isEmpty { return clean }
            }
        }
        return nil
    }

    private func effectiveOutcome(for entry: Entry) -> String? {
        let clean = Self.singleLine(entry.outcome)
        if !clean.isEmpty { return clean }
        for step in entry.steps.reversed() {
            if case .done(let summary) = step.action {
                let text = Self.singleLine(summary)
                if !text.isEmpty { return text }
            }
        }
        return nil
    }

    private static func collapseConsecutiveSwipes(_ steps: [CompletedStep]) -> [CompletedStep] {
        var result: [CompletedStep] = []
        var i = 0
        while i < steps.count {
            let step = steps[i]
            if case .swipe(let dir) = step.action, step.outcome == "ok" {
                var count = 1
                while i + count < steps.count,
                      steps[i + count].action == .swipe(dir),
                      steps[i + count].outcome == "ok" {
                    count += 1
                }
                if count > 1 {
                    result.append(CompletedStep(action: .swipe(dir), target: step.target, outcome: "ok (x\(count))"))
                } else {
                    result.append(step)
                }
                i += count
            } else {
                result.append(step)
                i += 1
            }
        }
        return result
    }

    private static func stepPriority(_ step: CompletedStep) -> Int {
        if step.outcome != "ok" && !step.outcome.isEmpty { return 2 }
        switch step.action {
        case .open, .openURL, .type, .enter, .home, .plan, .note, .needHelp, .runScript, .saveSkill, .say, .done:
            return 2
        case .tap, .tapPoint, .doubleTap, .longPress:
            return step.target.isEmpty ? 0 : 1
        case .tapText, .scrollToText, .clearText:
            return 1
        case .swipe:
            return 1
        case .wait, .confirm, .loadScriptGuide:
            return 0
        }
    }

    private static func shortAppName(from bundleID: String) -> String {
        let last = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        return last.isEmpty ? bundleID : last
    }

    private static func singleLine(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " / ")
    }

    private static func clip(_ text: String, max: Int) -> String {
        guard max > 0 else { return "" }
        guard text.count > max else { return text }
        if max == 1 { return "\u{2026}" }
        return String(text.prefix(max - 1)) + "\u{2026}"
    }

    private static func totalLength(_ lines: [String]) -> Int {
        guard !lines.isEmpty else { return 0 }
        return lines.reduce(0) { $0 + $1.count } + (lines.count - 1)
    }
}
