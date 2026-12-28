import AppKit
import MedDRACore
import SwiftUI

// MARK: - Brand Icon (Amber squircle + white-line MedDRA hierarchy & lens, aligned with render_app_icon.swift)
struct BrandIconMark: View {
    @Environment(\.palette) private var palette
    var size: CGFloat = 28

    var body: some View {
        let corner = size * (185.0 / 824.0)
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        ZStack {
            shape
                .fill(
                    LinearGradient(
                        colors: [palette.brandGradientStart, palette.brandGradientEnd],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            shape
                .strokeBorder(Color.white.opacity(0.16), lineWidth: max(0.75, size * 0.02))
            Canvas { context, canvasSize in
                let s = min(canvasSize.width, canvasSize.height) / 824.0
                let stroke = StrokeStyle(lineWidth: 44 * s, lineCap: .round, lineJoin: .round)
                let lensStroke = StrokeStyle(lineWidth: 48 * s, lineCap: .round, lineJoin: .round)

                func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    // Align coordinates with render_app_icon.swift (shifted to 824x824 inner tile)
                    CGPoint(x: (x - 95) * s, y: (y - 92) * s)
                }

                var tree = Path()
                tree.move(to: p(490, 428))
                tree.addLine(to: p(490, 488))
                tree.move(to: p(319, 488))
                tree.addLine(to: p(661, 488))
                tree.move(to: p(319, 488))
                tree.addLine(to: p(319, 546))
                tree.move(to: p(661, 488))
                tree.addLine(to: p(661, 535))

                let topNode = CGRect(x: (490 - 62 - 95) * s, y: (366 - 62 - 92) * s, width: 124 * s, height: 124 * s)
                let leftNode = CGRect(x: (319 - 62 - 95) * s, y: (608 - 62 - 92) * s, width: 124 * s, height: 124 * s)
                let lens = CGRect(x: (661 - 78 - 95) * s, y: (613 - 78 - 92) * s, width: 156 * s, height: 156 * s)

                var handle = Path()
                handle.move(to: p(716, 668))
                handle.addLine(to: p(772, 724))

                context.stroke(tree, with: .color(.white), style: stroke)
                context.stroke(Path(ellipseIn: topNode), with: .color(.white), style: stroke)
                context.stroke(Path(ellipseIn: leftNode), with: .color(.white), style: stroke)
                context.stroke(Path(ellipseIn: lens), with: .color(.white), style: stroke)
                context.stroke(handle, with: .color(.white), style: lensStroke)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: palette.brandGradientEnd.opacity(palette.isDark ? 0.28 : 0.16), radius: size * 0.12, x: 0, y: size * 0.04)
        .accessibilityHidden(true)
    }
}

// MARK: - Clean Dropdown Button (preserves exact SwiftUI label, eliminates double/left arrows on macOS)
struct CleanDropdownButton<Label: View, MenuContent: View>: View {
    @ViewBuilder let content: () -> MenuContent
    @ViewBuilder let label: () -> Label

    init(@ViewBuilder content: @escaping () -> MenuContent, @ViewBuilder label: @escaping () -> Label) {
        self.content = content
        self.label = label
    }

    var body: some View {
        Menu {
            content()
        } label: {
            label()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

// MARK: - Interactive Row Modifier (soft hover tint, LG-02 zero edge bars, optional 0.8s locate flash)
struct InteractiveRowModifier: ViewModifier {
    @Environment(\.palette) private var palette
    let selected: Bool
    let cornerRadius: CGFloat
    let baseBackground: Color
    let flash: Bool
    let showsPointer: Bool

    @State private var hovering = false
    @State private var flashOpacity: Double = 0
    @State private var didPushCursor = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(selected ? palette.rowSelected : (hovering ? palette.rowHover : baseBackground))
                    if flashOpacity > 0.005 {
                        shape.fill(palette.primary.opacity(flashOpacity * (palette.isDark ? 0.28 : 0.18)))
                        shape.strokeBorder(palette.primary.opacity(flashOpacity * 0.72), lineWidth: 1.2)
                    }
                }
            }
            .animation(.easeOut(duration: 0.10), value: hovering)
            .onHover { isOver in
                hovering = isOver
                guard showsPointer else { return }
                if isOver && !didPushCursor {
                    NSCursor.pointingHand.push()
                    didPushCursor = true
                } else if !isOver && didPushCursor {
                    NSCursor.pop()
                    didPushCursor = false
                }
            }
            .onDisappear {
                if didPushCursor {
                    NSCursor.pop()
                    didPushCursor = false
                }
            }
            .onChange(of: flash, initial: true) { _, shouldFlash in
                guard shouldFlash else { return }
                flashOpacity = 1.0
                withAnimation(.easeOut(duration: 0.8)) {
                    flashOpacity = 0
                }
            }
    }
}

extension View {
    func interactiveRowStyle(
        selected: Bool = false,
        cornerRadius: CGFloat = AppPalette.radiusSM,
        baseBackground: Color = .clear,
        flash: Bool = false,
        showsPointer: Bool = true
    ) -> some View {
        modifier(
            InteractiveRowModifier(
                selected: selected,
                cornerRadius: cornerRadius,
                baseBackground: baseBackground,
                flash: flash,
                showsPointer: showsPointer
            )
        )
    }
}

// MARK: - Skeleton Shimmer Placeholders
struct SkeletonBlock: View {
    @Environment(\.palette) private var palette
    var width: CGFloat? = nil
    var height: CGFloat = 12
    var cornerRadius: CGFloat = AppPalette.radiusXS
    @State private var pulse = false

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(palette.borderSubtle.opacity(pulse ? (palette.isDark ? 0.65 : 0.9) : (palette.isDark ? 0.30 : 0.45)))
            .frame(width: width, height: height)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
    }
}

struct SkeletonRowsPlaceholder: View {
    var rowCount: Int = 6
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            ForEach(0..<rowCount, id: \.self) { idx in
                HStack(spacing: 8) {
                    SkeletonBlock(width: 42, height: compact ? 14 : 16)
                    SkeletonBlock(width: 68, height: compact ? 12 : 14)
                    SkeletonBlock(width: idx % 2 == 0 ? 180 : 130, height: compact ? 12 : 14)
                    Spacer()
                    if !compact {
                        SkeletonBlock(width: 64, height: 14)
                    }
                }
            }
        }
        .padding(compact ? 10 : 14)
    }
}

// MARK: - Highlighted Text (soft background highlight for matched clinical query substrings)
struct HighlightedText: View {
    @Environment(\.palette) private var palette
    let text: String
    let query: String
    var secondaryQuery: String? = nil
    var font: Font = AppPalette.bodyFont(weight: .semibold)
    var color: Color? = nil
    var lineLimit: Int? = 1

    var body: some View {
        let baseColor = color ?? palette.inkPrimary
        Text(attributed(baseColor: baseColor))
            .font(font)
            .lineLimit(lineLimit)
    }

    private func attributed(baseColor: Color) -> AttributedString {
        var result = AttributedString(text)
        result.foregroundColor = baseColor
        let needles = [query, secondaryQuery ?? ""]
            .flatMap { raw in
                raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(whereSeparator: { $0.isWhitespace })
                    .map(String.init)
            }
            .filter { $0.count >= 1 }
        guard !needles.isEmpty else { return result }

        let highlightBg = palette.highlightBg
        let highlightFg = palette.highlightFg

        for needle in needles {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let range = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<text.endIndex) {
                if let attrRange = Range(range, in: result) {
                    result[attrRange].backgroundColor = highlightBg
                    result[attrRange].foregroundColor = highlightFg
                }
                searchStart = range.upperBound
            }
        }
        return result
    }
}

// MARK: - Persistent Dismissible Diagnostic Banner (LG-02: zero colored edge bars)
struct DiagnosticBanner: View {
    @Environment(\.palette) private var palette
    let title: String
    let detail: String
    let severity: SeverityLevel
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil
    var onCopy: (() -> Void)? = nil
    let onDismiss: () -> Void

    @State private var expanded = false

    var body: some View {
        let style = palette.semantic(severity)
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: severity == .p0 ? "xmark.octagon.fill" : (severity == .p1 ? "exclamationmark.triangle.fill" : "info.circle.fill"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(style.fg)
                Text(title)
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(style.fg)
                    .lineLimit(1)
                Spacer()
                if let actionTitle, let onAction {
                    SecondaryActionButton(title: actionTitle, compact: true, tint: style.fg, action: onAction)
                }
                GhostActionButton(expanded ? "收起详情" : "查看详情", tint: style.fg) {
                    withAnimation(.easeOut(duration: 0.14)) { expanded.toggle() }
                }
                if let onCopy {
                    GhostActionButton("复制诊断", icon: "doc.on.doc", tint: style.fg, action: onCopy)
                }
                GhostActionButton(icon: "xmark", tint: style.fg, help: "关闭提示", action: onDismiss)
            }
            if expanded || detail.count <= 120 {
                Text(detail)
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkBody)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(style.bg, in: shape)
        .overlay(shape.strokeBorder(style.border, lineWidth: 1))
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
        if style == .thin {
            content()
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(palette.isDark ? palette.dataSubtle.opacity(0.92) : palette.dataSurface.opacity(0.90))
                    }
                }
                .overlay {
                    rimAndHighlight(shape: shape)
                }
                .clipShape(shape)
                .shadow(
                    color: shadowEnabled ? palette.shadowBase.opacity(palette.isDark ? 0.24 : 0.06) : .clear,
                    radius: 8,
                    x: 0,
                    y: 2
                )
        } else if #available(macOS 26.0, *) {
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
        switch style {
        case .chrome:
            EmptyView()
        case .thin:
            shape.strokeBorder(palette.borderSubtle, lineWidth: 1)
        case .card:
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
                .help("复制 8 位代码 \(String(code))")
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
            Text(language == .en ? "Primary · \(soc.shortDisplay(language: .en))" : "主 SOC · \(soc.shortDisplay(language: language))")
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

/// Renders an AppKit-immune WCAG >= 5.3:1 placeholder overlay for TextField / SecureField
/// so macOS cannot override placeholder foreground color back to system placeholderTextColor.
struct HighContrastPlaceholderModifier: ViewModifier {
    @Environment(\.palette) private var palette
    let placeholder: String
    let isEmpty: Bool
    let font: Font

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .leading) {
                if isEmpty {
                    Text(placeholder)
                        .font(font)
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(placeholder)
    }
}

extension View {
    func highContrastPlaceholder(_ placeholder: String, isEmpty: Bool, font: Font) -> some View {
        modifier(HighContrastPlaceholderModifier(placeholder: placeholder, isEmpty: isEmpty, font: font))
    }
}

/// Plain button style immune to macOS SwiftUI `.plain` disabled alpha dimming,
/// preserving exact WCAG >= 4.5:1 disabled foreground/background tokens and native AXEnabled semantics.
struct NonDimmingPlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

// MARK: - Single-CTA Button Hierarchy (Primary / Secondary / Ghost — KV v1.1 + GEOM-01/02)
struct PrimaryActionButton: View {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var envIsEnabled
    @State private var hovering = false

    let title: String
    var icon: String? = nil
    var compact: Bool = false
    var form: Bool = false
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        let effectiveEnabled = isEnabled && envIsEnabled
        let height = form ? AppPalette.formControlHeight : AppPalette.toolbarControlHeight
        let radius = form ? AppPalette.formControlRadius : AppPalette.toolbarControlRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Button {
            guard effectiveEnabled else { return }
            action()
        } label: {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                }
                Text(title)
                    .font(compact ? AppPalette.compactFont(weight: .semibold) : AppPalette.bodyFont(weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(effectiveEnabled ? palette.onPrimary : palette.primaryDisabledFg)
            .padding(.horizontal, compact ? 10 : 13)
            .frame(height: height)
            .background {
                if effectiveEnabled {
                    if hovering {
                        shape.fill(palette.primaryHover)
                    } else {
                        shape.fill(
                            LinearGradient(
                                colors: [palette.primaryGradientStart, palette.primaryGradientEnd],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                } else {
                    shape.fill(palette.primaryDisabledBg)
                }
            }
            .overlay(
                shape.strokeBorder(
                    effectiveEnabled ? Color.white.opacity(palette.isDark ? 0.20 : 0.24) : palette.primaryDisabledBorder,
                    lineWidth: 0.75
                )
            )
            .shadow(
                color: effectiveEnabled ? palette.primary.opacity(hovering ? 0.28 : 0.16) : .clear,
                radius: hovering ? 6 : 3,
                x: 0,
                y: 1.5
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(NonDimmingPlainButtonStyle())
        .disabled(!effectiveEnabled)
        .onHover { hovering = $0 }
    }
}

/// Unified GEOM-02 split amber primary CTA (single rounded container, 1pt translucent separator, zero corner clash).
struct SplitPrimaryActionButton<MenuContent: View>: View {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var envIsEnabled
    @State private var hoveringMain = false
    @State private var hoveringDrop = false

    let title: String
    var icon: String? = nil
    var form: Bool = false
    var isEnabled: Bool = true
    let action: () -> Void
    @ViewBuilder let menuContent: () -> MenuContent

    var body: some View {
        let effectiveEnabled = isEnabled && envIsEnabled
        let height = form ? AppPalette.formControlHeight : AppPalette.toolbarControlHeight
        let radius = form ? AppPalette.formControlRadius : AppPalette.toolbarControlRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        HStack(spacing: 0) {
            Button {
                guard effectiveEnabled else { return }
                action()
            } label: {
                HStack(spacing: 5) {
                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    Text(title)
                        .font(form ? AppPalette.bodyFont(weight: .semibold) : AppPalette.compactFont(weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(effectiveEnabled ? palette.onPrimary : palette.primaryDisabledFg)
                .padding(.leading, 12)
                .padding(.trailing, 10)
                .frame(height: height)
                .background(effectiveEnabled && hoveringMain ? palette.primaryHover : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(NonDimmingPlainButtonStyle())
            .disabled(!effectiveEnabled)
            .onHover { hoveringMain = $0 }

            Rectangle()
                .fill(effectiveEnabled ? palette.onPrimary.opacity(0.22) : palette.primaryDisabledBorder)
                .frame(width: 1, height: height - 10)

            CleanDropdownButton {
                menuContent()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(effectiveEnabled ? palette.onPrimary : palette.primaryDisabledFg)
                    .frame(width: 26, height: height)
                    .background(effectiveEnabled && hoveringDrop ? palette.primaryHover : Color.clear)
                    .contentShape(Rectangle())
            }
            .disabled(!effectiveEnabled)
            .onHover { hoveringDrop = $0 }
        }
        .frame(height: height)
        .background {
            if effectiveEnabled {
                shape.fill(
                    LinearGradient(
                        colors: [palette.primaryGradientStart, palette.primaryGradientEnd],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            } else {
                shape.fill(palette.primaryDisabledBg)
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                effectiveEnabled ? Color.white.opacity(palette.isDark ? 0.20 : 0.24) : palette.primaryDisabledBorder,
                lineWidth: 0.75
            )
        )
        .shadow(
            color: effectiveEnabled ? palette.primary.opacity((hoveringMain || hoveringDrop) ? 0.28 : 0.16) : .clear,
            radius: (hoveringMain || hoveringDrop) ? 6 : 3,
            x: 0,
            y: 1.5
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct SecondaryActionButton: View {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var envIsEnabled
    @State private var hovering = false

    let title: String
    var icon: String? = nil
    var compact: Bool = false
    var form: Bool = false
    var tint: Color? = nil
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        let effectiveEnabled = isEnabled && envIsEnabled
        let height = form ? AppPalette.formControlHeight : AppPalette.toolbarControlHeight
        let radius = form ? AppPalette.formControlRadius : AppPalette.toolbarControlRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fg = tint ?? palette.inkPrimary
        Button {
            guard effectiveEnabled else { return }
            action()
        } label: {
            HStack(spacing: 4.5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 11 : 12, weight: .medium))
                }
                Text(title)
                    .font(compact ? AppPalette.compactFont(weight: .medium) : AppPalette.bodyFont(weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(effectiveEnabled ? fg : palette.secondaryDisabledFg)
            .padding(.horizontal, compact ? 9 : 11)
            .frame(height: height)
            .background(effectiveEnabled ? (hovering ? palette.rowHover : palette.dataSurface) : palette.secondaryDisabledBg, in: shape)
            .overlay(shape.strokeBorder(effectiveEnabled ? palette.borderStrong : palette.secondaryDisabledBorder, lineWidth: 0.85))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(NonDimmingPlainButtonStyle())
        .disabled(!effectiveEnabled)
        .onHover { hovering = $0 }
    }
}

struct GhostActionButton: View {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var envIsEnabled
    @State private var hovering = false

    let title: String?
    var icon: String? = nil
    var tint: Color? = nil
    var compact: Bool = true
    var helpText: String? = nil
    var isEnabled: Bool = true
    let action: () -> Void

    init(
        _ title: String? = nil,
        icon: String? = nil,
        tint: Color? = nil,
        compact: Bool = true,
        help: String? = nil,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.compact = compact
        self.helpText = help
        self.isEnabled = isEnabled
        self.action = action
    }

    var body: some View {
        let effectiveEnabled = isEnabled && envIsEnabled
        let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
        let baseColor = tint ?? palette.inkBody
        Button {
            guard effectiveEnabled else { return }
            action()
        } label: {
            HStack(spacing: 3.5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 11 : 12.5, weight: .medium))
                }
                if let title, !title.isEmpty {
                    Text(title)
                        .font(compact ? AppPalette.microFont(weight: .medium) : AppPalette.compactFont(weight: .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(effectiveEnabled ? baseColor : palette.ghostDisabledFg)
            .padding(.horizontal, title == nil ? (compact ? 6 : 8) : (compact ? 7 : 10))
            .frame(height: compact ? 24 : AppPalette.toolbarControlHeight)
            .background(hovering && effectiveEnabled ? palette.rowHover : Color.clear, in: shape)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(NonDimmingPlainButtonStyle())
        .disabled(!effectiveEnabled)
        .help(helpText ?? title ?? "")
        .onHover { hovering = $0 }
    }
}

// MARK: - Resizable Split Handle (hover glow + double-click reset)
struct SplitResizeHandle: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    @State private var pushedCursor = false
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    var onDoubleClick: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Rectangle()
                .fill(hovering ? palette.primary.opacity(0.65) : palette.borderSubtle)
                .frame(width: hovering ? 2 : 1)
                .shadow(color: hovering ? palette.primary.opacity(0.35) : .clear, radius: 3)
        }
        .frame(width: 8)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(onDoubleClick != nil ? "拖拽调整宽度 · 双击恢复默认宽度" : "拖拽调整宽度")
        .onHover { isOver in
            hovering = isOver
            if isOver && !pushedCursor {
                NSCursor.resizeLeftRight.push()
                pushedCursor = true
            } else if !isOver && pushedCursor {
                NSCursor.pop()
                pushedCursor = false
            }
        }
        .onDisappear {
            if pushedCursor {
                NSCursor.pop()
                pushedCursor = false
            }
        }
        .onTapGesture(count: 2) {
            onDoubleClick?()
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

struct SheetToastModifier: ViewModifier {
    @Bindable var appState: AppState

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let toast = appState.toast {
                ToastOverlay(toast: toast)
                    .padding(.bottom, 16)
                    .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    func sheetToastOverlay(appState: AppState) -> some View {
        modifier(SheetToastModifier(appState: appState))
    }
}

// MARK: - GEOM-01/02 Shared Dropdown Labels (zero square-corner native Pickers)
struct ToolbarDropdownLabel: View {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    var icon: String? = nil
    var active: Bool = false
    var minWidth: CGFloat? = nil
    var showsChevron: Bool = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
        let textColor = !isEnabled ? palette.secondaryDisabledFg : (active ? palette.textAccentHover : palette.inkPrimary)
        let iconColor = !isEnabled ? palette.secondaryDisabledFg : (active ? palette.textAccentHover : palette.inkMuted)
        let bgColor = !isEnabled ? palette.secondaryDisabledBg : (active ? palette.rowSelected : palette.dataSurface)
        let borderColor = !isEnabled ? palette.secondaryDisabledBorder : (active ? palette.primary.opacity(0.45) : palette.borderStrong)
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(iconColor)
            }
            Text(title)
                .font(AppPalette.compactFont(weight: active && isEnabled ? .semibold : .medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(iconColor)
            }
        }
        .padding(.horizontal, 10)
        .frame(minWidth: minWidth, alignment: .leading)
        .frame(height: AppPalette.toolbarControlHeight)
        .background(bgColor, in: shape)
        .overlay(
            shape.strokeBorder(borderColor, lineWidth: 0.85)
        )
        .fixedSize(horizontal: minWidth == nil, vertical: false)
    }
}

struct FormDropdownLabel: View {
    @Environment(\.palette) private var palette
    let title: String
    var icon: String? = nil
    var active: Bool = false
    var expand: Bool = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(active ? palette.textAccent : palette.inkMuted)
            }
            Text(title)
                .font(AppPalette.bodyFont(weight: active ? .medium : .regular))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
            if expand { Spacer(minLength: 4) }
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(active ? palette.textAccent : palette.inkMuted)
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: expand ? .infinity : nil, alignment: .leading)
        .frame(height: AppPalette.formControlHeight)
        .background(active ? palette.primaryTint.opacity(palette.isDark ? 0.35 : 0.45) : palette.dataSurface, in: shape)
        .overlay(
            shape.strokeBorder(active ? palette.primary.opacity(0.45) : palette.borderStrong, lineWidth: 0.85)
        )
    }
}

// MARK: - Single-Row 52pt PageHeader (transparent drag surface, zero horizontal seam)
struct PageHeader<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        ZStack {
            WindowDragView()
            HStack(spacing: 10) {
                leading()
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.horizontal, AppPalette.outerPadding + 4)
            .frame(height: AppPalette.toolbarHeight)
        }
        .frame(height: AppPalette.toolbarHeight)
    }
}

// MARK: - Refined Segmented Control (GEOM-01: 30pt height, GEOM-02 concentric inner radius)
struct SegmentedItem<Option: Hashable>: Identifiable {
    let value: Option
    let title: String
    var count: Int? = nil
    var hasDot: Bool = false
    var id: Option { value }
}

struct RefinedSegmentedControl<Option: Hashable>: View {
    @Environment(\.palette) private var palette
    let items: [SegmentedItem<Option>]
    @Binding var selection: Option
    var height: CGFloat = AppPalette.toolbarControlHeight
    var outerRadius: CGFloat = AppPalette.toolbarControlRadius
    @Namespace private var namespace

    var body: some View {
        let padding: CGFloat = 2.5
        let innerRadius = max(4, outerRadius - 2)
        let trackShape = RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
        let thumbShape = RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
        let trackFill = palette.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.048)

        HStack(spacing: 2) {
            ForEach(items) { item in
                let isSelected = selection == item.value
                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                        selection = item.value
                    }
                } label: {
                    HStack(spacing: 4) {
                        if item.hasDot {
                            Circle()
                                .fill(palette.semantic(.p1).fg)
                                .frame(width: 5, height: 5)
                        }
                        Text(item.title)
                            .font(AppPalette.compactFont(weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkMuted)
                            .lineLimit(1)
                        if let count = item.count {
                            Text("\(count)")
                                .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                                .foregroundStyle(isSelected ? palette.textAccent : palette.inkMuted)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: max(20, height - padding * 2))
                    .background {
                        if isSelected {
                            thumbShape
                                .fill(palette.isDark ? palette.elevated : Color.white)
                                .overlay(
                                    thumbShape.strokeBorder(
                                        palette.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                                        lineWidth: 0.75
                                    )
                                )
                                .shadow(
                                    color: Color.black.opacity(palette.isDark ? 0.34 : 0.07),
                                    radius: 2.5,
                                    x: 0,
                                    y: 1
                                )
                                .matchedGeometryEffect(id: "segThumb", in: namespace)
                        }
                    }
                    .contentShape(thumbShape)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(padding)
        .frame(height: height)
        .background(trackFill, in: trackShape)
        .overlay(trackShape.strokeBorder(palette.borderSubtle, lineWidth: 0.75))
        .fixedSize(horizontal: true, vertical: true)
    }
}

// MARK: - Persistent 3-state Appearance Control (System / Light / Dark — 30pt, concentric radius)
struct AppearanceSegmentedControl: View {
    @Environment(\.palette) private var palette
    let appearance: AppAppearance
    let onSelect: (AppAppearance) -> Void
    @Namespace private var namespace

    var body: some View {
        let padding: CGFloat = 2.5
        let outerRadius = AppPalette.toolbarControlRadius
        let innerRadius = max(4, outerRadius - 2)
        let trackShape = RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
        let thumbShape = RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
        let trackFill = palette.isDark ? Color.white.opacity(0.055) : Color.black.opacity(0.045)

        HStack(spacing: 2) {
            ForEach(AppAppearance.allCases) { mode in
                let isSelected = appearance == mode
                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                        onSelect(mode)
                    }
                } label: {
                    Image(systemName: mode.iconName)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? palette.textAccent : palette.inkMuted)
                        .frame(maxWidth: .infinity)
                        .frame(height: AppPalette.toolbarControlHeight - padding * 2)
                        .background {
                            if isSelected {
                                thumbShape
                                    .fill(palette.isDark ? palette.elevated : Color.white)
                                    .overlay(
                                        thumbShape.strokeBorder(
                                            palette.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                                            lineWidth: 0.75
                                        )
                                    )
                                    .shadow(
                                        color: Color.black.opacity(palette.isDark ? 0.32 : 0.06),
                                        radius: 2,
                                        x: 0,
                                        y: 1
                                    )
                                    .matchedGeometryEffect(id: "appThumb", in: namespace)
                            }
                        }
                        .contentShape(thumbShape)
                }
                .buttonStyle(.plain)
                .help("外观：\(mode.labelZh) (⌘⇧L 切换浅色/深色)")
                .accessibilityLabel("外观：\(mode.labelZh)")
                .accessibilityIdentifier("appearance.\(mode.rawValue)")
            }
        }
        .padding(padding)
        .frame(height: AppPalette.toolbarControlHeight)
        .background(trackFill, in: trackShape)
        .overlay(trackShape.strokeBorder(palette.borderSubtle, lineWidth: 0.75))
    }
}

// MARK: - REL-01 Neutral Unconfigured AI Badges & Notice Strip (KV v1.1 + VIS-01 + GEOM-01)
struct AIUnconfiguredBadge: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false

    let text: String
    var compact: Bool = false
    var height: CGFloat = AppPalette.toolbarControlHeight
    var accessibilityID: String? = nil
    var helpText: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        let shape = Capsule()
        let content = HStack(spacing: 5) {
            Circle()
                .fill(palette.inkMuted)
                .frame(width: 6, height: 6)
            Text(text)
                .font(compact ? AppPalette.microFont(weight: .medium) : AppPalette.compactFont(weight: .medium))
                .foregroundStyle(palette.inkBody)
                .lineLimit(1)
        }
        .padding(.horizontal, compact ? 8 : 10)
        .frame(height: height)
        .background(action != nil && hovering ? palette.rowHover : palette.dataSubtle, in: shape)
        .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
        .fixedSize(horizontal: true, vertical: false)

        if let action {
            let btn = Button(action: action) {
                content
            }
            .buttonStyle(NonDimmingPlainButtonStyle())
            .onHover { hovering = $0 }
            .help(helpText ?? "当前未配置 AI，点击前往配置")
            if let accessibilityID {
                btn.accessibilityIdentifier(accessibilityID)
            } else {
                btn
            }
        } else if let accessibilityID {
            content
                .accessibilityIdentifier(accessibilityID)
        } else {
            content
        }
    }
}

struct AIUnconfiguredNoticeStrip: View {
    @Environment(\.palette) private var palette
    @State private var hoveringAction = false

    var badgeText: String = "未配置 AI · 仅本地词典匹配"
    var detailText: String? = nil
    var actionTitle: String = "前往配置 AI"
    var accessibilityIDPrefix: String = "aiUnconfigured"
    let onConfigure: () -> Void

    var body: some View {
        let containerShape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
        let actionShape = Capsule()
        HStack(spacing: 8) {
            AIUnconfiguredBadge(
                text: badgeText,
                compact: true,
                height: 24,
                accessibilityID: "\(accessibilityIDPrefix).badge"
            )
            if let detailText, !detailText.isEmpty {
                Text(detailText)
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            Button(action: onConfigure) {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(actionTitle)
                        .font(AppPalette.microFont(weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(hoveringAction ? palette.rowHover : palette.dataSurface, in: actionShape)
                .overlay(actionShape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(NonDimmingPlainButtonStyle())
            .onHover { hoveringAction = $0 }
            .accessibilityIdentifier("\(accessibilityIDPrefix).action")
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(palette.dataSubtle, in: containerShape)
        .overlay(containerShape.strokeBorder(palette.borderSubtle, lineWidth: 0.85))
    }
}
