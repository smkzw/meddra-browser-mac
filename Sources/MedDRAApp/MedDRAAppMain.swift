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
            CommandMenu("导航") {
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
