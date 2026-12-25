import AppKit
import MedDRACore
import SwiftUI

enum SeverityLevel: CaseIterable {
    case p0, p1, p2, p3, ok
}

struct SemanticStyle {
    let fg: Color
    let bg: Color
    let border: Color
}

struct LevelBadgeStyle {
    let bg: Color
    let fg: Color
    let border: Color?
}

extension NSColor {
    static func fromToken(_ raw: String) -> NSColor {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") {
            let hex = String(trimmed.dropFirst())
            var value: UInt64 = 0
            Scanner(string: hex).scanHexInt64(&value)
            if hex.count == 6 {
                let r = CGFloat((value >> 16) & 0xFF) / 255.0
                let g = CGFloat((value >> 8) & 0xFF) / 255.0
                let b = CGFloat(value & 0xFF) / 255.0
                return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
            } else if hex.count == 8 {
                let r = CGFloat((value >> 24) & 0xFF) / 255.0
                let g = CGFloat((value >> 16) & 0xFF) / 255.0
                let b = CGFloat((value >> 8) & 0xFF) / 255.0
                let a = CGFloat(value & 0xFF) / 255.0
                return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
            }
        }
        if trimmed.lowercased().hasPrefix("rgba("), trimmed.hasSuffix(")") {
            let inner = trimmed.dropFirst(5).dropLast()
            let parts = inner.split(separator: ",").compactMap {
                Double($0.trimmingCharacters(in: .whitespaces))
            }
            if parts.count == 4 {
                return NSColor(
                    srgbRed: CGFloat(parts[0] / 255.0),
                    green: CGFloat(parts[1] / 255.0),
                    blue: CGFloat(parts[2] / 255.0),
                    alpha: CGFloat(parts[3])
                )
            }
        }
        return .labelColor
    }
}

extension Color {
    static func fromToken(_ raw: String) -> Color {
        Color(nsColor: NSColor.fromToken(raw))
    }
}

struct AppPalette {
    let scheme: ColorScheme
    var isDark: Bool { scheme == .dark }

    // MARK: Surfaces
    var canvas: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.bg.canvas : ThemeTokens.themes.light.bg.canvas)
    }
    var dataSurface: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.bg.dataSurface : ThemeTokens.themes.light.bg.dataSurface)
    }
    var dataSubtle: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.bg.dataSubtle : ThemeTokens.themes.light.bg.dataSubtle)
    }
    var elevated: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.bg.elevated : ThemeTokens.themes.light.bg.elevated)
    }

    // MARK: Glass tokens
    var chromeBg: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.glass.chromeBg : ThemeTokens.themes.light.glass.chromeBg)
    }
    var cardGradient: [Color] {
        let stops = isDark ? ThemeTokens.themes.dark.glass.cardGradient : ThemeTokens.themes.light.glass.cardGradient
        return stops.map(Color.fromToken)
    }
    var thinGlassBg: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.glass.thinBg : ThemeTokens.themes.light.glass.thinBg)
    }
    var rimBorder: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.glass.rimBorder : ThemeTokens.themes.light.glass.rimBorder)
    }
    var specularHighlight: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.glass.specularHighlight : ThemeTokens.themes.light.glass.specularHighlight)
    }

    // MARK: Borders
    var borderSubtle: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.border.subtle : ThemeTokens.themes.light.border.subtle)
    }
    var borderStrong: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.border.strong : ThemeTokens.themes.light.border.strong)
    }
    var divider: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.border.divider : ThemeTokens.themes.light.border.divider)
    }

    // MARK: Ink
    var inkPrimary: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.ink.primary : ThemeTokens.themes.light.ink.primary)
    }
    var inkBody: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.ink.body : ThemeTokens.themes.light.ink.body)
    }
    var inkMuted: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.ink.muted : ThemeTokens.themes.light.ink.muted)
    }
    var inkTertiary: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.ink.tertiary : ThemeTokens.themes.light.ink.tertiary)
    }

    // MARK: Interactive (Kangzhe Luminous Amber KV v1.1)
    var primary: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.primary : ThemeTokens.themes.light.interactive.primary)
    }
    var primaryGradientStart: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.primaryGradientStart : ThemeTokens.themes.light.interactive.primaryGradientStart)
    }
    var primaryGradientEnd: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.primaryGradientEnd : ThemeTokens.themes.light.interactive.primaryGradientEnd)
    }
    var primaryHover: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.primaryHover : ThemeTokens.themes.light.interactive.primaryHover)
    }
    var primaryActive: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.primaryActive : ThemeTokens.themes.light.interactive.primaryActive)
    }
    var onPrimary: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.onPrimary : ThemeTokens.themes.light.interactive.onPrimary)
    }
    var textAccent: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.textAccent : ThemeTokens.themes.light.interactive.textAccent)
    }
    var textAccentHover: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.textAccentHover : ThemeTokens.themes.light.interactive.textAccentHover)
    }
    var primaryTint: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.tint : ThemeTokens.themes.light.interactive.tint)
    }
    var focusRing: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.focusRing : ThemeTokens.themes.light.interactive.focusRing)
    }
    var rowHover: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.rowHover : ThemeTokens.themes.light.interactive.rowHover)
    }
    var rowSelected: Color {
        Color.fromToken(isDark ? ThemeTokens.themes.dark.interactive.rowSelected : ThemeTokens.themes.light.interactive.rowSelected)
    }

    // MARK: High-contrast semantic helpers (VIS-01: disabled buttons, highlight, selected sublabel)
    var primaryDisabledBg: Color { Color.fromToken(isDark ? "#2B251B" : "#F4E4C8") }
    var primaryDisabledBorder: Color { Color.fromToken(isDark ? "#4A3D28" : "#E5C794") }
    var primaryDisabledFg: Color { Color.fromToken(isDark ? "#C4AE84" : "#5C431C") }

    var secondaryDisabledBg: Color { Color.fromToken(isDark ? "#1B1F28" : "#F6F8FA") }
    var secondaryDisabledBorder: Color { Color.fromToken(isDark ? "#262C38" : "#E5E9EF") }
    var secondaryDisabledFg: Color { Color.fromToken(isDark ? "#969FAD" : "#596069") }

    var ghostDisabledFg: Color { Color.fromToken(isDark ? "#8E96A4" : "#64676B") }

    var highlightBg: Color { Color.fromToken(isDark ? "#523B14" : "#FDE68A") }
    var highlightFg: Color { inkPrimary }

    // MARK: AppKit NSColor helpers (zero color drift for NSTableView)
    var nsPrimaryDisabledBg: NSColor { NSColor.fromToken(isDark ? "#2B251B" : "#F4E4C8") }
    var nsPrimaryDisabledBorder: NSColor { NSColor.fromToken(isDark ? "#4A3D28" : "#E5C794") }
    var nsPrimaryDisabledFg: NSColor { NSColor.fromToken(isDark ? "#C4AE84" : "#5C431C") }

    var nsSecondaryDisabledBg: NSColor { NSColor.fromToken(isDark ? "#1B1F28" : "#F6F8FA") }
    var nsSecondaryDisabledBorder: NSColor { NSColor.fromToken(isDark ? "#262C38" : "#E5E9EF") }
    var nsSecondaryDisabledFg: NSColor { NSColor.fromToken(isDark ? "#969FAD" : "#596069") }

    var nsSelectedSubLabel: NSColor { isDark ? nsInkBody : nsInkMuted }

    var nsCanvas: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.bg.canvas : ThemeTokens.themes.light.bg.canvas)
    }
    var nsDataSurface: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.bg.dataSurface : ThemeTokens.themes.light.bg.dataSurface)
    }
    var nsDataSubtle: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.bg.dataSubtle : ThemeTokens.themes.light.bg.dataSubtle)
    }
    var nsBorderSubtle: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.border.subtle : ThemeTokens.themes.light.border.subtle)
    }
    var nsBorderStrong: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.border.strong : ThemeTokens.themes.light.border.strong)
    }
    var nsInkPrimary: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.ink.primary : ThemeTokens.themes.light.ink.primary)
    }
    var nsInkBody: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.ink.body : ThemeTokens.themes.light.ink.body)
    }
    var nsInkMuted: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.ink.muted : ThemeTokens.themes.light.ink.muted)
    }
    var nsInkTertiary: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.ink.tertiary : ThemeTokens.themes.light.ink.tertiary)
    }
    var nsPrimary: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.interactive.primary : ThemeTokens.themes.light.interactive.primary)
    }
    var nsTextAccent: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.interactive.textAccent : ThemeTokens.themes.light.interactive.textAccent)
    }
    var nsTextAccentHover: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.interactive.textAccentHover : ThemeTokens.themes.light.interactive.textAccentHover)
    }
    var nsRowHover: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.interactive.rowHover : ThemeTokens.themes.light.interactive.rowHover)
    }
    var nsRowSelected: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.interactive.rowSelected : ThemeTokens.themes.light.interactive.rowSelected)
    }
    var nsPrimaryTint: NSColor {
        NSColor.fromToken(isDark ? ThemeTokens.themes.dark.interactive.tint : ThemeTokens.themes.light.interactive.tint)
    }

    func nsSemantic(_ level: SeverityLevel) -> (fg: NSColor, bg: NSColor, border: NSColor) {
        if isDark {
            switch level {
            case .p0: return (NSColor.fromToken(ThemeTokens.themes.dark.semantic.p0.fg), NSColor.fromToken(ThemeTokens.themes.dark.semantic.p0.bg), NSColor.fromToken(ThemeTokens.themes.dark.semantic.p0.border))
            case .p1: return (NSColor.fromToken(ThemeTokens.themes.dark.semantic.p1.fg), NSColor.fromToken(ThemeTokens.themes.dark.semantic.p1.bg), NSColor.fromToken(ThemeTokens.themes.dark.semantic.p1.border))
            case .p2: return (NSColor.fromToken(ThemeTokens.themes.dark.semantic.p2.fg), NSColor.fromToken(ThemeTokens.themes.dark.semantic.p2.bg), NSColor.fromToken(ThemeTokens.themes.dark.semantic.p2.border))
            case .p3: return (NSColor.fromToken(ThemeTokens.themes.dark.semantic.p3.fg), NSColor.fromToken(ThemeTokens.themes.dark.semantic.p3.bg), NSColor.fromToken(ThemeTokens.themes.dark.semantic.p3.border))
            case .ok: return (NSColor.fromToken(ThemeTokens.themes.dark.semantic.ok.fg), NSColor.fromToken(ThemeTokens.themes.dark.semantic.ok.bg), NSColor.fromToken(ThemeTokens.themes.dark.semantic.ok.border))
            }
        } else {
            switch level {
            case .p0: return (NSColor.fromToken(ThemeTokens.themes.light.semantic.p0.fg), NSColor.fromToken(ThemeTokens.themes.light.semantic.p0.bg), NSColor.fromToken(ThemeTokens.themes.light.semantic.p0.border))
            case .p1: return (NSColor.fromToken(ThemeTokens.themes.light.semantic.p1.fg), NSColor.fromToken(ThemeTokens.themes.light.semantic.p1.bg), NSColor.fromToken(ThemeTokens.themes.light.semantic.p1.border))
            case .p2: return (NSColor.fromToken(ThemeTokens.themes.light.semantic.p2.fg), NSColor.fromToken(ThemeTokens.themes.light.semantic.p2.bg), NSColor.fromToken(ThemeTokens.themes.light.semantic.p2.border))
            case .p3: return (NSColor.fromToken(ThemeTokens.themes.light.semantic.p3.fg), NSColor.fromToken(ThemeTokens.themes.light.semantic.p3.bg), NSColor.fromToken(ThemeTokens.themes.light.semantic.p3.border))
            case .ok: return (NSColor.fromToken(ThemeTokens.themes.light.semantic.ok.fg), NSColor.fromToken(ThemeTokens.themes.light.semantic.ok.bg), NSColor.fromToken(ThemeTokens.themes.light.semantic.ok.border))
            }
        }
    }

    // MARK: Brand Icon Family (ultra-low frequency)
    var brandGradientStart: Color { Color.fromToken(ThemeTokens.brandFamily.iconGradientStart) }
    var brandGradientEnd: Color { Color.fromToken(ThemeTokens.brandFamily.iconGradientEnd) }
    var brandAnchor: Color { Color.fromToken(ThemeTokens.brandFamily.brandAnchor) }

    // MARK: Shadow RGB
    var shadowBase: Color {
        let rgb = isDark ? ThemeTokens.themes.dark.shadow.rgb : ThemeTokens.themes.light.shadow.rgb
        return Color(
            .sRGB,
            red: Double(rgb[0]) / 255.0,
            green: Double(rgb[1]) / 255.0,
            blue: Double(rgb[2]) / 255.0,
            opacity: 1.0
        )
    }

    // MARK: Semantic alerts (P0-P3 & OK)
    func semantic(_ level: SeverityLevel) -> SemanticStyle {
        if isDark {
            switch level {
            case .p0:
                return SemanticStyle(
                    fg: Color.fromToken(ThemeTokens.themes.dark.semantic.p0.fg),
                    bg: Color.fromToken(ThemeTokens.themes.dark.semantic.p0.bg),
                    border: Color.fromToken(ThemeTokens.themes.dark.semantic.p0.border)
                )
            case .p1:
                return SemanticStyle(
                    fg: Color.fromToken(ThemeTokens.themes.dark.semantic.p1.fg),
                    bg: Color.fromToken(ThemeTokens.themes.dark.semantic.p1.bg),
                    border: Color.fromToken(ThemeTokens.themes.dark.semantic.p1.border)
                )
            case .p2:
                return SemanticStyle(
                    fg: Color.fromToken(ThemeTokens.themes.dark.semantic.p2.fg),
                    bg: Color.fromToken(ThemeTokens.themes.dark.semantic.p2.bg),
                    border: Color.fromToken(ThemeTokens.themes.dark.semantic.p2.border)
                )
            case .p3:
                return SemanticStyle(
                    fg: Color.fromToken(ThemeTokens.themes.dark.semantic.p3.fg),
                    bg: Color.fromToken(ThemeTokens.themes.dark.semantic.p3.bg),
                    border: Color.fromToken(ThemeTokens.themes.dark.semantic.p3.border)
                )
            case .ok:
                return SemanticStyle(
                    fg: Color.fromToken(ThemeTokens.themes.dark.semantic.ok.fg),
                    bg: Color.fromToken(ThemeTokens.themes.dark.semantic.ok.bg),
                    border: Color.fromToken(ThemeTokens.themes.dark.semantic.ok.border)
                )
            }
        } else {
            switch level {
            case .p0:
                return SemanticStyle(
                    fg: Color.fromToken(ThemeTokens.themes.light.semantic.p0.fg),
                    bg: Color.fromToken(ThemeTokens.themes.light.semantic.p0.bg),
                    border: Color.fromToken(ThemeTokens.themes.light.semantic.p0.border)
                )
            case .p1:
                return SemanticStyle(
                    fg: Color.fromToken(ThemeTokens.themes.light.semantic.p1.fg),
                    bg: Color.fromToken(ThemeTokens.themes.light.semantic.p1.bg),
                    border: Color.fromToken(ThemeTokens.themes.light.semantic.p1.border)
                )
            case .p2:
                return SemanticStyle(
                    fg: Color.fromToken(ThemeTokens.themes.light.semantic.p2.fg),
                    bg: Color.fromToken(ThemeTokens.themes.light.semantic.p2.bg),
                    border: Color.fromToken(ThemeTokens.themes.light.semantic.p2.border)
                )
            case .p3:
                return SemanticStyle(
                    fg: Color.fromToken(ThemeTokens.themes.light.semantic.p3.fg),
                    bg: Color.fromToken(ThemeTokens.themes.light.semantic.p3.bg),
                    border: Color.fromToken(ThemeTokens.themes.light.semantic.p3.border)
                )
            case .ok:
                return SemanticStyle(
                    fg: Color.fromToken(ThemeTokens.themes.light.semantic.ok.fg),
                    bg: Color.fromToken(ThemeTokens.themes.light.semantic.ok.bg),
                    border: Color.fromToken(ThemeTokens.themes.light.semantic.ok.border)
                )
            }
        }
    }

    // MARK: MedDRA 5-level warm brown + SMQ slate blue
    func levelStyle(_ level: TermLevel) -> LevelBadgeStyle {
        func make(bg: String, fg: String, border: String) -> LevelBadgeStyle {
            LevelBadgeStyle(
                bg: Color.fromToken(bg),
                fg: Color.fromToken(fg),
                border: border.isEmpty ? nil : Color.fromToken(border)
            )
        }
        if isDark {
            switch level {
            case .soc: return make(bg: ThemeTokens.meddraLevels.dark.SOC.background, fg: ThemeTokens.meddraLevels.dark.SOC.foreground, border: ThemeTokens.meddraLevels.dark.SOC.border)
            case .hlgt: return make(bg: ThemeTokens.meddraLevels.dark.HLGT.background, fg: ThemeTokens.meddraLevels.dark.HLGT.foreground, border: ThemeTokens.meddraLevels.dark.HLGT.border)
            case .hlt: return make(bg: ThemeTokens.meddraLevels.dark.HLT.background, fg: ThemeTokens.meddraLevels.dark.HLT.foreground, border: ThemeTokens.meddraLevels.dark.HLT.border)
            case .pt: return make(bg: ThemeTokens.meddraLevels.dark.PT.background, fg: ThemeTokens.meddraLevels.dark.PT.foreground, border: ThemeTokens.meddraLevels.dark.PT.border)
            case .llt: return make(bg: ThemeTokens.meddraLevels.dark.LLT.background, fg: ThemeTokens.meddraLevels.dark.LLT.foreground, border: ThemeTokens.meddraLevels.dark.LLT.border)
            }
        } else {
            switch level {
            case .soc: return make(bg: ThemeTokens.meddraLevels.light.SOC.background, fg: ThemeTokens.meddraLevels.light.SOC.foreground, border: ThemeTokens.meddraLevels.light.SOC.border)
            case .hlgt: return make(bg: ThemeTokens.meddraLevels.light.HLGT.background, fg: ThemeTokens.meddraLevels.light.HLGT.foreground, border: ThemeTokens.meddraLevels.light.HLGT.border)
            case .hlt: return make(bg: ThemeTokens.meddraLevels.light.HLT.background, fg: ThemeTokens.meddraLevels.light.HLT.foreground, border: ThemeTokens.meddraLevels.light.HLT.border)
            case .pt: return make(bg: ThemeTokens.meddraLevels.light.PT.background, fg: ThemeTokens.meddraLevels.light.PT.foreground, border: ThemeTokens.meddraLevels.light.PT.border)
            case .llt: return make(bg: ThemeTokens.meddraLevels.light.LLT.background, fg: ThemeTokens.meddraLevels.light.LLT.foreground, border: ThemeTokens.meddraLevels.light.LLT.border)
            }
        }
    }

    var smqBadgeStyle: LevelBadgeStyle {
        if isDark {
            let b = ThemeTokens.meddraLevels.dark.SMQ.border
            return LevelBadgeStyle(
                bg: Color.fromToken(ThemeTokens.meddraLevels.dark.SMQ.background),
                fg: Color.fromToken(ThemeTokens.meddraLevels.dark.SMQ.foreground),
                border: b.isEmpty ? nil : Color.fromToken(b)
            )
        } else {
            let b = ThemeTokens.meddraLevels.light.SMQ.border
            return LevelBadgeStyle(
                bg: Color.fromToken(ThemeTokens.meddraLevels.light.SMQ.background),
                fg: Color.fromToken(ThemeTokens.meddraLevels.light.SMQ.foreground),
                border: b.isEmpty ? nil : Color.fromToken(b)
            )
        }
    }

    // MARK: Radii & Chrome Metrics (single source, GEOM-01/02)
    static let radiusXS = CGFloat(ThemeTokens.radiusPx.xs)
    static let radiusSM = CGFloat(ThemeTokens.radiusPx.sm)
    static let radiusMD = CGFloat(ThemeTokens.radiusPx.md)
    static let radiusLG = CGFloat(ThemeTokens.radiusPx.lg)
    static let radiusPill = CGFloat(ThemeTokens.radiusPx.pill)

    static let toolbarControlHeight = CGFloat(ThemeTokens.geometry.toolbarControlHeightPx)
    static let toolbarControlRadius = CGFloat(ThemeTokens.geometry.toolbarControlRadiusPx)
    static let formControlHeight = CGFloat(ThemeTokens.geometry.formControlHeightPx)
    static let formControlRadius = CGFloat(ThemeTokens.geometry.formControlRadiusPx)

    static let toolbarHeight = CGFloat(ThemeTokens.chrome.toolbarHeightPx)
    static let outerPadding = CGFloat(ThemeTokens.chrome.outerPaddingPx)
    static let buttonHeight = CGFloat(ThemeTokens.chrome.buttonHeightPx)
    static let sidebarWidth: CGFloat = 208

    // MARK: Typography (modern system sans + SF Mono tabular-nums)
    static func titleFont(weight: Font.Weight = .semibold) -> Font {
        .system(size: CGFloat(ThemeTokens.typography.sizesPx.title), weight: weight, design: .default)
    }
    static func sectionFont(weight: Font.Weight = .semibold) -> Font {
        .system(size: CGFloat(ThemeTokens.typography.sizesPx.section), weight: weight, design: .default)
    }
    static func bodyFont(weight: Font.Weight = .regular) -> Font {
        .system(size: CGFloat(ThemeTokens.typography.sizesPx.body), weight: weight, design: .default)
    }
    static func compactFont(weight: Font.Weight = .regular) -> Font {
        .system(size: CGFloat(ThemeTokens.typography.sizesPx.compact), weight: weight, design: .default)
    }
    static func microFont(weight: Font.Weight = .medium) -> Font {
        .system(size: CGFloat(ThemeTokens.typography.sizesPx.micro), weight: weight, design: .default)
    }
    static func codeFont(size: CGFloat = CGFloat(ThemeTokens.typography.sizesPx.compact), weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced).monospacedDigit()
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = AppPalette(scheme: .light)
}

extension EnvironmentValues {
    var palette: AppPalette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}
