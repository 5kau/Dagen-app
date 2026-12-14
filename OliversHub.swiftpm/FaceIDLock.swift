import SwiftUI
import LocalAuthentication

/// Låser appen med Face ID (eller kode) når den åpnes og når du kommer tilbake til den.
struct LockGate<Content: View>: View {
    @AppStorage("faceid-lock") private var enabled = true
    @State private var locked = true
    @State private var trying = false
    @Environment(\.scenePhase) private var phase
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ZStack {
            content
            if enabled && locked {
                ZStack {
                    HubBackground()
                    Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
                    VStack(spacing: 16) {
                        Image(systemName: "faceid").font(.system(size: 56, weight: .light)).foregroundStyle(Hub.blue)
                        Text("Dagen er låst").font(.title3.bold())
                        Button("Lås opp") { Task { await unlock() } }
                            .buttonStyle(.glassProminent)
                    }
                }
                .transition(.opacity)
            }
        }
        .onChange(of: phase) { _, p in
            if p == .background { locked = true }
            if p == .active && locked && enabled { Task { await unlock() } }
        }
        .task { if enabled { await unlock() } else { locked = false } }
    }

    func unlock() async {
        guard !trying else { return }
        trying = true; defer { trying = false }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { withAnimation { locked = false }; return }
        if (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Lås opp Dagen")) == true {
            withAnimation(.snappy) { locked = false }
        }
    }
}
