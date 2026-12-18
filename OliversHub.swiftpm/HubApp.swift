import SwiftUI

@main
struct HubApp: App {
    @Environment(\.scenePhase) private var phase
    @AppStorage("appearance") private var appearance = Appearance.system.rawValue

    init() {
        Background.register()
    }

    var body: some Scene {
        WindowGroup {
            LockGate { ContentView() }
                .preferredColorScheme(Appearance(rawValue: appearance)?.scheme)
        }
            .onChange(of: phase) { _, p in
                if p == .background { Background.scheduleAll() }
            }
    }
}
