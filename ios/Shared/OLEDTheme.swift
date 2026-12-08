import SwiftUI

public enum AccentPreset: String, CaseIterable, Codable, Identifiable {
    case bioMint = "bioMint"
    case signalAmber = "signalAmber"
    case glacialIce = "glacialIce"
    case stealthMono = "stealthMono"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bioMint: return "Bio-Mint"
        case .signalAmber: return "Signal Amber"
        case .glacialIce: return "Glacial Ice"
        case .stealthMono: return "Stealth White"
        }
    }

    public var color: Color {
        switch self {
        case .bioMint: return OLEDTheme.bioMint
        case .signalAmber: return OLEDTheme.signalAmber
        case .glacialIce: return OLEDTheme.glacialIce
        case .stealthMono: return OLEDTheme.stealthWhite
        }
    }
}

public enum OLEDTheme {
    public static let pitchBlack = Color(red: 0.0, green: 0.0, blue: 0.0)
    public static let sidebarBg = Color(red: 12 / 255, green: 13 / 255, blue: 16 / 255)
    public static let surface = Color(red: 14 / 255, green: 15 / 255, blue: 19 / 255)
    public static let surfaceElevated = Color(red: 22 / 255, green: 24 / 255, blue: 30 / 255)
    public static let glassPill = Color(red: 23 / 255, green: 24 / 255, blue: 29 / 255)
    public static let userBubble = Color(red: 30 / 255, green: 32 / 255, blue: 39 / 255)
    public static let hairline = Color(red: 30 / 255, green: 32 / 255, blue: 40 / 255)
    public static let glassStroke = Color.white.opacity(0.11)
    public static let subtleStroke = Color.white.opacity(0.07)

    public static let textPrimary = Color(red: 245 / 255, green: 247 / 255, blue: 250 / 255)
    public static let textSecondary = Color(red: 146 / 255, green: 153 / 255, blue: 168 / 255)
    public static let textMuted = Color(red: 95 / 255, green: 102 / 255, blue: 116 / 255)

    public static let bioMint = Color(red: 0.0, green: 240 / 255, blue: 181 / 255)
    public static let signalAmber = Color(red: 1.0, green: 176 / 255, blue: 32 / 255)
    public static let crimson = Color(red: 1.0, green: 69 / 255, blue: 58 / 255)
    public static let glacialIce = Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)
    public static let stealthWhite = Color(red: 245 / 255, green: 247 / 255, blue: 250 / 255)
    public static let geminiSapphire = Color(red: 76 / 255, green: 141 / 255, blue: 246 / 255)
    public static let geminiIndigo = Color(red: 99 / 255, green: 102 / 255, blue: 241 / 255)

    public static func statusColor(for status: AgentTaskStatus, accent: Color = bioMint) -> Color {
        switch status {
        case .awaitingApproval: return signalAmber
        case .failed: return crimson
        case .cancelled, .idle: return textSecondary
        case .thinking, .streaming, .runningTool, .completed: return accent
        }
    }

    public static func riskColor(for risk: PermissionRiskLevel) -> Color {
        switch risk {
        case .readOnly: return bioMint
        case .fileEdit: return glacialIce
        case .network: return signalAmber
        case .destructiveShell: return crimson
        }
    }

    public static func voiceOrbGradient(accent: Color = bioMint) -> LinearGradient {
        LinearGradient(
            colors: [geminiSapphire, accent, geminiIndigo],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

public struct OLEDCardModifier: ViewModifier {
    public var borderColor: Color
    public var cornerRadius: CGFloat

    public init(borderColor: Color = OLEDTheme.hairline, cornerRadius: CGFloat = 16) {
        self.borderColor = borderColor
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        content
            .background(OLEDTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(borderColor, lineWidth: 1)
            )
    }
}

public struct OLEDGlassModifier: ViewModifier {
    public var cornerRadius: CGFloat
    public var strokeColor: Color

    public init(cornerRadius: CGFloat = 24, strokeColor: Color = OLEDTheme.glassStroke) {
        self.cornerRadius = cornerRadius
        self.strokeColor = strokeColor
    }

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(OLEDTheme.glassPill.opacity(0.94))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(strokeColor, lineWidth: 0.9)
            )
    }
}

public extension View {
    func oledCard(borderColor: Color = OLEDTheme.hairline, cornerRadius: CGFloat = 16) -> some View {
        modifier(OLEDCardModifier(borderColor: borderColor, cornerRadius: cornerRadius))
    }

    func oledGlass(cornerRadius: CGFloat = 24, strokeColor: Color = OLEDTheme.glassStroke) -> some View {
        modifier(OLEDGlassModifier(cornerRadius: cornerRadius, strokeColor: strokeColor))
    }
}
