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
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1380, height: 860)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    appState.showSettings = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                Button("选择 MedDRA 词典文件夹…") {
                    appState.chooseDictionaryFolders()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("导入 Data Listing…") {
                    appState.activeTab = .coding
                    appState.importListingFile()
                }
                .keyboardShortcut("i", modifiers: .command)
            }
            CommandMenu("显示") {
                Button("切换浅色 / 深色外观") {
                    let effective = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ColorScheme.dark : .light
                    appState.toggleLightDarkAppearance(currentResolvedScheme: effective)
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Divider()

                Button(appState.showBrowseSidebar ? "折叠左侧边栏" : "展开左侧边栏") {
                    withAnimation(.easeOut(duration: 0.16)) {
                        appState.showBrowseSidebar.toggle()
                        appState.savePreferences()
                    }
                }
                .keyboardShortcut("s", modifiers: [.option, .command])

                Button(appState.showInspector ? "折叠右侧检查器" : "展开右侧检查器") {
                    withAnimation(.easeOut(duration: 0.16)) {
                        if appState.activeTab == .coding {
                            appState.coding.showEmbeddedInspector.toggle()
                        } else {
                            appState.showInspector.toggle()
                            appState.savePreferences()
                        }
                    }
                }
                .keyboardShortcut("i", modifiers: [.option, .command])
            }
            CommandMenu("导航") {
                Button("后退") {
                    appState.navigateBack()
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(appState.navigationBackStack.isEmpty)

                Button("前进") {
                    appState.navigateForward()
                }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(appState.navigationForwardStack.isEmpty)

                Divider()

                Button("聚焦临床检索") {
                    appState.activeTab = .search
                    appState.focusSearchToken += 1
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("快捷跳转面板") {
                    appState.showCommandPalette = true
                }
                .keyboardShortcut("k", modifiers: .command)

                Divider()

                Button("临床检索") { appState.activeTab = .search }
                    .keyboardShortcut("1", modifiers: .command)
                Button("层级与 SMQ") { appState.activeTab = .browse }
                    .keyboardShortcut("2", modifiers: .command)
                Button("批量编码") { appState.activeTab = .coding }
                    .keyboardShortcut("3", modifiers: .command)

                Divider()

                Button("收藏夹") {
                    appState.binHistoryTab = .bin
                    appState.showBinAndHistory = true
                }
                .keyboardShortcut("4", modifiers: .command)
                Button("操作历史") {
                    appState.binHistoryTab = .history
                    appState.showBinAndHistory = true
                }
                .keyboardShortcut("5", modifiers: .command)
            }
        }
    }
}
