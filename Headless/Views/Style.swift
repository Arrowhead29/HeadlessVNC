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

/// A computer's tile colour: each one is a three-stop gradient, light to dark.
enum TileColor: String, Codable, CaseIterable, Identifiable {
    case orange, blue, green, purple, teal, pink, red, yellow, graphite

    var id: String { rawValue }

    var name: String { rawValue.capitalized }

    var stops: [Color] {
        switch self {
        case .orange: return [Palette.ember, Palette.embers, Palette.coal]
        case .blue: return [Self.rgb(0.36, 0.64, 1.0), Self.rgb(0.10, 0.38, 0.92), Self.rgb(0.04, 0.16, 0.50)]
        case .green: return [Self.rgb(0.45, 0.88, 0.45), Self.rgb(0.13, 0.62, 0.30), Self.rgb(0.04, 0.30, 0.14)]
        case .purple: return [Self.rgb(0.72, 0.52, 1.0), Self.rgb(0.48, 0.24, 0.88), Self.rgb(0.22, 0.08, 0.48)]
        case .teal: return [Self.rgb(0.30, 0.85, 0.85), Self.rgb(0.05, 0.58, 0.65), Self.rgb(0.02, 0.28, 0.34)]
        case .pink: return [Self.rgb(1.0, 0.50, 0.70), Self.rgb(0.88, 0.20, 0.48), Self.rgb(0.48, 0.06, 0.24)]
        case .red: return [Self.rgb(1.0, 0.42, 0.38), Self.rgb(0.84, 0.14, 0.14), Self.rgb(0.45, 0.04, 0.06)]
        case .yellow: return [Self.rgb(1.0, 0.85, 0.32), Self.rgb(0.92, 0.62, 0.06), Self.rgb(0.52, 0.30, 0.02)]
        case .graphite: return [Self.rgb(0.62, 0.64, 0.68), Self.rgb(0.36, 0.38, 0.42), Self.rgb(0.14, 0.15, 0.17)]
        }
    }

    var gradient: LinearGradient {
        LinearGradient(colors: stops, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
        Color(red: r, green: g, blue: b)
    }
}

/// Icons to pick from for a computer's tile.
enum TileSymbol {
    static let standard = "desktopcomputer"
    static let all = [
        "desktopcomputer", "pc", "laptopcomputer", "macmini", "display", "server.rack",
        "gamecontroller.fill", "tv.fill", "house.fill", "briefcase.fill", "building.2.fill", "football.fill",
        "music.note", "film.fill", "paintbrush.fill", "hammer.fill",
    ]
}

/// The tile shown for a computer: a coloured "screen" with an icon, both picked per computer.
struct ComputerTile: View {
    var color: TileColor = .orange
    var symbol: String = TileSymbol.standard
    var symbolSize: CGFloat = 30

    var body: some View {
        ZStack {
            color.gradient
            RadialGradient(colors: [.white.opacity(0.28), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 220)
            Image(systemName: symbol)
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
