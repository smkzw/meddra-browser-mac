import MedDRACore
import SwiftUI

/// Unified v2.5 Import Confirmation Sheet: auto-detects 新建编码 vs 医学审核, warns on uncovered auditable columns,
/// supports explicit shared coding-column bindings, automatic project baseline diff, and ERR-01 missing-column focus.
struct ColumnMapperSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

    @State private var selectedMode: WorkbenchMode = .coding
    @State private var detectedMode: WorkbenchMode = .coding
    @State private var modeManuallyToggled = false
    @State private var enabledSheets: Set<String> = []
    @State private var selectedColumns: [ColumnReference: CodingType] = [:]
    @State private var codingColumnBindings: [ColumnReference: Int] = [:] // existingCodingRef -> target verbatim colIndex
    @State private var metaSet: Set<ColumnReference> = []
    @State private var expandedColumnsSheets: Set<String> = []
    @State private var showCollapsedSheets = false
    @State private var collapsedSearch = ""
    @State private var manuallyAddedSheets: Set<String> = []
    @State private var cutDate: Date = Date()
    @State private var batchLabel: String = ""
    @State private var autoCompareBaseline: Bool = true
    @State private var recommendedBaselineLabel: String? = nil
    @State private var isSubmitting = false
    @State private var errorMessage: String? = nil
    @State private var errorSheetTarget: (sheet: String, column: Int?)? = nil
    @State private var highlightedSheetName: String? = nil
    @State private var highlightedColumnRef: ColumnReference? = nil
    @State private var pendingScrollSheet: String? = nil

    var body: some View {
        let doc = appState.coding.document

        VStack(spacing: 0) {
            // Header with unified mode auto-detection segmented toggle
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("确认导入与列映射")
                        .font(AppPalette.titleFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    if let doc {
                        let modeNote: String = {
                            if modeManuallyToggled {
                                return "已手动切换为「\(selectedMode == .review ? "医学审核" : "新建编码")」（默认：\(detectedMode == .review ? "医学审核" : "新建编码")）"
                            }
                            return detectedMode == .review
                                ? "已检测到既有编码列，默认进入「医学审核」"
                                : "未检测到已有非空编码列，默认进入「新建编码」"
                        }()
                        Text("\(doc.sourceFilename) · 共 \(doc.summaries.count) 张工作表 · \(modeNote)")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                            .lineLimit(1)
                    }
                }
                Spacer()
                RefinedSegmentedControl(
                    items: [
                        SegmentedItem(value: WorkbenchMode.coding, title: "新建编码"),
                        SegmentedItem(value: WorkbenchMode.review, title: "医学审核")
                    ],
                    selection: Binding(
                        get: { selectedMode },
                        set: { next in
                            if next != selectedMode {
                                selectedMode = next
                                modeManuallyToggled = true
                                errorMessage = nil
                                errorSheetTarget = nil
                            }
                        }
                    )
                )
                .accessibilityIdentifier("mapper.modeSwitch")

                GhostActionButton(icon: "xmark", help: "关闭") {
                    appState.coding.cancelColumnMapper()
                    dismiss()
                }
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            if let doc {
                let focus = doc.focusGroup
                let defaultCoreNames: Set<String> = Set((selectedMode == .review ? focus.auditCoreSheets : focus.codingCoreSheets).map(\.name))
                let combinedCore = doc.summaries.filter { defaultCoreNames.contains($0.name) || manuallyAddedSheets.contains($0.name) }
                let remainingCollapsed = doc.summaries.filter { !defaultCoreNames.contains($0.name) && !manuallyAddedSheets.contains($0.name) }
                let filteredCollapsed = remainingCollapsed.filter { sheet in
                    let q = collapsedSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return q.isEmpty || sheet.name.lowercased().contains(q)
                }
                let overridesNow = activeOverrides(in: doc)
                let groupsNow = buildGroups()
                let unpairedAll = doc.unpairedCodingColumns(for: overridesNow, bindings: groupsNow)
                let inScopeUnpaired = unpairedAll.filter { enabledSheets.contains($0.sheetName) }.sorted { ($0.sheetName, $0.columnIndex) < ($1.sheetName, $1.columnIndex) }
                let outOfScopeUnpaired = unpairedAll.filter { !enabledSheets.contains($0.sheetName) }.sorted { ($0.sheetName, $0.columnIndex) < ($1.sheetName, $1.columnIndex) }
                let hasCodeOnlyNow = selectedMode == .review && overridesNow.isEmpty && doc.summaries.contains { enabledSheets.contains($0.name) && !$0.populatedCodingColumns.isEmpty }
                let outOfScopeSheetNames = Array(Set(outOfScopeUnpaired.map(\.sheetName))).sorted()
                let uncoveredAuditSheets = doc.summaries.filter { outOfScopeSheetNames.contains($0.name) }

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            // In-scope unpaired non-empty coding columns (blocking, ERR-01 clickable focus)
                            if !inScopeUnpaired.isEmpty && !hasCodeOnlyNow {
                                let p1 = palette.semantic(.p1)
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .font(.system(size: 12))
                                            .foregroundStyle(p1.fg)
                                        Text("所选工作表存在 \(inScopeUnpaired.count) 列未唯一配对的非空已有编码列，请绑定对应原话列后导入：")
                                            .font(AppPalette.microFont(weight: .semibold))
                                            .foregroundStyle(palette.inkPrimary)
                                    }
                                    HStack(spacing: 6) {
                                        ForEach(Array(inScopeUnpaired.prefix(6)), id: \.self) { ref in
                                            let sTitle = doc.summaries.first(where: { $0.name == ref.sheetName })?.columns.first(where: { $0.index == ref.columnIndex }).map { cleanColumnTitle($0.name) } ?? "列 \(ref.columnIndex + 1)"
                                            Button {
                                                focusSheet(ref.sheetName, columnIndex: ref.columnIndex)
                                            } label: {
                                                Text("\(ref.sheetName) · \(sTitle)（第 \(ref.columnIndex + 1) 列）")
                                                    .font(AppPalette.microFont(weight: .medium))
                                                    .foregroundStyle(p1.fg)
                                                    .padding(.horizontal, 8)
                                                    .frame(height: 24)
                                                    .background(palette.dataSurface, in: Capsule())
                                                    .overlay(Capsule().strokeBorder(p1.border, lineWidth: 0.75))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(p1.bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous).strokeBorder(p1.border, lineWidth: 0.85))
                            }

                            // Out-of-scope populated coding columns explicit notice
                            if !outOfScopeUnpaired.isEmpty {
                                let p2 = palette.semantic(.p2)
                                let names = outOfScopeSheetNames.prefix(4).joined(separator: "、")
                                let suffix = outOfScopeSheetNames.count > 4 ? " 等 \(outOfScopeSheetNames.count) 张" : ""
                                HStack(spacing: 8) {
                                    Image(systemName: "info.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(p2.fg)
                                    Text("范围外另有 \(names)\(suffix) 共 \(outOfScopeUnpaired.count) 列含非空已有编码；本次默认不含这些表，请确认取舍或一键纳入。")
                                        .font(AppPalette.microFont(weight: .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(2)
                                    Spacer()
                                    SecondaryActionButton(title: "一键纳入", compact: true) {
                                        for s in uncoveredAuditSheets {
                                            manuallyAddedSheets.insert(s.name)
                                            enabledSheets.insert(s.name)
                                            for ov in s.suggestedColumns {
                                                selectedColumns[ov.reference] = ov.codingType
                                            }
                                        }
                                        selectedMode = .review
                                        modeManuallyToggled = true
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(p2.bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous).strokeBorder(p2.border, lineWidth: 0.75))
                            }

                            // Project batch metadata + automatic baseline diff strip
                            if let project = appState.selectedProject {
                                DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack(spacing: 12) {
                                            HStack(spacing: 6) {
                                                Text("所属项目")
                                                    .font(AppPalette.compactFont(weight: .medium))
                                                    .foregroundStyle(palette.inkMuted)
                                                SeverityBadge(severity: .p3, text: project.studyCode)
                                            }
                                            HStack(spacing: 6) {
                                                Text("切库日期")
                                                    .font(AppPalette.compactFont(weight: .medium))
                                                    .foregroundStyle(palette.inkMuted)
                                                DatePicker("", selection: $cutDate, displayedComponents: .date)
                                                    .labelsHidden()
                                                    .datePickerStyle(.field)
                                                    .frame(height: AppPalette.formControlHeight)
                                            }
                                            HStack(spacing: 6) {
                                                Text("批次名")
                                                    .font(AppPalette.compactFont(weight: .medium))
                                                    .foregroundStyle(palette.inkMuted)
                                                let shape = RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
                                                TextField("", text: $batchLabel, prompt: Text(""))
                                                    .textFieldStyle(.plain)
                                                    .font(AppPalette.compactFont())
                                                    .foregroundStyle(palette.inkPrimary)
                                                    .highContrastPlaceholder("留空默认生成日期切库编号", isEmpty: batchLabel.isEmpty, font: AppPalette.compactFont())
                                                    .padding(.horizontal, 9)
                                                    .frame(height: AppPalette.formControlHeight)
                                                    .background(palette.dataSurface, in: shape)
                                                    .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
                                            }
                                        }

                                        if let baselineName = recommendedBaselineLabel {
                                            Toggle(isOn: $autoCompareBaseline) {
                                                HStack(spacing: 5) {
                                                    Image(systemName: "arrow.left.arrow.right")
                                                        .font(.system(size: 10.5))
                                                        .foregroundStyle(palette.textAccent)
                                                    Text("自动与上一已确认批次「\(baselineName)」执行切库增量对比（沿用未变更签核，聚焦新增与变动项）")
                                                        .font(AppPalette.microFont(weight: .medium))
                                                        .foregroundStyle(palette.inkBody)
                                                }
                                            }
                                            .toggleStyle(.checkbox)
                                            .disabled(true) // Backend automatically binds recommended baseline on project archive
                                        }
                                    }
                                    .padding(11)
                                }
                            }

                            if combinedCore.isEmpty {
                                Text(selectedMode == .review
                                     ? "未检测到包含已有编码列的工作表，请在下方展开工作表手动勾选或切换为「新建编码」。"
                                     : "未自动识别到待编码原话列，请在下方展开工作表手动勾选。")
                                    .font(AppPalette.bodyFont())
                                    .foregroundStyle(palette.inkMuted)
                                    .padding(14)
                            } else {
                                let unpairedRefSet = doc.unpairedCodingColumns(for: overridesNow, bindings: groupsNow)
                                ForEach(combinedCore, id: \.name) { sheet in
                                    sheetCard(sheet: sheet, samplesMap: focus.samples, unpairedRefs: unpairedRefSet)
                                        .id("sheet:\(sheet.name)")
                                }
                            }

                            if !remainingCollapsed.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Button {
                                        withAnimation(.easeOut(duration: 0.16)) { showCollapsedSheets.toggle() }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: showCollapsedSheets ? "chevron.down" : "chevron.right")
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .foregroundStyle(palette.inkMuted)
                                            Text(showCollapsedSheets
                                                 ? "收起其余 \(remainingCollapsed.count) 张工作表"
                                                 : "其余 \(remainingCollapsed.count) 张未默认勾选的工作表（点击展开）")
                                                .font(AppPalette.compactFont(weight: .medium))
                                                .foregroundStyle(palette.inkBody)
                                            Spacer()
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(height: 34)
                                        .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous).strokeBorder(palette.borderSubtle, lineWidth: 0.85))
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
                                                        for ov in sheet.suggestedColumns {
                                                            selectedColumns[ov.reference] = ov.codingType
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
                                                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(palette.borderSubtle, lineWidth: 0.75))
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
                    .onChange(of: pendingScrollSheet) { _, target in
                        guard let target else { return }
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo("sheet:\(target)", anchor: .center)
                        }
                        pendingScrollSheet = nil
                    }
                }
            } else {
                Spacer()
                Text("未持有原始表格，请重新导入清单。")
                    .font(AppPalette.bodyFont())
                    .foregroundStyle(palette.inkMuted)
                Spacer()
            }

            if !appState.isAIConfigured {
                Divider().overlay(palette.borderSubtle)
                AIUnconfiguredNoticeStrip(
                    badgeText: "未配置 AI · 仅本地词典匹配",
                    detailText: "本地词典匹配将照常执行，未命中项可人工改码或稍后配置 AI 补齐。",
                    actionTitle: "前往配置 AI",
                    accessibilityIDPrefix: "mapper.aiUnconfigured"
                ) {
                    appState.coding.cancelColumnMapper()
                    dismiss()
                    appState.openAISettings()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(palette.canvas)
            }

            Divider().overlay(palette.borderSubtle)

            // Footer: ERR-01 clickable missing-column hints + single amber CTA
            let overrides = doc.map { activeOverrides(in: $0) } ?? []
            let groups = buildGroups()
            let inScopeUnpaired = doc.map { d in
                d.unpairedCodingColumns(for: overrides, bindings: groups)
                    .filter { enabledSheets.contains($0.sheetName) }
                    .sorted { ($0.sheetName, $0.columnIndex) < ($1.sheetName, $1.columnIndex) }
            } ?? []
            let missingSheets = doc.map { missingVerbatimSheets(in: $0) } ?? []
            let hasCodeOnlyAudit = selectedMode == .review && overrides.isEmpty && (doc?.summaries.contains(where: { enabledSheets.contains($0.name) && !$0.populatedCodingColumns.isEmpty }) == true)
            let canSubmit = !isSubmitting && (!overrides.isEmpty || hasCodeOnlyAudit) && missingSheets.isEmpty && (inScopeUnpaired.isEmpty || hasCodeOnlyAudit)

            HStack(spacing: 8) {
                if let err = errorMessage {
                    Button {
                        if let t = errorSheetTarget {
                            focusSheet(t.sheet, columnIndex: t.column)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                            Text(errorSheetTarget != nil ? "\(err)（点击定位）" : err)
                                .font(AppPalette.microFont(weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(palette.semantic(.p0).fg)
                    }
                    .buttonStyle(.plain)
                } else if let firstUnpaired = inScopeUnpaired.first, !hasCodeOnlyAudit {
                    Button {
                        focusSheet(firstUnpaired.sheetName, columnIndex: firstUnpaired.columnIndex)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 11))
                            Text("有 \(inScopeUnpaired.count) 列已有编码未配对（点击定位）")
                                .font(AppPalette.microFont(weight: .semibold))
                        }
                        .foregroundStyle(palette.semantic(.p1).fg)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(palette.semantic(.p1).bg, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else if let firstMissing = missingSheets.first {
                    Button {
                        focusSheet(firstMissing)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 11))
                            Text("「\(firstMissing)」尚未选择原话列（点击定位）")
                                .font(AppPalette.microFont(weight: .semibold))
                        }
                        .foregroundStyle(palette.semantic(.p1).fg)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(palette.semantic(.p1).bg, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else if selectedMode == .review && overrides.isEmpty && !hasCodeOnlyAudit {
                    Button {
                        selectedMode = .coding
                    } label: {
                        Text("未检测到已有编码列 · 一键切回「新建编码」")
                            .font(AppPalette.microFont(weight: .semibold))
                            .foregroundStyle(palette.textAccentHover)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("已启用 \(enabledSheets.count) 张工作表 · \(overrides.count) 个目标原话列 · 隐私列自动跳过")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                }

                Spacer()

                SecondaryActionButton(title: "取消", form: true) {
                    appState.coding.cancelColumnMapper()
                    dismiss()
                }
                PrimaryActionButton(
                    title: primaryCTATitle(columnCount: overrides.count, codeOnly: hasCodeOnlyAudit),
                    icon: selectedMode == .review ? "checkmark.shield" : "bolt.fill",
                    form: true,
                    isEnabled: canSubmit
                ) {
                    submitMapping()
                }
                .accessibilityIdentifier("mapper.startButton")
            }
            .padding(14)
            .background(palette.dataSubtle)
        }
        .frame(width: 820, height: 600)
        .background(palette.canvas)
        .onAppear {
            seedFromDocument()
            Task { await loadRecommendedBaseline() }
        }
    }

    private func focusSheet(_ name: String, columnIndex: Int? = nil) {
        if !manuallyAddedSheets.contains(name) {
            manuallyAddedSheets.insert(name)
        }
        highlightedSheetName = name
        highlightedColumnRef = columnIndex.map { ColumnReference(sheetName: name, columnIndex: $0) }
        pendingScrollSheet = name
        Task {
            try? await Task.sleep(for: .milliseconds(2000))
            if highlightedSheetName == name { highlightedSheetName = nil }
            if highlightedColumnRef?.sheetName == name && highlightedColumnRef?.columnIndex == columnIndex {
                highlightedColumnRef = nil
            }
        }
    }

    private func primaryCTATitle(columnCount: Int, codeOnly: Bool) -> String {
        if isSubmitting { return "正在导入并核查…" }
        if selectedMode == .review {
            return codeOnly ? "进入医学审核（纯编码列）" : "进入医学审核（\(columnCount) 列）"
        }
        return "开始新建编码（\(columnCount) 列）"
    }

    private func sheetCard(sheet: SheetSummary, samplesMap: [ColumnReference: [String]], unpairedRefs: Set<ColumnReference>) -> some View {
        let isEnabled = enabledSheets.contains(sheet.name)
        let isHighlighted = highlightedSheetName == sheet.name
        let nonSensitiveCols = sheet.columns.filter { !$0.isSensitive }
        let sensitiveCols = sheet.columns.filter(\.isSensitive)
        let populatedCodingCols = nonSensitiveCols.filter { sheet.populatedCodingColumns.contains($0.index) }
        let existingCodingCols = populatedCodingCols.isEmpty ? nonSensitiveCols.filter { $0.role == .existingCoding } : populatedCodingCols
        let hasUnpairedInSheet = existingCodingCols.contains { unpairedRefs.contains(ColumnReference(sheetName: sheet.name, columnIndex: $0.index)) }
        let selectedInSheet = nonSensitiveCols.filter {
            selectedColumns[ColumnReference(sheetName: sheet.name, columnIndex: $0.index)] != nil
        }
        let listedSet = Set(sheet.suggestedColumns.map(\.columnIndex)).union(selectedInSheet.map(\.index))
        let listedCols = nonSensitiveCols.filter { listedSet.contains($0.index) }
        let addableCols = nonSensitiveCols.filter {
            selectedColumns[ColumnReference(sheetName: sheet.name, columnIndex: $0.index)] == nil
        }
        let isExpanded = expandedColumnsSheets.contains(sheet.name)
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)

        return VStack(alignment: .leading, spacing: 10) {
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
                    Text("未启用")
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(palette.inkMuted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(palette.dataSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.borderSubtle, lineWidth: 0.75))
                }
                if selectedInSheet.count > 1 {
                    SeverityBadge(severity: .p3, text: "\(selectedInSheet.count) 列目标")
                }
                if !existingCodingCols.isEmpty {
                    SeverityBadge(severity: .p2, text: "\(existingCodingCols.count) 列已有编码")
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

            if listedCols.isEmpty {
                HStack(spacing: 8) {
                    Text(existingCodingCols.isEmpty
                         ? "尚未选择原话列，点击右侧手动指定。"
                         : "本表含已有编码列（\(existingCodingCols.count) 列）；如需按原话审核请指定原话列。")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(isHighlighted ? palette.semantic(.p0).fg : palette.inkMuted)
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

                        let isColHighlighted = highlightedColumnRef == ref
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
                                        .foregroundStyle(isColHighlighted ? palette.semantic(.p0).fg : (isEnabled && isColChecked ? palette.inkPrimary : palette.inkMuted))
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
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, isColHighlighted ? 6 : 0)
                            .padding(.vertical, isColHighlighted ? 3 : 0)
                            .background(isColHighlighted ? palette.semantic(.p0).bg : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(isColHighlighted ? palette.semantic(.p0).fg : .clear, lineWidth: isColHighlighted ? 1.2 : 0)
                            )

                            if let hint = col.selectionHint {
                                HStack(spacing: 5) {
                                    Image(systemName: "info.circle")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(palette.semantic(.p2).fg)
                                    Text("\(hint)，如仅作检验项目可取消勾选")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                }
                                .padding(.leading, 22)
                            }
                        }
                    }
                }
            }

            // Explicit binding UI when multiple verbatim columns share coding columns or any column is unpaired
            if isEnabled && !selectedInSheet.isEmpty && !existingCodingCols.isEmpty && (selectedInSheet.count > 1 || hasUnpairedInSheet) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(hasUnpairedInSheet
                         ? "本表存在未唯一配对的非空编码列，请指定对应原话列："
                         : "本表含多列原话与已有编码列，请核对归属关系：")
                        .font(AppPalette.microFont(weight: .semibold))
                        .foregroundStyle(hasUnpairedInSheet ? palette.semantic(.p1).fg : palette.semantic(.p2).fg)
                    ForEach(existingCodingCols, id: \.index) { codeCol in
                        let cRef = ColumnReference(sheetName: sheet.name, columnIndex: codeCol.index)
                        let isUnpaired = unpairedRefs.contains(cRef)
                        let isColHighlighted = highlightedColumnRef == cRef
                        let currentTarget = codingColumnBindings[cRef]
                        let targetTitle = currentTarget.flatMap { idx in selectedInSheet.first { $0.index == idx }.map { columnLabel($0, in: sheet) } } ?? "自动匹配"
                        HStack(spacing: 8) {
                            Text("原码列「\(columnLabel(codeCol, in: sheet))」（第 \(codeCol.index + 1) 列）→")
                                .font(AppPalette.microFont(weight: isUnpaired || isColHighlighted ? .semibold : .regular))
                                .foregroundStyle(isColHighlighted ? palette.semantic(.p0).fg : (isUnpaired ? palette.semantic(.p1).fg : palette.inkBody))
                            CleanDropdownButton {
                                Button("自动按域匹配") { codingColumnBindings.removeValue(forKey: cRef) }
                                Divider()
                                ForEach(selectedInSheet, id: \.index) { verbCol in
                                    Button(columnLabel(verbCol, in: sheet)) {
                                        codingColumnBindings[cRef] = verbCol.index
                                    }
                                }
                            } label: {
                                ToolbarDropdownLabel(title: targetTitle, active: currentTarget != nil)
                            }
                            if isUnpaired {
                                Text("待绑定")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(palette.semantic(.p1).fg)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(isColHighlighted ? palette.semantic(.p0).bg : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(isColHighlighted ? palette.semantic(.p0).fg : (isUnpaired ? palette.semantic(.p1).border : .clear), lineWidth: isColHighlighted ? 1.2 : 0.75)
                        )
                    }
                }
                .padding(8)
                .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
            }

            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 11))
                    .foregroundStyle(isEnabled ? palette.semantic(.ok).fg : palette.inkMuted)
                Text("已保留全部 \(nonSensitiveCols.count) 个非隐私原始列（按原 Excel 列序呈现）" + (sensitiveCols.isEmpty ? "，隐私列自动跳过" : "，已跳过 \(sensitiveCols.count) 个隐私列"))
                    .font(AppPalette.microFont())
                    .foregroundStyle(isEnabled ? palette.inkBody : palette.inkMuted)
                    .lineLimit(1)
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        if isExpanded { expandedColumnsSheets.remove(sheet.name) } else { expandedColumnsSheets.insert(sheet.name) }
                    }
                } label: {
                    Text(isExpanded ? "收起列清单" : "查看列清单")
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 6)], spacing: 5) {
                    ForEach(sheet.columns, id: \.index) { col in
                        HStack(spacing: 4) {
                            Image(systemName: col.isSensitive ? "eye.slash" : "checkmark")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(col.isSensitive ? palette.inkMuted : palette.semantic(.ok).fg)
                            Text(columnLabel(col, in: sheet))
                                .font(AppPalette.microFont())
                                .foregroundStyle(col.isSensitive ? palette.inkMuted : palette.inkBody)
                                .lineLimit(1)
                            if col.isSensitive {
                                Text("隐私跳过")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(palette.inkMuted)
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
            shape.strokeBorder(
                isHighlighted ? palette.semantic(.p0).fg : (isEnabled ? palette.borderStrong : palette.borderSubtle),
                lineWidth: isHighlighted ? 1.5 : (isEnabled ? 0.95 : 0.75)
            )
        )
    }

    private func cleanColumnTitle(_ raw: String) -> String {
        if let paren = raw.range(of: " (") { return String(raw[..<paren.lowerBound]) }
        if let full = raw.range(of: "（") { return String(raw[..<full.lowerBound]) }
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

    private func missingVerbatimSheets(in doc: ListingDocument) -> [String] {
        doc.summaries.compactMap { sheet in
            guard enabledSheets.contains(sheet.name) else { return nil }
            let hasVerbatim = sheet.columns.contains { col in
                !col.isSensitive && selectedColumns[ColumnReference(sheetName: sheet.name, columnIndex: col.index)] != nil
            }
            if hasVerbatim { return nil }
            if selectedMode == .review && sheet.columns.contains(where: { !$0.isSensitive && $0.role == .existingCoding }) {
                return nil
            }
            return sheet.name
        }
    }

    private func buildGroups() -> [ColumnReference: [Int]] {
        var map = [ColumnReference: [Int]]()
        for (codeRef, verbColIndex) in codingColumnBindings {
            let verbRef = ColumnReference(sheetName: codeRef.sheetName, columnIndex: verbColIndex)
            if selectedColumns[verbRef] != nil {
                map[verbRef, default: []].append(codeRef.columnIndex)
            }
        }
        for key in map.keys { map[key]?.sort() }
        return map
    }

    private func seedFromDocument() {
        guard let doc = appState.coding.document else { return }
        let autoMode: WorkbenchMode
        if appState.coding.mapperMode == .auditImport {
            autoMode = .review
        } else if appState.coding.mapperMode == .reconfigureCurrentFile {
            autoMode = appState.workbenchMode
        } else {
            autoMode = doc.defaultWorkbenchMode
        }
        detectedMode = autoMode
        selectedMode = autoMode

        if appState.coding.mapperMode == .reconfigureCurrentFile, !appState.coding.columnOverrides.isEmpty {
            let valid = Set(doc.summaries.flatMap { sheet in
                sheet.columns.filter { !$0.isSensitive }.map { ColumnReference(sheetName: sheet.name, columnIndex: $0.index) }
            })
            var restoredCols: [ColumnReference: CodingType] = [:]
            var restoredSheets = Set<String>()
            var manual = Set<String>()
            let coreNames = Set((autoMode == .review ? doc.focusGroup.auditCoreSheets : doc.focusGroup.codingCoreSheets).map(\.name))
            for ov in appState.coding.columnOverrides where valid.contains(ov.reference) {
                restoredCols[ov.reference] = ov.codingType
                restoredSheets.insert(ov.sheetName)
                if !coreNames.contains(ov.sheetName) { manual.insert(ov.sheetName) }
            }
            if !restoredCols.isEmpty {
                selectedColumns = restoredCols
                enabledSheets = restoredSheets
                manuallyAddedSheets = manual
                metaSet = Set(appState.coding.selectedMetaColumns.filter { valid.contains($0) })
                return
            }
        }

        let defaults = doc.defaultCodingSelection()
        selectedColumns = Dictionary(uniqueKeysWithValues: defaults.map { ($0.reference, $0.codingType) })
        let baseSheets = autoMode == .review ? doc.focusGroup.auditCoreSheets : doc.focusGroup.codingCoreSheets
        enabledSheets = Set(baseSheets.map(\.name))
        metaSet = Set(doc.suggestedMetaColumns)
        showCollapsedSheets = baseSheets.isEmpty
    }

    private func loadRecommendedBaseline() async {
        guard let project = appState.selectedProject, let dict = appState.activeIdentity else {
            recommendedBaselineLabel = nil
            return
        }
        let candidate = try? await appState.projectStore.recommendedBaseline(
            for: project.id,
            before: cutDate,
            excluding: UUID(),
            dictionary: dict
        )
        recommendedBaselineLabel = candidate?.label
    }

    static func resolveErrorTarget(from error: Error, in doc: ListingDocument) -> (sheet: String, column: Int?, row: Int?)? {
        if let cell = error as? ListingCellError {
            return (cell.sheetName, cell.columnIndex, cell.originalRowNumber)
        }
        let message = error.localizedDescription
        let ordered = doc.summaries.sorted { $0.name.count > $1.name.count }
        guard let sheetMatch = ordered.first(where: { message.contains($0.name) }) else {
            return nil
        }
        let colMatch: Int? = {
            guard let regex = try? NSRegularExpression(pattern: #"第\s*(\d+)\s*列"#),
                  let m = regex.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
                  let r = Range(m.range(at: 1), in: message),
                  let num = Int(message[r]), num >= 1 else { return nil }
            return num - 1
        }()
        return (sheetMatch.name, colMatch, nil)
    }

    private func submitMapping() {
        guard let doc = appState.coding.document else { return }
        let overrides = activeOverrides(in: doc)
        let activeSheetNames = Set(overrides.map(\.sheetName))
        let metas = metaSet.filter { activeSheetNames.contains($0.sheetName) }.sorted {
            ($0.sheetName, $0.columnIndex) < ($1.sheetName, $1.columnIndex)
        }
        let groups = buildGroups()
        let pendingURL = appState.coding.pendingDocumentURL ?? appState.coding.lastListingURL
        let trimmedLabel = batchLabel.trimmingCharacters(in: .whitespacesAndNewlines)

        isSubmitting = true
        errorMessage = nil
        Task {
            do {
                try await appState.importWorkbench(
                    doc,
                    columns: overrides.isEmpty ? nil : overrides,
                    metadata: metas.isEmpty ? nil : metas,
                    groups: groups,
                    mode: selectedMode,
                    cutDate: cutDate,
                    label: trimmedLabel
                )
                if let activeID = appState.taskShelf.active[.coding], let pendingURL {
                    appState.sessionSourceURLs[activeID] = pendingURL
                }
                appState.coding.lastListingURL = pendingURL
                appState.coding.pendingDocumentURL = nil
                appState.coding.document = nil
                appState.coding.mapperMode = .newImport
                appState.coding.showColumnMapper = false
                appState.showingProjectOverview = false
                appState.activeTab = .coding
                isSubmitting = false
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSubmitting = false
                if let cell = error as? ListingCellError {
                    errorSheetTarget = (cell.sheetName, cell.columnIndex)
                    focusSheet(cell.sheetName, columnIndex: cell.columnIndex)
                } else if let target = Self.resolveErrorTarget(from: error, in: doc) {
                    errorSheetTarget = (target.sheet, target.column)
                    focusSheet(target.sheet, columnIndex: target.column)
                } else {
                    errorSheetTarget = nil
                }
            }
        }
    }
}
