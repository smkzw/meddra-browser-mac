import AppKit
import MedDRACore
import SwiftUI
import UniformTypeIdentifiers

struct AuditConsistencyGroupPresentation {
    let kind: ConsistencyGroup.Kind
    let title: String
    let unifyCandidateCodes: [UInt32]
    let conflictingRawTerms: [String]
    let sharedLLTCode: UInt32?
    let primaryActionTitle: String
    var allowsUnify: Bool { kind == .differentCodes }

    static func make(
        group: ConsistencyGroup,
        rows: [AuditRow],
        resolutions: [ReviewRowID: AuditResolution],
        reader: Mdx2Reader?,
        language: TermLanguage
    ) -> AuditConsistencyGroupPresentation {
        let memberIDSet = Set(group.ids)
        let members = rows.filter { memberIDSet.contains($0.id) }
        // Mirror AuditEngine.swift:249 effective LLT resolution order
        let effectiveCodes = Array(Set(members.compactMap {
            resolutions[$0.id]?.lltCode ?? $0.submittedLLT ?? $0.llt?.code
        })).sorted()

        var seenNormalized = Set<String>()
        var dedupedTerms: [String] = []
        for member in members {
            let trimmed = member.rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let norm = ClinicalLinguistics.normalize(trimmed)
            if seenNormalized.insert(norm).inserted {
                dedupedTerms.append(trimmed)
            }
        }

        switch group.kind {
        case .differentTerms:
            let sharedCode = effectiveCodes.first
            let sharedName = sharedCode.flatMap {
                reader?.term(code: $0, level: .llt)?.displayPrimary(language: language)
            }
            let codeTitle: String = {
                guard let code = sharedCode else { return "未知 LLT" }
                if let sharedName, !sharedName.isEmpty {
                    return "LLT \(code) \(sharedName)"
                }
                return "LLT \(code)"
            }()
            let termsTitle = dedupedTerms.isEmpty ? "—" : dedupedTerms.joined(separator: " / ")
            return AuditConsistencyGroupPresentation(
                kind: group.kind,
                title: "\(codeTitle) · 冲突原话：\(termsTitle)",
                unifyCandidateCodes: [],
                conflictingRawTerms: dedupedTerms,
                sharedLLTCode: sharedCode,
                primaryActionTitle: "前往逐行核查逐条改码"
            )
        case .differentCodes:
            return AuditConsistencyGroupPresentation(
                kind: group.kind,
                title: members.first?.rawTerm ?? "—",
                unifyCandidateCodes: effectiveCodes,
                conflictingRawTerms: dedupedTerms,
                sharedLLTCode: nil,
                primaryActionTitle: "在逐行核查中定位这 \(group.ids.count) 行"
            )
        }
    }
}

/// ⌘4 编码审核: Dual-mode (8-digit code + term name) audit workbench + consistency unification + cutoff diff.
struct AuditWorkbenchView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @State private var queryNoteDraft = ""
    @State private var inspectorDragStart: Double?
    @State private var auditExportRange: CodingState.ResultRange = .filtered
    @State private var auditExportReceipt: ExportReceipt? = nil
    @State private var auditExportWasPartial: Bool = false
    @State private var aiRequestingRowID: ReviewRowID? = nil

    var body: some View {
        VStack(spacing: 0) {
            pageHeader

            if appState.auditViewMode == .cutoffDiff {
                cutoffDiffPane
            } else if let audit = appState.audit {
                if appState.isAuditVersionMismatch {
                    auditVersionMismatchBanner(audit: audit)
                        .padding(.horizontal, AppPalette.outerPadding)
                        .padding(.bottom, 8)
                }
                if appState.auditViewMode == .consistency {
                    consistencyPane(audit: audit)
                } else {
                    rowCheckPane(audit: audit)
                }
            } else {
                emptyAuditView
            }
        }
        .sheet(item: $appState.auditRecodeTarget) { target in
            RecodeSheet(appState: appState, target: target)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
        .sheet(isPresented: $appState.coding.showColumnMapper) {
            ColumnMapperSheet(appState: appState)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
        .sheet(isPresented: $appState.showAuditExportSheet, onDismiss: {
            auditExportReceipt = nil
            auditExportWasPartial = false
        }) {
            if auditExportReceipt != nil {
                auditExportSheet
                    .environment(\.palette, palette)
                    .preferredColorScheme(appState.preferredColorScheme)
            } else {
                auditExportSheet
                    .environment(\.palette, palette)
                    .preferredColorScheme(appState.preferredColorScheme)
                    .sheetToastOverlay(appState: appState)
            }
        }
    }

    private var pageHeader: some View {
        PageHeader {
            HStack(spacing: 10) {
                Text("编码审核")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .fixedSize(horizontal: true, vertical: false)

                RefinedSegmentedControl(
                    items: AuditViewMode.allCases.map { SegmentedItem(value: $0, title: $0.labelZh) },
                    selection: $appState.auditViewMode
                )
                .accessibilityIdentifier("audit.viewModes")

                if !appState.isAIConfigured {
                    AIUnconfiguredBadge(
                        text: "未配置 AI",
                        compact: false,
                        height: AppPalette.toolbarControlHeight,
                        accessibilityID: "audit.aiUnconfiguredBadge",
                        helpText: "当前未配置 AI，点击前往配置"
                    ) {
                        appState.openAISettings()
                    }
                }

                if let audit = appState.audit, !appState.auditSourceFilename.isEmpty, appState.auditViewMode != .cutoffDiff {
                    DocumentSwitcherCapsule(
                        appState: appState,
                        kind: .audit,
                        filename: appState.auditSourceFilename,
                        itemCount: audit.rows.count,
                        isDirty: appState.auditHasUnsavedEdits,
                        isLocked: appState.isAuditVersionMismatch,
                        sourceURL: appState.auditLastListingURL,
                        onOpenNew: { appState.importAuditFile() },
                        onReconfigureMapping: appState.auditLastListingURL != nil ? {
                            Task { await appState.reopenAuditColumnMapperFromFile() }
                        } : nil,
                        onCloseCurrent: { appState.closeCurrentAuditWithConfirm() }
                    )

                    let boundVer = audit.dictionary.version
                    if appState.isAuditVersionMismatch {
                        Button {
                            appState.switchBackToVersion(boundVer, preferredSignature: audit.dictionary.sourceSignature)
                        } label: {
                            SeverityBadge(severity: .p0, text: "v\(boundVer) · 切回")
                        }
                        .buttonStyle(.plain)
                        .help("点击切回审核绑定词典版本 \(boundVer)")
                    } else {
                        SeverityBadge(severity: .p3, text: "v\(boundVer)")
                    }

                    if appState.auditHasUnsavedEdits {
                        Button {
                            auditExportReceipt = nil
                            auditExportRange = .all
                            appState.showAuditExportSheet = true
                        } label: {
                            SeverityBadge(severity: .p2, text: "未保存")
                        }
                        .buttonStyle(.plain)
                        .help("点击导出审核报告以保存当前处置")
                    }
                }
            }
        } trailing: {
            HStack(spacing: 8) {
                SecondaryActionButton(title: "新文件", icon: "plus") {
                    appState.importAuditFile()
                }
                .accessibilityIdentifier("audit.importButton")

                if appState.audit != nil && appState.auditViewMode != .cutoffDiff {
                    GhostActionButton(
                        "撤销",
                        icon: "arrow.uturn.backward",
                        compact: false,
                        isEnabled: appState.auditCanUndo
                    ) {
                        undoLastAuditAction()
                    }
                    PrimaryActionButton(title: "导出审核报告", icon: "square.and.arrow.up") {
                        auditExportReceipt = nil
                        auditExportWasPartial = false
                        auditExportRange = .filtered
                        appState.showAuditExportSheet = true
                    }
                    .accessibilityIdentifier("audit.exportButton")

                    CleanDropdownButton {
                        if appState.auditLastListingURL != nil {
                            Button("重新配置审核表单…") {
                                Task { await appState.reopenAuditColumnMapperFromFile() }
                            }
                            Button("在访达中显示源文件") {
                                if let url = appState.auditLastListingURL {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                            }
                            Divider()
                        }
                        Button("关闭当前文件", role: .destructive) {
                            appState.closeCurrentAuditWithConfirm()
                        }
                    } label: {
                        ToolbarDropdownLabel(title: "更多", icon: "ellipsis", showsChevron: false)
                    }
                }
            }
        }
    }

    private var emptyAuditView: some View {
        VStack(spacing: 16) {
            Spacer()
            GlassSurface(.card, cornerRadius: AppPalette.radiusLG, shadowEnabled: true) {
                VStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: AppPalette.radiusLG, style: .continuous)
                            .fill(palette.primaryTint)
                            .frame(width: 56, height: 56)
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(palette.textAccentHover)
                    }

                    VStack(spacing: 6) {
                        Text("编码审核")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("导入已编码清单，支持 8 位码与术语名双模反查及一致性核查")
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkMuted)
                            .multilineTextAlignment(.center)
                    }

                    if appState.isStartingAudit {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在核查编码层级与一致性…")
                                .font(AppPalette.compactFont())
                        }
                    } else {
                        PrimaryActionButton(title: "导入已编码清单", icon: "square.and.arrow.down", form: true) {
                            appState.importAuditFile()
                        }
                    }

                    if let err = appState.auditError {
                        Text(err)
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.semantic(.p0).fg)
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 32)
                .frame(width: 500)
            }

            RecentTasksEmptyCard(appState: appState)
            Spacer()
        }
        .padding(AppPalette.outerPadding)
    }

    // MARK: - Row Check Pane
    private func rowCheckPane(audit: AuditEngine) -> some View {
        let filtered = appState.auditRows(in: .filtered)
        let domainRows = appState.auditRows(in: .domain)
        let selectedRow = appState.auditSelectedRowID.flatMap { id in filtered.first(where: { $0.id == id }) }
        let domains = Array(Set(audit.rows.map(\.domain))).sorted { $0.rawValue < $1.rawValue }

        return GeometryReader { outerGeo in
            let maxInspW = min(440.0, max(310.0, Double(outerGeo.size.width) - 620.0))
            let effInspW = min(max(310.0, appState.codingInspectorWidth), maxInspW)

            HStack(spacing: 0) {
                VStack(spacing: 8) {
                    if let groupFilter = appState.auditConsistencyFilter {
                        HStack(spacing: 8) {
                            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textAccentHover)
                            Text("正在查看冲突组：\(groupFilter.title)（\(groupFilter.ids.count) 行）")
                                .font(AppPalette.compactFont(weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                            Spacer()
                            GhostActionButton("显示全部", icon: "xmark") {
                                appState.auditConsistencyFilter = nil
                                appState.auditRevision &+= 1
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(palette.rowSelected, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                    } else if appState.auditResolvedOnlyFilter {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.semantic(.ok).fg)
                            Text("仅显示已处置记录")
                                .font(AppPalette.compactFont(weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                            Spacer()
                            GhostActionButton("显示全部", icon: "xmark") {
                                appState.auditResolvedOnlyFilter = false
                                appState.auditRevision &+= 1
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                    }

                    // Single-row 30pt filter bar
                    HStack(spacing: 6) {
                        ForEach(AuditRiskFilter.allCases) { f in
                            let active = appState.auditRiskFilter == f
                            let count = countForRiskFilter(f, rows: domainRows)
                            Button {
                                appState.auditResolvedOnlyFilter = false
                                appState.auditRiskFilter = (f != .all && active) ? .all : f
                                appState.auditRevision &+= 1
                            } label: {
                                HStack(spacing: 4) {
                                    Text(f.labelZh)
                                        .font(AppPalette.compactFont(weight: active ? .semibold : .medium))
                                        .lineLimit(1)
                                    if f == .all || count > 0 || active {
                                        Text("\(count)")
                                            .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                                            .foregroundStyle(active ? palette.textAccentHover : palette.inkMuted)
                                    }
                                }
                                .foregroundStyle(active ? palette.inkPrimary : palette.inkBody)
                                .padding(.horizontal, 8)
                                .frame(height: AppPalette.toolbarControlHeight)
                                .background(active ? palette.rowSelected : palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                                        .strokeBorder(active ? palette.primary.opacity(0.45) : palette.borderSubtle, lineWidth: 0.85)
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        if domains.count > 1 {
                            CleanDropdownButton {
                                Button("全部域") {
                                    appState.auditDomainFilter = nil
                                    appState.auditRevision &+= 1
                                }
                                Divider()
                                ForEach(domains, id: \.self) { d in
                                    Button(d.shortBadge) {
                                        appState.auditDomainFilter = d
                                        appState.auditRevision &+= 1
                                    }
                                }
                            } label: {
                                ToolbarDropdownLabel(title: appState.auditDomainFilter?.shortBadge ?? "全部域")
                            }
                        }

                        Spacer(minLength: 4)

                        let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.inkMuted)
                            TextField("", text: $appState.auditSearch, prompt: Text(""))
                                .textFieldStyle(.plain)
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkPrimary)
                                .highContrastPlaceholder("搜索原话 / 码…", isEmpty: appState.auditSearch.isEmpty, font: AppPalette.compactFont())
                                .onChange(of: appState.auditSearch) { _, _ in
                                    appState.auditRevision &+= 1
                                }
                        }
                        .padding(.horizontal, 8)
                        .frame(width: 165, height: AppPalette.toolbarControlHeight)
                        .background(palette.dataSurface, in: shape)
                        .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
                    }

                    DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
                        VStack(spacing: 0) {
                            AuditTableRepresentable(
                                rows: filtered,
                                resolutions: appState.auditResolutions,
                                suggestions: appState.auditSuggestions,
                                reader: appState.activeReader,
                                revision: appState.auditRevision,
                                selectedID: appState.auditSelectedRowID,
                                language: appState.language,
                                palette: palette,
                                isAIConfigured: appState.isAIConfigured,
                                onSelect: { id in
                                    appState.auditSelectedRowID = id
                                    queryNoteDraft = appState.auditResolutions[id]?.note ?? ""
                                },
                                onAcceptSuggested: { row, target in
                                    guard let verified = AuditRowActionPolicy.suggestedTarget(
                                        for: row,
                                        aiSuggestion: appState.auditSuggestions[row.id],
                                        localAlternative: target.source == .local ? target.llt : nil,
                                        reader: appState.activeReader
                                    ) else { return }
                                    applyAuditDecision(audit: audit, ids: [row.id], lltCode: verified.lltCode, note: verified.defaultNote())
                                },
                                onConfirmOriginal: { row in
                                    guard AuditRowActionPolicy.canConfirmOriginal(for: row),
                                          let orig = AuditRowActionPolicy.originalCode(for: row) else { return }
                                    applyAuditDecision(audit: audit, ids: [row.id], lltCode: orig, note: "确认原编码")
                                },
                                onRecode: { row in
                                    openAuditRecode(row: row, audit: audit)
                                },
                                onRequestAI: { row in
                                    appState.auditSelectedRowID = row.id
                                    triggerAuditAI(row: row)
                                },
                                onQuery: { row in
                                    let note = appState.auditResolutions[row.id]?.note ?? ""
                                    applyAuditDecision(audit: audit, ids: [row.id], lltCode: nil, note: note.isEmpty ? "请核查原记录" : note)
                                },
                                onSaveDecision: { row in
                                    saveAuditDecisionToStore(row: row, audit: audit, note: appState.auditResolutions[row.id]?.note ?? "审核确认")
                                },
                                onUndoResolution: { row in
                                    undoSingleAuditResolution(rowID: row.id, audit: audit)
                                },
                                onLocateInTree: { row in
                                    let resolvedTerm = appState.auditResolutions[row.id]?.lltCode.flatMap {
                                        appState.activeReader?.term(code: $0, level: .llt)
                                    }
                                    if let llt = resolvedTerm ?? row.llt {
                                        appState.navigate(to: .term(llt), from: .locateInTree)
                                    }
                                },
                                onCopyVerbatimAndFindings: { row in
                                    copyAuditSummary(row)
                                },
                                onCopyOriginalCode: { row in
                                    let text = row.submittedLLT.map(String.init) ?? row.original.keys.sorted().compactMap { k in
                                        row.original[k].map { "\(cleanAuditFieldLabel(k))=\($0)" }
                                    }.joined(separator: " · ")
                                    appState.copyToPasteboard(text, toastMessage: "已复制原编码")
                                }
                            )

                            Divider().overlay(palette.borderSubtle)
                            auditStatusBar(total: audit.rows.count, visible: filtered.count, rows: audit.rows)
                        }
                    }
                }
                .padding(.leading, AppPalette.outerPadding)
                .padding(.trailing, selectedRow != nil ? 0 : AppPalette.outerPadding)
                .padding(.bottom, AppPalette.outerPadding)

                if let row = selectedRow {
                    SplitResizeHandle(
                        onDrag: { delta in
                            if inspectorDragStart == nil { inspectorDragStart = effInspW }
                            if let start = inspectorDragStart {
                                appState.codingInspectorWidth = min(max(310, start - Double(delta)), maxInspW)
                            }
                        },
                        onEnd: { inspectorDragStart = nil }
                    )
                    .padding(.bottom, AppPalette.outerPadding)

                    auditInspector(row: row, audit: audit)
                        .frame(width: effInspW)
                        .padding(.trailing, AppPalette.outerPadding)
                        .padding(.bottom, AppPalette.outerPadding)
                }
            }
        }
    }

    private func auditInspector(row: AuditRow, audit: AuditEngine) -> some View {
        let resolution = appState.auditResolutions[row.id]
        let aiSuggestion = appState.auditSuggestions[row.id]
        let suggestedTarget = AuditRowActionPolicy.suggestedTarget(
            for: row,
            aiSuggestion: aiSuggestion,
            reader: appState.activeReader
        )
        let canConfirmOrig = AuditRowActionPolicy.canConfirmOriginal(for: row)
        let canSaveDecision = AuditRowActionPolicy.canSaveDecision(
            for: row,
            resolution: resolution,
            reader: appState.activeReader
        )
        return DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        if row.risk != .ok {
                            SeverityBadge(severity: row.risk.severity, text: row.risk.rawValue)
                        }
                        Text(row.domain.shortBadge)
                            .font(AppPalette.codeFont(size: 11, weight: .semibold))
                            .foregroundStyle(palette.inkMuted)
                        Text("\(row.id.sheet) 第 \(row.id.row) 行")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                        Spacer()
                        GhostActionButton(icon: "xmark", help: "收起 (Esc)") {
                            appState.auditSelectedRowID = nil
                        }
                    }

                    Text(row.rawTerm.isEmpty ? "（无原话）" : row.rawTerm)
                        .font(AppPalette.sectionFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("清单原编码")
                            .font(AppPalette.microFont(weight: .semibold))
                            .foregroundStyle(palette.inkMuted)
                        DataReadingSurface(cornerRadius: AppPalette.radiusSM, subtle: true) {
                            VStack(alignment: .leading, spacing: 4) {
                                if row.original.isEmpty {
                                    Text("未提供编码字段")
                                        .font(AppPalette.compactFont())
                                        .foregroundStyle(palette.semantic(.p1).fg)
                                } else {
                                    ForEach(row.original.keys.sorted(), id: \.self) { k in
                                        HStack {
                                            Text(cleanAuditFieldLabel(k))
                                                .font(AppPalette.codeFont(size: 10.5))
                                                .foregroundStyle(palette.inkMuted)
                                            Spacer()
                                            Text(row.original[k] ?? "")
                                                .font(AppPalette.compactFont(weight: .medium))
                                                .foregroundStyle(palette.inkPrimary)
                                        }
                                    }
                                }
                            }
                            .padding(10)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前词典实查")
                            .font(AppPalette.microFont(weight: .semibold))
                            .foregroundStyle(palette.inkMuted)
                        DataReadingSurface(cornerRadius: AppPalette.radiusSM, subtle: true) {
                            VStack(alignment: .leading, spacing: 5) {
                                if let llt = row.llt {
                                    Text("LLT \(llt.codeText) · \(llt.displayPrimary(language: appState.language))")
                                        .font(AppPalette.compactFont(weight: .semibold))
                                        .foregroundStyle(palette.textAccent)
                                } else if row.candidates.count > 1 {
                                    Text("匹配到 \(row.candidates.count) 个同名 LLT")
                                        .font(AppPalette.compactFont(weight: .medium))
                                        .foregroundStyle(palette.semantic(.p2).fg)
                                } else {
                                    Text("未解析出唯一有效 LLT")
                                        .font(AppPalette.compactFont())
                                        .foregroundStyle(palette.semantic(.p0).fg)
                                }
                                if let pt = row.pt {
                                    Text("PT \(pt.codeText) · \(pt.displayPrimary(language: appState.language))")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkBody)
                                }
                                if let soc = row.soc {
                                    Text("SOC \(soc.codeText) · \(soc.displayPrimary(language: appState.language))")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if !row.findings.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("核查发现")
                                .font(AppPalette.microFont(weight: .semibold))
                                .foregroundStyle(palette.inkMuted)
                            ForEach(Array(row.findings.enumerated()), id: \.offset) { _, f in
                                HStack(spacing: 6) {
                                    SeverityBadge(severity: f.risk.severity, text: f.risk.rawValue)
                                    Text(f.reason)
                                        .font(AppPalette.compactFont())
                                        .foregroundStyle(palette.inkPrimary)
                                }
                            }
                        }
                    }

                    // AI Review Card
                    if let ai = aiSuggestion {
                        let pt = appState.activeReader?.term(code: ai.llt.parentPT, level: .pt)
                        let soc = pt.flatMap { appState.activeReader?.term(code: $0.primarySOC, level: .soc) }
                        DataReadingSurface(cornerRadius: AppPalette.radiusSM) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    SeverityBadge(severity: .p3, text: "AI 复核建议")
                                    Text(ai.modelName)
                                        .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                                        .foregroundStyle(palette.inkBody)
                                    Text("\(Int((ai.confidence * 100).rounded()))%")
                                        .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                                        .foregroundStyle(palette.textAccent)
                                    Spacer()
                                    Text("\(ai.firstTokenMS)/\(ai.totalMS) ms")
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
                                }
                                if !ai.rationale.isEmpty {
                                    Text(ai.rationale)
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkBody)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                HStack(spacing: 6) {
                                    if let target = suggestedTarget {
                                        PrimaryActionButton(title: "采纳 AI 建议 (\(target.codeText))", icon: "checkmark", compact: true) {
                                            applyAuditDecision(audit: audit, ids: [row.id], lltCode: target.lltCode, note: target.defaultNote())
                                        }
                                    } else if canConfirmOrig, ai.llt.code == AuditRowActionPolicy.originalCode(for: row) {
                                        PrimaryActionButton(title: "确认原编码 (\(ai.llt.codeText))", icon: "checkmark", compact: true) {
                                            applyAuditDecision(audit: audit, ids: [row.id], lltCode: ai.llt.code, note: "确认原编码（AI 核对一致）")
                                        }
                                    } else {
                                        PrimaryActionButton(title: "一键采纳", icon: "checkmark", compact: true, isEnabled: false) {}
                                    }
                                    SecondaryActionButton(title: "修改编码", icon: "pencil", compact: true) {
                                        openAuditRecode(row: row, audit: audit, preselectedLLT: ai.llt, defaultNote: ai.rationale)
                                    }
                                }
                            }
                            .padding(10)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("质疑批注")
                            .font(AppPalette.microFont(weight: .semibold))
                            .foregroundStyle(palette.inkMuted)
                        TextField("", text: $queryNoteDraft, prompt: Text(""))
                            .textFieldStyle(.plain)
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkPrimary)
                            .highContrastPlaceholder("输入给数据管理员的质疑说明…", isEmpty: queryNoteDraft.isEmpty, font: AppPalette.compactFont())
                            .padding(.horizontal, 9)
                            .frame(height: AppPalette.formControlHeight)
                            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))
                    }

                    if let resolution {
                        let sev: SeverityLevel = {
                            switch resolution.kind {
                            case .confirmed: return .ok
                            case .changed: return .p2
                            case .query: return .p1
                            }
                        }()
                        HStack(spacing: 8) {
                            SeverityBadge(
                                severity: sev,
                                text: resolution.kind.rawValue + (resolution.lltCode.map { " · \($0)" } ?? "")
                            )
                            GhostActionButton("撤销本行处置", icon: "arrow.uturn.backward") {
                                undoSingleAuditResolution(rowID: row.id, audit: audit)
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        SecondaryActionButton(
                            title: suggestedTarget?.menuTitle ?? "采纳建议编码",
                            compact: true,
                            isEnabled: suggestedTarget != nil
                        ) {
                            guard let target = suggestedTarget else { return }
                            applyAuditDecision(
                                audit: audit,
                                ids: [row.id],
                                lltCode: target.lltCode,
                                note: target.defaultNote(userDraft: queryNoteDraft)
                            )
                        }
                        SecondaryActionButton(
                            title: "确认原编码",
                            compact: true,
                            isEnabled: canConfirmOrig
                        ) {
                            guard canConfirmOrig, let orig = AuditRowActionPolicy.originalCode(for: row) else { return }
                            applyAuditDecision(
                                audit: audit,
                                ids: [row.id],
                                lltCode: orig,
                                note: queryNoteDraft.isEmpty ? "确认原编码" : queryNoteDraft
                            )
                        }
                    }

                    HStack(spacing: 6) {
                        SecondaryActionButton(title: "修改编码", compact: true) {
                            openAuditRecode(row: row, audit: audit)
                        }
                        SecondaryActionButton(title: "标记质疑", compact: true, tint: palette.semantic(.p1).fg) {
                            applyAuditDecision(audit: audit, ids: [row.id], lltCode: nil, note: queryNoteDraft.isEmpty ? "请核查原记录" : queryNoteDraft)
                        }
                    }

                    HStack(spacing: 8) {
                        SecondaryActionButton(
                            title: aiRequestingRowID == row.id ? "复核中…" : (appState.isAIConfigured ? "发起 AI 复核" : "AI 复核 · 需配置 AI"),
                            icon: "sparkles",
                            compact: true,
                            tint: appState.isAIConfigured ? nil : palette.inkBody,
                            isEnabled: !row.rawTerm.isEmpty && aiRequestingRowID != row.id
                        ) {
                            triggerAuditAI(row: row)
                        }

                        GhostActionButton(
                            "存入决策库",
                            icon: "bookmark",
                            tint: palette.textAccent,
                            isEnabled: canSaveDecision
                        ) {
                            saveAuditDecisionToStore(row: row, audit: audit, note: queryNoteDraft.isEmpty ? "审核确认" : queryNoteDraft)
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: - Consistency Pane (with clickable count drill-down & native right-click menu)
    private func consistencyPane(audit: AuditEngine) -> some View {
        let groups = appState.auditConsistencyGroups
        let byCode = groups.filter { $0.kind == .differentCodes }
        let byTerm = groups.filter { $0.kind == .differentTerms }

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if groups.isEmpty {
                    DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 30))
                                .foregroundStyle(palette.semantic(.ok).fg)
                            Text("未发现同词异码或同码异词")
                                .font(AppPalette.sectionFont(weight: .semibold))
                        }
                        .padding(40)
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    consistencySection(title: "同词异码", groups: byCode, audit: audit)
                    consistencySection(title: "同码异词", groups: byTerm, audit: audit)
                }
            }
            .padding(.horizontal, AppPalette.outerPadding)
            .padding(.bottom, AppPalette.outerPadding)
        }
    }

    private func consistencySection(title: String, groups: [ConsistencyGroup], audit: AuditEngine) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(title)（\(groups.count) 组）")
                .font(AppPalette.sectionFont(weight: .semibold))
                .foregroundStyle(palette.inkPrimary)

            if groups.isEmpty {
                Text("无冲突分组")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
            } else {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    let presentation = AuditConsistencyGroupPresentation.make(
                        group: group,
                        rows: audit.rows,
                        resolutions: appState.auditResolutions,
                        reader: appState.activeReader,
                        language: appState.language
                    )
                    DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top, spacing: 8) {
                                Text(group.domain.shortBadge)
                                    .font(AppPalette.codeFont(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.textAccent)
                                Text(presentation.title)
                                    .font(AppPalette.bodyFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button {
                                    jumpToConsistencyGroup(group, title: presentation.title)
                                } label: {
                                    SeverityBadge(severity: .p2, text: "\(group.ids.count) 行")
                                }
                                .buttonStyle(.plain)
                                .help("点击在逐行核查中定位这 \(group.ids.count) 行")
                                Spacer()
                            }

                            HStack(spacing: 6) {
                                if presentation.allowsUnify {
                                    ForEach(presentation.unifyCandidateCodes, id: \.self) { code in
                                        let name = appState.activeReader?.term(code: code, level: .llt)?.displayPrimary(language: appState.language) ?? String(code)
                                        SecondaryActionButton(title: "统一为 \(name) (\(String(code)))", compact: true) {
                                            applyAuditDecision(audit: audit, ids: Set(group.ids), lltCode: code, note: "一致性核查统一编码")
                                        }
                                    }
                                } else {
                                    SecondaryActionButton(
                                        title: "前往逐行核查逐条改码",
                                        icon: "arrow.right.circle",
                                        compact: true
                                    ) {
                                        jumpToConsistencyGroup(group, title: presentation.title)
                                    }
                                }
                            }
                        }
                        .padding(12)
                    }
                    .contextMenu {
                        if presentation.allowsUnify {
                            ForEach(presentation.unifyCandidateCodes, id: \.self) { code in
                                let name = appState.activeReader?.term(code: code, level: .llt)?.displayPrimary(language: appState.language) ?? String(code)
                                Button("统一为 \(name) (\(String(code)))") {
                                    applyAuditDecision(audit: audit, ids: Set(group.ids), lltCode: code, note: "一致性核查统一编码")
                                }
                            }
                            if !presentation.unifyCandidateCodes.isEmpty { Divider() }
                            Button("在逐行核查中定位这 \(group.ids.count) 行") {
                                jumpToConsistencyGroup(group, title: presentation.title)
                            }
                        } else {
                            Button("前往逐行核查逐条改码") {
                                jumpToConsistencyGroup(group, title: presentation.title)
                            }
                        }
                        Button("复制冲突摘要") {
                            let detailText: String
                            if presentation.allowsUnify {
                                detailText = "候选 LLT: \(presentation.unifyCandidateCodes.map(String.init).joined(separator: ", "))"
                            } else {
                                let sanitizedTerms = presentation.conflictingRawTerms.map { sanitizedVerbatim($0) }.joined(separator: " / ")
                                detailText = "原话: \(sanitizedTerms)"
                            }
                            let summary = "\(group.kind.labelZh) · \(group.domain.shortBadge) · \(sanitizedVerbatim(presentation.title)) · 涉及 \(group.ids.count) 行 · \(detailText)"
                            appState.copyToPasteboard(summary, toastMessage: "已复制冲突摘要")
                        }
                    }
                }
            }
        }
    }

    private func auditVersionMismatchBanner(audit: AuditEngine) -> some View {
        let p0 = palette.semantic(.p0)
        let boundVer = audit.dictionary.version
        let activeVer = appState.activeIdentity?.version ?? ""
        let reasonText = activeVer == boundVer
            ? "当前活动词典与审核导入时词典包签名不一致，请切回原词典包"
            : "当前活动词典为 MedDRA \(activeVer)，请切回原版本后再导出或修改"
        return HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(p0.fg)
            Text("此审核清单绑定 MedDRA \(boundVer) · \(reasonText)")
                .font(AppPalette.compactFont(weight: .medium))
                .foregroundStyle(p0.fg)
                .lineLimit(1)
            Spacer()
            SecondaryActionButton(title: "切回 \(boundVer)", icon: "arrow.uturn.backward", tint: p0.fg) {
                appState.switchBackToVersion(boundVer, preferredSignature: audit.dictionary.sourceSignature)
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

    private func jumpToConsistencyGroup(_ group: ConsistencyGroup, title: String) {
        appState.auditConsistencyFilter = (title: title, ids: Set(group.ids))
        appState.auditRiskFilter = .all
        appState.auditResolvedOnlyFilter = false
        appState.auditViewMode = .rowCheck
        appState.auditSelectedRowID = group.ids.first
        appState.auditRevision &+= 1
    }

    // MARK: - Cutoff Diff Tab
    private var cutoffDiffPane: some View {
        VStack(spacing: 12) {
            if let diffSummary = appState.coding.diffSummary {
                CodingBaselineSummaryBar(
                    appState: appState,
                    diffSummary: diffSummary,
                    boundVersion: appState.coding.boundDictionary?.version ?? "",
                    isLocked: appState.isCodingLocked
                )
                .padding(.horizontal, AppPalette.outerPadding)
            }

            DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 28))
                        .foregroundStyle(palette.inkMuted)
                    Text(appState.coding.hasActiveSession ? "导入上轮编码清单与当前批量编码会话对比" : "请先在「批量编码」中导入当前清单")
                        .font(AppPalette.sectionFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    HStack(spacing: 10) {
                        if appState.coding.hasActiveSession {
                            PrimaryActionButton(title: "选择上轮清单", icon: "doc.badge.plus", form: true) {
                                appState.chooseBaselineFile()
                            }
                        } else {
                            PrimaryActionButton(title: "前往批量编码", icon: "tablecells", form: true) {
                                appState.switchWorkspace(to: .coding)
                            }
                        }
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, AppPalette.outerPadding)
            .padding(.bottom, AppPalette.outerPadding)
        }
    }

    private func cleanAuditFieldLabel(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\s*\[\d+\]$"#, with: "", options: .regularExpression)
    }

    // Clickable bottom status bar (P0 / P1 / P2 / 已处置 all filter and select first row!)
    private func auditStatusBar(total: Int, visible: Int, rows: [AuditRow]) -> some View {
        let p0 = rows.filter { $0.risk == .p0 }.count
        let p1 = rows.filter { $0.risk == .p1 }.count
        let p2 = rows.filter { $0.risk == .p2 }.count
        let resolvedCount = appState.auditResolutions.count

        func applyFilter(risk: AuditRiskFilter, resolvedOnly: Bool = false) {
            appState.auditConsistencyFilter = nil
            appState.auditResolvedOnlyFilter = resolvedOnly
            appState.auditRiskFilter = risk
            appState.auditSelectedRowID = appState.auditRows(in: .filtered).first?.id
            appState.auditRevision &+= 1
        }

        return HStack(spacing: 8) {
            auditCountButton("共 \(total) 行", active: appState.auditRiskFilter == .all && !appState.auditResolvedOnlyFilter) {
                applyFilter(risk: .all)
            }
            if p0 > 0 {
                Text("·").font(AppPalette.codeFont(size: 11)).foregroundStyle(palette.inkMuted)
                auditCountButton("\(CodingRisk.p0.shortClinicalLabelZh) \(p0)", active: appState.auditRiskFilter == .p0, tint: palette.semantic(.p0).fg) {
                    applyFilter(risk: .p0)
                }
            }
            if p1 > 0 {
                Text("·").font(AppPalette.codeFont(size: 11)).foregroundStyle(palette.inkMuted)
                auditCountButton("\(CodingRisk.p1.shortClinicalLabelZh) \(p1)", active: appState.auditRiskFilter == .p1, tint: palette.semantic(.p1).fg) {
                    applyFilter(risk: .p1)
                }
            }
            if p2 > 0 {
                Text("·").font(AppPalette.codeFont(size: 11)).foregroundStyle(palette.inkMuted)
                auditCountButton("\(CodingRisk.p2.shortClinicalLabelZh) \(p2)", active: appState.auditRiskFilter == .p2, tint: palette.semantic(.p2).fg) {
                    applyFilter(risk: .p2)
                }
            }
            if resolvedCount > 0 {
                Text("·").font(AppPalette.codeFont(size: 11)).foregroundStyle(palette.inkMuted)
                auditCountButton("已处置 \(resolvedCount)", active: appState.auditResolvedOnlyFilter, tint: palette.semantic(.ok).fg) {
                    applyFilter(risk: .all, resolvedOnly: true)
                }
            }
            Spacer()
            if visible != total {
                Text("当前显示 \(visible) 行")
                    .font(AppPalette.codeFont(size: 11))
                    .foregroundStyle(palette.inkMuted)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(palette.dataSubtle)
    }

    private func auditCountButton(_ text: String, active: Bool, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(AppPalette.codeFont(size: 11, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? palette.textAccent : (tint ?? palette.inkMuted))
        }
        .buttonStyle(.plain)
        .help("点击筛选并选中首条记录")
    }

    // MARK: - Helpers & Actions
    private func countForRiskFilter(_ f: AuditRiskFilter, rows: [AuditRow]) -> Int {
        switch f {
        case .all: return rows.count
        case .actionable: return rows.filter { $0.risk != .ok }.count
        case .p0: return rows.filter { $0.risk == .p0 }.count
        case .p1: return rows.filter { $0.risk == .p1 }.count
        case .p2: return rows.filter { $0.risk == .p2 }.count
        case .ok: return rows.filter { $0.risk == .ok }.count
        }
    }

    private func triggerAuditAI(row: AuditRow) {
        guard appState.isAIConfigured else {
            appState.openAISettings()
            return
        }
        aiRequestingRowID = row.id
        Task {
            do {
                let suggestion = try await appState.requestAuditAI(rowID: row.id)
                await MainActor.run {
                    aiRequestingRowID = nil
                    if suggestion != nil {
                        appState.auditRevision &+= 1
                    }
                    appState.showToast(suggestion != nil ? "已完成 AI 复核" : "AI 未返回可用建议", severity: suggestion != nil ? .ok : .p2)
                }
            } catch LLMClient.Failure.confirmation {
                await MainActor.run {
                    aiRequestingRowID = nil
                    appState.handleColdLoadConfirmation {
                        self.triggerAuditAI(row: row)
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

    private func applyAuditDecision(audit: AuditEngine, ids: Set<ReviewRowID>, lltCode: UInt32?, note: String) {
        Task {
            do {
                try await audit.apply(ids: ids, lltCode: lltCode, note: note)
                let res = await audit.resolutions
                let groups = await audit.consistency()
                await MainActor.run {
                    guard appState.audit === audit else { return }
                    appState.auditUndoBatches.append(Array(ids))
                    appState.auditResolutions = res
                    appState.auditConsistencyGroups = groups
                    appState.auditRevision &+= 1
                    appState.showToast(lltCode == nil ? "已标记待质疑" : "已更新 \(ids.count) 行", severity: .ok)
                }
            } catch {
                await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
            }
        }
    }

    private func undoSingleAuditResolution(rowID: ReviewRowID, audit: AuditEngine) {
        Task {
            let existing = await audit.resolutions[rowID]
            guard existing != nil else { return }
            let beforeRev = await audit.editRevision
            await audit.undoResolution(id: rowID)
            let afterRev = await audit.editRevision
            guard afterRev != beforeRev else { return }
            let res = await audit.resolutions
            let groups = await audit.consistency()
            await MainActor.run {
                guard appState.audit === audit else { return }
                if let i = appState.auditUndoBatches.lastIndex(where: { $0.contains(rowID) }),
                   let j = appState.auditUndoBatches[i].firstIndex(of: rowID) {
                    appState.auditUndoBatches[i].remove(at: j)
                    if appState.auditUndoBatches[i].isEmpty {
                        appState.auditUndoBatches.remove(at: i)
                    }
                }
                appState.auditResolutions = res
                appState.auditConsistencyGroups = groups
                appState.auditRevision &+= 1
                appState.showToast("已撤销本行处置", severity: .p3)
            }
        }
    }

    private func undoLastAuditAction() {
        guard let audit = appState.audit else { return }
        Task {
            let beforeRev = await audit.editRevision
            await audit.undo()
            let afterRev = await audit.editRevision
            guard afterRev != beforeRev else { return }
            let res = await audit.resolutions
            let groups = await audit.consistency()
            await MainActor.run {
                guard appState.audit === audit else { return }
                if !appState.auditUndoBatches.isEmpty {
                    appState.auditUndoBatches.removeLast()
                }
                appState.auditResolutions = res
                appState.auditConsistencyGroups = groups
                appState.auditRevision &+= 1
                appState.showToast("已撤销上一步", severity: .p3)
            }
        }
    }

    private func saveAuditDecisionToStore(row: AuditRow, audit: AuditEngine, note: String) {
        Task {
            do {
                try await audit.saveDecision(id: row.id, to: appState.decisionStore, rationale: note)
                await MainActor.run {
                    guard appState.audit === audit else { return }
                    appState.notifyDecisionStoreChanged()
                    appState.showToast("已存入决策库", severity: .ok)
                }
            } catch let conflict as DecisionConflict {
                appState.presentGlobalConflict(.conflict(existing:conflict.existing,proposed:conflict.proposed))
            } catch {
                await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
            }
        }
    }

    private func copyAuditSummary(_ row: AuditRow) {
        let verbatim = sanitizedVerbatim(row.rawTerm)
        let findings = row.findings.map(\.reason).joined(separator: "、")
        let termPart: String = {
            guard let llt = row.llt else { return row.submittedLLT.map { "原 LLT \($0)" } ?? "无有效 LLT" }
            let path = appState.activeReader?.pathsPage(for: llt, offset: 0, limit: 1).items.first
            return formatTermSummary(term: llt, path: path)
        }()
        let line = [verbatim, termPart, findings.isEmpty ? "无异常" : "发现：\(findings)"].joined(separator: " · ")
        appState.copyToPasteboard(line, toastMessage: "已复制原话与审核发现")
    }

    private func openAuditRecode(row: AuditRow, audit: AuditEngine, preselectedLLT: MedDRATerm? = nil, defaultNote: String? = nil) {
        appState.auditRecodeTarget = RecodeTarget(
            termID: "\(row.id.sheet):\(row.id.row):\(row.id.group)",
            rawTerm: row.rawTerm,
            codingType: row.domain,
            decision: nil,
            suggestion: nil,
            preselectedLLT: preselectedLLT,
            initialLLTCode: row.llt?.code,
            initialNote: defaultNote ?? queryNoteDraft,
            titleOverride: "修改编码",
            onSaveOverride: { lltCode, _, note in
                do {
                    try await audit.apply(ids: [row.id], lltCode: lltCode, note: note)
                    let res = await audit.resolutions
                    let groups = await audit.consistency()
                    await MainActor.run {
                        guard appState.audit === audit else { return }
                        appState.auditUndoBatches.append([row.id])
                        appState.auditResolutions = res
                        appState.auditConsistencyGroups = groups
                        appState.auditRevision &+= 1
                        appState.showToast("已修改为 LLT \(String(lltCode))", severity: .ok)
                    }
                    return true
                } catch {
                    await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
                    return false
                }
            }
        )
    }

    private var auditExportSheet: some View {
        Group {
            if let receipt = auditExportReceipt {
                ExportCompletionCard(
                    receipt: receipt,
                    isPartialScope: auditExportWasPartial,
                    onContinueReview: {
                        appState.showAuditExportSheet = false
                    },
                    onImportNext: {
                        appState.showAuditExportSheet = false
                        DispatchQueue.main.async {
                            appState.importAuditFile()
                        }
                    }
                )
                .onAppear {
                    appState.dismissToast()
                    appState.lastAIBatch = nil
                }
            } else {
                auditExportConfigBody
            }
        }
        .padding(20)
        .frame(width: 540)
        .background(palette.canvas)
    }

    private var auditExportConfigBody: some View {
        let filteredRows = appState.auditRows(in: .filtered)
        let domainRows = appState.auditRows(in: .domain)
        let allRows = appState.auditRows(in: .all)

        var rangeItems: [SegmentedItem<CodingState.ResultRange>] = [
            SegmentedItem(value: .filtered, title: "当前筛选", count: filteredRows.count)
        ]
        if let d = appState.auditDomainFilter {
            rangeItems.append(SegmentedItem(value: .domain, title: "\(d.chineseShortName)全部", count: domainRows.count))
        }
        rangeItems.append(SegmentedItem(value: .all, title: "全部审核结果", count: allRows.count))

        let effectiveRange: CodingState.ResultRange = (auditExportRange == .domain && appState.auditDomainFilter == nil) ? .filtered : auditExportRange
        let targetRows = appState.auditRows(in: effectiveRange)
        let p0 = targetRows.filter { $0.risk == .p0 }.count
        let p1 = targetRows.filter { $0.risk == .p1 }.count
        let p2 = targetRows.filter { $0.risk == .p2 }.count
        let ok = targetRows.filter { $0.risk == .ok }.count
        let queryCount = targetRows.filter { appState.auditResolutions[$0.id]?.query == true }.count
        let scopeText: String = {
            switch effectiveRange {
            case .filtered: return "当前筛选 \(targetRows.count) 行"
            case .domain:
                let d = appState.auditDomainFilter.map { "\($0.shortBadge) 域" } ?? "全部域"
                return "\(d)全部 \(targetRows.count) 行"
            default: return "全部审核结果 \(targetRows.count) 行"
            }
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("导出审核报告")
                    .font(AppPalette.titleFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                SeverityBadge(severity: .p3, text: scopeText)
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") {
                    appState.showAuditExportSheet = false
                }
            }

            RefinedSegmentedControl(
                items: rangeItems,
                selection: $auditExportRange
            )
            .accessibilityIdentifier("audit.export.rangePicker")

            DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("审核明细 (audit_report.csv)")
                            .font(AppPalette.bodyFont(weight: .medium))
                        Spacer()
                        Text("\(targetRows.count) 行")
                            .font(AppPalette.codeFont(size: 12, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                    }
                    Text("含 \(CodingRisk.p0.shortClinicalLabelZh) \(p0) · \(CodingRisk.p1.shortClinicalLabelZh) \(p1) · \(CodingRisk.p2.shortClinicalLabelZh) \(p2) · 核查一致 \(ok)")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                    HStack {
                        Text("质疑清单 (queries.csv)")
                            .font(AppPalette.bodyFont(weight: .medium))
                        Spacer()
                        Text("\(queryCount) 行")
                            .font(AppPalette.codeFont(size: 12, weight: .semibold))
                            .foregroundStyle(queryCount > 0 ? palette.semantic(.p1).fg : palette.inkMuted)
                    }
                }
                .padding(14)
            }

            Text(targetRows.isEmpty
                 ? "当前所选范围暂无可导出的审核记录，请切换范围或调整筛选条件。"
                 : "将导出本次范围快照（\(targetRows.count) 行）至新建报告目录，不会覆盖已有文件。")
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkMuted)

            HStack {
                Spacer()
                SecondaryActionButton(title: "取消", form: true) {
                    appState.showAuditExportSheet = false
                }
                PrimaryActionButton(title: "导出报告目录", icon: "folder.badge.plus", form: true, isEnabled: !targetRows.isEmpty) {
                    let exportIDs = Set(targetRows.map(\.id))
                    exportAuditBundle(ids: exportIDs)
                }
            }
        }
    }

    private func exportAuditBundle(ids: Set<ReviewRowID>) {
        guard let audit = appState.audit, !ids.isEmpty else { return }
        let fullExport = ids == Set(audit.rows.map(\.id))
        let panel = NSSavePanel()
        let baseName = (appState.auditSourceFilename as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(baseName)-审核报告"
        panel.title = "导出审核报告目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                if fullExport {
                    let receipt = try await appState.exportAndContinue(kind: .audit, to: url)
                    await MainActor.run {
                        appState.dismissToast()
                        appState.lastAIBatch = nil
                        auditExportWasPartial = false
                        auditExportReceipt = receipt
                    }
                } else {
                    let actions = await audit.resolutions
                    let revision = await audit.editRevision
                    try await audit.export(to: url, ids: ids)
                    let unresolved = audit.rows.filter { ids.contains($0.id) && $0.risk != .ok && actions[$0.id] == nil }.count
                    let queries = ids.filter { actions[$0]?.query == true }.count
                    await MainActor.run {
                        appState.dismissToast()
                        appState.lastAIBatch = nil
                        auditExportWasPartial = true
                        auditExportReceipt = ExportReceipt(
                            kind: .audit,
                            directory: url,
                            formalCount: ids.count,
                            exceptionCount: unresolved,
                            queryCount: queries,
                            ignoredCount: 0,
                            revision: revision
                        )
                    }
                }
            } catch {
                await MainActor.run {
                    appState.showToast(error.localizedDescription, severity: .p0)
                }
            }
        }
    }
}
