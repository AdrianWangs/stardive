import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

@main
struct StardiveApp: App {
    @StateObject private var session = SessionController.shared
    @AppStorage("stardive.appearance") private var appearanceRaw = AppAppearance.system.rawValue

    init() {
        ReplyNotifier.shared.installDelegate()
        #if DEBUG
        DebugServer.shared.start()
        #endif
    }

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(session)
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}
