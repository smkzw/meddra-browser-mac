import MedDRACore
import SwiftUI

struct CodingWorkspaceView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @State private var inspectorDragStart: Double?
    @State private var batchNoteText: String = ""
    @State private var batchNoteState: ReviewState = .querySplit

    var body: some View {
        GeometryReader { outerGeo in
            let maxInspWidth = min(480.0, max(300.0, Double(outerGeo.size.width) - 660.0))
            let effectiveInspWidth = min(max(300.0, appState.codingInspectorWidth), maxInspWidth)

            HStack(spacing: 0) {
                VStack(spacing: 10) {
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

                    if let summary = appState.coding.summary {
                        activeSessionView(summary)
                    } else {
                        emptyDropZoneView
                    }
                }
                .padding(.leading, AppPalette.outerPadding)
                .padding(.trailing, appState.coding.showEmbeddedInspector ? 0 : AppPalette.outerPadding)
                .padding(.vertical, AppPalette.outerPadding)
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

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
                            withAnimation(.easeOut(duration: 0.16)) { appState.codingInspectorWidth = min(360, maxInspWidth) }
                            appState.savePreferences()
                        }
                    )
                    .padding(.vertical, AppPalette.outerPadding)

                    TermInspectorView(
                        appState: appState,
                        showCloseButton: true,
                        onClose: {
                            withAnimation(.easeOut(duration: 0.16)) {
                                appState.coding.showEmbeddedInspector = false
                            }
                            if appState.coding.inspectorIsExplicitCandidate {
                                appState.coding.inspectorIsExplicitCandidate = false
                                appState.coding.inspectorOwnerTermID = nil
                            }
                        }
                    )
                    .frame(width: effectiveInspWidth)
                    .padding(.trailing, AppPalette.outerPadding)
                    .padding(.vertical, AppPalette.outerPadding)
                    .accessibilityIdentifier("coding.embeddedInspector")
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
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
        .sheet(isPresented: $appState.coding.showBatchAcceptSheet) {
            batchAcceptConfirmSheet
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
        .sheet(isPresented: $appState.coding.showExportSummarySheet) {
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
    }

    // MARK: - Empty Drop Zone (Single Primary CTA)
    private var emptyDropZoneView: some View {
        VStack {
            Spacer()
            GlassSurface(.card, cornerRadius: AppPalette.radiusLG, shadowEnabled: true) {
                VStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: AppPalette.radiusLG, style: .continuous)
                            .fill(palette.primaryTint)
                            .frame(width: 60, height: 60)
                        Image(systemName: "tablecells.badge.ellipsis")
                            .font(.system(size: 26, weight: .medium))
                            .foregroundStyle(palette.primary)
                    }

                    VStack(spacing: 6) {
                        Text("Data Listing 批量编码审阅工作台")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("拖入或选择 .xlsx / .xlsm / .csv / .tsv 文件，或恢复受控 .meddra-draft.json 草稿包")
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkMuted)
                    }

                    HStack(spacing: 10) {
                        SeverityBadge(severity: .ok, text: "隐私列自动屏蔽", icon: "lock.shield.fill")
                        SeverityBadge(severity: .p3, text: "原子双 CSV 导出包", icon: "square.and.arrow.up")
                        SeverityBadge(severity: .p2, text: "复合事件防呆", icon: "person.badge.shield.checkmark.fill")
                    }

                    if appState.coding.isImporting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在安全只读解析表格结构…")
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkBody)
                        }
                        .padding(.top, 4)
                    } else {
                        HStack(spacing: 10) {
                            PrimaryActionButton(title: "导入 Data Listing", icon: "square.and.arrow.down") {
                                appState.importListingFile()
                            }
                            SecondaryActionButton(title: "载入审阅草稿", icon: "doc.badge.clock") {
                                appState.openDraftPack()
                            }
                        }
                        .padding(.top, 4)
                    }

                    Text("仅在内存中保留当前审阅会话，不自动写入受试者数据；支持最多 256 个工作表两阶段按需校验与公式中和导出。")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkTertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 490)
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 32)
                .frame(width: 580)
            }
            Spacer()
        }
    }

    // MARK: - Active Batch Review Workbench
    private func activeSessionView(_ summary: CodingSummary) -> some View {
        let isLocked: Bool = {
            if case .versionLocked = appState.coding.sessionStatus { return true }
            return false
        }()
        let canExportPrimary = appState.coding.hasExportableCodedRows && !isLocked
        let boundVersion = appState.coding.boundDictionary?.version ?? ""

        return VStack(spacing: 10) {
            if case .versionLocked(let reason) = appState.coding.sessionStatus {
                let p0 = palette.semantic(.p0)
                HStack(spacing: 10) {
                    SeverityBadge(severity: .p0, text: "会话已锁版", icon: "lock.fill")
                    Text(reason.messageZh)
                        .font(AppPalette.compactFont(weight: .semibold))
                        .foregroundStyle(p0.fg)
                    Spacer()
                    SecondaryActionButton(
                        title: "切回 MedDRA \(boundVersion)",
                        icon: "arrow.uturn.backward",
                        compact: true,
                        tint: p0.fg
                    ) {
                        appState.switchBackToVersion(boundVersion)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(p0.bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                        .strokeBorder(p0.border, lineWidth: 1)
                )
            }

            // Header Control Card with 3pt stacked progress bar & narrow-window ViewThatFits
            GlassSurface(.thin, cornerRadius: AppPalette.radiusLG, shadowEnabled: false) {
                VStack(alignment: .leading, spacing: 9) {
                    stackedProgressBar(summary: summary)

                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 7) {
                                Image(systemName: "doc.text.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.primary)
                                Text(appState.coding.sourceFilename)
                                    .font(AppPalette.sectionFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .layoutPriority(1)
                                SeverityBadge(severity: isLocked ? .p0 : .p3, text: "v\(boundVersion)")
                                if appState.coding.hasUnsavedHumanEdits {
                                    SeverityBadge(severity: .p2, text: "未保存")
                                }
                            }
                            ViewThatFits(in: .horizontal) {
                                Text("\(summary.totalTerms) 唯一术语 · \(summary.occurrenceCount) 处出现 · A 接受 / E 改码 / R 拒绝 / U 重置 / O 位置 / D 内嵌详情")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                                    .lineLimit(1)
                                Text("\(summary.totalTerms) 唯一术语 · \(summary.occurrenceCount) 处出现 · A/E/R/U/O/D 快捷键")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                                    .lineLimit(1)
                            }
                        }
                        .layoutPriority(1)

                        Spacer(minLength: 4)

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                if appState.coding.lastListingURL != nil {
                                    SecondaryActionButton(title: "列映射", icon: "slider.horizontal.3", compact: true) {
                                        Task { await appState.reopenColumnMapperFromFile() }
                                    }
                                }
                                baselineImportButton(isLocked: isLocked, compactTitle: false)
                                suggestButton(canExportPrimary: canExportPrimary, isLocked: isLocked)
                                SecondaryActionButton(
                                    title: "批量精确 (\(summary.eligibleExact))",
                                    icon: "checkmark.seal",
                                    compact: true
                                ) {
                                    appState.coding.showBatchAcceptSheet = true
                                }
                                .disabled(isLocked || summary.eligibleExact == 0)
                                SecondaryActionButton(title: "保存草稿", icon: "square.and.arrow.down.on.square", compact: true) {
                                    appState.saveDraftPack()
                                }
                                moreActionsMenu(summary: summary, isLocked: isLocked, tier: .full)
                                exportButton(summary: summary, canExportPrimary: canExportPrimary, isLocked: isLocked)
                            }
                            HStack(spacing: 6) {
                                baselineImportButton(isLocked: isLocked, compactTitle: true)
                                suggestButton(canExportPrimary: canExportPrimary, isLocked: isLocked)
                                moreActionsMenu(summary: summary, isLocked: isLocked, tier: .medium)
                                exportButton(summary: summary, canExportPrimary: canExportPrimary, isLocked: isLocked, compactTitle: true)
                            }
                            HStack(spacing: 6) {
                                suggestButton(canExportPrimary: canExportPrimary, isLocked: isLocked)
                                moreActionsMenu(summary: summary, isLocked: isLocked, tier: .compact)
                                exportButton(summary: summary, canExportPrimary: canExportPrimary, isLocked: isLocked, compactTitle: true)
                            }
                        }
                    }

                    if appState.coding.isSuggesting, let prog = appState.coding.suggestionProgress {
                        HStack(spacing: 10) {
                            ProgressView(value: prog.total > 0 ? Double(prog.completed) / Double(prog.total) : 0)
                                .progressViewStyle(.linear)
                                .tint(palette.primary)
                            Text("正在生成建议 \(prog.completed) / \(prog.total)")
                                .font(AppPalette.codeFont(size: 11))
                                .foregroundStyle(palette.inkBody)
                                .fixedSize(horizontal: true, vertical: false)
                            GhostActionButton("取消", tint: palette.semantic(.p1).fg) {
                                appState.coding.cancelSuggestion()
                            }
                        }
                    }

                    // Multi-dimensional filter bar (wraps cleanly to 2 lines in narrow windows)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            statusFilterCapsules(summary: summary)
                            Spacer(minLength: 6)
                            extraFilterControls
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                statusFilterCapsules(summary: summary)
                            }
                            HStack(spacing: 6) {
                                extraFilterControls
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
                .padding(12)
            }

            if let diffSummary = appState.coding.diffSummary {
                CodingBaselineSummaryBar(
                    appState: appState,
                    diffSummary: diffSummary,
                    boundVersion: boundVersion,
                    isLocked: isLocked
                )
            } else if !appState.coding.baselineDismissed && appState.coding.inheritedDecisionCount > 0 {
                CodingDraftInheritedNoticeBar(appState: appState)
            }

            // Pure Opaque High-Density Coding Review Table
            DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
                VStack(spacing: 0) {
                    GeometryReader { tableGeo in
                        let isCompact = tableGeo.size.width < 880
                        let minContentWidth = isCompact ? tableGeo.size.width : tableContentMinWidth
                        let effectiveWidth = max(tableGeo.size.width, minContentWidth)
                        ScrollView(.horizontal, showsIndicators: !isCompact && effectiveWidth > tableGeo.size.width) {
                            VStack(spacing: 0) {
                                tableHeaderRow(compact: isCompact)
                                Divider().overlay(palette.borderSubtle)

                                let rows = appState.coding.pagedRows
                                if appState.coding.isLoadingPage && rows.isEmpty {
                                    SkeletonRowsPlaceholder(rowCount: 8, compact: isCompact)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                                } else if rows.isEmpty {
                                    VStack(spacing: 6) {
                                        Spacer()
                                        Text("当前筛选条件下没有待编码记录")
                                            .font(AppPalette.bodyFont())
                                            .foregroundStyle(palette.inkMuted)
                                        Spacer()
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                } else {
                                    ScrollViewReader { proxy in
                                        ScrollView {
                                            LazyVStack(spacing: 0) {
                                                ForEach(Array(rows.enumerated()), id: \.element.id) { idx, model in
                                                    CodingRowView(
                                                        appState: appState,
                                                        model: model,
                                                        zebra: idx % 2 == 1,
                                                        isLocked: isLocked,
                                                        compact: isCompact
                                                    )
                                                    .id("coding:\(model.id)")
                                                    if idx < rows.count - 1 {
                                                        Divider().overlay(palette.borderSubtle)
                                                    }
                                                }
                                            }
                                            .padding(.bottom, 12)
                                        }
                                        .onChange(of: appState.coding.scrollRequest) { _, req in
                                            guard let req else { return }
                                            withAnimation(.easeOut(duration: 0.16)) {
                                                proxy.scrollTo(req.targetID, anchor: .center)
                                            }
                                        }
                                    }
                                }
                            }
                            .frame(width: effectiveWidth, height: tableGeo.size.height)
                        }
                    }

                    // Inline batch action bar above footer (never covers table rows!)
                    if appState.coding.selectedRowIDs.count >= 2 {
                        Divider().overlay(palette.borderSubtle)
                        inlineBatchBar(isLocked: isLocked)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    Divider().overlay(palette.borderSubtle)
                    tableFooterPagination
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.18), value: appState.coding.selectedRowIDs.count >= 2)
    }

    @ViewBuilder
    private func suggestButton(canExportPrimary: Bool, isLocked: Bool) -> some View {
        if canExportPrimary {
            SecondaryActionButton(title: appState.coding.isSuggesting ? "生成中…" : "生成建议", icon: "sparkles", compact: true) {
                Task { await appState.runBatchSuggestions() }
            }
            .disabled(isLocked || appState.coding.isSuggesting)
        } else {
            PrimaryActionButton(title: appState.coding.isSuggesting ? "生成中…" : "生成建议", icon: "sparkles", compact: true) {
                Task { await appState.runBatchSuggestions() }
            }
            .disabled(isLocked || appState.coding.isSuggesting)
        }
    }

    @ViewBuilder
    private func exportButton(summary: CodingSummary, canExportPrimary: Bool, isLocked: Bool, compactTitle: Bool = false) -> some View {
        if canExportPrimary {
            PrimaryActionButton(
                title: compactTitle ? "导出 (\(summary.accepted + summary.modified))" : "导出核对 (\(summary.accepted + summary.modified))",
                icon: "square.and.arrow.up",
                compact: true
            ) {
                appState.coding.showExportSummarySheet = true
            }
        } else {
            SecondaryActionButton(title: compactTitle ? "导出" : "导出核对", icon: "square.and.arrow.up", compact: true) {
                appState.coding.showExportSummarySheet = true
            }
            .disabled(isLocked)
        }
    }

    private enum MoreMenuTier {
        case full, medium, compact
    }

    private func baselineImportButton(isLocked: Bool, compactTitle: Bool) -> some View {
        let busy = appState.coding.isComparingBaseline
        let disabled = isLocked || appState.coding.isBaselineBusy
        let hasBaseline = appState.coding.diffSummary != nil
        let title: String = {
            if busy { return "比对中…" }
            if compactTitle { return hasBaseline ? "更换基线" : "导入基线" }
            return hasBaseline ? "更换基线" : "导入上轮基线"
        }()
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
        return Button {
            appState.chooseBaselineFile()
        } label: {
            HStack(spacing: 4.5) {
                if busy {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 11, weight: .medium))
                }
                Text(title)
                    .font(AppPalette.compactFont(weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(palette.inkPrimary.opacity(disabled ? 0.42 : 1.0))
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(palette.dataSurface, in: shape)
            .overlay(shape.strokeBorder(disabled ? palette.borderSubtle : palette.borderStrong, lineWidth: 0.85))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help("选择上一轮正式编码 CSV 或受控草稿，执行切库比对")
        .accessibilityIdentifier("coding.importBaseline")
    }

    private func moreActionsMenu(summary: CodingSummary, isLocked: Bool, tier: MoreMenuTier) -> some View {
        CleanDropdownButton {
            if tier != .full {
                if appState.coding.lastListingURL != nil {
                    Button("重配列映射…") { Task { await appState.reopenColumnMapperFromFile() } }
                }
                if tier == .compact {
                    Button(appState.coding.diffSummary == nil ? "导入上轮基线（切库比对）…" : "更换上轮基线（切库比对）…") {
                        appState.chooseBaselineFile()
                    }
                    .disabled(isLocked || appState.coding.isBaselineBusy)
                }
                Button("批量精确接受 (\(summary.eligibleExact))") {
                    appState.coding.showBatchAcceptSheet = true
                }
                .disabled(isLocked || summary.eligibleExact == 0)
                Button("保存草稿包…") { appState.saveDraftPack() }
                Divider()
            }
            Button(appState.coding.diffSummary == nil ? "导入上轮基线（切库比对）…" : "更换上轮基线（切库比对）…") {
                appState.chooseBaselineFile()
            }
            .disabled(isLocked || appState.coding.isBaselineBusy)
            if appState.coding.diffSummary != nil {
                Button("清除当前基线视图") {
                    appState.clearBaselineComparison()
                }
                .disabled(appState.coding.isBaselineBusy)
            }
            Divider()
            Button("载入审阅草稿包…") { appState.openDraftPack() }
            Button("打开导出核对弹窗…") { appState.coding.showExportSummarySheet = true }
                .disabled(isLocked)
            Button("导出异常与拆分 CSV…") { appState.exportExceptionsCSV() }
                .disabled(isLocked)
            Divider()
            Button("重新导入 Data Listing…") { appState.importListingFile() }
        } label: {
            HStack(spacing: 4) {
                Text("更多")
                    .font(AppPalette.compactFont(weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9))
            }
            .foregroundStyle(palette.inkPrimary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                    .strokeBorder(palette.borderStrong, lineWidth: 0.85)
            )
        }
        .accessibilityIdentifier("coding.moreMenu")
    }

    private func statusFilterCapsules(summary: CodingSummary) -> some View {
        HStack(spacing: 6) {
            filterCapsule(.all, count: summary.totalTerms, severity: nil)
            filterCapsule(.pending, count: summary.pending, severity: .p3)
            filterCapsule(.accepted, count: summary.accepted, severity: .ok)
            filterCapsule(.modified, count: summary.modified, severity: .p3)
            filterCapsule(.rejected, count: summary.rejected, severity: .p1)
            filterCapsule(.querySplit, count: summary.querySplit, severity: .p0)
            filterCapsule(.warningsOrCompound, count: summary.withWarnings, severity: .p2)
        }
    }

    private var extraFilterControls: some View {
        HStack(spacing: 6) {
            compactDropdown(
                label: appState.coding.codingTypeFilter.map { $0.shortBadge } ?? "类型"
            ) {
                Button("全部类型") {
                    appState.coding.codingTypeFilter = nil
                    Task { await appState.coding.loadCurrentPage(language: appState.language) }
                }
                Divider()
                ForEach(CodingType.allCases, id: \.self) { t in
                    Button(t.labelZh) {
                        appState.coding.codingTypeFilter = t
                        appState.coding.currentPage = 0
                        Task { await appState.coding.loadCurrentPage(language: appState.language) }
                    }
                }
            }

            compactDropdown(
                label: appState.coding.riskFilter == .all ? "风险" : appState.coding.riskFilter.labelZh
            ) {
                ForEach(CodingRiskFilter.allCases) { rf in
                    Button(rf.labelZh) {
                        appState.coding.riskFilter = rf
                        appState.coding.currentPage = 0
                        Task { await appState.coding.loadCurrentPage(language: appState.language) }
                    }
                }
            }

            if !appState.coding.availableSOCCodes.isEmpty {
                compactDropdown(
                    label: appState.coding.socFilter.map { code in
                        let soc = appState.activeReader?.term(code: code, level: .soc)
                        return MedDRASOCShortNames.shortName(
                            code: code,
                            zh: soc?.zh ?? "",
                            en: soc?.en ?? "",
                            language: appState.language
                        )
                    } ?? "SOC"
                ) {
                    Button("全部主 SOC") {
                        appState.coding.socFilter = nil
                        Task { await appState.coding.loadCurrentPage(language: appState.language) }
                    }
                    Divider()
                    ForEach(appState.coding.availableSOCCodes, id: \.self) { code in
                        if let soc = appState.activeReader?.term(code: code, level: .soc) {
                            Button("\(soc.displayPrimary(language: appState.language)) (\(String(code)))") {
                                appState.coding.socFilter = code
                                appState.coding.currentPage = 0
                                Task { await appState.coding.loadCurrentPage(language: appState.language) }
                            }
                        }
                    }
                }
            }

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.inkMuted)
                TextField("筛选原词/代码…", text: $appState.coding.tableSearch)
                    .textFieldStyle(.plain)
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkPrimary)
                    .onChange(of: appState.coding.tableSearch) { _, _ in
                        appState.coding.currentPage = 0
                        Task { await appState.coding.loadCurrentPage(language: appState.language) }
                    }
                if !appState.coding.tableSearch.isEmpty {
                    GhostActionButton(icon: "xmark.circle.fill", tint: palette.inkMuted) {
                        appState.coding.tableSearch = ""
                    }
                }
            }
            .padding(.horizontal, 7)
            .frame(width: 146, height: 24)
            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                    .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
            )

            if appState.coding.activeExtraFilterCount > 0 {
                GhostActionButton("清空(\(appState.coding.activeExtraFilterCount))", tint: palette.primary) {
                    appState.coding.clearExtraFilters()
                    Task { await appState.coding.loadCurrentPage(language: appState.language) }
                }
            }
        }
    }

    private var tableContentMinWidth: CGFloat {
        let w = appState.coding.columnWidths
        return CGFloat(24 + 22 + w.status + w.verbatim + w.type + w.llt + w.reason + w.actions + 48)
    }

    private func stackedProgressBar(summary: CodingSummary) -> some View {
        let total = max(1, summary.totalTerms)
        let segments: [(Int, Color)] = [
            (summary.accepted, palette.semantic(.ok).fg),
            (summary.modified, palette.primary),
            (summary.querySplit, palette.semantic(.p0).fg),
            (summary.rejected, palette.semantic(.p1).fg),
            (summary.pending, palette.borderStrong.opacity(0.65))
        ]
        return GeometryReader { geo in
            HStack(spacing: 1) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    if seg.0 > 0 {
                        Rectangle()
                            .fill(seg.1)
                            .frame(width: max(2, geo.size.width * CGFloat(seg.0) / CGFloat(total)))
                    }
                }
            }
        }
        .frame(height: 3)
        .clipShape(Capsule())
        .help("已接受 \(summary.accepted) · 已改码 \(summary.modified) · 待质疑 \(summary.querySplit) · 已拒绝 \(summary.rejected) · 待审 \(summary.pending)")
    }

    private func compactDropdown<Content: View>(label: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        CleanDropdownButton(content: content) {
            HStack(spacing: 3) {
                Text(label)
                    .font(AppPalette.microFont(weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8))
            }
            .foregroundStyle(palette.inkBody)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                    .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
            )
        }
    }

    private func tableHeaderRow(compact: Bool) -> some View {
        let w = appState.coding.columnWidths
        let allOnPage = !appState.coding.pagedRows.isEmpty && appState.coding.pagedRows.allSatisfy { appState.coding.selectedRowIDs.contains($0.id) }
        return HStack(spacing: compact ? 6 : 8) {
            Button {
                appState.coding.toggleSelectAllOnPage()
            } label: {
                Image(systemName: allOnPage ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundStyle(allOnPage ? palette.primary : palette.inkTertiary)
            }
            .buttonStyle(.plain)
            .frame(width: 22, alignment: .center)
            .help("全选 / 取消全选当前页")

            sortableHeader("状态", column: .state, width: compact ? 70 : w.status)
                .overlay(alignment: .trailing) {
                    if !compact {
                        columnResizeDivider(\.status, min: 80, max: 150)
                            .offset(x: 4)
                    }
                }
            sortableHeader("原始表述 / 位置", column: .rawTerm, width: nil, minWidth: compact ? 110 : w.verbatim)
                .overlay(alignment: .trailing) {
                    if !compact {
                        columnResizeDivider(\.verbatim, min: 150, max: 420)
                            .offset(x: 4)
                    }
                }
            if !compact {
                sortableHeader("类型", column: .codingType, width: w.type, alignment: .center)
                    .overlay(alignment: .trailing) {
                        columnResizeDivider(\.type, min: 44, max: 90)
                            .offset(x: 4)
                    }
                sortableHeader("选定 / 建议 LLT · 父 PT · 主 SOC", column: .primarySOC, width: nil, minWidth: w.llt)
                    .overlay(alignment: .trailing) {
                        columnResizeDivider(\.llt, min: 220, max: 520)
                            .offset(x: 4)
                    }
                sortableHeader("匹配依据 / 分值", column: .score, width: nil, minWidth: w.reason)
                Text("操作").frame(width: w.actions, alignment: .trailing)
            } else {
                sortableHeader("建议 / 依据", column: .primarySOC, width: nil, minWidth: 160)
                Text("操作").frame(width: 118, alignment: .trailing)
            }
        }
        .font(AppPalette.compactFont(weight: .semibold))
        .foregroundStyle(palette.inkMuted)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.dataSubtle)
    }

    @State private var columnDragStart: Double?

    private func columnResizeDivider(_ keyPath: WritableKeyPath<CodingColumnWidths, Double>, min minW: Double, max maxW: Double) -> some View {
        ColumnResizeDividerView(
            onDrag: { translation in
                if columnDragStart == nil {
                    columnDragStart = appState.coding.columnWidths[keyPath: keyPath]
                }
                if let start = columnDragStart {
                    appState.coding.columnWidths[keyPath: keyPath] = Swift.min(Swift.max(minW, start + Double(translation)), maxW)
                }
            },
            onEnd: {
                columnDragStart = nil
                appState.savePreferences()
            }
        )
    }

    private func sortableHeader(_ title: String, column: CodingSortColumn, width: CGFloat?, minWidth: CGFloat? = nil, alignment: Alignment = .leading) -> some View {
        let active = appState.coding.sortColumn == column
        return Button {
            appState.coding.toggleSort(column: column)
            Task { await appState.coding.loadCurrentPage(language: appState.language) }
        } label: {
            HStack(spacing: 3) {
                Text(title).lineLimit(1)
                if active {
                    Image(systemName: appState.coding.sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(palette.primary)
                }
            }
            .foregroundStyle(active ? palette.primary : palette.inkMuted)
            .frame(minWidth: minWidth, maxWidth: width ?? .infinity, alignment: alignment)
        }
        .buttonStyle(.plain)
    }

    private var tableFooterPagination: some View {
        let total = appState.coding.totalFilteredRows
        let size = appState.coding.pageSize
        let start = total == 0 ? 0 : appState.coding.currentPage * size + 1
        let end = min(total, (appState.coding.currentPage + 1) * size)
        let pageCount = max(1, (total + size - 1) / size)
        let showInlineBatchBar = appState.coding.selectedRowIDs.count >= 2
        return HStack(spacing: 6) {
            if !showInlineBatchBar && !appState.coding.selectedRowIDs.isEmpty {
                Text("已选 \(appState.coding.selectedRowIDs.count) 项")
                    .font(AppPalette.microFont(weight: .semibold))
                    .foregroundStyle(palette.primary)
                Button("全选当前筛选(\(total))") {
                    appState.coding.selectedRowIDs = Set(appState.coding.allFilteredRowIDs())
                }
                .buttonStyle(.plain)
                .font(AppPalette.microFont())
                .foregroundStyle(palette.primary)
            } else if showInlineBatchBar {
                Button("全选当前筛选(\(total))") {
                    appState.coding.selectedRowIDs = Set(appState.coding.allFilteredRowIDs())
                }
                .buttonStyle(.plain)
                .font(AppPalette.microFont(weight: .medium))
                .foregroundStyle(palette.primary)
            } else {
                Text("复选框或 ⌘/⇧ 点行可多选批量处理")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkTertiary)
                if total > 0 {
                    Button("全选当前筛选(\(total))") {
                        appState.coding.selectedRowIDs = Set(appState.coding.allFilteredRowIDs())
                    }
                    .buttonStyle(.plain)
                    .font(AppPalette.microFont(weight: .medium))
                    .foregroundStyle(palette.primary)
                }
            }
            Spacer()
            Text("\(start)–\(end) / \(total) 条（第 \(appState.coding.currentPage + 1) / \(pageCount) 页）")
                .font(AppPalette.codeFont(size: 10.5))
                .foregroundStyle(palette.inkMuted)
            GhostActionButton(icon: "chevron.left", help: "上一页") {
                appState.coding.currentPage = max(0, appState.coding.currentPage - 1)
                Task { await appState.coding.loadCurrentPage(language: appState.language) }
            }
            .disabled(appState.coding.currentPage <= 0)
            GhostActionButton(icon: "chevron.right", help: "下一页") {
                appState.coding.currentPage = min(pageCount - 1, appState.coding.currentPage + 1)
                Task { await appState.coding.loadCurrentPage(language: appState.language) }
            }
            .disabled(appState.coding.currentPage + 1 >= pageCount)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(palette.dataSubtle)
    }

    private func inlineBatchBar(isLocked: Bool) -> some View {
        let count = appState.coding.selectedRowIDs.count
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("已选 \(count) 项")
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.primary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: true, vertical: false)
                Rectangle()
                    .fill(palette.borderSubtle)
                    .frame(width: 1, height: 16)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                SecondaryActionButton(title: "接受精确项", icon: "checkmark.seal", compact: true) {
                    Task { await appState.executeBatchAcceptExact(termIDs: Array(appState.coding.selectedRowIDs)) }
                }
                .disabled(isLocked)
                if appState.coding.diffSummary != nil {
                    SecondaryActionButton(title: "沿用选中项", icon: "checkmark.shield", compact: true, tint: palette.semantic(.ok).fg) {
                        appState.presentInheritConfirmation(scope: .selected(termIDs: Array(appState.coding.selectedRowIDs)))
                    }
                    .disabled(isLocked || appState.coding.isBaselineBusy || appState.coding.selectedRowIDs.isEmpty)
                    .help("仅对所选「未变更可沿用」且待审的记录执行沿用，混入其他记录将整批拒绝")
                    .accessibilityIdentifier("coding.batch.applyInherited")
                }
                SecondaryActionButton(title: "待质疑/拆分", icon: "exclamationmark.bubble", compact: true) {
                    Task { await appState.applyBatchDecisionToSelected(state: .querySplit, note: "批量标记待质疑或复合拆分。") }
                }
                .disabled(isLocked)
                SecondaryActionButton(title: "拒绝", icon: "xmark", compact: true, tint: palette.semantic(.p1).fg) {
                    Task { await appState.applyBatchDecisionToSelected(state: .rejected) }
                }
                .disabled(isLocked)
                SecondaryActionButton(title: "重置待审", icon: "arrow.counterclockwise", compact: true) {
                    Task { await appState.applyBatchDecisionToSelected(state: .pending) }
                }
                .disabled(isLocked)
                SecondaryActionButton(title: "批量加备注", icon: "text.bubble", compact: true) {
                    batchNoteText = ""
                    batchNoteState = .querySplit
                    appState.coding.showBatchNoteSheet = true
                }
                .disabled(isLocked)
                Spacer(minLength: 6)
                GhostActionButton("取消选择") {
                    appState.coding.selectedRowIDs.removeAll()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.primaryTint.opacity(palette.isDark ? 0.50 : 0.65))
        .accessibilityIdentifier("coding.batchBar")
    }

    private func filterCapsule(_ target: CodingStatusFilter, count: Int, severity: SeverityLevel?) -> some View {
        let active = appState.coding.statusFilter == target
        let tintColor = severity.map { palette.semantic($0).fg } ?? palette.primary
        return Button {
            appState.coding.statusFilter = target
            appState.coding.currentPage = 0
            Task { await appState.coding.loadCurrentPage(language: appState.language) }
        } label: {
            HStack(spacing: 4) {
                Text(target.labelZh)
                    .font(AppPalette.microFont(weight: active ? .semibold : .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                    .foregroundStyle(active ? tintColor : palette.inkMuted)
            }
            .foregroundStyle(active ? palette.inkPrimary : palette.inkBody)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3.5)
            .background(active ? palette.rowSelected : palette.dataSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? palette.primary.opacity(0.45) : palette.borderSubtle, lineWidth: 0.85))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Batch Accept Confirmation Sheet
    private var batchAcceptConfirmSheet: some View {
        let count = appState.coding.summary?.eligibleExact ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                SeverityBadge(severity: .ok, text: "安全批量确认", icon: "checkmark.seal.fill")
                Text("批量接受精确匹配")
                    .font(AppPalette.titleFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") { appState.coding.showBatchAcceptSheet = false }
            }

            Text("本次将仅对同时满足以下四重安全条件、且当前仍为「待人工确认」的记录执行接受（共 \(count) 条）：")
                .font(AppPalette.bodyFont())
                .foregroundStyle(palette.inkBody)

            DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                VStack(alignment: .leading, spacing: 8) {
                    safetyCheckRow("1. 区分大小写原始字面完全一致（排除大小写归一、拼音、缩写与 8 位码查询）")
                    safetyCheckRow("2. 匹配唯一当前有效 LLT（排除非当前 LLT 与多义候选）")
                    safetyCheckRow("3. 具备可核验的唯一合法父级 PT 与主 SOC")
                    safetyCheckRow("4. 非复合不良事件（复合事件须逐条质疑拆分或填据改码）")
                }
                .padding(12)
            }

            if let last = appState.coding.lastBatchResult {
                Text("上次执行结果：已接受 \(last.acceptedCount) 条，跳过 \(last.skipped.count) 条（已有人工决定不会被覆盖）。")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
            }

            HStack {
                Spacer()
                SecondaryActionButton(title: "取消") { appState.coding.showBatchAcceptSheet = false }
                PrimaryActionButton(title: "确认接受 \(count) 条", icon: "checkmark") {
                    Task {
                        await appState.executeBatchAcceptExact()
                        appState.coding.showBatchAcceptSheet = false
                    }
                }
                .disabled(count == 0)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(palette.canvas)
    }

    private var batchNoteSheet: some View {
        let count = appState.coding.selectedRowIDs.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("批量更新状态与备注（\(count) 项）")
                    .font(AppPalette.titleFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") { appState.coding.showBatchNoteSheet = false }
            }
            Picker("目标状态", selection: $batchNoteState) {
                Text("待质疑/复合拆分").tag(ReviewState.querySplit)
                Text("人工拒绝").tag(ReviewState.rejected)
                Text("待人工确认").tag(ReviewState.pending)
            }
            .pickerStyle(.segmented)
            Text("统一审阅备注（请勿填写受试者个人信息）：")
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkMuted)
            TextEditor(text: $batchNoteText)
                .font(AppPalette.compactFont())
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 92)
                .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))
            HStack {
                Spacer()
                SecondaryActionButton(title: "取消") { appState.coding.showBatchNoteSheet = false }
                PrimaryActionButton(title: "应用至 \(count) 项", icon: "checkmark") {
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
        let summary = appState.coding.summary
        let ver = appState.coding.boundDictionary?.version ?? ""
        let sigShort = appState.coding.boundDictionary.map { String($0.sourceSignature.prefix(12)) } ?? ""
        let codedCount = (summary?.accepted ?? 0) + (summary?.modified ?? 0)
        let pendingCount = summary?.pending ?? 0
        let inheritedCount = appState.coding.inheritedDecisionCount
        let hasSubjectID = appState.coding.hasSubjectIDValues

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                SeverityBadge(severity: .p3, text: "导出完整性核对", icon: "checkmark.shield.fill")
                Text("确认导出批量编码清单")
                    .font(AppPalette.titleFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") { appState.coding.showExportSummarySheet = false }
            }

            DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                VStack(alignment: .leading, spacing: 8) {
                    exportInfoRow("源文件", appState.coding.sourceFilename)
                    exportInfoRow("绑定词典版本", "MedDRA \(ver)（索引签名 \(sigShort)…）")
                    exportInfoRow("唯一术语 / 出现位置", "\(summary?.totalTerms ?? 0) 条 / \(summary?.occurrenceCount ?? 0) 处")
                    if inheritedCount > 0 {
                        exportInfoRow("沿用上轮签核", "\(inheritedCount) 条唯一术语（正式清单标注「沿用上轮签核」）")
                    }
                    Divider().overlay(palette.borderSubtle)
                    HStack(spacing: 8) {
                        SeverityBadge(severity: .ok, text: "已接受 \(summary?.accepted ?? 0)")
                        SeverityBadge(severity: .p3, text: "已改码 \(summary?.modified ?? 0)")
                        if inheritedCount > 0 {
                            SeverityBadge(severity: .ok, text: "含沿用 \(inheritedCount)", icon: "checkmark.shield.fill")
                        }
                        SeverityBadge(severity: .p0, text: "待质疑 \(summary?.querySplit ?? 0)")
                        SeverityBadge(severity: .p1, text: "已拒绝 \(summary?.rejected ?? 0)")
                        SeverityBadge(severity: .p2, text: "待审 \(pendingCount)")
                    }
                    Text("已启用 CSV 公式中和（= / + / - / @ / TAB / CR 前置单引号），来源行号保持原表行号。")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                }
                .padding(12)
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.semantic(.p3).fg)
                    .padding(.top, 1)
                Text("跨工作站核查标准列：正式编码清单已包含受试者号、域类型（区分 AE / MH / SH / PR 等）、起止日期、严重性（SAE）、严重程度分级与因果关系等标准列，可直接导入 WHODrug 工作站开展 AE 与合并用药交叉医学核查。")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkBody)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.semantic(.p3).bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous).strokeBorder(palette.semantic(.p3).border, lineWidth: 0.85))

            if !hasSubjectID {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(palette.semantic(.p2).fg)
                        .padding(.top, 1)
                    Text("未检测到受试者编号列，导出仍完整可用，但跨表按受试者关联用药需含受试者编号。")
                        .font(AppPalette.compactFont(weight: .medium))
                        .foregroundStyle(palette.semantic(.p2).fg)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.semantic(.p2).bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous).strokeBorder(palette.semantic(.p2).border, lineWidth: 0.85))
            }

            if pendingCount > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.semantic(.p1).fg)
                    Text("仍有 \(pendingCount) 条术语处于「待人工确认」，它们只会出现在异常与拆分清单中，不会进入正式编码清单。")
                        .font(AppPalette.compactFont(weight: .medium))
                        .foregroundStyle(palette.semantic(.p1).fg)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.semantic(.p1).bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous).strokeBorder(palette.semantic(.p1).border, lineWidth: 0.85))
            }

            HStack(spacing: 8) {
                SecondaryActionButton(title: "仅正式 CSV", icon: "doc.text") {
                    appState.exportCodedCSV()
                }
                .disabled(codedCount == 0)
                SecondaryActionButton(title: "仅异常 CSV", icon: "exclamationmark.bubble") {
                    appState.exportExceptionsCSV()
                }
                Spacer()
                SecondaryActionButton(title: "取消") { appState.coding.showExportSummarySheet = false }
                PrimaryActionButton(title: "原子导出双清单包", icon: "folder.badge.plus") {
                    appState.exportBundle()
                }
            }
        }
        .padding(20)
        .frame(width: 640)
        .background(palette.canvas)
    }

    private func exportInfoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkMuted)
                .frame(width: 120, alignment: .leading)
            Text(value)
                .font(AppPalette.codeFont(size: 11.5, weight: .medium))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
            Spacer()
        }
    }

    private func safetyCheckRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(palette.semantic(.ok).fg)
                .padding(.top, 2)
            Text(text)
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkPrimary)
        }
    }
}

// MARK: - Precomputed Batch Coding Row (Compound Safety Block + Interactive Sub-items + Occurrences Paging)
private struct CodingRowView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let model: CodingRowDisplayModel
    let zebra: Bool
    let isLocked: Bool
    var compact: Bool = false

    private var isDuplicateCurrentLLT: Bool {
        guard let top = model.topHit,
              top.matchChannel == .c0,
              !top.isEligibleForExactBatchAccept,
              top.clinicalWarning == nil,
              top.term.current,
              let hits = model.suggestion?.hits else { return false }
        let raw = model.rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        let exactMatches = hits.filter { $0.term.level == .llt && $0.term.current && ($0.term.zh == raw || $0.term.en.caseInsensitiveCompare(raw) == .orderedSame) }
        return exactMatches.count > 1
    }

    var body: some View {
        let w = appState.coding.columnWidths
        let isSelected = appState.coding.selectedTermID == model.id
        let isChecked = appState.coding.selectedRowIDs.contains(model.id)
        let isExpanded = appState.coding.expandedOccurrenceIDs.contains(model.id)
        let compound = model.suggestion?.compoundAlert
        let blockDefaultSingleCode = model.isCompound && model.decision.state != .modified
        let diff = appState.coding.diffs[model.id]
        let diffInfo = appState.coding.diffDisplayInfos[model.id]
        let rowBg: Color = zebra ? palette.dataSubtle.opacity(0.42) : palette.dataSurface

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: compact ? 6 : 8) {
                Button {
                    appState.coding.toggleCheckbox(rowID: model.id)
                } label: {
                    Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                        .font(.system(size: 12.5))
                        .foregroundStyle(isChecked ? palette.primary : palette.inkTertiary)
                }
                .buttonStyle(.plain)
                .frame(width: 22, alignment: .center)
                .padding(.top, 2)
                .accessibilityIdentifier("coding.checkbox.\(model.id)")

                // Status badge + baseline inheritance / diff classification pill
                VStack(alignment: .leading, spacing: 4) {
                    SeverityBadge(
                        severity: model.decision.state.severity,
                        text: model.decision.state.shortLabelZh,
                        icon: model.decision.state.iconName
                    )
                    if model.isCompound {
                        SeverityBadge(severity: .p0, text: "复合待拆", icon: "exclamationmark.triangle.fill")
                    }
                    if model.decision.inheritedFromBaseline {
                        let sourceTip = "沿用自《\(model.decision.baselineSourceName ?? "上轮基线")》" +
                            (model.decision.baselineDictionaryVersion.map { "（MedDRA \($0)）" } ?? "")
                        SeverityBadge(severity: .ok, text: "沿用签核", icon: "checkmark.shield.fill")
                            .help(sourceTip)
                    } else if let diff {
                        SeverityBadge(
                            severity: diff.category.severity,
                            text: diff.category.compactBadgeZh,
                            icon: diff.category.iconName
                        )
                    }
                }
                .frame(width: compact ? 70 : w.status, alignment: .leading)

                // Verbatim (with stripped modifier highlight) + expandable occurrence toggle
                VStack(alignment: .leading, spacing: 4) {
                    HighlightedText(
                        text: model.rawTerm,
                        query: model.removedModifiers.isEmpty ? "" : model.coreQuery,
                        font: AppPalette.bodyFont(weight: .semibold),
                        color: palette.inkPrimary,
                        lineLimit: nil
                    )
                    HStack(spacing: 6) {
                        Button {
                            appState.coding.toggleOccurrenceExpansion(termID: model.id)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 8.5, weight: .semibold))
                                Text("\(model.occurrenceCount) 处")
                                    .font(AppPalette.microFont(weight: .medium))
                            }
                            .foregroundStyle(palette.primary)
                        }
                        .buttonStyle(.plain)

                        if compact {
                            Text(model.codingType.shortBadge)
                                .font(AppPalette.codeFont(size: 9.5, weight: .semibold))
                                .foregroundStyle(palette.inkMuted)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous))
                        }

                        if !model.removedModifiers.isEmpty && !compact {
                            Text("剥离：\(model.removedModifiers.joined(separator: "、"))")
                                .font(.system(size: 10))
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(1)
                        }
                        if !model.decision.note.isEmpty {
                            Image(systemName: "text.bubble.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(palette.inkMuted)
                                .help("审阅备注：\(model.decision.note)")
                        }
                    }
                    if model.decision.inheritedFromBaseline {
                        let verText = model.decision.baselineDictionaryVersion.map { " · v\($0)" } ?? ""
                        HStack(spacing: 5) {
                            Text("沿用上轮签核\(verText)")
                                .font(AppPalette.microFont(weight: .medium))
                                .foregroundStyle(palette.semantic(.ok).fg)
                                .fixedSize(horizontal: true, vertical: false)
                            if !model.decision.note.isEmpty && model.decision.note != "沿用上轮签核" {
                                Text(model.decision.note)
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.inkMuted)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .help("审阅依据：\(model.decision.note)")
                            }
                        }
                    } else if let diff {
                        if diff.category == .unchangedInherited,
                           model.decision.state == .pending,
                           let prevLLT = diff.previousLLTCode {
                            Text("未变更 · 可沿用上轮 LLT \(String(prevLLT))")
                                .font(AppPalette.codeFont(size: 10.5, weight: .medium))
                                .foregroundStyle(palette.semantic(.ok).fg)
                                .lineLimit(1)
                        } else if diff.category == .added && diff.inheritedOccurrenceCount == 0 {
                            Text("本轮新增 · 上轮基线未出现")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(palette.semantic(.p3).fg)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(minWidth: compact ? 110 : w.verbatim, maxWidth: .infinity, alignment: .leading)

                if !compact {
                    // Coding Type badge
                    Text(model.codingType.shortBadge)
                        .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.inkBody)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous)
                                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                        )
                        .frame(width: w.type, alignment: .center)
                }

                // Selected / Suggested LLT (with bilingual English subtitle + compact inline match summary)
                VStack(alignment: .leading, spacing: 3) {
                    if blockDefaultSingleCode {
                        HStack(spacing: 6) {
                            Image(systemName: "shield.lefthalf.filled.trianglebadge.exclamationmark")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.semantic(.p0).fg)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("复合待拆 · 禁止单一默认编码")
                                    .font(AppPalette.compactFont(weight: .semibold))
                                    .foregroundStyle(palette.semantic(.p0).fg)
                                Text("请核查下方子项参考，待质疑或填据改码")
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.inkMuted)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.semantic(.p0).bg.opacity(palette.isDark ? 0.55 : 0.72), in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                .strokeBorder(palette.semantic(.p0).border, lineWidth: 0.85)
                        )
                    } else if let llt = model.displayLLT {
                        HStack(spacing: 5) {
                            LevelBadge(level: .llt)
                            CodeChip(code: llt.code) {
                                appState.copyToPasteboard(llt.codeText, toastMessage: "已复制 LLT 代码 \(llt.codeText)")
                            }
                            Text(llt.displayPrimary(language: appState.language))
                                .font(AppPalette.compactFont(weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                        }
                        if let sec = llt.displaySecondary(language: appState.language) {
                            Text(sec)
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(1)
                        }
                        if !llt.current {
                            SeverityBadge(severity: .p1, text: "非当前 LLT", icon: "nosign")
                        }
                        HStack(spacing: 6) {
                            if let pt = model.displayPT {
                                Text(compact ? "PT \(pt.codeText)" : "PT \(pt.codeText) · \(pt.displayPrimary(language: appState.language))")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                                    .lineLimit(1)
                            }
                            if let soc = model.displaySOC {
                                PrimarySOCChip(soc: soc, language: appState.language)
                            }
                            if compact, let topHit = model.topHit {
                                SeverityBadge(
                                    severity: topHit.isEligibleForExactBatchAccept ? .ok : (topHit.matchChannel == .c6 ? .p2 : .p3),
                                    text: "\(topHit.matchLabelZh)·\(topHit.score)"
                                )
                            }
                        }
                        if compact && isDuplicateCurrentLLT {
                            SeverityBadge(severity: .p2, text: "同名多 LLT，需人工核对英文")
                        }
                    } else if model.suggestion == nil {
                        Text("尚未生成建议")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkTertiary)
                    } else {
                        Text("无匹配 LLT 建议，请人工检索改码")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.semantic(.p1).fg)
                    }
                }
                .frame(minWidth: compact ? 160 : w.llt, maxWidth: .infinity, alignment: .leading)

                if !compact {
                    // Match Explanation & Clinical Warning
                    VStack(alignment: .leading, spacing: 4) {
                        if blockDefaultSingleCode {
                            Text("检出复合表述，已隐藏默认单码建议并禁用一键接受。")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.semantic(.p0).fg)
                        } else if let topHit = model.topHit {
                            SeverityBadge(
                                severity: topHit.isEligibleForExactBatchAccept ? .ok : (topHit.matchChannel == .c6 ? .p2 : .p3),
                                text: "\(topHit.matchLabelZh) · \(topHit.score)分"
                            )
                            Text(topHit.explanationZh)
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(2)
                            if isDuplicateCurrentLLT {
                                SeverityBadge(severity: .p2, text: "同名多 LLT，需人工核对英文")
                            } else if let warn = topHit.clinicalWarning {
                                SeverityBadge(severity: warn.type.severity, text: warn.type.labelZh, icon: warn.type.iconName)
                            }
                        } else {
                            Text("—")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkTertiary)
                        }
                    }
                    .frame(minWidth: w.reason, maxWidth: .infinity, alignment: .leading)
                    .clipped()
                }

                // Ghost row actions (always reachable even in 1080px + embedded inspector!)
                HStack(spacing: compact ? 1 : 2) {
                    if model.isCompound {
                        GhostActionButton(compact ? nil : "质疑", icon: "exclamationmark.bubble", tint: palette.semantic(.p0).fg, help: "标记待质疑 / 复合拆分") {
                            Task {
                                await appState.applyCodingDecision(
                                    termID: model.id,
                                    input: DecisionInput(state: .querySplit, note: model.decision.note.isEmpty ? "疑似复合不良事件，待向研究者核查拆分。" : model.decision.note),
                                    toastMessage: "已标记待质疑/复合拆分"
                                )
                            }
                        }
                        .disabled(isLocked)
                    } else {
                        GhostActionButton(compact ? nil : "接受", icon: "checkmark", tint: palette.semantic(.ok).fg, help: "接受首选建议 (A)") {
                            guard let hit = model.topHit, hit.term.level == .llt && hit.term.current else { return }
                            Task {
                                await appState.applyCodingDecision(
                                    termID: model.id,
                                    input: DecisionInput(state: .accepted, lltCode: hit.term.code, ptCode: hit.term.parentPT, note: model.decision.note),
                                    toastMessage: "已接受 LLT \(hit.term.codeText)"
                                )
                            }
                        }
                        .disabled(isLocked || model.isNonCurrent || model.topHit == nil || model.topHit?.term.level != .llt || model.topHit?.term.current != true || model.topHit?.clinicalWarning?.type == .nonCurrentLLT)
                    }

                    GhostActionButton(icon: "pencil", tint: palette.primary, help: "人工改码 (E)") {
                        appState.coding.recodeTarget = RecodeTarget(
                            termID: model.id,
                            rawTerm: model.rawTerm,
                            codingType: model.codingType,
                            decision: model.decision,
                            suggestion: model.suggestion
                        )
                    }
                    .disabled(isLocked)

                    GhostActionButton(icon: "xmark", tint: palette.semantic(.p1).fg, help: "人工拒绝 (R)") {
                        Task {
                            await appState.applyCodingDecision(
                                termID: model.id,
                                input: DecisionInput(state: .rejected, note: model.decision.note),
                                toastMessage: "已标记人工拒绝"
                            )
                        }
                    }
                    .disabled(isLocked)

                    if !compact {
                        GhostActionButton(icon: "arrow.counterclockwise", help: "重置待审 (U)") {
                            Task {
                                await appState.applyCodingDecision(
                                    termID: model.id,
                                    input: DecisionInput(state: .pending, note: model.decision.note),
                                    toastMessage: "已重置为待人工确认"
                                )
                            }
                        }
                        .disabled(isLocked || model.decision.state == .pending)
                    }

                    GhostActionButton(icon: "info.circle", tint: appState.coding.showEmbeddedInspector && isSelected ? palette.primary : palette.inkBody, help: "在内嵌右栏查看详情 (D)") {
                        appState.openCodingRowInspector(model)
                    }
                    .disabled(model.displayLLT == nil)
                    .accessibilityIdentifier("coding.detail.\(model.id)")
                }
                .frame(width: compact ? 118 : w.actions, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .interactiveRowStyle(selected: isSelected || isChecked, cornerRadius: 0, baseBackground: rowBg)
            .onTapGesture {
                let mods = NSApp.currentEvent?.modifierFlags ?? []
                appState.coding.handleRowMultiSelect(rowID: model.id, modifiers: mods)
            }
            .accessibilityIdentifier("coding.row.\(model.rawTerm)")
            .contextMenu {
                CodingRowContextMenu(appState: appState, model: model, isLocked: isLocked)
            }

            // Incremental cutoff diff detail strip (conflicts, verbatim/field changes, partial additions)
            if let diff, CodingDiffDetailStrip.shouldShow(for: model, diff: diff) {
                CodingDiffDetailStrip(
                    model: model,
                    diff: diff,
                    info: diffInfo,
                    language: appState.language,
                    leadingIndent: compact ? 12 : (30 + w.status + 8)
                )
            }

            // Interactive compound AE split candidates (adaptive grid prevents clipping in narrow view!)
            if let compound {
                let p0 = palette.semantic(.p0)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(p0.fg)
                        Text("复合事件拆分子项参考（单击子项预览详情，点「改码为此项」预填依据）：")
                            .font(AppPalette.microFont(weight: .semibold))
                            .foregroundStyle(p0.fg)
                            .lineLimit(1)
                        Spacer()
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(Array(compound.segments.enumerated()), id: \.offset) { idx, seg in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("子项 \(idx + 1)：\(seg.text)")
                                    .font(AppPalette.microFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                ForEach(seg.candidates, id: \.term.id) { cand in
                                    HStack(spacing: 4) {
                                        Button {
                                            appState.inspectCodingCompoundCandidate(cand.term, forRowID: model.id)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 1) {
                                                HStack(spacing: 4) {
                                                    LevelBadge(level: cand.term.level)
                                                    Text("\(cand.term.codeText) \(cand.term.displayPrimary(language: appState.language))")
                                                        .font(AppPalette.codeFont(size: 10.5))
                                                        .foregroundStyle(palette.inkBody)
                                                        .lineLimit(1)
                                                }
                                                if let sec = cand.term.displaySecondary(language: appState.language) {
                                                    Text(sec)
                                                        .font(.system(size: 9.5))
                                                        .foregroundStyle(palette.inkMuted)
                                                        .lineLimit(1)
                                                }
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)

                                        GhostActionButton("改码为此项", tint: palette.primary) {
                                            appState.coding.recodeTarget = RecodeTarget(
                                                termID: model.id,
                                                rawTerm: model.rawTerm,
                                                codingType: model.codingType,
                                                decision: model.decision,
                                                suggestion: model.suggestion,
                                                preselectedLLT: cand.term,
                                                defaultNotePrefix: "经临床核查复合表述「\(model.rawTerm)」，按子项「\(seg.text)」选定此 LLT，依据："
                                            )
                                        }
                                        .disabled(isLocked)
                                    }
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 2)
                                    .interactiveRowStyle(cornerRadius: AppPalette.radiusXS)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                            )
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .padding(.leading, compact ? 12 : (30 + w.status + 8))
                .background(p0.bg.opacity(palette.isDark ? 0.62 : 0.65))
            }

            // Paginated occurrences drawer via session.occurrencesPage (never loads 100k rows eagerly!)
            if isExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    if let page = appState.coding.occurrencesPages[model.id] {
                        Text("原始出现位置溯源（已显示 \(page.items.count) / \(page.total) 处）：")
                            .font(AppPalette.microFont(weight: .semibold))
                            .foregroundStyle(palette.inkMuted)
                        ForEach(Array(page.items.enumerated()), id: \.offset) { _, occ in
                            HStack(spacing: 8) {
                                Text("\(occ.sheet) · 第 \(occ.row) 行 · 第 \(occ.column + 1) 列")
                                    .font(AppPalette.codeFont(size: 11, weight: .medium))
                                    .foregroundStyle(palette.primary)
                                    .fixedSize(horizontal: true, vertical: false)
                                ForEach(occ.metadata, id: \.column) { meta in
                                    if !meta.value.isEmpty {
                                        Text("\(meta.name)：\(meta.value)")
                                            .font(AppPalette.microFont())
                                            .foregroundStyle(palette.inkBody)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous)
                                                    .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                                            )
                                    }
                                }
                                Spacer()
                            }
                        }
                        if page.items.count < page.total {
                            GhostActionButton("加载更多出现位置（剩余 \(page.total - page.items.count) 处）", tint: palette.primary) {
                                Task { await appState.coding.loadOccurrences(termID: model.id, offset: page.items.count, limit: 50) }
                            }
                        }
                    } else if appState.coding.loadingOccurrenceIDs.contains(model.id) {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("正在分页加载出现位置…")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .padding(.leading, compact ? 12 : (30 + w.status + 8))
                .background(palette.dataSubtle.opacity(palette.isDark ? 0.85 : 0.75))
            }
        }
    }
}

private struct ColumnResizeDividerView: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    @State private var pushedCursor = false
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void

    var body: some View {
        ZStack {
            Rectangle()
                .fill(hovering ? palette.primary.opacity(0.75) : palette.borderSubtle.opacity(0.75))
                .frame(width: hovering ? 2 : 1, height: 14)
        }
        .frame(width: 8, height: 22)
        .contentShape(Rectangle())
        .onHover { isOver in
            hovering = isOver
            if isOver && !pushedCursor {
                NSCursor.resizeLeftRight.push()
                pushedCursor = true
            } else if !isOver && pushedCursor {
                NSCursor.pop()
                pushedCursor = false
            }
        }
        .onDisappear {
            if pushedCursor {
                NSCursor.pop()
                pushedCursor = false
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in onDrag(value.translation.width) }
                .onEnded { _ in onEnd() }
        )
        .help("拖拽调整列宽")
    }
}
