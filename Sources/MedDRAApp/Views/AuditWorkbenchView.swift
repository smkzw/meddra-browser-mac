import MedDRACore
import SwiftUI
import UniformTypeIdentifiers

/// ⌘4 编码审核: Dual-mode (8-digit code + term name) audit workbench + consistency unification + cutoff diff.
struct AuditWorkbenchView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @State private var queryNoteDraft = ""
    @State private var consistencySelectionKey: String? = nil
    @State private var consistencyTargetCodeText = ""
    @State private var inspectorDragStart: Double?
    @State private var showAuditExportSheet = false
    @State private var auditExportRange: CodingState.ResultRange = .filtered

    var body: some View {
        VStack(spacing: 0) {
            pageHeader

            if appState.auditViewMode == .cutoffDiff {
                cutoffDiffPane
            } else if let audit = appState.audit {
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
        .sheet(isPresented: $showAuditExportSheet) {
            auditExportSheet
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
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

                if !appState.auditSourceFilename.isEmpty && appState.auditViewMode != .cutoffDiff {
                    Text(appState.auditSourceFilename)
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        } trailing: {
            HStack(spacing: 8) {
                SecondaryActionButton(title: "导入清单", icon: "square.and.arrow.down") {
                    importAuditFile()
                }
                .accessibilityIdentifier("audit.importButton")

                if appState.audit != nil && appState.auditViewMode != .cutoffDiff {
                    GhostActionButton("撤销", icon: "arrow.uturn.backward", compact: false) {
                        undoLastAuditAction()
                    }
                    PrimaryActionButton(title: "导出审核报告", icon: "square.and.arrow.up") {
                        auditExportRange = .filtered
                        showAuditExportSheet = true
                    }
                    .accessibilityIdentifier("audit.exportButton")
                }
            }
        }
    }

    private var emptyAuditView: some View {
        VStack {
            Spacer()
            GlassSurface(.card, cornerRadius: AppPalette.radiusLG, shadowEnabled: true) {
                VStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: AppPalette.radiusLG, style: .continuous)
                            .fill(palette.primaryTint)
                            .frame(width: 56, height: 56)
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(palette.textAccent)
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
                            importAuditFile()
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
                    // Single-row 30pt filter bar
                    HStack(spacing: 6) {
                        ForEach(AuditRiskFilter.allCases) { f in
                            let active = appState.auditRiskFilter == f
                            let count = countForRiskFilter(f, rows: domainRows)
                            Button {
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
                                            .foregroundStyle(active ? palette.textAccent : palette.inkTertiary)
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
                            TextField("搜索原话 / 码…", text: $appState.auditSearch)
                                .textFieldStyle(.plain)
                                .font(AppPalette.compactFont())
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
                                revision: appState.auditRevision,
                                selectedID: appState.auditSelectedRowID,
                                language: appState.language,
                                palette: palette,
                                onSelect: { id in
                                    appState.auditSelectedRowID = id
                                    queryNoteDraft = appState.auditResolutions[id]?.note ?? ""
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

                    // Side-by-side comparison cards: Original vs Dictionary lookup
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

                    VStack(alignment: .leading, spacing: 6) {
                        Text("质疑批注")
                            .font(AppPalette.microFont(weight: .semibold))
                            .foregroundStyle(palette.inkMuted)
                        TextField("输入给数据管理员的质疑说明…", text: $queryNoteDraft)
                            .textFieldStyle(.plain)
                            .font(AppPalette.compactFont())
                            .padding(.horizontal, 9)
                            .frame(height: AppPalette.formControlHeight)
                            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))
                    }

                    if let resolution {
                        SeverityBadge(
                            severity: resolution.query ? .p1 : .p2,
                            text: resolution.query ? "已标记待质疑" : "已调整为 \(resolution.lltCode.map(String.init) ?? "")"
                        )
                    }

                    HStack(spacing: 6) {
                        if let llt = row.llt, llt.current {
                            SecondaryActionButton(title: "采纳建议", compact: true) {
                                applyAuditDecision(audit: audit, ids: [row.id], lltCode: llt.code, note: queryNoteDraft)
                            }
                        }
                        SecondaryActionButton(title: "修改编码", compact: true) {
                            openAuditRecode(row: row, audit: audit)
                        }
                        SecondaryActionButton(title: "标记质疑", compact: true, tint: palette.semantic(.p1).fg) {
                            applyAuditDecision(audit: audit, ids: [row.id], lltCode: nil, note: queryNoteDraft.isEmpty ? "请核查原记录" : queryNoteDraft)
                        }
                    }

                    GhostActionButton("存入决策库", icon: "bookmark", tint: palette.textAccent) {
                        Task {
                            do {
                                try await audit.saveDecision(id: row.id, to: appState.decisionStore, rationale: queryNoteDraft.isEmpty ? "审核确认" : queryNoteDraft)
                                await MainActor.run {
                                    appState.notifyDecisionStoreChanged()
                                    appState.showToast("已存入决策库", severity: .ok)
                                }
                            } catch {
                                await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: - Consistency Pane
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
                ForEach(Array(groups.enumerated()), id: \.offset) { idx, group in
                    let members = audit.rows.filter { group.ids.contains($0.id) }
                    let uniqueLLTs = Array(Set(members.compactMap { $0.submittedLLT ?? $0.llt?.code })).sorted()
                    DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(group.domain.shortBadge)
                                    .font(AppPalette.codeFont(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.textAccent)
                                Text(members.first?.rawTerm ?? "—")
                                    .font(AppPalette.bodyFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                SeverityBadge(severity: .p2, text: "\(group.ids.count) 行")
                                Spacer()
                            }

                            HStack(spacing: 6) {
                                ForEach(uniqueLLTs, id: \.self) { code in
                                    let name = appState.activeReader?.term(code: code, level: .llt)?.displayPrimary(language: appState.language) ?? String(code)
                                    SecondaryActionButton(title: "统一为 \(name) (\(String(code)))", compact: true) {
                                        applyAuditDecision(audit: audit, ids: Set(group.ids), lltCode: code, note: "一致性核查统一编码")
                                    }
                                }
                            }
                        }
                        .padding(12)
                    }
                }
            }
        }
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
                        .foregroundStyle(palette.inkTertiary)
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

    private func auditStatusBar(total: Int, visible: Int, rows: [AuditRow]) -> some View {
        let p0 = rows.filter { $0.risk == .p0 }.count
        let p1 = rows.filter { $0.risk == .p1 }.count
        let p2 = rows.filter { $0.risk == .p2 }.count
        var parts = ["共 \(total) 行"]
        if p0 > 0 { parts.append("P0 \(p0)") }
        if p1 > 0 { parts.append("P1 \(p1)") }
        if p2 > 0 { parts.append("P2 \(p2)") }
        if !appState.auditResolutions.isEmpty { parts.append("已处置 \(appState.auditResolutions.count)") }
        return HStack {
            Text(parts.joined(separator: " · "))
                .font(AppPalette.codeFont(size: 11))
                .foregroundStyle(palette.inkMuted)
            Spacer()
            if visible != total {
                Text("当前显示 \(visible) 行")
                    .font(AppPalette.codeFont(size: 11))
                    .foregroundStyle(palette.inkTertiary)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(palette.dataSubtle)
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

    private func importAuditFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "xlsx") ?? .data,
            UTType(filenameExtension: "xlsm") ?? .data,
            .commaSeparatedText,
            .tabSeparatedText
        ]
        panel.title = "导入已编码清单"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        appState.isStartingAudit = true
        appState.auditError = nil
        Task {
            do {
                let doc = try await Task.detached(priority: .userInitiated) {
                    try ListingParser.parse(url: url)
                }.value
                let defaultSheets = doc.defaultAuditSelection()
                if defaultSheets.isEmpty || (doc.focusGroup.auditCoreSheets.count > 1 && doc.summaries.count > 1) {
                    appState.coding.document = doc
                    appState.coding.mapperMode = .auditImport
                    appState.coding.showColumnMapper = true
                    appState.isStartingAudit = false
                    return
                }
                appState.auditSourceFilename = doc.sourceFilename
                try await appState.startAudit(document: doc, sheets: defaultSheets)
                if let audit = appState.audit {
                    appState.auditResolutions = await audit.resolutions
                    appState.auditConsistencyGroups = await audit.consistency()
                    appState.auditSelectedRowID = audit.rows.first(where: { $0.risk != .ok })?.id ?? audit.rows.first?.id
                    appState.auditRevision &+= 1
                }
            } catch {
                appState.auditError = error.localizedDescription
                appState.showToast(error.localizedDescription, severity: .p0)
            }
            appState.isStartingAudit = false
        }
    }

    private func applyAuditDecision(audit: AuditEngine, ids: Set<ReviewRowID>, lltCode: UInt32?, note: String) {
        Task {
            do {
                try await audit.apply(ids: ids, lltCode: lltCode, note: note)
                let res = await audit.resolutions
                let groups = await audit.consistency()
                await MainActor.run {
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

    private func undoLastAuditAction() {
        guard let audit = appState.audit else { return }
        Task {
            await audit.undo()
            let res = await audit.resolutions
            let groups = await audit.consistency()
            await MainActor.run {
                appState.auditResolutions = res
                appState.auditConsistencyGroups = groups
                appState.auditRevision &+= 1
                appState.showToast("已撤销上一步", severity: .p3)
            }
        }
    }

    private func openAuditRecode(row: AuditRow, audit: AuditEngine) {
        appState.auditRecodeTarget = RecodeTarget(
            termID: "\(row.id.sheet):\(row.id.row):\(row.id.group)",
            rawTerm: row.rawTerm,
            codingType: row.domain,
            decision: nil,
            suggestion: nil,
            initialLLTCode: row.llt?.code,
            initialNote: queryNoteDraft,
            titleOverride: "修改编码",
            onSaveOverride: { lltCode, _, note in
                do {
                    try await audit.apply(ids: [row.id], lltCode: lltCode, note: note)
                    let res = await audit.resolutions
                    let groups = await audit.consistency()
                    await MainActor.run {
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
        let filteredRows = appState.auditRows(in: .filtered)
        let domainRows = appState.auditRows(in: .domain)
        let allRows = appState.auditRows(in: .all)

        var rangeItems: [SegmentedItem<CodingState.ResultRange>] = [
            SegmentedItem(value: .filtered, title: "当前筛选", count: filteredRows.count)
        ]
        if let d = appState.auditDomainFilter {
            rangeItems.append(SegmentedItem(value: .domain, title: "\(d.shortBadge) 域全部", count: domainRows.count))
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
                    showAuditExportSheet = false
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
                    Text("含 P0 \(p0) · P1 \(p1) · P2 \(p2) · 通过 \(ok)")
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
                    showAuditExportSheet = false
                }
                PrimaryActionButton(title: "导出报告目录", icon: "folder.badge.plus", form: true) {
                    let exportIDs = Set(targetRows.map(\.id))
                    exportAuditBundle(ids: exportIDs)
                }
                .disabled(targetRows.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 540)
        .background(palette.canvas)
    }

    private func exportAuditBundle(ids: Set<ReviewRowID>) {
        guard let audit = appState.audit, !ids.isEmpty else { return }
        let panel = NSSavePanel()
        let baseName = (appState.auditSourceFilename as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(baseName)-审核报告"
        panel.title = "导出审核报告目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await audit.export(to: url, ids: ids)
                await MainActor.run {
                    showAuditExportSheet = false
                    appState.showToast("已导出 audit_report.csv（\(ids.count) 行）与 queries.csv", severity: .ok)
                }
            } catch {
                await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
            }
        }
    }
}
