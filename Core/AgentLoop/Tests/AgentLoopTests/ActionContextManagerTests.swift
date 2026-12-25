import XCTest
import StardiveProtocol
@testable import AgentLoop

final class ActionContextManagerTests: XCTestCase {
    private func screen(_ app: String, labels: [String], yOffset: Double = 0, jpegByte: UInt8 = 1) -> Observation {
        Observation(
            jpeg: Data([0xFF, 0xD8, jpegByte, 0xFF, 0xD9]),
            width: 402,
            height: 874,
            elements: labels.enumerated().map { index, label in
                ScreenElement(
                    index: index + 1,
                    kind: "StaticText",
                    label: label,
                    x: 16,
                    y: 160 + Double(index) * 80 + yOffset,
                    width: 370,
                    height: 44
                )
            },
            appBundleID: app
        )
    }

    func testHotVisualWindowEvictsOlderImagesWhileRetainingWarmScreenSummaries() {
        var manager = ActionContextManager(tokenBudget: 272_000, maxVisualFrames: 3)
        for i in 1...5 {
            let obs = screen("com.meituan.imeituan", labels: ["订单\(i)", "瑞幸生椰拿铁\(i)"], jpegByte: UInt8(i))
            manager.recordTurn(
                observation: obs,
                assistantActions: [.swipe(.up)],
                outcomes: [CompletedStep(action: .swipe(.up))]
            )
        }

        XCTAssertEqual(manager.turns.count, 5)
        // maxVisualFrames == 3 -> keep JPEG on newest 2 historical turns (turns 4 & 5) + current turn = 3 total.
        XCTAssertNil(manager.turns[0].jpeg)
        XCTAssertNil(manager.turns[1].jpeg)
        XCTAssertNil(manager.turns[2].jpeg)
        XCTAssertNotNil(manager.turns[3].jpeg)
        XCTAssertNotNil(manager.turns[4].jpeg)

        // Warm turns retain full readable screen text even after JPEG eviction.
        XCTAssertTrue(manager.turns[0].screenSummary.contains("瑞幸生椰拿铁1"))
        XCTAssertTrue(manager.turns[1].screenSummary.contains("瑞幸生椰拿铁2"))
        XCTAssertEqual(manager.compactedSummary, "")
    }

    func testColdAutoCompactionTriggersNearTokenBudgetWithoutDroppingHotWindow() {
        var manager = ActionContextManager(tokenBudget: 16_000, maxVisualFrames: 3)
        let longChunk = String(repeating: "美团外卖瑞幸生椰拿铁霸王茶姬喜茶订单明细", count: 35)
        for i in 1...26 {
            let obs = screen("com.meituan.imeituan", labels: ["第\(i)屏", "\(longChunk)-\(i)"], jpegByte: UInt8(i % 250))
            manager.recordTurn(
                observation: obs,
                assistantActions: [.note(text: "记录\(i)"), .swipe(.up)],
                outcomes: [CompletedStep(action: .note(text: "记录\(i)")), CompletedStep(action: .swipe(.up))]
            )
        }

        XCTAssertFalse(manager.compactedSummary.isEmpty, "Oldest Warm turns compact into Cold summary near budget")
        XCTAssertTrue(manager.compactedSummary.contains("com.meituan.imeituan"))
        XCTAssertGreaterThanOrEqual(manager.turns.count, 4, "Hot window and recent Warm turns stay intact")
        XCTAssertLessThan(manager.turns.count, 26)
        XCTAssertNotNil(manager.turns.last?.jpeg)
        XCTAssertLessThanOrEqual(manager.estimatedTokens(), 16_000)
    }

    func testSameScrollContentToleratesRubberBandBounceButDetectsRealScrollAndTapChanges() {
        let bottom = screen("com.meituan.imeituan", labels: ["瑞幸咖啡 12-20", "喜茶 12-18", "霸王茶姬 12-12", "没有更多订单了"])
        // iOS spring rubber-band overscroll shifts items by 8pt while keeping identical visible content.
        let bounced = screen("com.meituan.imeituan", labels: ["瑞幸咖啡 12-20", "喜茶 12-18", "霸王茶姬 12-12", "没有更多订单了"], yOffset: -8)
        XCTAssertTrue(bottom.sameScrollContent(as: bounced))
        XCTAssertTrue(bottom.sameLabelsWithinBounce(as: bounced))

        // Real scroll introduces new orders.
        let scrolled = screen("com.meituan.imeituan", labels: ["霸王茶姬 12-12", "星巴克 12-08", "奈雪的茶 12-03"])
        XCTAssertFalse(bottom.sameScrollContent(as: scrolled))
        XCTAssertFalse(bottom.sameLabelsWithinBounce(as: scrolled))

        // Calculator tap changes 1 display value out of many keys -> must be detected as changed by bounce check.
        let calcBefore = Screens.calculator
        var calcAfter = Screens.calculator
        calcAfter.elements[0].label = "History (1)"
        XCTAssertFalse(calcBefore.sameLabelsWithinBounce(as: calcAfter))
    }

    func testEndToEndMeituanScrollBottomCarriesMultiTurnContextAndBlocksEndlessDeadSwipes() async {
        let page1 = screen("com.meituan.imeituan", labels: ["瑞幸咖啡 生椰拿铁 12-22", "喜茶 多肉葡萄 12-19"], jpegByte: 1)
        let page2 = screen("com.meituan.imeituan", labels: ["霸王茶姬 伯牙绝弦 12-15", "没有更多订单了"], jpegByte: 2)
        // Rubber-band bounce at the bottom shifts elements slightly without revealing any new order.
        let page2Bounce = screen("com.meituan.imeituan", labels: ["霸王茶姬 伯牙绝弦 12-15", "没有更多订单了"], yOffset: -7, jpegByte: 3)
        let notesApp = screen("com.apple.mobilenotes", labels: ["新建备忘录"], jpegByte: 4)

        let h = Harness(screen: page1) {
            $0.contextTokenBudget = 272_000
            $0.visualWindowFrames = 3
            $0.stuckDetectionThreshold = 2
        }

        final class SwipeCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            func next() -> Int { lock.withLock { n += 1; return n } }
        }
        let swipes = SwipeCounter()
        h.phone.react { action in
            switch action {
            case .swipe(.up):
                let count = swipes.next()
                if count == 1 { return page2 }
                return count % 2 == 0 ? page2Bounce : page2
            case .open(app: "备忘录"):
                return notesApp
            default:
                return nil
            }
        }

        // Turn 1: scroll from page1 -> page2
        h.model.reply(.swipe(.up))
        // Turn 2: swipe up at bottom (bounce) -> marked unchanged (count 1)
        h.model.reply(.swipe(.up))
        // Turn 3: swipe up again at bottom -> marked reached end of scrollable content (count 2 -> blocks 3rd)
        h.model.reply(.swipe(.up))
        // Turn 4: stubborn model tries 3rd dead swipe up -> locally blocked without touching phone!
        h.model.reply(.swipe(.up))
        // Turn 5: model sees block + all earlier orders in multi-turn context, opens Notes & finishes!
        h.model.reply(.open(app: "备忘录"), .say(text: "最近一个月你最常喝瑞幸生椰拿铁和霸王茶姬"), .done(summary: "已记录到备忘录"))

        await h.say("帮我汇总最近美团一个月的订单并记到备忘录")
        await h.backToListening()

        // The 3rd dead swipe up on Turn 4 was locally blocked, so phone only saw 3 physical swipes + 1 open.
        XCTAssertEqual(h.phone.performed.values, [.swipe(.up), .swipe(.up), .swipe(.up), .open(app: "备忘录")])
        XCTAssertFalse(h.statuses.values.contains { $0.phase == .error })

        let requests = h.model.requests.values
        XCTAssertEqual(requests.count, 5)
        // Turn 5 receives multi-turn history retaining Page 1's drinks AND the blocked swipe feedback!
        let finalReq = requests[4]
        XCTAssertEqual(finalReq.conversationTurns.count, 4)
        XCTAssertTrue(finalReq.conversationTurns[0].screenSummary.contains("瑞幸咖啡 生椰拿铁"))
        XCTAssertTrue(finalReq.conversationTurns[1].screenSummary.contains("霸王茶姬 伯牙绝弦"))
        XCTAssertNil(finalReq.conversationTurns[0].jpeg, "Hot window = 3 keeps JPEGs on turns 3 & 4 + current")
        XCTAssertNil(finalReq.conversationTurns[1].jpeg)
        XCTAssertNotNil(finalReq.conversationTurns[2].jpeg)
        XCTAssertNotNil(finalReq.conversationTurns[3].jpeg)
        XCTAssertTrue(finalReq.conversationTurns[3].outcomes.last?.outcome.contains("blocked: reached end of scrollable content") == true)
        XCTAssertEqual(h.statusLines.suffix(2), ["done Done|最近一个月你最常喝瑞幸生椰拿铁和霸王茶姬", "listening Listening"])
    }

    func testFusedTapsAndTypeSubmitAreAllRecordedInAssistantTurnHistory() async {
        let searchScreen = Observation(
            jpeg: Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9]),
            width: 402,
            height: 874,
            elements: [
                ScreenElement(index: 1, kind: "Key", label: "1", x: 10, y: 600, width: 60, height: 48),
                ScreenElement(index: 2, kind: "Key", label: "2", x: 80, y: 600, width: 60, height: 48),
            ],
            appBundleID: "com.apple.calculator",
            keyboardVisible: true
        )
        let h = Harness(screen: searchScreen) {
            $0.contextTokenBudget = 272_000
            $0.visualWindowFrames = 3
        }
        h.model.reply(.tap(element: 1), .tap(element: 2))
        h.model.reply(.type(text: "瑞幸"), .enter)
        h.model.reply(.done(summary: "完成"))

        await h.say("测试合并动作历史")
        await h.backToListening()

        let requests = h.model.requests.values
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[2].conversationTurns.count, 2)
        XCTAssertEqual(requests[2].conversationTurns[0].assistantActions, [.tap(element: 1), .tap(element: 2)])
        XCTAssertEqual(requests[2].conversationTurns[1].assistantActions, [.type(text: "瑞幸"), .enter])
    }
}
