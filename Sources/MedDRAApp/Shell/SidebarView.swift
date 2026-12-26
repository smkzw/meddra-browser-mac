import MedDRACore
import SwiftUI

/// Left 208pt Liquid Glass fusion sidebar aligned with WHODrug sibling workstation.
struct SidebarView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState

    var body: some View {
        let leadingPad: CGFloat = appState.isFullScreen ? 14 : max(72, appState.trafficLightTrailingX + 10)
        let brandTopCenter: CGFloat = appState.isFullScreen ? 26 : max(18, min(34, appState.trafficLightMidY))
        let attentionCount = appState.coding.totalAttentionCount()
        let auditActionable = appState.auditActionableCount()

        VStack(spacing: 0) {
            // Dynamic traffic-light-aligned brand row
            ZStack {
                WindowDragView()
                HStack(spacing: 7) {
                    BrandIconMark(size: 20)
                    Text("MedDRA")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                }
                .padding(.leading, leadingPad)
                .padding(.trailing, 10)
                .frame(height: 24)
                .padding(.top, max(8, brandTopCenter - 12))
                .frame(height: AppPalette.toolbarHeight, alignment: .top)
            }
            .frame(height: AppPalette.toolbarHeight)

            // Primary module navigation (⌘1–5)
            VStack(spacing: 3) {
                ForEach(WorkspaceTab.primaryTabs) { tab in
                    SidebarNavRow(
                        tab: tab,
                        selected: appState.activeTab == tab,
                        badgeCount: tab == .coding ? attentionCount : (tab == .audit ? auditActionable : 0),
                        badgeSeverity: tab == .audit ? .p1 : .p2,
                        onBadgeTap: tab == .coding ? {
                            appState.switchWorkspace(to: .coding, animated: true)
                            appState.coding.triageFilter = .manualAttention
                            appState.coding.statusGroupFilter = .attention
                        } : (tab == .audit ? {
                            appState.switchWorkspace(to: .audit, animated: true)
                            appState.auditViewMode = .rowCheck
                            appState.auditConsistencyFilter = nil
                            appState.auditResolvedOnlyFilter = false
                            appState.auditRiskFilter = .actionable
                            appState.auditRevision &+= 1
                        } : nil)
                    ) {
                        appState.switchWorkspace(to: tab, animated: true)
                    }
                    .accessibilityIdentifier("sidebar.tab.\(tab.rawValue)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)

            Spacer(minLength: 10)

            // Bottom utility stack: Settings + compact dual-row status card + 3-state appearance toggle
            VStack(spacing: 8) {
                SidebarNavRow(
                    tab: .settings,
                    selected: appState.activeTab == .settings,
                    badgeCount: 0,
                    badgeSeverity: .p2
                ) {
                    appState.switchWorkspace(to: .settings, animated: true)
                }
                .accessibilityIdentifier("sidebar.tab.settings")

                sidebarStatusCard

                AppearanceSegmentedControl(appearance: appState.appearance) { next in
                    appState.setAppearance(next)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .frame(width: AppPalette.sidebarWidth)
        .background {
            ZStack {
                if #available(macOS 26.0, *) {
                    Rectangle()
                        .fill(palette.chromeBg)
                        .glassEffect(.regular, in: Rectangle())
                } else {
                    Rectangle().fill(.regularMaterial)
                    Rectangle().fill(palette.chromeBg)
                }
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(palette.borderSubtle)
                .frame(width: 0.75)
                .ignoresSafeArea(.container, edges: .top)
        }
    }

    private var sidebarStatusCard: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            // Row 1: Dictionary version & explicit language label (quick switch / add)
            CleanDropdownButton {
                if appState.releases.isEmpty {
                    Text("未发现可用词典")
                } else {
                    ForEach(appState.releases, id: \.sourceSignature) { rel in
                        Button {
                            appState.selectRelease(rel)
                        } label: {
                            HStack {
                                Text("MedDRA \(rel.version) · \(rel.languageDisplayLabel)")
                                if rel.sourceSignature == appState.selectedRelease?.sourceSignature {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Divider()
                Button("添加词典文件夹…") {
                    appState.chooseDictionaryFolders()
                }
                Button("管理词典目录…") {
                    appState.settingsSection = .dictionary
                    appState.switchWorkspace(to: .settings, animated: true)
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(appState.isSwitchingRelease ? palette.semantic(.p2).fg : (appState.activeReader != nil ? palette.semantic(.ok).fg : palette.inkMuted))
                        .frame(width: 6, height: 6)
                    Text(dictLabelText)
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(palette.inkMuted)
                }
                .contentShape(Rectangle())
            }
            .help("点击快切词典版本或添加目录")
            .accessibilityIdentifier("sidebar.dictionaryMenu")

            Rectangle()
                .fill(palette.borderSubtle.opacity(0.75))
                .frame(height: 0.75)

            // Row 2: AI status -> jump straight to AI settings
            Button {
                appState.settingsSection = .ai
                appState.switchWorkspace(to: .settings, animated: true)
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(appState.aiClient.enabled ? palette.semantic(.p3).fg : palette.inkMuted)
                        .frame(width: 6, height: 6)
                    Text(appState.aiStatusSummary)
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击配置 AI 辅助（\(appState.aiStatusSummary)）")
            .accessibilityIdentifier("sidebar.aiStatus")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.03), in: shape)
        .overlay(shape.strokeBorder(palette.borderSubtle, lineWidth: 0.75))
    }

    private var dictLabelText: String {
        if let pending = appState.pendingRelease, appState.isSwitchingRelease {
            return "正切至 \(pending.version)…"
        }
        if let rel = appState.selectedRelease {
            return "MedDRA \(rel.version) · \(rel.languageDisplayLabel)"
        }
        return "选择词典"
    }
}

private struct SidebarNavRow: View {
    @Environment(\.palette) private var palette
    let tab: WorkspaceTab
    let selected: Bool
    let badgeCount: Int
    let badgeSeverity: SeverityLevel
    var onBadgeTap: (() -> Void)? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 9) {
                    Image(systemName: tab.iconName)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? palette.textAccentHover : palette.inkMuted)
                        .frame(width: 17)
                    Text(tab.labelZh)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? palette.inkPrimary : palette.inkBody)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if badgeCount == 0 {
                        Text(tab.shortcutLabel)
                            .font(AppPalette.codeFont(size: 10))
                            .foregroundStyle(palette.inkMuted)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if badgeCount > 0 {
                let s = palette.semantic(badgeSeverity)
                Button {
                    if let onBadgeTap { onBadgeTap() } else { action() }
                } label: {
                    Text("\(badgeCount)")
                        .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                        .foregroundStyle(s.fg)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(s.bg, in: Capsule())
                        .overlay(Capsule().strokeBorder(s.border.opacity(0.6), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .help(tab == .coding ? "点击筛选需关注项" : "点击筛选需处理项")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? palette.rowSelected : (hovered ? palette.rowHover : Color.clear), in: shape)
        .contentShape(shape)
        .onHover { hovered = $0 }
    }
}
