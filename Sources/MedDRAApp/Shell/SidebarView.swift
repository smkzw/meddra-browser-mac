import MedDRACore
import SwiftUI

/// Left 208pt Liquid Glass fusion sidebar aligned 100% with WHODrug sibling workstation (4+1 + Project Switcher).
struct SidebarView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @State private var showProjectPopover = false
    @State private var projectSearch = ""
    @State private var showArchived = false

    private var activeProjects: [StudyProject] {
        let q = projectSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appState.projects.filter { p in
            !p.archived && (q.isEmpty || p.studyCode.lowercased().contains(q) || p.name.lowercased().contains(q))
        }
    }

    private var archivedProjects: [StudyProject] {
        appState.projects.filter(\.archived)
    }

    var body: some View {
        let leadingPad: CGFloat = appState.isFullScreen ? 14 : max(72, appState.trafficLightTrailingX + 10)
        let brandTopCenter: CGFloat = appState.isFullScreen ? 26 : max(18, min(34, appState.trafficLightMidY))
        let workbenchBadge = appState.workbenchAttentionCount()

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

            // 188×46pt Project Switcher (LG-02 zero decorative edge bars, continuous 8pt radius)
            projectSwitcherButton
                .padding(.horizontal, 10)
                .padding(.top, 6)

            Rectangle()
                .fill(palette.borderSubtle)
                .frame(height: 0.75)
                .padding(.horizontal, 10)
                .padding(.top, 8)

            // 4+1 Primary Navigation (⌘1–4)
            VStack(spacing: 3) {
                ForEach(WorkspaceTab.primaryTabs) { tab in
                    let isSelected = (appState.activeTab == tab) || (tab == .coding && appState.activeTab == .audit)
                    SidebarNavRow(
                        tab: tab,
                        selected: isSelected,
                        badgeCount: tab == .coding ? workbenchBadge : 0,
                        badgeSeverity: .p1,
                        onBadgeTap: tab == .coding ? {
                            appState.switchWorkspace(to: .coding, animated: true)
                            if appState.coding.hasActiveSession {
                                appState.showingProjectOverview = false
                                if appState.workbenchMode == .review {
                                    appState.coding.reviewFilter = .needsReview
                                } else {
                                    appState.coding.triageFilter = .manualAttention
                                    appState.coding.statusGroupFilter = .attention
                                }
                            } else if appState.selectedProject != nil {
                                appState.showingProjectOverview = true
                                appState.projectOverviewTab = .queries
                            }
                        } : nil
                    ) {
                        appState.switchWorkspace(to: tab, animated: true)
                    }
                    .accessibilityIdentifier("sidebar.tab.\(tab.rawValue)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)

            Spacer(minLength: 10)

            // Bottom fixed stack: Settings (⌘,) + dual-row status card + 3-state appearance toggle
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

    private var projectSwitcherDotColor: Color {
        if appState.projectDictionaryMismatch { return palette.semantic(.p1).fg }
        if appState.selectedProject != nil { return palette.semantic(.ok).fg }
        return palette.primary
    }

    private var projectSwitcherButton: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
        let study = appState.selectedProject
        let title = study?.studyCode ?? "临时工作区"
        let subtitle: String = {
            if let study {
                let batchCount = appState.projectBatches.count
                return "MedDRA \(study.boundDictionaryEdition) · \(batchCount) 批次"
            }
            return "免建项目 · 单次导入"
        }()

        return ProjectSwitcherButtonSurface(
            dotColor: projectSwitcherDotColor,
            title: title,
            subtitle: subtitle,
            shape: shape
        ) {
            projectSearch = ""
            showProjectPopover.toggle()
        }
        .accessibilityIdentifier("sidebar.projectSwitcher")
        .popover(isPresented: $showProjectPopover, arrowEdge: .trailing) {
            projectPopoverContent
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
        }
    }

    private var projectPopoverContent: some View {
        let totalActive = appState.projects.filter { !$0.archived }.count
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("切换研究项目")
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Text("\(totalActive) 个活跃")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
            }
            .padding(.horizontal, 4)

            if totalActive >= 6 {
                let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkMuted)
                    TextField("", text: $projectSearch, prompt: Text(""))
                        .textFieldStyle(.plain)
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkPrimary)
                        .highContrastPlaceholder("筛选项目编号或名称…", isEmpty: projectSearch.isEmpty, font: AppPalette.compactFont())
                }
                .padding(.horizontal, 8)
                .frame(height: AppPalette.toolbarControlHeight)
                .background(palette.dataSurface, in: shape)
                .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
            }

            if !activeProjects.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(activeProjects) { project in
                            let isCurrent = appState.projectID == project.id
                            let dictMismatch = appState.activeIdentity != nil && project.dictionary != appState.activeIdentity
                            Button {
                                showProjectPopover = false
                                Task { await appState.switchProjectSafely(to: project) }
                            } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(dictMismatch ? palette.semantic(.p1).fg : palette.semantic(.ok).fg)
                                        .frame(width: 6, height: 6)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(project.studyCode)
                                            .font(AppPalette.compactFont(weight: .semibold))
                                            .foregroundStyle(palette.inkPrimary)
                                            .lineLimit(1)
                                        let desc = project.name == project.studyCode || project.name.isEmpty
                                            ? "MedDRA \(project.boundDictionaryEdition)"
                                            : "\(project.name) · v\(project.boundDictionaryEdition)"
                                        Text(desc)
                                            .font(AppPalette.microFont())
                                            .foregroundStyle(palette.inkMuted)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    if isCurrent {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(palette.textAccentHover)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                                .interactiveRowStyle(selected: isCurrent, cornerRadius: AppPalette.radiusSM)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 200)
            } else if totalActive == 0 {
                Text("暂无已保存项目，可先新建项目或直接使用临时工作区。")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            } else {
                Text("无匹配项目")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }

            Divider().overlay(palette.borderSubtle)

            // Permanent temporary workspace entry
            Button {
                showProjectPopover = false
                Task { await appState.switchProjectSafely(to: nil) }
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(palette.primary)
                        .frame(width: 6, height: 6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("临时工作区（快速导入）")
                            .font(AppPalette.compactFont(weight: .medium))
                            .foregroundStyle(palette.inkPrimary)
                        Text("免建项目，单次导入随时归档")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                    Spacer()
                    if appState.selectedProject == nil {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textAccentHover)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .interactiveRowStyle(selected: appState.selectedProject == nil, cornerRadius: AppPalette.radiusSM)
            }
            .buttonStyle(.plain)

            // Collapsible archived projects
            if !archivedProjects.isEmpty {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { showArchived.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showArchived ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("已归档项目（\(archivedProjects.count)）")
                            .font(AppPalette.microFont(weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(palette.inkMuted)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showArchived {
                    VStack(spacing: 2) {
                        ForEach(archivedProjects) { arch in
                            HStack(spacing: 6) {
                                Text(arch.studyCode)
                                    .font(AppPalette.microFont(weight: .medium))
                                    .foregroundStyle(palette.inkBody)
                                    .lineLimit(1)
                                Spacer()
                                GhostActionButton("恢复并打开", tint: palette.textAccent) {
                                    showProjectPopover = false
                                    Task {
                                        var restored = arch
                                        restored.archived = false
                                        do {
                                            let saved = try await appState.saveProject(restored)
                                            await appState.switchProjectSafely(to: saved)
                                        } catch {
                                            appState.showToast(error.localizedDescription, severity: .p1)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                        }
                    }
                }
            }

            Divider().overlay(palette.borderSubtle)

            Button {
                showProjectPopover = false
                appState.showNewProjectSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textAccentHover)
                    Text("新建研究项目…")
                        .font(AppPalette.compactFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                    Text("⌘⇧N")
                        .font(AppPalette.codeFont(size: 10))
                        .foregroundStyle(palette.inkMuted)
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
                .interactiveRowStyle(selected: false, cornerRadius: AppPalette.radiusSM)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sidebar.newProjectButton")
        }
        .padding(10)
        .frame(width: 276)
        .background(palette.elevated)
    }

    private var sidebarStatusCard: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            // Row 1: Dictionary version & explicit language label (+ mismatch one-click pill)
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
                        .fill(
                            appState.projectDictionaryMismatch
                                ? palette.semantic(.p0).fg
                                : (appState.isSwitchingRelease ? palette.semantic(.p2).fg : (appState.activeReader != nil ? palette.semantic(.ok).fg : palette.inkMuted))
                        )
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

            if appState.projectDictionaryMismatch, let bound = appState.selectedProject?.dictionary {
                let p0 = palette.semantic(.p0)
                Button {
                    appState.switchBackToVersion(bound.version, preferredSignature: bound.sourceSignature)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("版本不符 · 切回 v\(bound.version)")
                            .font(AppPalette.microFont(weight: .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(p0.fg)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(p0.bg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(p0.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sidebar.switchBackProjectDict")
            }

            Rectangle()
                .fill(palette.borderSubtle.opacity(0.75))
                .frame(height: 0.75)

            // Row 2: AI status -> jump straight to AI settings
            Button {
                appState.openAISettings()
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(appState.isAIConfigured ? palette.semantic(.p3).fg : palette.inkMuted)
                        .frame(width: 6, height: 6)
                    Text(appState.aiStatusSummary)
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(palette.inkBody)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(palette.inkMuted)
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

private struct ProjectSwitcherButtonSurface: View {
    @Environment(\.palette) private var palette
    let dotColor: Color
    let title: String
    let subtitle: String
    let shape: RoundedRectangle
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 6, height: 6)
                        Text(title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 12)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
            }
            .padding(.horizontal, 10)
            .frame(height: 46)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                hovering ? palette.rowHover : (palette.isDark ? palette.dataSubtle : palette.dataSurface),
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    hovering ? palette.primary.opacity(0.45) : palette.borderStrong,
                    lineWidth: 0.85
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("切换研究项目或临时工作区（⌘⇧N 新建）")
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
                .help("点击直达待处理项")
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
