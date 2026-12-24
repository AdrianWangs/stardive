import Foundation
import StardiveProtocol

/// Chooses which elements of the runner's tree a model is shown, and numbers them from 1 in
/// tree order.
///
/// An element is listed when all of these hold:
/// - Its kind is one a user acts on or reads (`listedKinds`). Containers such as Other, Window,
///   Application, Table, NavigationBar and TabBar are not listed; their contents are.
/// - It is not part of the on-screen keyboard. The model types with `type` and submits with
///   `enter`; `Observation.keyboardVisible` says the keyboard is up.
/// - At least 4 points of it are on screen in each direction. The listed frame is clipped to the
///   screen, so the centre a tap aims at is on screen.
/// - It has a label or an identifier (a text input's value counts as its label).
/// - It adds something to the list. An Image inside a listed element is part of that control. A
///   StaticText inside a listed element is dropped when that element's label already says it, in
///   full or as some of its comma-separated parts ("Wi-Fi" inside "Wi-Fi, HomeWiFi"). An element
///   with the same label and visible frame as one already listed is a duplicate.
///
/// Labels carry the state a model needs: a switch reads "Airplane Mode (off)", a text or text
/// field with a value "Edit field (0)". Line breaks in labels become spaces.
enum ElementList {
    static func elements(from nodes: [PageNode], screen: Frame, keyboardTop: Double? = nil) -> [ScreenElement] {
        let detectedKeyboardTop = self.keyboardTop(in: nodes, screen: screen)
        let effectiveKeyboardTop = Self.effectiveKeyboardTop(reported: keyboardTop, detected: detectedKeyboardTop, screen: screen)
        var listed: [ScreenElement] = []
        var ancestors: [Ancestor] = []
        for (index, input) in nodes.enumerated() {
            var node = input
            while let last = ancestors.last, last.depth >= node.depth { ancestors.removeLast() }
            let sheet = ancestors.last?.sheet ?? localContainer(in: nodes, at: index, ancestors: ancestors, screen: screen)
            if let sheet {
                node.frame.x += sheet.x
                node.frame.y += sheet.y
            }
            let inKeyboard = ancestors.last?.inKeyboard == true
                || isKeyboardContainer(in: nodes, at: index, frame: node.frame, ancestors: ancestors, screen: screen)
            var entry = Ancestor(depth: node.depth, kind: node.kind, frame: node.frame, sheet: sheet,
                                 inKeyboard: inKeyboard, listedLabel: nil)
            defer { ancestors.append(entry) }

            guard !inKeyboard, listedKinds.contains(node.kind),
                  var visible = node.frame.intersection(sheet ?? screen),
                  visible.width >= minimumVisibleSide, visible.height >= minimumVisibleSide else { continue }
            // Skip underlying app controls buried behind a visible keyboard so taps never land on
            // keyboard keys instead of the occluded control. Tall controls (like a note TextView)
            // that start well above the keyboard and extend underneath it are clipped to their
            // visible portion above the keyboard so tapping their center stays above the keys.
            if let kbTop = effectiveKeyboardTop {
                if visible.y + 20 <= kbTop && visible.maxY > kbTop {
                    visible = Frame(x: visible.x, y: visible.y, width: visible.width, height: kbTop - visible.y)
                } else if visible.y + visible.height / 2 >= kbTop + 2 {
                    continue
                }
            }
            let label = displayLabel(node)
            guard !label.isEmpty || !node.identifier.isEmpty else { continue }

            let rawLabel = oneLine(node.label)
            let enclosing = ancestors.filter { $0.listedLabel != nil && $0.frame.contains(node.frame) }
            if node.kind == "Image", !enclosing.isEmpty { continue }
            if node.kind == "StaticText", !rawLabel.isEmpty,
               enclosing.contains(where: { says(rawLabel, within: $0.listedLabel ?? "") }) { continue }
            if listed.contains(where: { $0.label == label && Frame(of: $0) == visible }) { continue }

            listed.append(ScreenElement(index: listed.count + 1, kind: node.kind, label: label,
                                        identifier: node.identifier, x: visible.x, y: visible.y,
                                        width: visible.width, height: visible.height))
            entry.listedLabel = rawLabel
        }
        return addingUnlistedKeys(to: listed)
    }

    /// Whether the tree contains a system keyboard or a third-party keyboard extension host.
    static func hasKeyboard(in nodes: [PageNode], screen: Frame) -> Bool {
        keyboardTop(in: nodes, screen: screen) != nil
    }

    /// Top edge (in screen points) of a visible system or third-party keyboard found in `nodes`,
    /// or nil when none is present.
    static func keyboardTop(in nodes: [PageNode], screen: Frame) -> Double? {
        var ancestors: [Ancestor] = []
        var top: Double?
        for (index, input) in nodes.enumerated() {
            var node = input
            while let last = ancestors.last, last.depth >= node.depth { ancestors.removeLast() }
            let sheet = ancestors.last?.sheet ?? localContainer(in: nodes, at: index, ancestors: ancestors, screen: screen)
            if let sheet {
                node.frame.x += sheet.x
                node.frame.y += sheet.y
            }
            let isKb = isKeyboardContainer(in: nodes, at: index, frame: node.frame, ancestors: ancestors, screen: screen)
            let inKeyboard = ancestors.last?.inKeyboard == true || isKb
            ancestors.append(Ancestor(depth: node.depth, kind: node.kind, frame: node.frame, sheet: sheet,
                                      inKeyboard: inKeyboard, listedLabel: nil))
            if isKb, node.frame.height > 0, node.frame.y >= 0, node.frame.y < screen.height {
                top = min(top ?? node.frame.y, node.frame.y)
            }
        }
        return top
    }

    private static func effectiveKeyboardTop(reported: Double?, detected: Double?, screen: Frame) -> Double? {
        let minTop = screen.height * 0.35
        let validReported = reported.flatMap { $0 >= minTop && $0 < screen.height ? $0 : nil }
        let validDetected = detected.flatMap { $0 >= minTop && $0 < screen.height ? $0 : nil }
        switch (validReported, validDetected) {
        case let (a?, b?): return min(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    /// Identifies both Apple's `Keyboard` node and third-party / remote keyboard extension hosts
    /// (e.g. WeType, Sogou, Baidu, Gboard) which expose `Other` with `id: 'inputView'` or a
    /// bottom-anchored container full of letter keys rather than a `Keyboard` node.
    private static func isKeyboardContainer(
        in nodes: [PageNode], at index: Int, frame: Frame, ancestors: [Ancestor], screen: Frame
    ) -> Bool {
        let node = nodes[index]
        if node.kind == "Keyboard" { return true }
        guard node.kind == "Other" || node.kind == "Window" else { return false }
        let bottomAnchored = screen.height > 0 && screen.width > 0
            && frame.width >= screen.width * 0.85
            && frame.height >= 120
            && frame.y >= screen.height * 0.25
            && frame.maxY >= screen.height - 4
        guard bottomAnchored else { return false }

        let id = node.identifier.lowercased()
        if id == "inputview" || id.contains("inputview") || id.contains("uiremotekeyboard")
            || id.contains("uiinputsethost") || id.contains("tuisysteminputassistant")
            || id.contains("tuipredictionview") || id.contains("candidateview") {
            return true
        }
        // Only inspect leaf-most bottom containers (not full-screen wrappers) to avoid scanning
        // huge app trees repeatedly, and skip anything inside a scrolling view.
        guard !ancestors.contains(where: { isScrollingContainer($0.kind) }) else { return false }
        var letterKeys = 0
        var positionedKeys = 0
        for child in nodes[(index + 1)...] {
            if child.depth <= node.depth { break }
            if child.kind == "Keyboard" { return false }
            guard child.kind == "Key" else { continue }
            if child.identifier.hasPrefix("key_pos_") { positionedKeys += 1 }
            if child.label.count == 1, child.label.first?.isLetter == true { letterKeys += 1 }
            if letterKeys >= 10 || positionedKeys >= 10 { return true }
        }
        return false
    }

    /// Embedded pickers, remote sheets, and third-party keyboard extensions can restart their
    /// coordinate system at (0, 0). Require a host-sized (or host-bounded) local root inside an
    /// offset host AND unambiguous evidence that its non-scrolling descendants lie in local
    /// coordinates rather than screen coordinates. A sheet alone isn't evidence: most descendants
    /// already use screen points.
    private static func localContainer(in nodes: [PageNode], at index: Int, ancestors: [Ancestor], screen: Frame) -> Frame? {
        let root = nodes[index]
        guard root.kind == "Other", root.frame.x == 0, root.frame.y == 0,
              root.frame.width > 0, root.frame.height > 0,
              let parent = ancestors.last else { return nil }
        let host = parent.frame
        guard parent.depth + 1 == root.depth,
              parent.kind == "Other" || parent.kind == "Sheet" || parent.kind == "Window",
              host.x > 0 || host.y > 0, host.intersection(screen) == host,
              root.frame.width <= host.width + 2, root.frame.height <= host.height + 2,
              root.frame.width >= host.width * 0.5, root.frame.height >= host.height * 0.5,
              !ancestors.contains(where: { isScrollingContainer($0.kind) }) else { return nil }

        let sameSize = abs(root.frame.width - host.width) <= 2 && abs(root.frame.height - host.height) <= 2
        var scrollingDepth: Int?
        var localEvidence = 0
        var screenOnlyEvidence = 0
        for child in nodes[(index + 1)...] {
            if child.depth <= root.depth { break }
            if let scrollingDepth, child.depth > scrollingDepth { continue }
            scrollingDepth = isScrollingContainer(child.kind) ? child.depth : nil
            let f = child.frame
            guard f.width > 0, f.height > 0 else { continue }
            if child.kind == "NavigationBar" {
                guard sameSize, f.x == 0, abs(f.width - host.width) <= 2,
                      root.frame.contains(f), !host.contains(f) else { return nil }
                return host
            }
            // A non-scrolling control that lies cleanly inside `root` (local space) and outside
            // `host` (e.g. y < host.y or x < host.x) is direct evidence of local coordinates.
            if child.kind == "Key" || child.kind == "Button" || child.kind == "Toolbar"
                || child.kind == "StaticText" || child.kind == "TextField" || child.kind == "SearchField"
                || child.kind == "TextView" || child.kind == "Cell" {
                if root.frame.contains(f) && !host.contains(f) {
                    localEvidence += 1
                } else if host.contains(f) && !root.frame.contains(f) {
                    screenOnlyEvidence += 1
                }
            }
        }
        return localEvidence > 0 && screenOnlyEvidence == 0 ? host : nil
    }

    private static func isScrollingContainer(_ kind: String) -> Bool {
        kind == "ScrollView" || kind == "Table" || kind == "CollectionView"
    }

    /// The label of a key the tree left out; see `addingUnlistedKeys(to:)`.
    public static let unlistedKeyLabel = "unlabelled key"

    /// Adds, at the end of the list, the keys of a keypad that the phone's tree left out.
    ///
    /// Some keypads are missing a key in the tree although it is on screen: Calculator's "=" is
    /// one. A model asked to press it then picks a listed neighbour or guesses a point. Keys of
    /// one size sit on a grid, so an empty cell of that grid which no other listed element covers
    /// is almost certainly such a key. It is listed as a Key labelled `unlistedKeyLabel`, for the
    /// model to identify in the screenshot.
    ///
    /// Each key size is its own grid (Calculator has a block of small scientific keys above the
    /// large ones). Sizes and column/row positions are clustered within 2 points so fractional
    /// layouts on narrower screens (such as 402pt iPhone Pro models, where 4-column keys alternate
    /// between 86pt and 87pt after rounding) stay in one grid. A grid needs at least five keys in
    /// two or more rows and columns, and nothing is added to one with more than two empty cells: a
    /// keypad with that many holes is laid out that way on purpose.
    static func addingUnlistedKeys(to listed: [ScreenElement]) -> [ScreenElement] {
        let keys = listed.filter { $0.kind == "Key" }
        var sizeClusters: [[ScreenElement]] = []
        for key in keys {
            if let match = sizeClusters.firstIndex(where: { cluster in
                let ref = cluster[0]
                return abs(ref.width - key.width) <= 2 && abs(ref.height - key.height) <= 2
            }) {
                sizeClusters[match].append(key)
            } else {
                sizeClusters.append([key])
            }
        }
        var result = listed
        let orderedClusters = sizeClusters
            .filter { $0.count >= 5 }
            .map { cluster -> (width: Double, height: Double, keys: [ScreenElement]) in
                (median(cluster.map(\.width)).rounded(), median(cluster.map(\.height)).rounded(), cluster)
            }
            .sorted { ($0.width, $0.height) < ($1.width, $1.height) }

        for group in orderedClusters {
            let columns = clusterValues(group.keys.map(\.x), tolerance: 2)
            let rows = clusterValues(group.keys.map(\.y), tolerance: 2)
            guard columns.count >= 2, rows.count >= 2 else { continue }

            var empty: [Frame] = []
            for y in rows {
                for x in columns {
                    let centreX = x + group.width / 2, centreY = y + group.height / 2
                    let covered = result.contains { element in
                        centreX >= element.x && centreX <= element.x + element.width
                            && centreY >= element.y && centreY <= element.y + element.height
                    }
                    if !covered { empty.append(Frame(x: x, y: y, width: group.width, height: group.height)) }
                }
            }
            guard empty.count <= 2 else { continue }
            for cell in empty {
                result.append(ScreenElement(index: result.count + 1, kind: "Key", label: unlistedKeyLabel,
                                            x: cell.x, y: cell.y, width: cell.width, height: cell.height))
            }
        }
        return result
    }

    private static func clusterValues(_ values: [Double], tolerance: Double) -> [Double] {
        let sorted = values.sorted()
        var clusters: [[Double]] = []
        for value in sorted {
            if let last = clusters.last?.last, abs(value - last) <= tolerance {
                clusters[clusters.count - 1].append(value)
            } else {
                clusters.append([value])
            }
        }
        return clusters.map { median($0).rounded() }
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    /// Element kinds a user can act on or read.
    static let listedKinds: Set<String> = [
        "Button", "Key", "Cell", "Link", "Switch", "Toggle", "CheckBox", "RadioButton",
        "TextField", "SecureTextField", "SearchField", "TextView", "Slider", "Stepper", "PickerWheel",
        "Icon", "MenuItem", "MenuButton", "PopUpButton", "ToolbarButton", "ComboBox", "Tab",
        "DisclosureTriangle", "IncrementArrow", "DecrementArrow", "PageIndicator",
        "StaticText", "Image", "ProgressIndicator", "ActivityIndicator",
        "RatingIndicator", "ValueIndicator", "LevelIndicator",
    ]

    /// Kinds whose value is a state read as on or off: "1" is on, "0" is off.
    private static let onOffKinds: Set<String> = ["Switch", "Toggle", "CheckBox", "RadioButton"]

    /// Kinds whose value is content the model should read: text, a field's contents, a position.
    private static let valueKinds: Set<String> = [
        "StaticText", "TextField", "SecureTextField", "SearchField", "TextView", "Slider", "Stepper",
        "PickerWheel", "PageIndicator", "ProgressIndicator", "RatingIndicator", "ValueIndicator",
        "LevelIndicator",
    ]

    private static let minimumVisibleSide = 4.0

    private struct Ancestor {
        var depth: Int
        var kind: String
        var frame: Frame
        var sheet: Frame?
        var inKeyboard: Bool
        /// The element's label on one line when it was listed; nil when it was not.
        var listedLabel: String?
    }

    /// The label shown to the model, with the value folded in where it carries state or content.
    static func displayLabel(_ node: PageNode) -> String {
        let label = oneLine(node.label)
        let value = oneLine(node.value)
        if onOffKinds.contains(node.kind) {
            guard !label.isEmpty, !value.isEmpty else { return label }
            return "\(label) (\(value == "1" ? "on" : value == "0" ? "off" : value))"
        }
        guard valueKinds.contains(node.kind), !value.isEmpty, value != label else { return label }
        return label.isEmpty ? value : "\(label) (\(value))"
    }

    /// Whether `text` is all of `label` or a run of its comma-separated parts.
    private static func says(_ text: String, within label: String) -> Bool {
        text == label || label.hasPrefix(text + ", ") || label.hasSuffix(", " + text)
            || label.contains(", " + text + ", ")
    }

    private static func oneLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

private extension Frame {
    init(of element: ScreenElement) {
        self.init(x: element.x, y: element.y, width: element.width, height: element.height)
    }
}
