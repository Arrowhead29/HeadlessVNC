import SwiftUI

// Shared look: Liquid Glass on iOS 26 and later, materials before that.

extension View {
    /// A floating rounded panel (status cards, transfer bar).
    @ViewBuilder
    func glassPanel(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.08)))
                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        }
    }

    /// A floating capsule (the session toolbar).
    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: Capsule())
        } else {
            self.background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        }
    }

    @ViewBuilder
    func prominentButtonStyle() -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    func secondaryButtonStyle() -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}

/// Headless's warm orange, used for computer tiles.
enum Palette {
    static let ember = Color(red: 1.0, green: 0.58, blue: 0.20)
    static let embers = Color(red: 0.86, green: 0.30, blue: 0.05)
    static let coal = Color(red: 0.55, green: 0.14, blue: 0.02)
}

/// The tile shown for a computer: a warm "screen" with a computer glyph.
struct ComputerTile: View {
    var symbolSize: CGFloat = 30

    var body: some View {
        ZStack {
            LinearGradient(colors: [Palette.ember, Palette.embers, Palette.coal],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [.white.opacity(0.28), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 220)
            Image(systemName: "desktopcomputer")
                .font(.system(size: symbolSize, weight: .regular))
                .foregroundStyle(.white.opacity(0.95))
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
        }
    }
}

/// An iOS Settings–style coloured icon square.
struct SettingsIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Cards that dip slightly while pressed.
struct PressableCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}
