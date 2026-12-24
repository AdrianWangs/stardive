import StardiveProtocol

/// The space in which a model is shown positions and writes `tap_xy` points.
public enum ModelCoordinates: Sendable, Equatable {
    /// Screen points, origin top left, the space `Action.tapPoint` uses.
    case points
    /// 0 to 1000 across the screen's width and down its height. Vision models trained on
    /// normalized 0-1000 grounding coordinates (Gemini, Qwen3-VL/3.5, GLM-V, Seed/UI-TARS) write
    /// tap points this way whatever the prompt says, so they are shown positions this way too.
    case normalized1000

    /// The coordinate space natively used by `modelID` (an OpenRouter or provider model id).
    public static func preferred(forModelID modelID: String) -> ModelCoordinates {
        let lower = modelID.lowercased()
        let normalizedPrefixes = [
            "google/gemini-",
            "gemini-",
            "qwen/qwen3",
            "qwen3-",
            "qwen3.",
            "qwen/qwen4",
            "qwen4-",
            "qwen4.",
            "qwen/qvq",
            "qvq-",
            "z-ai/glm-",
            "thudm/glm-",
            "glm-4v",
            "glm-4.5v",
            "glm-4.6v",
            "glm-5",
            "bytedance-seed/",
            "bytedance/seed-",
            "bytedance/ui-tars",
            "seed-",
            "ui-tars",
            "opengvlab/internvl",
            "internvl",
            "moonshotai/kimi-vl",
            "moonshotai/kimi-k2.5",
            "moonshotai/kimi-k3",
            "kimi-vl",
            "kimi-k2.5",
            "kimi-k3",
            "stepfun-ai/",
        ]
        if normalizedPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return .normalized1000
        }
        return .points
    }

    /// A point in screen points, expressed in this space for a screen of `width` by `height`.
    func fromScreen(x: Double, y: Double, width: Double, height: Double) -> (x: Double, y: Double) {
        switch self {
        case .points: (x, y)
        case .normalized1000: (width > 0 ? x * 1000 / width : 0, height > 0 ? y * 1000 / height : 0)
        }
    }

    /// `action` with a point tap written in this space converted to screen points.
    func toScreen(_ action: Action, width: Double, height: Double) -> Action {
        guard case .tapPoint(let x, let y) = action else { return action }
        // Some vision models emit 0.0-1.0 fractional ratios (e.g. `tap_xy 0.52 0.84`) even when
        // prompted for points or 0-1000. Convert strict fractional pairs cleanly to screen points
        // while leaving integer `(0, 0)` / `(1, 1)` untouched.
        if width > 1, height > 1,
           (0...1).contains(x), (0...1).contains(y),
           (x != x.rounded() || y != y.rounded()) {
            return .tapPoint(x: (x * width).rounded(), y: (y * height).rounded())
        }
        guard self == .normalized1000 else { return action }
        // Keep out-of-range coordinates off screen so the loop rejects them instead of tapping an edge.
        func points(_ value: Double, extent: Double) -> Double {
            let scaled = value * extent / 1000
            return (0...1000).contains(value) ? scaled.rounded() : scaled
        }
        return .tapPoint(x: points(x, extent: width), y: points(y, extent: height))
    }

    /// `action` with a point tap in screen points converted to this space.
    func fromScreen(_ action: Action, width: Double, height: Double) -> Action {
        guard case .tapPoint(let x, let y) = action, self == .normalized1000 else { return action }
        let point = fromScreen(x: x, y: y, width: width, height: height)
        return .tapPoint(x: point.x.rounded(), y: point.y.rounded())
    }
}
