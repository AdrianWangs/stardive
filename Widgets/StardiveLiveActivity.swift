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
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .activityBackgroundTint(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.92))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PhaseIcon(state: context.state)
                        .font(.title3.weight(.semibold))
                        .frame(width: 28, height: 28)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    IslandTrailingControls(state: context.state)
                        .padding(.trailing, 2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandBottomContent(state: context.state)
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                }
            } compactLeading: {
                PhaseIcon(state: context.state)
                    .font(.caption.weight(.semibold))
            } compactTrailing: {
                Text(compactLabel(for: context.state))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(stateTint(for: context.state))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: 84, alignment: .trailing)
            } minimal: {
                PhaseIcon(state: context.state)
                    .font(.caption2.weight(.semibold))
            }
            .keylineTint(stateTint(for: context.state))
        }
    }
}

private let mutedAmberTint = Color(red: 0.96, green: 0.68, blue: 0.14)

private func compactLabel(for state: StardiveActivityAttributes.ContentState) -> String {
    if let seconds = state.countdown {
        return "\(state.label) \(seconds)s"
    }
    if state.requiresManualApproval {
        return "待审批"
    }
    if state.needsHelp {
        return "需介入"
    }
    if isShowingMutedIndicator(state) {
        return "已静音"
    }
    return state.label
}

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

/// Compact top-right controls for the Dynamic Island expanded view so `.center` text never clips.
/// Full-width decision buttons for `requiresManualApproval` and `needsHelp` live in `.bottom`.
private struct IslandTrailingControls: View {
    let state: StardiveActivityAttributes.ContentState

    var body: some View {
        if state.requiresManualApproval {
            Text("待确认")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.orange.opacity(0.18), in: Capsule())
        } else if state.needsHelp {
            Text("待处理")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.yellow)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.yellow.opacity(0.18), in: Capsule())
        } else if let seconds = state.countdown {
            Button(intent: CancelConfirmationIntent()) {
                Text("取消 \(seconds)s")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.mini)
            .tint(.orange)
        } else {
            HStack(spacing: 6) {
                Button(intent: ToggleMicMuteIntent()) {
                    Image(systemName: state.isMicMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.caption.weight(.semibold))
                        .frame(width: 16, height: 16)
                        .accessibilityLabel(state.isMicMuted ? "恢复收音" : "静音麦克风")
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .controlSize(.mini)
                .tint(state.isMicMuted ? mutedAmberTint : Color.white.opacity(0.22))

                Button(intent: StopSessionIntent()) {
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.semibold))
                        .frame(width: 16, height: 16)
                        .accessibilityLabel("停止")
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .controlSize(.mini)
                .tint(.red)
            }
        }
    }
}

/// Full-width bottom content for Dynamic Island expanded view: clean reply text plus spacious
/// two-column action buttons whenever approval or manual intervention is needed.
private struct IslandBottomContent: View {
    let state: StardiveActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if state.isReply, !state.heard.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    if state.label != "AI 回复" {
                        Label("AI 回复", systemImage: "sparkles")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.mint)
                    }
                    Text(state.heard)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .lineLimit(4)
                        .minimumScaleFactor(0.9)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(bottomFallbackText)
                    .font(.footnote)
                    .foregroundStyle(state.requiresManualApproval || state.needsHelp ? .white : .white.opacity(0.72))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if state.requiresManualApproval {
                HStack(spacing: 8) {
                    Button(intent: ApproveRiskActionIntent()) {
                        Label("确认执行", systemImage: "checkmark")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(.green)

                    Button(intent: CancelConfirmationIntent()) {
                        Label("取消", systemImage: "xmark")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(.orange)
                }
            } else if state.needsHelp {
                HStack(spacing: 8) {
                    Button(intent: ResumeSessionIntent()) {
                        Label("已完成，继续", systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(.green)

                    Button(intent: StopSessionIntent()) {
                        Label("停止", systemImage: "stop.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(.red)
                }
            }
        }
    }

    private var bottomFallbackText: String {
        if !state.heard.isEmpty { return state.heard }
        if state.requiresManualApproval { return "请确认是否继续执行此不可逆操作。" }
        if state.needsHelp { return "请完成面容 ID、验证码或登录后点击继续。" }
        if state.isMicMuted { return "麦克风已静音，AI 正在安静执行任务。" }
        return "请说出你想做的事。"
    }
}

/// Lock Screen & Banner Live Activity card with full-width text and non-overlapping action buttons.
private struct ExpandedCard: View {
    let state: StardiveActivityAttributes.ContentState

    private var needsBottomActionBar: Bool {
        state.requiresManualApproval || state.needsHelp
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: state.isReply ? .top : .center, spacing: 12) {
                PhaseIcon(state: state)
                    .font(.title3.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(stateTint(for: state).opacity(0.16), in: Circle())

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(state.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if state.isReply, state.label != "AI 回复" {
                            Text("AI 回复")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.mint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.mint.opacity(0.16), in: Capsule())
                        }
                    }
                    if !state.heard.isEmpty {
                        Text(state.heard)
                            .font(.footnote)
                            .foregroundStyle(state.isReply || needsBottomActionBar ? .white.opacity(0.92) : .white.opacity(0.68))
                            .lineLimit(state.isReply ? 5 : 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !needsBottomActionBar {
                    IslandTrailingControls(state: state)
                }
            }

            if state.requiresManualApproval {
                HStack(spacing: 8) {
                    Button(intent: ApproveRiskActionIntent()) {
                        Label("确认执行", systemImage: "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(.green)

                    Button(intent: CancelConfirmationIntent()) {
                        Label("取消", systemImage: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(.orange)
                }
            } else if state.needsHelp {
                HStack(spacing: 8) {
                    Button(intent: ResumeSessionIntent()) {
                        Label("已完成，继续", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(.green)

                    Button(intent: StopSessionIntent()) {
                        Label("停止", systemImage: "stop.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(.red)
                }
            }
        }
    }
}
