import StardiveProtocol

/// A model may jitter by a few points while aiming at the same unlisted icon.
struct MissedPoint {
    let x: Double
    let y: Double
    private let repeated: Bool
    var warned = false

    init(x: Double, y: Double, previous: MissedPoint?) {
        self.x = x
        self.y = y
        repeated = previous?.near(x, y) == true
    }

    private func near(_ px: Double, _ py: Double) -> Bool {
        abs(px - x) <= 22 && abs(py - y) <= 22
    }

    func repeats(_ action: Action) -> Bool {
        guard repeated, case .tapPoint(let px, let py) = action else { return false }
        return near(px, py)
    }
}

/// Tracks repeated same-direction swipes that produced no new scrollable content.
struct DeadSwipe: Sendable {
    let direction: SwipeDirection
    var unchangedCount: Int = 1

    /// Blocks a 3rd+ redundant swipe in the same dead direction after 2 unchanged swipes.
    var shouldBlock: Bool { unchangedCount >= 2 }
}

extension ScreenElement {
    func sameControl(as other: ScreenElement) -> Bool {
        kind == other.kind && label == other.label && identifier == other.identifier &&
            x == other.x && y == other.y && width == other.width && height == other.height
    }

    var editorKind: String? {
        guard kind == "Button" else { return nil }
        let words = RiskGate.words(in: label.isEmpty ? identifier : label)
        guard words.count == 2, ["compose", "create", "new"].contains(words[0]),
              ["post", "message", "email", "note", "draft"].contains(words[1]) else { return nil }
        return words[1]
    }
}

extension Observation {
    private static let bottomScrollMarkers: [String] = [
        "没有更多", "已经到底", "到底了", "底线", "已显示全部", "全部加载", "仅展示",
        "no more", "end of list", "all caught up",
    ]

    func sameControls(as other: Observation) -> Bool {
        appBundleID == other.appBundleID && width == other.width && height == other.height &&
            keyboardVisible == other.keyboardVisible && elements == other.elements
    }

    /// True when the lower half of the screen displays an explicit end-of-list indicator.
    var hasBottomScrollIndicator: Bool {
        let thresholdY = height > 0 ? height * 0.50 : 0
        return elements.contains { element in
            guard element.centerY >= thresholdY else { return false }
            let lower = element.label.lowercased()
            guard !lower.isEmpty else { return false }
            return Self.bottomScrollMarkers.contains(where: { lower.contains($0) })
        }
    }

    /// True when two screens contain the exact same set of non-empty visible labels and every
    /// matching label moved by at most `maxShift` points (e.g. an iOS rubber-band bounce at a
    /// list boundary where elements jitter by a few points without real scrolling).
    func sameLabelsWithinBounce(as other: Observation, maxShift: Double = 24) -> Bool {
        if sameControls(as: other) { return true }
        guard appBundleID == other.appBundleID, keyboardVisible == other.keyboardVisible else { return false }
        let a = labelPositions(topRatio: 0.0, bottomRatio: 1.0)
        let b = labelPositions(other, topRatio: 0.0, bottomRatio: 1.0)
        guard !a.isEmpty, a.keys == b.keys else { return false }
        for (label, yA) in a {
            guard let yB = b[label], abs(yA - yB) <= maxShift else { return false }
        }
        return true
    }

    /// Bounce-tolerant scroll comparison: returns `true` when a swipe produced no meaningful new
    /// list content, ignoring small iOS spring bounce offsets (`<= 40pt`) and fixed top/bottom chrome.
    func sameScrollContent(as other: Observation) -> Bool {
        if sameControls(as: other) { return true }
        guard appBundleID == other.appBundleID, keyboardVisible == other.keyboardVisible else { return false }
        let beforeMap = labelPositions(topRatio: 0.12, bottomRatio: 0.90)
        let afterMap = labelPositions(other, topRatio: 0.12, bottomRatio: 0.90)
        guard !beforeMap.isEmpty, !afterMap.isEmpty else { return false }
        let beforeSet = Set(beforeMap.keys)
        let afterSet = Set(afterMap.keys)
        let shared = beforeSet.intersection(afterSet)
        guard !shared.isEmpty else { return false }

        // Ensure shared items did not scroll significantly (a real scroll shifts items by ~200–500pt,
        // while a rubber-band bounce at the bottom jitters by only a few points).
        let shifts = shared.compactMap { label -> Double? in
            guard let y1 = beforeMap[label], let y2 = afterMap[label] else { return nil }
            return abs(y1 - y2)
        }.sorted()
        let medianShift = shifts[shifts.count / 2]
        guard medianShift <= 40 else { return false }

        let newLabels = afterSet.subtracting(beforeSet)
        if newLabels.isEmpty { return true }
        let denom = max(beforeSet.count, afterSet.count)
        return denom >= 4 && newLabels.count <= 1 && shared.count * 100 >= denom * 90
    }

    private func labelPositions(topRatio: Double, bottomRatio: Double) -> [String: Double] {
        labelPositions(self, topRatio: topRatio, bottomRatio: bottomRatio)
    }

    private func labelPositions(_ obs: Observation, topRatio: Double, bottomRatio: Double) -> [String: Double] {
        let topBand = obs.height > 0 ? obs.height * topRatio : 0
        let bottomBand = obs.height > 0 ? obs.height * bottomRatio : .greatestFiniteMagnitude
        var map: [String: Double] = [:]
        for element in obs.elements {
            guard element.centerY >= topBand && element.centerY <= bottomBand else { continue }
            let cleaned = element.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !cleaned.isEmpty, cleaned != "unlabelled key" else { continue }
            if map[cleaned] == nil {
                map[cleaned] = element.centerY
            }
        }
        if map.isEmpty, topRatio > 0 || bottomRatio < 1 {
            for element in obs.elements {
                let cleaned = element.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !cleaned.isEmpty, cleaned != "unlabelled key" else { continue }
                if map[cleaned] == nil {
                    map[cleaned] = element.centerY
                }
            }
        }
        return map
    }

    /// Do not redirect a tap silently. The model must choose the editor itself, through
    /// the same speech and confirmation checks as any other action.
    func conflictingTap(_ action: Action, instruction: String) -> String? {
        guard let button = target(of: action), button.kind == "Button",
              ["add", "+", "plus", "post", "send"].contains(button.label.lowercased()) else { return nil }
        var words = RiskGate.words(in: instruction).filter { !["a", "an", "the"].contains($0) }
        if words.count >= 4, ["on", "in"].contains(words[words.count - 2]) { words.removeLast(2) }
        guard let noun = words.popLast(), let verb = words.last, ["new", "compose", "create"].contains(verb) else { return nil }
        let matches = elements.filter { $0.editorKind == noun }
        guard matches.count == 1, let match = matches.first else { return nil }
        let name = match.label.isEmpty ? match.identifier : match.label
        return "not tapped: for a new \(noun) choose the specific \(name) button, not \(button.label)"
    }

    func repeatsEditorTap(_ action: Action, missed: ScreenElement?) -> Bool {
        guard let missed, let point = point(of: action) else { return false }
        return missed.contains(x: point.x, y: point.y) && elements.contains { $0.sameControl(as: missed) }
    }

    /// Compare everything under the old point, not just the element number. A sheet can
    /// cover the original button without removing it from the accessibility tree.
    func stillShows(_ action: Action, from old: Observation) -> Bool {
        guard width == old.width, height == old.height, appBundleID == old.appBundleID,
              keyboardVisible == old.keyboardVisible, let point = old.point(of: action) else { return false }
        let previous = old.elements(atX: point.x, y: point.y)
        let current = elements(atX: point.x, y: point.y)
        guard !previous.isEmpty else { return !elements.isEmpty && old.elements == elements }
        return previous.elementsEqual(current) { $0.sameControl(as: $1) }
    }

    func openedEditor(since old: Observation) -> Bool {
        guard appBundleID == old.appBundleID else { return false }
        return elements.contains { field in
            guard field.kind == "TextView" || field.kind == "TextField" else { return false }
            return (keyboardVisible && !old.keyboardVisible) || !old.elements.contains {
                $0.kind == field.kind && $0.identifier == field.identifier && $0.label == field.label
            }
        }
    }
}
