import Foundation
import StardiveProtocol

/// Turns utterances into actions on the phone.
///
/// A loop is one long-lived session. Every utterance is an instruction or a correction; there
/// is no filter for speech meant for someone else.
///
/// **Turns.** A turn looks at the screen (with an image), asks the model for actions and
/// performs them as they stream in, each against the look the model saw. If the reply ends
/// without `done`, or the rest of a batch can no longer be trusted (see `ScreenTrust`), the
/// loop waits for the screen to settle, looks again and asks again with the steps completed so
/// far. A turn ends at `done`, a step limit, an error or an interruption. A turn that starts
/// within a moment of an action nobody waited out (the turn it interrupted was mid-batch, or a
/// local command just ran) also waits for the screen to settle before its first look.
///
/// **Starting while the user is still speaking.** With `AgentLoopConfig.startsWhileSpeaking`, a
/// turn starts from the partial transcript as soon as it has two words, and the model is told
/// the sentence is unfinished. Steps that cannot depend on the rest of the sentence run at
/// once: opening an app, tapping a control. Everything else is held until the sentence ends:
/// typing, `enter`, `say`, `done`, non-keypad coordinates, taps in X, anything risky,
/// and any step aimed at the name the transcript
/// ends in, since "open Google" may become "open Google Translate". If the sentence then ends
/// with the words the model was asked with, the held steps run; if the user said more, or the
/// recogniser revised what it heard, the model is asked again with the newer words and the
/// steps already performed. So when the user stops speaking, the app they named is usually
/// open already and the answer for the whole sentence is often already streaming. A `wait` in
/// such a reply is the model saying nothing is certain yet and is never carried out. Until
/// something is done on the phone, the model is asked again from the look it already has, for
/// up to `AgentLoopConfig.earlyLookLifetime`, rather than from a new one each time.
///
/// **Taps sent together.** The lines of a reply arrive within milliseconds of each other, and
/// the phone takes far longer over a tap. So when a tap is about to be performed, the taps that
/// follow it in the reply and have already arrived (or arrive within
/// `AgentLoopConfig.tapGatherPause` while the screen is still trusted) go to the phone in the
/// same request, up to `AgentLoopConfig.maxTapsTogether`. Only taps that would have been
/// performed one by one anyway are joined: each permitted by `ScreenTrust` after the ones before
/// it, aimed at something on the list, not risky, and not held for the end of the sentence. A
/// whole calculation costs about one tap's time. They cannot be interrupted part-way.
///
/// **Interruptions and corrections.** New speech always interrupts: the model request in
/// flight is cancelled and no queued action runs. Whether the utterance then corrects the
/// current task or starts a fresh one follows one rule:
///
/// - While a task is running, or within `AgentLoopConfig.correctionWindow` seconds of it ending
///   (done, error or step limit), the utterance is a correction. The next turn's instruction is
///   the earlier instruction with the utterance appended on a new line, and the steps already
///   performed stay in the history, so "open Maps" then "no wait, Safari" works even when Maps
///   finished opening first, and "try again" after an error means something.
/// - Otherwise the utterance starts a fresh task with an empty history. That includes any
///   utterance after the user dismissed the task with a stop command, `stop()`, the Cancel
///   button, or a "go home" or "scroll" command: a dismissed task is never corrected.
///
/// **Local commands** ("stop", "cancel", "never mind", "go home", "home", "scroll down",
/// "scroll up"; see `LocalCommand`) never reach the model. Each halts the current task and any
/// countdown first; the navigation ones then act on the phone.
///
/// **Risky actions.** Before an action the model announced with `confirm`, or that `RiskGate`
/// flags, the loop counts down `confirmationSeconds` with a `.confirming` status once per
/// second. The Cancel button, a stop command, a new utterance, or the first partial transcript
/// of new speech cancels the countdown, and the action is never performed.
///
/// **Status.** `statuses` starts with "Listening" and never repeats a status twice in a row.
/// While acting, `detail` is the utterance being worked on. A `say` shows its text, and if a
/// task said something, "Done" keeps that answer as its detail in place of the model's summary,
/// so an answer is not replaced the instant it appears.
public actor AgentLoop {
    /// What the Dynamic Island should show. Read by one consumer.
    public nonisolated let statuses: AsyncStream<AgentStatus>
    /// One value per task, when it ends. Read by one consumer.
    public nonisolated let metrics: AsyncStream<TaskMetrics>

    private let phone: any PhoneControl
    private let model: any ActionModel
    private let config: AgentLoopConfig
    private let clock: any AgentClock
    private let statusOutput: AsyncStream<AgentStatus>.Continuation
    private let metricsOutput: AsyncStream<TaskMetrics>.Continuation

    private var lastStatus = AgentStatus.listening
    private var assignment: Assignment?
    private var assignmentCount = 0
    private var sessionMemory: SessionMemory
    private var memoryEpoch = 0
    /// The turn, local command or pause in progress. Each waits for the one it replaced to
    /// unwind before it starts, so two never use the phone at once.
    private var work: Task<Void, Never>?
    /// Pieces of work started and not yet finished, the cancelled ones still unwinding included.
    private var unfinishedWork = 0
    private var isCountingDown = false
    private var isAwaitingManualApproval = false
    private var approvalWaiter: CheckedContinuation<Bool, Never>?
    private var isWaitingForHelp = false
    private var helpWaiter: CheckedContinuation<Bool, Never>?
    /// The turn that has the phone, or is queued for it, and the assignment it works on.
    private var activeTurn: (serial: Int, assignmentID: Int)?
    private var turnCount = 0
    /// Resumed when the user says more or finishes the sentence; see `nextSpeech()`.
    private var speechWaiter: CheckedContinuation<Void, Never>?
    /// Counts partials and utterances, so a waiter can tell that one arrived before it suspended.
    private var speechCount = 0
    private var glance: Glance?
    private var isGlancing = false
    /// When the loop last acted on the phone without waiting for the screen to settle
    /// afterwards; nil once it has waited.
    private var unsettledSince: Date?
    /// Whether the last thing performed was `open`, which returns only once the app is in front
    /// and its first screen is drawn (see `PhoneControl`): there is nothing left to wait out.
    private var lastTouchDrewItsScreen = false

    /// How long after an action the screen may still be moving. A turn that starts this soon
    /// after an action nobody waited out (an interrupted batch, a batch that ended in `done`, a
    /// local command) settles before it looks.
    private static let unsettledWindow: TimeInterval = 1.5

    public init(
        phone: any PhoneControl,
        model: any ActionModel,
        config: AgentLoopConfig = .init(),
        clock: any AgentClock = SystemClock()
    ) {
        self.phone = phone
        self.model = model
        self.config = config
        self.clock = clock
        self.sessionMemory = SessionMemory(
            maxTurns: config.sessionMemoryMaxTurns,
            maxCharacters: config.sessionMemoryMaxChars
        )
        (statuses, statusOutput) = AsyncStream.makeStream()
        (metrics, metricsOutput) = AsyncStream.makeStream()
        statusOutput.yield(.listening)
    }

    deinit {
        statusOutput.finish()
        metricsOutput.finish()
    }

    // MARK: - What the app calls

    /// Acts on a finished utterance: a local command runs at once, anything else interrupts the
    /// running task and starts a turn. Returns immediately; the work runs in a task the loop owns.
    public func handle(utterance: String) {
        let heard = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty else { return }
        if let command = LocalCommand(utterance: heard) {
            run(command, heard: heard)
            return
        }

        let now = clock.now()
        if var current = assignment, !current.isSpoken, activeTurn?.assignmentID == current.id {
            // A turn is already working from this sentence's partial transcript. It carries on
            // with the finished sentence; nothing is restarted.
            current.spoken = heard
            current.isSpoken = true
            current.spokenAt = now
            assignment = current
            speechMoved()
            return
        }
        // Smart live steering: ignore short fillers/noise while active, but immediately cancel
        // stale in-flight work and steer onto any real user utterance while preserving full context.
        if config.steersImmediatelyOnSpeech, !isCountingDown, !isAwaitingManualApproval, let active = activeTurn,
           let current = assignment, current.id == active.assignmentID {
            guard !Transcript.isActiveTaskFiller(heard) else { return }
            begin(heard, isSpoken: true, at: now)
            return
        }
        // In parallel non-interrupting mode, do not cancel an active turn or in-flight model call
        // (except during a risky action confirmation, which still cancels for safety). Drop short
        // filler noise and deliver real utterances to the model on its next decision.
        if !config.interruptsOnSpeech, !isCountingDown, !isAwaitingManualApproval, let active = activeTurn,
           var current = assignment, current.id == active.assignmentID {
            guard !Transcript.isActiveTaskFiller(heard) else { return }
            current.pendingUserMessages.append(heard)
            assignment = current
            return
        }
        begin(heard, isSpoken: true, at: now)
    }

    /// Starts a turn on `heard`: a correction of the current task while it accepts one,
    /// otherwise a fresh task. `isSpoken` is false when `heard` is the transcript so far of a
    /// sentence the user is still speaking.
    private func begin(_ heard: String, isSpoken: Bool, at now: Date) {
        if var corrected = assignment, corrected.acceptsCorrection(at: now, window: config.correctionWindow) {
            // A sentence whose turn died before it ended is replaced, not kept as an instruction line.
            if corrected.isSpoken {
                corrected.earlier = SessionMemory.compactInstructionHistory(corrected.instruction)
            }
            corrected.spoken = heard
            corrected.isSpoken = isSpoken
            corrected.spokenAt = isSpoken ? now : nil
            corrected.endedAt = nil
            corrected.pendingUserMessages.removeAll()
            if Self.explicitlyRequestsScripting(heard) {
                corrected.scriptGuideLoaded = true
            }
            assignment = corrected
        } else {
            assignmentCount += 1
            assignment = Assignment(
                id: assignmentCount,
                spoken: heard,
                isSpoken: isSpoken,
                spokenAt: isSpoken ? now : nil,
                scriptGuideLoaded: Self.explicitlyRequestsScripting(heard),
                contextManager: ActionContextManager(
                    tokenBudget: config.contextTokenBudget,
                    maxVisualFrames: config.visualWindowFrames
                )
            )
        }
        guard let assignment else { return }

        turnCount += 1
        activeTurn = (turnCount, assignment.id)
        let turn = Turn(
            serial: turnCount,
            assignmentID: assignment.id,
            heard: heard,
            startedAt: now,
            spokenAt: assignment.spokenAt,
            memoryEpoch: memoryEpoch,
            historyStartIndex: assignment.recordedHistoryCount,
            metrics: TaskMetrics(instruction: assignment.instruction, utteranceReceivedAt: now)
        )
        emit(.thinking(about: heard))
        startWork { await self.run(turn) }
    }

    /// Call with each partial transcript while the user is speaking.
    ///
    /// With `startsWhileSpeaking`, a partial of two or more words that is not a local command
    /// starts a turn (see "Starting while the user is still speaking" above), and later
    /// partials of the same sentence feed that turn. Otherwise, when the loop is idle it looks
    /// at the screen (it never acts), at most once per `glanceFreshness`, and the turn started
    /// next reuses the look if it is still that fresh, saving one observation. During a countdown, the first partial cancels the
    /// risky action, because the finished utterance would arrive too late to stop it; the task
    /// stays open to correction by that utterance.
    public func handle(partial: String) {
        let heard = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty else { return }
        if isCountingDown {
            isCountingDown = false
            activeTurn = nil
            work?.cancel()
            speechMoved()
            assignment?.endedAt = clock.now()
            emit(.listening)
            return
        }
        if isAwaitingManualApproval {
            return
        }
        // Smart live steering: an urgent correction cue on a partial ("不对", "别点", "等等", "stop", "wait")
        // immediately freezes stale in-flight actions while keeping the assignment open for the full sentence.
        if config.steersImmediatelyOnSpeech, activeTurn != nil, assignment?.isSpoken != false {
            if Transcript.isUrgentCorrectionCue(heard) {
                activeTurn = nil
                work?.cancel()
                speechMoved()
                assignment?.endedAt = clock.now()
                emit(.listening)
            }
            return
        }
        // In parallel non-interrupting mode, partials never interrupt an in-flight background turn.
        if !config.interruptsOnSpeech, activeTurn != nil, assignment?.isSpoken != false {
            return
        }
        let now = clock.now()
        if config.startsWhileSpeaking, var current = assignment, !current.isSpoken, activeTurn?.assignmentID == current.id {
            guard current.spoken != heard else { return }
            current.spoken = heard
            assignment = current
            speechMoved()
            return
        }
        guard LocalCommand(utterance: heard) == nil else { return }
        if config.startsWhileSpeaking, Transcript.hasEnoughForEarlyStart(heard) {
            begin(heard, isSpoken: false, at: now)
            return
        }
        let hasFreshGlance = glance.map { now.timeIntervalSince($0.startedAt) < config.glanceFreshness } ?? false
        guard unfinishedWork == 0, !isGlancing, !hasFreshGlance else { return }
        isGlancing = true
        glance = Glance(startedAt: now, look: Task { try await self.takeGlance() })
    }

    /// Approves the high-risk action currently paused in `.manualApproval` mode so it executes immediately.
    public func approvePendingConfirmation() {
        guard isAwaitingManualApproval else { return }
        isAwaitingManualApproval = false
        let waiter = approvalWaiter
        approvalWaiter = nil
        waiter?.resume(returning: true)
    }

    /// Cancels a pending countdown or manual approval before a risky action, which is then never
    /// performed, and ends the task. Does nothing when no confirmation is pending.
    public func cancelPendingConfirmation() {
        guard isCountingDown || isAwaitingManualApproval else { return }
        dismiss(showing: .halted("Cancelled", detail: lastStatus.detail))
    }

    /// Resumes a turn paused by `need_help`, keeping its active plan and working scratchpad intact.
    public func resumeFromHelp() {
        guard isWaitingForHelp else { return }
        isWaitingForHelp = false
        let waiter = helpWaiter
        helpWaiter = nil
        waiter?.resume(returning: true)
    }

    /// Runs a saved local skill directly via `ScriptEngine` with zero cloud-model latency.
    /// If the skill cannot parse, fails, gets stuck, or hits a limit, smoothly falls back to
    /// the standard AI agent loop with progress and scratchpad notes preserved.
    public func runSkill(name: String, script: String, fallbackInstruction: String) {
        let trimmed = fallbackInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedInstruction = trimmed.isEmpty ? name : trimmed
        guard let statements = try? ScriptEngine.parse(script) else {
            handle(utterance: resolvedInstruction)
            return
        }
        let now = clock.now()
        assignmentCount += 1
        let newAssignment = Assignment(
            id: assignmentCount,
            spoken: resolvedInstruction,
            isSpoken: true,
            spokenAt: now,
            contextManager: ActionContextManager(
                tokenBudget: config.contextTokenBudget,
                maxVisualFrames: config.visualWindowFrames
            )
        )
        assignment = newAssignment
        turnCount += 1
        activeTurn = (turnCount, newAssignment.id)
        let turn = Turn(
            serial: turnCount,
            assignmentID: newAssignment.id,
            heard: resolvedInstruction,
            startedAt: now,
            spokenAt: now,
            memoryEpoch: memoryEpoch,
            historyStartIndex: 0,
            metrics: TaskMetrics(instruction: newAssignment.instruction, utteranceReceivedAt: now)
        )
        let execution = SkillExecution(name: name, source: script, statements: statements)
        emit(.acting(.runScript(script), detail: "技能：\(name)"))
        startWork { await self.run(turn, skill: execution) }
    }

    /// Halts the current task and any countdown. The loop stays ready for the next utterance.
    public func stop() {
        dismiss(showing: .halted("Stopped", detail: ""))
    }

    /// Clears all cross-turn session memory and resets the active task assignment.
    public func clearMemory() {
        memoryEpoch += 1
        sessionMemory.clear()
        dismiss(showing: .halted("Memory Cleared", detail: ""))
    }

    // MARK: - Work

    /// Cancels the work in progress and queues `body` to run once that work has unwound.
    private func startWork(_ body: @escaping @Sendable () async -> Void) {
        let previous = work
        previous?.cancel()
        speechMoved()
        cancelHelpWaiter()
        cancelApprovalWaiter()
        isCountingDown = false
        unfinishedWork += 1
        work = Task {
            await previous?.value
            await body()
            self.unfinishedWork -= 1
        }
    }

    private func cancelHelpWaiter() {
        isWaitingForHelp = false
        let waiter = helpWaiter
        helpWaiter = nil
        waiter?.resume(returning: false)
    }

    private func cancelApprovalWaiter() {
        isAwaitingManualApproval = false
        let waiter = approvalWaiter
        approvalWaiter = nil
        waiter?.resume(returning: false)
    }

    /// Ends the task for good (it will not be corrected), shows `status`, then returns to listening.
    private func dismiss(showing status: AgentStatus) {
        assignment = nil
        activeTurn = nil
        emit(status)
        startWork { await self.returnToListening() }
    }

    private func returnToListening() async {
        try? await clock.sleep(seconds: config.outcomePause)
        guard !Task.isCancelled else { return }
        emit(.listening)
    }

    private func emit(_ status: AgentStatus) {
        guard status != lastStatus else { return }
        lastStatus = status
        statusOutput.yield(status)
    }

    // MARK: - Local commands

    private func run(_ command: LocalCommand, heard: String) {
        switch command {
        case .stop:
            dismiss(showing: .halted("Stopped", detail: heard))
        case .clearMemory:
            memoryEpoch += 1
            sessionMemory.clear()
            dismiss(showing: .halted("Memory Cleared", detail: heard))
        case .home:
            runOnPhone(.home, heard: heard, preserveMemory: false)
        case .scrollDown:
            // Content further down comes into view when the finger moves up.
            runOnPhone(.swipe(.up), heard: heard, preserveMemory: config.preservesMemoryOnScroll)
        case .scrollUp:
            runOnPhone(.swipe(.down), heard: heard, preserveMemory: config.preservesMemoryOnScroll)
        }
    }

    /// Halts the current task, then performs one action the user asked for directly.
    private func runOnPhone(_ action: Action, heard: String, preserveMemory: Bool = false) {
        if preserveMemory {
            let now = clock.now()
            if activeTurn != nil || assignment?.acceptsCorrection(at: now, window: config.correctionWindow) == true {
                assignment?.endedAt = now
            }
            assignment?.pendingUserMessages.removeAll()
        } else {
            assignment = nil
        }
        activeTurn = nil
        emit(.acting(action, detail: heard))
        startWork {
            await self.performLocal(action)
        }
    }

    private func performLocal(_ action: Action) async {
        do {
            // A look still in flight is waited out, so the phone is never asked two things at
            // once, and dropped: it shows the screen before this action.
            _ = await collectGlance()
            try Task.checkCancellation()
            // Home and vertical paging use neither coordinates nor elements.
            let observation = Observation(jpeg: nil, width: 0, height: 0, elements: [])
            // Cancellation of the request doesn't undo a gesture that reached the phone.
            defer { unsettledSince = clock.now() }
            try await onPhone { try await self.phone.perform(action, decidedFrom: observation) }
            emit(.listening)
        } catch {
            guard !Task.isCancelled, let failure = error as? TaskFailure else { return }
            emit(.failed(failure))
            await returnToListening()
        }
    }

    // MARK: - Turns

    /// Runs one turn to its end, reports its outcome and metrics, then returns to listening.
    private func run(_ start: Turn, skill: SkillExecution? = nil) async {
        var turn = start
        do {
            try Task.checkCancellation()
            if let skill {
                try await pursueSkill(skill, turn: &turn)
            } else {
                try await pursue(&turn)
            }
            turn.metrics.outcome = .done
        } catch {
            if turn.isDone {
                turn.metrics.outcome = .done
            } else if Task.isCancelled {
                turn.metrics.outcome = .interrupted
            } else {
                let failure = error as? TaskFailure ?? .model(TaskFailure.describe(error))
                end(turn.assignmentID)
                emit(.failed(failure))
                turn.metrics.outcome = .failed(failure.detail)
            }
        }
        if !Task.isCancelled { noteSentenceEnd(in: &turn) }
        let finishedForMemory: Bool
        switch turn.metrics.outcome {
        case .done, .failed: finishedForMemory = true
        case .interrupted: finishedForMemory = false
        }
        if finishedForMemory, config.sessionMemoryMaxTurns > 0, turn.memoryEpoch == memoryEpoch {
            recordSessionMemory(for: turn)
        }
        if activeTurn?.serial == turn.serial {
            if turn.startedAt != turn.spokenAt, let assignment { turn.metrics.instruction = assignment.instruction }
            activeTurn = nil
        }
        // Times are counted from the end of the sentence, or from the start of a turn whose
        // sentence never ended, so work done while the user was speaking shows as negative.
        let reference = turn.spokenAt ?? turn.startedAt
        turn.metrics.utteranceReceivedAt = reference
        turn.metrics.startedEarlyBy = max(0, reference.timeIntervalSince(turn.startedAt))
        turn.metrics.firstActionEmittedAfter = turn.firstEmittedAt?.timeIntervalSince(reference)
        turn.metrics.firstActionPerformedAfter = turn.firstPerformedAt?.timeIntervalSince(reference)
        turn.metrics.totalTime = clock.now().timeIntervalSince(reference)
        metricsOutput.yield(turn.metrics)
        guard !Task.isCancelled else { return }
        if let followUp = consumePendingMessages(for: turn.assignmentID) {
            startFollowUpTurn(followUp, at: clock.now())
            return
        }
        await returnToListening()
    }

    private func pursueSkill(_ skill: SkillExecution, turn: inout Turn) async throws {
        let initialObservation = try await firstLook()
        if !initialObservation.appBundleID.isEmpty { turn.lastAppBundleID = initialObservation.appBundleID }
        emit(.acting(.runScript(skill.source), detail: "技能：\(skill.name)"))

        var scriptLimits = ScriptEngine.Limits()
        if config.maxActions > 0 {
            scriptLimits.maxTotalSteps = min(scriptLimits.maxTotalSteps, config.maxActions)
        }
        let resolvedLimits = scriptLimits
        let scriptResult = try await onPhone {
            try await ScriptEngine.execute(
                skill.statements,
                phone: self.phone,
                clock: self.clock,
                initialObservation: initialObservation,
                limits: resolvedLimits
            )
        }

        for note in scriptResult.collectedNotes {
            assignment?.appendNote(note)
        }
        for step in scriptResult.completedSteps {
            record(step, for: turn.assignmentID)
        }
        turn.metrics.actions += scriptResult.stepsExecuted
        if scriptResult.stepsExecuted > 0 {
            if turn.firstPerformedAt == nil { turn.firstPerformedAt = clock.now() }
            unsettledSince = clock.now()
            lastTouchDrewItsScreen = false
        }
        if !scriptResult.lastObservation.appBundleID.isEmpty {
            turn.lastAppBundleID = scriptResult.lastObservation.appBundleID
        }

        switch scriptResult.outcome {
        case .completed:
            turn.lastSuccessfulScript = skill.source
            turn.metrics.reusableScript = skill.source
            let summary = "已完成技能：\(skill.name)"
            record(CompletedStep(action: .done(summary: summary)), for: turn.assignmentID)
            end(turn.assignmentID)
            turn.doneSummary = summary
            turn.isDone = true
            emit(.done(summary))

        case .interruptedByRisk(let risk, let pendingAction, let originalAction, let targetLabel, let riskObs):
            try await confirmRisk(risk)
            emit(.acting(originalAction, detail: "技能：\(skill.name)"))
            let performed: Bool
            if case .tap = pendingAction {
                performed = try await performTapText(pendingAction, originalAction: originalAction, originalLabel: targetLabel, decidedFrom: riskObs, turn: &turn)
            } else {
                performed = try await perform([pendingAction], decidedFrom: riskObs, turn: &turn)
            }
            turn.forceScreenshotNextLook = true
            if performed {
                turn.pendingRecoveryHint = "saved skill '\(skill.name)' paused for risk confirmation on '\(targetLabel)', which was confirmed and executed; inspect the screen to verify completion or finish remaining steps"
            }
            try await pursue(&turn)

        case .abortedStuck(let reason), .abortedLimit(let reason), .failed(let reason):
            record(CompletedStep(action: .runScript(skill.source), outcome: "skill fallback: \(reason)"), for: turn.assignmentID)
            assignment?.scriptGuideLoaded = true
            turn.forceScreenshotNextLook = true
            turn.pendingRecoveryHint = "saved skill '\(skill.name)' stopped (\(reason)); inspect screenshot and complete the user's request from here"
            try await pursue(&turn)
        }
    }

    /// Looks, asks and acts until the model says `done`. Throws `TaskFailure` for a failure and
    /// `CancellationError` when the turn was interrupted.
    private func pursue(_ turn: inout Turn) async throws {
        var observation = try await firstLook()
        if !observation.appBundleID.isEmpty { turn.lastAppBundleID = observation.appBundleID }
        var lookedAt = clock.now()
        while true {
            emit(.thinking(about: pendingOrHeard(in: turn)))
            let before = observation
            let performed = turn.metrics.actions
            let historyStart = assignment?.id == turn.assignmentID ? (assignment?.history.count ?? 0) : 0
            turn.lastBatchHadNonKeyMutation = false
            turn.lastBatchWasSwipe = false
            turn.lastBatchEmittedActions = []
            turn.lastBatchDeliveredMessage = ""
            turn.lastBatchRequestObservation = before
            let end = try await runBatch(decidedFrom: observation, turn: &turn)
            if case .done = end {
                recordManagedContextTurn(
                    observation: turn.lastBatchRequestObservation ?? before,
                    historyStart: historyStart,
                    turn: turn
                )
                return
            }
            // Checked before settling and looking, which would only delay the error. Calls
            // made while the user was speaking are bounded by the speech itself.
            if config.maxModelCalls > 0, turn.metrics.modelCalls - turn.metrics.earlyModelCalls >= config.maxModelCalls {
                throw TaskFailure.limit("Stopped after \(config.maxModelCalls) model calls without finishing")
            }
            switch end {
            case .done:
                return
            case .reconsider(let checked):
                observation = checked
            case .askAgain where clock.now().timeIntervalSince(lookedAt) <= config.earlyLookLifetime:
                continue
            case .askAgain, .lookAgain(afterTouching: false):
                observation = try await observeScreen(forceScreenshot: turn.forceScreenshotNextLook)
            case .lookAgain(afterTouching: true) where lastTouchDrewItsScreen:
                observation = try await observeAfterLaunch(forceScreenshot: turn.forceScreenshotNextLook)
                unsettledSince = nil
            case .lookAgain(afterTouching: true):
                observation = try await settledLook(after: before, forceScreenshot: turn.forceScreenshotNextLook)
            }
            if !observation.appBundleID.isEmpty { turn.lastAppBundleID = observation.appBundleID }
            let screenUnchanged = before.sameControls(as: observation)
                || (turn.lastBatchWasSwipe && before.sameScrollContent(as: observation))
            if turn.metrics.actions > performed {
                noteActionResult(before: before, after: observation, turn: &turn)
                if screenUnchanged, turn.lastBatchHadNonKeyMutation {
                    turn.unchangedScreenStreak += 1
                    if config.stuckDetectionThreshold > 0, turn.unchangedScreenStreak >= config.stuckDetectionThreshold {
                        turn.forceScreenshotNextLook = true
                        if turn.lastBatchWasSwipe {
                            turn.pendingRecoveryHint = "last \(turn.unchangedScreenStreak) actions did not change the screen (end of scrollable list reached—stop scrolling and proceed with collected info); inspect screenshot for popups, back button, or alternate entry; use need_help if blocked by Face ID/CAPTCHA"
                        } else {
                            turn.pendingRecoveryHint = "last \(turn.unchangedScreenStreak) actions did not change the screen; inspect screenshot for popups, back button, or alternate entry; use need_help if blocked by Face ID/CAPTCHA"
                        }
                    }
                } else if !screenUnchanged {
                    turn.unchangedScreenStreak = 0
                    turn.deadSwipe = nil
                }
            } else if !before.sameControls(as: observation) {
                turn.missedPoint = nil
                turn.deadSwipe = nil
                turn.unchangedScreenStreak = 0
            }
            recordManagedContextTurn(
                observation: turn.lastBatchRequestObservation ?? before,
                historyStart: historyStart,
                turn: turn
            )
            lookedAt = clock.now()
        }
    }

    /// Reads the screen after `open` or `open_url`. If the freshly launched app is still on a
    /// cold-start black/splash frame (`elements.isEmpty`), retries briefly (up to 2 times) so the
    /// first real UI tree loads before calling the cloud model.
    private func observeAfterLaunch(forceScreenshot: Bool = false) async throws -> Observation {
        var observation = try await observeScreen(forceScreenshot: forceScreenshot)
        guard observation.elements.isEmpty else { return observation }
        for delay in [0.45, 0.75] {
            try await clock.sleep(seconds: delay)
            try Task.checkCancellation()
            observation = try await observeScreen(forceScreenshot: forceScreenshot)
            if !observation.elements.isEmpty { break }
        }
        return observation
    }

    /// Waits, with the configured strategy, for the screen to stop changing.
    private func settle() async throws {
        try await onPhone {
            try await self.config.settling.waitUntilSettled(phone: self.phone, clock: self.clock)
        }
        unsettledSince = nil
    }

    /// Waits for the screen to stop changing and returns a look at it.
    private func settledLook(after previous: Observation? = nil, forceScreenshot: Bool = false) async throws -> Observation {
        let look: Observation
        if config.visionPolicy == .textOnly && !forceScreenshot {
            try await settle()
            look = try await observeScreen(forceScreenshot: false)
        } else {
            look = try await onPhone {
                try await self.config.settling.settledLook(after: previous, phone: self.phone, clock: self.clock)
            }
            unsettledSince = nil
        }
        return look
    }

    private enum BatchEnd {
        case done
        case reconsider(Observation)
        /// The model must decide again from a new look. `afterTouching` is false when the batch
        /// performed nothing on the phone, so there is no change to wait out.
        case lookAgain(afterTouching: Bool)
        /// Nothing was performed; the same look can serve a revised instruction or target.
        case askAgain
    }

    /// Keep this on the ordinary action path so cancellation, countdowns, target freshness
    /// and action limits apply even when no model is needed.
    private func openPostComposer(on initial: Observation, turn: inout Turn) async throws -> BatchEnd {
        var screen = initial
        if !PostComposer.isX(screen) {
            let launch = ReplyEvents()
            launch.add(.action(.open(app: "X")))
            launch.end(.success(()))
            _ = try await carryOut(launch, decidedFrom: screen, askedWhileHearing: nil, turn: &turn)
            screen = try await onPhone { try await self.phone.observe(includeImage: false) }
        }
        if !PostComposer.editorVisible(screen), PostComposer.button(on: screen) == nil {
            try await clock.sleep(seconds: 0.15)
            try Task.checkCancellation()
            screen = try await onPhone { try await self.phone.observe(includeImage: false) }
        }
        let steps = ReplyEvents()
        if !PostComposer.editorVisible(screen) {
            guard let target = PostComposer.button(on: screen) else {
                throw TaskFailure.phone("Couldn't identify the Compose post button. Open X's Home tab and try again.")
            }
            steps.add(.action(.tap(element: target.index)))
        }
        steps.add(.action(.done(summary: "Post editor open")))
        steps.end(.success(()))
        let result = try await carryOut(steps, decidedFrom: screen, askedWhileHearing: nil, openingPost: true, turn: &turn)
        guard case .done = result else {
            throw TaskFailure.phone("Couldn't verify the post editor. Stopped without another tap.")
        }
        return .done
    }

    /// Makes one model call and performs the actions of its reply as they arrive.
    private func runBatch(decidedFrom observation: Observation, turn: inout Turn) async throws -> BatchEnd {
        try Task.checkCancellation()
        if try !sentenceHasEnded(for: turn), turn.metrics.earlyModelCalls >= config.maxEarlyModelCalls {
            // Enough asked on half a sentence; the next request waits for the whole of it.
            while try !sentenceHasEnded(for: turn) { try await nextSpeech() }
        }
        guard let assignment, try owns(turn) else { throw CancellationError() }
        noteSentenceEnd(in: &turn)
        let early = !assignment.isSpoken
        if assignment.pendingUserMessages.isEmpty, PostComposer.requested(assignment.spoken, on: observation) {
            if early {
                _ = try await speechAfter(assignment.spoken, for: turn)
                return .askAgain
            }
            return try await openPostComposer(on: observation, turn: &turn)
        }
        let deliveredPending = assignment.pendingUserMessages
        let requestInstruction = assignment.instruction
        let requestHistory = SessionMemory.lightlyFoldLongTaskHistory(assignment.history)
        let compressedHistorySummary = assignment.archivedTaskSummaries.joined(separator: "; ")
        if !deliveredPending.isEmpty {
            self.assignment?.pendingUserMessages.removeAll()
            for message in deliveredPending {
                let existing = self.assignment?.instruction ?? ""
                self.assignment?.earlier = SessionMemory.compactInstructionHistory(existing)
                self.assignment?.spoken = message
            }
            turn.deliveredMessages.append(contentsOf: deliveredPending)
            turn.metrics.instruction = self.assignment?.instruction ?? requestInstruction
        }
        let sendObservation = prepareObservationForModel(
            observation,
            instruction: requestInstruction,
            forceScreenshot: turn.forceScreenshotNextLook
        )
        turn.lastBatchRequestObservation = sendObservation
        turn.lastBatchDeliveredMessage = deliveredPending.joined(separator: "\n")
        let omittedScreenshot = sendObservation.jpeg == nil && observation.jpeg != nil
        turn.forceScreenshotNextLook = false
        let recoveryHint = turn.pendingRecoveryHint
        turn.pendingRecoveryHint = ""
        let includeScriptGuide = assignment.scriptGuideLoaded || Self.explicitlyRequestsScripting(requestInstruction)
        let managedTurns = config.contextTokenBudget > 0 ? assignment.contextManager.turns : []
        let compactedContext = config.contextTokenBudget > 0 ? assignment.contextManager.compactedSummary : ""
        let request = ModelRequest(
            instruction: requestInstruction,
            observation: sendObservation,
            history: requestHistory,
            sentenceUnfinished: early,
            sessionMemory: config.sessionMemoryMaxTurns > 0 ? sessionMemory.render() : [],
            pendingUserMessages: deliveredPending,
            userContext: config.userContext,
            compressedHistorySummary: compressedHistorySummary,
            textOnlyMode: omittedScreenshot,
            activePlan: assignment.activePlan,
            scratchpad: assignment.scratchpad,
            recoveryHint: recoveryHint,
            includeScriptGuide: includeScriptGuide,
            conversationTurns: managedTurns,
            compactedContextSummary: compactedContext
        )
        turn.metrics.modelCalls += 1
        if early { turn.metrics.earlyModelCalls += 1 }
        let call = ModelCall(model: model, request: request)
        // The request stops when the loop stops reading the reply early, and at the moment the
        // turn is interrupted, even if an action is in flight on the phone just then.
        defer { call.cancel() }
        return try await withTaskCancellationHandler {
            try await carryOut(call.events, decidedFrom: observation, askedWhileHearing: early ? assignment.spoken : nil, turn: &turn)
        } onCancel: {
            call.cancel()
        }
    }

    /// Auto-loads the local Mini-DSL scripting & skill guide when the user explicitly requests
    /// scripting, loops, batch collection, or saving a reusable skill.
    private static func explicitlyRequestsScripting(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        let keywords = [
            "脚本", "循环", "重复执行", "保存技能", "存为技能", "记住这个流程", "批量采集",
            "script", "save skill", "repeat ",
        ]
        return keywords.contains(where: { lower.contains($0) })
    }

    /// Performs a reply's actions in order, each against `observation`, until the reply ends,
    /// the model says `done`, or an action arrives that the screen can no longer be trusted for.
    ///
    /// `askedWhileHearing` is the transcript the model was asked with if the user was still
    /// speaking then. Such a reply was written without the end of the sentence, so until the
    /// sentence ends with those very words its actions are treated as described under "Starting
    /// while the user is still speaking".
    private func carryOut(
        _ reply: ReplyEvents,
        decidedFrom initialObservation: Observation,
        askedWhileHearing: String?,
        openingPost: Bool = false,
        turn: inout Turn
    ) async throws -> BatchEnd {
        var observation = initialObservation
        var trust = ScreenTrust.asObserved
        var announcedRisk: String?
        var sawAction = false
        var touchedPhone = false
        var expectsEditor = false
        var lastBatchActionWasTap = false
        var lastBatchActionWasSwipe = false
        var mutatedScreenSinceLook = false
        var preMutationObservation = initialObservation
        // Nil once the sentence has ended as the model heard it; the reply is then an ordinary one.
        var heardThen = askedWhileHearing
        do {
            while let event = try await reply.next() {
                try Task.checkCancellation()
                guard case .action(let action) = event else {
                    if case .finished(let timing) = event { turn.metrics.modelTimings.append(timing) }
                    continue
                }
                // After `done` the reply is read to its end only to collect its timing.
                if turn.isDone { continue }
                if turn.firstEmittedAt == nil { turn.firstEmittedAt = clock.now() }
                sawAction = true

                if let asked = heardThen {
                    if PostComposer.requested(heard(in: turn), on: observation) {
                        return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                    }
                    var speech = try speech(since: asked, for: turn)
                    // "wait" is the model saying that nothing is certain yet. It is never carried
                    // out: the model is asked again when the user has said more or has finished.
                    if case .wait = action { continue }
                    let needsRest = needsRestOfSentence(action, on: observation, heard: asked)
                    if needsRest, speech == .unchanged { speech = try await speechAfter(asked, for: turn) }
                    switch speech {
                    case .endedAsAsked:
                        heardThen = nil
                        noteSentenceEnd(in: &turn)
                    case .saidMore where !needsRest, .unchanged:
                        break
                    case .saidMore, .revised:
                        return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                    }
                }
                turn.lastBatchEmittedActions.append(action)

                switch action {
                case .done(let summary):
                    if expectsEditor {
                        let checked = try await settledLook()
                        let opened = openingPost ? PostComposer.editorVisible(checked) : checked.openedEditor(since: observation)
                        guard opened else { return .reconsider(checked) }
                    } else if config.verifiesBeforeDone, mutatedScreenSinceLook {
                        let checked = try await verifyAfterMutation()
                        if checked.sameControls(as: preMutationObservation) {
                            record(CompletedStep(action: action, outcome: "verification: screen unchanged after last action; verify before done"),
                                   for: turn.assignmentID)
                            turn.forceScreenshotNextLook = true
                            turn.pendingRecoveryHint = "verification check showed the screen did not change after your last action; inspect screenshot to confirm whether it succeeded before emitting done"
                            return .lookAgain(afterTouching: false)
                        }
                    }
                    record(CompletedStep(action: action), for: turn.assignmentID)
                    if turn.metrics.reusableScript == nil {
                        if let script = turn.lastSuccessfulScript {
                            turn.metrics.reusableScript = script
                        } else if let current = assignment, current.id == turn.assignmentID {
                            let startIndex = min(turn.historyStartIndex, current.history.count)
                            turn.metrics.reusableScript = ScriptEngine.synthesizeScript(from: Array(current.history[startIndex...]))
                        }
                    }
                    if var proposal = turn.metrics.savedSkillProposal, proposal.summary.isEmpty {
                        proposal.summary = turn.answer ?? summary
                        turn.metrics.savedSkillProposal = proposal
                    }
                    end(turn.assignmentID)
                    turn.doneSummary = summary
                    turn.isDone = true
                    emit(.done(turn.answer ?? summary))
                case .say(let text):
                    record(CompletedStep(action: action), for: turn.assignmentID)
                    turn.answer = text
                    emit(.acting(action, detail: text))
                case .plan(let steps):
                    let cleaned = steps.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        assignment?.activePlan = cleaned
                    }
                    record(CompletedStep(action: action), for: turn.assignmentID)
                case .note(let text):
                    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        assignment?.appendNote(cleaned)
                    }
                    record(CompletedStep(action: action), for: turn.assignmentID)
                case .needHelp(let reason):
                    let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                    let displayReason = trimmed.isEmpty ? "请完成当前验证后点击继续" : trimmed
                    record(CompletedStep(action: action, outcome: "waiting for user"), for: turn.assignmentID)
                    try await waitForUserHelp(reason: displayReason)
                    record(CompletedStep(action: action, outcome: "resumed by user"), for: turn.assignmentID)
                    turn.forceScreenshotNextLook = true
                    turn.unchangedScreenStreak = 0
                    return .lookAgain(afterTouching: false)
                case .loadScriptGuide:
                    assignment?.scriptGuideLoaded = true
                    record(CompletedStep(action: action, outcome: "script guide loaded"), for: turn.assignmentID)
                    return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                case .runScript(let source):
                    if config.maxActions > 0, turn.metrics.actions >= config.maxActions {
                        throw TaskFailure.limit("Stopped after \(config.maxActions) actions without finishing")
                    }
                    if hasPendingUserMessages(for: turn.assignmentID) {
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    let statements: [ScriptEngine.Statement]
                    do {
                        statements = try ScriptEngine.parse(source)
                    } catch {
                        record(CompletedStep(action: action, outcome: "failed: \(TaskFailure.describe(error))"), for: turn.assignmentID)
                        turn.forceScreenshotNextLook = true
                        turn.pendingRecoveryHint = "script syntax error: \(TaskFailure.describe(error)); fix syntax or use standard action lines"
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    let beforeScriptObservation = observation
                    emit(.acting(action, detail: heard(in: turn)))
                    var scriptLimits = ScriptEngine.Limits()
                    if config.maxActions > 0 {
                        let remaining = max(1, config.maxActions - turn.metrics.actions)
                        scriptLimits.maxTotalSteps = min(scriptLimits.maxTotalSteps, remaining)
                    }
                    let resolvedLimits = scriptLimits
                    let scriptResult = try await onPhone {
                        try await ScriptEngine.execute(
                            statements,
                            phone: self.phone,
                            clock: self.clock,
                            initialObservation: beforeScriptObservation,
                            limits: resolvedLimits
                        )
                    }
                    for note in scriptResult.collectedNotes {
                        assignment?.appendNote(note)
                    }
                    for step in scriptResult.completedSteps {
                        record(step, for: turn.assignmentID)
                    }
                    turn.metrics.actions += scriptResult.stepsExecuted
                    if scriptResult.stepsExecuted > 0 {
                        if turn.firstPerformedAt == nil { turn.firstPerformedAt = clock.now() }
                        unsettledSince = clock.now()
                        lastTouchDrewItsScreen = false
                        touchedPhone = true
                        turn.lastBatchHadNonKeyMutation = true
                    }
                    observation = scriptResult.lastObservation
                    if !observation.appBundleID.isEmpty { turn.lastAppBundleID = observation.appBundleID }
                    trust = .unknown
                    switch scriptResult.outcome {
                    case .completed:
                        turn.lastSuccessfulScript = source
                        if scriptResult.stepsExecuted > 0 {
                            preMutationObservation = beforeScriptObservation
                            mutatedScreenSinceLook = true
                        }
                        if hasPendingUserMessages(for: turn.assignmentID) {
                            return .lookAgain(afterTouching: true)
                        }
                    case .interruptedByRisk(let risk, let pendingAction, let originalAction, let targetLabel, let riskObs):
                        if hasPendingUserMessages(for: turn.assignmentID) {
                            return .lookAgain(afterTouching: touchedPhone)
                        }
                        try await confirmRisk(risk)
                        preMutationObservation = riskObs
                        emit(.acting(originalAction, detail: heard(in: turn)))
                        let performed: Bool
                        if case .tap = pendingAction {
                            performed = try await performTapText(pendingAction, originalAction: originalAction, originalLabel: targetLabel, decidedFrom: riskObs, turn: &turn)
                        } else {
                            performed = try await perform([pendingAction], decidedFrom: riskObs, turn: &turn)
                        }
                        if performed {
                            touchedPhone = true
                            mutatedScreenSinceLook = true
                            turn.lastBatchHadNonKeyMutation = true
                        }
                        return .lookAgain(afterTouching: touchedPhone)
                    case .abortedStuck(let reason):
                        record(CompletedStep(action: action, outcome: "aborted: \(reason)"), for: turn.assignmentID)
                        turn.forceScreenshotNextLook = true
                        turn.pendingRecoveryHint = "script aborted (\(reason)); inspect screenshot for popups, list end, or alternate entry"
                        return .lookAgain(afterTouching: false)
                    case .abortedLimit(let reason):
                        record(CompletedStep(action: action, outcome: "limit: \(reason)"), for: turn.assignmentID)
                        turn.forceScreenshotNextLook = true
                        turn.pendingRecoveryHint = "script hit safety limit (\(reason)); review scratchpad notes and continue or finish"
                        return .lookAgain(afterTouching: false)
                    case .failed(let reason):
                        record(CompletedStep(action: action, outcome: "failed: \(reason)"), for: turn.assignmentID)
                        turn.forceScreenshotNextLook = true
                        turn.pendingRecoveryHint = "script stopped (\(reason)); inspect screenshot and decide next step"
                        return .lookAgain(afterTouching: false)
                    }
                case .saveSkill(let name, let triggers):
                    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let stepsForSkill = assignment.map { current -> [CompletedStep] in
                        let startIndex = min(turn.historyStartIndex, current.history.count)
                        return Array(current.history[startIndex...])
                    } ?? []
                    let candidateScript = turn.lastSuccessfulScript ?? ScriptEngine.synthesizeScript(from: stepsForSkill)
                    if !cleanName.isEmpty, let script = candidateScript, (try? ScriptEngine.parse(script)) != nil {
                        let cleanTriggers = triggers
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        turn.metrics.savedSkillProposal = SavedSkillProposal(
                            name: cleanName,
                            triggers: cleanTriggers.isEmpty ? [cleanName] : cleanTriggers,
                            dslScript: script,
                            summary: turn.answer ?? turn.doneSummary ?? heard(in: turn)
                        )
                        turn.metrics.reusableScript = script
                        record(CompletedStep(action: action), for: turn.assignmentID)
                    } else {
                        record(CompletedStep(action: action, outcome: "skipped: no reusable script or workflow yet"), for: turn.assignmentID)
                    }
                case .confirm(let what):
                    announcedRisk = what
                case .tapText(let label):
                    let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedLabel.isEmpty else {
                        record(CompletedStep(action: action, outcome: "failed: empty tap_text label"), for: turn.assignmentID)
                        turn.forceScreenshotNextLook = true
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    if config.maxActions > 0, turn.metrics.actions >= config.maxActions {
                        throw TaskFailure.limit("Stopped after \(config.maxActions) actions without finishing")
                    }
                    if hasPendingUserMessages(for: turn.assignmentID) {
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    guard let resolved = try await resolveTapText(
                        trimmedLabel,
                        currentObservation: observation,
                        trust: trust
                    ) else {
                        record(CompletedStep(action: action, outcome: "not found on current screen"), for: turn.assignmentID)
                        turn.forceScreenshotNextLook = true
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    observation = resolved.observation
                    if !observation.appBundleID.isEmpty { turn.lastAppBundleID = observation.appBundleID }
                    let resolvedTap = Action.tap(element: resolved.element.index)
                    if let risk = announcedRisk ?? RiskGate.risk(of: resolvedTap, in: observation) {
                        if hasPendingUserMessages(for: turn.assignmentID) {
                            return .lookAgain(afterTouching: touchedPhone)
                        }
                        try await confirmRisk(risk)
                    }
                    announcedRisk = nil
                    preMutationObservation = observation
                    emit(.acting(action, detail: heard(in: turn)))
                    guard try await performTapText(resolvedTap, originalAction: action, originalLabel: trimmedLabel, decidedFrom: observation, turn: &turn) else {
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    expectsEditor = resolved.element.editorKind != nil
                    touchedPhone = true
                    mutatedScreenSinceLook = true
                    turn.lastBatchHadNonKeyMutation = true
                    lastBatchActionWasTap = true
                    lastBatchActionWasSwipe = false
                    trust = ScreenTrust.asObserved.after(resolvedTap, decidedFrom: observation)
                    if trust != .asObserved { turn.unconfirmedEditor = nil }
                    if hasPendingUserMessages(for: turn.assignmentID) {
                        return .lookAgain(afterTouching: true)
                    }
                case .scrollToText(let label):
                    let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedLabel.isEmpty else {
                        record(CompletedStep(action: action, outcome: "failed: empty scroll_to_text label"), for: turn.assignmentID)
                        turn.forceScreenshotNextLook = true
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    if config.maxActions > 0, turn.metrics.actions >= config.maxActions {
                        throw TaskFailure.limit("Stopped after \(config.maxActions) actions without finishing")
                    }
                    if hasPendingUserMessages(for: turn.assignmentID) {
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    emit(.acting(action, detail: heard(in: turn)))
                    let scrollResult = try await resolveScrollToText(
                        trimmedLabel,
                        currentObservation: observation,
                        trust: trust,
                        turn: &turn
                    )
                    if scrollResult.scrolled {
                        touchedPhone = true
                        turn.lastBatchHadNonKeyMutation = true
                    }
                    guard let resolved = scrollResult.match else {
                        record(CompletedStep(action: action, outcome: "not found after scrolling"), for: turn.assignmentID)
                        turn.forceScreenshotNextLook = true
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    observation = resolved.observation
                    if !observation.appBundleID.isEmpty { turn.lastAppBundleID = observation.appBundleID }
                    let resolvedTap = Action.tap(element: resolved.element.index)
                    if let risk = announcedRisk ?? RiskGate.risk(of: resolvedTap, in: observation) {
                        if hasPendingUserMessages(for: turn.assignmentID) {
                            return .lookAgain(afterTouching: true)
                        }
                        try await confirmRisk(risk)
                    }
                    announcedRisk = nil
                    preMutationObservation = observation
                    guard try await performTapText(resolvedTap, originalAction: action, originalLabel: trimmedLabel, decidedFrom: observation, turn: &turn) else {
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    expectsEditor = resolved.element.editorKind != nil
                    touchedPhone = true
                    mutatedScreenSinceLook = true
                    turn.lastBatchHadNonKeyMutation = true
                    lastBatchActionWasTap = true
                    lastBatchActionWasSwipe = false
                    trust = ScreenTrust.asObserved.after(resolvedTap, decidedFrom: observation)
                    if trust != .asObserved { turn.unconfirmedEditor = nil }
                    if hasPendingUserMessages(for: turn.assignmentID) {
                        return .lookAgain(afterTouching: true)
                    }
                default:
                    if case .wait = action, hasPendingUserMessages(for: turn.assignmentID) {
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    // Continuous-batch recovery:
                    // 1) After tapping a fake search button (e.g. Meituan/Taobao search bar that navigates
                    //    to a search page), check locally whether the keyboard or a text field is now ready
                    //    so `tap_text "搜索" -> clear_text/type -> enter` runs seamlessly in one batch!
                    // 2) Allow consecutive `swipe` actions in one batch for fast multi-page scrolling.
                    var permitted = trust.permits(action)
                    if !permitted {
                        if (action.isTextEntry), lastBatchActionWasTap {
                            if let readyObs = try await ensureTextInputReady(turn: &turn) {
                                observation = readyObs
                                if !observation.appBundleID.isEmpty { turn.lastAppBundleID = observation.appBundleID }
                                trust = .focusOnly
                                permitted = true
                            } else {
                                turn.forceScreenshotNextLook = true
                                return .lookAgain(afterTouching: touchedPhone)
                            }
                        } else if case .swipe(let dir) = action, lastBatchActionWasSwipe {
                            if turn.deadSwipe?.direction == dir, turn.deadSwipe?.shouldBlock == true {
                                return .lookAgain(afterTouching: touchedPhone)
                            }
                            try await clock.sleep(seconds: 0.18)
                            try Task.checkCancellation()
                            permitted = true
                        }
                    }
                    guard permitted else { return .lookAgain(afterTouching: touchedPhone) }
                    if case .swipe(let dir) = action,
                       let dead = turn.deadSwipe, dead.direction == dir, dead.shouldBlock {
                        record(
                            CompletedStep(
                                action: action,
                                outcome: "blocked: reached end of scrollable content (\(dir.rawValue)); stop scrolling and proceed with collected info"
                            ),
                            for: turn.assignmentID
                        )
                        turn.forceScreenshotNextLook = true
                        turn.pendingRecoveryHint = "You already reached the end of this scrollable list in direction \(dir.rawValue). Do NOT swipe \(dir.rawValue) again—summarize the information already seen across earlier turns or proceed to the next step."
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    if config.maxActions > 0, turn.metrics.actions >= config.maxActions {
                        throw TaskFailure.limit("Stopped after \(config.maxActions) actions without finishing")
                    }
                    if let problem = observation.problem(with: action) {
                        record(CompletedStep(action: action, outcome: "failed: \(problem)"), for: turn.assignmentID)
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    if observation.repeatsEditorTap(action, missed: turn.unconfirmedEditor) {
                        throw TaskFailure.phone("The editor didn't open. Stopped before tapping the same button again.")
                    }
                    if turn.missedPoint?.repeats(action) == true {
                        if turn.missedPoint?.warned == true {
                            throw TaskFailure.phone("The last taps didn't change the controls. Stopped before tapping there again.")
                        }
                        turn.missedPoint?.warned = true
                        record(
                            CompletedStep(
                                action: action,
                                outcome: "not tapped: repeated coordinate taps there did not change screen controls; try tap_text, swipe, or another control"
                            ),
                            for: turn.assignmentID
                        )
                        turn.forceScreenshotNextLook = true
                        turn.pendingRecoveryHint = "Repeated coordinate taps at the same point did not change screen controls. Use tap <n>, tap_text \"...\", swipe, or pick a different visible element."
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    if action.isTap, let conflict = observation.conflictingTap(action, instruction: heard(in: turn)) {
                        record(CompletedStep(action: action, outcome: conflict), for: turn.assignmentID)
                        return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                    }
                    if let risk = announcedRisk ?? RiskGate.risk(of: action, in: observation) {
                        // Never start a risky action if the user already spoke a new message in
                        // parallel that the model has not seen yet.
                        if hasPendingUserMessages(for: turn.assignmentID) {
                            return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                        }
                        try await confirmRisk(risk)
                    }
                    announcedRisk = nil
                    // Fuse adjacent `.type(text:)` + safe `.enter` into a single `type(submit: true)` RPC.
                    if case .type(let text) = action,
                       heardThen == nil,
                       !hasPendingUserMessages(for: turn.assignmentID),
                       (config.maxActions <= 0 || turn.metrics.actions + 1 < config.maxActions) {
                        if config.tapGatherPause > 0 {
                            await reply.waitForArrival(upTo: config.tapGatherPause)
                            try Task.checkCancellation()
                        }
                        if reply.takeArrivedAction(where: { next in
                            guard case .enter = next else { return false }
                            return RiskGate.risk(of: .enter, in: observation) == nil
                        }) != nil {
                            turn.lastBatchEmittedActions.append(.enter)
                            preMutationObservation = observation
                            emit(.acting(action, detail: heard(in: turn)))
                            guard try await performTypeAndSubmit(text, decidedFrom: observation, turn: &turn) else {
                                return .lookAgain(afterTouching: touchedPhone)
                            }
                            expectsEditor = false
                            turn.unconfirmedEditor = nil
                            touchedPhone = true
                            mutatedScreenSinceLook = true
                            turn.lastBatchHadNonKeyMutation = true
                            lastBatchActionWasTap = false
                            lastBatchActionWasSwipe = false
                            trust = .unknown
                            if hasPendingUserMessages(for: turn.assignmentID) {
                                return .lookAgain(afterTouching: true)
                            }
                            continue
                        }
                    }
                    // Taps that follow in the same reply go to the phone with this one, as
                    // long as each would have been performed anyway: see `tapsTogether`.
                    var together = [action]
                    var trustAfter = trust.after(action, decidedFrom: observation)
                    while action.isTap, together.count < config.maxTapsTogether,
                          !hasPendingUserMessages(for: turn.assignmentID) {
                        if trustAfter == .asObserved, config.tapGatherPause > 0 {
                            await reply.waitForArrival(upTo: config.tapGatherPause)
                            try Task.checkCancellation()
                            if let asked = heardThen, try speech(since: asked, for: turn) == .revised {
                                return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                            }
                        }
                        let performed = turn.metrics.actions + together.count
                        guard let next = reply.takeArrivedAction(where: { tap in
                            guard tap.isTap, trustAfter.permits(tap),
                                  (config.maxActions <= 0 || performed < config.maxActions),
                                  observation.problem(with: tap) == nil,
                                  turn.missedPoint?.repeats(tap) != true,
                                  !observation.repeatsEditorTap(tap, missed: turn.unconfirmedEditor),
                                  observation.conflictingTap(tap, instruction: heard(in: turn)) == nil,
                                  RiskGate.risk(of: tap, in: observation) == nil else { return false }
                            guard let asked = heardThen else { return true }
                            return !needsRestOfSentence(tap, on: observation, heard: asked)
                        }) else { break }
                        together.append(next)
                        turn.lastBatchEmittedActions.append(next)
                        trustAfter = trustAfter.after(next, decidedFrom: observation)
                    }
                    if action.isTap, config.tapFreshness > 0,
                       clock.now().timeIntervalSince(observation.capturedAt) >= config.tapFreshness {
                        let fresh = try await onPhone { try await self.phone.observe(includeImage: false) }
                        guard (!openingPost || PostComposer.button(on: fresh) != nil),
                              together.allSatisfy({ fresh.stillShows($0, from: observation) }) else {
                            record(CompletedStep(action: action, outcome: "not tapped: target changed; choose from the new screen"),
                                   for: turn.assignmentID)
                            turn.forceScreenshotNextLook = true
                            return .lookAgain(afterTouching: touchedPhone)
                        }
                        if let asked = heardThen, try speech(since: asked, for: turn) == .revised {
                            return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                        }
                    }
                    let isStateChanging = Self.isStateChangingAction(action, on: observation)
                    if isStateChanging { preMutationObservation = observation }
                    emit(.acting(action, detail: heard(in: turn)))
                    guard try await perform(together, decidedFrom: observation, turn: &turn) else {
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    expectsEditor = together.last.flatMap { observation.target(of: $0)?.editorKind } != nil
                    if trustAfter != .asObserved { turn.unconfirmedEditor = nil }
                    touchedPhone = true
                    if isStateChanging { mutatedScreenSinceLook = true }
                    if Self.isNonKeyMutation(action, on: observation) { turn.lastBatchHadNonKeyMutation = true }
                    lastBatchActionWasTap = action.isTap
                    if case .swipe = action {
                        lastBatchActionWasSwipe = true
                        turn.lastBatchWasSwipe = true
                    } else {
                        lastBatchActionWasSwipe = false
                    }
                    trust = trustAfter
                    // If a new user message arrived in parallel while this action was running,
                    // pause this batch after the finished action so the very next model call sees it.
                    if hasPendingUserMessages(for: turn.assignmentID) {
                        return .lookAgain(afterTouching: true)
                    }
                }
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if turn.isDone { return .done }
            if let failure = error as? TaskFailure { throw failure }
            guard let asked = heardThen else { throw TaskFailure.model(TaskFailure.describe(error)) }
            // A request made on half a sentence may fail quietly: the model is asked again
            // once the user has said more.
            _ = try await speechAfter(asked, for: turn)
            return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
        }
        // A stream whose reader was cancelled ends quietly, so cancellation is checked here.
        try Task.checkCancellation()
        if turn.isDone { return .done }
        if let asked = heardThen {
            // Everything the words so far allow is done. If the user has said more meanwhile,
            // the model is asked again at once; otherwise waiting for more words is also the
            // time the screen needs to settle.
            if try speech(since: asked, for: turn) != .unchanged {
                return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
            }
            guard touchedPhone else {
                _ = try await speechAfter(asked, for: turn)
                return .askAgain
            }
            if lastTouchDrewItsScreen { unsettledSince = nil } else { try await settle() }
            _ = try await speechAfter(asked, for: turn)
            return .lookAgain(afterTouching: false)
        }
        guard sawAction else { throw TaskFailure.model("The model returned no actions") }
        return .lookAgain(afterTouching: touchedPhone)
    }

    // MARK: - Speech in progress

    /// What the user has said since a model request was made with the transcript `asked`.
    private enum Speech: Equatable {
        /// Still speaking, and nothing new was heard.
        case unchanged
        /// More words followed, and those of `asked` stand.
        case saidMore
        /// The recogniser changed words of `asked`.
        case revised
        /// The sentence ended with exactly the words of `asked`.
        case endedAsAsked
    }

    /// Whether `turn` is still the one working on the current assignment. Throws
    /// `CancellationError` when it is not: the task was dismissed or another turn took over.
    private func owns(_ turn: Turn) throws -> Bool {
        guard let assignment, assignment.id == turn.assignmentID, activeTurn?.serial == turn.serial else {
            throw CancellationError()
        }
        return true
    }

    private func sentenceHasEnded(for turn: Turn) throws -> Bool {
        guard let assignment, try owns(turn) else { throw CancellationError() }
        return assignment.isSpoken
    }

    private func speech(since asked: String, for turn: Turn) throws -> Speech {
        guard let assignment, try owns(turn) else { throw CancellationError() }
        if Transcript.sameWords(assignment.spoken, asked) { return assignment.isSpoken ? .endedAsAsked : .unchanged }
        return Transcript.extends(assignment.spoken, asked) ? .saidMore : .revised
    }

    /// Waits until the user has said more than `asked` or the sentence has ended.
    private func speechAfter(_ asked: String, for turn: Turn) async throws -> Speech {
        while true {
            let speech = try speech(since: asked, for: turn)
            if speech != .unchanged { return speech }
            try await nextSpeech()
        }
    }

    /// Suspends until the next partial or utterance. Throws `CancellationError` when the work
    /// is cancelled first.
    private func nextSpeech() async throws {
        try Task.checkCancellation()
        let seen = speechCount
        await withTaskCancellationHandler {
            await withCheckedContinuation { (wake: CheckedContinuation<Void, Never>) in
                if speechCount != seen || Task.isCancelled {
                    wake.resume()
                } else {
                    speechWaiter = wake
                }
            }
        } onCancel: {
            Task { await self.speechMoved() }
        }
        try Task.checkCancellation()
    }

    /// Wakes the turn waiting in `nextSpeech()`, if one is.
    private func speechMoved() {
        speechCount += 1
        speechWaiter?.resume()
        speechWaiter = nil
    }

    /// Whether an action from a reply written on the unfinished transcript `heard` must wait
    /// for the end of the sentence: it writes or reports something, it is risky, or it is aimed
    /// at the name the transcript ends in, which the next word may change.
    private func needsRestOfSentence(_ action: Action, on observation: Observation, heard: String) -> Bool {
        switch action {
        case .done, .say, .needHelp, .runScript, .saveSkill, .confirm, .type, .clearText, .enter, .openURL:
            return true
        case .wait, .swipe, .home, .plan, .note, .loadScriptGuide:
            return false
        case .open(let app):
            if Transcript.isCompleteUnambiguousChineseApp(app, in: heard) { return false }
            return Transcript.endsInside(heard, name: app)
        case .tapText(let label), .scrollToText(let label):
            return Transcript.endsInside(heard, name: label)
        case .tap, .tapPoint, .doubleTap, .longPress:
            // In X, "create a new…" can still mean a post or a message.
            if PostComposer.isX(observation) { return true }
            if case .tapPoint(let x, let y) = action, !observation.isOnKeypad(x: x, y: y) { return true }
            if RiskGate.risk(of: action, in: observation) != nil { return true }
            guard let target = observation.target(of: action) else { return false }
            return Transcript.endsInside(heard, name: target.label)
        }
    }

    private static func isStateChangingAction(_ action: Action, on observation: Observation) -> Bool {
        switch action {
        case .tap(let index):
            return observation.element(index)?.isKey != true
        case .tapPoint(let x, let y):
            return !observation.isOnKeypad(x: x, y: y)
        case .tapText, .scrollToText, .doubleTap, .longPress, .enter, .openURL:
            return true
        default:
            return false
        }
    }

    private static func isNonKeyMutation(_ action: Action, on observation: Observation) -> Bool {
        switch action {
        case .tap(let index):
            return observation.element(index)?.isKey != true
        case .tapPoint(let x, let y):
            return !observation.isOnKeypad(x: x, y: y)
        case .tapText, .scrollToText, .doubleTap, .longPress, .enter, .openURL, .swipe, .home:
            return true
        default:
            return false
        }
    }

    /// Lightweight tree-only verification look performed when the model emits `done` in the same
    /// batch right after a state-changing action.
    private func verifyAfterMutation() async throws -> Observation {
        if unsettledSince != nil && !lastTouchDrewItsScreen {
            try await clock.sleep(seconds: 0.18)
            try Task.checkCancellation()
        }
        let checked = try await onPhone { try await self.phone.observe(includeImage: false) }
        unsettledSince = nil
        return checked
    }

    /// Pauses the active turn for human intervention (Face ID, CAPTCHA, SMS code) until
    /// `resumeFromHelp()` is called or the task is cancelled.
    private func waitForUserHelp(reason: String) async throws {
        try Task.checkCancellation()
        isWaitingForHelp = true
        emit(.waitingForHelp(reason))
        let resumed = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled || !isWaitingForHelp {
                    continuation.resume(returning: false)
                } else {
                    helpWaiter = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelHelpWaiter() }
        }
        isWaitingForHelp = false
        try Task.checkCancellation()
        guard resumed else { throw CancellationError() }
    }

    /// Records when the sentence a turn started early on ended, once it has.
    private func noteSentenceEnd(in turn: inout Turn) {
        guard turn.spokenAt == nil, let assignment, assignment.id == turn.assignmentID,
              activeTurn?.serial == turn.serial, assignment.isSpoken else { return }
        turn.spokenAt = assignment.spokenAt
    }

    /// The latest transcript of the sentence a turn works on, for the status detail.
    private func heard(in turn: Turn) -> String {
        guard let assignment, assignment.id == turn.assignmentID, activeTurn?.serial == turn.serial else { return turn.heard }
        return assignment.spoken
    }

    /// Shows the newest pending user message when one is about to be delivered on the next call,
    /// otherwise the turn's current transcript.
    private func pendingOrHeard(in turn: Turn) -> String {
        if let assignment, assignment.id == turn.assignmentID, let latest = assignment.pendingUserMessages.last {
            return latest
        }
        return heard(in: turn)
    }

    private func hasPendingUserMessages(for assignmentID: Int) -> Bool {
        guard let assignment, assignment.id == assignmentID else { return false }
        return !assignment.pendingUserMessages.isEmpty
    }

    private func consumePendingMessages(for assignmentID: Int) -> String? {
        guard var current = assignment, current.id == assignmentID, !current.pendingUserMessages.isEmpty else {
            return nil
        }
        let messages = current.pendingUserMessages
        current.pendingUserMessages.removeAll()
        assignment = current
        return messages.joined(separator: "\n")
    }

    /// Immediately starts a fresh follow-up turn for user messages that arrived right as the
    /// previous turn completed (`done` or error), preserving full `SessionMemory`.
    private func startFollowUpTurn(_ heard: String, at now: Date) {
        assignmentCount += 1
        let nextAssignment = Assignment(
            id: assignmentCount,
            spoken: heard,
            isSpoken: true,
            spokenAt: now,
            contextManager: ActionContextManager(
                tokenBudget: config.contextTokenBudget,
                maxVisualFrames: config.visualWindowFrames
            )
        )
        assignment = nextAssignment
        turnCount += 1
        activeTurn = (turnCount, nextAssignment.id)
        let nextTurn = Turn(
            serial: turnCount,
            assignmentID: nextAssignment.id,
            heard: heard,
            startedAt: now,
            spokenAt: now,
            memoryEpoch: memoryEpoch,
            historyStartIndex: 0,
            metrics: TaskMetrics(instruction: nextAssignment.instruction, utteranceReceivedAt: now)
        )
        emit(.thinking(about: heard))
        let previous = work
        unfinishedWork += 1
        work = Task {
            await previous?.value
            await self.run(nextTurn)
            self.unfinishedWork -= 1
        }
    }

    private func recordSessionMemory(for turn: Turn) {
        let steps: [CompletedStep]
        let recordedInstruction: String
        let notes: [String]
        if let current = assignment, current.id == turn.assignmentID {
            let startIndex = min(turn.historyStartIndex, current.history.count)
            steps = Array(current.history[startIndex...])
            notes = current.scratchpad
            assignment?.recordedHistoryCount = current.history.count
            if turn.historyStartIndex == 0 {
                recordedInstruction = current.instruction
            } else {
                recordedInstruction = ([turn.heard] + turn.deliveredMessages).joined(separator: "\n")
            }
        } else {
            steps = []
            notes = []
            recordedInstruction = ([turn.heard] + turn.deliveredMessages).joined(separator: "\n")
        }
        let outcomeText: String
        switch turn.metrics.outcome {
        case .done:
            outcomeText = turn.doneSummary ?? "Done"
        case .failed(let detail):
            outcomeText = "error: \(detail)"
        case .interrupted:
            outcomeText = "interrupted"
        }
        sessionMemory.record(SessionMemory.Entry(
            instruction: recordedInstruction,
            appBundleID: turn.lastAppBundleID,
            steps: steps,
            answer: turn.answer,
            outcome: outcomeText,
            notes: notes
        ))
    }

    /// Confirms a risky action according to `config.riskConfirmationMode`: skips immediately,
    /// runs a cancellable countdown, or pauses until explicit manual approval or cancellation.
    private func confirmRisk(_ what: String) async throws {
        switch config.riskConfirmationMode {
        case .skip:
            return
        case .countdown(let seconds):
            guard seconds > 0 else { return }
            try await countDown(to: what, seconds: seconds)
        case .manualApproval:
            try await waitForManualApproval(of: what)
        }
    }

    /// Pauses indefinitely before a high-risk irreversible action until the user taps Approve
    /// (`approvePendingConfirmation()`) or cancels (`cancelPendingConfirmation()`, `stop()`, or new command).
    private func waitForManualApproval(of what: String) async throws {
        try Task.checkCancellation()
        isAwaitingManualApproval = true
        emit(.awaitingApproval(what))
        let approved = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled || !isAwaitingManualApproval {
                    continuation.resume(returning: false)
                } else {
                    approvalWaiter = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelApprovalWaiter() }
        }
        isAwaitingManualApproval = false
        try Task.checkCancellation()
        guard approved else { throw CancellationError() }
    }

    /// Shows the seconds left, once per second, before a risky action. Throws
    /// `CancellationError` when anything cancels the countdown.
    private func countDown(to what: String, seconds: Int) async throws {
        isCountingDown = true
        for secondsLeft in stride(from: seconds, to: 0, by: -1) {
            emit(.confirming(what, secondsLeft: secondsLeft))
            try await clock.sleep(seconds: 1)
            try Task.checkCancellation()
        }
        isCountingDown = false
    }

    /// Performs actions and records how they went, even when the turn is interrupted while
    /// they are in flight: the next turn's model should know what may have happened.
    ///
    /// `actions` is one action, or several taps for the phone to send together.
    /// Returns `false` when a recoverable per-action runner error occurred (recorded in history so
    /// the model can observe the screen again and pick another action instead of aborting the task).
    @discardableResult
    private func perform(_ actions: [Action], decidedFrom observation: Observation, turn: inout Turn) async throws -> Bool {
        func target(_ action: Action) -> String { observation.target(of: action)?.label ?? "" }
        do {
            if actions.count == 1 {
                try await phone.perform(actions[0], decidedFrom: observation)
            } else {
                try await phone.perform(taps: actions, decidedFrom: observation)
            }
        } catch {
            if Task.isCancelled {
                unsettledSince = clock.now()
                for action in actions {
                    record(CompletedStep(action: action, target: target(action), outcome: "interrupted; it may not have happened"), for: turn.assignmentID)
                }
                throw CancellationError()
            }
            if let recoverable = (error as? any RecoverablePhoneActionError)?.recoverableActionOutcome {
                let detail = TaskFailure.describe(recoverable)
                for action in actions {
                    record(CompletedStep(action: action, target: target(action), outcome: "failed: \(detail)"), for: turn.assignmentID)
                }
                turn.forceScreenshotNextLook = true
                turn.pendingRecoveryHint = "The last phone action failed (\(detail)). Inspect the current screen and choose a different action (for example, tap an input field before typing, choose another visible control, or open the parent app)."
                return false
            }
            let failure = TaskFailure.phone(TaskFailure.describe(error))
            for action in actions {
                record(CompletedStep(action: action, target: target(action), outcome: "failed: \(failure.detail)"), for: turn.assignmentID)
            }
            throw failure
        }
        unsettledSince = clock.now()
        switch actions.last {
        case .open?, .openURL?: lastTouchDrewItsScreen = true
        default: lastTouchDrewItsScreen = false
        }
        for action in actions { record(CompletedStep(action: action, target: target(action)), for: turn.assignmentID) }
        turn.metrics.actions += actions.count
        if turn.firstPerformedAt == nil { turn.firstPerformedAt = clock.now() }
        try Task.checkCancellation()
        return true
    }

    /// Sends adjacent `.type(text:)` + `.enter` in one combined `type(submit: true)` runner call
    /// while recording both steps in history and metrics.
    @discardableResult
    private func performTypeAndSubmit(_ text: String, decidedFrom observation: Observation, turn: inout Turn) async throws -> Bool {
        do {
            try await phone.perform(typeAndSubmit: text, decidedFrom: observation)
        } catch {
            if Task.isCancelled {
                unsettledSince = clock.now()
                record(CompletedStep(action: .type(text: text), outcome: "interrupted; it may not have happened"), for: turn.assignmentID)
                record(CompletedStep(action: .enter, outcome: "interrupted; it may not have happened"), for: turn.assignmentID)
                throw CancellationError()
            }
            if let recoverable = (error as? any RecoverablePhoneActionError)?.recoverableActionOutcome {
                let detail = TaskFailure.describe(recoverable)
                record(CompletedStep(action: .type(text: text), outcome: "failed: \(detail)"), for: turn.assignmentID)
                record(CompletedStep(action: .enter, outcome: "failed: \(detail)"), for: turn.assignmentID)
                turn.forceScreenshotNextLook = true
                turn.pendingRecoveryHint = "Typing failed (\(detail)). Tap the text/search field first, then type."
                return false
            }
            let failure = TaskFailure.phone(TaskFailure.describe(error))
            record(CompletedStep(action: .type(text: text), outcome: "failed: \(failure.detail)"), for: turn.assignmentID)
            record(CompletedStep(action: .enter, outcome: "failed: \(failure.detail)"), for: turn.assignmentID)
            throw failure
        }
        unsettledSince = clock.now()
        lastTouchDrewItsScreen = false
        record(CompletedStep(action: .type(text: text)), for: turn.assignmentID)
        record(CompletedStep(action: .enter), for: turn.assignmentID)
        turn.metrics.actions += 2
        if turn.firstPerformedAt == nil { turn.firstPerformedAt = clock.now() }
        try Task.checkCancellation()
        return true
    }

    /// Runs a phone request for a turn or local command. Its failure becomes a
    /// `TaskFailure.phone`; if the work was cancelled meanwhile, the result is discarded and
    /// `CancellationError` thrown.
    private func onPhone<T: Sendable>(_ request: @Sendable () async throws -> T) async throws -> T {
        do {
            let result = try await request()
            try Task.checkCancellation()
            return result
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw TaskFailure.phone(TaskFailure.describe(error))
        }
    }

    private func prepareObservationForModel(
        _ observation: Observation,
        instruction: String,
        forceScreenshot: Bool
    ) -> Observation {
        switch config.visionPolicy {
        case .always:
            return observation
        case .onDemand:
            if observation.needsScreenshot(instruction: instruction, forceScreenshot: forceScreenshot) {
                return observation
            }
            var stripped = observation
            stripped.jpeg = nil
            return stripped
        case .textOnly:
            if observation.elements.isEmpty || forceScreenshot {
                return observation
            }
            var stripped = observation
            stripped.jpeg = nil
            return stripped
        }
    }

    /// Resolves a semantic `tap_text "<label>"` action locally: checks the current trusted screen
    /// first, and after page-changing actions polls lightweight tree snapshots so multi-page plans
    /// execute on-phone without extra cloud model round trips.
    private func resolveTapText(
        _ label: String,
        currentObservation: Observation,
        trust: ScreenTrust
    ) async throws -> (element: ScreenElement, observation: Observation)? {
        if trust == .asObserved, let hit = currentObservation.bestMatch(forText: label) {
            return (hit, currentObservation)
        }
        // Screen changed (e.g. after open/tap): allow a short transition settle, then poll tree-only.
        if unsettledSince != nil && !lastTouchDrewItsScreen {
            try await clock.sleep(seconds: 0.18)
            try Task.checkCancellation()
        }
        var latest = try await onPhone { try await self.phone.observe(includeImage: false) }
        if let hit = latest.bestMatch(forText: label) {
            return (hit, latest)
        }
        // One brief retry in case the new page is still loading its controls.
        try await clock.sleep(seconds: 0.22)
        try Task.checkCancellation()
        latest = try await onPhone { try await self.phone.observe(includeImage: false) }
        if let hit = latest.bestMatch(forText: label) {
            return (hit, latest)
        }
        return nil
    }

    @discardableResult
    private func performTapText(
        _ tapAction: Action,
        originalAction: Action,
        originalLabel: String,
        decidedFrom observation: Observation,
        turn: inout Turn
    ) async throws -> Bool {
        let targetName = observation.target(of: tapAction)?.label ?? originalLabel
        do {
            try await phone.perform(tapAction, decidedFrom: observation)
        } catch {
            if Task.isCancelled {
                unsettledSince = clock.now()
                record(CompletedStep(action: originalAction, target: targetName,
                                     outcome: "interrupted; it may not have happened"),
                       for: turn.assignmentID)
                throw CancellationError()
            }
            if let recoverable = (error as? any RecoverablePhoneActionError)?.recoverableActionOutcome {
                let detail = TaskFailure.describe(recoverable)
                record(CompletedStep(action: originalAction, target: targetName,
                                     outcome: "failed: \(detail)"),
                       for: turn.assignmentID)
                turn.forceScreenshotNextLook = true
                turn.pendingRecoveryHint = "Tapping '\(targetName)' failed (\(detail)). Inspect the current screen and choose another visible control."
                return false
            }
            let failure = TaskFailure.phone(TaskFailure.describe(error))
            record(CompletedStep(action: originalAction, target: targetName,
                                 outcome: "failed: \(failure.detail)"),
                   for: turn.assignmentID)
            throw failure
        }
        unsettledSince = clock.now()
        lastTouchDrewItsScreen = false
        record(CompletedStep(action: originalAction, target: targetName), for: turn.assignmentID)
        turn.metrics.actions += 1
        if turn.firstPerformedAt == nil { turn.firstPerformedAt = clock.now() }
        try Task.checkCancellation()
        return true
    }

    /// Scrolls locally up to `maxScrolls` pages searching for a control matching `label`, so
    /// finding lower list items runs in one turn without cloud round trips on every scroll.
    private func resolveScrollToText(
        _ label: String,
        currentObservation: Observation,
        trust: ScreenTrust,
        turn: inout Turn,
        maxScrolls: Int = 5
    ) async throws -> (match: (element: ScreenElement, observation: Observation)?, scrolled: Bool) {
        if trust == .asObserved, let hit = currentObservation.bestMatch(forText: label) {
            return ((hit, currentObservation), false)
        }
        if unsettledSince != nil && !lastTouchDrewItsScreen {
            try await clock.sleep(seconds: 0.18)
            try Task.checkCancellation()
        }
        var latest = try await onPhone { try await self.phone.observe(includeImage: false) }
        if let hit = latest.bestMatch(forText: label) {
            return ((hit, latest), false)
        }
        var scrolled = false
        for _ in 0..<maxScrolls {
            if config.maxActions > 0, turn.metrics.actions >= config.maxActions {
                throw TaskFailure.limit("Stopped after \(config.maxActions) actions without finishing")
            }
            if hasPendingUserMessages(for: turn.assignmentID) {
                return (nil, scrolled)
            }
            let snapshot = latest
            try await onPhone { try await self.phone.perform(.swipe(.up), decidedFrom: snapshot) }
            unsettledSince = clock.now()
            lastTouchDrewItsScreen = false
            turn.metrics.actions += 1
            scrolled = true
            try await clock.sleep(seconds: 0.22)
            try Task.checkCancellation()
            let next = try await onPhone { try await self.phone.observe(includeImage: false) }
            if let hit = next.bestMatch(forText: label) {
                return ((hit, next), true)
            }
            if next.elements == latest.elements {
                break // Reached bottom of list.
            }
            latest = next
        }
        return (nil, scrolled)
    }

    /// Checks whether a tap (such as tapping a fake search button in Meituan/Taobao) opened a
    /// screen with an active keyboard or visible search/text field, focusing the field if needed.
    private func ensureTextInputReady(turn: inout Turn) async throws -> Observation? {
        if unsettledSince != nil && !lastTouchDrewItsScreen {
            try await clock.sleep(seconds: 0.18)
            try Task.checkCancellation()
        }
        let fresh = try await onPhone { try await self.phone.observe(includeImage: false) }
        if fresh.keyboardVisible {
            return fresh
        }
        if let field = fresh.elements.first(where: { $0.kind == "SearchField" })
            ?? fresh.elements.first(where: \.isTextInput) {
            if config.maxActions > 0, turn.metrics.actions >= config.maxActions {
                throw TaskFailure.limit("Stopped after \(config.maxActions) actions without finishing")
            }
            let focusTap = Action.tap(element: field.index)
            try await onPhone { try await self.phone.perform(focusTap, decidedFrom: fresh) }
            unsettledSince = clock.now()
            lastTouchDrewItsScreen = false
            record(CompletedStep(action: focusTap, target: field.label), for: turn.assignmentID)
            turn.metrics.actions += 1
            try await clock.sleep(seconds: 0.15)
            try Task.checkCancellation()
            return fresh
        }
        return nil
    }

    private func noteActionResult(before: Observation, after: Observation, turn: inout Turn) {
        let previousPoint = turn.missedPoint
        turn.missedPoint = nil
        guard assignment?.id == turn.assignmentID, let step = assignment?.history.last,
              step.outcome == "ok", let index = assignment?.history.indices.last else { return }

        if case .swipe(let direction) = step.action {
            if before.sameScrollContent(as: after) {
                let count = (turn.deadSwipe?.direction == direction) ? (turn.deadSwipe!.unchangedCount + 1) : 1
                turn.deadSwipe = DeadSwipe(direction: direction, unchangedCount: count)
                if count >= 2 {
                    assignment?.history[index].outcome = "reached end of scrollable content (screen unchanged after repeated swipe \(direction.rawValue)); do NOT swipe \(direction.rawValue) again"
                } else {
                    assignment?.history[index].outcome = "swipe sent, screen content unchanged (possible end of list)"
                }
            } else {
                turn.deadSwipe = nil
                if direction == .up, after.hasBottomScrollIndicator {
                    assignment?.history[index].outcome = "ok (bottom of list indicator visible on screen)"
                }
            }
            return
        }

        turn.deadSwipe = nil
        guard step.action.isTap || { if case .tapText = step.action { return true }; return false }() else { return }
        if let target = before.target(of: step.action), target.editorKind != nil {
            let opened = after.openedEditor(since: before)
            if !opened, before.appBundleID == after.appBundleID {
                turn.unconfirmedEditor = target
                turn.forceScreenshotNextLook = true
            }
            assignment?.history[index].outcome = opened
                ? "editor opened" : "touch sent, no editor visible; check the screen before continuing"
        } else if before.sameControls(as: after), ScreenTrust.asObserved.after(step.action, decidedFrom: before) == .unknown {
            assignment?.history[index].outcome = "touch sent, controls unchanged; do not blindly repeat"
            turn.forceScreenshotNextLook = true
            if case .tapPoint(let x, let y) = step.action, !before.keyboardVisible {
                turn.missedPoint = MissedPoint(x: x, y: y, previous: previousPoint)
            }
        }
    }

    private func recordManagedContextTurn(
        observation: Observation,
        historyStart: Int,
        turn: Turn
    ) {
        guard config.contextTokenBudget > 0,
              assignment?.id == turn.assignmentID,
              !turn.lastBatchEmittedActions.isEmpty else { return }
        let totalHistory = assignment?.history.count ?? 0
        let safeStart = min(max(0, historyStart), totalHistory)
        let outcomes = assignment.map { Array($0.history[safeStart...]) } ?? []
        assignment?.contextManager.recordTurn(
            observation: observation,
            assistantActions: turn.lastBatchEmittedActions,
            outcomes: outcomes,
            userMessage: turn.lastBatchDeliveredMessage
        )
    }

    /// Adds a step to the history of the assignment a turn belongs to. A turn that outlived its
    /// assignment (the user dismissed it) records nothing. Compacts very long in-memory histories
    /// automatically so unlimited tasks stay bounded in RAM.
    private func record(_ step: CompletedStep, for assignmentID: Int) {
        guard assignment?.id == assignmentID else { return }
        assignment?.history.append(step)
        let compactThreshold = 120
        let retainRecent = 40
        if let count = assignment?.history.count, count > compactThreshold {
            let dropCount = count - retainRecent
            let dropped = Array(assignment!.history.prefix(dropCount))
            assignment!.history.removeFirst(dropCount)
            assignment!.recordedHistoryCount = max(0, assignment!.recordedHistoryCount - dropCount)
            if let summary = SessionMemory.summarizeDroppedSteps(dropped, omittedCount: dropCount) {
                assignment!.archivedTaskSummaries.append(summary)
                if assignment!.archivedTaskSummaries.count > 4 {
                    assignment!.archivedTaskSummaries.removeFirst(assignment!.archivedTaskSummaries.count - 4)
                }
            }
        }
    }

    /// Marks an assignment as ended now, which starts its correction window.
    private func end(_ assignmentID: Int) {
        guard assignment?.id == assignmentID else { return }
        assignment?.endedAt = clock.now()
    }

    // MARK: - Looking

    /// The look a turn starts from: the glance taken during speech when it is fresh enough,
    /// otherwise a new observation. When the loop acted on the phone a moment ago and never
    /// waited for the result, the screen may still be moving, so no glance is trusted and the
    /// new observation is taken after settling.
    /// Reads the screen respecting `visionPolicy`: in `.textOnly` mode skips JPEG capture unless
    /// forced or the screen reports zero visible elements.
    private func observeScreen(forceScreenshot: Bool = false) async throws -> Observation {
        let wantImage = config.visionPolicy != .textOnly || forceScreenshot
        let seen = try await onPhone { try await self.phone.observe(includeImage: wantImage) }
        if !wantImage, seen.elements.isEmpty {
            return try await onPhone { try await self.phone.observe(includeImage: true) }
        }
        return seen
    }

    private func firstLook() async throws -> Observation {
        let glance = await collectGlance()
        try Task.checkCancellation()
        let now = clock.now()
        if let unsettledSince, now.timeIntervalSince(unsettledSince) < Self.unsettledWindow {
            return try await settledLook()
        } else if let glance, now.timeIntervalSince(glance.finishedAt) <= config.glanceFreshness {
            // Counted from when the look came back: a slow look (the Home Screen takes most of
            // a second) is no older than one made now would be.
            return glance.seen
        }
        return try await observeScreen()
    }

    /// Takes the glance, if there is one, waiting for it to finish so that two requests to the
    /// phone never overlap. Nil when there was no glance or it failed.
    private func collectGlance() async -> (seen: Observation, finishedAt: Date)? {
        guard let glance else { return nil }
        self.glance = nil
        return try? await glance.look.value
    }

    private func takeGlance() async throws -> (seen: Observation, finishedAt: Date) {
        defer { isGlancing = false }
        let wantImage = config.visionPolicy != .textOnly
        var seen = try await phone.observe(includeImage: wantImage)
        if !wantImage, seen.elements.isEmpty {
            seen = try await phone.observe(includeImage: true)
        }
        return (seen, clock.now())
    }
}

/// The instruction the loop is working on, kept after it ends so that a prompt follow-up can
/// correct it.
private struct Assignment {
    let id: Int
    /// The instruction lines from earlier utterances that the current one corrects; empty for
    /// a fresh task.
    var earlier = ""
    /// The utterance being worked on: its transcript so far while `isSpoken` is false.
    var spoken: String
    /// Whether the user has finished saying `spoken`.
    var isSpoken: Bool
    /// When they finished.
    var spokenAt: Date?
    /// Steps performed for this instruction across all of its turns, oldest first.
    var history: [CompletedStep] = []
    /// Rolled-up summaries of steps compacted out of `history` during ultra-long unlimited tasks.
    var archivedTaskSummaries: [String] = []
    /// Active multi-step checklist set by `plan "..."`, pinned near the top of prompts.
    var activePlan = ""
    /// Persistent working scratchpad populated by `note "..."` and script `collect`, never pruned.
    var scratchpad: [String] = []
    /// Number of steps already recorded into `SessionMemory` from earlier finished turns on this assignment.
    var recordedHistoryCount = 0
    /// Finished user utterances captured in parallel while a turn on this assignment is active.
    var pendingUserMessages: [String] = []
    /// Whether the on-demand Mini-DSL scripting & skill guide has been loaded for this assignment.
    var scriptGuideLoaded = false
    /// Managed three-tier multi-turn context for the underlying action model across this task.
    var contextManager = ActionContextManager()
    /// When the last turn ended; nil while one is running.
    var endedAt: Date?

    /// What the user asked for, with corrections on new lines.
    var instruction: String { earlier.isEmpty ? spoken : earlier + "\n" + spoken }

    mutating func appendNote(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !scratchpad.contains(cleaned) else { return }
        scratchpad.append(cleaned)
        if scratchpad.count > 40 {
            scratchpad.removeFirst(scratchpad.count - 40)
        }
    }

    func acceptsCorrection(at time: Date, window: TimeInterval) -> Bool {
        guard let endedAt else { return true }
        return time.timeIntervalSince(endedAt) <= window
    }
}

/// The state of one turn, owned by the task that runs it.
private struct Turn: Sendable {
    let serial: Int
    let assignmentID: Int
    /// The transcript that started the turn, shown as the status detail.
    let heard: String
    let startedAt: Date
    /// When the sentence ended; nil while a turn started early is still hearing it.
    var spokenAt: Date?
    /// Snapshot of `AgentLoop.memoryEpoch` when this turn started, preventing cleared-memory races.
    let memoryEpoch: Int
    /// Index in `assignment.history` where this turn's unrecorded steps begin.
    let historyStartIndex: Int
    /// Parallel user messages folded into this turn after delivery.
    var deliveredMessages: [String] = []
    /// Last non-empty foreground app bundle ID observed during this turn.
    var lastAppBundleID = ""
    /// Summary emitted by `.done`, if any.
    var doneSummary: String?
    var metrics: TaskMetrics
    var firstEmittedAt: Date?
    var firstPerformedAt: Date?
    var unconfirmedEditor: ScreenElement?
    var missedPoint: MissedPoint?
    var deadSwipe: DeadSwipe?
    /// The text of the turn's latest `say`.
    var answer: String?
    /// Whether the model has declared the instruction complete.
    var isDone = false
    /// When `true`, forces attaching a screenshot on the next cloud model call even in `.onDemand`/`.textOnly` mode.
    var forceScreenshotNextLook = false
    /// Consecutive batches whose mutating actions left screen controls unchanged.
    var unchangedScreenStreak = 0
    /// Whether the current batch performed at least one non-key mutating phone action.
    var lastBatchHadNonKeyMutation = false
    /// Whether the current batch executed a `swipe` action.
    var lastBatchWasSwipe = false
    /// Actions emitted by the model during the latest batch (recorded into `ActionContextManager`).
    var lastBatchEmittedActions: [Action] = []
    /// Any mid-task user message delivered on the latest batch.
    var lastBatchDeliveredMessage = ""
    /// Observation (respecting `visionPolicy`) that the model saw on the latest batch.
    var lastBatchRequestObservation: Observation?
    /// One-shot hint passed in `ModelRequest.recoveryHint` when stuck or verification failed.
    var pendingRecoveryHint = ""
    /// Most recent Mini-DSL script that completed cleanly in this turn (for skill saving).
    var lastSuccessfulScript: String?
}

/// A look at the screen taken while the user was still speaking.
private struct Glance {
    let startedAt: Date
    /// The look and when it came back.
    let look: Task<(seen: Observation, finishedAt: Date), Error>
}

/// Parsed saved skill ready for direct local execution inside `AgentLoop`.
private struct SkillExecution: Sendable {
    let name: String
    let source: String
    let statements: [ScriptEngine.Statement]
}
