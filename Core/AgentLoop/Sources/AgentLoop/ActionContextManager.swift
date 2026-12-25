import Foundation
import StardiveProtocol

/// Three-tier multi-turn context manager for the underlying action model inside a single task:
///
/// - **Hot visual window**: keeps raw JPEG screenshots on the newest `max(0, maxVisualFrames - 1)`
///   prior turns (so together with the current observation, the multimodal model sees up to
///   `maxVisualFrames` consecutive frames and can natively spot unchanged/bottomed-out screens).
/// - **Warm screen-content window**: strips raw JPEG data once a turn ages past the Hot window
///   (saving ~90% of visual tokens) while keeping a rich deduplicated digest of that screen's
///   visible text/items, the assistant's actions, and real execution outcomes.
/// - **Cold auto-compaction layer**: when estimated total tokens approach `tokenBudget`, folds the
///   oldest Warm turns into a structured rolling summary preserving apps, extracted screen snippets,
///   typed text, notes, and outcomes so unlimited-step tasks never overflow the model window.
struct ActionContextManager: Sendable, Equatable {
    /// Target context window budget in tokens (e.g. `128_000`, `272_000`, `1_000_000`).
    var tokenBudget: Int
    /// Maximum total screenshots included in one model call (including the current observation).
    /// For example, `3` retains screenshots on the 2 most recent prior turns + the current frame.
    var maxVisualFrames: Int

    private(set) var turns: [ConversationTurn] = []
    private(set) var compactedSummary: String = ""
    private var nextTurnIndex = 1

    /// Trigger Cold compaction once estimated context reaches 78% of `tokenBudget`, leaving room
    /// for the system prompt, current full element tree, current JPEG, and model output tokens.
    private static let compactionTriggerRatio = 0.78
    private static let estimatedTokensPerImage = 1_400

    init(tokenBudget: Int = 272_000, maxVisualFrames: Int = 3) {
        self.tokenBudget = max(16_000, tokenBudget)
        self.maxVisualFrames = max(1, maxVisualFrames)
    }

    /// Clears all managed multi-turn context (used when starting a fresh unrelated task).
    mutating func reset() {
        turns.removeAll()
        compactedSummary = ""
        nextTurnIndex = 1
    }

    /// Appends one completed model round, enforces Hot->Warm image eviction, and runs Warm->Cold
    /// compaction whenever estimated tokens approach `tokenBudget`.
    mutating func recordTurn(
        observation: Observation,
        assistantActions: [Action],
        outcomes: [CompletedStep],
        userMessage: String = ""
    ) {
        guard !assistantActions.isEmpty || !outcomes.isEmpty else { return }
        let turn = ConversationTurn(
            turnIndex: nextTurnIndex,
            appBundleID: observation.appBundleID,
            screenWidth: observation.width,
            screenHeight: observation.height,
            screenSummary: Self.summarizeScreen(observation),
            jpeg: observation.jpeg,
            assistantActions: assistantActions,
            outcomes: outcomes,
            userMessage: userMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        nextTurnIndex += 1
        turns.append(turn)
        enforceHotVisualWindow()
        compactWarmToColdIfNeeded()
    }

    /// Builds a concise, deduplicated text digest of visible elements on `observation` so Warm
    /// turns preserve orders, prices, dates, messages, and bottom-of-list banners even after the
    /// raw screenshot is pruned.
    static func summarizeScreen(_ observation: Observation, maxChars: Int = 1_200) -> String {
        guard !observation.elements.isEmpty else { return "(no listed elements)" }
        var seen = Set<String>()
        var parts: [String] = []
        var total = 0
        for element in observation.elements {
            let raw = element.label.isEmpty ? element.identifier : element.label
            let cleaned = raw
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !cleaned.isEmpty, cleaned != "unlabelled key" else { continue }
            guard seen.insert(cleaned).inserted else { continue }
            let sep = parts.isEmpty ? 0 : 3 // " | "
            if total + sep + cleaned.count > maxChars {
                let remaining = maxChars - total - sep
                if remaining >= 12 {
                    parts.append(String(cleaned.prefix(remaining - 1)) + "\u{2026}")
                }
                break
            }
            parts.append(cleaned)
            total += sep + cleaned.count
        }
        return parts.isEmpty ? "(no readable text)" : parts.joined(separator: " | ")
    }

    /// Conservative token estimate across mixed Chinese/English text and retained screenshots.
    func estimatedTokens() -> Int {
        var total = Self.estimateTextTokens(compactedSummary)
        for turn in turns {
            total += Self.estimateTurnTokens(turn)
        }
        return total
    }

    // MARK: - Tier transitions

    /// Keeps raw JPEGs only on the newest `max(0, maxVisualFrames - 1)` prior turns so together
    /// with the current observation the model sees at most `maxVisualFrames` consecutive images.
    private mutating func enforceHotVisualWindow() {
        let keepPriorImages = max(0, maxVisualFrames - 1)
        let cutoff = max(0, turns.count - keepPriorImages)
        for index in 0..<cutoff where turns[index].jpeg != nil {
            turns[index].jpeg = nil
        }
    }

    /// When estimated tokens exceed the trigger threshold, folds the oldest Warm turns into
    /// `compactedSummary` while preserving at least the Hot visual window + newest Warm turns.
    private mutating func compactWarmToColdIfNeeded() {
        let triggerTokens = Int(Double(tokenBudget) * Self.compactionTriggerRatio)
        let minRetainedTurns = max(maxVisualFrames, 4)
        guard turns.count > minRetainedTurns, estimatedTokens() > triggerTokens else { return }

        // Drop oldest turns in chunks until back under ~62% of budget (so compaction does not
        // thrash on every single step and cloud prefix caching stays stable between compactions).
        let targetTokens = Int(Double(tokenBudget) * 0.62)
        var evicted: [ConversationTurn] = []
        while turns.count > minRetainedTurns, estimatedTokens() > targetTokens {
            evicted.append(turns.removeFirst())
        }
        guard !evicted.isEmpty else { return }

        let digest = Self.summarizeEvictedTurns(evicted)
        if compactedSummary.isEmpty {
            compactedSummary = digest
        } else {
            compactedSummary += "\n" + digest
        }

        // Bound Cold summary to <= 12% of tokenBudget (in characters, ~2 chars/token).
        let maxColdChars = max(1_600, min(40_000, Int(Double(tokenBudget) * 0.24)))
        if compactedSummary.count > maxColdChars {
            let trimmed = String(compactedSummary.suffix(maxColdChars - 32))
            if let newline = trimmed.firstIndex(of: "\n") {
                compactedSummary = "[Earlier turns compressed]\n" + String(trimmed[trimmed.index(after: newline)...])
            } else {
                compactedSummary = "[Earlier turns compressed] " + trimmed
            }
        }
    }

    private static func summarizeEvictedTurns(_ turns: [ConversationTurn]) -> String {
        guard let first = turns.first, let last = turns.last else { return "" }
        let rangeLabel = first.turnIndex == last.turnIndex
            ? "Turn \(first.turnIndex)"
            : "Turns \(first.turnIndex)-\(last.turnIndex)"

        var apps: [String] = []
        var actions: [String] = []
        var screenSnippets: [String] = []
        var notes: [String] = []

        for turn in turns {
            if !turn.appBundleID.isEmpty, !apps.contains(turn.appBundleID) {
                apps.append(turn.appBundleID)
            }
            let snippet = turn.screenSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !snippet.isEmpty, snippet != "(no listed elements)", snippet != "(no readable text)" {
                let clipped = snippet.count > 180 ? String(snippet.prefix(179)) + "\u{2026}" : snippet
                if !screenSnippets.contains(clipped) {
                    screenSnippets.append(clipped)
                }
            }
            for step in turn.outcomes {
                switch step.action {
                case .open(let app):
                    let entry = "open \"\(app)\""
                    if !actions.contains(entry) { actions.append(entry) }
                case .type(let text):
                    let entry = "type \"\(text.prefix(40))\""
                    if !actions.contains(entry) { actions.append(entry) }
                case .note(let text):
                    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty, !notes.contains(clean) { notes.append(clean) }
                case .say(let text):
                    let entry = "say \"\(text.prefix(60))\""
                    if !actions.contains(entry) { actions.append(entry) }
                case .swipe(let dir) where step.outcome.contains("reached end"):
                    actions.append("swipe \(dir.rawValue) [reached end]")
                default:
                    break
                }
            }
        }

        var parts: [String] = []
        if !apps.isEmpty { parts.append("apps: \(apps.prefix(4).joined(separator: ", "))") }
        if !actions.isEmpty { parts.append("key actions: \(actions.prefix(6).joined(separator: "; "))") }
        if !notes.isEmpty { parts.append("notes: \(notes.prefix(6).joined(separator: "; "))") }
        if !screenSnippets.isEmpty {
            parts.append("seen content: \(screenSnippets.prefix(4).joined(separator: " // "))")
        }
        return "[\(rangeLabel)] " + (parts.isEmpty ? "completed" : parts.joined(separator: " | "))
    }

    private static func estimateTurnTokens(_ turn: ConversationTurn) -> Int {
        var tokens = 32 // message framing overhead
        tokens += estimateTextTokens(turn.screenSummary)
        tokens += estimateTextTokens(turn.userMessage)
        tokens += turn.assistantActions.count * 10
        for step in turn.outcomes {
            tokens += 8 + estimateTextTokens(step.target) + estimateTextTokens(step.outcome)
        }
        if turn.jpeg != nil {
            tokens += estimatedTokensPerImage
        }
        return tokens
    }

    private static func estimateTextTokens(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        // CJK characters are roughly 1–1.5 chars/token; ASCII is ~4 chars/token.
        var cjkCount = 0
        var otherCount = 0
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x2E80 {
                cjkCount += 1
            } else {
                otherCount += 1
            }
        }
        return cjkCount + (otherCount + 3) / 4
    }
}
