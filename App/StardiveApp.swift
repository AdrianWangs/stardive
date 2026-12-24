import SwiftUI

@main
struct StardiveApp: App {
    @StateObject private var session = SessionController.shared

    init() {
        ReplyNotifier.shared.installDelegate()
        #if DEBUG
        DebugServer.shared.start()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(session)
                .preferredColorScheme(.dark)
        }
    }
}
