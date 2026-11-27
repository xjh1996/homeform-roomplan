import SwiftUI

enum HomeStyle {
    static let background = Color(hex: 0xF4F5F1)
    static let ink = Color(hex: 0x17221E)
    static let muted = Color(hex: 0x89938C)
    static let green = Color(hex: 0xB7F36B)
    static let deepGreen = Color(hex: 0x34543D)
    static let paleGreen = Color(hex: 0xEDF4E8)
    static let line = Color(hex: 0xE6EAE5)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255,
                  green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: 1)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background(.white)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(HomeStyle.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.035), radius: 18, y: 7)
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 14, weight: .bold, design: .rounded)).foregroundStyle(HomeStyle.ink)
            if let subtitle { Text(subtitle).font(.system(size: 11)).foregroundStyle(HomeStyle.muted) }
        }
    }
}
