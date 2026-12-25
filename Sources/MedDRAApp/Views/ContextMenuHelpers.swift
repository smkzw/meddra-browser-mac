import MedDRACore
import SwiftUI

/// Centralized native macOS context menus for all 6 object classes:
/// search hits, tree nodes, drill-down cards, inspector nodes, SMQ rows/members, and batch coding rows.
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

        Button("在层级树中定位") {
            appState.navigate(to: .term(term, preferredPath: preferredPath), from: .locateInTree)
        }
        Button("查看所属 SMQ") {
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

struct CodingRowContextMenu: View {
    @Bindable var appState: AppState
    let model: CodingRowDisplayModel
    let isLocked: Bool

    var body: some View {
        if appState.coding.diffSummary != nil,
           appState.coding.diffs[model.id]?.category == .unchangedInherited,
           model.decision.state == .pending {
            Button("沿用上轮签核") {
                Task { @MainActor in
                    do {
                        let count = try await appState.applyInheritedDecisions(termIDs: [model.id])
                        appState.showToast("已沿用 \(count) 条上轮签核编码", severity: .ok)
                    } catch {
                        appState.coding.diagnosticBanner = (
                            title: "沿用上轮签核失败",
                            detail: error.localizedDescription,
                            severity: .p1
                        )
                        appState.showToast(error.localizedDescription, severity: .p0)
                    }
                }
            }
            .disabled(isLocked || appState.coding.isBaselineBusy)
            Divider()
        }

        if !model.isCompound,
           !model.isNonCurrent,
           let top = model.topHit,
           top.term.level == .llt,
           top.term.current,
           top.clinicalWarning?.type != .nonCurrentLLT {
            Button("接受首选建议 (\(top.term.codeText))   A") {
                Task {
                    await appState.applyCodingDecision(
                        termID: model.id,
                        input: DecisionInput(state: .accepted, lltCode: top.term.code, ptCode: top.term.parentPT, note: model.decision.note),
                        toastMessage: "已接受 LLT \(top.term.codeText)"
                    )
                }
            }
            .disabled(isLocked)
        }
        Button("人工改码…   E") {
            appState.coding.recodeTarget = RecodeTarget(
                termID: model.id,
                rawTerm: model.rawTerm,
                codingType: model.codingType,
                decision: model.decision,
                suggestion: model.suggestion
            )
        }
        .disabled(isLocked)

        Button("标记待质疑 / 复合拆分") {
            Task {
                await appState.applyCodingDecision(
                    termID: model.id,
                    input: DecisionInput(
                        state: .querySplit,
                        note: model.decision.note.isEmpty ? "待向研究者核查或拆分。" : model.decision.note
                    ),
                    toastMessage: "已标记待质疑/复合拆分"
                )
            }
        }
        .disabled(isLocked)

        Button("人工拒绝   R") {
            Task {
                await appState.applyCodingDecision(
                    termID: model.id,
                    input: DecisionInput(state: .rejected, note: model.decision.note),
                    toastMessage: "已标记人工拒绝"
                )
            }
        }
        .disabled(isLocked)

        Button("重置待人工确认   U") {
            Task {
                await appState.applyCodingDecision(
                    termID: model.id,
                    input: DecisionInput(state: .pending, note: model.decision.note),
                    toastMessage: "已重置为待人工确认"
                )
            }
        }
        .disabled(isLocked || model.decision.state == .pending)

        Divider()

        Button("在内嵌检查器查看详情   D") {
            appState.openCodingRowInspector(model)
        }
        .disabled(model.displayLLT == nil)

        Button(appState.coding.expandedOccurrenceIDs.contains(model.id) ? "收起出现位置   O" : "展开出现位置   O") {
            appState.coding.toggleOccurrenceExpansion(termID: model.id)
        }

        Divider()

        Button("复制原始表述") {
            appState.copyToPasteboard(model.rawTerm, toastMessage: "已复制原始表述")
        }
        if !(model.isCompound && model.decision.state != .modified),
           let code = model.decision.lltCode ?? model.displayLLT?.code {
            Button("复制 LLT 代码 (\(String(code)))") {
                appState.copyToPasteboard(String(code), toastMessage: "已复制 LLT 代码 \(String(code))")
            }
        }
        Button("复制首条溯源位置") {
            Task {
                guard let session = appState.coding.session else { return }
                let page = await session.occurrencesPage(termID: model.id, offset: 0, limit: 1)
                if let occ = page.items.first {
                    let meta = occ.metadata.filter { !$0.value.isEmpty }.map { "\($0.name):\($0.value)" }.joined(separator: " ")
                    let text = "\(occ.sheet) 第\(occ.row)行 第\(occ.column + 1)列 \(meta)"
                    await MainActor.run {
                        appState.copyToPasteboard(text.trimmingCharacters(in: .whitespaces), toastMessage: "已复制首条溯源位置")
                    }
                }
            }
        }
    }
}
