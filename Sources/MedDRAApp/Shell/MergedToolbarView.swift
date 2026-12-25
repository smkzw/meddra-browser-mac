import MedDRACore
import SwiftUI

struct MergedToolbarView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @State private var appearanceHovering = false

    var body: some View {
        GlassSurface(.chrome, cornerRadius: 0, shadowEnabled: false) {
            GeometryReader { geo in
                let isNarrow = geo.size.width < 1180
                ZStack {
                    // Full-width native window drag & double-click zoom layer behind controls
                    WindowDragView()

                    HStack(spacing: isNarrow ? 8 : 10) {
                        // Left: Stable brand icon & single-line title (no tab-switch horizontal jump)
                        HStack(spacing: 8) {
                            BrandIconMark(size: 24)
                            Text("MedDRA 智能编码")
                                .font(AppPalette.bodyFont(weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)

                        if appState.activeReader != nil {
                            Rectangle()
                                .fill(palette.borderSubtle)
                                .frame(width: 1, height: 16)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)

                            workspaceSwitcher(compact: isNarrow)
                        }

                        Spacer(minLength: isNarrow ? 6 : 10)

                        if appState.activeReader != nil {
                            languageSegment(compact: isNarrow)
                            versionPickerMenu(compact: isNarrow)

                            Rectangle()
                                .fill(palette.borderSubtle)
                                .frame(width: 1, height: 16)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }

                        // Quick actions strip (unified icon-button rhythm)
                        HStack(spacing: isNarrow ? 1 : 2) {
                            appearanceToggleButton

                            GhostActionButton(icon: "text.magnifyingglass", compact: false, help: "快捷跳转 (⌘K)") {
                                appState.openRootSheet(.commandPalette)
                            }
                            .disabled(appState.activeReader == nil)
                            .accessibilityIdentifier("toolbar.commandPalette")
                            GhostActionButton(icon: "bookmark", compact: false, help: "收藏夹 (⌘4)") {
                                appState.openRootSheet(.binAndHistory, binTab: .bin)
                            }
                            .accessibilityIdentifier("toolbar.bookmarks")
                            GhostActionButton(icon: "clock.arrow.circlepath", compact: false, help: "操作历史 (⌘5)") {
                                appState.openRootSheet(.binAndHistory, binTab: .history)
                            }
                            .accessibilityIdentifier("toolbar.history")
                            GhostActionButton(icon: "gearshape", compact: false, help: "设置 (⌘,)") {
                                appState.openRootSheet(.settings)
                            }
                            .accessibilityIdentifier("toolbar.settings")

                            if appState.activeReader != nil {
                                let isInspectorShown = appState.activeTab == .coding ? appState.coding.showEmbeddedInspector : appState.showInspector
                                GhostActionButton(
                                    icon: "sidebar.right",
                                    tint: isInspectorShown ? palette.primary : palette.inkMuted,
                                    compact: false,
                                    help: isInspectorShown ? "折叠右侧检查器 (⌥⌘I)" : "展开右侧检查器 (⌥⌘I)"
                                ) {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        if appState.activeTab == .coding {
                                            appState.coding.showEmbeddedInspector.toggle()
                                        } else {
                                            appState.showInspector.toggle()
                                            appState.savePreferences()
                                        }
                                    }
                                }
                                .accessibilityIdentifier("toolbar.inspectorToggle")
                            }
                        }
                    }
                    .padding(.leading, 78) // Clean native macOS traffic-light clearance
                    .padding(.trailing, 14)
                    .frame(width: geo.size.width, height: AppPalette.toolbarHeight, alignment: .leading)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .frame(height: AppPalette.toolbarHeight)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.borderSubtle)
                    .frame(height: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    private var appearanceToggleButton: some View {
        let isDark = palette.isDark
        return Button {
            appState.toggleLightDarkAppearance(currentResolvedScheme: palette.scheme)
        } label: {
            Image(systemName: isDark ? "moon.stars.fill" : "sun.max.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isDark ? palette.primary : palette.inkBody)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                .fill(appearanceHovering ? palette.rowHover : Color.clear)
        }
        .onHover { appearanceHovering = $0 }
        .help("切换浅色 / 深色外观 (⌘⇧L) · 当前：\(appState.appearance.labelZh) · 右键可选择跟随系统")
        .accessibilityLabel(isDark ? "切换为浅色外观" : "切换为深色外观")
        .accessibilityIdentifier("toolbar.appearanceToggle")
        .contextMenu {
            ForEach(AppAppearance.allCases) { mode in
                Button {
                    appState.setAppearance(mode)
                } label: {
                    HStack {
                        Text(mode.labelZh)
                        if appState.appearance == mode {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        }
    }

    private func workspaceSwitcher(compact: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(WorkspaceTab.allCases) { tab in
                let isSelected = appState.activeTab == tab
                Button {
                    appState.switchWorkspace(to: tab, animated: true)
                } label: {
                    HStack(spacing: compact ? 4 : 5) {
                        Image(systemName: tab.iconName)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        Text(tab.labelZh)
                            .font(AppPalette.compactFont(weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                        if tab == .coding, let count = appState.coding.summary?.pending, count > 0 {
                            Text("\(count)")
                                .font(AppPalette.codeFont(size: 10, weight: .semibold))
                                .foregroundStyle(isSelected ? palette.primary : palette.inkMuted)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 0.5)
                                .background(
                                    Capsule().fill(isSelected ? palette.primaryTint : palette.borderSubtle.opacity(0.6))
                                )
                        }
                    }
                    .foregroundStyle(isSelected ? palette.primary : palette.inkBody)
                    .padding(.horizontal, compact ? 9 : 11)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            .fill(isSelected ? palette.rowSelected : Color.clear)
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("toolbar.tab.\(tab.rawValue)")
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                .fill(palette.dataSubtle.opacity(palette.isDark ? 0.72 : 0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
        )
    }

    private func languageSegment(compact: Bool) -> some View {
        HStack(spacing: 1) {
            ForEach(TermLanguage.allCases) { lang in
                let isSelected = appState.language == lang
                Button {
                    appState.language = lang
                    appState.savePreferences()
                } label: {
                    Text(lang.labelZh)
                        .font(AppPalette.microFont(weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? palette.primary : palette.inkMuted)
                        .padding(.horizontal, compact ? 6.5 : 8)
                        .frame(height: 24)
                        .background(
                            Capsule().fill(isSelected ? palette.rowSelected : Color.clear)
                        )
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("toolbar.lang.\(lang.rawValue)")
            }
        }
        .padding(2)
        .background(Capsule().fill(palette.dataSubtle.opacity(0.85)))
        .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 0.8))
    }

    private func versionPickerMenu(compact: Bool) -> some View {
        CleanDropdownButton {
            if appState.releases.isEmpty {
                Text("未发现可用词典")
            } else {
                ForEach(appState.releases, id: \.sourceSignature) { rel in
                    Button {
                        appState.selectRelease(rel)
                    } label: {
                        HStack {
                            Text("MedDRA \(rel.version)\(rel.isBilingual ? "（中英双语）" : "（单语）")")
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
        } label: {
            HStack(spacing: compact ? 5 : 6) {
                Circle()
                    .fill(appState.isBuildingIndex ? palette.semantic(.p2).fg : (appState.activeReader != nil ? palette.semantic(.ok).fg : palette.inkTertiary))
                    .frame(width: 6, height: 6)
                Text(versionLabelText(compact: compact))
                    .font(AppPalette.compactFont(weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
            }
            .padding(.horizontal, compact ? 8 : 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                    .fill(palette.dataSurface.opacity(0.9))
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                    .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .help("离线只读词典 · 点击切换版本或添加目录")
        .accessibilityIdentifier("toolbar.versionMenu")
    }

    private func versionLabelText(compact: Bool) -> String {
        if appState.isBuildingIndex, let pending = appState.pendingRelease {
            return compact ? "切换 \(pending.version)…" : "正切换 \(pending.version)…"
        }
        if let rel = appState.selectedRelease {
            return compact ? rel.version : "MedDRA \(rel.version)\(rel.isBilingual ? " · 双语" : " · 单语")"
        }
        return appState.isBuildingIndex ? (compact ? "建库中" : "正在建库…") : (compact ? "版本" : "选择版本")
    }
}
