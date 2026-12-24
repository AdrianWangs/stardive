import ActivityKit
import Foundation

/// Pure decision for whether a Live Activity update should actively pop open the Dynamic Island.
struct IslandAlertDecision: Equatable {
    enum Kind: Equatable {
        case countdown
        case approval
        case reply
        case help
    }

    let kind: Kind
    let title: String
    let body: String

    var configuration: AlertConfiguration {
        AlertConfiguration(
            title: LocalizedStringResource(stringLiteral: title),
            body: LocalizedStringResource(stringLiteral: body),
            sound: .default
        )
    }
}

/// Owns the session's Live Activity and keeps updates serialized and within system rate limits.
@MainActor
final class IslandController {
    typealias State = StardiveActivityAttributes.ContentState

    struct PendingReply: Equatable {
        let sequence: Int
        let text: String
    }

    /// Minimum time an AI `say` reply stays undisturbed on the Dynamic Island before routine
    /// updates (like returning to "聆听中" or next action labels) replace it.
    static let minimumReplyHoldDuration: TimeInterval = 5.0

    /// Shortest gap between two routine ActivityKit updates (avoids ActivityKit rate-throttling
    /// during rapid local continuous batches like `open -> tap_text -> tap_text -> type -> enter`).
    static let minimumRoutineInterval: TimeInterval = 0.40

    private var activity: Activity<StardiveActivityAttributes>?
    private var shown: State?
    private var wanted: State?
    private var flush: Task<Void, Never>?
    private var isSending = false
    private var lastUpdate = Date.distantPast
    private var replyHoldUntil = Date.distantPast
    private var lastAlertedReplySequence = 0
    private var pendingReply: PendingReply?
    var alertsOnReply = true
    private(set) var updatesSent = 0
    private(set) var lastError = ""

    var isShowing: Bool {
        guard let activity else { return false }
        return activity.activityState == .active
    }

    var currentActivityID: String? {
        activity?.id
    }

    static func resolveAlert(
        wanted: State,
        shown: State?,
        pendingReply: PendingReply?,
        lastAlertedReplySequence: Int,
        alertsOnReply: Bool
    ) -> (decision: IslandAlertDecision?, consumedReplySequence: Int?) {
        let approvalBegan = wanted.requiresManualApproval && shown?.requiresManualApproval != true
        let countdownBegan = wanted.countdown != nil && shown?.countdown == nil
        let helpBegan = wanted.needsHelp && shown?.needsHelp != true
        let latestReplySequence = max(
            pendingReply?.sequence ?? 0,
            wanted.isReply ? wanted.replySequence : 0
        )
        let hasUnalertedReply = latestReplySequence > lastAlertedReplySequence

        if approvalBegan {
            let decision = IslandAlertDecision(
                kind: .approval,
                title: "Siri Auto 待审批",
                body: wanted.heard.isEmpty ? "高风险操作等待你确认执行。" : wanted.heard
            )
            return (decision, hasUnalertedReply ? latestReplySequence : nil)
        }

        if countdownBegan {
            let decision = IslandAlertDecision(
                kind: .countdown,
                title: "Siri Auto",
                body: wanted.heard
            )
            return (decision, hasUnalertedReply ? latestReplySequence : nil)
        }

        if helpBegan {
            let decision = IslandAlertDecision(
                kind: .help,
                title: "Siri Auto 需要协助",
                body: wanted.heard.isEmpty ? "请完成验证后点击继续。" : wanted.heard
            )
            return (decision, hasUnalertedReply ? latestReplySequence : nil)
        }

        if hasUnalertedReply {
            let text = pendingReply?.text ?? (wanted.isReply ? wanted.heard : "")
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard alertsOnReply, !trimmed.isEmpty else {
                return (nil, latestReplySequence)
            }
            let decision = IslandAlertDecision(
                kind: .reply,
                title: "AI 回复",
                body: trimmed
            )
            return (decision, latestReplySequence)
        }

        return (nil, nil)
    }

    /// Computes how long to wait before sending `wanted`, respecting both ActivityKit's routine
    /// rate throttle and the 5-second AI reply hold window (unless preempted by a new reply,
    /// high-risk countdown/approval, help request, or error).
    static func delayBeforeSending(
        wanted: State,
        shown: State?,
        pendingReply: PendingReply?,
        lastAlertedReplySequence: Int,
        lastUpdate: Date,
        replyHoldUntil: Date,
        now: Date
    ) -> TimeInterval {
        let hasNewReply = (pendingReply?.sequence ?? 0) > lastAlertedReplySequence
            || (wanted.isReply && wanted.replySequence > lastAlertedReplySequence)
        let isUrgentCountdown = wanted.countdown != nil
        let isManualApproval = wanted.requiresManualApproval
        let isHelp = wanted.needsHelp
        let isError = wanted.phase == .error
        let muteChanged = shown != nil && wanted.isMicMuted != shown?.isMicMuted

        if hasNewReply || isUrgentCountdown || isManualApproval || isHelp || isError || muteChanged {
            // Still enforce a tiny 80ms floor so consecutive XPC updates never collide.
            return max(0, 0.08 - now.timeIntervalSince(lastUpdate))
        }

        let routineWait = max(0, minimumRoutineInterval - now.timeIntervalSince(lastUpdate))
        let holdWait = max(0, replyHoldUntil.timeIntervalSince(now))
        return max(routineWait, holdWait)
    }

    /// Ends lingering Live Activities left behind after a force-quit or crash (excluding an
    /// active activity owned by the current session so cold-launch cleanup never kills a fresh one).
    static func endAllOrphanedActivities(excluding activeID: String? = nil) async {
        for old in Activity<StardiveActivityAttributes>.activities where old.id != activeID {
            await old.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Synchronously requests (or reuses) the Live Activity BEFORE any `await` suspension point,
    /// which Apple requires for background `AudioRecordingIntent` execution, and cleans up older
    /// orphaned activities asynchronously afterward.
    func startImmediate(_ state: State) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            lastError = "灵动岛（实时活动）已关闭，请在系统设置中为 Siri Auto 开启实时活动。"
            return
        }
        if let existing = activity, existing.activityState == .active {
            lastError = ""
            set(state)
            let keepID = existing.id
            Task { await Self.endAllOrphanedActivities(excluding: keepID) }
            return
        }
        do {
            let created = try Activity.request(
                attributes: StardiveActivityAttributes(startedAt: .now),
                content: ActivityContent(state: state, staleDate: nil)
            )
            activity = created
            shown = state
            wanted = state
            isSending = false
            lastAlertedReplySequence = state.replySequence
            pendingReply = nil
            replyHoldUntil = .distantPast
            lastUpdate = .now
            lastError = ""
            let keepID = created.id
            Task { await Self.endAllOrphanedActivities(excluding: keepID) }
        } catch {
            lastError = "无法启动灵动岛：\(error.localizedDescription)"
        }
    }

    func start(_ state: State) async {
        startImmediate(state)
    }

    func set(_ state: State) {
        guard activity != nil else { return }
        let isNewReply = state.isReply
            && state.replySequence > lastAlertedReplySequence
            && !state.heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isNewReply {
            pendingReply = PendingReply(sequence: state.replySequence, text: state.heard)
        }
        let muteChanged = state.isMicMuted != wanted?.isMicMuted
        guard state != wanted || pendingReply != nil else { return }
        wanted = state
        scheduleFlush(preemptIfUrgent: isNewReply || state.countdown != nil || state.requiresManualApproval || state.needsHelp || state.phase == .error || muteChanged)
    }

    func end(showing final: State? = nil) async {
        flush?.cancel()
        flush = nil
        pendingReply = nil
        lastAlertedReplySequence = 0
        replyHoldUntil = .distantPast
        isSending = false
        guard let activity else { return }
        self.activity = nil
        let content = final.map { ActivityContent(state: $0, staleDate: nil) }
        await activity.end(content, dismissalPolicy: final == nil ? .immediate : .after(.now + 3))
        shown = nil
        wanted = nil
    }

    private func scheduleFlush(preemptIfUrgent: Bool) {
        // Never start a second concurrent `activity.update`; once the active send finishes it
        // automatically reschedules if `wanted` changed meanwhile.
        guard !isSending, let wanted else { return }
        if preemptIfUrgent {
            flush?.cancel()
            flush = nil
        }
        guard flush == nil else { return }
        let wait = Self.delayBeforeSending(
            wanted: wanted,
            shown: shown,
            pendingReply: pendingReply,
            lastAlertedReplySequence: lastAlertedReplySequence,
            lastUpdate: lastUpdate,
            replyHoldUntil: replyHoldUntil,
            now: .now
        )
        flush = Task { [weak self] in
            if wait > 0 {
                try? await Task.sleep(for: .seconds(wait))
            }
            guard !Task.isCancelled else { return }
            await self?.send()
        }
    }

    private func send() async {
        flush = nil
        guard !isSending, let activity, let target = wanted, target != shown || pendingReply != nil else { return }

        let resolution = Self.resolveAlert(
            wanted: target,
            shown: shown,
            pendingReply: pendingReply,
            lastAlertedReplySequence: lastAlertedReplySequence,
            alertsOnReply: alertsOnReply
        )

        // If a brand-new AI reply was captured in `pendingReply` right before a routine follow-up
        // (like `tap` or `listening`) overwrote `wanted`, render the reply cleanly as "AI 回复"
        // during the 5-second hold instead of losing it to the follow-up status!
        let stateToSend: State
        if resolution.decision?.kind == .reply, let pending = pendingReply, !target.isReply || target.label != "AI 回复" {
            stateToSend = State(
                phase: .done,
                label: "AI 回复",
                heard: pending.text,
                countdown: nil,
                isReply: true,
                replySequence: pending.sequence,
                isMicMuted: target.isMicMuted
            )
        } else {
            stateToSend = target
        }

        if let consumed = resolution.consumedReplySequence {
            lastAlertedReplySequence = max(lastAlertedReplySequence, consumed)
            if let pending = pendingReply, pending.sequence <= lastAlertedReplySequence {
                pendingReply = nil
            }
        }

        isSending = true
        await activity.update(
            ActivityContent(state: stateToSend, staleDate: nil),
            alertConfiguration: resolution.decision?.configuration
        )
        isSending = false
        shown = stateToSend
        lastUpdate = .now
        updatesSent += 1

        if resolution.decision?.kind == .reply || (stateToSend.isReply && stateToSend.label == "AI 回复" && resolution.consumedReplySequence != nil) {
            replyHoldUntil = lastUpdate.addingTimeInterval(Self.minimumReplyHoldDuration)
        } else if resolution.decision?.kind == .countdown || resolution.decision?.kind == .approval || resolution.decision?.kind == .help || stateToSend.phase == .error {
            replyHoldUntil = .distantPast
        }

        // If a newer state arrived while the update was in flight (or we rendered the held reply
        // ahead of a routine follow-up), schedule the follow-up once the hold/rate window clears.
        if self.wanted != shown || pendingReply != nil {
            let muteChanged = self.wanted?.isMicMuted != shown?.isMicMuted
            scheduleFlush(preemptIfUrgent: pendingReply != nil || self.wanted?.countdown != nil || self.wanted?.requiresManualApproval == true || self.wanted?.needsHelp == true || self.wanted?.phase == .error || muteChanged)
        }
    }
}
