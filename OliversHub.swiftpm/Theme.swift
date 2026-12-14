import SwiftUI

enum Hub {
    static let g1 = Color(red: 0xEE/255, green: 0xF1/255, blue: 0xF6/255)
    static let g2 = Color(red: 0xA9/255, green: 0xB4/255, blue: 0xC6/255)
    static let blue = Color(red: 0, green: 0x71/255, blue: 0xE3/255)
    static let red = Color(red: 1, green: 0x3B/255, blue: 0x30/255)
    static let pink = Color(red: 0xFA/255, green: 0x2D/255, blue: 0x48/255)
}

struct HubBackground: View {
    var body: some View {
        LinearGradient(colors: [Hub.g1, Hub.g2], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}

/// Widget med ekte Liquid Glass (iOS 26).
struct GlassCard<Content: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    var glassTint: Color? = nil
    @ViewBuilder var content: Content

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
    }
}
