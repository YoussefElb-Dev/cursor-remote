import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Appearance preference persisted across launches. Defaults to Paper & Ink Light.
public enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .light: return "Paper"
        case .dark: return "Espresso"
        case .system: return "System"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
}

/// PocketIDE Minimalist Paper & Ink + Apple Liquid Glass Design System.
/// Light: warm alabaster #FAF9F5, pure white cards, hairline borders, terracotta #D97757.
/// Dark: warm charcoal-espresso #1B1A18, subtle #252421 cards, warm cream ink #F4F2EC.
public enum PocketTheme {
    private static func dynamic(light: (CGFloat, CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat, CGFloat)) -> Color {
        #if canImport(UIKit)
        return Color(UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
        #else
        return Color(red: light.0, green: light.1, blue: light.2, opacity: light.3)
        #endif
    }

    // MARK: - Surfaces
    public static let canvas = dynamic(
        light: (0.980, 0.976, 0.961, 1.0), // #FAF9F5 warm alabaster paper
        dark:  (0.106, 0.102, 0.094, 1.0)  // #1B1A18 warm charcoal espresso
    )
    public static let surface = dynamic(
        light: (1.000, 1.000, 1.000, 1.0), // #FFFFFF crisp paper card
        dark:  (0.145, 0.141, 0.129, 1.0)  // #252421 warm espresso card
    )
    public static let surfaceElevated = dynamic(
        light: (0.957, 0.949, 0.925, 1.0), // #F4F2EC soft warm stone
        dark:  (0.180, 0.176, 0.161, 1.0)  // #2E2D29 elevated espresso
    )
    public static let surfaceSubtle = dynamic(
        light: (0.937, 0.925, 0.898, 1.0), // #EFECE5 user pill / inset
        dark:  (0.216, 0.212, 0.192, 1.0)  // #373631 subtle inset
    )
    public static let terminalCanvas = Color(red: 0.114, green: 0.110, blue: 0.102) // #1D1C1A always rich espresso ink

    // MARK: - Borders
    public static let border = dynamic(
        light: (0.114, 0.110, 0.102, 0.09),
        dark:  (1.000, 0.984, 0.953, 0.10)
    )
    public static let borderStrong = dynamic(
        light: (0.114, 0.110, 0.102, 0.16),
        dark:  (1.000, 0.984, 0.953, 0.18)
    )

    // MARK: - Typography Ink
    public static let textPrimary = dynamic(
        light: (0.114, 0.110, 0.102, 1.0), // #1D1C1A deep charcoal ink
        dark:  (0.957, 0.949, 0.929, 1.0)  // #F4F2ED warm parchment ink
    )
    public static let textSecondary = dynamic(
        light: (0.431, 0.420, 0.392, 1.0), // #6E6B64 warm slate
        dark:  (0.663, 0.647, 0.616, 1.0)  // #A9A59D soft stone
    )
    public static let textTertiary = dynamic(
        light: (0.608, 0.592, 0.557, 1.0), // #9B978E quiet warm gray
        dark:  (0.471, 0.455, 0.424, 1.0)  // #78746C muted espresso
    )

    // MARK: - High-Contrast Primary Pill CTA (Claude / Cowork style)
    public static let inkButtonBg = dynamic(
        light: (0.114, 0.110, 0.102, 1.0),
        dark:  (0.957, 0.949, 0.929, 1.0)
    )
    public static let inkButtonFg = dynamic(
        light: (0.980, 0.976, 0.961, 1.0),
        dark:  (0.114, 0.110, 0.102, 1.0)
    )

    // MARK: - Semantic Accents (Restrained Editorial Palette)
    public static let accent = dynamic(
        light: (0.851, 0.467, 0.341, 1.0), // #D97757 Claude terracotta
        dark:  (0.875, 0.514, 0.392, 1.0)  // #DF8364 luminous terracotta
    )
    public static let accentSoft = accent.opacity(0.12)

    public static let emerald = dynamic(
        light: (0.184, 0.490, 0.341, 1.0), // #2F7D57 calm forest sage
        dark:  (0.349, 0.722, 0.525, 1.0)  // #59B886 crisp sage
    )
    public static let amber = dynamic(
        light: (0.769, 0.498, 0.090, 1.0), // #C47F17 warm ochre
        dark:  (0.902, 0.659, 0.271, 1.0)
    )
    public static let crimson = dynamic(
        light: (0.788, 0.271, 0.231, 1.0), // #C9453B editorial vermilion-red
        dark:  (0.890, 0.408, 0.373, 1.0)
    )
    public static let violet = dynamic(
        light: (0.482, 0.380, 0.722, 1.0),
        dark:  (0.651, 0.549, 0.878, 1.0)
    )

    public static let diffAddBg = dynamic(
        light: (0.184, 0.490, 0.341, 0.10),
        dark:  (0.184, 0.490, 0.341, 0.22)
    )
    public static let diffDelBg = dynamic(
        light: (0.788, 0.271, 0.231, 0.10),
        dark:  (0.788, 0.271, 0.231, 0.22)
    )

    // MARK: - Editorial Typography Scale (Refined 1x iOS Pro Proportions)
    public static func serif(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    public static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    public static func mono(_ size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

// MARK: - Haptics

public enum PocketHaptics {
    public static func light() {
        #if canImport(UIKit)
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
        #endif
    }

    public static func medium() {
        #if canImport(UIKit)
        let gen = UIImpactFeedbackGenerator(style: .medium)
        gen.impactOccurred()
        #endif
    }

    public static func success() {
        #if canImport(UIKit)
        let gen = UINotificationFeedbackGenerator()
        gen.notificationOccurred(.success)
        #endif
    }

    public static func warning() {
        #if canImport(UIKit)
        let gen = UINotificationFeedbackGenerator()
        gen.notificationOccurred(.warning)
        #endif
    }

    public static func error() {
        #if canImport(UIKit)
        let gen = UINotificationFeedbackGenerator()
        gen.notificationOccurred(.error)
        #endif
    }
}

// MARK: - Editorial Paper Card

public struct PaperCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var cornerRadius: CGFloat = 20
    var elevated: Bool = false

    public func body(content: Content) -> some View {
        content
            .background(elevated ? PocketTheme.surfaceElevated : PocketTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(PocketTheme.border, lineWidth: 0.8)
            )
            .shadow(
                color: Color.black.opacity(scheme == .dark ? 0.22 : 0.035),
                radius: 8,
                x: 0,
                y: 2
            )
    }
}

public extension View {
    func paperCard(cornerRadius: CGFloat = 20, elevated: Bool = false) -> some View {
        modifier(PaperCardModifier(cornerRadius: cornerRadius, elevated: elevated))
    }

    /// Backwards-compatible alias mapped to the new Paper & Ink card surface.
    func oledCard(cornerRadius: CGFloat = 20, elevated: Bool = false) -> some View {
        modifier(PaperCardModifier(cornerRadius: cornerRadius, elevated: elevated))
    }
}

// MARK: - Apple Liquid Glass Chrome

public struct LiquidGlassModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let shape: S
    var shadowRadius: CGFloat = 14

    public func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(
                        scheme == .dark
                            ? Color(red: 0.17, green: 0.16, blue: 0.15).opacity(0.42)
                            : Color.white.opacity(0.56)
                    )
                    // Subtle internal specular sheen mimicking curved glass refraction
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(scheme == .dark ? 0.16 : 0.72),
                                Color.white.opacity(0.0),
                                Color.white.opacity(scheme == .dark ? 0.05 : 0.22)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(scheme == .dark ? 0.34 : 0.92),
                            Color.white.opacity(scheme == .dark ? 0.08 : 0.28),
                            Color.black.opacity(scheme == .dark ? 0.35 : 0.08),
                            Color.white.opacity(scheme == .dark ? 0.20 : 0.65)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            }
            .shadow(color: Color.black.opacity(scheme == .dark ? 0.42 : 0.09), radius: shadowRadius, x: 0, y: 6)
            .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.04), radius: 2, x: 0, y: 1)
    }
}

public extension View {
    func liquidGlass<S: InsettableShape>(_ shape: S, shadowRadius: CGFloat = 14) -> some View {
        modifier(LiquidGlassModifier(shape: shape, shadowRadius: shadowRadius))
    }
}

public struct LiquidGlassButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

/// Circular Apple Liquid Glass icon button (used for the floating burger icon and top-right actions).
public struct LiquidGlassIconButton: View {
    let systemName: String
    var iconSize: CGFloat = 15
    var size: CGFloat = 40
    var tint: Color = PocketTheme.textPrimary
    var badgeCount: Int = 0
    let action: () -> Void

    public init(
        systemName: String,
        iconSize: CGFloat = 15,
        size: CGFloat = 40,
        tint: Color = PocketTheme.textPrimary,
        badgeCount: Int = 0,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.iconSize = iconSize
        self.size = size
        self.tint = tint
        self.badgeCount = badgeCount
        self.action = action
    }

    public var body: some View {
        Button {
            PocketHaptics.light()
            action()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: systemName)
                    .font(.system(size: iconSize, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: size, height: size)
                    .liquidGlass(Circle(), shadowRadius: 10)

                if badgeCount > 0 {
                    Circle()
                        .fill(PocketTheme.accent)
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(PocketTheme.canvas, lineWidth: 1.5))
                        .offset(x: -1, y: 1)
                }
            }
        }
        .buttonStyle(LiquidGlassButtonStyle())
    }
}

/// Pure vector 10-ray starburst shape (fully WidgetKit & Dynamic Island safe).
public struct EditorialStarburstShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let rays = 10
        let radius = min(rect.width, rect.height) * 0.5
        let innerR = radius * 0.22
        let outerR = radius * 0.92

        for i in 0..<rays {
            let angle = (Double(i) / Double(rays)) * (.pi * 2.0) - (.pi / 2.0)
            let lengthScale: CGFloat = (i % 2 == 0) ? 1.0 : 0.84
            path.move(to: CGPoint(
                x: center.x + CGFloat(cos(angle)) * innerR,
                y: center.y + CGFloat(sin(angle)) * innerR
            ))
            path.addLine(to: CGPoint(
                x: center.x + CGFloat(cos(angle)) * outerR * lengthScale,
                y: center.y + CGFloat(sin(angle)) * outerR * lengthScale
            ))
        }
        return path
    }
}

/// Minimalist 10-ray editorial terracotta starburst emblem (Claude-inspired vector mark).
public struct EditorialStarburst: View {
    var size: CGFloat = 24
    var color: Color = PocketTheme.accent

    public init(size: CGFloat = 24, color: Color = PocketTheme.accent) {
        self.size = size
        self.color = color
    }

    public var body: some View {
        EditorialStarburstShape()
            .stroke(color, style: StrokeStyle(lineWidth: max(1.4, size * 0.088), lineCap: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
