import SwiftUI

/// Vises mens huben henter data første gang.
struct SplashView: View {
    @State private var pulse = false
    var body: some View {
        ZStack {
            HubBackground()
            VStack(spacing: 18) {
                Image(systemName: "sparkles")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(Hub.blue)
                    .frame(width: 96, height: 96)
                    .glassEffect(.regular, in: .rect(cornerRadius: 26))
                    .scaleEffect(pulse ? 1.06 : 0.96)
                Text("Dagen").font(.title2.bold())
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Henter dagen din …").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { pulse = true } }
    }
}
