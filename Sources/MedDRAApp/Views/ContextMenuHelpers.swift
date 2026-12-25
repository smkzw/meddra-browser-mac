import MedDRACore
import SwiftUI

/// Centralized native macOS context menus for dictionary terms and SMQs.
/// (Batch coding & coding audit NSTableView menus live directly inside their respective Coordinators.)
struct TermContextMenu: View {
    @Bindable var appState: AppState
    let term: MedDRATerm
    var preferredPath: HierarchyPath? = nil
    var extraPathChain: [MedDRATerm]? = nil
    var onExpandToggle: (() -> Void)? = nil
    var expandLabel: String? = nil

    var body: some View {
        if let onExpandToggle, let expandLabel {
            Button(expandLabel, action: onExpandToggle)
            Divider()
        }

        Button("复制 8 位代码 (\(term.codeText))") {
            appState.copyToPasteboard(term.codeText, toastMessage: "已复制代码 \(term.codeText)")
        }
        Button("复制 PT · LLT · SOC") {
            copySummary()
        }
        if !term.zh.isEmpty {
            Button("复制中文名称") {
                appState.copyToPasteboard(term.zh, toastMessage: "已复制中文名称")
            }
        }
        if !term.en.isEmpty {
            Button("复制英文名称") {
                appState.copyToPasteboard(term.en, toastMessage: "已复制英文名称")
            }
        }
        if !term.zh.isEmpty && !term.en.isEmpty {
            Button("复制双语名称") {
                appState.copyToPasteboard("\(term.zh) / \(term.en)", toastMessage: "已复制双语名称")
            }
        }
        Button("复制完整 5 级路径") {
            copyFullPath()
        }

        Divider()

        Button("在 5 级树中定位") {
            appState.navigate(to: .term(term, preferredPath: preferredPath), from: .locateInTree)
        }
        Button("在智能检索中查看") {
            appState.switchWorkspace(to: .search)
            appState.setLookupSubTab(.search)
            appState.search.mode = .clinical
            appState.search.query = term.codeText
            Task { await appState.performSearchImmediate(query: term.codeText, explicitSubmit: true) }
        }
        Button("查看上下级与 SMQ") {
            appState.inspectTermSMQs(term)
        }
        .disabled(term.level != .pt && term.level != .llt)
        Button(appState.isPinned(term) ? "从收藏夹移除" : "加入收藏夹") {
            appState.togglePin(term)
        }

        if appState.coding.hasActiveSession && appState.coding.selectedModel != nil && term.level == .llt && term.current {
            Divider()
            Button("带入当前编码行改码") {
                appState.bringTermIntoRecode(term)
            }
        }
    }

    private func copySummary() {
        let resolvedPath: HierarchyPath? = {
            if let preferredPath { return preferredPath }
            return appState.activeReader?.pathsPage(for: term, offset: 0, limit: 1).items.first
        }()
        let summary = formatTermSummary(term: term, path: resolvedPath)
        appState.copyToPasteboard(summary, toastMessage: "已复制 PT · LLT · SOC")
    }

    private func copyFullPath() {
        if let preferredPath {
            appState.copyToPasteboard(
                preferredPath.formattedBreadcrumb(language: appState.language),
                toastMessage: "已复制完整路径"
            )
            return
        }
        if let chain = extraPathChain, !chain.isEmpty {
            let line = chain.map { "\($0.level.shortCode) \($0.codeText) \($0.displayPrimary(language: appState.language))" }.joined(separator: " > ")
            appState.copyToPasteboard(line, toastMessage: "已复制当前树路径")
            return
        }
        guard let reader = appState.activeReader else { return }
        if let primary = reader.pathsPage(for: term, offset: 0, limit: 1).items.first {
            appState.copyToPasteboard(
                primary.formattedBreadcrumb(language: appState.language),
                toastMessage: "已复制完整主 SOC 路径"
            )
        } else {
            appState.copyToPasteboard("\(term.level.shortCode) \(term.codeText) \(term.displayPrimary(language: appState.language))")
        }
    }
}

struct SMQContextMenu: View {
    @Bindable var appState: AppState
    let smq: SMQ

    var body: some View {
        Button("在 SMQ 视图定位并浏览成员") {
            appState.navigate(to: .smq(smq.code), from: .searchSMQ)
        }
        Divider()
        Button("复制 SMQ 代码与名称") {
            let name = smq.displayPrimary(language: appState.language)
            appState.copyToPasteboard("SMQ \(smq.codeText) · \(name)", toastMessage: "已复制 SMQ 代码与名称")
        }
        Button("复制 SMQ 代码 (\(smq.codeText))") {
            appState.copyToPasteboard(smq.codeText, toastMessage: "已复制 SMQ 代码 \(smq.codeText)")
        }
        if !smq.zh.isEmpty {
            Button("复制 SMQ 中文名称") {
                appState.copyToPasteboard(smq.zh, toastMessage: "已复制 SMQ 中文名称")
            }
        }
        if !smq.en.isEmpty {
            Button("复制 SMQ 英文名称") {
                appState.copyToPasteboard(smq.en, toastMessage: "已复制 SMQ 英文名称")
            }
        }
        Divider()
        Button("导出 SMQ 成员表 CSV…") {
            appState.exportSMQCSV(smq: smq)
        }
        Button(appState.isPinned(smqCode: smq.code) ? "从收藏夹移除" : "加入收藏夹") {
            appState.togglePin(smq)
        }
    }
}
