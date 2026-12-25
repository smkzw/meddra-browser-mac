import MedDRACore
import SwiftUI

/// Streamlined Column Mapper Sheet (60-sheet EDC understandable in 2 seconds, 1-click "开始编码").
struct ColumnMapperSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

    @State private var enabledSheets: Set<String> = []
    @State private var selectedColumns: [ColumnReference: CodingType] = [:]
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
                let defaultCoreSheets = isAuditMode ? focus.auditCoreSheets : focus.codingCoreSheets
                let defaultCoreNames = Set(defaultCoreSheets.map(\.name))
                let modeCollapsedSheets = doc.summaries.filter { !defaultCoreNames.contains($0.name) }
                let visibleCore = defaultCoreSheets + modeCollapsedSheets.filter { manuallyAddedSheets.contains($0.name) }
                let remainingCollapsed = modeCollapsedSheets.filter { !manuallyAddedSheets.contains($0.name) }
                let filteredCollapsed = remainingCollapsed.filter { sheet in
                    let q = collapsedSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return q.isEmpty || sheet.name.lowercased().contains(q)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if visibleCore.isEmpty {
                            Text(isAuditMode
                                 ? "未检测到包含已有编码列的工作表，请在下方展开工作表手动勾选。"
                                 : "未自动识别到待编码列，请在下方展开工作表手动勾选。")
                                .font(AppPalette.bodyFont())
                                .foregroundStyle(palette.inkMuted)
                                .padding(14)
                        } else {
                            ForEach(visibleCore, id: \.name) { sheet in
                                if isAuditMode {
                                    auditSheetCard(sheet: sheet, samplesMap: focus.samples)
                                } else {
                                    coreSheetCard(sheet: sheet, doc: doc, samplesMap: focus.samples)
                                }
                            }
                        }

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
                                        Text(collapsedToggleTitle(count: remainingCollapsed.count))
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
                                            TextField("", text: $collapsedSearch, prompt: Text(""))
                                                .textFieldStyle(.plain)
                                                .font(AppPalette.compactFont())
                                                .foregroundStyle(palette.inkPrimary)
                                                .highContrastPlaceholder("筛选工作表名…", isEmpty: collapsedSearch.isEmpty, font: AppPalette.compactFont())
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
            let overrides = doc.map { activeOverrides(in: $0) } ?? []
            let activeSheetCount = isAuditMode ? enabledSheets.count : Set(overrides.map(\.sheetName)).count
            HStack {
                Text(footerSummary(activeSheetCount: activeSheetCount, columnCount: overrides.count))
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
                Spacer()
                SecondaryActionButton(title: "取消", form: true) {
                    appState.coding.cancelColumnMapper()
                    dismiss()
                }
                PrimaryActionButton(
                    title: primaryCTATitle(activeSheetCount: activeSheetCount, columnCount: overrides.count),
                    icon: isAuditMode ? "checkmark.shield" : "bolt.fill",
                    form: true,
                    isEnabled: !(isAuditMode
                                 ? (enabledSheets.isEmpty || appState.isStartingAudit)
                                 : (overrides.isEmpty || appState.coding.isImporting))
                ) {
                    submitMapping()
                }
                .accessibilityIdentifier("mapper.startButton")
            }
            .padding(14)
            .background(palette.dataSubtle)
        }
        .frame(width: 780, height: 560)
        .background(palette.canvas)
        .onAppear { seedFromDocument() }
    }

    private func collapsedToggleTitle(count: Int) -> String {
        if isAuditMode {
            return showCollapsedSheets
                ? "收起其余 \(count) 张工作表"
                : "其余 \(count) 张未检测到已有编码列的工作表（点击展开）"
        }
        return showCollapsedSheets
            ? "收起其余 \(count) 张工作表"
            : "其余 \(count) 张未识别到编码列的工作表（点击展开）"
    }

    private func footerSummary(activeSheetCount: Int, columnCount: Int) -> String {
        if isAuditMode {
            return "已启用 \(activeSheetCount) 张工作表 · 隐私字段自动跳过"
        }
        return "已启用 \(activeSheetCount) 张工作表 · \(columnCount) 列待编码 · 隐私字段自动跳过"
    }

    private func primaryCTATitle(activeSheetCount: Int, columnCount: Int) -> String {
        if isAuditMode {
            return appState.isStartingAudit ? "正在核查…" : "开始审核（\(activeSheetCount) 张表）"
        }
        if appState.coding.isImporting { return "正在编码…" }
        if columnCount > activeSheetCount {
            return "开始编码（\(columnCount) 列）"
        }
        return "开始编码（\(activeSheetCount) 张表）"
    }

    private func disabledPillBadge() -> some View {
        Text("未启用")
            .font(AppPalette.microFont(weight: .medium))
            .foregroundStyle(palette.inkMuted)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(palette.dataSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 0.75))
    }

    private func auditSheetCard(sheet: SheetSummary, samplesMap: [ColumnReference: [String]]) -> some View {
        let isEnabled = enabledSheets.contains(sheet.name)
        let codingCols = sheet.columns.filter { !$0.isSensitive && $0.role == .existingCoding }
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)

        return VStack(alignment: .leading, spacing: 8) {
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
                            .foregroundStyle(isEnabled ? palette.inkPrimary : palette.inkMuted)
                        Text("约 \(sheet.dataRowCount) 行")
                            .font(AppPalette.codeFont(size: 11))
                            .foregroundStyle(palette.inkMuted)
                    }
                }
                .toggleStyle(.checkbox)

                if !isEnabled {
                    disabledPillBadge()
                }
                Spacer()
                if !codingCols.isEmpty {
                    SeverityBadge(severity: .p3, text: "\(codingCols.count) 列已有编码")
                }
            }

            if codingCols.isEmpty {
                Text("未检测到标准编码列（手动选入）")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(codingCols, id: \.index) { col in
                        let ref = ColumnReference(sheetName: sheet.name, columnIndex: col.index)
                        let samples = samplesMap[ref] ?? []
                        HStack(spacing: 8) {
                            Text(columnLabel(col, in: sheet))
                                .font(AppPalette.microFont(weight: .medium))
                                .foregroundStyle(isEnabled ? palette.inkPrimary : palette.inkMuted)
                                .padding(.horizontal, 7)
                                .frame(height: 24)
                                .background(isEnabled ? palette.dataSubtle : palette.dataSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(palette.borderSubtle, lineWidth: 0.75))

                            ForEach(Array(samples.prefix(3).enumerated()), id: \.offset) { _, s in
                                Text(s)
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(isEnabled ? palette.inkBody : palette.inkMuted)
                                    .lineLimit(1)
                                    .padding(.horizontal, 7)
                                    .frame(height: 24)
                                    .background(isEnabled ? palette.dataSubtle : palette.dataSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(isEnabled ? palette.dataSurface : palette.dataSubtle, in: shape)
        .overlay(
            shape.strokeBorder(isEnabled ? palette.borderStrong : palette.borderSubtle, lineWidth: isEnabled ? 0.95 : 0.75)
        )
    }

    private func coreSheetCard(sheet: SheetSummary, doc: ListingDocument, samplesMap: [ColumnReference: [String]]) -> some View {
        let isEnabled = enabledSheets.contains(sheet.name)
        let nonSensitiveCols = sheet.columns.filter { !$0.isSensitive }
        let selectedInSheet = nonSensitiveCols.filter {
            selectedColumns[ColumnReference(sheetName: sheet.name, columnIndex: $0.index)] != nil
        }
        let suggestedIndices = sheet.suggestedColumns.map(\.columnIndex)
        let selectedIndices = selectedInSheet.map(\.index)
        let listedSet = Set(suggestedIndices).union(selectedIndices)
        let listedCols = nonSensitiveCols.filter { listedSet.contains($0.index) }
        let addableCols = nonSensitiveCols.filter {
            selectedColumns[ColumnReference(sheetName: sheet.name, columnIndex: $0.index)] == nil
        }
        let sheetMetas = nonSensitiveCols.filter { metaSet.contains(ColumnReference(sheetName: sheet.name, columnIndex: $0.index)) }
        let isExpanded = expandedColumnsSheets.contains(sheet.name)
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)

        return VStack(alignment: .leading, spacing: 10) {
            // Row 1: Checkbox + Sheet Name + Row Count + multi-column badge + "+ 添加原话列"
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
                            .foregroundStyle(isEnabled ? palette.inkPrimary : palette.inkMuted)
                        Text("约 \(sheet.dataRowCount) 行")
                            .font(AppPalette.codeFont(size: 11))
                            .foregroundStyle(palette.inkMuted)
                    }
                }
                .toggleStyle(.checkbox)

                if !isEnabled {
                    disabledPillBadge()
                }

                if selectedInSheet.count > 1 {
                    SeverityBadge(severity: .p3, text: "\(selectedInSheet.count) 列待编码")
                }

                Spacer()

                if !addableCols.isEmpty {
                    CleanDropdownButton {
                        ForEach(addableCols, id: \.index) { col in
                            Button(columnLabel(col, in: sheet)) {
                                let ref = ColumnReference(sheetName: sheet.name, columnIndex: col.index)
                                selectedColumns[ref] = col.suggestedCodingType ?? .other
                                enabledSheets.insert(sheet.name)
                            }
                        }
                    } label: {
                        ToolbarDropdownLabel(title: "+ 添加原话列", showsChevron: false)
                    }
                }
            }

            // Row 2: Verbatim column rows (supports multiple domains/columns per sheet + selectionHint)
            if listedCols.isEmpty {
                HStack(spacing: 8) {
                    Text("尚未选择原话列，点击右侧「选择原话列」手动指定。")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                    Spacer()
                    if !nonSensitiveCols.isEmpty {
                        CleanDropdownButton {
                            ForEach(nonSensitiveCols, id: \.index) { col in
                                Button(columnLabel(col, in: sheet)) {
                                    let ref = ColumnReference(sheetName: sheet.name, columnIndex: col.index)
                                    selectedColumns[ref] = col.suggestedCodingType ?? .other
                                    enabledSheets.insert(sheet.name)
                                }
                            }
                        } label: {
                            ToolbarDropdownLabel(title: "选择原话列", active: isEnabled)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(listedCols, id: \.index) { col in
                        let ref = ColumnReference(sheetName: sheet.name, columnIndex: col.index)
                        let colDomain = selectedColumns[ref]
                        let isColChecked = colDomain != nil
                        let displayDomain = colDomain ?? col.suggestedCodingType ?? .other
                        let samples = samplesMap[ref] ?? []
                        let baseDomains: [CodingType] = [.ae, .mh, .sh, .pr, .allergy, .ds, .other]
                        let domainChoices = baseDomains.contains(displayDomain) ? baseDomains : baseDomains + [displayDomain]

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Toggle(isOn: Binding(
                                    get: { isColChecked },
                                    set: { on in
                                        if on {
                                            selectedColumns[ref] = col.suggestedCodingType ?? .other
                                            enabledSheets.insert(sheet.name)
                                        } else {
                                            selectedColumns.removeValue(forKey: ref)
                                        }
                                    }
                                )) {
                                    Text(columnLabel(col, in: sheet))
                                        .font(AppPalette.compactFont(weight: .medium))
                                        .foregroundStyle(isEnabled && isColChecked ? palette.inkPrimary : palette.inkMuted)
                                        .lineLimit(1)
                                }
                                .toggleStyle(.checkbox)
                                .frame(minWidth: 132, maxWidth: 210, alignment: .leading)

                                CleanDropdownButton {
                                    ForEach(domainChoices, id: \.self) { t in
                                        Button {
                                            selectedColumns[ref] = t
                                            enabledSheets.insert(sheet.name)
                                        } label: {
                                            HStack {
                                                Text(t.labelZh)
                                                if displayDomain == t && isColChecked { Image(systemName: "checkmark") }
                                            }
                                        }
                                    }
                                } label: {
                                    ToolbarDropdownLabel(title: displayDomain.labelZh, active: isEnabled && isColChecked, minWidth: 126)
                                }
                                .disabled(!isColChecked)

                                if !samples.isEmpty {
                                    HStack(spacing: 4) {
                                        ForEach(Array(samples.prefix(3).enumerated()), id: \.offset) { _, s in
                                            Text(s)
                                                .font(AppPalette.microFont())
                                                .foregroundStyle(isEnabled ? palette.inkBody : palette.inkMuted)
                                                .lineLimit(1)
                                                .padding(.horizontal, 7)
                                                .frame(height: 24)
                                                .background(isEnabled ? palette.dataSubtle : palette.dataSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                            }

                            if let hint = col.selectionHint {
                                HStack(spacing: 5) {
                                    Image(systemName: "info.circle")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(palette.semantic(.p2).fg)
                                    Text("\(hint)，如仅作检验项目可取消勾选")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.leading, 22)
                            }
                        }
                    }
                }
            }

            // Row 3: Compact metadata chips + bidirectional expand/collapse button
            HStack(spacing: 6) {
                Text("附带列")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
                    .frame(width: 44, alignment: .leading)

                if sheetMetas.isEmpty {
                    Text("无")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                } else {
                    Text(sheetMetas.prefix(5).map { cleanColumnTitle($0.name) }.joined(separator: " · ") + (sheetMetas.count > 5 ? " 等 \(sheetMetas.count) 列" : ""))
                        .font(AppPalette.microFont())
                        .foregroundStyle(isEnabled ? palette.inkBody : palette.inkMuted)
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
                        .foregroundStyle(palette.textAccentHover)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(palette.primaryTint.opacity(0.6), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
            }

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
                            Text(columnLabel(col, in: sheet))
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkBody)
                                .lineLimit(1)
                        }
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(14)
        .background(isEnabled ? palette.dataSurface : palette.dataSubtle, in: shape)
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

    private func columnLabel(_ col: ListingColumn, in sheet: SheetSummary) -> String {
        let base = cleanColumnTitle(col.name)
        let dupCount = sheet.columns.filter { !$0.isSensitive && cleanColumnTitle($0.name) == base }.count
        if dupCount > 1, let oid = col.oid, !oid.isEmpty, oid != base {
            return "\(base) (\(oid))"
        }
        return base
    }

    private func activeOverrides(in doc: ListingDocument) -> [ColumnOverride] {
        var result: [ColumnOverride] = []
        for sheet in doc.summaries where enabledSheets.contains(sheet.name) {
            for col in sheet.columns where !col.isSensitive {
                let ref = ColumnReference(sheetName: sheet.name, columnIndex: col.index)
                if let domain = selectedColumns[ref] {
                    result.append(ColumnOverride(sheetName: sheet.name, columnIndex: col.index, codingType: domain))
                }
            }
        }
        return result
    }

    private func seedFromDocument() {
        guard let doc = appState.coding.document else { return }
        if isAuditMode {
            enabledSheets = doc.defaultAuditSelection()
            selectedColumns = [:]
            metaSet = []
            manuallyAddedSheets = []
            showCollapsedSheets = doc.focusGroup.auditCoreSheets.isEmpty
            return
        }

        let codingCoreNames = Set(doc.focusGroup.codingCoreSheets.map(\.name))
        if appState.coding.mapperMode == .reconfigureCurrentFile, !appState.coding.columnOverrides.isEmpty {
            let validNonSensitive = Set(doc.summaries.flatMap { sheet in
                sheet.columns.filter { !$0.isSensitive }.map { ColumnReference(sheetName: sheet.name, columnIndex: $0.index) }
            })
            var restoredCols: [ColumnReference: CodingType] = [:]
            var restoredSheets = Set<String>()
            var restoredManual = Set<String>()
            for ov in appState.coding.columnOverrides where validNonSensitive.contains(ov.reference) {
                restoredCols[ov.reference] = ov.codingType
                restoredSheets.insert(ov.sheetName)
                if !codingCoreNames.contains(ov.sheetName) {
                    restoredManual.insert(ov.sheetName)
                }
            }
            if !restoredCols.isEmpty {
                selectedColumns = restoredCols
                enabledSheets = restoredSheets
                manuallyAddedSheets = restoredManual
                metaSet = Set(appState.coding.selectedMetaColumns.filter { validNonSensitive.contains($0) })
                showCollapsedSheets = false
                return
            }
        }

        let defaults = doc.defaultCodingSelection()
        selectedColumns = Dictionary(uniqueKeysWithValues: defaults.map { ($0.reference, $0.codingType) })
        enabledSheets = codingCoreNames
        manuallyAddedSheets = []
        metaSet = Set(doc.suggestedMetaColumns)
        showCollapsedSheets = doc.focusGroup.codingCoreSheets.isEmpty
    }

    private func submitMapping() {
        guard let doc = appState.coding.document else { return }
        if isAuditMode {
            let sheets = enabledSheets
            Task {
                appState.isStartingAudit = true
                appState.auditSourceFilename = doc.sourceFilename
                do {
                    let pendingURL = appState.coding.pendingDocumentURL ?? appState.auditLastListingURL
                    try await appState.startAudit(document: doc, sheets: sheets)
                    appState.auditLastListingURL = pendingURL
                    if let activeID = appState.taskShelf.active[.audit], let pendingURL {
                        appState.sessionSourceURLs[activeID] = pendingURL
                    }
                    if let audit = appState.audit {
                        appState.auditResolutions = await audit.resolutions
                        appState.auditConsistencyGroups = await audit.consistency()
                        appState.auditSelectedRowID = audit.rows.first(where: { $0.risk != .ok })?.id ?? audit.rows.first?.id
                        appState.auditRevision &+= 1
                    }
                    appState.coding.showColumnMapper = false
                    appState.coding.document = nil
                    appState.coding.pendingDocumentURL = nil
                    appState.activeTab = .audit
                    appState.showToast("审核完成", severity: .ok)
                    dismiss()
                } catch {
                    appState.auditError = error.localizedDescription
                    appState.showToast(error.localizedDescription, severity: .p0)
                }
                appState.isStartingAudit = false
            }
            return
        }

        let overrides = activeOverrides(in: doc)
        let activeSheetNames = Set(overrides.map(\.sheetName))
        let metas = metaSet.filter { activeSheetNames.contains($0.sheetName) }.sorted {
            ($0.sheetName, $0.columnIndex) < ($1.sheetName, $1.columnIndex)
        }
        Task {
            await appState.applyColumnMapping(overrides: overrides, metaColumns: metas)
            dismiss()
        }
    }
}
