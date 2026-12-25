import AppKit
import MedDRACore
import SwiftUI

struct CodingWorkspaceView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @State private var inspectorDragStart: Double?
    @State private var batchNoteText: String = ""
    @State private var batchNoteState: ReviewState = .querySplit
    @State private var exportRange: CodingState.ResultRange = .filtered
    @State private var exportReceipt: ExportReceipt? = nil
    @State private var exportWasPartial: Bool = false
    @State private var aiRequestingRowID: String? = nil

    private var isLocked: Bool { appState.isCodingLocked }

    var body: some View {
        VStack(spacing: 0) {
            pageHeader

            GeometryReader { outerGeo in
                let maxInspWidth = min(460.0, max(300.0, Double(outerGeo.size.width) - 620.0))
                let effectiveInspWidth = min(max(300.0, appState.codingInspectorWidth), maxInspWidth)

                HStack(spacing: 0) {
                    VStack(spacing: 8) {
                        if let diag = appState.coding.diagnosticBanner {
                            DiagnosticBanner(
                                title: diag.title,
                                detail: diag.detail,
                                severity: diag.severity,
                                onCopy: {
                                    appState.copyToPasteboard("\(diag.title)\n\(diag.detail)", toastMessage: "已复制诊断信息")
                                },
                                onDismiss: {
                                    appState.coding.diagnosticBanner = nil
                                }
                            )
                        }

                        if appState.coding.hasActiveSession {
                            activeSessionContent
                        } else {
                            emptyDropZoneView
                        }
                    }
                    .padding(.leading, AppPalette.outerPadding)
                    .padding(.trailing, appState.coding.showEmbeddedInspector ? 0 : AppPalette.outerPadding)
                    .padding(.bottom, AppPalette.outerPadding)
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)

                    if appState.coding.showEmbeddedInspector {
                        SplitResizeHandle(
                            onDrag: { delta in
                                if inspectorDragStart == nil { inspectorDragStart = effectiveInspWidth }
                                if let start = inspectorDragStart {
                                    appState.codingInspectorWidth = min(max(300, start - Double(delta)), maxInspWidth)
                                }
                            },
                            onEnd: {
                                inspectorDragStart = nil
                                appState.savePreferences()
                            },
                            onDoubleClick: {
                                withAnimation(.easeOut(duration: 0.16)) { appState.codingInspectorWidth = 380 }
                                appState.savePreferences()
                            }
                        )
                        .padding(.bottom, AppPalette.outerPadding)

                        codingInspectorSidebar
                            .frame(width: effectiveInspWidth)
                            .padding(.trailing, AppPalette.outerPadding)
                            .padding(.bottom, AppPalette.outerPadding)
                    }
                }
            }
        }
        .sheet(isPresented: $appState.coding.showColumnMapper) {
            ColumnMapperSheet(appState: appState)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
        .sheet(item: $appState.coding.recodeTarget) { target in
            RecodeSheet(appState: appState, target: target)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
        .sheet(isPresented: $appState.coding.showBatchNoteSheet) {
            batchNoteSheet
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
        .sheet(isPresented: $appState.coding.showExportSummarySheet, onDismiss: {
            exportReceipt = nil
            exportWasPartial = false
        }) {
            if exportReceipt != nil {
                exportSummarySheet
                    .environment(\.palette, palette)
                    .preferredColorScheme(appState.preferredColorScheme)
            } else {
                exportSummarySheet
                    .environment(\.palette, palette)
                    .preferredColorScheme(appState.preferredColorScheme)
                    .sheetToastOverlay(appState: appState)
            }
        }
        .sheet(isPresented: $appState.coding.showTermMatchInheritSheet, onDismiss: {
            appState.coding.inheritConfirmScope = .allEligible
        }) {
            BaselineInheritConfirmSheet(appState: appState)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
        .sheet(item: $appState.coding.draftMismatch) { ctx in
            DraftMismatchSheet(appState: appState, context: ctx)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MedDRAVerifyShowExportReceipt"))) { note in
            if let receipt = note.object as? ExportReceipt {
                appState.dismissToast()
                appState.lastAIBatch = nil
                exportReceipt = receipt
                exportWasPartial = false
                appState.coding.showExportSummarySheet = true
            }
        }
    }

    // MARK: - UX-01 Clean PageHeader with DocumentSwitcherCapsule
    private var pageHeader: some View {
        PageHeader {
            HStack(spacing: 10) {
                Text("批量编码")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .fixedSize(horizontal: true, vertical: false)

                if appState.coding.hasActiveSession {
                    let isDirty = appState.coding.codingDirty || appState.coding.session?.unsaved.value == true
                    DocumentSwitcherCapsule(
                        appState: appState,
                        kind: .coding,
                        filename: appState.coding.sourceFilename,
                        itemCount: appState.coding.rowSummaries.count,
                        isDirty: isDirty,
                        isLocked: isLocked,
                        sourceURL: appState.coding.lastListingURL,
                        onOpenNew: { appState.importListingFile() },
                        onReconfigureMapping: appState.coding.lastListingURL != nil ? {
                            Task { await appState.reopenColumnMapperFromFile() }
                        } : nil,
                        onCloseCurrent: { appState.closeCurrentCodingWithConfirm() }
                    )

                    if let ver = appState.coding.boundDictionary?.version {
                        if isLocked {
                            Button {
                                appState.switchBackToVersion(ver)
                            } label: {
                                SeverityBadge(severity: .p0, text: "v\(ver) · 切回")
                            }
                            .buttonStyle(.plain)
                            .help("点击切回词典版本 \(ver)")
                        } else {
                            SeverityBadge(severity: .p3, text: "v\(ver)")
                        }
                    }

                    if isDirty {
                        CleanDropdownButton {
                            Button("保存草稿…") { appState.saveDraftPack() }
                            Button("导出编码结果…") {
                                exportReceipt = nil
                                exportRange = .all
                                appState.coding.showExportSummarySheet = true
                            }
                            .disabled(isLocked)
                        } label: {
                            SeverityBadge(severity: .p2, text: "未保存")
                        }
                        .help("点击保存草稿或导出编码结果")
                    }
                }
            }
        } trailing: {
            if appState.coding.hasActiveSession {
                HStack(spacing: 8) {
                    SecondaryActionButton(title: "新文件", icon: "plus") {
                        appState.importListingFile()
                    }
                    .accessibilityIdentifier("coding.importButton")

                    PrimaryActionButton(
                        title: "导出编码结果",
                        icon: "square.and.arrow.up",
                        isEnabled: !isLocked
                    ) {
                        exportReceipt = nil
                        exportWasPartial = false
                        exportRange = .filtered
                        appState.coding.showExportSummarySheet = true
                    }
                    .accessibilityIdentifier("coding.exportButton")

                    moreMenuButton
                }
            } else {
                HStack(spacing: 8) {
                    SecondaryActionButton(title: "载入草稿", icon: "doc.badge.clock") {
                        appState.openDraftPack()
                    }
                }
            }
        }
    }

    private var moreMenuButton: some View {
        let attentionCount = appState.coding.domainStats[.attention, default: 0]
        return CleanDropdownButton {
            if attentionCount > 0 {
                Button("AI 补编需关注项 (\(attentionCount))") {
                    triggerAIBatch()
                }
                .disabled(isLocked || appState.coding.isSuggesting)
                Divider()
            }
            if appState.coding.lastListingURL != nil {
                Button("调整列映射…") {
                    Task { await appState.reopenColumnMapperFromFile() }
                }
            }
            Button("对比上轮编码…") {
                appState.chooseBaselineFile()
            }
            .disabled(isLocked || appState.coding.isBaselineBusy)
            Button("重新本地匹配 / AI 补编") {
                Task { await appState.runBatchSuggestions() }
            }
            .disabled(isLocked || appState.coding.isSuggesting)
            Divider()
            Button("保存草稿…") {
                appState.saveDraftPack()
            }
            Button("载入草稿…") {
                appState.openDraftPack()
            }
            Divider()
            Button("重置自动匹配结果（保留人工决定）") {
                Task {
                    await appState.coding.session?.clearAutomaticCache()
                    if let reader = appState.activeReader, !isLocked {
                        await appState.coding.refreshFromSession(reader: reader, currentIdentity: { appState.activeIdentity })
                    }
                    appState.showToast("已重置本次自动匹配结果", severity: .ok)
                }
            }
            .disabled(isLocked)
        } label: {
            ToolbarDropdownLabel(title: "更多", icon: "ellipsis", showsChevron: false)
        }
        .accessibilityIdentifier("coding.moreMenu")
    }

    // MARK: - Empty Drop Zone + In-memory Recent Tasks
    private var emptyDropZoneView: some View {
        VStack(spacing: 16) {
            Spacer()
            GlassSurface(.card, cornerRadius: AppPalette.radiusLG, shadowEnabled: true) {
                VStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: AppPalette.radiusLG, style: .continuous)
                            .fill(palette.primaryTint)
                            .frame(width: 56, height: 56)
                        Image(systemName: "tablecells")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(palette.textAccentHover)
                    }

                    VStack(spacing: 6) {
                        Text("批量编码")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("拖入 Excel / CSV 清单，自动按域识别并编码")
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkMuted)
                    }

                    if appState.coding.isImporting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在读取工作表…")
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkBody)
                        }
                    } else {
                        HStack(spacing: 10) {
                            PrimaryActionButton(title: "导入清单", icon: "square.and.arrow.down", form: true) {
                                appState.importListingFile()
                            }
                            SecondaryActionButton(title: "载入草稿", icon: "doc.badge.clock", form: true) {
                                appState.openDraftPack()
                            }
                        }
                    }

                    Text("不修改原文件 · 隐私字段自动跳过")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 32)
                .frame(width: 480)
            }

            RecentTasksEmptyCard(appState: appState)
            Spacer()
        }
    }

    // MARK: - Active Session Content
    private var activeSessionContent: some View {
        let domains = appState.coding.presentDomains
        let domainCounts = appState.coding.domainSummaryCounts()
        let filteredRows = appState.coding.filteredRowSummaries()
        let stats = appState.coding.domainStats
        let boundVersion = appState.coding.boundDictionary?.version ?? ""
        let attentionCount = stats[.attention, default: 0]

        return VStack(spacing: 8) {
            if case .versionLocked(let reason) = appState.coding.sessionStatus {
                let p0 = palette.semantic(.p0)
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(p0.fg)
                    Text("此清单使用 MedDRA \(boundVersion) · \(reason.messageZh)")
                        .font(AppPalette.compactFont(weight: .medium))
                        .foregroundStyle(p0.fg)
                        .lineLimit(1)
                    Spacer()
                    SecondaryActionButton(title: "切回 \(boundVersion)", icon: "arrow.uturn.backward", tint: p0.fg) {
                        appState.switchBackToVersion(boundVersion)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(p0.bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                        .strokeBorder(p0.border, lineWidth: 0.85)
                )
            }

            if domains.count > 1 {
                HStack(spacing: 8) {
                    domainSegmentedBar(domains: domains, counts: domainCounts)
                    Spacer(minLength: 0)
                }
                .accessibilityIdentifier("coding.domainBar")
            }

            // Single-row GEOM-01 30pt status filter + AI batch entry + search bar
            HStack(spacing: 6) {
                ForEach(CodingStatusGroupFilter.allCases) { group in
                    let active = appState.coding.statusGroupFilter == group
                    let count = statusGroupCount(group, stats: stats)
                    Button {
                        appState.coding.statusGroupFilter = (group != .all && active) ? .all : group
                    } label: {
                        HStack(spacing: 4) {
                            Text(group.labelZh)
                                .font(AppPalette.compactFont(weight: active ? .semibold : .medium))
                                .lineLimit(1)
                            if group == .all || count > 0 || active {
                                Text("\(count)")
                                    .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                                    .foregroundStyle(active ? palette.textAccentHover : palette.inkMuted)
                            }
                        }
                        .foregroundStyle(active ? palette.inkPrimary : palette.inkBody)
                        .padding(.horizontal, 9)
                        .frame(height: AppPalette.toolbarControlHeight)
                        .background(active ? palette.rowSelected : palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                                .strokeBorder(active ? palette.primary.opacity(0.45) : palette.borderSubtle, lineWidth: 0.85)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("coding.filter.\(group.rawValue)")
                }

                if attentionCount > 0 {
                    SecondaryActionButton(
                        title: appState.coding.isSuggesting ? "辨析中…" : "AI 补编 (\(attentionCount))",
                        icon: "sparkles",
                        compact: true,
                        isEnabled: !isLocked && !appState.coding.isSuggesting
                    ) {
                        triggerAIBatch()
                    }
                    .help("对当前需关注项逐条发起 AI 辅助辨析")
                    .accessibilityIdentifier("coding.aiBatchAttention")
                }

                Spacer(minLength: 6)

                let searchShape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkMuted)
                    TextField("", text: $appState.coding.tableSearch, prompt: Text(""))
                        .textFieldStyle(.plain)
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkPrimary)
                        .highContrastPlaceholder("搜索原话 / 代码 / 术语…", isEmpty: appState.coding.tableSearch.isEmpty, font: AppPalette.compactFont())
                    if !appState.coding.tableSearch.isEmpty {
                        Button {
                            appState.coding.tableSearch = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.inkMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .frame(width: 200, height: AppPalette.toolbarControlHeight)
                .background(palette.dataSurface, in: searchShape)
                .overlay(searchShape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
            }

            if appState.coding.isSuggesting, let prog = appState.coding.suggestionProgress {
                HStack(spacing: 10) {
                    ProgressView(value: prog.total > 0 ? Double(prog.completed) / Double(prog.total) : 0)
                        .progressViewStyle(.linear)
                        .tint(palette.primary)
                    Text(appState.coding.supplementingAI
                         ? "AI 辅助辨析 \(prog.completed) / \(prog.total)"
                         : "本地匹配 \(prog.completed) / \(prog.total)")
                        .font(AppPalette.codeFont(size: 11))
                        .foregroundStyle(palette.inkBody)
                        .fixedSize(horizontal: true, vertical: false)
                    GhostActionButton("取消", tint: palette.semantic(.p1).fg) {
                        appState.coding.cancelSuggestion()
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
            } else if let batch = appState.lastAIBatch {
                let sev: SeverityLevel = batch.failed > 0 ? .p2 : .ok
                let st = palette.semantic(sev)
                HStack(spacing: 8) {
                    Image(systemName: batch.failed > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(st.fg)
                    Text("AI 补编完成：匹配 \(batch.matched) 条 · 待核建议 \(batch.attention) 条 · 跳过 \(batch.skipped) 条 · 失败 \(batch.failed) 条" + (batch.firstError.map { " · \($0)" } ?? ""))
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(st.fg)
                        .lineLimit(1)
                    Spacer()
                    GhostActionButton(icon: "xmark", tint: st.fg, help: "收起汇总") {
                        appState.lastAIBatch = nil
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(st.bg, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                        .strokeBorder(st.border, lineWidth: 0.75)
                )
            }

            if let diffSummary = appState.coding.diffSummary {
                CodingBaselineSummaryBar(
                    appState: appState,
                    diffSummary: diffSummary,
                    boundVersion: boundVersion,
                    isLocked: isLocked
                )
            }

            // 120fps NSTableView inside pure opaque reading surface (LG-01)
            DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
                VStack(spacing: 0) {
                    if filteredRows.isEmpty {
                        VStack(spacing: 8) {
                            Spacer()
                            Text("当前筛选无匹配记录")
                                .font(AppPalette.bodyFont())
                                .foregroundStyle(palette.inkMuted)
                            if appState.coding.statusGroupFilter != .all || !appState.coding.tableSearch.isEmpty {
                                SecondaryActionButton(title: "清除筛选") {
                                    appState.coding.clearExtraFilters()
                                }
                            }
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        CodingTableRepresentable(
                            rows: filteredRows,
                            structureToken: appState.coding.tableStructureToken,
                            delta: appState.coding.lastDelta,
                            selectedTermID: appState.coding.selectedTermID,
                            selectedRowIDs: appState.coding.selectedRowIDs,
                            pendingScrollRowID: appState.coding.pendingScrollRowID,
                            scrollRequestNonce: appState.coding.scrollRequest?.nonce,
                            sortColumn: appState.coding.sortColumn,
                            sortAscending: appState.coding.sortAscending,
                            language: appState.language,
                            palette: palette,
                            isLocked: isLocked,
                            canInheritRow: { rowID in
                                appState.coding.diffSummary != nil
                                    && appState.coding.diffs[rowID]?.category == .unchangedInherited
                                    && appState.coding.rowSummaries.first(where: { $0.id == rowID })?.status == .attention
                            },
                            onSelectRow: { rowID in
                                appState.coding.selectedTermID = rowID
                                if appState.coding.showEmbeddedInspector {
                                    appState.coding.inspectorOwnerTermID = rowID
                                    let row = filteredRows.first(where: { $0.id == rowID }) ?? appState.coding.rowSummaries.first(where: { $0.id == rowID })
                                    if let code = row?.llt?.code, let term = appState.activeReader?.term(code: code, level: .llt) {
                                        appState.inspect(term: term, recordHistoryEntry: false)
                                    } else {
                                        appState.inspectorSelection = nil
                                    }
                                    Task { await appState.loadCodingRowDetail(id: rowID, lltCode: row?.llt?.code) }
                                }
                            },
                            onMultiSelectChange: { ids in
                                appState.coding.selectedRowIDs = ids
                            },
                            onClickLLT: { rowID in
                                appState.toggleCodingLLTInspector(rowID: rowID)
                            },
                            onDoubleClickLLT: { rowID in
                                guard !isLocked, appState.coding.isVisible(rowID),
                                      let row = appState.coding.rowSummaries.first(where: { $0.id == rowID }),
                                      let code = row.llt?.code,
                                      let term = appState.activeReader?.term(code: code, level: .llt) else { return }
                                appState.coding.selectedTermID = rowID
                                appState.navigate(to: .term(term), from: .locateInTree)
                            },
                            onCopyCode: { code in
                                appState.copyToPasteboard(String(code), toastMessage: "已复制代码 \(String(code))")
                            },
                            onCopyRaw: { text in
                                appState.copyToPasteboard(text, toastMessage: "已复制原话")
                            },
                            onCopyVerbatimAndCoding: { row in
                                appState.copyToPasteboard(formatVerbatimAndCoding(row), toastMessage: "已复制原话与编码")
                            },
                            onAcceptDisplayed: { rowID, expectedLLT in
                                Task {
                                    do {
                                        try await appState.acceptDisplayed(id: rowID, expectedLLT: expectedLLT)
                                        appState.showToast("已采纳 LLT \(String(expectedLLT))", severity: .ok)
                                    } catch {
                                        appState.showToast(error.localizedDescription, severity: .p1)
                                    }
                                }
                            },
                            onRequestAI: { rowID in
                                triggerSingleAI(rowID: rowID)
                            },
                            onApplyInherited: { rowID in
                                Task {
                                    do {
                                        let count = try await appState.applyInheritedDecisions(termIDs: [rowID])
                                        appState.showToast("已沿用 \(count) 条上轮签核编码", severity: .ok)
                                    } catch {
                                        appState.showToast(error.localizedDescription, severity: .p1)
                                    }
                                }
                            },
                            onBatchQuery: { ids in
                                appState.coding.selectedRowIDs = Set(ids)
                                batchNoteState = .querySplit
                                batchNoteText = ""
                                appState.coding.showBatchNoteSheet = true
                            },
                            onBatchIgnore: { ids in
                                appState.coding.selectedRowIDs = Set(ids)
                                Task { await appState.applyBatchDecisionToSelected(state: .rejected, note: "") }
                            },
                            onExportSelected: { ids in
                                appState.coding.selectedRowIDs = Set(ids)
                                exportReceipt = nil
                                exportRange = .selected
                                appState.coding.showExportSummarySheet = true
                            },
                            onCopyBatchFormatted: { items in
                                let text = items.map { formatVerbatimAndCoding($0) }.joined(separator: "\n")
                                appState.copyToPasteboard(text, toastMessage: "已复制 \(items.count) 条原话与编码")
                            },
                            onRecode: { rowID in openRecode(rowID: rowID) },
                            onQuery: { rowID in markQuery(rowID: rowID) },
                            onIgnore: { rowID in markIgnored(rowID: rowID) },
                            onClearDecision: { rowID in clearDecision(rowID: rowID) },
                            onSaveDecision: { rowID in saveDecisionToStore(rowID: rowID) },
                            onLocateInTree: { rowID in
                                guard !isLocked, appState.coding.isVisible(rowID),
                                      let row = appState.coding.rowSummaries.first(where: { $0.id == rowID }),
                                      let code = row.llt?.code,
                                      let term = appState.activeReader?.term(code: code, level: .llt) else { return }
                                appState.coding.selectedTermID = rowID
                                appState.navigate(to: .term(term), from: .locateInTree)
                            },
                            onSortChange: { col in
                                appState.coding.toggleSort(column: col)
                                appState.coding.tableStructureToken &+= 1
                            },
                            onClearPendingScroll: {
                                appState.coding.pendingScrollRowID = nil
                            }
                        )
                    }

                    if appState.coding.snapshotIDs(.selected).count >= 2 {
                        Divider().overlay(palette.borderSubtle)
                        inlineBatchBar
                    }

                    Divider().overlay(palette.borderSubtle)
                    minimalStatusBar(stats: stats, visibleCount: filteredRows.count)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func domainSegmentedBar(domains: [CodingType], counts: [CodingType: (total: Int, attention: Int)]) -> some View {
        let items: [SegmentedItem<String>] = domains.map { d in
            let info = counts[d] ?? (0, 0)
            let shortLabel: String = {
                switch d {
                case .ae: return "AE 不良事件"
                case .mh: return "MH 既往病史"
                case .sh: return "SH 手术史"
                case .pr: return "PR 操作"
                case .allergy: return "ALR 过敏史"
                case .ds: return "DS 疾病史"
                default: return d.shortBadge
                }
            }()
            return SegmentedItem(value: d.rawValue, title: shortLabel, count: info.total, hasDot: info.attention > 0)
        } + [
            SegmentedItem(value: "__ALL__", title: "全部", count: appState.coding.rowSummaries.count, hasDot: false)
        ]

        return RefinedSegmentedControl(
            items: items,
            selection: Binding(
                get: { appState.coding.codingTypeFilter?.rawValue ?? "__ALL__" },
                set: { next in
                    appState.coding.selectDomain(next == "__ALL__" ? nil : CodingType(rawValue: next))
                }
            )
        )
    }

    private func statusGroupCount(_ group: CodingStatusGroupFilter, stats: [CodingStatus: Int]) -> Int {
        switch group {
        case .all: return stats.values.reduce(0, +)
        case .attention: return stats[.attention, default: 0]
        case .matched: return stats[.matched, default: 0]
        case .adjusted: return stats[.adjusted, default: 0]
        case .queryOrIgnored: return stats[.query, default: 0] + stats[.ignored, default: 0]
        }
    }

    // Clickable bottom summary bar (every count drills down & scrolls to first row!)
    private func minimalStatusBar(stats: [CodingStatus: Int], visibleCount: Int) -> some View {
        let domainName = appState.coding.codingTypeFilter.map { "\($0.shortBadge) 域" } ?? "全部域"
        let total = stats.values.reduce(0, +)
        let matched = stats[.matched, default: 0]
        let adjusted = stats[.adjusted, default: 0]
        let attention = stats[.attention, default: 0]
        let query = stats[.query, default: 0]
        let ignored = stats[.ignored, default: 0]

        func filterAndJump(_ group: CodingStatusGroupFilter) {
            appState.coding.statusGroupFilter = group
            if let first = appState.coding.filteredRowSummaries().first {
                appState.coding.selectedTermID = first.id
                appState.coding.pendingScrollRowID = first.id
            }
        }

        return HStack(spacing: 8) {
            statusCountButton("\(domainName) \(total) 条", active: appState.coding.statusGroupFilter == .all) {
                filterAndJump(.all)
            }
            if matched > 0 {
                statusDot()
                statusCountButton("已匹配 \(matched)", active: appState.coding.statusGroupFilter == .matched) { filterAndJump(.matched) }
            }
            if adjusted > 0 {
                statusDot()
                statusCountButton("已调整 \(adjusted)", active: appState.coding.statusGroupFilter == .adjusted) { filterAndJump(.adjusted) }
            }
            if attention > 0 {
                statusDot()
                statusCountButton("需关注 \(attention)", active: appState.coding.statusGroupFilter == .attention, highlight: true) { filterAndJump(.attention) }
            }
            if query > 0 {
                statusDot()
                statusCountButton("待质疑 \(query)", active: appState.coding.statusGroupFilter == .queryOrIgnored) { filterAndJump(.queryOrIgnored) }
            }
            if ignored > 0 {
                statusDot()
                statusCountButton("已忽略 \(ignored)", active: appState.coding.statusGroupFilter == .queryOrIgnored) { filterAndJump(.queryOrIgnored) }
            }
            Spacer()
            if visibleCount != total {
                Text("当前显示 \(visibleCount) 条")
                    .font(AppPalette.codeFont(size: 11))
                    .foregroundStyle(palette.inkMuted)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(palette.dataSubtle)
    }

    private func statusDot() -> some View {
        Text("·")
            .font(AppPalette.codeFont(size: 11))
            .foregroundStyle(palette.inkMuted)
    }

    private func statusCountButton(_ text: String, active: Bool, highlight: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(AppPalette.codeFont(size: 11, weight: active || highlight ? .semibold : .regular))
                .foregroundStyle(active ? palette.textAccent : (highlight ? palette.semantic(.p2).fg : palette.inkMuted))
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .help("点击筛选并定位至首条记录")
    }

    private var inlineBatchBar: some View {
        let count = appState.coding.snapshotIDs(.selected).count
        return HStack(spacing: 8) {
            Text("已选 \(count) 条")
                .font(AppPalette.compactFont(weight: .semibold))
                .foregroundStyle(palette.textAccentHover)
            Spacer()
            SecondaryActionButton(title: "批量质疑", icon: "exclamationmark.bubble", isEnabled: !isLocked) {
                batchNoteState = .querySplit
                batchNoteText = ""
                appState.coding.showBatchNoteSheet = true
            }
            SecondaryActionButton(title: "批量忽略", icon: "nosign", isEnabled: !isLocked) {
                Task { await appState.applyBatchDecisionToSelected(state: .rejected, note: "") }
            }
            SecondaryActionButton(title: "导出选中 (\(count))", icon: "square.and.arrow.up", isEnabled: !isLocked) {
                exportReceipt = nil
                exportRange = .selected
                appState.coding.showExportSummarySheet = true
            }
            GhostActionButton("取消") {
                appState.coding.selectedRowIDs.removeAll()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(palette.primaryTint.opacity(palette.isDark ? 0.25 : 0.45))
    }

    // MARK: - Embedded Right Row Context + TermInspectorView
    private var codingInspectorSidebar: some View {
        VStack(spacing: 8) {
            if let detail = appState.coding.activeRowDetail {
                codingDetailContextCard(detail)
            }
            TermInspectorView(
                appState: appState,
                showCloseButton: true,
                onClose: {
                    withAnimation(.easeOut(duration: 0.14)) {
                        appState.coding.showEmbeddedInspector = false
                    }
                    appState.coding.inspectorOwnerTermID = nil
                    appState.coding.cancelDetail()
                }
            )
            .frame(maxHeight: .infinity)
        }
    }

    private func codingDetailContextCard(_ detail: CodingRowDetail) -> some View {
        let row = detail.summary
        let item = detail.item
        let expandedOcc = appState.coding.expandedOccurrenceIDs.contains(row.id)

        return DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(row.domain.shortBadge)
                        .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.textAccentHover)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(palette.primaryTint, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    Text(row.rawTerm)
                        .font(AppPalette.bodyFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        appState.coding.toggleOccurrenceExpansion(termID: row.id)
                    } label: {
                        HStack(spacing: 2) {
                            Text("\(row.occurrenceCount) 处")
                                .font(AppPalette.codeFont(size: 10.5, weight: .medium))
                            Image(systemName: expandedOcc ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.textAccent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(palette.dataSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .help("点击展开/收起出现位置溯源列表 (O)")
                }

                if expandedOcc {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(item.term.occurrences.prefix(10).enumerated()), id: \.offset) { _, occ in
                            let metaText = occ.metadata.filter { !$0.value.isEmpty }.prefix(3).map { "\($0.name): \($0.value)" }.joined(separator: " · ")
                            Text("\(occ.sheet) 第 \(occ.row) 行\(metaText.isEmpty ? "" : " · \(metaText)")")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkBody)
                                .lineLimit(2)
                        }
                        if item.term.occurrences.count > 10 {
                            Text("仅显示前 10 处，共 \(item.term.occurrences.count) 处")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                        }
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(palette.borderSubtle, lineWidth: 0.7))
                } else if let firstOcc = item.term.occurrences.first {
                    let metaText = firstOcc.metadata.filter { !$0.value.isEmpty }.prefix(3).map { "\($0.name): \($0.value)" }.joined(separator: " · ")
                    Text("\(firstOcc.sheet) 第 \(firstOcc.row) 行\(metaText.isEmpty ? "" : " · \(metaText)")")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(2)
                }

                if row.samePTDuplicateCount > 1 {
                    samePTDuplicateInfoStrip(detail: detail)
                }

                if let alert = item.suggestion?.compoundAlert {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("复合拆分子项")
                            .font(AppPalette.microFont(weight: .semibold))
                            .foregroundStyle(palette.semantic(.p1).fg)
                        ForEach(Array(alert.segments.enumerated()), id: \.offset) { idx, seg in
                            if let cand = seg.candidates.first {
                                Button {
                                    appState.coding.recodeTarget = RecodeTarget(
                                        termID: row.id,
                                        rawTerm: row.rawTerm,
                                        codingType: row.domain,
                                        decision: item.decision,
                                        suggestion: item.suggestion,
                                        preselectedLLT: cand.term,
                                        defaultNotePrefix: "拆分主编码：\(seg.text)"
                                    )
                                } label: {
                                    HStack(spacing: 4) {
                                        Text("\(idx + 1). \(seg.text) → \(cand.term.displayPrimary(language: appState.language))")
                                            .font(AppPalette.microFont())
                                            .foregroundStyle(palette.textAccent)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(cand.term.codeText)
                                            .font(AppPalette.codeFont(size: 10))
                                            .foregroundStyle(palette.inkMuted)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if let ai = detail.ai {
                    let pt = appState.activeReader?.term(code: ai.llt.parentPT, level: .pt)
                    let soc = pt.flatMap { appState.activeReader?.term(code: $0.primarySOC, level: .soc) }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            SeverityBadge(severity: .p3, text: "AI 建议")
                            Text(ai.modelName)
                                .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.inkBody)
                            Text("\(Int((ai.confidence * 100).rounded()))%")
                                .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.textAccent)
                            Spacer()
                            Text("首个响应 \(ai.firstTokenMS) ms · 总计 \(ai.totalMS) ms")
                                .font(AppPalette.codeFont(size: 10))
                                .foregroundStyle(palette.inkMuted)
                        }
                        Text("LLT \(ai.llt.codeText) · \(ai.llt.displayPrimary(language: appState.language))")
                            .font(AppPalette.compactFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        if let pt {
                            Text("PT \(pt.displayPrimary(language: appState.language))\(soc.map { " · \($0.displayPrimary(language: appState.language))" } ?? "")")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(1)
                        }
                        if !ai.rationale.isEmpty {
                            Text(ai.rationale)
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkBody)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 6) {
                            PrimaryActionButton(title: "一键采纳", icon: "checkmark", compact: true, isEnabled: !isLocked) {
                                adoptAISuggestion(ai, for: row, detail: detail)
                            }
                            SecondaryActionButton(title: "修改编码", icon: "pencil", compact: true, isEnabled: !isLocked) {
                                appState.coding.recodeTarget = RecodeTarget(
                                    termID: row.id,
                                    rawTerm: row.rawTerm,
                                    codingType: row.domain,
                                    decision: item.decision,
                                    suggestion: item.suggestion,
                                    preselectedLLT: ai.llt,
                                    defaultNotePrefix: ai.rationale.isEmpty ? "参考 AI 建议（\(ai.modelName)）" : "参考 AI 建议（\(ai.modelName)）：\(ai.rationale)"
                                )
                            }
                        }
                    }
                    .padding(9)
                    .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous).strokeBorder(palette.semantic(.p3).border, lineWidth: 0.85))
                }

                HStack(spacing: 6) {
                    SecondaryActionButton(
                        title: aiRequestingRowID == row.id ? "辨析中…" : "AI 辅助辨析",
                        icon: "sparkles",
                        compact: true,
                        isEnabled: !isLocked && aiRequestingRowID != row.id && row.sourceKind != .compound
                    ) {
                        triggerSingleAI(rowID: row.id)
                    }

                    SecondaryActionButton(title: "修改编码", icon: "pencil", compact: true, isEnabled: !isLocked) {
                        openRecode(rowID: row.id)
                    }

                    SecondaryActionButton(
                        title: "存决策库",
                        icon: "bookmark",
                        compact: true,
                        isEnabled: CodingTableRepresentable.canSaveDecisionRow(row, isLocked: isLocked)
                    ) {
                        saveDecisionToStore(rowID: row.id)
                    }
                    Spacer()
                }
            }
            .padding(11)
        }
    }

    private func samePTDuplicateInfoStrip(detail: CodingRowDetail) -> some View {
        let row = detail.summary
        let reader = appState.activeReader
        let filteredCodes: [UInt32] = {
            guard let reader, let ptCode = row.pt?.code, let socCode = row.soc?.code else { return [] }
            return row.sameNameCodes.filter { code in
                guard let term = reader.term(code: code, level: .llt) else { return false }
                return term.parentPT == ptCode && term.primarySOC == socCode
            }
        }()
        let samePTCodes = filteredCodes.count == row.samePTDuplicateCount ? filteredCodes : row.sameNameCodes
        let hasChineseName: Bool = {
            if let code = row.llt?.code, let term = reader?.term(code: code, level: .llt) {
                return !term.zh.isEmpty
            }
            return !(row.llt?.secondary.isEmpty ?? true)
        }()
        let codesText = samePTCodes.map(String.init).joined(separator: "、")
        let selectionReason = detail.item.suggestion?.hits.first?.literalSelection?.rawValue
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.inkMuted)
                    .padding(.top, 1)
                Text("同父 PT 下共 \(row.samePTDuplicateCount) 个\(hasChineseName ? "中文" : "")同名 LLT：\(codesText)")
                    .font(AppPalette.microFont(weight: .medium))
                    .foregroundStyle(palette.inkBody)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("改选") {
                    openRecode(rowID: row.id)
                }
                .buttonStyle(.plain)
                .font(AppPalette.microFont(weight: .medium))
                .foregroundStyle(palette.textAccent)
                .disabled(isLocked)
            }

            if let selectionReason, !selectionReason.isEmpty {
                Text("选码规则：\(selectionReason)")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(samePTCodes, id: \.self) { code in
                        let isCurrent = row.llt?.code == code
                        let chipShape = RoundedRectangle(cornerRadius: 4, style: .continuous)
                        Button {
                            guard let term = reader?.term(code: code, level: .llt) else { return }
                            appState.inspect(term: term, recordHistoryEntry: false)
                        } label: {
                            HStack(spacing: 3) {
                                Text(String(code))
                                    .font(AppPalette.codeFont(size: 10.5, weight: isCurrent ? .semibold : .medium))
                                if isCurrent {
                                    Text("当前")
                                        .font(.system(size: 9.5, weight: .medium))
                                }
                            }
                            .foregroundStyle(isCurrent ? palette.textAccentHover : palette.inkBody)
                            .padding(.horizontal, 6)
                            .frame(height: 20)
                            .background(isCurrent ? palette.primaryTint.opacity(0.65) : palette.dataSubtle, in: chipShape)
                            .overlay(chipShape.strokeBorder(isCurrent ? palette.primary.opacity(0.35) : palette.borderSubtle, lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        .help("点击查看 LLT \(String(code)) 英文名与层级路径")
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.dataSurface, in: shape)
        .overlay(shape.strokeBorder(palette.borderSubtle, lineWidth: 0.75))
    }

    // MARK: - Actions
    private func triggerAIBatch() {
        guard !isLocked else { return }
        guard appState.aiClient.enabled else {
            appState.showToast("请先在设置中启用 AI 并确认密钥可用", severity: .p2)
            appState.settingsSection = .ai
            appState.switchWorkspace(to: .settings)
            return
        }
        Task {
            do {
                _ = try await appState.runAIBatchForAttention()
            } catch is CancellationError {
                return
            } catch LLMClient.Failure.confirmation {
                await MainActor.run {
                    appState.handleColdLoadConfirmation {
                        self.triggerAIBatch()
                    }
                }
            } catch {
                await MainActor.run {
                    appState.showToast(error.localizedDescription, severity: .p1)
                }
            }
        }
    }

    private func triggerSingleAI(rowID: String) {
        guard !isLocked else { return }
        guard appState.aiClient.enabled else {
            appState.showToast("请先在设置中启用 AI 并确认密钥可用", severity: .p2)
            appState.settingsSection = .ai
            appState.switchWorkspace(to: .settings)
            return
        }
        aiRequestingRowID = rowID
        Task {
            do {
                let delta = try await appState.requestAI(termID: rowID)
                if appState.coding.showEmbeddedInspector, appState.coding.selectedTermID == rowID {
                    await appState.loadCodingRowDetail(id: rowID, lltCode: delta?.row.llt?.code)
                }
                await MainActor.run {
                    aiRequestingRowID = nil
                    appState.showToast(delta != nil ? "已完成 AI 辨析" : "AI 未返回可用建议", severity: delta != nil ? .ok : .p2)
                }
            } catch LLMClient.Failure.confirmation {
                await MainActor.run {
                    aiRequestingRowID = nil
                    appState.handleColdLoadConfirmation {
                        self.triggerSingleAI(rowID: rowID)
                    }
                }
            } catch {
                await MainActor.run {
                    aiRequestingRowID = nil
                    appState.showToast(error.localizedDescription, severity: .p1)
                }
            }
        }
    }

    private func adoptAISuggestion(_ ai: AIRecommendation, for row: CodingRowSummary, detail: CodingRowDetail) {
        Task {
            if row.llt?.code == ai.llt.code && row.risk != .p0 && row.sourceKind != .compound {
                do {
                    try await appState.acceptDisplayed(id: row.id, expectedLLT: ai.llt.code)
                    appState.showToast("已采纳 AI 建议 LLT \(ai.llt.codeText)", severity: .ok)
                    await appState.loadCodingRowDetail(id: row.id, lltCode: ai.llt.code)
                } catch {
                    appState.showToast(error.localizedDescription, severity: .p1)
                }
            } else {
                let note = ai.rationale.isEmpty ? "采纳 AI 建议（\(ai.modelName)）" : "采纳 AI 建议（\(ai.modelName)）：\(ai.rationale)"
                let ok = await appState.applyCodingDecision(
                    termID: row.id,
                    input: DecisionInput(state: .modified, lltCode: ai.llt.code, ptCode: ai.llt.parentPT, note: note),
                    toastMessage: "已采纳 AI 建议 LLT \(ai.llt.codeText)"
                )
                if ok {
                    await appState.loadCodingRowDetail(id: row.id, lltCode: ai.llt.code)
                }
            }
        }
    }

    private func openRecode(rowID: String) {
        guard !isLocked, appState.coding.isVisible(rowID) else { return }
        if let model = appState.coding.displayModel(for: rowID) {
            appState.coding.recodeTarget = RecodeTarget(
                termID: model.id,
                rawTerm: model.rawTerm,
                codingType: model.codingType,
                decision: model.decision,
                suggestion: model.suggestion
            )
            return
        }
        guard let session = appState.coding.session else { return }
        Task {
            if let detail = try? await session.detail(id: rowID) {
                await MainActor.run {
                    guard appState.coding.session === session, !isLocked, appState.coding.isVisible(rowID) else { return }
                    appState.coding.recodeTarget = RecodeTarget(
                        termID: detail.summary.id,
                        rawTerm: detail.summary.rawTerm,
                        codingType: detail.summary.domain,
                        decision: detail.item.decision,
                        suggestion: detail.item.suggestion
                    )
                }
            }
        }
    }

    private func markQuery(rowID: String) {
        Task {
            await appState.applyCodingDecision(
                termID: rowID,
                input: DecisionInput(state: .querySplit, note: "待核查或拆分"),
                toastMessage: "已标记待质疑"
            )
        }
    }

    private func markIgnored(rowID: String) {
        Task {
            await appState.applyCodingDecision(
                termID: rowID,
                input: DecisionInput(state: .rejected, note: ""),
                toastMessage: "已忽略"
            )
        }
    }

    private func clearDecision(rowID: String) {
        Task {
            await appState.applyCodingDecision(
                termID: rowID,
                input: DecisionInput(state: .pending, note: ""),
                toastMessage: "已清除人工决定"
            )
        }
    }

    private func saveDecisionToStore(rowID: String) {
        guard !isLocked, appState.coding.isVisible(rowID) else { return }
        let session = appState.coding.session
        Task {
            do {
                try await appState.saveCodingDecisionToStore(rowID: rowID)
                await MainActor.run {
                    guard appState.coding.session === session else { return }
                    appState.showToast("已存入决策库", severity: .ok)
                }
            } catch {
                await MainActor.run {
                    guard appState.coding.session === session else { return }
                    appState.showToast(error.localizedDescription, severity: .p0)
                }
            }
        }
    }

    // MARK: - Sheets
    private var batchNoteSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("批量标记（已选 \(appState.coding.snapshotIDs(.selected).count) 条）")
                .font(AppPalette.titleFont(weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            RefinedSegmentedControl(
                items: [
                    SegmentedItem(value: ReviewState.querySplit, title: "待质疑"),
                    SegmentedItem(value: ReviewState.rejected, title: "已忽略")
                ],
                selection: $batchNoteState,
                height: AppPalette.formControlHeight,
                outerRadius: AppPalette.formControlRadius
            )
            TextEditor(text: $batchNoteText)
                .font(AppPalette.bodyFont())
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 90)
                .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))
            HStack {
                Spacer()
                SecondaryActionButton(title: "取消", form: true) {
                    appState.coding.showBatchNoteSheet = false
                }
                PrimaryActionButton(title: "确认应用", form: true) {
                    let note = batchNoteText
                    let st = batchNoteState
                    appState.coding.showBatchNoteSheet = false
                    Task { await appState.applyBatchDecisionToSelected(state: st, note: note) }
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(palette.canvas)
    }

    private var exportSummarySheet: some View {
        Group {
            if let receipt = exportReceipt {
                ExportCompletionCard(
                    receipt: receipt,
                    isPartialScope: exportWasPartial,
                    onContinueReview: {
                        appState.coding.showExportSummarySheet = false
                    },
                    onImportNext: {
                        appState.coding.showExportSummarySheet = false
                        DispatchQueue.main.async {
                            appState.importListingFile()
                        }
                    }
                )
                .onAppear {
                    appState.dismissToast()
                    appState.lastAIBatch = nil
                }
            } else {
                exportConfigBody
            }
        }
        .padding(20)
        .frame(width: 600)
        .background(palette.canvas)
    }

    private var exportConfigBody: some View {
        let filteredCount = appState.coding.snapshotIDs(.filtered).count
        let selectedCount = appState.coding.snapshotIDs(.selected).count
        let domainCount = appState.coding.snapshotIDs(.domain).count
        let allCount = appState.coding.snapshotIDs(.all).count

        var rangeItems: [SegmentedItem<CodingState.ResultRange>] = [
            SegmentedItem(value: .filtered, title: "当前筛选", count: filteredCount),
            SegmentedItem(value: .selected, title: "选中项", count: selectedCount)
        ]
        if let activeDomain = appState.coding.codingTypeFilter {
            rangeItems.append(SegmentedItem(value: .domain, title: "\(activeDomain.shortBadge) 域全部", count: domainCount))
        }
        rangeItems.append(SegmentedItem(value: .all, title: "全部域", count: allCount))

        let effectiveRange: CodingState.ResultRange = (exportRange == .domain && appState.coding.codingTypeFilter == nil) ? .filtered : exportRange
        let targetIDs = Set(appState.coding.snapshotIDs(effectiveRange))
        let targetRows = appState.coding.rowSummaries.filter { targetIDs.contains($0.id) }
        let exportable = targetRows.filter { $0.status.exportable }.count
        let exceptions = targetRows.filter { $0.status == .attention || $0.status == .query }.count
        let ignored = targetRows.filter { $0.status == .ignored }.count

        let scopeText: String = {
            switch effectiveRange {
            case .filtered: return "当前筛选 \(targetIDs.count) 条"
            case .selected: return "选中项 \(targetIDs.count) 条"
            case .domain:
                let d = appState.coding.codingTypeFilter.map { "\($0.shortBadge) 域" } ?? "全部域"
                return "\(d)全部 \(targetIDs.count) 条"
            case .all: return "全部域 \(targetIDs.count) 条"
            }
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("导出编码结果")
                    .font(AppPalette.titleFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                SeverityBadge(severity: .p3, text: scopeText)
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") {
                    appState.coding.showExportSummarySheet = false
                }
            }

            RefinedSegmentedControl(
                items: rangeItems,
                selection: $exportRange
            )
            .accessibilityIdentifier("coding.export.rangePicker")

            DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("正式清单 (coded.csv)")
                            .font(AppPalette.bodyFont(weight: .medium))
                        Spacer()
                        Text("\(exportable) 条（已匹配 + 已调整）")
                            .font(AppPalette.codeFont(size: 12, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                    }
                    HStack {
                        Text("异常清单 (exceptions.csv)")
                            .font(AppPalette.bodyFont(weight: .medium))
                        Spacer()
                        Text("\(exceptions) 条（需关注 + 待质疑）")
                            .font(AppPalette.codeFont(size: 12, weight: .semibold))
                            .foregroundStyle(exceptions > 0 ? palette.semantic(.p1).fg : palette.inkMuted)
                    }
                    if ignored > 0 {
                        HStack {
                            Text("已忽略清单 (ignored.csv)")
                                .font(AppPalette.bodyFont(weight: .medium))
                            Spacer()
                            Text("\(ignored) 条")
                                .font(AppPalette.codeFont(size: 12))
                                .foregroundStyle(palette.inkMuted)
                        }
                    }
                }
                .padding(14)
            }

            Text(targetIDs.isEmpty
                 ? "当前所选范围暂无可导出记录，请切换范围或调整筛选条件。"
                 : (exceptions > 0
                    ? "尚有 \(exceptions) 条需关注或待质疑将归入异常清单，其余 \(exportable) 条直接导出；已对齐 WHODrug 互通标准列。"
                    : "所选 \(exportable) 条均可直接导出，已对齐 WHODrug 互通标准列。"))
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkMuted)

            HStack(spacing: 8) {
                SecondaryActionButton(title: "仅导出正式 CSV", form: true, isEnabled: !targetIDs.isEmpty && exportable > 0 && !isLocked) {
                    appState.exportCodedCSV(range: effectiveRange)
                }
                SecondaryActionButton(title: "仅导出异常 CSV", form: true, isEnabled: !targetIDs.isEmpty && !isLocked) {
                    appState.exportExceptionsCSV(range: effectiveRange)
                }
                Spacer()
                PrimaryActionButton(title: "导出清单包", icon: "folder.badge.plus", form: true, isEnabled: !targetIDs.isEmpty && !isLocked) {
                    exportCodingBundleWithCompletion(targetIDs: targetIDs)
                }
            }
        }
    }

    private func exportCodingBundleWithCompletion(targetIDs: Set<String>) {
        guard let session = appState.coding.session else { return }
        let fullExport = targetIDs == Set(appState.coding.rowSummaries.map(\.id))
        let panel = NSSavePanel()
        let baseName = (appState.coding.sourceFilename as NSString).deletingPathExtension
        let ver = appState.coding.boundDictionary?.version ?? ""
        panel.nameFieldStringValue = "\(baseName)-MedDRA-\(ver)-导出包"
        panel.title = "选择导出目录"
        panel.message = "将在指定位置创建新文件夹，包含 coded.csv、exceptions.csv、ignored.csv 与 manifest.json，不会覆盖已有目录。"
        panel.prompt = "导出包"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            do {
                if fullExport {
                    let receipt = try await appState.exportAndContinue(kind: .coding, to: url)
                    await MainActor.run {
                        appState.dismissToast()
                        appState.lastAIBatch = nil
                        exportWasPartial = false
                        exportReceipt = receipt
                    }
                } else {
                    let bundle = try await session.exportBundle(to: url, scope: .ids(targetIDs))
                    await MainActor.run {
                        appState.dismissToast()
                        appState.lastAIBatch = nil
                        exportWasPartial = true
                        exportReceipt = ExportReceipt(
                            kind: .coding,
                            directory: bundle.directory,
                            formalCount: bundle.formalCount,
                            exceptionCount: bundle.exceptionCount,
                            queryCount: bundle.queryCount,
                            ignoredCount: bundle.ignoredCount,
                            revision: bundle.revision
                        )
                    }
                }
            } catch {
                await MainActor.run {
                    appState.coding.diagnosticBanner = (title: "导出清单失败", detail: error.localizedDescription, severity: .p0)
                    appState.showToast("导出失败：\(error.localizedDescription)", severity: .p0)
                }
            }
        }
    }
}
