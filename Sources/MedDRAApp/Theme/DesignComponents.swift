import MedDRACore
import SwiftUI

// MARK: - Brand Icon (Amber rounded square + white-line MedDRA hierarchy & lens)
struct BrandIconMark: View {
    @Environment(\.palette) private var palette
    var size: CGFloat = 28

    var body: some View {
        let corner = size * (185.0 / 824.0)
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [palette.brandGradientStart, palette.brandGradientEnd],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Canvas { context, canvasSize in
                let s = min(canvasSize.width, canvasSize.height) / 824.0
                let stroke = StrokeStyle(lineWidth: 44 * s, lineCap: .round, lineJoin: .round)
                let lensStroke = StrokeStyle(lineWidth: 48 * s, lineCap: .round, lineJoin: .round)

                func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(x: x * s, y: y * s)
                }

                // Shift from 1024-canvas coords matching assets/app-icon.svg (center around 412,412)
                var tree = Path()
                tree.move(to: p(412, 232))
                tree.addLine(to: p(412, 310))
                tree.move(to: p(235, 310))
                tree.addLine(to: p(589, 310))
                tree.move(to: p(235, 310))
                tree.addLine(to: p(235, 390))
                tree.move(to: p(589, 310))
                tree.addLine(to: p(589, 376))

                let topNode = CGRect(x: (412 - 64) * s, y: (168 - 64) * s, width: 128 * s, height: 128 * s)
                let leftNode = CGRect(x: (235 - 64) * s, y: (456 - 64) * s, width: 128 * s, height: 128 * s)
                let lens = CGRect(x: (589 - 80) * s, y: (456 - 80) * s, width: 160 * s, height: 160 * s)

                var handle = Path()
                handle.move(to: p(646, 513))
                handle.addLine(to: p(706, 573))

                context.stroke(tree, with: .color(.white), style: stroke)
                context.stroke(Path(ellipseIn: topNode), with: .color(.white), style: stroke)
                context.stroke(Path(ellipseIn: leftNode), with: .color(.white), style: stroke)
                context.stroke(Path(ellipseIn: lens), with: .color(.white), style: stroke)
                context.stroke(handle, with: .color(.white), style: lensStroke)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: palette.brandGradientEnd.opacity(palette.isDark ? 0.35 : 0.24), radius: size * 0.14, x: 0, y: size * 0.06)
        .accessibilityHidden(true)
    }
}

// MARK: - LG-01 Liquid Glass Shell Surface (no edge bars, no nested blur)
enum GlassSurfaceStyle {
    case chrome
    case card
    case thin
}

struct GlassSurface<Content: View>: View {
    @Environment(\.palette) private var palette
    let style: GlassSurfaceStyle
    let cornerRadius: CGFloat
    let shadowEnabled: Bool
    @ViewBuilder let content: () -> Content

    init(
        _ style: GlassSurfaceStyle = .card,
        cornerRadius: CGFloat = AppPalette.radiusLG,
        shadowEnabled: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.style = style
        self.cornerRadius = cornerRadius
        self.shadowEnabled = shadowEnabled
        self.content = content
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            content()
                .background {
                    glassBackdrop(shape: shape)
                        .glassEffect(.regular, in: shape)
                }
                .overlay {
                    rimAndHighlight(shape: shape)
                }
                .clipShape(shape)
                .shadow(
                    color: shadowEnabled ? palette.shadowBase.opacity(palette.isDark ? 0.32 : 0.08) : .clear,
                    radius: style == .card ? 18 : 8,
                    x: 0,
                    y: style == .card ? 8 : 2
                )
        } else {
            content()
                .background {
                    ZStack {
                        shape.fill(.regularMaterial)
                        glassBackdrop(shape: shape)
                    }
                }
                .overlay {
                    rimAndHighlight(shape: shape)
                }
                .clipShape(shape)
                .shadow(
                    color: shadowEnabled ? palette.shadowBase.opacity(palette.isDark ? 0.30 : 0.08) : .clear,
                    radius: style == .card ? 16 : 6,
                    x: 0,
                    y: style == .card ? 6 : 2
                )
        }
    }

    @ViewBuilder
    private func glassBackdrop(shape: RoundedRectangle) -> some View {
        switch style {
        case .chrome:
            shape.fill(palette.chromeBg)
        case .card:
            shape.fill(
                LinearGradient(
                    colors: palette.cardGradient,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        case .thin:
            shape.fill(palette.thinGlassBg)
        }
    }

    @ViewBuilder
    private func rimAndHighlight(shape: RoundedRectangle) -> some View {
        if style == .chrome {
            EmptyView()
        } else {
            shape.strokeBorder(palette.rimBorder, lineWidth: 1)
                .overlay(alignment: .top) {
                    GeometryReader { geo in
                        Capsule()
                            .fill(palette.specularHighlight.opacity(palette.isDark ? 0.55 : 0.72))
                            .frame(width: min(geo.size.width * 0.28, 120), height: 1)
                            .position(x: geo.size.width * 0.5, y: 0.75)
                    }
                    .allowsHitTesting(false)
                }
        }
    }
}

// MARK: - LG-01 High-Scatter Opaque Data Reading Surface
struct DataReadingSurface<Content: View>: View {
    @Environment(\.palette) private var palette
    let cornerRadius: CGFloat
    let subtle: Bool
    @ViewBuilder let content: () -> Content

    init(
        cornerRadius: CGFloat = AppPalette.radiusLG,
        subtle: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.subtle = subtle
        self.content = content
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content()
            .background(subtle ? palette.dataSubtle : palette.dataSurface, in: shape)
            .overlay(shape.strokeBorder(palette.borderSubtle, lineWidth: 1))
            .clipShape(shape)
    }
}

// MARK: - MedDRA Domain Badges (warm brown hierarchy + SMQ slate blue)
struct LevelBadge: View {
    @Environment(\.palette) private var palette
    let level: TermLevel
    var compact: Bool = true

    var body: some View {
        let style = palette.levelStyle(level)
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous)
        Text(level.shortCode)
            .font(AppPalette.codeFont(size: compact ? 10.5 : 11, weight: .semibold))
            .foregroundStyle(style.fg)
            .padding(.horizontal, compact ? 5 : 6)
            .padding(.vertical, compact ? 1.5 : 2.5)
            .background(style.bg, in: shape)
            .overlay {
                if let border = style.border {
                    shape.strokeBorder(border, lineWidth: 0.75)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
    }
}

struct SMQBadge: View {
    @Environment(\.palette) private var palette
    var text: String = "SMQ"

    var body: some View {
        let style = palette.smqBadgeStyle
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous)
        Text(text)
            .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
            .foregroundStyle(style.fg)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(style.bg, in: shape)
            .overlay {
                if let border = style.border {
                    shape.strokeBorder(border, lineWidth: 0.75)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 8-digit Monospaced Code Chip (never wraps or truncates)
struct CodeChip: View {
    @Environment(\.palette) private var palette
    let code: UInt32
    var onCopy: (() -> Void)? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous)
        let label = HStack(spacing: 3) {
            Text(String(code))
                .font(AppPalette.codeFont(size: 11.5, weight: .medium))
                .lineLimit(1)
            if onCopy != nil {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 9))
                    .opacity(0.6)
            }
        }
        .foregroundStyle(palette.inkBody)
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(palette.dataSubtle, in: shape)
        .overlay(shape.strokeBorder(palette.borderSubtle, lineWidth: 0.75))
        .fixedSize(horizontal: true, vertical: false)

        if let onCopy {
            Button(action: onCopy) { label }
                .buttonStyle(.plain)
                .help("复制 8 位代码 \(code)")
        } else {
            label
        }
    }
}

// MARK: - Primary SOC Abbreviation Chip
struct PrimarySOCChip: View {
    @Environment(\.palette) private var palette
    let soc: PrimarySOC
    let language: TermLanguage

    var body: some View {
        let style = palette.levelStyle(.soc)
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous)
        HStack(spacing: 3) {
            Circle()
                .fill(palette.isDark ? style.bg : style.bg.opacity(0.85))
                .frame(width: 5, height: 5)
            Text("主 SOC · \(soc.shortDisplayZh)")
                .font(AppPalette.microFont(weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(palette.inkBody)
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(palette.dataSubtle, in: shape)
        .overlay(shape.strokeBorder(palette.borderSubtle, lineWidth: 0.75))
        .fixedSize(horizontal: true, vertical: false)
        .help(soc.fullTooltip(language: language))
    }
}

// MARK: - Severity Pill Badge (no edge bars)
struct SeverityBadge: View {
    @Environment(\.palette) private var palette
    let severity: SeverityLevel
    let text: String
    var icon: String? = nil

    var body: some View {
        let style = palette.semantic(severity)
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous)
        HStack(spacing: 3.5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(AppPalette.microFont(weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(style.fg)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(style.bg, in: shape)
        .overlay(shape.strokeBorder(style.border, lineWidth: 0.75))
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Single-CTA Button Hierarchy (Primary / Secondary / Ghost)
struct PrimaryActionButton: View {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    let title: String
    var icon: String? = nil
    var compact: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                }
                Text(title)
                    .font(compact ? AppPalette.compactFont(weight: .semibold) : AppPalette.bodyFont(weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(palette.onPrimary.opacity(isEnabled ? 1.0 : 0.65))
            .padding(.horizontal, compact ? 10 : 13)
            .frame(height: compact ? 26 : AppPalette.buttonHeight)
            .background(
                RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                    .fill(isEnabled ? (hovering ? palette.primaryHover : palette.primary) : palette.primary.opacity(0.42))
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct SecondaryActionButton: View {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    let title: String
    var icon: String? = nil
    var compact: Bool = false
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
        let fg = tint ?? palette.inkPrimary
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 11 : 12, weight: .medium))
                }
                Text(title)
                    .font(compact ? AppPalette.compactFont(weight: .medium) : AppPalette.bodyFont(weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(fg.opacity(isEnabled ? 1.0 : 0.42))
            .padding(.horizontal, compact ? 9 : 11)
            .frame(height: compact ? 26 : AppPalette.buttonHeight)
            .background(hovering && isEnabled ? palette.rowHover : palette.dataSurface, in: shape)
            .overlay(shape.strokeBorder(isEnabled ? palette.borderStrong : palette.borderSubtle, lineWidth: 0.85))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct GhostActionButton: View {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    let title: String?
    var icon: String? = nil
    var tint: Color? = nil
    var compact: Bool = true
    var helpText: String? = nil
    let action: () -> Void

    init(
        _ title: String? = nil,
        icon: String? = nil,
        tint: Color? = nil,
        compact: Bool = true,
        help: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.compact = compact
        self.helpText = help
        self.action = action
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
        let baseColor = tint ?? palette.inkBody
        Button(action: action) {
            HStack(spacing: 3.5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 11 : 12, weight: .medium))
                }
                if let title, !title.isEmpty {
                    Text(title)
                        .font(compact ? AppPalette.microFont(weight: .medium) : AppPalette.compactFont(weight: .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(baseColor.opacity(isEnabled ? 1.0 : 0.36))
            .padding(.horizontal, title == nil ? 6 : (compact ? 6.5 : 8))
            .frame(height: compact ? 23 : 28)
            .background(hovering && isEnabled ? palette.rowHover : Color.clear, in: shape)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .help(helpText ?? title ?? "")
        .onHover { hovering = $0 }
    }
}

// MARK: - Resizable Split Handle
struct SplitResizeHandle: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void

    var body: some View {
        ZStack {
            Rectangle()
                .fill(hovering ? palette.primary.opacity(0.45) : palette.borderSubtle)
                .frame(width: hovering ? 2 : 1)
        }
        .frame(width: 8)
        .contentShape(Rectangle())
        .onHover { isOver in
            hovering = isOver
            if isOver {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in onDrag(value.translation.width) }
                .onEnded { _ in onEnd() }
        )
    }
}

// MARK: - Floating Toast Overlay
struct ToastOverlay: View {
    @Environment(\.palette) private var palette
    let toast: ToastMessage

    var body: some View {
        let style = palette.semantic(toast.severity)
        GlassSurface(.card, cornerRadius: AppPalette.radiusMD, shadowEnabled: true) {
            HStack(spacing: 8) {
                Image(systemName: toast.severity == .p0 || toast.severity == .p1 ? "exclamationmark.triangle.fill" : (toast.severity == .ok ? "checkmark.circle.fill" : "info.circle.fill"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(style.fg)
                Text(toast.message)
                    .font(AppPalette.compactFont(weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .allowsHitTesting(false)
    }
}
