import SwiftUI
import UniformTypeIdentifiers

struct RootWindowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState
    @State private var isDropTargeted = false

    private var palette: AppPalette {
        AppPalette(scheme: appState.preferredColorScheme ?? colorScheme)
    }

    var body: some View {
        ZStack {
            // Layer 0: Clean cool canvas (#FBFCFD Light / #0F1115 Cold Obsidian Dark)
            palette.canvas
                .ignoresSafeArea()

            // Subtle ambient top-edge tint for Liquid Glass depth without yellowing
            LinearGradient(
                colors: palette.isDark
                    ? [Color.fromToken(ThemeTokens.themes.dark.interactive.primary).opacity(0.06), .clear]
                    : [Color.fromToken(ThemeTokens.themes.light.interactive.primary).opacity(0.035), .clear],
                startPoint: .top,
                endPoint: .center
            )
            .frame(height: 220)
            .frame(maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                MergedToolbarView(appState: appState)

                if appState.activeReader == nil || appState.isBuildingIndex {
                    EmptyLibraryView(appState: appState)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Group {
                        switch appState.activeTab {
                        case .search:
                            SearchWorkspaceView(appState: appState)
                        case .browse:
                            BrowseWorkspaceView(appState: appState)
                        case .coding:
                            CodingWorkspaceView(appState: appState)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .ignoresSafeArea(.container, edges: .top)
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

            if isDropTargeted {
                RoundedRectangle(cornerRadius: AppPalette.radiusLG, style: .continuous)
                    .strokeBorder(palette.primary, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(palette.primaryTint.opacity(0.35), in: RoundedRectangle(cornerRadius: AppPalette.radiusLG, style: .continuous))
                    .padding(AppPalette.outerPadding)
                    .overlay {
                        GlassSurface(.card, cornerRadius: AppPalette.radiusLG) {
                            VStack(spacing: 8) {
                                Image(systemName: "arrow.down.doc.fill")
                                    .font(.system(size: 32))
                                    .foregroundStyle(palette.primary)
                                Text("松开以导入 Data Listing 或审阅草稿包")
                                    .font(AppPalette.sectionFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                Text("支持 .xlsx / .xlsm / .csv / .tsv / .meddra-draft.json，仅本地只读解析")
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
}
