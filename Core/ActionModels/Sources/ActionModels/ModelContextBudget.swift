import Foundation

/// Resolves safe native context window budgets (in tokens) for supported action models.
///
/// Modern flagship vision models support large context windows (272K–1M tokens). Auto mode matches
/// each model's native window cleanly, while manual overrides let power users cap or expand the
/// active task context budget before Cold-tier auto-compaction engages.
public enum ModelContextBudget {
    /// Returns the safe native context window budget (in tokens) for `modelID`.
    public static func defaultContextTokens(forModelID modelID: String) -> Int {
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let millionPrefixes = [
            "google/gemini-",
            "gemini-",
            "openai/gpt-6",
            "gpt-6",
            "openai/gpt-5.4",
            "gpt-5.4",
            "openai/gpt-4.1",
            "gpt-4.1",
            "anthropic/claude-sonnet-5",
            "anthropic/claude-opus-5",
            "claude-sonnet-5",
            "claude-opus-5",
            "qwen/qwen4",
            "qwen4",
        ]
        if millionPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return 1_000_000
        }

        let k272Prefixes = [
            "openai/gpt-5",
            "gpt-5",
            "openai/o3",
            "o3",
            "openai/o4",
            "o4",
        ]
        if k272Prefixes.contains(where: { lower.hasPrefix($0) }) {
            return 272_000
        }

        let k200Prefixes = [
            "anthropic/claude-",
            "claude-",
        ]
        if k200Prefixes.contains(where: { lower.hasPrefix($0) }) {
            return 200_000
        }

        return 128_000
    }

    /// Computes the active context window budget (in tokens) given a user preference (`requested <= 0`
    /// selects Auto mode matched to `modelID`).
    public static func effectiveBudgetTokens(requested: Int, modelID: String) -> Int {
        if requested > 0 {
            return requested
        }
        return defaultContextTokens(forModelID: modelID)
    }
}
