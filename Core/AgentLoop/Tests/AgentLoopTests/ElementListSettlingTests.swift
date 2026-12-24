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
}
