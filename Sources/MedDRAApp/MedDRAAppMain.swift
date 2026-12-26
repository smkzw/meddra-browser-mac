import SwiftUI

@main
struct MedDRAAppMain: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("MedDRA 智能编码") {
            RootWindowView(appState: appState)
                .onAppear {
                    appDelegate.appState = appState
                }
                .onOpenURL { url in
                    appState.enqueueOrOpenExternalURLs([url])
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1380, height: 860)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    if appState.activeReader != nil {
                        appState.switchWorkspace(to: .settings)
                    } else {
                        appState.openRootSheet(.settings)
                    }
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                Button("选择 MedDRA 词典文件夹…") {
                    appState.chooseDictionaryFolders()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("打开新清单…") {
                    if appState.activeTab == .audit {
                        appState.importAuditFile()
                    } else {
                        appState.switchWorkspace(to: .coding)
                        appState.importListingFile()
                    }
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(appState.activeReader == nil)
            }
            CommandGroup(after: .sidebar) {
                let isInspectorShown = appState.activeTab == .coding ? appState.coding.showEmbeddedInspector : appState.showInspector
                Button("切换浅色 / 深色外观") {
                    let effective = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ColorScheme.dark : .light
                    appState.toggleLightDarkAppearance(currentResolvedScheme: effective)
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Divider()

                Button(appState.showBrowseSidebar ? "折叠树边栏" : "展开树边栏") {
                    withAnimation(.easeOut(duration: 0.16)) {
                        appState.showBrowseSidebar.toggle()
                        appState.savePreferences()
                    }
                }
                .keyboardShortcut("s", modifiers: [.option, .command])
                .disabled(appState.activeReader == nil || appState.activeTab != .search || appState.lookupSubTab == .search)

                Button(isInspectorShown ? "折叠右侧检查器" : "展开右侧检查器") {
                    if appState.activeTab == .coding {
                        appState.toggleCodingEmbeddedInspector()
                    } else {
                        withAnimation(.easeOut(duration: 0.16)) {
                            appState.showInspector.toggle()
                            appState.savePreferences()
                        }
                    }
                }
                .keyboardShortcut("i", modifiers: [.option, .command])
                .disabled(appState.activeReader == nil)
            }
            CommandMenu("导航") {
                Button("后退") {
                    appState.navigateBack()
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(appState.navigationBackStack.isEmpty && !(appState.activeTab == .coding && appState.coding.drilldownReturnState != nil))

                Button("前进") {
                    appState.navigateForward()
                }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(appState.navigationForwardStack.isEmpty)

                Divider()

                Button("聚焦临床检索") {
                    appState.switchWorkspace(to: .search)
                    appState.setLookupSubTab(.search)
                    appState.focusSearchToken += 1
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(appState.activeReader == nil)

                Button("快捷跳转面板") {
                    appState.openRootSheet(.commandPalette)
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(appState.activeReader == nil)

                Divider()

                Button("查阅") { appState.switchWorkspace(to: .search) }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(appState.activeReader == nil)
                Button("快捷编码") { appState.switchWorkspace(to: .quickCode) }
                    .keyboardShortcut("2", modifiers: .command)
                    .disabled(appState.activeReader == nil)
                Button("批量编码") { appState.switchWorkspace(to: .coding) }
                    .keyboardShortcut("3", modifiers: .command)
                    .disabled(appState.activeReader == nil)
                Button("编码审核") { appState.switchWorkspace(to: .audit) }
                    .keyboardShortcut("4", modifiers: .command)
                    .disabled(appState.activeReader == nil)
                Button("决策库") { appState.switchWorkspace(to: .decisions) }
                    .keyboardShortcut("5", modifiers: .command)
                    .disabled(appState.activeReader == nil)
                Button("设置") {
                    if appState.activeReader != nil {
                        appState.switchWorkspace(to: .settings)
                    } else {
                        appState.openRootSheet(.settings)
                    }
                }
                .keyboardShortcut("6", modifiers: .command)

                Divider()

                Button("收藏夹") {
                    appState.openRootSheet(.binAndHistory, binTab: .bin)
                }
                .keyboardShortcut("b", modifiers: .command)
                Button("操作历史") {
                    appState.openRootSheet(.binAndHistory, binTab: .history)
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            }
        }
    }
}
