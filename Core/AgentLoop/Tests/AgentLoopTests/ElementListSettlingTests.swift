import XCTest
import StardiveProtocol
@testable import AgentLoop

final class ElementListSettlingTests: XCTestCase {
    private let a = Screens.home.elements
    private let b = Screens.maps.elements
    private let c = Screens.search.elements

    func testReturnsWhenTwoConsecutiveElementListsMatch() async throws {
        let phone = FakePhone(screen: Screens.maps)
        let clock = TestClock()
        phone.queue(elements: [a, c])
        let start = clock.now()

        try await ElementListSettling().waitUntilSettled(phone: phone, clock: clock)

        // Reads a, c, then the settled screen twice.
        XCTAssertEqual(phone.looks.values, [false, false, false, false])
        XCTAssertEqual(clock.now().timeIntervalSince(start), 0.6, accuracy: 0.001)
    }

    func testWaitsOnePollBeforeTheFirstRead() async throws {
        let phone = FakePhone(screen: Screens.maps)
        let clock = TestClock()
        let start = clock.now()

        try await ElementListSettling(timeout: 1.5, pollInterval: 0.15).waitUntilSettled(phone: phone, clock: clock)

        XCTAssertEqual(phone.looks.count, 2)
        XCTAssertEqual(clock.now().timeIntervalSince(start), 0.3, accuracy: 0.001)
    }

    func testGivesUpAtTheTimeoutWhenTheScreenKeepsChanging() async throws {
        let phone = FakePhone(screen: Screens.maps)
        let clock = TestClock()
        phone.queue(elements: Array(repeating: [a, b, c], count: 10).flatMap { $0 })
        let start = clock.now()

        try await ElementListSettling(timeout: 1.5, pollInterval: 0.15).waitUntilSettled(phone: phone, clock: clock)

        XCTAssertEqual(phone.looks.count, 10)
        XCTAssertEqual(clock.now().timeIntervalSince(start), 1.5, accuracy: 0.001)
    }

    func testTheFirstLookIsKeptWhenTheScreenIsAlreadyStill() async throws {
        let phone = FakePhone(screen: Screens.maps)
        let clock = TestClock()
        let start = clock.now()

        let look = try await ElementListSettling(timeout: 1.5, pollInterval: 0.15).settledLook(phone: phone, clock: clock)

        XCTAssertEqual(phone.looks.values, [true, false], "one look and one read to confirm it")
        XCTAssertNotNil(look.jpeg)
        XCTAssertEqual(look.elements, b)
        XCTAssertEqual(clock.now().timeIntervalSince(start), 0.15, accuracy: 0.001)
    }

    func testAScreenThatWasStillMovingIsLookedAtAgainOnceItSettles() async throws {
        let phone = FakePhone(screen: Screens.maps)
        let clock = TestClock()
        phone.queue(elements: [a, c])

        let look = try await ElementListSettling(timeout: 1.5, pollInterval: 0.15).settledLook(phone: phone, clock: clock)

        // The look saw a and the read after it c; the next look saw b, and so did the one after
        // it, which is returned: no further look follows.
        XCTAssertEqual(phone.looks.values, [true, false, true, true])
        XCTAssertNotNil(look.jpeg)
        XCTAssertEqual(look.elements, b)
    }

    func testAScreenThatNeverSettlesIsLookedAtWhenTheTimeoutEnds() async throws {
        let phone = FakePhone(screen: Screens.maps)
        let clock = TestClock()
        phone.queue(elements: Array(repeating: [a, b, c], count: 10).flatMap { $0 })
        let start = clock.now()

        let look = try await ElementListSettling(timeout: 1.5, pollInterval: 0.15).settledLook(phone: phone, clock: clock)

        XCTAssertNotNil(look.jpeg)
        XCTAssertEqual(phone.looks.values.last, true)
        XCTAssertLessThanOrEqual(clock.now().timeIntervalSince(start), 1.5 + 0.001)
    }

    func testAPhoneErrorIsThrown() async {
        let phone = FakePhone(screen: Screens.maps)
        phone.failNextObserve("runner unreachable")
        do {
            try await ElementListSettling().waitUntilSettled(phone: phone, clock: TestClock())
            XCTFail("expected the phone error")
        } catch {
            XCTAssertEqual((error as? FakeFailure)?.errorDescription, "runner unreachable")
        }
    }

    func testSettledLookWaitsWhenKeyboardVisibilityChangesWithSameElements() async throws {
        final class ScriptedPhone: PhoneControl, @unchecked Sendable {
            private let lock = NSLock()
            private var observations: [Observation]
            var calls: [Bool] = []
            init(_ observations: [Observation]) { self.observations = observations }
            func observe(includeImage: Bool) async throws -> Observation {
                lock.withLock {
                    calls.append(includeImage)
                    var obs = observations.count > 1 ? observations.removeFirst() : observations[0]
                    if !includeImage { obs.jpeg = nil }
                    return obs
                }
            }
            func perform(_ action: Action, decidedFrom observation: Observation) async throws {}
        }
        let noKb = Observation(jpeg: Data([1]), width: 402, height: 874, elements: a, appBundleID: "notes", keyboardVisible: false)
        let withKb = Observation(jpeg: Data([2]), width: 402, height: 874, elements: a, appBundleID: "notes", keyboardVisible: true)
        let phone = ScriptedPhone([noKb, withKb, withKb])
        let look = try await ElementListSettling(timeout: 1.5, pollInterval: 0.15).settledLook(phone: phone, clock: TestClock())
        XCTAssertTrue(look.keyboardVisible, "must not return the pre-keyboard frame when keyboard visibility changed")
        XCTAssertEqual(look.jpeg, Data([2]))
    }

    func testLightweightPollingSkipsIntermediateScreenshotsAndIgnoresTickingDigits() async throws {
        let moving = [
            ScreenElement(index: 1, kind: "StaticText", label: "加载中", x: 100, y: 100, width: 80, height: 20),
        ]
        let tick1 = [
            ScreenElement(index: 1, kind: "Button", label: "美团外卖", x: 100, y: 100, width: 100, height: 40),
            ScreenElement(index: 2, kind: "StaticText", label: "距结束 00:14:52", x: 100, y: 200, width: 140, height: 20),
        ]
        let tick2 = [
            ScreenElement(index: 1, kind: "Button", label: "美团外卖", x: 100, y: 100, width: 100, height: 40),
            ScreenElement(index: 2, kind: "StaticText", label: "距结束 00:14:51", x: 100, y: 200, width: 140, height: 20),
        ]
        let phone = FakePhone(screen: Observation(jpeg: Data([9]), width: 402, height: 874, elements: tick2))
        let clock = TestClock()
        let start = clock.now()
        phone.queue(elements: [moving, tick1, tick2])

        let settling = ElementListSettling(
            timeout: 1.0,
            pollInterval: 0.08,
            lightweightPolling: true,
            ignoreTransientDigits: true
        )
        let look = try await settling.settledLook(phone: phone, clock: clock)

        // Polls tree-only (false) while animating, settles as soon as tick1 ~= tick2, then captures ONE screenshot (true)!
        XCTAssertEqual(phone.looks.values, [false, false, false, true])
        XCTAssertNotNil(look.jpeg)
        XCTAssertLessThan(clock.now().timeIntervalSince(start), 0.30)
    }

    func testSinglePassSettlingDoesOneObserveWhenElementsPresentAndRetriesOnceWhenEmpty() async throws {
        let phone = FakePhone(screen: Screens.maps)
        let clock = TestClock()
        let start = clock.now()

        let look = try await SinglePassSettling(delay: 0.22, retryDelay: 0.30).settledLook(phone: phone, clock: clock)
        XCTAssertEqual(phone.looks.values, [true], "only one observe call when elements are present")
        XCTAssertNotNil(look.jpeg)
        XCTAssertEqual(clock.now().timeIntervalSince(start), 0.22, accuracy: 0.001)

        // Blank transition screen retries once after retryDelay.
        let blankPhone = FakePhone(screen: Screens.maps)
        let blankClock = TestClock()
        let blankStart = blankClock.now()
        blankPhone.queue(elements: [[]])
        let recovered = try await SinglePassSettling(delay: 0.20, retryDelay: 0.30).settledLook(phone: blankPhone, clock: blankClock)
        XCTAssertEqual(blankPhone.looks.values, [true, true])
        XCTAssertEqual(recovered.elements, Screens.maps.elements)
        XCTAssertEqual(blankClock.now().timeIntervalSince(blankStart), 0.50, accuracy: 0.001)
    }

    func testAdaptiveSettlingDoesOneObserveWhenScreenChangedAndRetriesOnceWhenUnchangedOrEmpty() async throws {
        // 1. Screen changed from `previous` -> returns after 1 observe (0.16s).
        let changedPhone = FakePhone(screen: Screens.maps)
        let changedClock = TestClock()
        let changedStart = changedClock.now()
        let firstLook = try await AdaptiveSettling(initialDelay: 0.16, retryDelay: 0.24)
            .settledLook(after: Screens.home, phone: changedPhone, clock: changedClock)
        XCTAssertEqual(changedPhone.looks.values, [true])
        XCTAssertEqual(firstLook.elements, Screens.maps.elements)
        XCTAssertEqual(changedClock.now().timeIntervalSince(changedStart), 0.16, accuracy: 0.001)

        // 2. Screen identical to `previous` (same app, keyboard state, and controls) -> sleeps retryDelay and observes once more (0.40s total).
        let beforeScreen = Observation(jpeg: Data([1]), width: 402, height: 874, elements: a, appBundleID: "com.example.app", keyboardVisible: false)
        let afterScreen = Observation(jpeg: Data([2]), width: 402, height: 874, elements: b, appBundleID: "com.example.app", keyboardVisible: false)
        let unchangedPhone = FakePhone(screen: afterScreen)
        let unchangedClock = TestClock()
        let unchangedStart = unchangedClock.now()
        unchangedPhone.queue(elements: [a])
        let secondLook = try await AdaptiveSettling(initialDelay: 0.16, retryDelay: 0.24)
            .settledLook(after: beforeScreen, phone: unchangedPhone, clock: unchangedClock)
        XCTAssertEqual(unchangedPhone.looks.values, [true, true])
        XCTAssertEqual(secondLook.elements, b)
        XCTAssertEqual(unchangedClock.now().timeIntervalSince(unchangedStart), 0.40, accuracy: 0.001)

        // 3. Empty screen -> sleeps retryDelay and observes once more.
        let emptyPhone = FakePhone(screen: Screens.maps)
        let emptyClock = TestClock()
        let emptyStart = emptyClock.now()
        emptyPhone.queue(elements: [[]])
        let thirdLook = try await AdaptiveSettling(initialDelay: 0.16, retryDelay: 0.24)
            .settledLook(after: Screens.home, phone: emptyPhone, clock: emptyClock)
        XCTAssertEqual(emptyPhone.looks.values, [true, true])
        XCTAssertEqual(thirdLook.elements, Screens.maps.elements)
        XCTAssertEqual(emptyClock.now().timeIntervalSince(emptyStart), 0.40, accuracy: 0.001)
    }

    func testAdjacentTypeAndSafeEnterFuseIntoSingleTypeAndSubmitCall() async throws {
        final class FusionPhone: PhoneControl, @unchecked Sendable {
            private let lock = NSLock()
            private let screen: Observation
            private(set) var singleActions: [Action] = []
            private(set) var typeAndSubmits: [String] = []

            init(screen: Observation) { self.screen = screen }

            func observe(includeImage: Bool) async throws -> Observation { screen }

            func perform(_ action: Action, decidedFrom observation: Observation) async throws {
                lock.withLock { singleActions.append(action) }
            }

            func perform(typeAndSubmit text: String, decidedFrom observation: Observation) async throws {
                lock.withLock { typeAndSubmits.append(text) }
            }
        }

        let searchScreen = Observation(
            jpeg: Data([1]),
            width: 402,
            height: 874,
            elements: [
                ScreenElement(index: 1, kind: "SearchField", label: "搜索", x: 16, y: 100, width: 370, height: 44),
            ],
            appBundleID: "com.meituan.imeituan",
            keyboardVisible: true
        )
        let phone = FusionPhone(screen: searchScreen)
        let model = FakeModel()
        let clock = TestClock()
        model.reply(.type(text: "麻辣烫"), .enter, .done(summary: "已搜索"))

        let loop = AgentLoop(
            phone: phone,
            model: model,
            config: AgentLoopConfig(
                outcomePause: 0,
                settling: AdaptiveSettling(initialDelay: 0, retryDelay: 0),
                startsWhileSpeaking: false,
                tapGatherPause: 0.02
            ),
            clock: clock
        )
        let metricsTask = Task { () -> TaskMetrics? in
            for await m in loop.metrics { return m }
            return nil
        }

        await loop.handle(utterance: "搜索麻辣烫")
        let metrics = await metricsTask.value

        XCTAssertEqual(phone.typeAndSubmits, ["麻辣烫"])
        XCTAssertTrue(phone.singleActions.isEmpty, "type + enter should fuse into a single typeAndSubmit call")
        XCTAssertEqual(metrics?.actions, 2)
        XCTAssertEqual(metrics?.outcome, .done)
    }
}
