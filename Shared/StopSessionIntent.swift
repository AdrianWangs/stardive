import AppIntents
import Foundation

extension Notification.Name {
    static let stardiveStopRequested = Notification.Name("stardive.stopRequested")
    static let stardiveCancelRequested = Notification.Name("stardive.cancelRequested")
    static let stardiveToggleMicMuteRequested = Notification.Name("stardive.toggleMicMuteRequested")
    static let stardiveResumeRequested = Notification.Name("stardive.resumeRequested")
}

/// The Stop button in the Dynamic Island. A LiveActivityIntent runs in the app's process, so
/// posting here reaches the running session without bringing the app to the front.
struct StopSessionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "停止 Siri Auto"
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .stardiveStopRequested, object: nil)
        return .result()
    }
}

/// The Cancel button shown while a risky action counts down.
struct CancelConfirmationIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "取消 Siri Auto 操作"
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .stardiveCancelRequested, object: nil)
        return .result()
    }
}

/// Toggles microphone / speech recognition mute ("quiet work mode") silently without foregrounding the app.
struct ToggleMicMuteIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "静音或恢复 Siri Auto 麦克风"
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .stardiveToggleMicMuteRequested, object: nil)
        return .result()
    }
}

/// Resumes an active turn paused by `need_help` after the user completes Face ID, login, or CAPTCHA.
struct ResumeSessionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "继续执行 Siri Auto 任务"
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .stardiveResumeRequested, object: nil)
        return .result()
    }
}
