import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct StardiveWidgetsBundle: WidgetBundle {
    var body: some Widget {
        StardiveLiveActivity()
    }
}

struct StardiveLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StardiveActivityAttributes.self) { context in
            ExpandedCard(state: context.state)
                .padding(16)
                .activityBackgroundTint(.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PhaseIcon(state: context.state)
                        .font(.title2)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.label)
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    SessionButton(state: context.state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.isReply, !context.state.heard.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            if context.state.label != "AI 回复" {
                                Label("AI 回复", systemImage: "sparkles")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.mint)
                            }
                            Text(context.state.heard)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(5)
                                .minimumScaleFactor(0.9)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                    } else {
                        Text(context.state.heard.isEmpty ? "请说出你想做的事。" : context.state.heard)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                    }
                }
            } compactLeading: {
                PhaseIcon(state: context.state)
            } compactTrailing: {
                Text(context.state.countdown.map { "\(context.state.label) \($0)" } ?? context.state.label)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: 92)
            } minimal: {
                PhaseIcon(state: context.state)
            }
            .keylineTint(stateTint(for: context.state))
        }
    }
}

private let mutedAmberTint = Color(red: 0.96, green: 0.68, blue: 0.14)

private func isHighlightedReply(_ state: StardiveActivityAttributes.ContentState) -> Bool {
    state.isReply
        && !state.requiresManualApproval
        && state.countdown == nil
        && state.phase != .listening
        && state.phase != .error
        && state.phase != .confirming
}

private func isShowingMutedIndicator(_ state: StardiveActivityAttributes.ContentState) -> Bool {
    state.isMicMuted
        && !state.needsHelp
        && !state.requiresManualApproval
        && state.countdown == nil
        && state.phase != .confirming
        && state.phase != .error
        && !isHighlightedReply(state)
}

private func stateTint(for state: StardiveActivityAttributes.ContentState) -> Color {
    if state.requiresManualApproval { return .orange }
    if state.needsHelp { return .yellow }
    if isHighlightedReply(state) { return .mint }
    if isShowingMutedIndicator(state) { return mutedAmberTint }
    switch state.phase {
    case .listening: return .cyan
    case .thinking: return .indigo
    case .acting: return .blue
    case .confirming: return .orange
    case .done: return .green
    case .error: return .red
    }
}

private struct PhaseIcon: View {
    let state: StardiveActivityAttributes.ContentState

    private var symbol: String {
        if state.requiresManualApproval { return "exclamationmark.shield.fill" }
        if state.needsHelp { return "hand.raised.fill" }
        if isHighlightedReply(state) { return "bubble.left.and.text.bubble.right.fill" }
        if isShowingMutedIndicator(state) { return "mic.slash.fill" }
        return state.phase.symbol
    }

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(stateTint(for: state))
            .contentTransition(.symbolEffect(.replace))
    }
}

/// Approve/Cancel for manual high-risk approval; Resume/Stop for `need_help`; Cancel during countdown;
/// otherwise Mute/Unmute + Stop.
private struct SessionButton: View {
    let state: StardiveActivityAttributes.ContentState

    var body: some View {
        if state.requiresManualApproval {
            HStack(spacing: 6) {
                Button(intent: ApproveRiskActionIntent()) {
                    Label("确认执行", systemImage: "checkmark")
                        .font(.caption.weight(.semibold))
                }
                .tint(.green)

                Button(intent: CancelConfirmationIntent()) {
                    Label("取消", systemImage: "xmark")
                        .font(.caption.weight(.semibold))
                }
                .tint(.orange)
            }
        } else if state.needsHelp {
            HStack(spacing: 6) {
                Button(intent: ResumeSessionIntent()) {
                    Label("继续", systemImage: "play.fill")
                        .font(.caption.weight(.semibold))
                }
                .tint(.green)

                Button(intent: StopSessionIntent()) {
                    Label("停止", systemImage: "stop.fill")
                        .font(.caption.weight(.semibold))
                }
                .tint(.red)
            }
        } else if let seconds = state.countdown {
            Button(intent: CancelConfirmationIntent()) {
                Label("取消 (\(seconds))", systemImage: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .tint(.orange)
        } else {
            HStack(spacing: 6) {
                Button(intent: ToggleMicMuteIntent()) {
                    Image(systemName: state.isMicMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.caption.weight(.semibold))
                        .accessibilityLabel(state.isMicMuted ? "恢复收音" : "静音麦克风")
                }
                .tint(state.isMicMuted ? mutedAmberTint : .gray)

                Button(intent: StopSessionIntent()) {
                    Label("停止", systemImage: "stop.fill")
                        .font(.caption.weight(.semibold))
                }
                .tint(.red)
            }
        }
    }
}

private struct ExpandedCard: View {
    let state: StardiveActivityAttributes.ContentState

    var body: some View {
        HStack(alignment: state.isReply ? .top : .center, spacing: 12) {
            PhaseIcon(state: state)
                .font(.title2)
                .padding(.top, state.isReply ? 2 : 0)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(state.label)
                        .font(.headline)
                        .foregroundStyle(.white)
                    if state.isReply, state.label != "AI 回复" {
                        Text("AI 回复")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.mint)
                    }
                }
                if !state.heard.isEmpty {
                    Text(state.heard)
                        .font(.subheadline)
                        .foregroundStyle(state.isReply ? .white : .white.opacity(0.7))
                        .lineLimit(state.isReply ? 6 : 3)
                }
            }
            Spacer()
            SessionButton(state: state)
        }
    }
}
