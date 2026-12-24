import XCTest
import StardiveProtocol
@testable import RunnerClient

/// The client against `FakeRunner`: what each action and look sends over the sealed channel, and
/// how replies, failures, timeouts, cancellation and pairing come back.
final class FakeRunnerTests: XCTestCase {
    private let calculator = Observation(jpeg: nil, width: 440, height: 956, elements: [
        ScreenElement(index: 1, kind: "Key", label: "7", identifier: "Seven", x: 16, y: 678, width: 96, height: 48),
    ])

    /// The parameters of a tap_points call for these [x, y] pairs.
    private func tapPoints(_ points: [Double]...) -> [String: JSONValue] {
        var params: [String: JSONValue] = [
            "points": .array(points.map { .array($0.map(JSONValue.number)) })
        ]
        if points.count > 1 {
            params["gap"] = 0.055
        }
        return params
    }

    // MARK: - perform

    func testEachActionSendsTheseRunnerCalls() async throws {
        let runner = try await FakeRunner { _ in .result(["message": "ok"]) }
        defer { runner.stop() }
        let client = runner.client()
        let actions: [Action] = [.tap(element: 1), .tapPoint(x: 10.5, y: 20), .type(text: "pizza"), .enter,
                                 .swipe(.up), .swipe(.down), .swipe(.left), .swipe(.right), .home, .wait(seconds: 0)]
        for action in actions { try await client.perform(action, decidedFrom: calculator) }

        // Vertical and horizontal swipes use direct `swipe` (zero accessibility tree walks).
        let swipeUp: [String: JSONValue] = ["direction": "up", "x": .number(440 / 2), "y": .number(956 * 0.78),
                                            "distance": .number(956 * 0.56), "settle": false]
        let swipeDown: [String: JSONValue] = ["direction": "down", "x": .number(440 / 2), "y": .number(956 * 0.24),
                                              "distance": .number(956 * 0.56), "settle": false]
        let swipeLeft: [String: JSONValue] = ["direction": "left", "x": .number(440 * 0.8), "y": 478,
                                              "distance": .number(440 * 0.6), "settle": false]
        let swipeRight: [String: JSONValue] = ["direction": "right", "x": .number(440 * 0.2), "y": 478,
                                               "distance": .number(440 * 0.6), "settle": false]
        let expected: [FakeRunner.Call] = [
            .init("tap_points", tapPoints([64, 702])),
            .init("tap_points", tapPoints([10.5, 20])),
            .init("type", ["text": "pizza", "check_existing": false, "settle": false]),
            .init("type", ["text": "", "submit": true, "settle": false]),
            .init("swipe", swipeUp),
            .init("swipe", swipeDown),
            .init("swipe", swipeLeft),
            .init("swipe", swipeRight),
            .init("home"),
        ]
        XCTAssertEqual(runner.calls, expected)
    }

    func testTypeAndSubmitSendsSingleCombinedRPC() async throws {
        let runner = try await FakeRunner { _ in .result(["message": "ok"]) }
        defer { runner.stop() }
        try await runner.client().perform(typeAndSubmit: "麻辣烫", decidedFrom: calculator)
        XCTAssertEqual(runner.calls, [
            .init("type", ["text": "麻辣烫", "submit": true, "check_existing": false, "settle": false]),
        ])
    }

    func testSeveralTapsGoInOneRunnerCall() async throws {
        let runner = try await FakeRunner { _ in .result(["message": "ok"]) }
        defer { runner.stop() }
        try await runner.client().perform(taps: [.tap(element: 1), .tapPoint(x: 10.5, y: 20)], decidedFrom: calculator)
        XCTAssertEqual(runner.calls, [.init("tap_points", tapPoints([64, 702], [10.5, 20]))])
    }

    func testTapsAimedAtNothingListedSendNothing() async throws {
        let runner = try await FakeRunner { _ in .result(["message": "ok"]) }
        defer { runner.stop() }
        let client = runner.client()
        await assertThrows(RunnerError.unknownElement(99, listed: calculator.elements.count)) {
            try await client.perform(taps: [.tap(element: 1), .tap(element: 99)], decidedFrom: self.calculator)
        }
        XCTAssertEqual(runner.calls, [])
    }

    /// A runner built from iCTRL as published has no tap_points: its own tap is used from then on.
    func testARunnerWithoutTapPointsGetsOrdinaryTaps() async throws {
        let runner = try await FakeRunner { call in
            call.method == "tap_points" ? .rpcError(code: -32601, message: "Method 'tap_points' does not exist.") : .result(["message": "ok"])
        }
        defer { runner.stop() }
        let client = runner.client()
        try await client.perform(taps: [.tap(element: 1), .tapPoint(x: 10.5, y: 20)], decidedFrom: calculator)
        try await client.perform(.tap(element: 1), decidedFrom: calculator)
        XCTAssertEqual(runner.calls, [
            .init("tap_points", tapPoints([64, 702], [10.5, 20])),
            .init("tap", ["x": 64, "y": 702, "settle": false]),
            .init("tap", ["x": 10.5, "y": 20, "settle": false]),
            .init("tap", ["x": 64, "y": 702, "settle": false]),
        ])
    }

    func testOpenLaunchesTheResultNamedExactlyLikeTheApp() async throws {
        let runner = try await FakeRunner { call in
            guard call.method == "resolve_app" else { return .result([:]) }
            return .result(["apps": .array([["name": "Calculator Pro", "bundle_id": "com.example.pro"],
                                            ["name": "calculator", "bundle_id": "com.apple.calculator"]])])
        }
        defer { runner.stop() }
        try await runner.client().perform(.open(app: "Calculator"), decidedFrom: calculator)
        XCTAssertEqual(runner.calls, [.init("resolve_app", ["text": "Calculator"]),
                                      .init("launch_app", ["bundle_id": "com.apple.calculator"])])
    }

    func testOpenLaunchesTheFirstResultWhenNoneMatchesExactly() async throws {
        let runner = try await FakeRunner { call in
            guard call.method == "resolve_app" else { return .result([:]) }
            return .result(["apps": .array([["name": "Google Maps", "bundle_id": "com.google.Maps"],
                                            ["name": "Maps.me", "bundle_id": "com.mapswithme.full"]])])
        }
        defer { runner.stop() }
        try await runner.client().perform(.open(app: "Maps"), decidedFrom: calculator)
        XCTAssertEqual(runner.calls.last, .init("launch_app", ["bundle_id": "com.google.Maps"]))
    }

    func testOpenLaunchesTheNameItselfWhenNothingResolves() async throws {
        for resolved in [FakeRunner.Answer.result(["apps": .array([])]),
                         .rpcError(code: -32000, message: "App Store lookup timed out")] {
            let runner = try await FakeRunner { call in call.method == "resolve_app" ? resolved : .result([:]) }
            defer { runner.stop() }
            try await runner.client().perform(.open(app: "com.example.notes"), decidedFrom: calculator)
            XCTAssertEqual(runner.calls.last, .init("launch_app", ["bundle_id": "com.example.notes"]))
        }
    }

    func testOpenOnALockedPhoneSaysThePhoneIsLocked() async throws {
        // Measured on the phone: while locked, launch_app fails blaming the bundle id.
        let runner = try await refusingLaunch(lockCheck: .result(["locked": true]))
        defer { runner.stop() }
        await assertThrows(RunnerError.phoneLocked) {
            try await runner.client().perform(.open(app: "Calculator"), decidedFrom: self.calculator)
        }
        XCTAssertEqual(runner.calls.map(\.method), ["resolve_app", "launch_app", "is_locked"])
    }

    func testAFailedLaunchOnAnUnlockedPhoneCarriesTheRunnersMessage() async throws {
        for lockCheck in [FakeRunner.Answer.result(["locked": false]), .rpcError(code: -32601, message: "Method not found")] {
            let runner = try await refusingLaunch(lockCheck: lockCheck)
            defer { runner.stop() }
            await assertThrows(RunnerError.rpc(code: -32000, message: "Could not open 'com.apple.calculator'")) {
                try await runner.client().perform(.open(app: "Calculator"), decidedFrom: self.calculator)
            }
        }
    }

    /// A runner that resolves Calculator, refuses to launch it, and answers `is_locked` with `lockCheck`.
    private func refusingLaunch(lockCheck: FakeRunner.Answer) async throws -> FakeRunner {
        try await FakeRunner { call in
            switch call.method {
            case "resolve_app": .result(["apps": .array([["name": "Calculator", "bundle_id": "com.apple.calculator"]])])
            case "launch_app": .rpcError(code: -32000, message: "Could not open 'com.apple.calculator'")
            case "is_locked": lockCheck
            default: .rpcError(code: -32601, message: "Method not found")
            }
        }
    }

    // MARK: - observe

    func testLongFeedFallbackRecoversNamedControlsFromOneShallowRead() async throws {
        let runner = try await FakeRunner { call in
            guard call.method == "page_source" else {
                return .result(["point_width": 440, "point_height": 956])
            }
            if call.params["max_depth"] == nil {
                return .result(["source": "", "bundle_id": "social", "tree_growth": true, "ocr_count": 12])
            }
            return .result(["source": "Application, {{0, 0}, {440, 956}}\n  Button, label: 'Compose post', {{375, 808}, {56, 56}}",
                            "bundle_id": "social"])
        }
        defer { runner.stop() }
        let seen = try await runner.client().observe(includeImage: false)
        XCTAssertEqual(seen.elements.first?.label, "Compose post")
        XCTAssertEqual(runner.calls.map(\.method), ["page_source", "page_source"])
        XCTAssertGreaterThan(runner.calls.last?.params["max_children"]?.doubleValue ?? 0, 200)
        XCTAssertLessThanOrEqual(runner.calls.last?.params["max_depth"]?.doubleValue ?? 100, 20)
    }

    func testLongFeedRecoveryRejectsAChangedApp() async throws {
        let runner = try await FakeRunner { call in
            if call.params["max_depth"] == nil {
                return .result(["source": "", "bundle_id": "social", "tree_growth": true])
            }
            return .result(["source": "Application, {{0, 0}, {440, 956}}", "bundle_id": "other"])
        }
        defer { runner.stop() }
        await assertThrows(RunnerError.invalidResponse("The app changed while reading controls.")) {
            _ = try await runner.client().observe(includeImage: false)
        }
        XCTAssertEqual(runner.calls.map(\.method), ["page_source", "page_source"])
    }

    func testNoSecondReadForAXTimeoutOrAlreadyVisibleFeed() async throws {
        for response: [String: JSONValue] in [
            ["source": "", "bundle_id": "social", "ax_unresponsive": true],
            ["source": "Application, {{0, 0}, {440, 956}}", "bundle_id": "social", "tree_growth": true],
        ] {
            let runner = try await FakeRunner { call in
                call.method == "page_source" ? .result(response) : .result(["point_width": 440, "point_height": 956])
            }
            defer { runner.stop() }
            _ = try await runner.client().observe(includeImage: false)
            XCTAssertEqual(runner.calls.filter { $0.method == "page_source" }.count, 1)
        }
    }

    func testPhotoPickerUsesScreenPointsForBothObservationAndTaps() async throws {
        let source = """
        Application, label: 'X', {{0, 0}, {440, 956}}
          Other, id: 'TUINativePhotoPicker', {{0, 62}, {440, 894}}
            Other, {{0, 62}, {440, 894}}
              Other, {{0, 0}, {440, 894}}
                Other, {{0, 0}, {440, 894}}
                  ScrollView, {{0, 0}, {440, 894}}
                    Image, label: 'Photo', {{0, 115}, {145, 145}}
                  NavigationBar, id: 'Photos', {{0, 20}, {440, 96}}
                    Button, label: 'Done', id: 'Add', {{380, 58}, {36, 36}}
                Toolbar, {{0, 0}, {440, 894}}
                  Button, label: 'Search', {{369, 823}, {38, 38}}
          Button, label: 'Outside', {{10, 10}, {40, 40}}
        """
        let runner = try await FakeRunner { call in
            call.method == "page_source" ? .result(["source": .string(source)]) : .result([:])
        }
        defer { runner.stop() }
        let client = runner.client()
        let seen = try await client.observe(includeImage: false)
        XCTAssertEqual(seen.elements.map(\.label), ["Photo", "Done", "Search", "Outside"])
        XCTAssertEqual(seen.elements.map(\.centerY), [249.5, 138, 904, 30])
        try await client.perform(.tap(element: 2), decidedFrom: seen)
        try await client.perform(taps: [.tap(element: 3), .tapPoint(x: 398, y: 138)], decidedFrom: seen)
        XCTAssertEqual(runner.calls, [
            .init("page_source", ["visible_only": true]),
            .init("tap_points", tapPoints([398, 138])),
            .init("tap_points", tapPoints([388, 904], [398, 138])),
        ])
    }

    func testRootlessObservationAfterRotationUsesLatestScreenSize() async throws {
        let runner = try await FakeRunner { _ in .result(["point_width": 440, "point_height": 956]) }
        defer { runner.stop() }
        let client = runner.client()
        _ = try await client.screen(root: nil)
        let root = PageSource.parse("Application, {{0, 0}, {956, 440}}").first
        _ = try await client.screen(root: root)
        let fallback = try await client.screen(root: nil)
        XCTAssertEqual(fallback, Frame(x: 0, y: 0, width: 956, height: 440))
    }

    func testMismatchedRunnerAndTreeSizesCannotGuideATap() async throws {
        let runner = try await FakeRunner { call in
            switch call.method {
            case "page_source": .result(["source": "Application, {{0, 0}, {956, 440}}"])
            case "screenshot": .result(["data": "AQID", "point_width": 440, "point_height": 956])
            default: .rpcError(code: -32601, message: "Unexpected call")
            }
        }
        defer { runner.stop() }
        await assertThrows(RunnerError.invalidResponse("Screen and runner dimensions disagree. Return to the previous orientation or restart iCTRL.")) {
            _ = try await runner.client().observe(includeImage: true)
        }
    }

    func testObserveReadsTheTreeAndTheImageTogether() async throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        let source = """
        Application, label: 'Notes', {{0, 0}, {440, 956}}
          Button, label: 'New Note', id: 'compose', {{380, 66}, {44, 44}}
          Keyboard, {{0, 600}, {440, 356}}
            Key, label: 'q', {{4, 610}, {40, 48}}
        """
        let runner = try await FakeRunner { call in
            switch call.method {
            case "page_source":
                .result(["source": .string(source), "bundle_id": "com.apple.mobilenotes", "keyboard": ["visible": true]])
            case "screenshot":
                .result(["data": .string(jpeg.base64EncodedString()), "format": "jpeg",
                         "point_width": 440, "point_height": 956, "device_scale": 3])
            default:
                .rpcError(code: -32601, message: "Method not found")
            }
        }
        defer { runner.stop() }
        let sentAfter = Date()
        let seen = try await runner.client().observe(includeImage: true)

        XCTAssertEqual(seen.jpeg, jpeg)
        XCTAssertEqual([seen.width, seen.height], [440, 956])
        XCTAssertEqual(seen.elements, [ScreenElement(index: 1, kind: "Button", label: "New Note", identifier: "compose",
                                                     x: 380, y: 66, width: 44, height: 44)])
        XCTAssertEqual(seen.appBundleID, "com.apple.mobilenotes")
        XCTAssertTrue(seen.keyboardVisible)
        XCTAssertGreaterThanOrEqual(seen.capturedAt, sentAfter)
        XCTAssertEqual(runner.calls.sorted { $0.method < $1.method }, [
            .init("page_source", ["visible_only": true]),
            .init("screenshot", ["format": "jpeg", "scale": 1, "quality": 0.38]),
        ])
    }

    func testObserveWithoutARootAsksDeviceInfoForTheScreenOnce() async throws {
        let runner = try await FakeRunner { call in
            switch call.method {
            case "page_source": .result(["source": "Button, label: 'OK', {{100, 100}, {80, 44}}"])
            case "device_info": .result(["point_width": 402, "point_height": 874, "scale": 3])
            default: .rpcError(code: -32601, message: "Method not found")
            }
        }
        defer { runner.stop() }
        let client = runner.client()
        let first = try await client.observe(includeImage: false)
        let second = try await client.observe(includeImage: false)

        XCTAssertNil(first.jpeg)
        XCTAssertEqual([first.width, first.height, second.width, second.height], [402, 874, 402, 874])
        XCTAssertEqual(first.elements.map(\.label), ["OK"])
        XCTAssertEqual(first.appBundleID, "")
        XCTAssertFalse(first.keyboardVisible)
        XCTAssertEqual(runner.calls.map(\.method), ["page_source", "device_info", "page_source"])
    }

    func testObserveFailsClearlyWhenTheReplyHasNoTree() async throws {
        let runner = try await FakeRunner { _ in .result(["truncated": false]) }
        defer { runner.stop() }
        await assertThrows(RunnerError.invalidResponse("page_source returned no tree text")) {
            _ = try await runner.client().observe(includeImage: false)
        }
    }

    func testFastObserveUsesSingleAtomicRPCWhenAdvertisedAndFallsBackWhenMissing() async throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let source = """
        Application, label: 'Notes', {{0, 0}, {402, 874}}
          TextView, label: 'Note', {{16, 120}, {370, 200}}
          Button, label: 'Hidden', {{16, 720}, {370, 44}}
        """
        let runner = try await FakeRunner { call in
            switch call.method {
            case "device_info":
                .result(["point_width": 402, "point_height": 874, "capabilities": .array(["envelope_v1", "fast_observe"])])
            case "observe":
                .result([
                    "source": .string(source),
                    "bundle_id": "com.apple.mobilenotes",
                    "point_width": 402, "point_height": 874,
                    "data": .string(jpeg.base64EncodedString()),
                    "keyboard": ["visible": true, "covers_from_y": 540],
                ])
            default:
                .rpcError(code: -32601, message: "Unexpected call \(call.method)")
            }
        }
        defer { runner.stop() }
        let client = runner.client()
        _ = try await client.call("device_info")
        let seen = try await client.observe(includeImage: true)

        XCTAssertEqual(seen.jpeg, jpeg)
        XCTAssertEqual([seen.width, seen.height], [402, 874])
        XCTAssertTrue(seen.keyboardVisible)
        XCTAssertEqual(seen.keyboardTop, 540)
        XCTAssertEqual(seen.elements.map(\.label), ["Note"], "controls behind keyboard are omitted")
        XCTAssertEqual(runner.calls.map(\.method), ["device_info", "observe"])
    }

    func testResolveAppCachesResolvedBundleIDAndEvictsOnLaunchFailure() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func next() -> Int { lock.withLock { defer { value += 1 }; return value } }
        }
        let launchCount = Counter()
        let runner = try await FakeRunner { call in
            switch call.method {
            case "resolve_app":
                return .result(["apps": .array([["name": "Maps", "bundle_id": "com.apple.Maps"]])])
            case "launch_app":
                if launchCount.next() == 1 {
                    return .rpcError(code: -32000, message: "stale")
                }
                return .result(["message": "ok"])
            case "is_locked":
                return .result(["locked": false])
            default:
                return .result([:])
            }
        }
        defer { runner.stop() }
        let client = runner.client()
        try await client.perform(.open(app: "Maps"), decidedFrom: calculator)
        try await client.perform(.open(app: "maps"), decidedFrom: calculator)
        // First open resolved once, second used cache then failed launch, evicted cache, re-resolved & succeeded.
        XCTAssertEqual(runner.calls.map(\.method), [
            "resolve_app", "launch_app",
            "launch_app", "is_locked", "resolve_app", "launch_app",
        ])
    }

    func testOnePointRoundingDifferenceBetweenTreeAndScreenshotIsAccepted() async throws {
        let runner = try await FakeRunner { call in
            switch call.method {
            case "page_source": .result(["source": "Application, {{0, 0}, {402, 874}}"])
            case "screenshot": .result(["data": "AQID", "point_width": 402.5, "point_height": 874.0])
            default: .rpcError(code: -32601, message: "Unexpected call")
            }
        }
        defer { runner.stop() }
        let seen = try await runner.client().observe(includeImage: true)
        XCTAssertEqual([seen.width, seen.height], [402, 874])
    }

    // MARK: - Transport

    func testRepliesAreOpenedAndEveryCallHasAFreshNonce() async throws {
        // The fake refuses a nonce it has seen, as the runner does, so a repeated one would fail a call.
        let runner = try await FakeRunner { call in .result(["echo": .string(call.method), "n": 3, "ok": true]) }
        defer { runner.stop() }
        let client = runner.client()
        for method in ["device_info", "is_locked", "device_info"] {
            let result = try await client.call(method)
            XCTAssertEqual(result, ["echo": .string(method), "n": 3, "ok": true])
        }
    }

    func testARunnerErrorCarriesItsCodeAndMessage() async throws {
        let runner = try await FakeRunner { _ in .rpcError(code: -32602, message: "tap requires x and y") }
        defer { runner.stop() }
        await assertThrows(RunnerError.rpc(code: -32602, message: "tap requires x and y")) {
            _ = try await runner.client().call("tap")
        }
    }

    func testAnAuthFailureInTheClearIsUnauthorized() async throws {
        let runner = try await FakeRunner { _ in
            .http(status: 401, body: #"{"error":{"code":"ts_skew","message":"Timestamp outside ±120s window","server_ts":1}}"#)
        }
        defer { runner.stop() }
        await assertThrows(RunnerError.unauthorized(code: "ts_skew", message: "Timestamp outside ±120s window")) {
            _ = try await runner.client().call("device_info")
        }
    }

    func testAKeyTheRunnerDoesNotKnowIsRefused() async throws {
        let runner = try await FakeRunner { _ in .result([:]) }
        defer { runner.stop() }
        let stranger = RunnerClient(port: runner.port, credentials: RunnerCredentials(key: Data(count: 32), clientName: "x"))
        do {
            _ = try await stranger.call("device_info")
            XCTFail("expected the runner to refuse the key")
        } catch RunnerError.unauthorized(let code, _) {
            XCTAssertEqual(code, "auth_failed")
        }
        XCTAssertEqual(runner.calls, [])
    }

    func testASilentRunnerTimesOut() async throws {
        let runner = try await FakeRunner { _ in .silence }
        defer { runner.stop() }
        await assertThrows(RunnerError.timeout(method: "tap", seconds: 0.3)) {
            _ = try await runner.client().call("tap", ["x": 1, "y": 1], timeout: 0.3)
        }
    }

    func testCancellingAWaitingCallThrowsCancellationError() async throws {
        let runner = try await FakeRunner { _ in .silence }
        defer { runner.stop() }
        let client = runner.client()
        let call = Task { try await client.call("page_source", timeout: 30) }
        for _ in 0..<200 where runner.calls.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(runner.calls.count, 1, "the request reached the runner")
        let cancelledAt = Date()
        call.cancel()
        do {
            _ = try await call.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "got \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 5, "cancellation does not wait for the timeout")
    }

    // MARK: - Pairing

    func testPairingSendsThePlainGrantAndSealsLaterCallsWithTheNewKey() async throws {
        let key = FakeRunner.key
        let runner = try await FakeRunner(pairing: { _ in
            (200, #"{"tok":"\#(Envelope.tokenID(for: key))","token":"\#(key.hexString)","client_name":"Stardive","expires":1}"#)
        }) { _ in .result(["name": "iPhone"]) }
        defer { runner.stop() }
        let client = RunnerClient(port: runner.port, credentials: nil)

        let granted = try await client.pair(clientName: "Stardive")

        XCTAssertEqual(runner.pairings, [["client_name": "Stardive", "plain": true]])
        XCTAssertEqual(granted.key, runner.key)
        XCTAssertEqual(granted.clientName, "Stardive")
        let stored = await client.credentials
        XCTAssertEqual(stored, granted)
        let info = try await client.call("device_info")
        XCTAssertEqual(info["name"]?.stringValue, "iPhone")
    }

    func testPairingDeniedOnThePhone() async throws {
        let runner = try await FakeRunner(pairing: { _ in
            (403, #"{"error":{"code":"pair_denied","message":"User rejected or approval timed out","server_ts":1}}"#)
        }) { _ in .result([:]) }
        defer { runner.stop() }
        let client = RunnerClient(port: runner.port, credentials: nil)
        await assertThrows(RunnerError.pairingDenied("User rejected or approval timed out")) {
            _ = try await client.pair(clientName: "Stardive")
        }
        let stored = await client.credentials
        XCTAssertNil(stored)
    }

    func testAPairingReplyWithoutAKeyIsInvalid() async throws {
        let runner = try await FakeRunner(pairing: { _ in (200, #"{"tok":"630dcd29","token":"abcd"}"#) }) { _ in .result([:]) }
        defer { runner.stop() }
        await assertThrows(RunnerError.invalidResponse("the pairing reply carries no 32-byte key")) {
            _ = try await RunnerClient(port: runner.port, credentials: nil).pair(clientName: "Stardive")
        }
    }

    func testOpenCuratedChineseAppLaunchesDirectlyWithoutNetworkResolveAndFallsBackToSuperApp() async throws {
        let runner = try await FakeRunner { request in
            switch request.method {
            case "launch_app":
                let bid = request.params["bundle_id"]?.stringValue ?? ""
                if bid == "com.meituan.imeituan" || bid == "com.tencent.xin" {
                    return .result(["launched": true])
                }
                return .rpcError(code: -32000, message: "Could not activate '\(bid)'")
            case "is_locked":
                return .result(["locked": false])
            default:
                return .rpcError(code: -32601, message: "Unexpected call \(request.method)")
            }
        }
        defer { runner.stop() }
        let client = runner.client()
        let obs = Observation(jpeg: nil, width: 402, height: 874, elements: [])

        try await client.perform(.open(app: "微信"), decidedFrom: obs)
        try await client.perform(.open(app: "美团外卖"), decidedFrom: obs)

        let launched = runner.calls
            .filter { $0.method == "launch_app" }
            .compactMap { $0.params["bundle_id"]?.stringValue }
        XCTAssertEqual(launched, ["com.tencent.xin", "com.meituan.takeaway", "com.meituan.imeituan"])
        XCTAssertTrue(runner.calls.filter { $0.method == "resolve_app" }.isEmpty, "curated apps launch without blocking resolve_app calls")
    }

    func testOpenUncuratedChineseAppFallsBackToCNStoreLookup() async throws {
        let runner = try await FakeRunner { request in
            switch request.method {
            case "resolve_app":
                let text = request.params["text"]?.stringValue ?? ""
                let country = request.params["country"]?.stringValue
                if text == "盒马", country == "cn" {
                    return .result(["apps": .array([["name": "盒马", "bundle_id": "com.wdk.hmxs"]])])
                }
                return .result(["apps": .array([])])
            case "launch_app":
                let bid = request.params["bundle_id"]?.stringValue ?? ""
                if bid == "com.wdk.hmxs" {
                    return .result(["launched": true])
                }
                return .rpcError(code: -32000, message: "Could not activate '\(bid)'")
            case "is_locked":
                return .result(["locked": false])
            default:
                return .result([:])
            }
        }
        defer { runner.stop() }
        let client = runner.client()
        let obs = Observation(jpeg: nil, width: 402, height: 874, elements: [])

        try await client.perform(.open(app: "盒马"), decidedFrom: obs)

        let launched = runner.calls
            .filter { $0.method == "launch_app" }
            .compactMap { $0.params["bundle_id"]?.stringValue }
        XCTAssertEqual(launched, ["com.wdk.hmxs"])
        let cnQueries = runner.calls
            .filter { $0.method == "resolve_app" && $0.params["country"]?.stringValue == "cn" }
        XCTAssertEqual(cnQueries.count, 1)
    }

    func testNewExtendedActionsSendExpectedRunnerRPCs() async throws {
        let runner = try await FakeRunner { _ in .result(["message": "ok"]) }
        defer { runner.stop() }
        let client = runner.client()

        try await client.perform(.clearText, decidedFrom: calculator)
        try await client.perform(.openURL(url: "weixin://"), decidedFrom: calculator)
        try await client.perform(.doubleTap(element: 1), decidedFrom: calculator)
        try await client.perform(.longPress(element: 1), decidedFrom: calculator)

        XCTAssertEqual(runner.calls, [
            .init("clear_text", ["settle": false]),
            .init("open_url", ["url": "weixin://", "settle": false]),
            .init("double_tap", ["x": 64, "y": 702, "settle": false]),
            .init("long_press", ["x": 64, "y": 702, "duration": 1, "settle": false]),
        ])
    }

    func testChineseSystemAppsAndSuffixStrippingLaunchDirectly() async throws {
        let runner = try await FakeRunner { request in
            if request.method == "launch_app" {
                return .result(["launched": true])
            }
            return .rpcError(code: -32601, message: "Unexpected call \(request.method)")
        }
        defer { runner.stop() }
        let client = runner.client()
        let obs = Observation(jpeg: nil, width: 402, height: 874, elements: [])

        for app in ["设置", "相册", "计算器", "备忘录", "美团App", "微信应用", "淘宝客户端"] {
            try await client.perform(.open(app: app), decidedFrom: obs)
        }
        let launched = runner.calls.compactMap { $0.params["bundle_id"]?.stringValue }
        XCTAssertEqual(launched, [
            "com.apple.Preferences",
            "com.apple.mobileslideshow",
            "com.apple.calculator",
            "com.apple.mobilenotes",
            "com.meituan.imeituan",
            "com.tencent.xin",
            "com.taobao.taobao4iphone",
        ])
        XCTAssertEqual(RunnerClient.appLookupSpec(for: "WhatsApp").queries, ["WhatsApp"])
    }

    func testTypeRetriesWithVisibleInputFieldCoordinatesWhenUnfocused() async throws {
        let runner = try await FakeRunner { request in
            guard request.method == "type" else { return .result([:]) }
            if request.params["x"] == nil {
                return .rpcError(code: -32603, message: "No input field is focused")
            }
            return .result(["message": "ok"])
        }
        defer { runner.stop() }
        let searchScreen = Observation(jpeg: nil, width: 402, height: 874, elements: [
            ScreenElement(index: 1, kind: "Button", label: "取消", x: 340, y: 60, width: 50, height: 36),
            ScreenElement(index: 2, kind: "SearchField", label: "搜索商家", x: 16, y: 60, width: 310, height: 36),
        ])

        try await runner.client().perform(typeAndSubmit: "麻辣烫", decidedFrom: searchScreen)
        XCTAssertEqual(runner.calls, [
            .init("type", ["text": "麻辣烫", "submit": true, "check_existing": false, "settle": false]),
            .init("type", ["text": "麻辣烫", "submit": true, "check_existing": false, "settle": false, "x": 171, "y": 78]),
        ])
    }

    func testNearEdgeCoordinatesClampInsideScreenBounds() async throws {
        let runner = try await FakeRunner { _ in .result(["message": "ok"]) }
        defer { runner.stop() }
        let obs = Observation(jpeg: nil, width: 402, height: 874, elements: [])

        try await runner.client().perform(.tapPoint(x: 402.5, y: 874.5), decidedFrom: obs)
        try await runner.client().perform(.tapPoint(x: 0, y: 0), decidedFrom: obs)
        XCTAssertEqual(runner.calls, [
            .init("tap_points", tapPoints([401.5, 873.5])),
            .init("tap_points", tapPoints([0.5, 0.5])),
        ])
        let farOut = RunnerClient.clampPoint((-10, 1200), in: obs)
        XCTAssertEqual(farOut.x, -10)
        XCTAssertEqual(farOut.y, 1200)
    }

    func testObserveRetriesOnceAfterTransientDimensionMismatch() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func next() -> Int { lock.withLock { value += 1; return value } }
        }
        let shots = Counter()
        let runner = try await FakeRunner { call in
            switch call.method {
            case "page_source":
                return .result(["source": "Application, {{0, 0}, {402, 874}}"])
            case "screenshot":
                if shots.next() == 1 {
                    return .result(["data": "AQID", "point_width": 874, "point_height": 402])
                }
                return .result(["data": "AQID", "point_width": 402, "point_height": 874])
            default:
                return .rpcError(code: -32601, message: "Unexpected call")
            }
        }
        defer { runner.stop() }
        let seen = try await runner.client().observe(includeImage: true)
        XCTAssertEqual([seen.width, seen.height], [402, 874])
        XCTAssertEqual(runner.calls.filter { $0.method == "screenshot" }.count, 2)
    }

    func testRecoverableActionOutcomeDistinguishesPerActionErrorsFromTransportErrors() {
        XCTAssertEqual(RunnerError.rpc(code: -32603, message: "No input field").recoverableActionOutcome, "No input field")
        XCTAssertNotNil(RunnerError.unknownElement(9, listed: 5).recoverableActionOutcome)
        XCTAssertNil(RunnerError.rpc(code: -32601, message: "Method not found").recoverableActionOutcome)
        XCTAssertNil(RunnerError.unreachable("connection refused").recoverableActionOutcome)
        XCTAssertNil(RunnerError.timeout(method: "tap", seconds: 5).recoverableActionOutcome)
        XCTAssertNil(RunnerError.phoneLocked.recoverableActionOutcome)
    }

    private func assertThrows(_ expected: RunnerError, _ body: () async throws -> Void,
                              file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? RunnerError, expected, "\(error)", file: file, line: line)
        }
    }
}
