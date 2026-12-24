import XCTest
import StardiveProtocol
@testable import AgentLoop

/// Cross-turn session memory, automatic compression, step-history compression, scroll preservation
/// and memory clearing.
final class SessionMemoryTests: XCTestCase {
    // MARK: - SessionMemory unit tests

    func testDisabledWhenMaxTurnsIsZero() {
        var memory = SessionMemory(maxTurns: 0, maxCharacters: 3200)
        memory.record(.init(instruction: "open Maps", appBundleID: "com.apple.Maps", outcome: "Opened Maps"))
        XCTAssertTrue(memory.isEmpty)
        XCTAssertEqual(memory.render(), [])
    }

    func testRetainsRecentTurnsInRichDetail() {
        var memory = SessionMemory(maxTurns: 12, maxCharacters: 3200, recentDetailLimit: 5)
        memory.record(.init(
            instruction: "find coffee in Maps",
            appBundleID: "com.apple.Maps",
            steps: [
                CompletedStep(action: .open(app: "Maps")),
                CompletedStep(action: .tap(element: 1), target: "Search Maps"),
                CompletedStep(action: .type(text: "coffee")),
                CompletedStep(action: .enter),
                CompletedStep(action: .done(summary: "Searched for coffee")),
            ],
            answer: "Found Blue Bottle nearby",
            outcome: "Searched for coffee"
        ))
        memory.record(.init(
            instruction: "check price on Amazon",
            appBundleID: "com.amazon.Amazon",
            steps: [
                CompletedStep(action: .open(app: "Amazon")),
                CompletedStep(action: .say(text: "Total is $29.99")),
                CompletedStep(action: .done(summary: "Reported price")),
            ],
            answer: "Total is $29.99",
            outcome: "Reported price"
        ))

        let lines = memory.render()
        XCTAssertEqual(lines.count, 2)
        XCTAssertFalse(lines[0].hasPrefix("[Earlier]"))
        XCTAssertTrue(lines[0].contains("find coffee in Maps"))
        XCTAssertTrue(lines[0].contains("com.apple.Maps"))
        XCTAssertTrue(lines[0].contains("open \"Maps\""))
        XCTAssertTrue(lines[0].contains("type \"coffee\""))
        XCTAssertTrue(lines[0].contains("Found Blue Bottle nearby"))
        XCTAssertTrue(lines[0].contains("Searched for coffee"))

        XCTAssertTrue(lines[1].contains("check price on Amazon"))
        XCTAssertTrue(lines[1].contains("Total is $29.99"))
        XCTAssertTrue(lines[1].contains("Reported price"))
    }

    func testAutomaticallyCompressesOlderTurnsBeyondRecentDetailLimit() {
        var memory = SessionMemory(maxTurns: 12, maxCharacters: 3200, recentDetailLimit: 5)

        // Turn 1: lots of repetitive low-level taps plus high-signal open/type/say/done.
        memory.record(.init(
            instruction: "search coffee and read price",
            appBundleID: "com.apple.Maps",
            steps: [
                CompletedStep(action: .open(app: "Maps")),
                CompletedStep(action: .tap(element: 1), target: "NoisyKey1"),
                CompletedStep(action: .tap(element: 2), target: "NoisyKey2"),
                CompletedStep(action: .tap(element: 3), target: "NoisyKey3"),
                CompletedStep(action: .type(text: "blue bottle")),
                CompletedStep(action: .say(text: "Latte is $6")),
                CompletedStep(action: .done(summary: "Checked cafe menu")),
            ],
            answer: "Latte is $6",
            outcome: "Checked cafe menu"
        ))
        // Turn 2: also becomes older once 7 turns exist.
        memory.record(.init(
            instruction: "open Safari and look up weather",
            appBundleID: "com.apple.mobilesafari",
            steps: [
                CompletedStep(action: .open(app: "Safari")),
                CompletedStep(action: .type(text: "Tokyo weather")),
                CompletedStep(action: .done(summary: "Showed 22C sunny")),
            ],
            outcome: "Showed 22C sunny"
        ))
        // Turns 3..7: stay in rich detail.
        for i in 3...7 {
            memory.record(.init(
                instruction: "task \(i)",
                appBundleID: "com.example.app\(i)",
                steps: [CompletedStep(action: .tap(element: 1), target: "Button\(i)")],
                outcome: "Finished \(i)"
            ))
        }

        let lines = memory.render()
        XCTAssertEqual(lines.count, 6, "1 compressed [Earlier] line + 5 rich recent turns")
        let earlier = lines[0]
        XCTAssertTrue(earlier.hasPrefix("[Earlier] "))
        // High-signal info preserved in [Earlier]:
        XCTAssertTrue(earlier.contains("Maps"))
        XCTAssertTrue(earlier.contains("blue bottle"))
        XCTAssertTrue(earlier.contains("Latte is $6"))
        XCTAssertTrue(earlier.contains("Checked cafe menu"))
        XCTAssertTrue(earlier.contains("Safari"))
        XCTAssertTrue(earlier.contains("Tokyo weather"))
        XCTAssertTrue(earlier.contains("Showed 22C sunny"))
        // Low-level tap noise stripped from [Earlier]:
        XCTAssertFalse(earlier.contains("NoisyKey1"))
        XCTAssertFalse(earlier.contains("NoisyKey2"))
        XCTAssertFalse(earlier.contains("NoisyKey3"))

        // Last 5 turns keep rich detail including button taps:
        for (offset, i) in (3...7).enumerated() {
            let line = lines[offset + 1]
            XCTAssertTrue(line.contains("task \(i)"))
            XCTAssertTrue(line.contains("Button\(i)"))
            XCTAssertTrue(line.contains("Finished \(i)"))
        }
    }

    func testAutomaticallyCompressesWhenExceedingMaxCharacters() {
        // Only 4 turns (<= recentDetailLimit of 5), but tight char budget forces compression.
        var memory = SessionMemory(maxTurns: 12, maxCharacters: 320, recentDetailLimit: 5)
        for i in 1...4 {
            memory.record(.init(
                instruction: "perform detailed lookup number \(i) across settings and verify values",
                appBundleID: "com.example.app\(i)",
                steps: [
                    CompletedStep(action: .open(app: "App\(i)")),
                    CompletedStep(action: .tap(element: 1), target: "MenuButton\(i)"),
                    CompletedStep(action: .type(text: "query-\(i)")),
                ],
                answer: "Value \(i) is confirmed",
                outcome: "Completed lookup \(i)"
            ))
        }

        let lines = memory.render()
        let totalChars = lines.joined(separator: "\n").count
        XCTAssertLessThanOrEqual(totalChars, 320, "rendered session memory must stay within maxCharacters")
        XCTAssertTrue(lines.first?.hasPrefix("[Earlier] ") == true, "older turns compressed into [Earlier] when over char budget")
        XCTAssertTrue(lines.last?.contains("lookup number 4") == true || lines.last?.contains("Value 4") == true,
                      "most recent turn remains preserved")
    }

    func testBoundsEntriesByMaxTurnsAndClearsCompletely() {
        var memory = SessionMemory(maxTurns: 3, maxCharacters: 3200, recentDetailLimit: 5)
        for i in 1...6 {
            memory.record(.init(instruction: "turn \(i)", outcome: "done \(i)"))
        }

        XCTAssertEqual(memory.count, 3)
        let rendered = memory.render().joined(separator: "\n")
        XCTAssertFalse(rendered.contains("turn 1"))
        XCTAssertFalse(rendered.contains("turn 3"))
        XCTAssertTrue(rendered.contains("turn 4"))
        XCTAssertTrue(rendered.contains("turn 5"))
        XCTAssertTrue(rendered.contains("turn 6"))

        memory.clear()
        XCTAssertTrue(memory.isEmpty)
        XCTAssertEqual(memory.render(), [])
    }

    func testCompressStepsPreservesMilestonesAndRecentStepsWhileStrippingTapNoise() {
        var steps: [CompletedStep] = [
            CompletedStep(action: .open(app: "Maps")),
            CompletedStep(action: .type(text: "ramen")),
            CompletedStep(action: .swipe(.up)),
            CompletedStep(action: .swipe(.up)),
            CompletedStep(action: .swipe(.up)),
        ]
        for i in 1...12 {
            steps.append(CompletedStep(action: .tap(element: i), target: "Item \(i)"))
        }
        steps.append(CompletedStep(action: .tap(element: 99), target: "Broken", outcome: "failed: missing"))
        steps.append(CompletedStep(action: .tap(element: 5), target: "FinalRow"))
        steps.append(CompletedStep(action: .say(text: "Found Ichiran")))

        let compressed = SessionMemory.compressSteps(steps, limit: 10)
        XCTAssertLessThanOrEqual(compressed.count, 10)
        // High-signal earlier milestones preserved:
        XCTAssertTrue(compressed.contains(CompletedStep(action: .open(app: "Maps"))))
        XCTAssertTrue(compressed.contains(CompletedStep(action: .type(text: "ramen"))))
        // Most recent steps preserved verbatim in order:
        XCTAssertEqual(compressed.suffix(3), Array(steps.suffix(3)))
    }

    func testCompressTaskHistoryEmitsRollingSummaryAndCompactInstructionHistoryBoundsLength() {
        var steps: [CompletedStep] = [
            CompletedStep(action: .open(app: "美团")),
            CompletedStep(action: .type(text: "麻辣烫")),
        ]
        for i in 1...25 {
            steps.append(CompletedStep(action: .tap(element: i), target: "菜品\(i)"))
        }
        let (summary, kept) = SessionMemory.compressTaskHistory(steps, limit: 16)
        XCTAssertEqual(kept.count, 16)
        XCTAssertNotNil(summary)
        XCTAssertTrue(summary?.contains("11 earlier steps") == true)
        XCTAssertTrue(summary?.contains("美团") == true)
        XCTAssertTrue(summary?.contains("麻辣烫") == true)

        // Instruction compression keeps original goal + newest corrections bounded.
        let manyLines = (["最初任务：帮我打开美团点一份微辣麻辣烫"] + (1...20).map { "第 \($0) 次语音纠正：再帮我加一份配菜和饮料确认一下价格与配送费" })
            .joined(separator: "\n")
        let compacted = SessionMemory.compactInstructionHistory(manyLines, maxCharacters: 260)
        XCTAssertLessThanOrEqual(compacted.count, 260)
        XCTAssertTrue(compacted.hasPrefix("最初任务：帮我打开美团点一份微辣麻辣烫"))
        XCTAssertTrue(compacted.contains("steering updates compressed"))
        XCTAssertTrue(compacted.contains("第 20 次语音纠正"))
    }

    // MARK: - AgentLoop integration tests

    func testSessionMemorySurvivesBeyondCorrectionWindowAndIncludesSayAndErrors() async {
        let h = Harness { config in
            config.correctionWindow = 5
            config.sessionMemoryMaxTurns = 12
            config.sessionMemoryMaxChars = 3200
        }
        h.phone.react { $0 == .open(app: "Maps") ? Screens.maps : nil }
        h.model.reply(.open(app: "Maps"), .say(text: "Blue Bottle is 5 min away"), .done(summary: "Found cafe"))
        h.model.reply(steps: [.fail("Temporary timeout")])
        h.model.reply(.done(summary: "Used session memory"))

        await h.say("find Blue Bottle in Maps")
        await h.backToListening()

        // Advance well past correctionWindow (5s -> 120s): fresh task, empty history, but rich sessionMemory!
        h.clock.advance(by: 120)
        await h.say("call them")
        await h.backToListening(2)

        h.clock.advance(by: 120)
        await h.say("try messaging them instead")
        await h.backToListening(3)

        let requests = h.model.requests.values
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[0].sessionMemory, [])

        // Request 2 sees Turn 1 in sessionMemory despite empty history beyond correctionWindow:
        XCTAssertEqual(requests[1].history, [])
        XCTAssertEqual(requests[1].sessionMemory.count, 1)
        XCTAssertTrue(requests[1].sessionMemory[0].contains("find Blue Bottle in Maps"))
        XCTAssertTrue(requests[1].sessionMemory[0].contains("Blue Bottle is 5 min away"))

        // Request 3 sees BOTH Turn 1 (done) and Turn 2 (error):
        XCTAssertEqual(requests[2].history, [])
        XCTAssertEqual(requests[2].sessionMemory.count, 2)
        XCTAssertTrue(requests[2].sessionMemory[1].contains("call them"))
        XCTAssertTrue(requests[2].sessionMemory[1].contains("Temporary timeout"))
    }

    func testSessionMemoryAndAssignmentSurviveScrollWhenPreservesMemoryOnScrollIsTrue() async {
        let h = Harness(screen: Screens.maps) { config in
            config.correctionWindow = 60
            config.preservesMemoryOnScroll = true
            config.sessionMemoryMaxTurns = 12
        }
        h.model.reply(.tap(element: 1), .type(text: "sushi"), .enter, .done(summary: "Searched sushi"))
        h.model.reply(.done(summary: "Picked second place"))

        await h.say("search sushi")
        await h.backToListening()

        await h.say("scroll down")
        await h.backToListening(2)
        await h.say("scroll up")
        await h.backToListening(3)

        await h.say("open the second one")
        await h.backToListening(4)

        XCTAssertEqual(h.phone.performed.values, [
            .tap(element: 1), .type(text: "sushi"), .enter, .swipe(.up), .swipe(.down),
        ])
        let secondRequest = h.model.requests.values[1]
        XCTAssertEqual(secondRequest.instruction, "search sushi\nopen the second one",
                       "assignment survives scroll when preservesMemoryOnScroll is true")
        XCTAssertFalse(secondRequest.history.isEmpty, "history survives scroll when preservesMemoryOnScroll is true")
        XCTAssertEqual(secondRequest.sessionMemory.count, 1, "sessionMemory survives scroll")
        XCTAssertTrue(secondRequest.sessionMemory[0].contains("sushi"))
    }

    func testClearMemoryMethodResetsSessionMemoryAndAssignment() async {
        let h = Harness { config in
            config.correctionWindow = 60
            config.sessionMemoryMaxTurns = 12
        }
        h.model.reply(.open(app: "Maps"), .done(summary: "Opened Maps"))
        h.model.reply(.done(summary: "Fresh start"))

        await h.say("open Maps")
        await h.backToListening()

        await h.loop.clearMemory()
        await h.backToListening(2)

        await h.say("what is on screen")
        await h.backToListening(3)

        let secondRequest = h.model.requests.values[1]
        XCTAssertEqual(secondRequest.instruction, "what is on screen")
        XCTAssertEqual(secondRequest.history, [])
        XCTAssertEqual(secondRequest.sessionMemory, [])
        XCTAssertTrue(h.statusLines.contains("done Memory Cleared"))
    }

    func testClearMemoryVoiceCommandResetsMemoryWithoutReachingModel() async {
        for phrase in ["清除记忆", "clear memory"] {
            let h = Harness { config in
                config.correctionWindow = 60
                config.sessionMemoryMaxTurns = 12
            }
            h.model.reply(.open(app: "Maps"), .done(summary: "Opened Maps"))
            h.model.reply(.done(summary: "Fresh"))

            await h.say("open Maps")
            await h.backToListening()

            await h.say(phrase)
            await h.backToListening(2)

            await h.say("open Safari")
            await h.backToListening(3)

            XCTAssertEqual(h.model.requests.count, 2, "\(phrase) must not reach the model")
            XCTAssertEqual(h.model.requests.values[1].instruction, "open Safari")
            XCTAssertEqual(h.model.requests.values[1].history, [])
            XCTAssertEqual(h.model.requests.values[1].sessionMemory, [])
            XCTAssertTrue(h.statusLines.contains("done Memory Cleared|\(phrase)"))
        }
    }

    func testLongMultiTurnSessionAutomaticallyCompressesInAgentLoop() async {
        let h = Harness { config in
            config.correctionWindow = 5
            config.sessionMemoryMaxTurns = 12
            config.sessionMemoryMaxChars = 600
        }
        for i in 1...8 {
            h.model.reply(.open(app: "App\(i)"))
            h.model.reply(.type(text: "query\(i)"), .done(summary: "Done \(i)"))
        }

        for i in 1...8 {
            await h.say("do task \(i)")
            await h.backToListening(i)
            h.clock.advance(by: 10)
        }

        let lastRequest = h.model.requests.values.last
        XCTAssertNotNil(lastRequest)
        let lastMemory = lastRequest?.sessionMemory ?? []
        XCTAssertFalse(lastMemory.isEmpty)
        XCTAssertTrue(lastMemory[0].hasPrefix("[Earlier] "), "7 prior turns exceed recentDetailLimit=5 and trigger [Earlier] compression")
        XCTAssertLessThanOrEqual(lastMemory.joined(separator: "\n").count, 600)
        XCTAssertTrue(lastMemory.joined(separator: "\n").contains("App7"))
        XCTAssertTrue(lastMemory.joined(separator: "\n").contains("query7"))
    }

    func testClearMemoryDuringActiveTurnPreventsStaleTurnFromPollutingMemory() async {
        let h = Harness(screen: Screens.calculator) { config in
            config.interruptsOnSpeech = false
            config.sessionMemoryMaxTurns = 12
        }
        let gate = Gate()
        h.phone.holdPerforms(at: gate)
        h.model.reply(.tap(element: 2), .done(summary: "Pressed 7"))
        h.model.reply(.done(summary: "Fresh after clear"))

        await h.say("press seven")
        await eventually("tap in flight") { h.phone.started.values == [.tap(element: 2)] }

        await h.loop.clearMemory()
        gate.open()
        await h.backToListening()

        await h.say("new task after clear")
        await h.backToListening(2)

        let secondRequest = h.model.requests.values[1]
        XCTAssertEqual(secondRequest.instruction, "new task after clear")
        XCTAssertEqual(secondRequest.history, [])
        XCTAssertEqual(secondRequest.sessionMemory, [])
    }
}
