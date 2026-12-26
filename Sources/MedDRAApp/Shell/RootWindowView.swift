import SwiftUI
import UniformTypeIdentifiers

struct RootWindowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState
    @State private var isDropTargeted = false
    @State private var showSwitchBanner = false
    @State private var switchDebounceTask: Task<Void, Never>?

    private var palette: AppPalette {
        AppPalette(scheme: appState.preferredColorScheme ?? colorScheme)
    }

    var body: some View {
        ZStack {
            palette.canvas
                .ignoresSafeArea()

            // Subtle ambient top tint for Liquid Glass depth
            LinearGradient(
                colors: palette.isDark
                    ? [Color.fromToken(ThemeTokens.themes.dark.interactive.primary).opacity(0.055), .clear]
                    : [Color.fromToken(ThemeTokens.themes.light.interactive.primary).opacity(0.03), .clear],
                startPoint: .top,
                endPoint: .center
            )
            .frame(height: 200)
            .frame(maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
            .allowsHitTesting(false)

            // Only show welcome/empty library when activeReader == nil.
            // Switching dictionaries keeps the workspace mounted (zero flash!).
            if appState.activeReader == nil {
                EmptyLibraryView(appState: appState)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .top)
            } else {
                HStack(spacing: 0) {
                    SidebarView(appState: appState)
                    mainWorkspace
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .ignoresSafeArea(.container, edges: .top)
            }

            // Debounced (>150ms) lightweight release-switch indicator overlay
            if showSwitchBanner, appState.isSwitchingRelease, let target = appState.pendingRelease {
                VStack {
                    GlassSurface(.card, cornerRadius: AppPalette.radiusMD, shadowEnabled: true) {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("正在切换至 MedDRA \(target.version)")
                                    .font(AppPalette.compactFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                if let prog = appState.buildProgress {
                                    Text(prog.stage)
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                }
                            }
                            if let frac = appState.buildProgress?.fraction {
                                ProgressView(value: min(1, max(0, frac)))
                                    .progressViewStyle(.linear)
                                    .tint(palette.primary)
                                    .frame(width: 80)
                            }
                            GhostActionButton("取消", tint: palette.semantic(.p1).fg) {
                                appState.cancelBuild()
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                    }
                    .padding(.top, 14)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if isDropTargeted {
                RoundedRectangle(cornerRadius: AppPalette.radiusLG, style: .continuous)
                    .strokeBorder(palette.primary, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(palette.primaryTint.opacity(0.32), in: RoundedRectangle(cornerRadius: AppPalette.radiusLG, style: .continuous))
                    .padding(AppPalette.outerPadding)
                    .overlay {
                        GlassSurface(.card, cornerRadius: AppPalette.radiusLG) {
                            VStack(spacing: 8) {
                                Image(systemName: "arrow.down.doc.fill")
                                    .font(.system(size: 32))
                                    .foregroundStyle(palette.textAccent)
                                Text("松开以导入清单或草稿")
                                    .font(AppPalette.sectionFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                Text("支持 Excel / CSV 临床清单与项目草稿")
                                    .font(AppPalette.compactFont())
                                    .foregroundStyle(palette.inkMuted)
                            }
                            .padding(28)
                        }
                    }
                    .allowsHitTesting(false)
            }

            if let toast = appState.toast, !appState.hasAnyOverlayOpen {
                VStack {
                    Spacer()
                    ToastOverlay(toast: toast)
                        .padding(.bottom, 20)
                }
                .allowsHitTesting(false)
            }
        }
        .background(WindowConfigurator(appState: appState))
        .environment(\.palette, palette)
        .preferredColorScheme(appState.preferredColorScheme)
        .sheet(item: $appState.activeRootSheet) { sheet in
            Group {
                switch sheet {
                case .commandPalette:
                    CommandPaletteSheet(appState: appState)
                case .binAndHistory:
                    BinAndHistorySheet(appState: appState)
                case .settings:
                    SettingsSheet(appState: appState)
                }
            }
            .environment(\.palette, palette)
            .preferredColorScheme(appState.preferredColorScheme)
            .sheetToastOverlay(appState: appState)
        }
        .sheet(isPresented: $appState.showNewProjectSheet) {
            ProjectEditorSheet(appState: appState, editing: nil)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
        .sheet(item: $appState.editingProject) { project in
            ProjectEditorSheet(appState: appState, editing: project)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
        .sheet(isPresented: $appState.showArchiveTempBatchSheet) {
            ArchiveTempBatchSheet(appState: appState)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
        .sheet(
            isPresented: Binding(
                get: {
                    if case .conflict = appState.pendingGlobalConflict { return true }
                    return false
                },
                set: { shown in
                    if !shown { appState.pendingGlobalConflict = nil }
                }
            )
        ) {
            if case .conflict(let existing, let proposed)? = appState.pendingGlobalConflict {
                DecisionPromotionConflictSheet(
                    existing: existing,
                    proposed: proposed,
                    projectCode: appState.selectedProject?.studyCode ?? "工作台",
                    proposedTitleOverride: "拟写入全局通用决策",
                    reader: appState.activeReader,
                    language: appState.language,
                    onCancel: {
                        appState.pendingGlobalConflict = nil
                    },
                    onConfirmOverwrite: {
                        Task {
                            do {
                                let res = try await appState.confirmGlobalDecision(proposed, replacing: existing)
                                if case .saved = res {
                                    appState.showToast("已覆盖全局通用决策", severity: .ok)
                                }
                            } catch {
                                appState.showToast(error.localizedDescription, severity: .p0)
                            }
                        }
                    }
                )
                .id("\(existing.id)|\(existing.updatedAt.timeIntervalSince1970)|\(existing.lltCode)")
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
            }
        }
        .alert(
            appState.pendingColdLoadPrompt?.title ?? "确认切换模型？",
            isPresented: Binding(
                get: { appState.pendingColdLoadPrompt != nil },
                set: { if !$0 { appState.pendingColdLoadPrompt = nil } }
            )
        ) {
            Button("取消", role: .cancel) { appState.pendingColdLoadPrompt = nil }
            Button(appState.pendingColdLoadPrompt?.confirmLabel ?? "继续切换并执行") { appState.confirmPendingColdLoad() }
        } message: {
            Text(appState.pendingColdLoadPrompt?.message ?? "切换模型约需 1–3 分钟，将暂时替换当前主力模型，是否继续？")
        }
        .onChange(of: appState.isSwitchingRelease, initial: true) { _, switching in
            switchDebounceTask?.cancel()
            if switching {
                switchDebounceTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, appState.isSwitchingRelease else { return }
                    withAnimation(.easeOut(duration: 0.16)) { showSwitchBanner = true }
                }
            } else {
                withAnimation(.easeOut(duration: 0.12)) { showSwitchBanner = false }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard !providers.isEmpty else { return false }
            let group = DispatchGroup()
            let lock = NSLock()
            var collected = Array<URL?>(repeating: nil, count: providers.count)
            for (idx, provider) in providers.enumerated() {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    lock.lock()
                    collected[idx] = url
                    lock.unlock()
                }
            }
            group.notify(queue: .main) {
                let ordered = collected.compactMap { $0 }
                guard !ordered.isEmpty else { return }
                appState.enqueueOrOpenExternalURLs(ordered)
            }
            return true
        }
        .task {
            appState.bootstrapIfNeeded()
        }
    }

    @ViewBuilder
    private var mainWorkspace: some View {
        switch appState.activeTab {
        case .search:
            LookupWorkspaceView(appState: appState)
        case .quickCode:
            QuickCodeView(appState: appState)
        case .coding, .audit:
            CodingWorkspaceView(appState: appState)
        case .decisions:
            DecisionLibraryView(appState: appState)
        case .settings:
            SettingsView(appState: appState)
        }
    }
}
