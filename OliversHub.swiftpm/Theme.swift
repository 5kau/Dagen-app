import SwiftUI

enum Hub {
    static let g1 = Color(red: 0xEE/255, green: 0xF1/255, blue: 0xF6/255)
    static let g2 = Color(red: 0xA9/255, green: 0xB4/255, blue: 0xC6/255)
    static let blue = Color(red: 0, green: 0x71/255, blue: 0xE3/255)
    static let red = Color(red: 1, green: 0x3B/255, blue: 0x30/255)
    static let pink = Color(red: 0xFA/255, green: 0x2D/255, blue: 0x48/255)

    /// Lys flate inni kortene som også ser riktig ut i mørk modus.
    static func tile(_ lightAlpha: Double) -> Color {
        Color(uiColor: UIColor { t in
            t.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: min(0.14, lightAlpha / 4)) : UIColor(white: 1, alpha: lightAlpha)
        })
    }
}

/// Bakgrunnen følger tiden på dagen: varm morgen, Olivers lyse gradient midt på dagen, lilla skumring og blå natt.
/// I mørk modus brukes dype varianter av de samme tonene.
struct HubBackground: View {
    @Environment(\.colorScheme) private var scheme

    typealias RGB = (Double, Double, Double)
    struct Key { let hour: Double; let top: RGB; let bottom: RGB; let glow: Double }

    static func hex(_ v: Int) -> RGB { (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255) }

    static let light: [Key] = [
        .init(hour: 0,    top: hex(0xDCE1EC), bottom: hex(0x8D98AE), glow: 0.10),   // natt
        .init(hour: 5.5,  top: hex(0xDCE1EC), bottom: hex(0x8D98AE), glow: 0.10),
        .init(hour: 7.5,  top: hex(0xFBE8DA), bottom: hex(0xB7C1D4), glow: 0.55),   // morgen
        .init(hour: 10.5, top: hex(0xEEF1F6), bottom: hex(0xA9B4C6), glow: 0.35),   // dag (Olivers gradient)
        .init(hour: 16,   top: hex(0xEEF1F6), bottom: hex(0xA9B4C6), glow: 0.35),
        .init(hour: 19,   top: hex(0xEFE2EA), bottom: hex(0x9A9DBA), glow: 0.45),   // kveld
        .init(hour: 21.5, top: hex(0xDCE1EC), bottom: hex(0x8D98AE), glow: 0.10),
        .init(hour: 24,   top: hex(0xDCE1EC), bottom: hex(0x8D98AE), glow: 0.10),
    ]
    static let dark: [Key] = [
        .init(hour: 0,    top: hex(0x171B26), bottom: hex(0x06070B), glow: 0.04),
        .init(hour: 5.5,  top: hex(0x171B26), bottom: hex(0x06070B), glow: 0.04),
        .init(hour: 7.5,  top: hex(0x2C2630), bottom: hex(0x0E1016), glow: 0.10),
        .init(hour: 10.5, top: hex(0x222836), bottom: hex(0x0C0E14), glow: 0.08),
        .init(hour: 16,   top: hex(0x222836), bottom: hex(0x0C0E14), glow: 0.08),
        .init(hour: 19,   top: hex(0x2A2238), bottom: hex(0x0C0C14), glow: 0.10),
        .init(hour: 21.5, top: hex(0x171B26), bottom: hex(0x06070B), glow: 0.04),
        .init(hour: 24,   top: hex(0x171B26), bottom: hex(0x06070B), glow: 0.04),
    ]

    static func palette(_ date: Date, dark: Bool) -> (top: Color, bottom: Color, glow: Double) {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        let h = Double(c.hour ?? 12) + Double(c.minute ?? 0) / 60
        let keys = dark ? Self.dark : Self.light
        let i = max(0, (keys.lastIndex { $0.hour <= h } ?? 0))
        let a = keys[i], b = keys[min(i + 1, keys.count - 1)]
        let t = b.hour > a.hour ? (h - a.hour) / (b.hour - a.hour) : 0
        func mix(_ x: RGB, _ y: RGB) -> Color {
            Color(red: x.0 + (y.0 - x.0) * t, green: x.1 + (y.1 - x.1) * t, blue: x.2 + (y.2 - x.2) * t)
        }
        return (mix(a.top, b.top), mix(a.bottom, b.bottom), a.glow + (b.glow - a.glow) * t)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            let p = Self.palette(ctx.date, dark: scheme == .dark)
            ZStack {
                LinearGradient(colors: [p.top, p.bottom], startPoint: .top, endPoint: .bottom)
                // Et mykt lys øverst, som sola gjennom glass.
                RadialGradient(colors: [.white.opacity(p.glow), .clear], center: UnitPoint(x: 0.85, y: 0.0),
                               startRadius: 10, endRadius: 520)
            }
            .animation(.easeInOut(duration: 2), value: p.glow)
        }
        .ignoresSafeArea()
    }
}

/// Utseende valgt i ⚙︎: følg systemet, alltid lys eller alltid mørk.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { switch self { case .system: "Følg systemet"; case .light: "Lys"; case .dark: "Mørk" } }
    var scheme: ColorScheme? { switch self { case .system: nil; case .light: .light; case .dark: .dark } }
}

/// Husker hvilke kort som allerede har glidd inn, så animasjonen bare skjer første gang.
@MainActor enum AppearMemory { static var seen = Set<String>() }

/// Widget med ekte Liquid Glass (iOS 26).
struct GlassCard<Content: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    var glassTint: Color? = nil
    @ViewBuilder var content: Content
    @State private var shown = false
    @State private var delay: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(tint, in: .rect(cornerRadius: 7))
                Text(title).font(.headline)
                Spacer()
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(glassTint.map { Glass.regular.tint($0) } ?? .regular, in: .rect(cornerRadius: 28))
        .overlay {
            if let glassTint {
                RoundedRectangle(cornerRadius: 28).strokeBorder(glassTint.opacity(0.9), lineWidth: 1)
            }
        }
        // Kortene glir mykt inn etter hverandre første gang de vises.
        .opacity(shown ? 1 : 0)
        .offset(y: shown ? 0 : 18)
        .scaleEffect(shown ? 1 : 0.97, anchor: .top)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { y in
            if !shown { delay = min(max(Double(y) - 80, 0) / 2200, 0.35) }
        }
        .onAppear {
            if AppearMemory.seen.contains(title) { shown = true; return }
            AppearMemory.seen.insert(title)
            withAnimation(.spring(duration: 0.6, bounce: 0.18).delay(delay)) { shown = true }
        }
    }
}
