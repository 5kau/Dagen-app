import SwiftUI

@main
struct HubApp: App {
    @Environment(\.scenePhase) private var phase

    init() {
        Background.register()
    }

    var body: some Scene {
        WindowGroup { LockGate { ContentView() } }
            .onChange(of: phase) { _, p in
                if p == .background { Background.scheduleAll() }
            }
    }
}
