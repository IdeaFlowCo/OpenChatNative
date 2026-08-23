import SwiftUI

struct AvatarView: View {
    let title: String
    var isBot = false
    var size: CGFloat = 48

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Circle()
                .fill(gradient)
                .frame(width: size, height: size)
                .overlay {
                    Text(initials)
                        .font(.system(size: size * 0.34, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }

            if isBot {
                Image(systemName: "sparkles")
                    .font(.system(size: size * 0.22, weight: .bold))
                    .padding(4)
                    .background(.background, in: Circle())
                    .foregroundStyle(Color.accentColor)
            }
        }
        .accessibilityLabel(isBot ? "\(title), agent" : title)
    }

    private var initials: String {
        let parts = title.split(separator: " ")
        if parts.count >= 2 { return String(parts.prefix(2).compactMap(\.first)) }
        return String(title.prefix(2)).uppercased()
    }

    private var gradient: LinearGradient {
        let seed = title.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        let hue = Double(abs(seed % 360)) / 360
        return LinearGradient(
            colors: [Color(hue: hue, saturation: 0.62, brightness: 0.88), Color(hue: hue, saturation: 0.8, brightness: 0.62)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}
