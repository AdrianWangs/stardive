import Foundation
import UserNotifications

/// How Stardive surfaces an AI `say` reply while the user is looking at another app.
enum ReplyAlertMode: String, CaseIterable, Identifiable, Sendable {
    /// Expand the Dynamic Island via ActivityKit `AlertConfiguration` (zero notification permissions needed).
    case dynamicIsland
    /// Push a silent local notification banner showing the full reply text (without colliding with Dynamic Island alerts).
    case banner
    /// Expand the Dynamic Island AND deliver a silent full-text notification to Notification Center.
    case both
    /// Update the Dynamic Island silently without actively popping open.
    case silent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dynamicIsland: "灵动岛自动展开（推荐）"
        case .banner: "顶部通知横幅（显示全文）"
        case .both: "灵动岛 + 通知横幅"
        case .silent: "仅静默更新灵动岛"
        }
    }

    var shortTitle: String {
        switch self {
        case .dynamicIsland: "灵动岛自动展开"
        case .banner: "顶部通知横幅"
        case .both: "灵动岛 + 横幅"
        case .silent: "仅静默更新"
        }
    }

    var footer: String {
        switch self {
        case .dynamicIsland:
            "AI 发出回复时自动展开灵动岛显示正文，完全不遮挡屏幕点击；无需通知权限，在你说出下一句话前长按灵动岛可随时回看。"
        case .banner:
            "AI 回复时在屏幕顶部弹出无声通知横幅显示完整内容，不打断当前操作，下拉通知中心可随时查看长回复与历史记录。"
        case .both:
            "同时自动展开灵动岛并推送无声全文通知，兼顾即时弹出与长回复完整阅读。"
        case .silent:
            "仅静默更新灵动岛内容，不主动弹出；需要查看时可长按灵动岛。高风险操作倒计时仍会主动提醒。"
        }
    }

    var alertsDynamicIsland: Bool {
        self == .dynamicIsland || self == .both
    }

    var postsNotificationBanner: Bool {
        self == .banner || self == .both
    }
}

/// Posts lightweight, non-blocking local notification banners for AI `say` replies.
final class ReplyNotifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = ReplyNotifier()
    static let replyThreadIdentifier = "stardive-ai-reply"
    static let replyIdentifierPrefix = "stardive.reply."
    static let needHelpCategoryIdentifier = "stardive.category.needHelp"
    static let resumeHelpActionIdentifier = "stardive.action.resumeHelp"
    static let stopSessionActionIdentifier = "stardive.action.stopSession"
    static let needHelpNotificationIdentifier = "stardive.needHelp.active"
    static let riskApprovalCategoryIdentifier = "stardive.category.riskApproval"
    static let approveRiskActionIdentifier = "stardive.action.approveRisk"
    static let cancelRiskActionIdentifier = "stardive.action.cancelRisk"
    static let riskApprovalNotificationIdentifier = "stardive.riskApproval.active"

    private var delegateInstalled = false

    func installDelegate() {
        guard !delegateInstalled else { return }
        delegateInstalled = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        registerCategories(on: center)
    }

    private func registerCategories(on center: UNUserNotificationCenter) {
        let resumeAction = UNNotificationAction(
            identifier: Self.resumeHelpActionIdentifier,
            title: "继续执行",
            options: []
        )
        let stopAction = UNNotificationAction(
            identifier: Self.stopSessionActionIdentifier,
            title: "停止",
            options: [.destructive]
        )
        let helpCategory = UNNotificationCategory(
            identifier: Self.needHelpCategoryIdentifier,
            actions: [resumeAction, stopAction],
            intentIdentifiers: [],
            options: []
        )

        let approveRiskAction = UNNotificationAction(
            identifier: Self.approveRiskActionIdentifier,
            title: "确认执行",
            options: []
        )
        let cancelRiskAction = UNNotificationAction(
            identifier: Self.cancelRiskActionIdentifier,
            title: "取消",
            options: [.destructive]
        )
        let riskApprovalCategory = UNNotificationCategory(
            identifier: Self.riskApprovalCategoryIdentifier,
            actions: [approveRiskAction, cancelRiskAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([helpCategory, riskApprovalCategory])
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        case .denied:
            return false
        @unknown default:
            return false
        }
    }

    func postReply(_ text: String, sequence: Int, silent: Bool = true) async {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }

        let content = UNMutableNotificationContent()
        content.title = "AI 回复"
        content.body = cleaned
        content.sound = silent ? nil : .default
        content.threadIdentifier = Self.replyThreadIdentifier
        content.interruptionLevel = .active

        let request = UNNotificationRequest(
            identifier: "\(Self.replyIdentifierPrefix)\(sequence)",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    /// Posts an interactive local notification when `need_help` pauses a turn so the user can
    /// complete Face ID / CAPTCHA and tap "继续执行" right from the notification banner.
    func postNeedHelpRequest(_ reason: String) async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }

        let content = UNMutableNotificationContent()
        content.title = "Siri Auto 需要协助"
        content.body = reason.isEmpty ? "请完成当前验证后点击“继续执行”。" : reason
        content.sound = .default
        content.categoryIdentifier = Self.needHelpCategoryIdentifier
        content.interruptionLevel = .timeSensitive

        let request = UNNotificationRequest(
            identifier: Self.needHelpNotificationIdentifier,
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    func clearNeedHelpRequest() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.needHelpNotificationIdentifier])
    }

    /// Posts an interactive local notification banner when manual approval mode pauses before a
    /// final irreversible action, allowing one-tap Approve/Cancel without leaving the active app.
    func postRiskApprovalRequest(_ detail: String) async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }

        let content = UNMutableNotificationContent()
        content.title = "高风险操作待审批"
        content.body = detail.isEmpty ? "请确认是否继续执行此操作。" : detail
        content.sound = .default
        content.categoryIdentifier = Self.riskApprovalCategoryIdentifier
        content.interruptionLevel = .timeSensitive

        let request = UNNotificationRequest(
            identifier: Self.riskApprovalNotificationIdentifier,
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    func clearRiskApprovalRequest() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.riskApprovalNotificationIdentifier])
    }

    func clearDeliveredReplies() {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { notifications in
            let ids = notifications
                .map(\.request.identifier)
                .filter { $0.hasPrefix(Self.replyIdentifierPrefix) }
            guard !ids.isEmpty else { return }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    // Present reply banners cleanly even while Stardive itself is in the foreground.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.identifier.hasPrefix(Self.replyIdentifierPrefix) {
            completionHandler([.banner, .list])
        } else {
            completionHandler([.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        switch response.actionIdentifier {
        case Self.resumeHelpActionIdentifier:
            NotificationCenter.default.post(name: .stardiveResumeRequested, object: nil)
        case Self.stopSessionActionIdentifier:
            NotificationCenter.default.post(name: .stardiveStopRequested, object: nil)
        case Self.approveRiskActionIdentifier:
            NotificationCenter.default.post(name: .stardiveApproveRiskRequested, object: nil)
        case Self.cancelRiskActionIdentifier:
            NotificationCenter.default.post(name: .stardiveCancelRequested, object: nil)
        default:
            break
        }
        completionHandler()
    }
}
