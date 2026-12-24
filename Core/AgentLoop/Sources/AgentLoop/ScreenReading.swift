import StardiveProtocol

extension ScreenElement {
    /// A keyboard or keypad key. Tapping one enters a character and leaves the layout alone.
    var isKey: Bool { kind == "Key" }

    /// A field that takes the keyboard when tapped.
    var isTextInput: Bool { ["TextField", "SecureTextField", "SearchField", "TextView"].contains(kind) }

    /// An on/off control. Tapping one changes a setting; it never sends or deletes.
    var isToggle: Bool { kind == "Switch" || kind == "Toggle" }

    func contains(x pointX: Double, y pointY: Double) -> Bool {
        pointX >= x && pointX <= x + width && pointY >= y && pointY <= y + height
    }
}

extension Observation {
    /// Every listed element whose frame contains the point, smallest first.
    func elements(atX x: Double, y: Double) -> [ScreenElement] {
        elements
            .filter { $0.contains(x: x, y: y) }
            .sorted { $0.width * $0.height < $1.width * $1.height }
    }

    /// The smallest listed element whose frame contains the point: the control a tap there
    /// most plausibly lands on. Nil when no listed element covers the point.
    func element(atX x: Double, y: Double) -> ScreenElement? {
        elements(atX: x, y: y).first
    }

    /// The element a tap acts on; nil for other actions and for taps that hit nothing listed.
    func target(of action: Action) -> ScreenElement? {
        switch action {
        case .tap(let index), .doubleTap(let index), .longPress(let index): element(index)
        case .tapPoint(let x, let y): element(atX: x, y: y)
        default: nil
        }
    }

    /// Where a tap touches the screen: the centre of a listed element, or the point given. Nil
    /// for other actions and for an element number that is not listed.
    func point(of action: Action) -> (x: Double, y: Double)? {
        switch action {
        case .tap(let index), .doubleTap(let index), .longPress(let index): element(index).map { ($0.centerX, $0.centerY) }
        case .tapPoint(let x, let y): (x, y)
        default: nil
        }
    }

    /// Whether a point is a key of the keypad or keyboard on screen, including a key the
    /// element list left out (Calculator's "=" is one).
    ///
    /// The keypad is the box around every listed key. A point inside it is a key unless it
    /// lands on a listed control that sits inside the keypad and is not a key, such as the
    /// keyboard's Return button. A larger element that merely contains the keypad is a backdrop
    /// and does not count.
    func isOnKeypad(x: Double, y: Double) -> Bool {
        let keys = elements.filter(\.isKey)
        guard let first = keys.first else { return false }
        var left = first.x, top = first.y, right = first.x + first.width, bottom = first.y + first.height
        for key in keys.dropFirst() {
            left = min(left, key.x)
            top = min(top, key.y)
            right = max(right, key.x + key.width)
            bottom = max(bottom, key.y + key.height)
        }
        guard x >= left, x <= right, y >= top, y <= bottom else { return false }
        guard let hit = element(atX: x, y: y), !hit.isKey else { return true }
        let hitIsInsideKeypad = hit.x >= left && hit.y >= top && hit.x + hit.width <= right && hit.y + hit.height <= bottom
        return !hitIsInsideKeypad
    }

    /// Why `action` cannot be performed on this screen, or nil when it can be attempted.
    func problem(with action: Action) -> String? {
        switch action {
        case .tap(let index) where element(index) == nil,
             .doubleTap(let index) where element(index) == nil,
             .longPress(let index) where element(index) == nil:
            "there is no element \(index) on the screen"
        case .tapPoint(let x, let y) where x < 0 || y < 0 || x > width || y > height:
            "the point is off the screen"
        case .tapText(let label) where label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            "tap_text requires a non-empty label"
        case .scrollToText(let label) where label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            "scroll_to_text requires a non-empty label"
        case .openURL(let url) where url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            "open_url requires a non-empty url"
        default:
            nil
        }
    }

    private static let interactiveControlKinds: Set<String> = [
        "Button", "TextField", "SecureTextField", "SearchField", "TextView",
        "Switch", "Toggle", "Link", "Tab", "Key", "MenuItem", "Cell",
    ]

    private static let webViewHostBundles: Set<String> = [
        "com.apple.mobilesafari",
        "com.google.chrome.ios",
        "com.microsoft.msedge",
        "org.mozilla.ios.Firefox",
        "com.apple.SafariViewService",
    ]

    private static let searchHints: Set<String> = ["搜索", "搜索框", "search", "search bar", "search field"]

    /// Finds the best matching visible control for a semantic `tap_text "<query>"` step.
    /// Prefers exact interactive matches, then exact any, then shortest interactive substring
    /// match (with special awareness for search fields when querying "搜索"/"search").
    func bestMatch(forText query: String) -> ScreenElement? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        let wantsSearchField = Self.searchHints.contains(needle)

        func normalized(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        // 1. Exact interactive label or identifier match.
        if let hit = elements.first(where: { el in
            Self.interactiveControlKinds.contains(el.kind)
                && (normalized(el.label) == needle || normalized(el.identifier) == needle)
        }) {
            return hit
        }

        // 2. Exact match on any element kind.
        if let hit = elements.first(where: { el in
            normalized(el.label) == needle || normalized(el.identifier) == needle
        }) {
            return hit
        }

        // 3. If querying a generic search box ("搜索" / "search"), prefer a visible SearchField/TextField.
        if wantsSearchField,
           let field = elements.first(where: {
               $0.kind == "SearchField"
                   || ($0.isTextInput && (normalized($0.label).contains("搜索") || normalized($0.label).contains("search")))
           }) {
            return field
        }

        // 4. Interactive element whose label starts with or contains the query (shortest label wins).
        // Require at least 2 characters for fuzzy substring matching so single characters never mis-tap unrelated buttons.
        guard needle.count >= 2 else { return nil }
        let interactiveMatches = elements.filter { el in
            guard Self.interactiveControlKinds.contains(el.kind) else { return false }
            let label = normalized(el.label)
            guard !label.isEmpty, label.count <= 32 else { return false }
            return label.contains(needle)
        }
        if let best = interactiveMatches.min(by: { lhs, rhs in
            let lPrefix = normalized(lhs.label).hasPrefix(needle)
            let rPrefix = normalized(rhs.label).hasPrefix(needle)
            if lPrefix != rPrefix { return lPrefix }
            if lhs.label.count != rhs.label.count { return lhs.label.count < rhs.label.count }
            return lhs.index < rhs.index
        }) {
            return best
        }

        // 5. Fallback: short StaticText or other control containing the query.
        let anyMatches = elements.filter { el in
            let label = normalized(el.label)
            guard !label.isEmpty, label.count <= 24 else { return false }
            return label.contains(needle)
        }
        return anyMatches.min { lhs, rhs in
            if lhs.label.count != rhs.label.count { return lhs.label.count < rhs.label.count }
            return lhs.index < rhs.index
        }
    }

    /// Heuristic for `VisionPolicy.onDemand`: returns `true` when the screenshot should be sent
    /// alongside the element tree, and `false` when the element tree alone is rich and reliable.
    func needsScreenshot(instruction: String, forceScreenshot: Bool) -> Bool {
        if forceScreenshot { return true }
        if appBundleID.isEmpty || Self.webViewHostBundles.contains(appBundleID) { return true }
        if elements.count < 6 { return true }

        let labelledInteractive = elements.filter { el in
            Self.interactiveControlKinds.contains(el.kind)
                && !el.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && el.label != "unlabelled key"
        }
        if labelledInteractive.count < 3 { return true }
        if elements.contains(where: { $0.label == "unlabelled key" }) { return true }

        let bareImages = elements.filter { $0.kind == "Image" && $0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if bareImages.count * 5 >= elements.count * 2 { return true }

        let lowered = instruction.lowercased()
        let visualKeywords = [
            "图片", "照片", "长什么样", "颜色", "什么色", "验证码", "二维码", "看图", "截屏", "界面",
            "头像", "图标", "海报", "地图", "看看屏幕", "屏幕上", "图里",
            "photo", "picture", "image", "color", "colour", "screenshot", "describe", "look like", "qr",
        ]
        if visualKeywords.contains(where: { lowered.contains($0) }) { return true }

        return false
    }
}

extension Action {
    var isTextEntry: Bool {
        switch self {
        case .type, .clearText: true
        default: false
        }
    }
}
