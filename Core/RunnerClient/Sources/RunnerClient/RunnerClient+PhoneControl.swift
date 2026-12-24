import Foundation
import StardiveProtocol

extension RunnerClient: PhoneControl {
    /// Reads the screen: when the runner advertises `fast_observe`, fetches the visible element
    /// tree and optional 1x JPEG screenshot in one atomic RPC (skipping unused runner diagnostics
    /// like `scroll_position` and on-device OCR). Older runners fall back to `page_source` +
    /// `screenshot`. Elements are chosen, labelled and numbered as `ElementList` describes.
    /// `capturedAt` is when the requests were sent.
    public func observe(includeImage: Bool) async throws -> Observation {
        let sentAt = Date()
        if supportsFastObserve {
            do {
                return try await fastObserve(includeImage: includeImage, sentAt: sentAt)
            } catch RunnerError.rpc(code: Self.methodNotFound, message: _) {
                supportsFastObserve = false
            }
        }
        return try await legacyObserve(includeImage: includeImage, sentAt: sentAt)
    }

    private func fastObserve(includeImage: Bool, sentAt: Date) async throws -> Observation {
        var params: [String: JSONValue] = ["include_image": .bool(includeImage)]
        if includeImage {
            params["scale"] = 1
            params["quality"] = 0.34
        }
        let reply = try await call("observe", params)
        guard let source = reply["source"]?.stringValue else {
            throw RunnerError.invalidResponse("observe returned no tree text")
        }
        let image: (jpeg: Data, width: Double?, height: Double?)?
        if includeImage {
            guard let encoded = reply["data"]?.stringValue, let jpeg = Data(base64Encoded: encoded) else {
                throw RunnerError.invalidResponse("observe returned no base64 image data")
            }
            image = (jpeg, reply["point_width"]?.doubleValue, reply["point_height"]?.doubleValue)
        } else {
            image = nil
        }
        return try await buildObservation(source: source, meta: reply, image: image, sentAt: sentAt)
    }

    private func legacyObserve(includeImage: Bool, sentAt: Date) async throws -> Observation {
        async let page = call("page_source", ["visible_only": true])
        let image = includeImage ? try await screenshot() : nil
        var tree = try await page
        // After a long feed, iCTRL can suppress the whole tree for a minute, even
        // after navigating away. A cap above 200 opts out; bound depth instead.
        if tree["tree_growth"]?.boolValue == true, tree["source"]?.stringValue == "",
           let app = tree["bundle_id"]?.stringValue, !app.isEmpty {
            try Task.checkCancellation()
            let controls = try await call("page_source", ["visible_only": true, "max_children": 201, "max_depth": 18])
            guard controls["bundle_id"]?.stringValue == app else {
                throw RunnerError.invalidResponse("The app changed while reading controls.")
            }
            tree = controls
        }
        guard let source = tree["source"]?.stringValue else {
            throw RunnerError.invalidResponse("page_source returned no tree text")
        }
        return try await buildObservation(source: source, meta: tree, image: image, sentAt: sentAt)
    }

    private func buildObservation(
        source: String,
        meta: [String: JSONValue],
        image: (jpeg: Data, width: Double?, height: Double?)?,
        sentAt: Date
    ) async throws -> Observation {
        let nodes = PageSource.parse(source)
        let reportedFrame: Frame? = {
            if let w = image?.width ?? meta["point_width"]?.doubleValue,
               let h = image?.height ?? meta["point_height"]?.doubleValue,
               w > 0, h > 0 {
                return Frame(x: 0, y: 0, width: w, height: h)
            }
            return nil
        }()
        let rootNode = nodes.first { $0.kind == "Application" }
        let screen: Frame
        if let rootNode, rootNode.frame.width > 0, rootNode.frame.height > 0 {
            screen = try await self.screen(root: rootNode)
        } else if let reportedFrame {
            screen = reportedFrame
        } else {
            screen = try await self.screen(root: nil)
        }
        // iCTRL uses the same cached dimensions to resize screenshots and validate taps.
        // After rotation those can disagree with the live accessibility tree. Allow 1pt of
        // rounding slack for devices whose logical bounds are non-integral.
        if let width = image?.width, let height = image?.height,
           abs(width - screen.width) > 1 || abs(height - screen.height) > 1 {
            throw RunnerError.invalidResponse("Screen and runner dimensions disagree. Return to the previous orientation or restart iCTRL.")
        }
        let reportedKeyboardVisible = meta["keyboard"]?["visible"]?.boolValue ?? false
        let reportedKeyboardTop = reportedKeyboardVisible ? meta["keyboard"]?["covers_from_y"]?.doubleValue : nil
        let detectedKeyboardTop = ElementList.keyboardTop(in: nodes, screen: screen)
        let keyboardVisible = reportedKeyboardVisible || detectedKeyboardTop != nil
        let keyboardTop: Double? = {
            guard keyboardVisible else { return nil }
            switch (reportedKeyboardTop, detectedKeyboardTop) {
            case let (a?, b?): return min(a, b)
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
        }()
        return Observation(
            jpeg: image?.jpeg, width: screen.width, height: screen.height,
            elements: ElementList.elements(from: nodes, screen: screen, keyboardTop: keyboardTop),
            appBundleID: meta["bundle_id"]?.stringValue ?? "",
            keyboardVisible: keyboardVisible,
            keyboardTop: keyboardTop,
            capturedAt: sentAt)
    }

    /// Sends one action and returns as soon as the runner has performed it. Every gesture passes
    /// `settle: false`: the agent loop decides when the screen has settled.
    ///
    /// - `tap(element:)` taps the centre of that element's listed (on-screen) frame in `observation`.
    /// - `enter` sends the focused field's Return, Search or Send key through `type`'s `submit`.
    /// - `swipe` up and down page through content, as the runner advises (`page`, a precise
    ///   screenful with no momentum); up means the finger moves up, so it reveals what is below.
    ///   Left and right swipe across the middle of the screen, over 60% of its width.
    /// - `open(app:)` resolves the name to a bundle id with `resolve_app`, preferring a result
    ///   whose name matches exactly, and launches it; when nothing resolves, the name itself is
    ///   launched as a bundle id. A locked phone opens no app: then this throws `phoneLocked`.
    /// - `wait` sleeps here without calling the runner, for at most a day; NaN or a negative number
    ///   of seconds returns at once.
    ///
    /// - Throws: `RunnerError.unknownElement` for a number `observation` does not list,
    ///   `RunnerError.phoneLocked` for `open` on a locked phone, and `RunnerError.notAPhoneAction`
    ///   for `confirm`, `say` and `done`.
    public func perform(_ action: Action, decidedFrom observation: Observation) async throws {
        switch action {
        case .tap, .tapPoint:
            try await tap([try point(of: action, in: observation)])
        case .tapText:
            throw RunnerError.notAPhoneAction("tap_text")
        case .scrollToText:
            throw RunnerError.notAPhoneAction("scroll_to_text")
        case .doubleTap(let index):
            let p = try point(of: .tap(element: index), in: observation)
            _ = try await call("double_tap", ["x": .number(p.x), "y": .number(p.y), "settle": false])
        case .longPress(let index):
            let p = try point(of: .tap(element: index), in: observation)
            _ = try await call("long_press", ["x": .number(p.x), "y": .number(p.y), "duration": .number(1.0), "settle": false])
        case .clearText:
            _ = try await call("clear_text", ["settle": false])
        case .type(let text):
            // The optional append warning needs a full accessibility query that can hang the composer.
            _ = try await call("type", ["text": .string(text), "check_existing": false, "settle": false])
        case .enter:
            _ = try await call("type", ["text": "", "submit": true, "settle": false])
        case .swipe(let direction):
            try await swipe(direction, width: observation.width, height: observation.height)
        case .home:
            _ = try await call("home")
        case .open(let app):
            try await openApp(app)
        case .openURL(let url):
            _ = try await call("open_url", ["url": .string(url), "settle": false])
        case .wait(let seconds):
            try await Task.sleep(nanoseconds: Self.nanoseconds(waiting: seconds))
        case .plan:
            throw RunnerError.notAPhoneAction("plan")
        case .note:
            throw RunnerError.notAPhoneAction("note")
        case .needHelp:
            throw RunnerError.notAPhoneAction("need_help")
        case .loadScriptGuide:
            throw RunnerError.notAPhoneAction("load_script_guide")
        case .runScript:
            throw RunnerError.notAPhoneAction("script")
        case .saveSkill:
            throw RunnerError.notAPhoneAction("save_skill")
        case .confirm:
            throw RunnerError.notAPhoneAction("confirm")
        case .say:
            throw RunnerError.notAPhoneAction("say")
        case .done:
            throw RunnerError.notAPhoneAction("done")
        }
    }

    /// How long `wait` sleeps for `seconds` a model asked for: nothing for NaN or a negative number,
    /// and at most a day, so any value (`wait inf` included) converts to nanoseconds without trapping.
    static func nanoseconds(waiting seconds: Double) -> UInt64 {
        guard seconds > 0 else { return 0 }
        return UInt64(min(seconds, 86_400) * 1_000_000_000)
    }

    private func screenshot() async throws -> (jpeg: Data, width: Double?, height: Double?) {
        let shot = try await call("screenshot", ["format": "jpeg", "scale": 1, "quality": 0.38])
        guard let encoded = shot["data"]?.stringValue, let jpeg = Data(base64Encoded: encoded) else {
            throw RunnerError.invalidResponse("screenshot returned no base64 image data")
        }
        return (jpeg, shot["point_width"]?.doubleValue, shot["point_height"]?.doubleValue)
    }

    /// Sends all the taps in one `tap_points` call, in order.
    ///
    /// - Throws: `RunnerError.unknownElement` for a number `observation` does not list and
    ///   `RunnerError.notAPhoneAction` for anything that is not a tap, before any tap is sent.
    public func perform(taps: [Action], decidedFrom observation: Observation) async throws {
        try await tap(try taps.map { try point(of: $0, in: observation) })
    }

    /// Types `text` and presses Return/Search/Send in a single RPC round trip.
    public func perform(typeAndSubmit text: String, decidedFrom observation: Observation) async throws {
        _ = try await call("type", ["text": .string(text), "submit": true, "check_existing": false, "settle": false])
    }

    /// Where a tap lands: the centre of the element's listed (on-screen) frame, or the point given.
    private func point(of action: Action, in observation: Observation) throws -> (x: Double, y: Double) {
        switch action {
        case .tap(let index):
            guard let element = observation.element(index) else {
                throw RunnerError.unknownElement(index, listed: observation.elements.count)
            }
            return (element.centerX, element.centerY)
        case .tapPoint(let x, let y):
            return (x, y)
        default:
            throw RunnerError.notAPhoneAction("\(action) among taps")
        }
    }

    /// Taps the points in order. `tap_points` is Stardive's addition to the runner: bare touches
    /// in one request, with none of the screen reads its `tap` makes around every touch (what is
    /// under the point, system alerts, the app in front), which cost more than the touch. This
    /// client reads the screen itself before and after. A runner without it gets `tap` calls.
    private func tap(_ points: [(x: Double, y: Double)]) async throws {
        guard !points.isEmpty else { return }
        if !lacksTapPoints {
            do {
                var params: [String: JSONValue] = [
                    "points": .array(points.map { .array([.number($0.x), .number($0.y)]) })
                ]
                if points.count > 1 {
                    params["gap"] = 0.055
                }
                _ = try await call("tap_points", params)
                return
            } catch RunnerError.rpc(code: Self.methodNotFound, message: _) {
                lacksTapPoints = true
            }
        }
        for point in points {
            _ = try await call("tap", ["x": .number(point.x), "y": .number(point.y), "settle": false])
        }
    }

    /// JSON-RPC's code for a method the server does not have.
    private static let methodNotFound = -32601

    private func swipe(_ direction: SwipeDirection, width: Double, height: Double) async throws {
        let effectiveWidth: Double
        let effectiveHeight: Double
        if width > 0, height > 0 {
            effectiveWidth = width
            effectiveHeight = height
        } else {
            let resolved = try await self.screen(root: nil)
            effectiveWidth = resolved.width
            effectiveHeight = resolved.height
        }
        switch direction {
        case .up:
            _ = try await call("swipe", [
                "direction": "up",
                "x": .number(effectiveWidth / 2),
                "y": .number(effectiveHeight * 0.78),
                "distance": .number(effectiveHeight * 0.56),
                "settle": false,
            ])
        case .down:
            _ = try await call("swipe", [
                "direction": "down",
                "x": .number(effectiveWidth / 2),
                "y": .number(effectiveHeight * 0.24),
                "distance": .number(effectiveHeight * 0.56),
                "settle": false,
            ])
        case .left, .right:
            let startX = direction == .left ? effectiveWidth * 0.8 : effectiveWidth * 0.2
            _ = try await call("swipe", ["direction": .string(direction.rawValue), "x": .number(startX),
                                         "y": .number(effectiveHeight / 2), "distance": .number(effectiveWidth * 0.6),
                                         "settle": false])
        }
    }

    private func openApp(_ app: String) async throws {
        let trimmed = app.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = trimmed.lowercased()
        if let cached = resolvedApps[key] {
            do {
                try await launch(cached)
                return
            } catch RunnerError.phoneLocked {
                throw RunnerError.phoneLocked
            } catch RunnerError.rpc {
                // App may have been reinstalled or changed; drop the cache and resolve fresh.
                resolvedApps.removeValue(forKey: key)
            }
        }

        let spec = Self.appLookupSpec(for: trimmed)
        var tried = Set<String>()
        var lastRPCError: Error?

        func tryLaunch(_ candidates: [String]) async throws -> Bool {
            for raw in candidates {
                let bundleID = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !bundleID.isEmpty, tried.insert(bundleID).inserted else { continue }
                do {
                    try await launch(bundleID)
                    resolvedApps[key] = bundleID
                    return true
                } catch RunnerError.phoneLocked {
                    throw RunnerError.phoneLocked
                } catch let error as RunnerError {
                    guard case .rpc = error else { throw error }
                    lastRPCError = error
                }
            }
            return false
        }

        // 1. Try curated known bundle IDs directly (0ms, zero `resolve_app` network round trips).
        if try await tryLaunch(spec.fallbackBundleIDs) {
            return
        }

        // 2. Default runner lookup (offline catalog + default store) across primary and alias names.
        var defaultCandidates: [String] = []
        for query in spec.queries {
            defaultCandidates.append(contentsOf: try await resolvedBundleIDs(forApp: query, country: nil))
        }
        if try await tryLaunch(defaultCandidates) {
            return
        }

        // 3. Only if offline/default candidates didn't launch, query the CN App Store for CJK names.
        if Self.containsCJK(trimmed) || tried.isEmpty {
            var cnCandidates: [String] = []
            for query in spec.queries where Self.containsCJK(query) {
                cnCandidates.append(contentsOf: try await resolvedBundleIDs(forApp: query, country: "cn"))
            }
            if try await tryLaunch(cnCandidates) {
                return
            }
        }

        // 4. Raw string itself when nothing resolved (in case the model passed a bundle ID directly).
        if try await tryLaunch([trimmed]) {
            return
        }

        if let lastRPCError {
            throw lastRPCError
        }
        try await launch(trimmed)
        resolvedApps[key] = trimmed
    }

    /// Opens the app. The runner reports a refused open as a wrong or missing bundle id, which is
    /// also what it says on a locked phone; so after a refusal this asks `is_locked`, and throws
    /// `phoneLocked` when it is. Any other failure, or a failed check, is passed on as it came.
    private func launch(_ bundleID: String) async throws {
        do {
            _ = try await call("launch_app", ["bundle_id": .string(bundleID)])
        } catch let refusal as RunnerError {
            guard case .rpc = refusal else { throw refusal }
            guard (try? await call("is_locked"))?["locked"]?.boolValue == true else { throw refusal }
            throw RunnerError.phoneLocked
        }
    }

    /// All candidate bundle IDs `resolve_app` returns for `name`, ordered with verified-installed
    /// and exact-name matches first.
    private func resolvedBundleIDs(forApp name: String, country: String?) async throws -> [String] {
        var params: [String: JSONValue] = ["text": .string(name)]
        if let country { params["country"] = .string(country) }
        let resolved: [String: JSONValue]
        do {
            resolved = try await call("resolve_app", params)
        } catch RunnerError.rpc {
            return []
        }
        let apps = resolved["apps"]?.arrayValue ?? []
        var verified: [String] = []
        var exact: [String] = []
        var others: [String] = []
        for entry in apps {
            guard let id = entry["bundle_id"]?.stringValue, !id.isEmpty else { continue }
            let isVerified = entry["source"]?.stringValue == "opened_here"
                || entry["installed_here"]?.boolValue == true
            let isExact = entry["name"]?.stringValue?.caseInsensitiveCompare(name) == .orderedSame
            if isVerified {
                verified.append(id)
            } else if isExact {
                exact.append(id)
            } else {
                others.append(id)
            }
        }
        return verified + exact + others
    }

    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
        }
    }

    static func appLookupSpec(for name: String) -> (queries: [String], fallbackBundleIDs: [String]) {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "美团外卖", "meituan waimai", "meituan takeaway":
            return (["美团外卖", "美团"], ["com.meituan.takeaway", "com.meituan.imeituan"])
        case "美团", "meituan":
            return (["美团"], ["com.meituan.imeituan", "com.meituan.takeaway"])
        case "饿了么", "eleme", "ele.me", "淘宝闪购":
            return (["饿了么", "淘宝"], ["me.ele.ios.eleme", "com.taobao.taobao4iphone"])
        case "微信", "wechat":
            return (["微信", "WeChat"], ["com.tencent.xin"])
        case "支付宝", "alipay":
            return (["支付宝", "Alipay"], ["com.alipay.iphoneclient"])
        case "小红书", "rednote", "xiaohongshu":
            return (["小红书", "RedNote"], ["com.xingin.discover"])
        case "高德", "高德地图", "amap":
            return (["高德地图", "高德"], ["com.autonavi.amap"])
        case "滴滴", "滴滴出行", "didi":
            return (["滴滴出行", "滴滴"], ["com.xiaojukeji.didi"])
        case "抖音", "douyin":
            return (["抖音"], ["com.ss.iphone.ugc.Aweme"])
        case "淘宝", "taobao":
            return (["淘宝"], ["com.taobao.taobao4iphone"])
        case "京东", "jd":
            return (["京东"], ["com.360buy.jdmobile"])
        case "拼多多", "pinduoduo":
            return (["拼多多"], ["com.xunmeng.pinduoduo"])
        case "大众点评", "点评", "dianping":
            return (["大众点评"], ["com.dianping.dpscope"])
        case "瑞幸", "瑞幸咖啡", "luckin":
            return (["瑞幸咖啡", "瑞幸"], ["com.lucky.luckyclient"])
        case "携程", "携程旅行", "ctrip":
            return (["携程旅行", "携程"], ["ctrip.com"])
        case "b站", "哔哩哔哩", "bilibili":
            return (["哔哩哔哩", "bilibili"], ["tv.danmaku.bilianime"])
        default:
            return ([name], [])
        }
    }
}
