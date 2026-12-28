import AppKit
import MedDRACore
import SwiftUI
import UniformTypeIdentifiers

struct CodingWorkspaceView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @State private var inspectorDragStart: Double?
    @State private var batchNoteText: String = ""
    @State private var batchNoteState: ReviewState = .querySplit
    @State private var batchSelectedSheets: Set<String> = []
    @State private var batchOverwriteExceptions: Bool = false
    @State private var batchExpectedToken: CodingRevision? = nil
    @State private var exportRange: CodingState.ResultRange = .filtered
    @State private var exportReceipt: ExportReceipt? = nil
    @State private var exportWasPartial: Bool = false
    @State private var aiRequestingRowID: String? = nil

    // v2.4 background row index computation & column settings popover
    @State private var resolvedIndices: [Int] = []
    @State private var resolvedQuery = ""
    private var visibleRowIndices: [Int] {
        resolvedQuery == rowQuerySignature ? resolvedIndices : []
    }
    @State private var indexQuerySeq: UInt64 = 0
    @State private var showColumnSettingsPopover = false
    @State private var columnSettingsSearch = ""
    @State private var isExportingExcel = false
    @State private var excelExportError: String? = nil
    @State private var missingTargetSheet: String? = nil
    @State private var consistencyDrawerTab: ConsistencyGroup.Kind = .differentCodes
    @State private var reviewQueryReplyDraft: String = ""
    @State private var activeQueryForSelectedRow: StudyQueryRecord? = nil

    private var isLocked: Bool { appState.isCodingLocked }
    private var isReviewMode: Bool { appState.workbenchMode == .review }

    private var currentSheet: SheetTableModel? {
        appState.coding.selectedTable
    }

    private var isRowMode: Bool {
        appState.coding.rowMode
    }

    private var isRowViewActive: Bool {
        isRowMode && currentSheet != nil
    }

    private var rowQuerySignature: String {
        guard let sheet = currentSheet else { return "none" }
        let filters = appState.coding.filters(for: sheet.sheetName)
        let fKey = filters.map { f in
            "\(f.columnKey)=\(f.selectedValues.sorted().joined(separator: "\u{1f}"))|\(f.containsText ?? "")"
        }.joined(separator: "\u{1e}")
        let sKey: String = {
            switch appState.coding.sort(for: sheet.sheetName) {
            case .original: return "orig"
            case .ascending(let k): return "asc:\(k)"
            case .descending(let k): return "desc:\(k)"
            }
        }()
        let consKey = appState.coding.consistencyFilterGroup.map { group in
            let k = group.keys.map { "\($0.sheet):\($0.column):\($0.row)" }.sorted().joined(separator: ",")
            return "\(group.title)#\(k)"
        } ?? ""
        return "\(appState.workbenchMode.rawValue)#\(sheet.sheetName)#\(sheet.targetColumnIndex ?? -1)#\(appState.coding.drillTermID ?? "")#\(appState.coding.tableRevision)#\(appState.coding.triageFilter.rawValue)#\(appState.coding.reviewFilter.rawValue)#\(appState.coding.reviewSeveritySubFilter.rawValue)#\(consKey)#\(appState.coding.tableSearch)#\(fKey)#\(sKey)"
    }

    var body: some View {
        Group {
            if let project = appState.selectedProject,
               (!appState.coding.hasActiveSession || appState.showingProjectOverview) {
                ProjectOverviewView(appState: appState, project: project)
            } else {
                workbenchBody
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
        .sheet(isPresented: $appState.coding.showClinicalExcelExportSheet, onDismiss: {
            appState.coding.clinicalExcelExportReceipt = nil
            excelExportError = nil
            missingTargetSheet = nil
            isExportingExcel = false
        }) {
            clinicalExcelExportSheet
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
        .sheet(isPresented: $appState.coding.showExportSummarySheet, onDismiss: {
            exportReceipt = nil
            exportWasPartial = false
        }) {
            exportSummarySheet
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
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

    private var workbenchBody: some View {
        VStack(spacing: 0) {
            pageHeader

            GeometryReader { outerGeo in
                let maxInspWidth = min(460.0, max(300.0, Double(outerGeo.size.width) - 620.0))
                let effectiveInspWidth = min(max(300.0, appState.codingInspectorWidth), maxInspWidth)

                HStack(spacing: 0) {
                    VStack(spacing: 7) {
                        if let diag = appState.coding.diagnosticBanner {
                            let action = appState.coding.diagnosticAction
                            DiagnosticBanner(
                                title: diag.title,
                                detail: diag.detail,
                                severity: diag.severity,
                                actionTitle: action?.title,
                                onAction: action.map { act in
                                    {
                                        switch act.kind {
                                        case .switchDictionary(let ver, let sig):
                                            appState.switchBackToVersion(ver, preferredSignature: sig)
                                        case .bindOriginal:
                                            appState.bindOriginalFileAndResumeLocation()
                                        case .locateFirstAttention:
                                            if let first = appState.coding.rowSummaries.first(where: { $0.status == .attention || $0.status == .query }) {
                                                appState.locateTermIDInActiveTable(first.id, severity: .p1)
                                            }
                                        }
                                    }
                                },
                                onCopy: {
                                    appState.copyToPasteboard("\(diag.title)\n\(diag.detail)", toastMessage: "已复制诊断信息")
                                },
                                onDismiss: {
                                    appState.coding.diagnosticBanner = nil
                                    appState.coding.diagnosticAction = nil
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
        .task(id: rowQuerySignature) {
            await recomputeVisibleRowIndices()
        }
    }

    // MARK: - Background Filter & Sort Index Computation
    private func recomputeVisibleRowIndices() async {
        guard let table = currentSheet else {
            resolvedIndices = []
            resolvedQuery = ""
            return
        }
        indexQuerySeq &+= 1
        let seq = indexQuerySeq
        let sheetName = table.sheetName
        let query = rowQuerySignature
        let rev = appState.coding.tableRevision
        let select = appState.coding.rowQuery()
        let result = await Task.detached(priority: .userInitiated) { select(table) }.value

        guard !Task.isCancelled,
              seq == indexQuerySeq,
              appState.coding.selectedSheetName == sheetName,
              appState.coding.tableRevision == rev else { return }
        resolvedIndices = result
        resolvedQuery = query
    }

    // MARK: - Layer 1: Unified 52pt PageHeader (Project Breadcrumb + Batch Switcher + Mode Toggle + Split Amber CTA)
    private var pageHeader: some View {
        PageHeader {
            HStack(spacing: 8) {
                if let project = appState.selectedProject {
                    Button {
                        Task { await appState.returnToProjectOverview() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(project.studyCode)
                                .font(AppPalette.compactFont(weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.horizontal, 9)
                        .frame(height: AppPalette.toolbarControlHeight)
                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))
                    }
                    .buttonStyle(.plain)
                    .help("保存当前批次并返回项目总览")
                    .accessibilityIdentifier("workbench.backToOverview")

                    if appState.coding.hasActiveSession {
                        batchSwitcherCapsule
                    }
                } else {
                    Text("临时工作区")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .fixedSize(horizontal: true, vertical: false)

                    if appState.coding.hasActiveSession {
                        let isDirty = appState.coding.codingDirty || appState.coding.session?.unsaved.value == true
                        let subtitle: String? = appState.coding.hasOriginalWorkbookForExcel
                            ? "· \(appState.coding.totalOriginalRowCount) 行（\(appState.coding.uniqueRows.count) 唯一）"
                            : "· \(appState.coding.rowSummaries.count) 唯一"
                        DocumentSwitcherCapsule(
                            appState: appState,
                            kind: .coding,
                            filename: appState.coding.sourceFilename,
                            itemCount: appState.coding.rowSummaries.count,
                            isDirty: isDirty,
                            isLocked: isLocked,
                            sourceURL: appState.coding.lastListingURL,
                            subtitleOverride: subtitle,
                            onOpenNew: { appState.importListingFile(openMapper: true) },
                            onReconfigureMapping: appState.coding.lastListingURL != nil ? {
                                Task { await appState.reopenColumnMapperFromFile() }
                            } : nil,
                            onCloseCurrent: { appState.closeCurrentCodingWithConfirm() }
                        )
                    }
                }

                if appState.coding.hasActiveSession {
                    RefinedSegmentedControl(
                        items: [
                            SegmentedItem(value: WorkbenchMode.coding, title: "新建编码"),
                            SegmentedItem(value: WorkbenchMode.review, title: "医学审核")
                        ],
                        selection: Binding(
                            get: { appState.workbenchMode },
                            set: { next in
                                guard next != appState.workbenchMode else { return }
                                Task {
                                    do {
                                        try await appState.setWorkbenchMode(next)
                                        appState.coding.showConsistencyDrawer = false
                                        appState.coding.consistencyFilterGroup = nil
                                    } catch {
                                        appState.showToast(error.localizedDescription, severity: .p1)
                                    }
                                }
                            }
                        )
                    )
                    .accessibilityIdentifier("workbench.modeSwitch")

                    if let ver = appState.coding.boundDictionary?.version {
                        if isLocked {
                            Button {
                                appState.switchBackToVersion(ver, preferredSignature: appState.coding.boundDictionary?.sourceSignature)
                            } label: {
                                SeverityBadge(severity: .p0, text: "v\(ver) · 切回")
                            }
                            .buttonStyle(.plain)
                            .help("点击切回词典版本 \(ver)")
                        } else {
                            SeverityBadge(severity: .p3, text: "v\(ver)")
                        }
                    }

                    let isDirty = appState.coding.codingDirty || appState.coding.session?.unsaved.value == true
                    if isDirty {
                        CleanDropdownButton {
                            if appState.activeBatch != nil {
                                Button("立即保存当前批次") {
                                    Task {
                                        do {
                                            try await appState.saveActiveBatch()
                                            appState.showToast("已保存当前批次", severity: .ok)
                                        } catch {
                                            appState.handleBatchSaveFailure(error)
                                        }
                                    }
                                }
                            }
                            Button("导出本地草稿备份…") { appState.saveDraftPack() }
                            Button(isReviewMode ? "导出审核 Excel (.xlsx)…" : "导出编码 Excel (.xlsx)…") {
                                appState.coding.clinicalExcelExportReceipt = nil
                                excelExportError = nil
                                appState.coding.showClinicalExcelExportSheet = true
                            }
                            .disabled(isLocked || !appState.coding.hasOriginalWorkbookForExcel)
                        } label: {
                            SeverityBadge(severity: .p2, text: "未保存")
                        }
                    }
                }
            }
        } trailing: {
            if appState.coding.hasActiveSession {
                HStack(spacing: 8) {
                    if appState.selectedProject == nil {
                        SecondaryActionButton(title: "归档到项目…", icon: "folder.badge.plus") {
                            appState.showArchiveTempBatchSheet = true
                        }
                        .accessibilityIdentifier("coding.archiveToProjectButton")
                    }

                    SecondaryActionButton(title: appState.selectedProject != nil ? "新切库" : "新文件", icon: "plus") {
                        appState.importListingFile(openMapper: true)
                    }
                    .accessibilityIdentifier("coding.importButton")

                    SplitPrimaryActionButton(
                        title: isReviewMode ? "导出审核 Excel (.xlsx)" : "导出编码 Excel (.xlsx)",
                        icon: "tablecells.badge.ellipsis",
                        isEnabled: !isLocked && appState.coding.hasOriginalWorkbookForExcel,
                        action: {
                            appState.coding.clinicalExcelExportReceipt = nil
                            excelExportError = nil
                            missingTargetSheet = nil
                            appState.coding.showClinicalExcelExportSheet = true
                        }
                    ) {
                        Button("导出结构化清单 (.csv)…") {
                            exportReceipt = nil
                            exportWasPartial = false
                            exportRange = .all
                            appState.coding.showExportSummarySheet = true
                        }
                        .disabled(isLocked)
                        Button("导出审核报告 (.csv)…") {
                            exportWorkbenchReportCSV(queriesOnly: false)
                        }
                        .disabled(isLocked)
                        Button("导出质疑清单 (.csv)…") {
                            if isReviewMode {
                                exportWorkbenchReportCSV(queriesOnly: true)
                            } else {
                                appState.exportExceptionsCSV(range: .all)
                            }
                        }
                        .disabled(isLocked)
                        Button("导出不良事件与用药互通表 (.csv)…") {
                            appState.exportCodedCSV(range: .all)
                        }
                        .disabled(isLocked)
                        Divider()
                        if appState.activeBatch != nil {
                            Button("立即保存当前批次") {
                                Task {
                                    do {
                                        try await appState.saveActiveBatch()
                                        appState.showToast("已保存当前批次", severity: .ok)
                                    } catch {
                                        appState.handleBatchSaveFailure(error)
                                    }
                                }
                            }
                        }
                        Button("导出本地草稿备份…") {
                            appState.saveDraftPack()
                        }
                    }
                    .accessibilityIdentifier("coding.exportButton")

                    moreMenuButton
                }
            } else {
                SecondaryActionButton(title: "载入草稿", icon: "doc.badge.clock") {
                    appState.openDraftPack()
                }
            }
        }
    }

    private var batchSwitcherCapsule: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
        let label = appState.activeBatch?.label ?? appState.coding.sourceFilename
        let countText = appState.coding.hasOriginalWorkbookForExcel
            ? "\(appState.coding.totalOriginalRowCount) 行"
            : "\(appState.coding.uniqueRows.count) 唯一"
        let dotColor: Color = isLocked
            ? palette.semantic(.p0).fg
            : (isReviewMode ? palette.semantic(.p2).fg : palette.semantic(.ok).fg)

        return CleanDropdownButton {
            ForEach(appState.projectBatches) { b in
                Button {
                    Task { await appState.switchToProjectBatch(b) }
                } label: {
                    HStack {
                        Text("\(b.label) · \(b.mode == .review ? "审核" : "编码") · \(b.stats.rows) 行")
                        if appState.activeBatch?.id == b.id { Image(systemName: "checkmark") }
                    }
                }
            }
            Divider()
            Button("返回项目总览") {
                Task { await appState.returnToProjectOverview() }
            }
            Button("+ 导入新切库清单…") {
                appState.importListingFile(openMapper: true)
            }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(dotColor).frame(width: 6, height: 6)
                Text(label)
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 165, alignment: .leading)
                Text("· \(countText)")
                    .font(AppPalette.codeFont(size: 11))
                    .foregroundStyle(palette.inkMuted)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
            }
            .padding(.horizontal, 9)
            .frame(height: AppPalette.toolbarControlHeight)
            .background(palette.dataSurface, in: shape)
            .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
        }
        .accessibilityIdentifier("workbench.batchSwitcher")
    }

    private var moreMenuButton: some View {
        let eligibleAI = appState.coding.aiEligibleUniqueCount
        return CleanDropdownButton {
            if eligibleAI > 0 {
                Button(appState.isAIConfigured ? "AI 批量辨析 (\(eligibleAI) 条唯一)" : "AI 批量辨析（需配置 AI）") {
                    triggerAIBatch()
                }
                .disabled(isLocked || appState.coding.isSuggesting)
                Divider()
            }
            if !appState.coding.hasOriginalWorkbookForExcel {
                Button("重新绑定原 Excel / CSV…") {
                    appState.bindOriginalFile()
                }
                .disabled(isLocked)
            }
            if appState.coding.lastListingURL != nil {
                Button("调整列映射…") {
                    Task { await appState.reopenColumnMapperFromFile() }
                }
            }
            if appState.coding.canUndoRowOverride {
                Button("撤销上次行级改码") {
                    Task {
                        do {
                            try await appState.undoRowOverride()
                            appState.showToast("已撤销上次行级改码", severity: .ok)
                        } catch {
                            appState.showToast(error.localizedDescription, severity: .p1)
                        }
                    }
                }
                .disabled(isLocked)
            }
            Button(isReviewMode ? "切至新建编码态" : "切至医学审核态") {
                let target: WorkbenchMode = isReviewMode ? .coding : .review
                Task {
                    do {
                        try await appState.setWorkbenchMode(target)
                    } catch {
                        appState.showToast(error.localizedDescription, severity: .p1)
                    }
                }
            }
            .disabled(isLocked)
            Button("一致性快速自查") {
                Task {
                    guard let session = appState.coding.session else { return }
                    let groups = await session.consistency()
                    if groups.isEmpty {
                        appState.showToast("未发现同词异码或同码异词", severity: .ok)
                    } else {
                        appState.coding.showConsistencyDrawer = true
                    }
                }
            }
            .disabled(isLocked)
            Divider()
            Button("对比上轮编码…") {
                appState.chooseBaselineFile()
            }
            .disabled(isLocked || appState.coding.isBaselineBusy)
            Button(appState.isAIConfigured ? "重新本地匹配 / AI 辨析" : "重新本地词典匹配") {
                Task { await appState.runBatchSuggestions() }
            }
            .disabled(isLocked || appState.coding.isSuggesting)
            Divider()
            Button("导出本地草稿备份…") {
                appState.saveDraftPack()
            }
            Button("载入本地草稿备份…") {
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

    // MARK: - Empty Drop Zone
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
                        Text("临时工作区 · 快速导入")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("拖入 Excel / CSV 清单即开即用，自动识别空白编码表或已编码审核表，随时可归档至研究项目")
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkMuted)
                            .multilineTextAlignment(.center)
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

                    if !appState.isAIConfigured {
                        HStack(spacing: 8) {
                            AIUnconfiguredBadge(text: "未配置 AI · 仅本地词典匹配", compact: true, height: 24)
                            Button {
                                appState.openAISettings()
                            } label: {
                                Text("前往配置 AI")
                                    .font(AppPalette.microFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                    .padding(.horizontal, 9)
                                    .frame(height: 24)
                                    .background(palette.dataSurface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(palette.borderStrong, lineWidth: 0.85))
                            }
                            .buttonStyle(NonDimmingPlainButtonStyle())
                            .accessibilityIdentifier("coding.empty.configureAIButton")
                        }
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 32)
                .frame(width: 480)
            }

            RecentTasksEmptyCard(appState: appState)
            Spacer()
        }
    }

    // MARK: - Active Session Content (Layers 2, 3, 3.5, 4, 5)
    private var activeSessionContent: some View {
        let boundVersion = appState.coding.boundDictionary?.version ?? ""
        let counts = appState.coding.triageCountsForCurrentScope()
        let uniqueRows = appState.coding.filteredUniqueRows()

        return VStack(spacing: 7) {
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

            if !appState.coding.hasOriginalWorkbookForExcel {
                let p2 = palette.semantic(.p2)
                HStack(spacing: 8) {
                    Image(systemName: "link.badge.plus")
                        .foregroundStyle(p2.fg)
                    Text("当前批次未绑定原 Excel 文件，已进入去重原话视图；重新关联原件后可查看全列原表并导出纯临床 Excel。")
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                    Spacer()
                    SecondaryActionButton(title: "重新关联原文件…", compact: true, isEnabled: !isLocked) {
                        appState.bindOriginalFileAndResumeLocation()
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(p2.bg, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                        .strokeBorder(p2.border, lineWidth: 0.75)
                )
            }

            // Layer 2: Excel-style Sheet Tabs + View Switcher + Column Settings (34pt)
            if appState.coding.hasOriginalWorkbookForExcel {
                sheetTabsAndViewBar
            }

            // Layer 3: Mode-aware Triage Capsules + AI Batch Button + Search (30pt GEOM-01)
            if isReviewMode {
                reviewToolbar
            } else {
                triageAndSearchToolbar(counts: counts)
            }

            // Layer 3.5: Conditional dynamic strips (0pt when idle)
            if isReviewMode && appState.coding.showConsistencyDrawer {
                consistencyDrawer
            } else if isReviewMode && appState.coding.reviewFilter == .needsReview {
                reviewSeveritySubChipBar
            }

            if let group = appState.coding.consistencyFilterGroup {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textAccentHover)
                    Text("正在定位一致性异常组：\(group.title)（\(group.keys.count) 行）")
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                    Spacer()
                    GhostActionButton("显示全部", icon: "xmark") {
                        appState.coding.consistencyFilterGroup = nil
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(palette.rowSelected, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
            }

            if !isReviewMode && !appState.isAIConfigured {
                AIUnconfiguredNoticeStrip(
                    badgeText: "未配置 AI · 仅本地词典匹配",
                    detailText: "本地词典匹配已完成，未命中项保留待人工确认，可随时配置 AI 批量补齐。",
                    actionTitle: "前往配置 AI",
                    accessibilityIDPrefix: "coding.aiUnconfigured"
                ) {
                    appState.openAISettings()
                }
            }

            if appState.coding.isSuggesting {
                aiRunningStrip
            } else if let batch = appState.lastAIBatch, !batch.requiresConfiguration {
                aiCompletionStrip(batch)
            }

            if let skipInfo = appState.coding.lastBatchSkippedBlankInfo {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.semantic(.p2).fg)
                    Text("批量操作已跳过空原话 \(skipInfo.count) 行")
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                    Button("定位查看") {
                        appState.coding.selectedSheetName = skipInfo.sheetName
                        appState.coding.rowScrollRequest = (skipInfo.sheetName, skipInfo.firstRowNumber, UUID())
                        appState.coding.rowPulseRequest = (skipInfo.sheetName, skipInfo.firstRowNumber, .p2, UUID())
                    }
                    .buttonStyle(.plain)
                    .font(AppPalette.microFont(weight: .semibold))
                    .foregroundStyle(palette.textAccentHover)
                    .underline()
                    Spacer()
                    GhostActionButton(icon: "xmark", help: "收起提示") {
                        appState.coding.lastBatchSkippedBlankInfo = nil
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(palette.semantic(.p2).bg, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous).strokeBorder(palette.semantic(.p2).border, lineWidth: 0.75))
            }

            if let sheet = currentSheet, isRowViewActive, shouldShowFilterBar(for: sheet) {
                activeFilterBar(for: sheet)
            } else if appState.coding.triageFilter.isSubFilter {
                subTriageChipBar
            }

            if let diffSummary = appState.coding.diffSummary {
                CodingBaselineSummaryBar(
                    appState: appState,
                    diffSummary: diffSummary,
                    boundVersion: boundVersion,
                    isLocked: isLocked
                )
            }

            // Layer 4: Pure Opaque Data Reading Surface (LG-01)
            DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
                VStack(spacing: 0) {
                    if isRowMode {
                        if let sheet = currentSheet {
                            if visibleRowIndices.isEmpty && !sheet.rows.isEmpty {
                                emptyFilterState {
                                    appState.coding.triageFilter = .all
                                    appState.coding.tableSearch = ""
                                    appState.coding.clearAllColumnFilters(in: sheet.sheetName)
                                }
                            } else {
                                DualFrozenCodingTableRepresentable(
                                    table: sheet,
                                    visibleRowIndices: visibleRowIndices,
                                    tableRevision: appState.coding.tableRevision,
                                    filters: appState.coding.filters(for: sheet.sheetName),
                                    sort: appState.coding.sort(for: sheet.sheetName),
                                    hiddenColumnIndices: appState.coding.hiddenColumnsBySheet[sheet.sheetName] ?? [],
                                    savedColumnWidths: appState.coding.columnWidthsBySheet[sheet.sheetName] ?? [:],
                                    occurrenceCountByTerm: appState.coding.occurrenceCountBySheetTerm[sheet.sheetName] ?? [:],
                                    freezeCodingColumns: appState.coding.freezeCodingColumns,
                                    expandCodingColumns: appState.coding.expandCodingColumns,
                                    compactRowDensity: appState.coding.compactRowDensity,
                                    frozenPaneWidth: appState.coding.frozenPaneWidth,
                                    selectedOriginalRow: appState.coding.selectedOriginalRowBySheet[sheet.sheetName],
                                    selectedOriginalRows: appState.coding.selectedOriginalRowsBySheet[sheet.sheetName] ?? [],
                                    scrollRequestNonce: appState.coding.rowScrollRequest?.sheetName == sheet.sheetName ? appState.coding.rowScrollRequest?.nonce : nil,
                                    scrollRequestRowNumber: appState.coding.rowScrollRequest?.sheetName == sheet.sheetName ? appState.coding.rowScrollRequest?.originalRowNumber : nil,
                                    pendingFilterPopoverColumnKey: appState.coding.pendingFilterPopoverColumnKey,
                                    language: appState.language,
                                    palette: palette,
                                    isLocked: isLocked,
                                    isAIConfigured: appState.isAIConfigured,
                                    triageBuckets: isReviewMode ? [] : appState.coding.triageFilter.buckets,
                                    searchQuery: appState.coding.tableSearch.trimmingCharacters(in: .whitespacesAndNewlines),
                                    drillTermID: appState.coding.drillTermID,
                                    workbenchMode: appState.workbenchMode,
                                    isInProject: appState.selectedProject != nil,
                                    pulseRequestNonce: appState.coding.rowPulseRequest?.sheetName == sheet.sheetName ? appState.coding.rowPulseRequest?.nonce : nil,
                                    pulseRequestRowNumber: appState.coding.rowPulseRequest?.sheetName == sheet.sheetName ? appState.coding.rowPulseRequest?.originalRowNumber : nil,
                                    pulseSeverity: appState.coding.rowPulseRequest?.severity ?? .p1,
                                    onClearPulseRequest: {
                                        appState.coding.rowPulseRequest = nil
                                    },
                                    savedScrollOriginProvider: { appState.coding.scrollOriginBySheet[sheet.sheetName] },
                                    onSaveScrollOrigin: { sheetName, origin in
                                        appState.coding.scrollOriginBySheet[sheetName] = origin
                                    },
                                    onSelectRow: { rowNum, termID in
                                        appState.coding.selectedOriginalRowBySheet[sheet.sheetName] = rowNum
                                        appState.coding.selectedTermID = termID
                                        if appState.coding.showEmbeddedInspector {
                                            if let termID {
                                                appState.coding.inspectorOwnerTermID = termID
                                                if let code = sheet.rows.first(where: { $0.originalRowNumber == rowNum })?.coding?.llt?.code,
                                                   let term = appState.activeReader?.term(code: code, level: .llt) {
                                                    appState.inspect(term: term, recordHistoryEntry: false)
                                                } else {
                                                    appState.inspectorSelection = nil
                                                }
                                                Task { await appState.loadCodingRowDetail(id: termID) }
                                            } else if isReviewMode,
                                                      let handle = sheet.rows.first(where: { $0.originalRowNumber == rowNum }),
                                                      let code = handle.effective?.llt?.code ?? handle.submitted?.submittedLLT,
                                                      let term = appState.activeReader?.term(code: code, level: .llt) {
                                                appState.coding.inspectorOwnerTermID = nil
                                                appState.coding.cancelDetail()
                                                appState.inspect(term: term, recordHistoryEntry: false)
                                            } else {
                                                appState.coding.inspectorOwnerTermID = nil
                                                appState.inspectorSelection = nil
                                                appState.coding.cancelDetail()
                                            }
                                        }
                                    },
                                    onMultiSelectRows: { nums in
                                        appState.coding.selectedOriginalRowsBySheet[sheet.sheetName] = nums
                                    },
                                    onClickLLT: { rowNum, termID in
                                        appState.coding.selectedOriginalRowBySheet[sheet.sheetName] = rowNum
                                        appState.toggleCodingLLTInspector(rowID: termID)
                                    },
                                    onDoubleClickLLT: { rowNum, termID in
                                        guard !isLocked,
                                              let row = sheet.rows.first(where: { $0.originalRowNumber == rowNum }),
                                              let code = row.coding?.llt?.code,
                                              let term = appState.activeReader?.term(code: code, level: .llt) else { return }
                                        appState.coding.selectedOriginalRowBySheet[sheet.sheetName] = rowNum
                                        appState.coding.selectedTermID = termID
                                        appState.navigate(to: .term(term), from: .locateInTree)
                                    },
                                    onCopyText: { text, toast in
                                        appState.copyToPasteboard(text, toastMessage: toast)
                                    },
                                    onCycleSort: { key in
                                        appState.coding.cycleSort(columnKey: key, in: sheet.sheetName)
                                    },
                                    onSetSort: { asc, key in
                                        appState.coding.setSort(asc ? .ascending(key) : .descending(key), in: sheet.sheetName)
                                    },
                                    onApplyFilter: { spec, key in
                                        appState.coding.setFilter(spec, forColumn: key, in: sheet.sheetName)
                                    },
                                    onClearPendingFilterPopover: {
                                        appState.coding.pendingFilterPopoverColumnKey = nil
                                    },
                                    onClearRowScrollRequest: {
                                        appState.coding.rowScrollRequest = nil
                                    },
                                    onFrozenWidthChange: { w in
                                        appState.coding.frozenPaneWidth = w
                                    },
                                    onFreezeWidthReset: {
                                        appState.coding.frozenPaneWidth = appState.coding.expandCodingColumns ? 802 : 400
                                    },
                                    onSaveColumnWidth: { colKey, width in
                                        appState.coding.columnWidthsBySheet[sheet.sheetName, default: [:]][colKey] = width
                                    },
                                    onFilterSameVerbatim: { rawTerm in
                                        appState.coding.setFilter(ColumnFilterSpec(columnKey: "term", selectedValues: [rawTerm]), forColumn: "term", in: sheet.sheetName)
                                    },
                                    onLocateInUniqueView: { termID in
                                        appState.coding.locateTermInUniqueView(termID: termID)
                                    },
                                    onAcceptDisplayed: { termID, expectedLLT in
                                        guard let key = appState.coding.focusedKey(for:termID),
                                              let token = appState.coding.revisionToken else { return }
                                        Task {
                                            do {
                                                try await appState.applyRowBatch([.init(key:key,termID:termID)],
                                                    input:.init(state:.accepted,lltCode:expectedLLT),expected:token)
                                                appState.showToast("已采纳 LLT \(String(expectedLLT))", severity: .ok)
                                            } catch {
                                                appState.showToast(error.localizedDescription, severity: .p1)
                                            }
                                        }
                                    },
                                    onRecodeRow: { rowNum, termID, isExc in
                                        openScopedRecode(sheetName: sheet.sheetName, originalRowNumber: rowNum, termID: termID, isException: isExc)
                                    },
                                    onRequestAI: { termID in
                                        triggerSingleAI(rowID: termID)
                                    },
                                    onQueryRow: { rowNum, termID in
                                        markRowScoped(sheetName: sheet.sheetName, originalRowNumber: rowNum, termID: termID, state: .querySplit, note: "待核查或拆分", toast: "已标记待质疑")
                                    },
                                    onIgnoreRow: { rowNum, termID in
                                        markRowScoped(sheetName: sheet.sheetName, originalRowNumber: rowNum, termID: termID, state: .rejected, note: "", toast: "已忽略")
                                    },
                                    onClearDecisionRow: { rowNum, termID in
                                        markRowScoped(sheetName: sheet.sheetName, originalRowNumber: rowNum, termID: termID, state: .pending, note: "", toast: "已清除人工决定")
                                    },
                                    onSaveDecision: { termID in
                                        saveDecisionToStore(rowID: termID)
                                    },
                                    onLocateInTree: { termID in
                                        guard !isLocked,
                                              let row = appState.coding.displayedRow(termID),
                                              let code = row.llt?.code,
                                              let term = appState.activeReader?.term(code: code, level: .llt) else { return }
                                        appState.coding.selectedTermID = termID
                                        appState.navigate(to: .term(term), from: .locateInTree)
                                    },
                                    onSaveDecisionToGlobal: { termID in
                                        saveDecisionToGlobalStore(rowID: termID)
                                    },
                                    onInspectReviewRow: { rowNum, lltCode in
                                        appState.coding.selectedOriginalRowBySheet[sheet.sheetName] = rowNum
                                        appState.coding.selectedTermID = nil
                                        appState.coding.inspectorOwnerTermID = nil
                                        appState.coding.cancelDetail()
                                        if let lltCode, let term = appState.activeReader?.term(code: lltCode, level: .llt) {
                                            appState.inspect(term: term, recordHistoryEntry: false)
                                        } else {
                                            appState.inspectorSelection = nil
                                        }
                                        withAnimation(.easeOut(duration: 0.16)) {
                                            appState.coding.showEmbeddedInspector = true
                                        }
                                    },
                                    onConfirmOriginal: { _, subRow in
                                        guard let orig = subRow.submittedLLT ?? subRow.llt?.code, let token = appState.coding.revisionToken else { return }
                                        Task {
                                            do {
                                                try await appState.applyReview(ids: [subRow.id], lltCode: orig, note: "确认原编码", expected: token)
                                                appState.showToast("已确认原编码", severity: .ok)
                                            } catch {
                                                appState.showToast(error.localizedDescription, severity: .p1)
                                            }
                                        }
                                    },
                                    onAdoptProposed: { _, subRow, code in
                                        guard let token = appState.coding.revisionToken else { return }
                                        Task {
                                            do {
                                                try await appState.applyReview(ids: [subRow.id], lltCode: code, note: "采纳建议编码", expected: token)
                                                appState.showToast("已采纳建议编码 \(code)", severity: .ok)
                                            } catch {
                                                appState.showToast(error.localizedDescription, severity: .p1)
                                            }
                                        }
                                    },
                                    onReviewRecode: { _, subRow in
                                        openReviewRecode(subRow)
                                    },
                                    onReviewQuery: { _, subRow in
                                        guard let token = appState.coding.revisionToken else { return }
                                        Task {
                                            do {
                                                try await appState.applyReview(ids: [subRow.id], lltCode: nil, note: "请核查原编码", expected: token)
                                                appState.showToast("已标记待质疑", severity: .ok)
                                            } catch {
                                                appState.showToast(error.localizedDescription, severity: .p1)
                                            }
                                        }
                                    },
                                    onUndoReviewRow: appState.coding.canUndoRowOverride ? {
                                        Task {
                                            do {
                                                try await appState.undoRowOverride()
                                                appState.showToast("已撤销上次处置", severity: .p3)
                                            } catch {
                                                appState.showToast(error.localizedDescription, severity: .p1)
                                            }
                                        }
                                    } : nil,
                                    onBatchQueryRows: { targets in
                                        batchApplyRowDecisions(sheetName: sheet.sheetName, targets: targets, state: .querySplit, note: "待核查或拆分", toast: "已批量标记待质疑")
                                    },
                                    onBatchIgnoreRows: { targets in
                                        batchApplyRowDecisions(sheetName: sheet.sheetName, targets: targets, state: .rejected, note: "", toast: "已批量忽略")
                                    },
                                    onOpenAISettings: {
                                        appState.openAISettings()
                                    }
                                )
                            }
                        } else {
                            VStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("正在切换原话列…")
                                    .font(AppPalette.compactFont())
                                    .foregroundStyle(palette.inkMuted)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        if uniqueRows.isEmpty {
                            emptyFilterState {
                                appState.coding.triageFilter = .all
                                appState.coding.tableSearch = ""
                            }
                        } else {
                            let uniqueExceptionCounts: [String: Int] = {
                                if let scope = appState.coding.uniqueSheetScope {
                                    return appState.coding.exceptionCountBySheetTerm[scope] ?? [:]
                                }
                                return appState.coding.exceptionCountByTermID
                            }()
                            CodingTableRepresentable(
                                rows: uniqueRows,
                                structureToken: appState.coding.tableStructureToken &+ appState.coding.tableRevision,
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
                                isAIConfigured: appState.isAIConfigured,
                                exceptionCountsByTermID: uniqueExceptionCounts,
                                canInheritRow: { rowID in
                                    appState.coding.diffSummary != nil
                                        && appState.coding.diffs[rowID]?.category == .unchangedInherited
                                        && appState.coding.rowSummaries.first(where: { $0.id == rowID })?.status == .attention
                                },
                                onSelectRow: { rowID in
                                    appState.coding.selectedTermID = rowID
                                    if appState.coding.showEmbeddedInspector {
                                        appState.coding.inspectorOwnerTermID = rowID
                                        let row = uniqueRows.first(where: { $0.id == rowID }) ?? appState.coding.rowSummaries.first(where: { $0.id == rowID })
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
                                          let row = appState.coding.displayedRow(rowID),
                                          let code = row.llt?.code,
                                          let term = appState.activeReader?.term(code: code, level: .llt) else { return }
                                    appState.coding.selectedTermID = rowID
                                    appState.navigate(to: .term(term), from: .locateInTree)
                                },
                                onClickOccurrenceBadge: appState.coding.hasOriginalWorkbookForExcel ? { row in
                                    appState.coding.drillDownToRowView(termID: row.id, rawTerm: row.rawTerm, preferredSheet: appState.coding.uniqueSheetScope)
                                } : nil,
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
                                onRequestAI: { rowID in triggerSingleAI(rowID: rowID) },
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
                                    openUniqueBatchSheet(state: .querySplit, termIDs: ids)
                                },
                                onBatchIgnore: { ids in
                                    openUniqueBatchSheet(state: .rejected, termIDs: ids)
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
                                onRecode: { rowID in openRecodeFromUnique(rowID: rowID) },
                                onQuery: { rowID in markQuery(rowID: rowID) },
                                onIgnore: { rowID in markIgnored(rowID: rowID) },
                                onClearDecision: { rowID in clearDecision(rowID: rowID) },
                                onSaveDecision: { rowID in saveDecisionToStore(rowID: rowID) },
                                onLocateInTree: { rowID in
                                    guard !isLocked, appState.coding.isVisible(rowID),
                                          let row = appState.coding.displayedRow(rowID),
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
                    }

                    if !isRowViewActive && appState.coding.snapshotIDs(.selected).count >= 2 {
                        Divider().overlay(palette.borderSubtle)
                        inlineBatchBar
                    }

                    Divider().overlay(palette.borderSubtle)
                    minimalStatusBar(counts: counts, visibleCount: isRowViewActive ? visibleRowIndices.count : uniqueRows.count)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Layer 2: Excel Sheet Tabs + View Switcher + Column Settings (34pt, LG-02 zero edge bars)
    private var sheetTabsAndViewBar: some View {
        let sheets = appState.coding.sheetTables
        let isUnique = appState.coding.showUniqueTerms

        return HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    if isUnique && sheets.count > 1 {
                        sheetTabChip(
                            title: "全部工作表汇总",
                            count: appState.coding.uniqueRows.count,
                            attentionCount: appState.coding.uniqueRows.filter { $0.triage == .manualAttention }.count,
                            selected: appState.coding.uniqueSheetScope == nil
                        ) {
                            appState.coding.uniqueSheetScope = nil
                        }
                    }

                    ForEach(sheets, id: \.sheetName) { sheet in
                        let selected = isUnique
                            ? appState.coding.uniqueSheetScope == sheet.sheetName
                            : appState.coding.selectedSheetName == sheet.sheetName
                        let attentionCount = sheet.rows.filter { $0.coding?.triage == .manualAttention }.count
                        sheetTabChip(
                            title: sheet.sheetName,
                            count: isUnique ? (appState.coding.sheetUniqueRows[sheet.sheetName]?.count ?? 0) : sheet.rows.count,
                            attentionCount: attentionCount,
                            selected: selected
                        ) {
                            if isUnique {
                                appState.coding.uniqueSheetScope = sheet.sheetName
                            } else {
                                appState.coding.selectedSheetName = sheet.sheetName
                            }
                        }
                    }
                }
                .padding(.vertical, 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Multi-target column picker if current sheet has >1 mapped verbatim column
            if isRowMode, let sheet = currentSheet ?? appState.coding.sheetTables.first(where: { $0.sheetName == appState.coding.selectedSheetName }) {
                let options = appState.coding.columnOverrides.filter { $0.sheetName == sheet.sheetName }
                if options.count > 1 {
                    let activeColIdx = appState.coding.targetColumns[sheet.sheetName] ?? options[0].columnIndex
                    let activeTitle = sheet.columns.first(where: { $0.index == activeColIdx })?.title ?? "原话列"
                    CleanDropdownButton {
                        ForEach(options, id: \.columnIndex) { opt in
                            let colTitle = sheet.columns.first(where: { $0.index == opt.columnIndex })?.title ?? "列 \(opt.columnIndex + 1)"
                            Button {
                                appState.coding.targetColumns[sheet.sheetName] = opt.columnIndex
                                Task { await appState.coding.refreshTables() }
                            } label: {
                                HStack {
                                    Text("\(colTitle)（\(opt.codingType.chineseShortName)）")
                                    if opt.columnIndex == activeColIdx { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        ToolbarDropdownLabel(title: "原话：\(activeTitle)", active: false)
                    }
                }
            }

            RefinedSegmentedControl(
                items: [
                    SegmentedItem(value: false, title: "逐行原表"),
                    SegmentedItem(value: true, title: "去重原话")
                ],
                selection: Binding(
                    get: { appState.coding.showUniqueTerms },
                    set: { next in
                        if next && appState.coding.drilldownReturnState != nil {
                            appState.coding.returnToUniqueViewFromDrilldown()
                        } else { appState.coding.showUniqueTerms = next }
                    }
                )
            )
            .accessibilityIdentifier("coding.viewModeSwitch")

            if isRowViewActive, let sheet = currentSheet {
                Button {
                    showColumnSettingsPopover.toggle()
                } label: {
                    ToolbarDropdownLabel(title: "列设置", icon: "slider.horizontal.3", showsChevron: false)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showColumnSettingsPopover, arrowEdge: .bottom) {
                    columnSettingsPopoverContent(sheet: sheet)
                        .environment(\.palette, palette)
                        .preferredColorScheme(appState.preferredColorScheme)
                }
                .accessibilityIdentifier("coding.columnSettings")
            }
        }
        .frame(height: 34)
    }

    private func sheetTabChip(title: String, count: Int, attentionCount: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(AppPalette.compactFont(weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? palette.inkPrimary : palette.inkBody)
                    .lineLimit(1)
                Text("\(count)")
                    .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                    .foregroundStyle(selected ? palette.textAccentHover : palette.inkMuted)
                if attentionCount > 0 {
                    HStack(spacing: 2.5) {
                        Circle()
                            .fill(palette.semantic(.p1).fg)
                            .frame(width: 5.5, height: 5.5)
                        Text("\(attentionCount)")
                            .font(AppPalette.codeFont(size: 10, weight: .semibold))
                            .foregroundStyle(palette.semantic(.p1).fg)
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: AppPalette.toolbarControlHeight)
            .background(selected ? (palette.isDark ? palette.elevated : palette.dataSurface) : palette.dataSubtle, in: shape)
            .overlay(
                shape.strokeBorder(selected ? palette.borderStrong : palette.borderSubtle, lineWidth: selected ? 1.0 : 0.75)
            )
            .shadow(color: selected ? Color.black.opacity(palette.isDark ? 0.28 : 0.05) : .clear, radius: 2, y: 1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Column Settings Popover
    private func columnSettingsPopoverContent(sheet: SheetTableModel) -> some View {
        let nonSensitive = sheet.columns.filter { !$0.isSensitive }
        let sensitive = sheet.columns.filter(\.isSensitive)
        let q = columnSettingsSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filteredCols = nonSensitive.filter { q.isEmpty || $0.title.lowercased().contains(q) || ($0.oid?.lowercased().contains(q) ?? false) }
        let hidden = appState.coding.hiddenColumnsBySheet[sheet.sheetName] ?? []

        return VStack(alignment: .leading, spacing: 10) {
            Text("显示与列设置（\(sheet.sheetName)）")
                .font(AppPalette.bodyFont(weight: .semibold))
                .foregroundStyle(palette.inkPrimary)

            Toggle("冻结左侧编码列", isOn: $appState.coding.freezeCodingColumns)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(AppPalette.compactFont())

            HStack {
                Text("行高密度")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkBody)
                Spacer()
                RefinedSegmentedControl(
                    items: [
                        SegmentedItem(value: false, title: "标准行高"),
                        SegmentedItem(value: true, title: "紧凑行高")
                    ],
                    selection: $appState.coding.compactRowDensity,
                    height: 26,
                    outerRadius: 5
                )
            }

            HStack {
                Text("编码列形态")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkBody)
                Spacer()
                RefinedSegmentedControl(
                    items: [
                        SegmentedItem(value: false, title: "紧凑融合"),
                        SegmentedItem(value: true, title: "展开分列")
                    ],
                    selection: Binding(
                        get: { appState.coding.expandCodingColumns },
                        set: { expanded in
                            appState.coding.expandCodingColumns = expanded
                            appState.coding.frozenPaneWidth = expanded ? 802 : 400
                        }
                    ),
                    height: 26,
                    outerRadius: 5
                )
            }

            Divider().overlay(palette.borderSubtle)

            HStack {
                Text("原始临床列（\(nonSensitive.count - hidden.count)/\(nonSensitive.count)）")
                    .font(AppPalette.microFont(weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
                Spacer()
                if !hidden.isEmpty {
                    Button("恢复全部显示") {
                        appState.coding.hiddenColumnsBySheet[sheet.sheetName] = nil
                    }
                    .buttonStyle(.plain)
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.textAccent)
                }
            }

            let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkMuted)
                TextField("", text: $columnSettingsSearch, prompt: Text(""))
                    .textFieldStyle(.plain)
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkPrimary)
                    .highContrastPlaceholder("搜索列名…", isEmpty: columnSettingsSearch.isEmpty, font: AppPalette.compactFont())
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(palette.dataSurface, in: shape)
            .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(filteredCols, id: \.index) { col in
                        let isVisible = !hidden.contains(col.index)
                        Toggle(isOn: Binding(
                            get: { isVisible },
                            set: { on in
                                var set = appState.coding.hiddenColumnsBySheet[sheet.sheetName] ?? []
                                if on { set.remove(col.index) } else { set.insert(col.index) }
                                appState.coding.hiddenColumnsBySheet[sheet.sheetName] = set.isEmpty ? nil : set
                            }
                        )) {
                            Text(col.title)
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                        }
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                    }

                    if !sensitive.isEmpty {
                        Divider().overlay(palette.borderSubtle).padding(.vertical, 4)
                        Text("已自动跳过的隐私列（\(sensitive.count)）")
                            .font(AppPalette.microFont(weight: .semibold))
                            .foregroundStyle(palette.inkMuted)
                        ForEach(sensitive, id: \.index) { col in
                            HStack(spacing: 5) {
                                Image(systemName: "eye.slash")
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.inkMuted)
                                Text("\(col.title)（隐私列已跳过）")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 210)
        }
        .padding(14)
        .frame(width: 290)
        .background(palette.elevated)
    }

    #if INTERNAL_DGX
    private var fastPassCountInScope: Int {
        if isRowMode, let sheet = currentSheet {
            return sheet.rows.filter { $0.coding?.source == "快速匹配" }.count
        }
        return appState.coding.activeUniqueRows().filter { $0.source == "快速匹配" }.count
    }
    #endif

    // MARK: - Layer 3 (Review Mode): Clinical Review Capsules + Reversible Consistency Drawer Toggle
    private var reviewToolbar: some View {
        let rows = currentSheet?.rows ?? []
        let allCount = rows.count
        let consistentCount = rows.filter { $0.reviewStatus == .consistent }.count
        let needsReviewCount = rows.filter { $0.reviewStatus == .needsReview }.count
        let queryCount = rows.filter { $0.reviewStatus == .query }.count
        let resolvedCount = rows.filter { $0.reviewStatus == .resolved }.count
        let groupCount = appState.workbenchGroups.count

        return HStack(spacing: 6) {
            reviewCapsule(filter: .all, count: allCount, dotColor: nil)
            reviewCapsule(filter: .consistent, count: consistentCount, dotColor: palette.semantic(.ok).fg)
            reviewCapsule(filter: .needsReview, count: needsReviewCount, dotColor: palette.semantic(.p2).fg)

            // Bidirectional reversible consistency drawer toggle
            let drawerActive = appState.coding.showConsistencyDrawer
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    appState.coding.showConsistencyDrawer.toggle()
                }
            } label: {
                HStack(spacing: 4.5) {
                    Circle()
                        .fill(groupCount > 0 ? palette.semantic(.p1).fg : palette.semantic(.ok).fg)
                        .frame(width: 6, height: 6)
                    Text("一致性异常")
                        .font(AppPalette.compactFont(weight: drawerActive ? .semibold : .medium))
                        .lineLimit(1)
                    Text("\(groupCount) 组")
                        .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                        .foregroundStyle(drawerActive ? palette.textAccentHover : (groupCount > 0 ? palette.semantic(.p1).fg : palette.inkMuted))
                    Image(systemName: drawerActive ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(palette.inkMuted)
                }
                .foregroundStyle(drawerActive ? palette.inkPrimary : palette.inkBody)
                .padding(.horizontal, 9)
                .frame(height: AppPalette.toolbarControlHeight)
                .background(drawerActive ? palette.rowSelected : palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                        .strokeBorder(drawerActive ? palette.primary.opacity(0.45) : palette.borderSubtle, lineWidth: 0.85)
                )
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .help("点击展开或收起一致性异常核查抽屉（也可按 Esc 收起）")
            .accessibilityIdentifier("workbench.consistencyDrawerToggle")

            reviewCapsule(filter: .query, count: queryCount, dotColor: palette.semantic(.p1).fg)
            reviewCapsule(filter: .resolved, count: resolvedCount, dotColor: palette.primary)

            if !appState.isAIConfigured {
                AIUnconfiguredBadge(
                    text: "未配置 AI",
                    compact: false,
                    height: AppPalette.toolbarControlHeight,
                    accessibilityID: "workbench.review.aiUnconfiguredBadge",
                    helpText: "当前未配置 AI，点击前往配置"
                ) {
                    appState.openAISettings()
                }
                SecondaryActionButton(
                    title: "AI 复核 · 需配置 AI",
                    icon: "sparkles",
                    compact: true,
                    tint: palette.inkBody
                ) {
                    appState.openAISettings()
                }
                .accessibilityIdentifier("workbench.review.aiActionButton")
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
                    .highContrastPlaceholder("搜索原话 / 原码 / 建议…", isEmpty: appState.coding.tableSearch.isEmpty, font: AppPalette.compactFont())
                if !appState.coding.tableSearch.isEmpty {
                    Button { appState.coding.tableSearch = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(palette.inkMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(width: 170, height: AppPalette.toolbarControlHeight)
            .background(palette.dataSurface, in: searchShape)
            .overlay(searchShape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
        }
    }

    private func reviewCapsule(filter: ReviewTriageFilter, count: Int, dotColor: Color?) -> some View {
        let active = appState.coding.reviewFilter == filter
        return Button {
            appState.coding.reviewFilter = (filter != .all && active) ? .all : filter
            if appState.coding.reviewFilter != .needsReview {
                appState.coding.reviewSeveritySubFilter = .all
            }
        } label: {
            HStack(spacing: 4.5) {
                if let dotColor { Circle().fill(dotColor).frame(width: 6, height: 6) }
                Text(filter.labelZh)
                    .font(AppPalette.compactFont(weight: active ? .semibold : .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                    .foregroundStyle(active ? palette.textAccentHover : palette.inkMuted)
            }
            .foregroundStyle(active ? palette.inkPrimary : palette.inkBody)
            .padding(.horizontal, 9)
            .frame(height: AppPalette.toolbarControlHeight)
            .background(active ? palette.rowSelected : palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                    .strokeBorder(active ? palette.primary.opacity(0.45) : palette.borderSubtle, lineWidth: 0.85)
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }

    private var reviewSeveritySubChipBar: some View {
        HStack(spacing: 6) {
            Text("复核细分：")
                .font(AppPalette.microFont(weight: .medium))
                .foregroundStyle(palette.inkMuted)
            ForEach(ReviewSeveritySubFilter.allCases) { sub in
                let active = appState.coding.reviewSeveritySubFilter == sub
                Button {
                    appState.coding.reviewSeveritySubFilter = sub
                } label: {
                    Text(sub.labelZh)
                        .font(AppPalette.microFont(weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? palette.textAccentHover : palette.inkBody)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(active ? palette.rowSelected : palette.dataSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(active ? palette.primary.opacity(0.45) : palette.borderSubtle, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
    }

    // Bidirectional reversible Consistency Drawer (maxHeight: 180pt)
    private var consistencyDrawer: some View {
        let allGroups = appState.workbenchGroups
        let diffCodes = allGroups.filter { $0.kind == .differentCodes }
        let diffTerms = allGroups.filter { $0.kind == .differentTerms }
        let displayed = consistencyDrawerTab == .differentCodes ? diffCodes : diffTerms
        let allSubmitted = appState.coding.sheetTables.flatMap { $0.rows.compactMap(\.submitted) }
        var effectiveResolutions = [ReviewRowID: AuditResolution]()
        for table in appState.coding.sheetTables {
            for handle in table.rows {
                guard let sub = handle.submitted,
                      let effCode = handle.effective?.llt?.code,
                      effCode != sub.submittedLLT else { continue }
                let payload: [String: Any] = ["lltCode": effCode, "kind": AuditResolution.Kind.changed.rawValue, "note": ""]
                if let data = try? JSONSerialization.data(withJSONObject: payload),
                   let res = try? JSONDecoder().decode(AuditResolution.self, from: data) {
                    effectiveResolutions[sub.id] = res
                }
            }
        }

        return DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("一致性核查（\(allGroups.count) 组冲突 · 再次点击「一致性异常」或按 Esc 收起）")
                        .font(AppPalette.compactFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                    RefinedSegmentedControl(
                        items: [
                            SegmentedItem(value: ConsistencyGroup.Kind.differentCodes, title: "同词异码", count: diffCodes.count),
                            SegmentedItem(value: ConsistencyGroup.Kind.differentTerms, title: "同码异词", count: diffTerms.count)
                        ],
                        selection: $consistencyDrawerTab,
                        height: 26,
                        outerRadius: 5
                    )
                    GhostActionButton(icon: "xmark", help: "收起抽屉") {
                        withAnimation(.easeOut(duration: 0.14)) {
                            appState.coding.showConsistencyDrawer = false
                        }
                    }
                }

                if displayed.isEmpty {
                    Text(consistencyDrawerTab == .differentCodes ? "未发现同词异码冲突" : "未发现同码异词冲突")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                        .padding(.vertical, 6)
                } else {
                    let rowsContent = VStack(spacing: 5) {
                        ForEach(Array(displayed.enumerated()), id: \.offset) { _, group in
                            let pres = AuditConsistencyGroupPresentation.make(
                                group: group,
                                rows: allSubmitted,
                                resolutions: effectiveResolutions,
                                reader: appState.activeReader,
                                language: appState.language
                            )
                            HStack(spacing: 8) {
                                Text(group.domain.chineseShortName)
                                    .font(AppPalette.microFont(weight: .semibold))
                                    .foregroundStyle(palette.textAccentHover)
                                    .padding(.horizontal, 6)
                                    .frame(height: 20)
                                    .background(palette.primaryTint, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                Text(pres.title)
                                    .font(AppPalette.compactFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if pres.allowsUnify {
                                    ForEach(pres.unifyCandidateCodes.prefix(2), id: \.self) { code in
                                        let name = appState.activeReader?.term(code: code, level: .llt)?.displayPrimary(language: appState.language) ?? String(code)
                                        SecondaryActionButton(title: "统一为 \(name) (\(String(code)))", compact: true, isEnabled: !isLocked) {
                                            guard let token = appState.coding.revisionToken else { return }
                                            Task {
                                                do {
                                                    try await appState.applyReview(ids: Set(group.ids), lltCode: code, note: "一致性核查统一编码", expected: token)
                                                    appState.showToast("已统一 \(group.ids.count) 行为 \(String(code))", severity: .ok)
                                                } catch {
                                                    appState.showToast(error.localizedDescription, severity: .p1)
                                                }
                                            }
                                        }
                                    }
                                }
                                SecondaryActionButton(
                                    title: pres.allowsUnify ? "定位 \(group.ids.count) 行" : "逐条定位核实（\(group.ids.count) 行）",
                                    compact: true
                                ) {
                                    let keys = Set(group.ids.map(\.key))
                                    appState.coding.consistencyFilterGroup = (title: pres.title, keys: keys)
                                    if let first = group.ids.first {
                                        appState.coding.selectedSheetName = first.sheet
                                        appState.coding.reviewFilter = .all
                                        appState.coding.rowScrollRequest = (first.sheet, first.row, UUID())
                                        appState.coding.rowPulseRequest = (first.sheet, first.row, .p1, UUID())
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous).strokeBorder(palette.borderSubtle, lineWidth: 0.75))
                        }
                    }

                    if displayed.count > 3 {
                        ScrollView { rowsContent }
                            .frame(height: 122)
                    } else {
                        rowsContent
                    }
                }
            }
            .padding(10)
        }
        .frame(maxHeight: 180)
        .accessibilityIdentifier("workbench.consistencyDrawer")
    }

    // MARK: - Layer 3: Three-Bucket Triage Capsules + Conditional 快速初判 + AI Batch + Search (30pt GEOM-01)
    private func triageAndSearchToolbar(counts: [CodingTriageBucket: Int]) -> some View {
        let localCount = counts[.localConfirmed, default: 0]
        #if INTERNAL_DGX
        let fastCount = fastPassCountInScope
        #endif
        let aiPending = counts[.aiPending, default: 0]
        let aiMatched = counts[.aiMatched, default: 0]
        let aiSuggestion = counts[.aiSuggestion, default: 0]
        let aiTotal = aiPending + aiMatched + aiSuggestion
        let manualAtt = counts[.manualAttention, default: 0]
        let manualAdj = counts[.manualAdjusted, default: 0]
        let allTotal = localCount + aiTotal + manualAtt + manualAdj
        let eligibleAI = appState.coding.aiEligibleUniqueCount

        return HStack(spacing: 6) {
            triageCapsule(filter: .all, count: allTotal, dotColor: nil, tooltip: isRowViewActive ? "当前工作表全部已映射行" : "全部唯一原话")
            triageCapsule(filter: .localConfirmed, count: localCount, dotColor: palette.semantic(.ok).fg, tooltip: "词典精确或同义规则确定、决策库及上轮沿用（不消耗 AI）")
            #if INTERNAL_DGX
            if fastCount > 0 {
                triageCapsule(filter: .fastPass, count: fastCount, dotColor: palette.textAccent, tooltip: "高速语义核对自动确定，已通过本地词典核验")
            }
            #endif
            let showManualOnlyLabel = !appState.isAIConfigured && aiMatched == 0 && aiSuggestion == 0
            triageCapsule(
                filter: .aiAssisted,
                count: aiTotal,
                dotColor: showManualOnlyLabel ? palette.inkMuted : palette.semantic(.p3).fg,
                tooltip: showManualOnlyLabel
                    ? "未配置 AI · 本地未命中原话（\(aiPending) 条），可人工改码或在配置 AI 后批量辨析"
                    : "待辨析 \(aiPending) · AI 已确定（已过词典核验）\(aiMatched) · 建议复核 \(aiSuggestion)",
                titleOverride: showManualOnlyLabel ? "待人工确认" : nil
            )
            triageCapsule(filter: .manualAttention, count: manualAtt, dotColor: palette.semantic(.p1).fg, tooltip: "复合事件、非现行 LLT、词典冲突、歧义及待质疑或已忽略记录")
            if manualAdj > 0 || appState.coding.triageFilter == .manualAdjusted {
                triageCapsule(filter: .manualAdjusted, count: manualAdj, dotColor: palette.primary, tooltip: "人工已改码或确认采纳的记录")
            }

            if eligibleAI > 0 {
                SecondaryActionButton(
                    title: appState.coding.isSuggesting
                        ? "辨析中…"
                        : (appState.isAIConfigured ? "AI 批量辨析 (\(eligibleAI) 条唯一)" : "AI 批量辨析 · 需配置 AI"),
                    icon: "sparkles",
                    compact: true,
                    tint: appState.isAIConfigured ? nil : palette.inkBody,
                    isEnabled: !isLocked && !appState.coding.isSuggesting
                ) {
                    triggerAIBatch()
                }
                .help(appState.isAIConfigured
                      ? "本地已确定项不会重复发送；按唯一原话批量辨析并自动回填至原表记录。"
                      : "当前未配置 AI，点击前往设置配置后即可批量辨析。")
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
                    .highContrastPlaceholder("搜索原话 / 代码 / 临床列…", isEmpty: appState.coding.tableSearch.isEmpty, font: AppPalette.compactFont())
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
    }

    private func triageCapsule(filter: CodingTriageFilter, count: Int, dotColor: Color?, tooltip: String, titleOverride: String? = nil) -> some View {
        let active = appState.coding.triageFilter == filter
            || (filter == .aiAssisted && appState.coding.triageFilter.isSubFilter)
        return Button {
            appState.coding.triageFilter = (filter != .all && active) ? .all : filter
        } label: {
            HStack(spacing: 4.5) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                }
                Text(titleOverride ?? filter.labelZh)
                    .font(AppPalette.compactFont(weight: active ? .semibold : .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                    .foregroundStyle(active ? palette.textAccentHover : palette.inkMuted)
            }
            .foregroundStyle(active ? palette.inkPrimary : palette.inkBody)
            .padding(.horizontal, 9)
            .frame(height: AppPalette.toolbarControlHeight)
            .background(active ? palette.rowSelected : palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                    .strokeBorder(active ? palette.primary.opacity(0.45) : palette.borderSubtle, lineWidth: 0.85)
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .accessibilityIdentifier("coding.triage.\(filter.rawValue)")
    }

    private func formatDurationZh(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        if s >= 60 { return "\(s / 60) 分 \(s % 60) 秒" }
        return "\(s) 秒"
    }

    // MARK: - Layer 3.5: Streaming Progress & Clickable Completion Strip
    private var aiRunningStrip: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let aiProg = appState.coding.aiBatchProgress
            let localProg = appState.coding.suggestionProgress
            let completed = aiProg?.completedUnique ?? localProg?.completed ?? 0
            let total = aiProg?.totalUnique ?? localProg?.total ?? 0
            let backfilled = aiProg?.backfilledRows ?? 0
            let elapsed: Double = {
                if let e = aiProg?.elapsedSeconds, e > 0 { return e }
                if let start = appState.coding.aiBatchStartedAt { return max(0, context.date.timeIntervalSince(start)) }
                return 0
            }()
            let durText = formatDurationZh(elapsed)
            let etaText: String = {
                guard let eta = aiProg?.estimatedRemainingSeconds, eta.isFinite, eta >= 1 else { return "" }
                return " · 预计还需约 \(formatDurationZh(eta))"
            }()
            let longWait = appState.coding.supplementingAI && completed == 0 && elapsed >= 25
            let msg: String = {
                if !appState.coding.supplementingAI {
                    return "本地词典匹配中 · \(completed) / \(total)"
                }
                if completed == 0 {
                    return longWait
                        ? "模型推理耗时较长，结果到达后将逐批回填 · 已用 \(durText)（可先审阅本地确定项或取消）"
                        : "正在准备首批临床原话辨析… · 已用 \(durText)"
                }
                return "AI 深度复核中 · 已落地 \(completed) / \(total) 条（同步回填 \(backfilled) 行） · 已用 \(durText)\(etaText)"
            }()

            HStack(spacing: 10) {
                if completed == 0 && appState.coding.supplementingAI {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(palette.primary)
                        .frame(maxWidth: 160)
                } else {
                    ProgressView(value: total > 0 ? min(1, Double(completed) / Double(total)) : 0)
                        .progressViewStyle(.linear)
                        .tint(palette.primary)
                        .animation(.easeOut(duration: 0.25), value: completed)
                }
                Text(msg)
                    .font(AppPalette.codeFont(size: 11))
                    .foregroundStyle(palette.inkBody)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                GhostActionButton("取消", tint: palette.semantic(.p1).fg) {
                    appState.coding.cancelSuggestion()
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
        }
    }

    private func aiCompletionStrip(_ batch: AIBatchResult) -> some View {
        let hasError = batch.failed > 0 || batch.firstError != nil
        let sev: SeverityLevel = hasError ? .p2 : .ok
        let st = palette.semantic(sev)
        let elapsedText = appState.coding.lastAIBatchElapsedSeconds.map { " · 耗时 \(formatDurationZh(max(1, $0)))" } ?? ""
        return HStack(spacing: 8) {
            Image(systemName: hasError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(st.fg)
            #if INTERNAL_DGX
            let fastText = batch.metrics.stage1FastPass > 0 ? "（含快速初判 \(batch.metrics.stage1FastPass) 条）" : ""
            #else
            let fastText = ""
            #endif
            Text("AI 辨析完成 · 自动确定 \(batch.matched) 条\(fastText)")
                .font(AppPalette.microFont(weight: .medium))
                .foregroundStyle(st.fg)
            if batch.attention > 0 {
                Button("建议复核 \(batch.attention) 条") {
                    appState.coding.triageFilter = .aiSuggestionOnly
                    if let firstID = appState.coding.lastAIBatchAttentionIDs.first {
                        appState.locateTermIDInActiveTable(firstID, severity: .p2)
                    }
                }
                .buttonStyle(.plain)
                .font(AppPalette.microFont(weight: .semibold))
                .foregroundStyle(palette.textAccentHover)
                .underline()
            }
            if batch.skipped > 0 {
                Button("未匹配/跳过 \(batch.skipped) 条") {
                    if let firstID = appState.coding.lastAIBatchSkippedIDs.first {
                        appState.coding.triageFilter = .all
                        appState.locateTermIDInActiveTable(firstID, severity: .p2)
                    } else {
                        appState.coding.triageFilter = .aiPendingOnly
                    }
                }
                .buttonStyle(.plain)
                .font(AppPalette.microFont(weight: .medium))
                .foregroundStyle(st.fg)
                .underline()
            }
            if batch.failed > 0 {
                Button("失败 \(batch.failed) 条") {
                    if let firstID = appState.coding.lastAIBatchFailedIDs.first {
                        appState.coding.triageFilter = .all
                        appState.locateTermIDInActiveTable(firstID, severity: .p1)
                    } else {
                        appState.coding.triageFilter = .aiPendingOnly
                    }
                }
                .buttonStyle(.plain)
                .font(AppPalette.microFont(weight: .semibold))
                .foregroundStyle(palette.semantic(.p1).fg)
                .underline()
            }
            Text(elapsedText)
                .font(AppPalette.microFont())
                .foregroundStyle(st.fg)
            Spacer()
            if !appState.coding.lastAIBatchFailedIDs.isEmpty && batch.failed > 0 {
                SecondaryActionButton(
                    title: "重试失败项 (\(appState.coding.lastAIBatchFailedIDs.count))",
                    compact: true,
                    isEnabled: !isLocked && !appState.coding.isSuggesting
                ) {
                    Task { await appState.retryFailedAIBatch() }
                }
            }
            if hasError, let diag = batch.diagnostic, !diag.isEmpty {
                GhostActionButton("复制诊断", icon: "doc.on.doc", tint: st.fg) {
                    appState.copyToPasteboard(diag, toastMessage: "已复制诊断信息")
                }
            }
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

    private func shouldShowFilterBar(for sheet: SheetTableModel) -> Bool {
        appState.coding.drilldownReturnState != nil
            || !appState.coding.filters(for: sheet.sheetName).isEmpty
            || sheetSortColumnKey(appState.coding.sort(for: sheet.sheetName)) != nil
            || appState.coding.triageFilter.isSubFilter
    }

    private var subTriageChipBar: some View {
        let label = (appState.coding.triageFilter == .aiPendingOnly && !appState.isAIConfigured)
            ? "待人工确认"
            : appState.coding.triageFilter.labelZh
        return HStack(spacing: 8) {
            filterChip(label: "分流：\(label)", onClick: nil) {
                appState.coding.triageFilter = .all
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
    }

    private func activeFilterBar(for sheet: SheetTableModel) -> some View {
        let filters = appState.coding.filters(for: sheet.sheetName)
        let sort = appState.coding.sort(for: sheet.sheetName)

        func columnTitle(for key: String) -> String {
            if key.hasPrefix("raw."), let idx = Int(key.dropFirst(4)),
               let col = sheet.columns.first(where: { $0.index == idx }) {
                return col.title
            }
            let map = [
                "term": "原话", "lltCode": "LLT 编码", "lltName": "LLT 名称",
                "ptCode": "PT 编码", "ptName": "PT 名称", "socCode": "主 SOC 编码",
                "socName": "主 SOC 名称", "status": "分流 / 来源",
                "findings": "核查发现 / 处置", "findings.risk": "核查分级",
                "submitted.lltCode": "原 LLT 编码", "submitted.lltName": "原 LLT 名称",
                "submitted.ptCode": "原 PT 编码", "submitted.ptName": "原 PT 名称",
                "submitted.socCode": "原主 SOC 编码", "submitted.socName": "原主 SOC 名称",
                "proposed.lltCode": "建议 LLT 编码", "proposed.lltName": "建议 LLT 名称",
                "effective.lltCode": "复核 LLT 编码", "effective.lltName": "复核 LLT 名称",
                "effective.ptName": "复核 PT", "effective.socName": "复核主 SOC"
            ]
            return map[key] ?? key
        }

        return HStack(spacing: 6) {
            if appState.coding.drilldownReturnState != nil {
                Button {
                    appState.navigateBack()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("返回去重视图")
                            .font(AppPalette.microFont(weight: .semibold))
                    }
                    .foregroundStyle(palette.textAccentHover)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(palette.primaryTint, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .buttonStyle(.plain)

                let drillSheets = Set(appState.coding.drillPositions.map(\.sheet))
                if drillSheets.count > 1 {
                    Text("共 \(appState.coding.drillPositions.count) 处 · 分布 \(drillSheets.count) 张表")
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(palette.inkMuted)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            if appState.coding.triageFilter.isSubFilter {
                let chipLabel = (appState.coding.triageFilter == .aiPendingOnly && !appState.isAIConfigured)
                    ? "待人工确认"
                    : appState.coding.triageFilter.labelZh
                filterChip(label: chipLabel, onClick: nil) {
                    appState.coding.triageFilter = .all
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(filters, id: \.columnKey) { f in
                        let title = columnTitle(for: f.columnKey)
                        let valueDesc: String = {
                            if !f.selectedValues.isEmpty {
                                let sorted = f.selectedValues.sorted().map { $0 == ColumnFilterSpec.blank ? "(空白)" : $0 }
                                if sorted.count <= 2 { return sorted.joined(separator: ", ") }
                                return "\(sorted.prefix(2).joined(separator: ", ")) 等 \(sorted.count) 项"
                            }
                            if let text = f.containsText, !text.isEmpty { return "包含「\(text)」" }
                            return "已筛选"
                        }()
                        filterChip(label: "\(title): \(valueDesc)", onClick: {
                            appState.coding.pendingFilterPopoverColumnKey = f.columnKey
                        }) {
                            appState.coding.setFilter(nil, forColumn: f.columnKey, in: sheet.sheetName)
                        }
                    }

                    if let sortKey = sheetSortColumnKey(sort) {
                        let arrow = sheetSortIsAscending(sort) ? "↑" : "↓"
                        filterChip(label: "按 \(columnTitle(for: sortKey)) \(arrow)", onClick: nil) {
                            appState.coding.setSort(.original, in: sheet.sheetName)
                        }
                    }
                }
            }

            Spacer(minLength: 6)

            Text("筛选命中 \(visibleRowIndices.count) / \(sheet.rows.count) 行")
                .font(AppPalette.codeFont(size: 11))
                .foregroundStyle(palette.inkMuted)
                .fixedSize(horizontal: true, vertical: false)

            GhostActionButton("清除全部筛选", tint: palette.textAccent) {
                appState.coding.triageFilter = .all
                appState.coding.tableSearch = ""
                appState.coding.clearAllColumnFilters(in: sheet.sheetName)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
        )
        .accessibilityIdentifier("coding.filterActiveBar")
    }

    private func filterChip(label: String, onClick: (() -> Void)?, onRemove: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return HStack(spacing: 4) {
            if let onClick {
                Button(action: onClick) {
                    Text(label)
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            } else {
                Text(label)
                    .font(AppPalette.microFont(weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
            }
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(palette.inkMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(palette.dataSurface, in: shape)
        .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.75))
    }

    private func emptyFilterState(onClear: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Text("当前筛选无匹配记录")
                .font(AppPalette.bodyFont())
                .foregroundStyle(palette.inkMuted)
            SecondaryActionButton(title: "清除筛选", action: onClear)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Layer 5: Minimal Bottom Status Bar (30pt, clickable clinical ledger)
    private func minimalStatusBar(counts: [CodingTriageBucket: Int], visibleCount: Int) -> some View {
        let localCount = counts[.localConfirmed, default: 0]
        let aiMatched = counts[.aiMatched, default: 0]
        let aiPending = counts[.aiPending, default: 0]
        let aiSuggestion = counts[.aiSuggestion, default: 0]
        let manualAtt = counts[.manualAttention, default: 0]
        let manualAdj = counts[.manualAdjusted, default: 0]
        let pendingTotal = aiPending + aiSuggestion + manualAtt
        let total = localCount + aiMatched + pendingTotal + manualAdj

        let scopePrefix: String = {
            if isRowViewActive, let sheet = currentSheet {
                let uCount = appState.coding.sheetUniqueRows[sheet.sheetName]?.count ?? 0
                return "\(sheet.sheetName) 表 · \(sheet.rows.count) 行（\(uCount) 唯一）"
            }
            if let sc = appState.coding.uniqueSheetScope {
                return "\(sc) 去重 · \(total) 条唯一原话"
            }
            return "全部工作表 · \(total) 条唯一原话"
        }()

        return HStack(spacing: 8) {
            statusCountButton(scopePrefix, active: appState.coding.triageFilter == .all) {
                appState.coding.triageFilter = .all
            }
            if localCount > 0 {
                statusDot()
                statusCountButton("本地确定 \(localCount)", active: appState.coding.triageFilter == .localConfirmed) {
                    appState.coding.triageFilter = .localConfirmed
                }
            }
            if aiMatched > 0 {
                statusDot()
                statusCountButton("AI 确定 \(aiMatched)", active: appState.coding.triageFilter == .aiMatchedOnly) {
                    appState.coding.triageFilter = .aiMatchedOnly
                }
            }
            #if INTERNAL_DGX
            if fastPassCountInScope > 0 {
                statusDot()
                statusCountButton("含快速初判 \(fastPassCountInScope)", active: appState.coding.triageFilter == .fastPass) {
                    appState.coding.triageFilter = .fastPass
                }
            }
            #endif
            if pendingTotal > 0 {
                statusDot()
                statusCountButton("待处理 \(pendingTotal)", active: appState.coding.triageFilter == .manualAttention, highlight: true) {
                    appState.coding.triageFilter = manualAtt > 0 ? .manualAttention : .aiSuggestionOnly
                }
            }
            if manualAdj > 0 {
                statusDot()
                statusCountButton("已人工确认 \(manualAdj)", active: appState.coding.triageFilter == .manualAdjusted) {
                    appState.coding.triageFilter = .manualAdjusted
                }
            }
            Spacer()
            if isRowViewActive, let sheet = currentSheet, visibleCount != sheet.rows.count {
                Text("当前显示 \(visibleCount) / \(sheet.rows.count) 行")
                    .font(AppPalette.codeFont(size: 11))
                    .foregroundStyle(palette.inkMuted)
            } else if !isRowViewActive && visibleCount != total {
                Text("当前显示 \(visibleCount) / \(total) 条")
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
                .foregroundStyle(active ? palette.textAccent : (highlight ? palette.semantic(.p1).fg : palette.inkMuted))
                .lineLimit(1)
        }
        .buttonStyle(.plain)
    }

    private var inlineBatchBar: some View {
        let count = appState.coding.snapshotIDs(.selected).count
        return HStack(spacing: 8) {
            Text("已选 \(count) 条")
                .font(AppPalette.compactFont(weight: .semibold))
                .foregroundStyle(palette.textAccentHover)
            Spacer()
            SecondaryActionButton(title: "批量质疑", icon: "exclamationmark.bubble", isEnabled: !isLocked) {
                openUniqueBatchSheet(state: .querySplit)
            }
            SecondaryActionButton(title: "批量忽略", icon: "nosign", isEnabled: !isLocked) {
                openUniqueBatchSheet(state: .rejected)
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
            if isReviewMode, let sheet = currentSheet,
               let rowNum = appState.coding.selectedOriginalRowBySheet[sheet.sheetName],
               let handle = sheet.rows.first(where: { $0.originalRowNumber == rowNum }),
               let sub = handle.submitted {
                reviewDetailContextCard(handle: handle, sub: sub)
            } else if let detail = appState.coding.activeRowDetail {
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

    private func reviewDetailContextCard(handle: SheetRowHandle, sub: AuditRow) -> some View {
        let canConfirm = !isLocked && sub.risk != .p0 && sub.risk != .p1 && sub.submittedLLT != nil && sub.llt?.code == sub.submittedLLT
        let proposedCode: UInt32? = handle.proposed?.llt.flatMap { $0.code != sub.submittedLLT ? $0.code : nil }
        return DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(sub.domain.chineseShortName)
                        .font(AppPalette.microFont(weight: .semibold))
                        .foregroundStyle(palette.textAccentHover)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(palette.primaryTint, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    Text("\(sub.id.sheet) 第 \(sub.id.row) 行")
                        .font(AppPalette.codeFont(size: 10.5))
                        .foregroundStyle(palette.inkMuted)
                    Spacer()
                    switch handle.reviewStatus {
                    case .resolved:
                        SeverityBadge(severity: .ok, text: "已签核")
                    case .query:
                        SeverityBadge(severity: .p1, text: "待质疑")
                    case .needsReview:
                        if sub.risk != .ok {
                            SeverityBadge(severity: sub.risk.severity, text: sub.risk.shortClinicalLabelZh)
                            if let diff = handle.candidateDifference {
                                SeverityBadge(severity: .p2, text: diff.rawValue)
                            }
                        } else {
                            SeverityBadge(severity: .p2, text: handle.candidateDifference?.rawValue ?? "建议复核")
                        }
                    case .consistent:
                        SeverityBadge(severity: .ok, text: "核查一致")
                    case nil:
                        EmptyView()
                    }
                }
                Text(sub.rawTerm.isEmpty ? "（无原话）" : sub.rawTerm)
                    .font(AppPalette.bodyFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(2)

                // Original vs proposed / effective comparison
                VStack(alignment: .leading, spacing: 4) {
                    let origCode = sub.submittedLLT.map(String.init) ?? "无"
                    let origName = handle.value(for: "submitted.lltName")
                    Text("原编码：LLT \(origCode)\(origName.isEmpty ? "" : " · \(origName)")")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkBody)
                    if let eff = handle.effective?.llt {
                        Text("复核签核：LLT \(String(eff.code)) · \(eff.primary)")
                            .font(AppPalette.compactFont(weight: .semibold))
                            .foregroundStyle(palette.semantic(.ok).fg)
                    } else if let prop = handle.proposed?.llt, prop.code != sub.submittedLLT {
                        Text("建议修订：LLT \(String(prop.code)) · \(prop.primary)")
                            .font(AppPalette.compactFont(weight: .semibold))
                            .foregroundStyle(palette.textAccentHover)
                    }
                }

                if !handle.findings.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(handle.findings.enumerated()), id: \.offset) { _, f in
                            Text("· \(f.reason)")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.semantic(f.risk.severity).fg)
                        }
                    }
                }

                HStack(spacing: 6) {
                    if let code = proposedCode {
                        PrimaryActionButton(title: "采纳建议 (\(String(code)))", icon: "checkmark", compact: true, isEnabled: !isLocked) {
                            guard let token = appState.coding.revisionToken else { return }
                            Task {
                                try? await appState.applyReview(ids: [sub.id], lltCode: code, note: "采纳建议编码", expected: token)
                            }
                        }
                    } else {
                        SecondaryActionButton(title: "确认原码", compact: true, isEnabled: canConfirm) {
                            guard let orig = sub.submittedLLT, let token = appState.coding.revisionToken else { return }
                            Task {
                                try? await appState.applyReview(ids: [sub.id], lltCode: orig, note: "确认原编码", expected: token)
                            }
                        }
                    }
                    SecondaryActionButton(title: "改码", compact: true, isEnabled: !isLocked) {
                        openReviewRecode(sub)
                    }
                    SecondaryActionButton(title: "质疑", compact: true, tint: palette.semantic(.p1).fg, isEnabled: !isLocked) {
                        guard let token = appState.coding.revisionToken else { return }
                        Task {
                            try? await appState.applyReview(ids: [sub.id], lltCode: nil, note: reviewQueryReplyDraft.isEmpty ? "请核查原编码" : reviewQueryReplyDraft, expected: token)
                        }
                    }
                }

                SecondaryActionButton(
                    title: appState.isAIConfigured ? "发起 AI 复核" : "AI 复核 · 需配置 AI",
                    icon: "sparkles",
                    compact: true,
                    tint: appState.isAIConfigured ? nil : palette.inkBody,
                    isEnabled: !isLocked && !sub.rawTerm.isEmpty
                ) {
                    if !appState.isAIConfigured {
                        appState.openAISettings()
                    } else if let termID = handle.termID {
                        triggerSingleAI(rowID: termID)
                    } else {
                        appState.showToast("当前审核行无关联原话术语，暂不支持单条 AI 复核", severity: .p2)
                    }
                }
                .accessibilityIdentifier("workbench.review.inspectorAIButton")

                if let qRec = activeQueryForSelectedRow {
                    Divider().overlay(palette.borderSubtle)
                    HStack(spacing: 6) {
                        TextField("", text: $reviewQueryReplyDraft, prompt: Text(""))
                            .textFieldStyle(.plain)
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkPrimary)
                            .highContrastPlaceholder("记录数据管理员回复…", isEmpty: reviewQueryReplyDraft.isEmpty, font: AppPalette.microFont())
                            .padding(.horizontal, 7)
                            .frame(height: 26)
                            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.75))
                        SecondaryActionButton(title: "登记回复", compact: true, isEnabled: !reviewQueryReplyDraft.trimmingCharacters(in: .whitespaces).isEmpty) {
                            let note = reviewQueryReplyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            Task {
                                do {
                                    try await appState.recordQueryReply(qRec, note: note)
                                    reviewQueryReplyDraft = ""
                                    appState.showToast("已记录质疑回复", severity: .ok)
                                } catch {
                                    appState.showToast(error.localizedDescription, severity: .p1)
                                }
                            }
                        }
                    }
                }
            }
            .padding(11)
        }
        .task(id: sub.id) {
            guard let session = appState.coding.session else {
                activeQueryForSelectedRow = nil
                return
            }
            let ledger: [StudyQueryRecord] = await session.queryLedger
            let targetSheet = sub.id.sheet
            let targetRow = sub.id.row
            let targetCol = sub.id.column
            activeQueryForSelectedRow = ledger.first { rec in
                rec.sheetName == targetSheet && rec.originalRowNumber == targetRow && rec.columnIndex == targetCol && rec.status != .resolved
            }
        }
    }

    private func codingDetailContextCard(_ detail: CodingRowDetail) -> some View {
        let row = detail.summary
        let item = detail.item
        let expandedOcc = appState.coding.expandedOccurrenceIDs.contains(row.id)

        return DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(row.domain.chineseShortName)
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
                            Text("把握度 \(Int((ai.confidence * 100).rounded()))%")
                                .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.textAccent)
                            Spacer()
                            Text("耗时 \(String(format: "%.1f", Double(ai.totalMS) / 1000.0)) 秒")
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
                        title: aiRequestingRowID == row.id
                            ? "辨析中…"
                            : (appState.isAIConfigured ? "AI 辅助辨析" : "AI 辅助辨析 · 需配置 AI"),
                        icon: "sparkles",
                        compact: true,
                        tint: appState.isAIConfigured ? nil : palette.inkBody,
                        isEnabled: !isLocked && aiRequestingRowID != row.id && row.sourceKind != .compound
                    ) {
                        triggerSingleAI(rowID: row.id)
                    }

                    SecondaryActionButton(title: "修改编码", icon: "pencil", compact: true, isEnabled: !isLocked) {
                        openRecodeFromUnique(rowID: row.id)
                    }

                    SecondaryActionButton(
                        title: appState.selectedProject != nil ? "存入项目决策" : "存入决策库",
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
                    openRecodeFromUnique(rowID: row.id)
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
        guard appState.isAIConfigured else {
            appState.openAISettings()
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
        guard appState.isAIConfigured else {
            appState.openAISettings()
            return
        }
        aiRequestingRowID = rowID
        Task {
            do {
                let delta = try await appState.requestAI(termID: rowID)
                await appState.coding.refreshTables()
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
                    await appState.coding.refreshTables()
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
                    await appState.coding.refreshTables()
                    await appState.loadCodingRowDetail(id: row.id, lltCode: ai.llt.code)
                }
            }
        }
    }

    private func openScopedRecode(sheetName: String, originalRowNumber: Int, termID: String, isException: Bool) {
        guard !isLocked, let session = appState.coding.session else { return }
        let ctx = appState.coding.makeRowScopeContext(
            termID: termID,
            sheetName: sheetName,
            originalRowNumber: originalRowNumber,
            isCurrentRowException: isException
        )
        guard let column = appState.coding.targetColumnIndex else { return }
        let key = OccurrenceKey(sheet:sheetName,column:column,row:originalRowNumber)
        Task {
            if let detail = try? await session.detail(id: termID, position:key) {
                await MainActor.run {
                    guard appState.coding.session === session, !isLocked else { return }
                    appState.coding.recodeTarget = RecodeTarget(
                        termID: detail.summary.id,
                        rawTerm: detail.summary.rawTerm,
                        codingType: detail.summary.domain,
                        decision: detail.item.decision,
                        suggestion: detail.item.suggestion,
                        preselectedLLT: detail.summary.llt.flatMap { appState.activeReader?.term(code:$0.code,level:.llt) }.flatMap { $0.current ? $0 : nil },
                        rowScopeContext: ctx
                    )
                }
            }
        }
    }

    private func openRecodeFromUnique(rowID: String) {
        guard !isLocked else { return }
        let ctx = appState.coding.makeUniqueScopeContext(termID: rowID)
        let scope = appState.coding.uniqueSheetScope
        guard let session = appState.coding.session else { return }
        Task {
            if let detail = try? await session.detail(id: rowID, sheetName:scope) {
                await MainActor.run {
                    guard appState.coding.session === session, !isLocked else { return }
                    appState.coding.recodeTarget = RecodeTarget(
                        termID: detail.summary.id,
                        rawTerm: detail.summary.rawTerm,
                        codingType: detail.summary.domain,
                        decision: detail.item.decision,
                        suggestion: detail.item.suggestion,
                        preselectedLLT: detail.summary.llt.flatMap { appState.activeReader?.term(code:$0.code,level:.llt) }.flatMap { $0.current ? $0 : nil },
                        rowScopeContext: ctx
                    )
                }
            }
        }
    }

    private func markRowScoped(sheetName: String, originalRowNumber: Int, termID: String, state: ReviewState, note: String, toast: String) {
        guard let token = appState.coding.revisionToken, let column = appState.coding.targetColumnIndex else { return }
        let key = OccurrenceKey(sheet:sheetName,column:column,row:originalRowNumber)
        Task {
            do {
                try await appState.applyRowBatch([.init(key:key,termID:termID)],input:.init(state:state,note:note),expected:token)
                appState.showToast(toast, severity: .ok)
            } catch {
                appState.showToast(error.localizedDescription, severity: .p1)
            }
        }
    }

    private func batchApplyRowDecisions(sheetName: String, targets: [(originalRowNumber: Int, termID: String?)], state: ReviewState, note: String, toast: String) {
        guard !isLocked, let token = appState.coding.revisionToken, let column = appState.coding.targetColumnIndex else { return }
        let positions = targets.map {
            RowDecisionTarget(key: .init(sheet:sheetName,column:column,row:$0.originalRowNumber),termID:$0.termID)
        }
        Task {
            do {
                let result = try await appState.applyRowBatch(positions,input:.init(state:state,note:note),expected:token)
                appState.coding.selectedOriginalRowsBySheet[sheetName] = []
                if result.skippedBlank > 0, let blankRow = targets.first(where: { $0.termID == nil })?.originalRowNumber {
                    appState.coding.lastBatchSkippedBlankInfo = (sheetName: sheetName, count: result.skippedBlank, firstRowNumber: blankRow)
                }
                appState.showToast("\(toast) \(result.changed) 行，跳过空原话 \(result.skippedBlank) 行", severity: .ok)
            } catch {
                appState.showToast(error.localizedDescription, severity: .p1)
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
        let revision = appState.coding.tableRevision
        let studyCode = appState.selectedProject?.studyCode
        Task {
            do {
                guard appState.coding.session === session, appState.coding.tableRevision == revision else { throw CodingError.superseded }
                guard case .saved = try await appState.saveCodingDecisionToStore(rowID: rowID) else { return }
                await MainActor.run {
                    guard appState.coding.session === session else { return }
                    let msg = studyCode.map { "已存入 \($0) 专属决策库" } ?? "已存入全局通用决策库"
                    appState.showToast(msg, severity: .ok)
                }
            } catch {
                await MainActor.run {
                    guard appState.coding.session === session else { return }
                    appState.showToast(error.localizedDescription, severity: .p0)
                }
            }
        }
    }

    private func saveDecisionToGlobalStore(rowID: String) {
        guard !isLocked, appState.coding.isVisible(rowID) else { return }
        Task {
            do {
                guard case .saved = try await appState.saveCodingDecisionToGlobalStore(rowID: rowID) else { return }
                appState.showToast("已存入全局通用决策库", severity: .ok)
            } catch {
                appState.showToast(error.localizedDescription, severity: .p0)
            }
        }
    }

    private func openReviewRecode(_ sub: AuditRow) {
        guard !isLocked, let token = appState.coding.revisionToken else { return }
        appState.coding.recodeTarget = RecodeTarget(
            termID: "\(sub.id.sheet):\(sub.id.row):\(sub.id.column)",
            rawTerm: sub.rawTerm,
            codingType: sub.domain,
            decision: nil,
            suggestion: nil,
            initialLLTCode: sub.llt?.code,
            titleOverride: "审核改码",
            onSaveOverride: { lltCode, _, note in
                do {
                    try await appState.applyReview(ids: [sub.id], lltCode: lltCode, note: note, expected: token)
                    appState.showToast("已修订为 LLT \(lltCode)", severity: .ok)
                    return true
                } catch {
                    appState.showToast(error.localizedDescription, severity: .p0)
                    return false
                }
            }
        )
    }

    private func exportWorkbenchReportCSV(queriesOnly: Bool) {
        let panel = NSSavePanel()
        let baseName = (appState.coding.sourceFilename as NSString).deletingPathExtension
        panel.nameFieldStringValue = queriesOnly ? "\(baseName)-质疑清单.csv" : "\(baseName)-审核报告.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let data = try await appState.workbenchCSV(queriesOnly: queriesOnly)
                try data.write(to: url, options: .atomic)
                appState.showToast(queriesOnly ? "已导出质疑清单" : "已导出审核报告", severity: .ok)
            } catch {
                appState.showToast(error.localizedDescription, severity: .p0)
            }
        }
    }

    // MARK: - Pure Clinical Excel Export Confirmation Sheet (CLIN-01 §3)
    private var clinicalExcelExportSheet: some View {
        Group {
            if let receipt = appState.coding.clinicalExcelExportReceipt {
                ExcelExportCompletionCard(
                    receipt: receipt,
                    onContinueReview: { appState.coding.showClinicalExcelExportSheet = false },
                    onImportNext: {
                        appState.coding.showClinicalExcelExportSheet = false
                        DispatchQueue.main.async { appState.importListingFile() }
                    }
                )
            } else {
                clinicalExcelExportConfigBody
            }
        }
        .padding(20)
        .frame(width: 560)
        .background(palette.canvas)
    }

    private var clinicalExcelExportConfigBody: some View {
        let sheets = appState.coding.sheetTables
        let totalRows = sheets.reduce(0) { $0 + $1.rows.count }
        let codedCount = sheets.reduce(0) { acc, s in
            acc + s.rows.filter { isReviewMode ? ($0.effective != nil) : ($0.coding?.status.exportable == true) }.count
        }
        let uncodedCount = totalRows - codedCount
        let isTextSource = ["csv", "tsv", "txt"].contains((appState.coding.sourceFilename as NSString).pathExtension.lowercased())

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(isReviewMode ? "导出审核结果 Excel (.xlsx)" : "导出纯临床编码 Excel (.xlsx)")
                    .font(AppPalette.titleFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") {
                    appState.coding.showClinicalExcelExportSheet = false
                }
            }

            DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("写入工作表")
                            .font(AppPalette.bodyFont(weight: .medium))
                            .foregroundStyle(palette.inkBody)
                        Spacer()
                        Text("\(sheets.count) 张 · 共 \(totalRows) 行（\(isReviewMode ? "已签核写入" : "已回填") \(codedCount) 行 / 留空 \(uncodedCount) 行）")
                            .font(AppPalette.codeFont(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                    }
                    Divider().overlay(palette.borderSubtle)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("追加纯临床编码列（统一追加至各编码表最右侧末列）")
                            .font(AppPalette.microFont(weight: .semibold))
                            .foregroundStyle(palette.inkMuted)
                        Text(isReviewMode
                             ? "复核后 LLT 编码 · 复核后 LLT 名称 · 复核后 PT 编码 · 复核后 PT 名称 · 复核后主 SOC 编码 · 复核后主 SOC 名称"
                             : "LLT 编码 · LLT 名称 · PT 编码 · PT 名称 · 主 SOC 编码 · 主 SOC 名称")
                            .font(AppPalette.compactFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                    }
                }
                .padding(14)
            }

            // Multi-target column selection per sheet if ambiguous (with ERR-01 red border focus)
            ScrollViewReader { proxy in
                VStack(spacing: 6) {
                    ForEach(sheets, id: \.sheetName) { sheet in
                        let opts = appState.coding.columnOverrides.filter { $0.sheetName == sheet.sheetName }
                        if opts.count > 1 {
                            let isMissingHighlight = missingTargetSheet == sheet.sheetName
                            HStack(spacing: 8) {
                                Text("「\(sheet.sheetName)」回填原话列")
                                    .font(AppPalette.compactFont(weight: .medium))
                                    .foregroundStyle(isMissingHighlight ? palette.semantic(.p0).fg : palette.inkPrimary)
                                Spacer()
                                let cur = appState.coding.targetColumns[sheet.sheetName]
                                let curTitle = cur.flatMap { idx in sheet.columns.first(where: { $0.index == idx })?.title } ?? "请选择…"
                                CleanDropdownButton {
                                    ForEach(opts, id: \.columnIndex) { opt in
                                        let title = sheet.columns.first(where: { $0.index == opt.columnIndex })?.title ?? "列 \(opt.columnIndex + 1)"
                                        Button {
                                            appState.coding.targetColumns[sheet.sheetName] = opt.columnIndex
                                            if missingTargetSheet == sheet.sheetName {
                                                missingTargetSheet = nil
                                                excelExportError = nil
                                            }
                                            Task { await appState.coding.refreshTables() }
                                        } label: {
                                            HStack {
                                                Text(title)
                                                if opt.columnIndex == cur { Image(systemName: "checkmark") }
                                            }
                                        }
                                    }
                                } label: {
                                    ToolbarDropdownLabel(title: curTitle, active: cur != nil)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                                                .strokeBorder(isMissingHighlight ? palette.semantic(.p0).fg : .clear, lineWidth: 1.5)
                                        )
                                }
                            }
                            .id("exportTarget:\(sheet.sheetName)")
                        }
                    }
                }
                .onChange(of: missingTargetSheet) { _, target in
                    if let target {
                        withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo("exportTarget:\(target)", anchor: .center) }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(isTextSource
                     ? "· 原文件为纯文本表格，将生成标准排版 Excel，保留全部原始列并在最右侧追加 6 列。"
                     : "· 基于原 Excel 副本写入，原样保留全部工作表、原码、字体、底色、边框、合并表头与公式，不改原件。")
                Text(isReviewMode
                     ? "· 审核态仅写入已签核且通过词典校验的结果，未确认、仅建议及质疑行留空。"
                     : "· 不包含任何把握度、匹配来源、评分或操作日志等非临床辅助列。")
                if uncodedCount > 0 {
                    Text("· 当前有 \(uncodedCount) 行待核查、待质疑或空原话，对应 6 格将留空供后续回填。")
                }
                Text("· 注意：源工作簿内的敏感列、隐藏表及原有列均随原件保留，输出文件未脱敏，请按临床数据安全要求妥善存放。")
                    .foregroundStyle(palette.semantic(.p2).fg)
            }
            .font(AppPalette.compactFont())
            .foregroundStyle(palette.inkBody)

            if let err = excelExportError {
                Text(err)
                    .font(AppPalette.compactFont(weight: .medium))
                    .foregroundStyle(palette.semantic(.p0).fg)
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.semantic(.p0).bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
            }

            HStack {
                Spacer()
                SecondaryActionButton(title: "取消", form: true) {
                    appState.coding.showClinicalExcelExportSheet = false
                }
                PrimaryActionButton(
                    title: isExportingExcel ? "导出并校验中…" : "选择保存位置并导出 (.xlsx)",
                    icon: "square.and.arrow.up",
                    form: true,
                    isEnabled: !isLocked && !isExportingExcel && appState.coding.hasOriginalWorkbookForExcel
                ) {
                    performClinicalExcelExport()
                }
                .accessibilityIdentifier("coding.excelExport.confirmButton")
            }
        }
    }

    private func performClinicalExcelExport() {
        let missingTarget = appState.coding.sheetTables.first { sheet in
            let opts = appState.coding.columnOverrides.filter { $0.sheetName == sheet.sheetName }
            return opts.count > 1 && appState.coding.targetColumns[sheet.sheetName] == nil
        }
        if let missingTarget {
            missingTargetSheet = missingTarget.sheetName
            excelExportError = "请先为「\(missingTarget.sheetName)」指定需要回填的原话列。"
            return
        }

        let panel = NSSavePanel()
        let baseName = (appState.coding.sourceFilename as NSString).deletingPathExtension
        let ver = appState.coding.boundDictionary?.version ?? ""
        let suffix = isReviewMode ? "已审核" : "已编码"
        panel.nameFieldStringValue = "\(baseName)-\(suffix)-MedDRA-\(ver).xlsx"
        panel.allowedContentTypes = [UTType(filenameExtension: "xlsx") ?? .data]
        panel.title = "导出纯临床编码 Excel（请使用新文件名）"
        panel.message = "系统不会覆盖已有文件，将在选定位置创建新工作簿副本。"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        if FileManager.default.fileExists(atPath: url.path) {
            excelExportError = "请选择一个尚不存在的新文件名，系统不会覆盖已有文件。"
            return
        }

        excelExportError = nil
        isExportingExcel = true
        Task {
            do {
                let receipt = try await appState.exportClinicalExcel(to: url)
                await MainActor.run {
                    isExportingExcel = false
                    appState.coding.clinicalExcelExportReceipt = receipt
                }
            } catch {
                await MainActor.run {
                    isExportingExcel = false
                    excelExportError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Secondary Export & Unique Batch Sheets
    private func openUniqueBatchSheet(state: ReviewState, termIDs: [String]? = nil) {
        let targetIDs: [String]
        if let termIDs {
            appState.coding.selectedRowIDs = Set(termIDs)
            targetIDs = termIDs
        } else {
            targetIDs = appState.coding.snapshotIDs(.selected)
        }
        guard !targetIDs.isEmpty else { return }
        let idSet = Set(targetIDs)
        let allowed = appState.coding.uniqueScopeSheets
        let matchedSheets = Set(appState.coding.effectiveRows.compactMap { eff -> String? in
            guard idSet.contains(eff.row.id), allowed.contains(eff.occurrence.sheet) else { return nil }
            return eff.occurrence.sheet
        })
        batchNoteState = state
        batchNoteText = ""
        batchOverwriteExceptions = false
        batchExpectedToken = appState.coding.revisionToken
        batchSelectedSheets = matchedSheets.isEmpty ? allowed : matchedSheets
        appState.coding.showBatchNoteSheet = true
    }

    private var batchNoteSheet: some View {
        let ids = appState.coding.snapshotIDs(.selected)
        let idSet = Set(ids)
        let isScopedUnique = appState.coding.showUniqueTerms && !appState.coding.effectiveRows.isEmpty
        let allowedSheets = appState.coding.uniqueScopeSheets
        let orderedCandidateSheets: [String] = appState.coding.sheetTables
            .map(\.sheetName)
            .filter { name in
                allowedSheets.contains(name) && appState.coding.effectiveRows.contains {
                    $0.occurrence.sheet == name && idSet.contains($0.row.id)
                }
            }
        let activeSheets: Set<String> = {
            if let locked = appState.coding.uniqueSheetScope { return [locked] }
            let picked = batchSelectedSheets.intersection(allowedSheets)
            return picked
        }()
        let matchingRows = appState.coding.effectiveRows.filter {
            idSet.contains($0.row.id) && activeSheets.contains($0.occurrence.sheet)
        }
        let affectedCount = matchingRows.count
        let existingExceptions = matchingRows.filter(\.isException).count
        let canConfirm = !isLocked && !ids.isEmpty && (!isScopedUnique || !activeSheets.isEmpty)

        return VStack(alignment: .leading, spacing: 14) {
            Text(isScopedUnique ? "去重批量操作（已选 \(ids.count) 条唯一原话）" : "批量标记（已选 \(ids.count) 条）")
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

            if isScopedUnique {
                DataReadingSurface(cornerRadius: AppPalette.radiusSM, subtle: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let lockedSheet = appState.coding.uniqueSheetScope {
                            Text("作用工作表：仅限「\(lockedSheet)」")
                                .font(AppPalette.compactFont(weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                        } else if orderedCandidateSheets.count > 1 {
                            Text("选择受影响工作表（默认勾选全部命中表）：")
                                .font(AppPalette.microFont(weight: .semibold))
                                .foregroundStyle(palette.inkBody)
                            ForEach(orderedCandidateSheets, id: \.self) { sheetName in
                                let sRows = appState.coding.effectiveRows.filter {
                                    $0.occurrence.sheet == sheetName && idSet.contains($0.row.id)
                                }
                                let sExc = sRows.filter(\.isException).count
                                Toggle(isOn: Binding(
                                    get: { batchSelectedSheets.contains(sheetName) },
                                    set: { on in
                                        if on { batchSelectedSheets.insert(sheetName) } else { batchSelectedSheets.remove(sheetName) }
                                    }
                                )) {
                                    Text("\(sheetName) · \(sRows.count) 行\(sExc > 0 ? "（含 \(sExc) 条单行特例）" : "")")
                                        .font(AppPalette.compactFont())
                                        .foregroundStyle(palette.inkPrimary)
                                }
                                .toggleStyle(.checkbox)
                            }
                        } else if let soleSheet = orderedCandidateSheets.first {
                            Text("作用工作表：「\(soleSheet)」")
                                .font(AppPalette.compactFont(weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                        }

                        if existingExceptions > 0 {
                            Text("当前范围内含 \(existingExceptions) 条单行特例；默认保留特例，仅更新其余 \(max(0, affectedCount - existingExceptions)) 行。")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                            Toggle("连同已有单行特例一并覆盖", isOn: $batchOverwriteExceptions)
                                .toggleStyle(.checkbox)
                                .font(AppPalette.microFont(weight: .medium))
                                .foregroundStyle(palette.inkBody)
                        } else {
                            Text("将更新所选工作表内共 \(affectedCount) 行（当前无单行特例）。")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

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
                PrimaryActionButton(title: "确认应用", form: true, isEnabled: canConfirm) {
                    let trimmed = batchNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalNote = (batchNoteState == .querySplit && trimmed.isEmpty) ? "待核查或拆分" : trimmed
                    let st = batchNoteState
                    let sheets = activeSheets
                    let overwrite = batchOverwriteExceptions
                    let expected = batchExpectedToken
                    appState.coding.showBatchNoteSheet = false
                    Task {
                        if isScopedUnique {
                            do {
                                let result = try await appState.applyUniqueDecision(
                                    ids: Set(ids),
                                    sheets: sheets,
                                    overwriteExistingExceptions: overwrite,
                                    input: DecisionInput(state: st, note: finalNote),
                                    expected: expected
                                )
                                appState.coding.selectedRowIDs.removeAll()
                                let suffix = result.preservedExceptions > 0 ? "，保留 \(result.preservedExceptions) 条特例" : ""
                                appState.showToast("已更新 \(result.changed) 行\(suffix)", severity: .ok)
                            } catch {
                                appState.coding.diagnosticBanner = (title: "批量操作失败（整批未变更）", detail: error.localizedDescription, severity: .p1)
                                appState.showToast(error.localizedDescription, severity: .p0)
                            }
                        } else {
                            await appState.applyBatchDecisionToSelected(state: st, note: finalNote)
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 500)
        .background(palette.canvas)
    }

    private var exportSummarySheet: some View {
        Group {
            if let receipt = exportReceipt {
                ExportCompletionCard(
                    receipt: receipt,
                    isPartialScope: exportWasPartial,
                    onContinueReview: { appState.coding.showExportSummarySheet = false },
                    onImportNext: {
                        appState.coding.showExportSummarySheet = false
                        DispatchQueue.main.async { appState.importListingFile() }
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
        let filteredCount = appState.coding.exportPlan(.filtered).rows.count
        let selectedCount = appState.coding.exportPlan(.selected).rows.count
        let domainCount = appState.coding.exportPlan(.domain).rows.count
        let allCount = appState.coding.exportPlan(.all).rows.count

        var rangeItems: [SegmentedItem<CodingState.ResultRange>] = [
            SegmentedItem(value: .filtered, title: "当前筛选", count: filteredCount),
            SegmentedItem(value: .selected, title: "选中项", count: selectedCount)
        ]
        if let activeDomain = appState.coding.codingTypeFilter {
            rangeItems.append(SegmentedItem(value: .domain, title: "\(activeDomain.chineseShortName)全部", count: domainCount))
        }
        rangeItems.append(SegmentedItem(value: .all, title: "全部分类", count: allCount))

        let effectiveRange: CodingState.ResultRange = (exportRange == .domain && appState.coding.codingTypeFilter == nil) ? .filtered : exportRange
        let plan = appState.coding.exportPlan(effectiveRange)
        let targetRows = plan.rows.map(\.row)
        let exportable = targetRows.filter { $0.status.exportable }.count
        let exceptions = targetRows.filter { $0.status == .attention || $0.status == .query }.count
        let ignored = targetRows.filter { $0.status == .ignored }.count

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("导出结构化清单 (.csv)")
                    .font(AppPalette.titleFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") {
                    appState.coding.showExportSummarySheet = false
                }
            }

            RefinedSegmentedControl(items: rangeItems, selection: $exportRange)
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

            HStack(spacing: 8) {
                SecondaryActionButton(title: "仅导出正式 CSV", form: true, isEnabled: !targetRows.isEmpty && exportable > 0 && !isLocked) {
                    appState.exportCodedCSV(range: effectiveRange, frozen: plan.scope)
                }
                SecondaryActionButton(title: "仅导出异常 CSV", form: true, isEnabled: !targetRows.isEmpty && !isLocked) {
                    appState.exportExceptionsCSV(range: effectiveRange, frozen: plan.scope)
                }
                Spacer()
                PrimaryActionButton(title: "导出清单包", icon: "folder.badge.plus", form: true, isEnabled: !targetRows.isEmpty && !isLocked) {
                    exportCodingBundleWithCompletion(scope: plan.scope, fullExport: effectiveRange == .all)
                }
            }
        }
    }

    private func exportCodingBundleWithCompletion(scope: CodingScope, fullExport: Bool) {
        guard let session = appState.coding.session else { return }
        let panel = NSSavePanel()
        let baseName = (appState.coding.sourceFilename as NSString).deletingPathExtension
        let ver = appState.coding.boundDictionary?.version ?? ""
        panel.nameFieldStringValue = "\(baseName)-MedDRA-\(ver)-导出包"
        panel.title = "选择导出目录"
        panel.message = "将在指定位置创建新文件夹，包含编码清单、异常清单、已忽略清单与随附清单索引说明，不会覆盖已有目录。"
        panel.prompt = "导出包"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            do {
                if fullExport {
                    guard case .positions(_,let expected?) = scope else { throw CodingError.superseded }
                    let receipt = try await appState.exportAndContinue(kind: .coding, to: url, expectedCodingRevision:expected)
                    await MainActor.run {
                        appState.dismissToast()
                        appState.lastAIBatch = nil
                        exportWasPartial = false
                        exportReceipt = receipt
                    }
                } else {
                    let bundle = try await session.exportBundle(to: url, scope: scope)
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
