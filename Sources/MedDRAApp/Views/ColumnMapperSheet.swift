import MedDRACore
import SwiftUI

struct ColumnMapperSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

    @State private var selectedSheetName: String = ""
    @State private var sheetSearch: String = ""
    @State private var onlyCandidateSheets: Bool = false
    @State private var codingMap: [ColumnReference: CodingType] = [:]
    @State private var metaSet: Set<ColumnReference> = []

    private var selectedSheetNames: Set<String> {
        Set(codingMap.keys.map(\.sheetName))
    }

    private var effectiveMetaSet: Set<ColumnReference> {
        let activeSheets = selectedSheetNames
        return metaSet.filter { activeSheets.contains($0.sheetName) }
    }

    private func setCodingType(_ type: CodingType?, for ref: ColumnReference, in doc: ListingDocument) {
        let wasActive = selectedSheetNames.contains(ref.sheetName)
        if let type {
            codingMap[ref] = type
        } else {
            codingMap.removeValue(forKey: ref)
        }
        let isActive = selectedSheetNames.contains(ref.sheetName)
        if !isActive {
            metaSet = metaSet.filter { $0.sheetName != ref.sheetName }
        } else if !wasActive, let sheet = doc.summaries.first(where: { $0.name == ref.sheetName }) {
            for col in sheet.columns where col.suggestedMetadata && !col.isSensitive {
                metaSet.insert(ColumnReference(sheetName: sheet.name, columnIndex: col.index))
            }
        }
    }

    private var unverifiedSelectedSheets: Set<String> {
        guard let doc = appState.coding.document else { return [] }
        let selected = selectedSheetNames
        return Set(doc.summaries.filter { selected.contains($0.name) && !$0.headersVerified }.map(\.name))
    }

    var body: some View {
        let doc = appState.coding.document
        let needsPrepare = !unverifiedSelectedSheets.isEmpty

        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("列映射与溯源字段配置")
                        .font(AppPalette.titleFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    if let doc {
                        Text("源文件：\(doc.sourceFilename) · 共 \(doc.summaries.count) 个工作表 · 隐私列（姓名/出生日期/证件/电话/邮箱/地址等）已锁定")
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

            if let doc, !doc.summaries.isEmpty {
                let filteredSummaries = doc.summaries.filter { sheet in
                    let hasCandidate = sheet.columns.contains { $0.role == .recommendedTerm || $0.role == .requiresExplicitSelection } || codingMap.keys.contains { $0.sheetName == sheet.name }
                    if onlyCandidateSheets && !hasCandidate { return false }
                    let q = sheetSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !q.isEmpty else { return true }
                    return sheet.name.lowercased().contains(q)
                }

                // Multi-sheet filter bar (handles up to 256 sheets cleanly)
                if doc.summaries.count > 6 {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.inkMuted)
                            TextField("筛选工作表名（共 \(doc.summaries.count) 个）…", text: $sheetSearch)
                                .textFieldStyle(.plain)
                                .font(AppPalette.compactFont())
                        }
                        .padding(.horizontal, 8)
                        .frame(width: 240, height: 26)
                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                        )

                        Toggle("仅看含候选编码列的工作表", isOn: $onlyCandidateSheets)
                            .toggleStyle(.checkbox)
                            .font(AppPalette.microFont())
                            .controlSize(.small)

                        Spacer()
                        Text("已筛选 \(filteredSummaries.count) / \(doc.summaries.count)")
                            .font(AppPalette.codeFont(size: 10.5))
                            .foregroundStyle(palette.inkMuted)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                }

                // Sheet Tabs
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(filteredSummaries, id: \.name) { sheet in
                            let active = selectedSheetName == sheet.name
                            let codingCount = codingMap.keys.filter { $0.sheetName == sheet.name }.count
                            Button {
                                selectedSheetName = sheet.name
                            } label: {
                                HStack(spacing: 5) {
                                    Text(sheet.name)
                                        .font(AppPalette.compactFont(weight: active ? .semibold : .medium))
                                    Text(sheet.rowCountIsComplete ? "\(sheet.dataRowCount) 行" : "预览 \(sheet.dataRowCount) 行")
                                        .font(AppPalette.codeFont(size: 10.5))
                                        .foregroundStyle(palette.inkMuted)
                                    if codingCount > 0 {
                                        Text("\(codingCount) 列")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(palette.primary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(palette.primaryTint, in: Capsule())
                                    }
                                    if sheet.requiresHeaderConfirmation {
                                        SeverityBadge(severity: .p2, text: "待校验")
                                    } else if sheet.headersVerified {
                                        SeverityBadge(severity: .ok, text: "已校验")
                                    }
                                    if sheet.headerRows.count > 1 {
                                        SeverityBadge(severity: .p3, text: "双行表头")
                                    }
                                }
                                .foregroundStyle(active ? palette.primary : palette.inkPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(active ? palette.rowSelected : palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                        .strokeBorder(active ? palette.primary.opacity(0.4) : palette.borderSubtle, lineWidth: 0.85)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                Divider().overlay(palette.borderSubtle)

                if let sheet = doc.summaries.first(where: { $0.name == selectedSheetName }) {
                    if !sheet.headersVerified {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.semantic(.p2).fg)
                            Text("当前为快速预览窗口（前 32 行）。选中所需编码列后点击右下角「校验所选表头」，将读取合并单元格并重新执行隐私核查。")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkBody)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(palette.semantic(.p2).bg.opacity(palette.isDark ? 0.55 : 0.75))
                        Divider().overlay(palette.borderSubtle)
                    }

                    HStack(spacing: 10) {
                        Text("列号").frame(width: 44, alignment: .leading)
                        Text("表头名称 / OID / 字段角色").frame(maxWidth: .infinity, alignment: .leading)
                        Text("设为待编码列及类型").frame(width: 200, alignment: .leading)
                        Text("溯源字段").frame(width: 82, alignment: .center)
                    }
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(palette.dataSubtle)

                    Divider().overlay(palette.borderSubtle)

                    let sheetHasCodingTarget = selectedSheetNames.contains(sheet.name)

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(sheet.columns.enumerated()), id: \.element.index) { colIdx, col in
                                let ref = ColumnReference(sheetName: sheet.name, columnIndex: col.index)
                                let selectedType = codingMap[ref]
                                let isMeta = sheetHasCodingTarget && metaSet.contains(ref)

                                HStack(spacing: 10) {
                                    Text("\(col.index + 1)")
                                        .font(AppPalette.codeFont(size: 11.5))
                                        .foregroundStyle(palette.inkMuted)
                                        .frame(width: 44, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(col.displayName)
                                                .font(AppPalette.bodyFont(weight: .medium))
                                                .foregroundStyle(col.isSensitive ? palette.inkTertiary : palette.inkPrimary)
                                                .lineLimit(1)
                                            if let sev = col.role.severity {
                                                SeverityBadge(
                                                    severity: sev,
                                                    text: col.role.labelZh,
                                                    icon: col.isSensitive ? "lock.fill" : nil
                                                )
                                            }
                                        }
                                        if let oid = col.oid, oid != col.name {
                                            Text("OID：\(oid)")
                                                .font(AppPalette.codeFont(size: 10.5))
                                                .foregroundStyle(palette.inkMuted)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    if col.isSensitive {
                                        Text("不可用于编码")
                                            .font(AppPalette.microFont())
                                            .foregroundStyle(palette.inkTertiary)
                                            .frame(width: 200, alignment: .leading)
                                    } else {
                                        CleanDropdownButton {
                                            Button {
                                                setCodingType(nil, for: ref, in: doc)
                                            } label: {
                                                HStack {
                                                    Text(col.role == .existingCoding ? "不编码（参考列）" : "不编码")
                                                    if selectedType == nil {
                                                        Image(systemName: "checkmark")
                                                    }
                                                }
                                            }
                                            Divider()
                                            ForEach(CodingType.allCases, id: \.self) { t in
                                                Button {
                                                    setCodingType(t, for: ref, in: doc)
                                                } label: {
                                                    HStack {
                                                        Text(t.labelZh)
                                                        if selectedType == t {
                                                            Image(systemName: "checkmark")
                                                        }
                                                    }
                                                }
                                            }
                                        } label: {
                                            HStack(spacing: 6) {
                                                Text(selectedType.map { $0.labelZh } ?? (col.role == .existingCoding ? "不编码（参考）" : "不编码"))
                                                    .font(AppPalette.compactFont(weight: selectedType != nil ? .medium : .regular))
                                                    .foregroundStyle(selectedType != nil ? palette.inkPrimary : palette.inkTertiary)
                                                    .lineLimit(1)
                                                Spacer(minLength: 4)
                                                Image(systemName: "chevron.down")
                                                    .font(.system(size: 9, weight: .semibold))
                                                    .foregroundStyle(selectedType != nil ? palette.primary : palette.inkTertiary)
                                            }
                                            .padding(.horizontal, 10)
                                            .frame(width: 176, height: 27)
                                            .background(selectedType != nil ? palette.primaryTint.opacity(palette.isDark ? 0.42 : 0.55) : palette.dataSubtle.opacity(0.6), in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                                    .strokeBorder(selectedType != nil ? palette.primary.opacity(0.35) : palette.borderSubtle, lineWidth: 0.85)
                                            )
                                        }
                                        .accessibilityLabel("设置 \(col.displayName) 的编码类型")
                                        .frame(width: 200, alignment: .leading)
                                    }

                                    Group {
                                        if col.isSensitive {
                                            Image(systemName: "lock.slash")
                                                .foregroundStyle(palette.inkTertiary)
                                        } else {
                                            Toggle("", isOn: Binding(
                                                get: { isMeta },
                                                set: { enabled in
                                                    guard sheetHasCodingTarget else { return }
                                                    if enabled { metaSet.insert(ref) } else { metaSet.remove(ref) }
                                                }
                                            ))
                                            .labelsHidden()
                                            .accessibilityLabel("将 \(col.displayName) 设为溯源字段")
                                            .help(sheetHasCodingTarget ? "将 \(col.displayName) 设为溯源字段" : "请先在本工作表至少选择 1 个待编码列，再勾选溯源字段")
                                            .toggleStyle(.checkbox)
                                            .disabled(!sheetHasCodingTarget)
                                        }
                                    }
                                    .frame(width: 82, alignment: .center)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(col.isSensitive ? palette.dataSubtle.opacity(0.45) : palette.dataSurface)
                                if colIdx < sheet.columns.count - 1 {
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                        }
                    }
                }
            } else {
                Spacer()
                Text("当前会话从草稿恢复，未持有原始表格；若需重配列映射，请重新导入 Data Listing。")
                    .font(AppPalette.bodyFont())
                    .foregroundStyle(palette.inkMuted)
                Spacer()
            }

            Divider().overlay(palette.borderSubtle)

            // Footer: Stage 1 (prepareSelection) -> Stage 2 (extract); CSV with headersVerified=true extracts directly!
            let activeMetas = effectiveMetaSet
            let sheetCodingCount = codingMap.keys.filter { $0.sheetName == selectedSheetName }.count
            let sheetMetaCount = activeMetas.filter { $0.sheetName == selectedSheetName }.count
            HStack {
                Text("已选 \(codingMap.count) 个编码列（当前表 \(sheetCodingCount)） · 已选 \(activeMetas.count) 个溯源列（当前表 \(sheetMetaCount)）")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
                Spacer()
                SecondaryActionButton(title: "取消") {
                    appState.coding.cancelColumnMapper()
                    dismiss()
                }
                if needsPrepare {
                    PrimaryActionButton(
                        title: appState.coding.isPreparingSelection ? "正在校验表头…" : "校验所选表头 (\(unverifiedSelectedSheets.count))",
                        icon: "checkmark.shield"
                    ) {
                        let sheetsToPrepare = unverifiedSelectedSheets
                        Task {
                            if let prepared = await appState.prepareSelectedSheets(sheetsToPrepare) {
                                // Drop any column that became sensitive after merge propagation.
                                let colLookup = Dictionary(uniqueKeysWithValues: prepared.summaries.flatMap { s in
                                    s.columns.map { (ColumnReference(sheetName: s.name, columnIndex: $0.index), $0) }
                                })
                                codingMap = codingMap.filter { ref, _ in !(colLookup[ref]?.isSensitive ?? false) }
                                let remainingSheets = Set(codingMap.keys.map(\.sheetName))
                                metaSet = metaSet.filter { ref in
                                    remainingSheets.contains(ref.sheetName) && !(colLookup[ref]?.isSensitive ?? false)
                                }
                            }
                        }
                    }
                    .disabled(codingMap.isEmpty || appState.coding.isPreparingSelection)
                    .accessibilityIdentifier("mapper.prepareButton")
                } else {
                    PrimaryActionButton(
                        title: appState.coding.isImporting ? "提取中…" : "开始提取并创建会话",
                        icon: "checkmark"
                    ) {
                        let overrides = codingMap.map { ColumnOverride(sheetName: $0.key.sheetName, columnIndex: $0.key.columnIndex, codingType: $0.value) }
                            .sorted { ($0.sheetName, $0.columnIndex) < ($1.sheetName, $1.columnIndex) }
                        let metas = effectiveMetaSet.sorted { ($0.sheetName, $0.columnIndex) < ($1.sheetName, $1.columnIndex) }
                        Task { await appState.applyColumnMapping(overrides: overrides, metaColumns: metas) }
                    }
                    .disabled(codingMap.isEmpty || appState.coding.isImporting)
                    .accessibilityIdentifier("mapper.extractButton")
                }
            }
            .padding(14)
            .background(palette.dataSubtle)
        }
        .frame(width: 880, height: 590)
        .background(palette.canvas)
        .onAppear {
            if let doc = appState.coding.document {
                let suggested = doc.suggestedColumns
                let isReconfigure = appState.coding.mapperMode == .reconfigureCurrentFile && appState.coding.hasActiveSession
                let currentOverrides = isReconfigure ? appState.coding.columnOverrides : suggested
                let currentMetas = isReconfigure ? appState.coding.selectedMetaColumns : doc.suggestedMetaColumns
                selectedSheetName = currentOverrides.first?.sheetName ?? suggested.first?.sheetName ?? doc.summaries.first?.name ?? ""
                codingMap = Dictionary(uniqueKeysWithValues: currentOverrides.map { ($0.reference, $0.codingType) })
                let activeSheets = Set(codingMap.keys.map(\.sheetName))
                metaSet = Set(currentMetas.filter { activeSheets.contains($0.sheetName) })
            }
        }
    }
}
