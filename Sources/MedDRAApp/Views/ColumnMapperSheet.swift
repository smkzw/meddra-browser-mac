import MedDRACore
import SwiftUI

/// Streamlined Column Mapper Sheet (60-sheet EDC understandable in 2 seconds, 1-click "开始编码").
struct ColumnMapperSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

    @State private var enabledSheets: Set<String> = []
    @State private var primaryColumnBySheet: [String: ColumnReference] = [:]
    @State private var domainBySheet: [String: CodingType] = [:]
    @State private var metaSet: Set<ColumnReference> = []
    @State private var expandedColumnsSheets: Set<String> = []
    @State private var showCollapsedSheets = false
    @State private var collapsedSearch = ""
    @State private var manuallyAddedSheets: Set<String> = []

    private var isAuditMode: Bool {
        appState.coding.mapperMode == .auditImport
    }

    var body: some View {
        let doc = appState.coding.document

        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isAuditMode ? "选择审核表单" : "确认待编码列")
                        .font(AppPalette.titleFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    if let doc {
                        Text("\(doc.sourceFilename) · 共 \(doc.summaries.count) 张工作表")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                }
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") {
                    appState.coding.cancelColumnMapper()
                    dismiss()
                }
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            if let doc {
                let focus = doc.focusGroup
                let visibleCore = focus.coreSheets + focus.collapsedSheets.filter { manuallyAddedSheets.contains($0.name) }
                let remainingCollapsed = focus.collapsedSheets.filter { !manuallyAddedSheets.contains($0.name) }
                let filteredCollapsed = remainingCollapsed.filter { sheet in
                    let q = collapsedSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return q.isEmpty || sheet.name.lowercased().contains(q)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if visibleCore.isEmpty {
                            Text("未自动识别到待编码列，请在下方展开工作表手动勾选。")
                                .font(AppPalette.bodyFont())
                                .foregroundStyle(palette.inkMuted)
                                .padding(14)
                        } else {
                            ForEach(visibleCore, id: \.name) { sheet in
                                coreSheetCard(sheet: sheet, doc: doc, samplesMap: focus.samples)
                            }
                        }

                        // Collapsible footer row for the remaining 50+ irrelevant sheets (bidirectional toggle!)
                        if !remainingCollapsed.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Button {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        showCollapsedSheets.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: showCollapsedSheets ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(palette.inkMuted)
                                        Text(showCollapsedSheets
                                             ? "收起其余 \(remainingCollapsed.count) 张工作表"
                                             : "其余 \(remainingCollapsed.count) 张未识别到编码列的工作表（点击展开）")
                                            .font(AppPalette.compactFont(weight: .medium))
                                            .foregroundStyle(palette.inkBody)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 34)
                                    .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
                                            .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("mapper.collapsedToggle")

                                if showCollapsedSheets {
                                    VStack(alignment: .leading, spacing: 8) {
                                        let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                                        HStack(spacing: 6) {
                                            Image(systemName: "magnifyingglass")
                                                .font(.system(size: 11))
                                                .foregroundStyle(palette.inkMuted)
                                            TextField("筛选工作表名…", text: $collapsedSearch)
                                                .textFieldStyle(.plain)
                                                .font(AppPalette.compactFont())
                                        }
                                        .padding(.horizontal, 9)
                                        .frame(height: AppPalette.toolbarControlHeight)
                                        .background(palette.dataSurface, in: shape)
                                        .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))

                                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], spacing: 6) {
                                            ForEach(filteredCollapsed, id: \.name) { sheet in
                                                Button {
                                                    manuallyAddedSheets.insert(sheet.name)
                                                    enabledSheets.insert(sheet.name)
                                                    if domainBySheet[sheet.name] == nil {
                                                        domainBySheet[sheet.name] = .other
                                                    }
                                                    if primaryColumnBySheet[sheet.name] == nil,
                                                       let first = sheet.columns.first(where: { !$0.isSensitive }) {
                                                        primaryColumnBySheet[sheet.name] = ColumnReference(sheetName: sheet.name, columnIndex: first.index)
                                                    }
                                                } label: {
                                                    HStack(spacing: 4) {
                                                        Image(systemName: "plus.circle")
                                                            .font(.system(size: 10.5))
                                                            .foregroundStyle(palette.textAccent)
                                                        Text(sheet.name)
                                                            .font(AppPalette.microFont(weight: .medium))
                                                            .foregroundStyle(palette.inkPrimary)
                                                            .lineLimit(1)
                                                        Spacer()
                                                    }
                                                    .padding(.horizontal, 8)
                                                    .frame(height: 28)
                                                    .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                            .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                                                    )
                                                }
                                                .buttonStyle(.plain)
                                            }
                                        }
                                    }
                                    .padding(10)
                                    .background(palette.dataSubtle.opacity(0.6), in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                    .padding(16)
                }
            } else {
                Spacer()
                Text("未持有原始表格，请重新导入清单。")
                    .font(AppPalette.bodyFont())
                    .foregroundStyle(palette.inkMuted)
                Spacer()
            }

            Divider().overlay(palette.borderSubtle)

            // Footer: Single amber primary CTA
            let selectedCount = enabledSheets.count
            HStack {
                Text("已启用 \(selectedCount) 张工作表 · 隐私字段自动跳过")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
                Spacer()
                SecondaryActionButton(title: "取消", form: true) {
                    appState.coding.cancelColumnMapper()
                    dismiss()
                }
                PrimaryActionButton(
                    title: primaryCTATitle(selectedCount: selectedCount),
                    icon: isAuditMode ? "checkmark.shield" : "bolt.fill",
                    form: true
                ) {
                    submitMapping()
                }
                .disabled(selectedCount == 0 || appState.coding.isImporting || appState.isStartingAudit)
                .accessibilityIdentifier("mapper.startButton")
            }
            .padding(14)
            .background(palette.dataSubtle)
        }
        .frame(width: 780, height: 560)
        .background(palette.canvas)
        .onAppear { seedFromDocument() }
    }

    private func primaryCTATitle(selectedCount: Int) -> String {
        if isAuditMode {
            return appState.isStartingAudit ? "正在核查…" : "开始审核（\(selectedCount) 张表）"
        }
        return appState.coding.isImporting ? "正在编码…" : "开始编码（\(selectedCount) 张表）"
    }

    private func coreSheetCard(sheet: SheetSummary, doc: ListingDocument, samplesMap: [ColumnReference: [String]]) -> some View {
        let isEnabled = enabledSheets.contains(sheet.name)
        let domain = domainBySheet[sheet.name] ?? .other
        let selectedRef = primaryColumnBySheet[sheet.name]
        let nonSensitiveCols = sheet.columns.filter { !$0.isSensitive }
        let selectedCol = nonSensitiveCols.first(where: { $0.index == selectedRef?.columnIndex })
        let samples = selectedRef.flatMap { samplesMap[$0] } ?? []
        let sheetMetas = nonSensitiveCols.filter { metaSet.contains(ColumnReference(sheetName: sheet.name, columnIndex: $0.index)) }
        let isExpanded = expandedColumnsSheets.contains(sheet.name)
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)

        return VStack(alignment: .leading, spacing: 10) {
            // Row 1: Checkbox + Sheet Name + Row Count + Domain picker
            HStack(spacing: 10) {
                Toggle(isOn: Binding(
                    get: { isEnabled },
                    set: { on in
                        if on { enabledSheets.insert(sheet.name) } else { enabledSheets.remove(sheet.name) }
                    }
                )) {
                    HStack(spacing: 6) {
                        Text(sheet.name)
                            .font(AppPalette.sectionFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("约 \(sheet.dataRowCount) 行")
                            .font(AppPalette.codeFont(size: 11))
                            .foregroundStyle(palette.inkMuted)
                    }
                }
                .toggleStyle(.checkbox)

                Spacer()

                CleanDropdownButton {
                    ForEach([CodingType.ae, .mh, .sh, .pr, .allergy, .ds, .other], id: \.self) { t in
                        Button {
                            domainBySheet[sheet.name] = t
                        } label: {
                            HStack {
                                Text(t.labelZh)
                                if domain == t { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    ToolbarDropdownLabel(title: domain.labelZh, active: isEnabled)
                }
            }

            // Row 2: Verbatim column picker + up to 3 samples
            HStack(spacing: 8) {
                Text("原话列")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
                    .frame(width: 44, alignment: .leading)

                CleanDropdownButton {
                    ForEach(nonSensitiveCols, id: \.index) { col in
                        Button {
                            primaryColumnBySheet[sheet.name] = ColumnReference(sheetName: sheet.name, columnIndex: col.index)
                        } label: {
                            HStack {
                                Text(cleanColumnTitle(col.name))
                                if selectedRef?.columnIndex == col.index { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    ToolbarDropdownLabel(
                        title: selectedCol.map { cleanColumnTitle($0.name) } ?? "选择列",
                        minWidth: 160
                    )
                }

                if !samples.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(samples.prefix(3).enumerated()), id: \.offset) { _, s in
                            Text(s)
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkBody)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .frame(height: 24)
                                .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .opacity(isEnabled ? 1 : 0.45)

            // Row 3: Compact metadata chips + bidirectional expand/collapse button
            HStack(spacing: 6) {
                Text("附带列")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
                    .frame(width: 44, alignment: .leading)

                if sheetMetas.isEmpty {
                    Text("无")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkTertiary)
                } else {
                    Text(sheetMetas.prefix(5).map { cleanColumnTitle($0.name) }.joined(separator: " · ") + (sheetMetas.count > 5 ? " 等 \(sheetMetas.count) 列" : ""))
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkBody)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        if isExpanded {
                            expandedColumnsSheets.remove(sheet.name)
                        } else {
                            expandedColumnsSheets.insert(sheet.name)
                        }
                    }
                } label: {
                    Text(isExpanded ? "收起" : "调整列")
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(palette.textAccent)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(palette.primaryTint.opacity(0.6), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .opacity(isEnabled ? 1 : 0.45)

            if isExpanded {
                Divider().overlay(palette.borderSubtle)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], spacing: 6) {
                    ForEach(nonSensitiveCols, id: \.index) { col in
                        let ref = ColumnReference(sheetName: sheet.name, columnIndex: col.index)
                        let checked = metaSet.contains(ref)
                        Toggle(isOn: Binding(
                            get: { checked },
                            set: { on in
                                if on { metaSet.insert(ref) } else { metaSet.remove(ref) }
                            }
                        )) {
                            Text(cleanColumnTitle(col.name))
                                .font(AppPalette.microFont())
                                .lineLimit(1)
                        }
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(14)
        .background(palette.dataSurface, in: shape)
        .overlay(
            shape.strokeBorder(isEnabled ? palette.borderStrong : palette.borderSubtle, lineWidth: isEnabled ? 0.95 : 0.75)
        )
    }

    private func cleanColumnTitle(_ raw: String) -> String {
        if let paren = raw.range(of: " (") {
            return String(raw[..<paren.lowerBound])
        }
        if let full = raw.range(of: "（") {
            return String(raw[..<full.lowerBound])
        }
        return raw
    }

    private func seedFromDocument() {
        guard let doc = appState.coding.document else { return }
        let suggested = doc.suggestedColumns
        var enabled = Set<String>()
        for sheet in doc.focusGroup.coreSheets {
            enabled.insert(sheet.name)
            if let hit = suggested.first(where: { $0.sheetName == sheet.name }) {
                primaryColumnBySheet[sheet.name] = hit.reference
                domainBySheet[sheet.name] = hit.codingType
            } else if let first = sheet.columns.first(where: { !$0.isSensitive }) {
                primaryColumnBySheet[sheet.name] = ColumnReference(sheetName: sheet.name, columnIndex: first.index)
                domainBySheet[sheet.name] = .other
            }
        }
        enabledSheets = enabled
        metaSet = Set(doc.suggestedMetaColumns.filter { enabled.contains($0.sheetName) })
    }

    private func submitMapping() {
        guard let doc = appState.coding.document else { return }
        if isAuditMode {
            let sheets = enabledSheets
            Task {
                appState.isStartingAudit = true
                appState.auditSourceFilename = doc.sourceFilename
                do {
                    try await appState.startAudit(document: doc, sheets: sheets)
                    if let audit = appState.audit {
                        appState.auditResolutions = await audit.resolutions
                        appState.auditConsistencyGroups = await audit.consistency()
                        appState.auditSelectedRowID = audit.rows.first(where: { $0.risk != .ok })?.id ?? audit.rows.first?.id
                        appState.auditRevision &+= 1
                    }
                    appState.coding.showColumnMapper = false
                    appState.coding.document = nil
                    appState.activeTab = .audit
                    appState.showToast("审核完成", severity: .ok)
                } catch {
                    appState.auditError = error.localizedDescription
                    appState.showToast(error.localizedDescription, severity: .p0)
                }
                appState.isStartingAudit = false
            }
            return
        }

        let overrides = enabledSheets.sorted().compactMap { name -> ColumnOverride? in
            guard let ref = primaryColumnBySheet[name], let domain = domainBySheet[name] else { return nil }
            return ColumnOverride(sheetName: name, columnIndex: ref.columnIndex, codingType: domain)
        }
        let metas = metaSet.filter { enabledSheets.contains($0.sheetName) }.sorted {
            ($0.sheetName, $0.columnIndex) < ($1.sheetName, $1.columnIndex)
        }
        Task {
            await appState.applyColumnMapping(overrides: overrides, metaColumns: metas)
            dismiss()
        }
    }
}
