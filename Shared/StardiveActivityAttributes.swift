import ActivityKit
import Foundation

/// What the Dynamic Island and Lock Screen show while a session runs.
struct StardiveActivityAttributes: ActivityAttributes {
    enum Phase: String, Codable, Hashable {
        case listening, thinking, acting, confirming, done, error

        var symbol: String {
            switch self {
            case .listening: "waveform"
            case .thinking: "ellipsis"
            case .acting: "hand.tap.fill"
            case .confirming: "exclamationmark.circle.fill"
            case .done: "checkmark.circle.fill"
            case .error: "xmark.octagon.fill"
            }
        }
    }

    struct ContentState: Codable, Hashable {
        var phase: Phase
        /// One or two words for the compact island, such as "Listening" or "Typing".
        var label: String
        /// The latest thing the user said, an answer, or what is about to happen.
        var heard: String
        /// Whole seconds left before a risky action runs; nil when nothing is pending.
        var countdown: Int?
        /// True when `heard` carries an AI `say` reply rather than user speech or a status line.
        var isReply: Bool = false
        /// Monotonic counter incremented on each new AI `say` reply so every reply triggers an alert.
        var replySequence: Int = 0
        /// True when microphone/speech recognition is paused ("quiet work mode") while the session stays active.
        var isMicMuted: Bool = false
        /// True when the agent paused via `need_help` and is waiting for the user to tap Continue.
        var needsHelp: Bool = false
        /// True when a high-risk action is paused waiting for explicit Approve / Cancel buttons.
        var requiresManualApproval: Bool = false

        enum CodingKeys: String, CodingKey {
            case phase, label, heard, countdown, isReply, replySequence, isMicMuted, needsHelp, requiresManualApproval
        }

        init(
            phase: Phase,
            label: String,
            heard: String,
            countdown: Int? = nil,
            isReply: Bool = false,
            replySequence: Int = 0,
            isMicMuted: Bool = false,
            needsHelp: Bool = false,
            requiresManualApproval: Bool = false
        ) {
            self.phase = phase
            self.label = label
            self.heard = heard
            self.countdown = countdown
            self.isReply = isReply
            self.replySequence = replySequence
            self.isMicMuted = isMicMuted
            self.needsHelp = needsHelp
            self.requiresManualApproval = requiresManualApproval
        }

        /// Tolerates legacy cached Live Activity payloads that predate newer fields.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            phase = try container.decode(Phase.self, forKey: .phase)
            label = try container.decode(String.self, forKey: .label)
            heard = try container.decode(String.self, forKey: .heard)
            countdown = try container.decodeIfPresent(Int.self, forKey: .countdown)
            isReply = try container.decodeIfPresent(Bool.self, forKey: .isReply) ?? false
            replySequence = try container.decodeIfPresent(Int.self, forKey: .replySequence) ?? 0
            isMicMuted = try container.decodeIfPresent(Bool.self, forKey: .isMicMuted) ?? false
            needsHelp = try container.decodeIfPresent(Bool.self, forKey: .needsHelp) ?? false
            requiresManualApproval = try container.decodeIfPresent(Bool.self, forKey: .requiresManualApproval) ?? false
        }
    }

    var startedAt: Date
}
