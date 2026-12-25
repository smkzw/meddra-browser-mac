import MedDRACore
import SwiftUI

struct MergedToolbarView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState

    var body: some View {
        GlassSurface(.chrome, cornerRadius: 0, shadowEnabled: false) {
            HStack(spacing: 12) {
                // Brand micro-mark + version status badge (natural clearance for traffic lights)
                HStack(spacing: 8) {
                    BrandIconMark(size: 26)
                    VStack(alignment: .leading, spacing: 0.5) {
                        Text("MedDRA 智能编码")
                            .font(AppPalette.bodyFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                        if let rel = appState.selectedRelease, appState.activeReader != nil {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(palette.semantic(.ok).fg)
                                    .frame(width: 5, height: 5)
                                Text("v\(rel.version)\(rel.isBilingual ? " 双语" : " 单语") · 离线")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(palette.inkMuted)
                                    .lineLimit(1)
                            }
                        } else {
                            Text(appState.isBuildingIndex ? "正在建库…" : "未载入词典")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(1)
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)

                if appState.activeReader != nil {
                    workspaceSwitcher
                        .padding(.leading, 8)
                }

                Spacer(minLength: 10)

                if appState.activeReader != nil {
                    // Language segmented pill
                    languageSegment

                    // Version menu selector
                    versionPickerMenu
                }

                // Quick actions strip
                HStack(spacing: 2) {
                    GhostActionButton(icon: "command", help: "快捷跳转 (⌘K)") {
                        appState.showCommandPalette = true
                    }
                    GhostActionButton(icon: "bookmark", help: "收藏夹 (⌘4)") {
                        appState.binHistoryTab = .bin
                        appState.showBinAndHistory = true
                    }
                    GhostActionButton(icon: "clock.arrow.circlepath", help: "操作历史 (⌘5)") {
                        appState.binHistoryTab = .history
                        appState.showBinAndHistory = true
                    }
                    GhostActionButton(icon: "gearshape", help: "设置 (⌘,)") {
                        appState.showSettings = true
                    }
                }
            }
            .padding(.leading, 78) // Clean macOS traffic-light clearance
            .padding(.trailing, 14)
            .frame(height: AppPalette.toolbarHeight)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 1)
            }
        }
    }

    private var workspaceSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(WorkspaceTab.allCases) { tab in
                let isSelected = appState.activeTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        appState.activeTab = tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.iconName)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        Text(tab.labelZh)
                            .font(AppPalette.compactFont(weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                        if tab == .coding, let count = appState.coding.snapshot?.summary.pending, count > 0 {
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
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            .fill(isSelected ? palette.rowSelected : Color.clear)
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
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

    private var languageSegment: some View {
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
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(
                            Capsule().fill(isSelected ? palette.rowSelected : Color.clear)
                        )
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(palette.dataSubtle.opacity(0.85)))
        .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 0.8))
    }

    private var versionPickerMenu: some View {
        Menu {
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
            HStack(spacing: 5) {
                Image(systemName: "books.vertical")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.primary)
                Text(appState.selectedRelease.map { "MedDRA \($0.version)" } ?? "选择版本")
                    .font(AppPalette.compactFont(weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
            }
            .padding(.horizontal, 9)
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
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}
