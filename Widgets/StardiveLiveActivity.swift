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

private func isHighlightedReply(_ state: StardiveActivityAttributes.ContentState) -> Bool {
    state.isReply && state.countdown == nil && state.phase != .listening && state.phase != .error
}

private func stateTint(for state: StardiveActivityAttributes.ContentState) -> Color {
    if isHighlightedReply(state) { return .mint }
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
        isHighlightedReply(state) ? "bubble.left.and.text.bubble.right.fill" : state.phase.symbol
    }

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(stateTint(for: state))
            .contentTransition(.symbolEffect(.replace))
    }
}

/// Cancel while a risky action counts down; otherwise Stop, which ends the session.
private struct SessionButton: View {
    let state: StardiveActivityAttributes.ContentState

    var body: some View {
        if let seconds = state.countdown {
            Button(intent: CancelConfirmationIntent()) {
                Label("取消 (\(seconds))", systemImage: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .tint(.orange)
        } else {
            Button(intent: StopSessionIntent()) {
                Label("停止", systemImage: "stop.fill")
                    .font(.caption.weight(.semibold))
            }
            .tint(.red)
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
