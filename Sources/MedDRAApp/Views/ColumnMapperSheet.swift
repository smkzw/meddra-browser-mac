import MedDRACore
import SwiftUI

struct ColumnMapperSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

    @State private var selectedSheetName: String = ""
    @State private var codingMap: [ColumnReference: CodingType] = [:]
    @State private var metaSet: Set<ColumnReference> = []

    var body: some View {
        let doc = appState.coding.document
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("列映射与溯源字段配置")
                        .font(AppPalette.titleFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    if let doc {
                        Text("源文件：\(doc.sourceFilename) · 隐私列（姓名/证件/电话/邮箱/地址等）已自动屏蔽且不可恢复")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                }
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") { dismiss() }
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            if let doc, !doc.summaries.isEmpty {
                // Sheet Tabs
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(doc.summaries, id: \.name) { sheet in
                            let active = selectedSheetName == sheet.name
                            let codingCount = codingMap.keys.filter { $0.sheetName == sheet.name }.count
                            Button {
                                selectedSheetName = sheet.name
                            } label: {
                                HStack(spacing: 5) {
                                    Text(sheet.name)
                                        .font(AppPalette.compactFont(weight: active ? .semibold : .medium))
                                    Text("\(sheet.dataRowCount) 行")
                                        .font(AppPalette.codeFont(size: 10.5))
                                        .foregroundStyle(palette.inkMuted)
                                    if codingCount > 0 {
                                        Text("\(codingCount) 编码列")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(palette.primary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(palette.primaryTint, in: Capsule())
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
                    HStack(spacing: 10) {
                        Text("列号").frame(width: 44, alignment: .leading)
                        Text("表头名称 / OID").frame(maxWidth: .infinity, alignment: .leading)
                        Text("设为待编码列及类型").frame(width: 190, alignment: .leading)
                        Text("溯源字段").frame(width: 90, alignment: .center)
                    }
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(palette.dataSubtle)

                    Divider().overlay(palette.borderSubtle)

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(sheet.columns, id: \.index) { col in
                                let ref = ColumnReference(sheetName: sheet.name, columnIndex: col.index)
                                let selectedType = codingMap[ref]
                                let isMeta = metaSet.contains(ref)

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
                                            if col.isSensitive {
                                                SeverityBadge(severity: .p1, text: "隐私列已锁定", icon: "lock.fill")
                                            } else if col.suggestedCodingType != nil {
                                                SeverityBadge(severity: .ok, text: "自动识别")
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
                                            .frame(width: 190, alignment: .leading)
                                    } else {
                                        HStack(spacing: 6) {
                                            Toggle("", isOn: Binding(
                                                get: { selectedType != nil },
                                                set: { enabled in
                                                    if enabled {
                                                        codingMap[ref] = col.suggestedCodingType ?? .ae
                                                    } else {
                                                        codingMap.removeValue(forKey: ref)
                                                    }
                                                }
                                            ))
                                            .labelsHidden()
                                            .toggleStyle(.checkbox)

                                            if let currentType = selectedType {
                                                Picker("", selection: Binding(
                                                    get: { currentType },
                                                    set: { codingMap[ref] = $0 }
                                                )) {
                                                    ForEach(CodingType.allCases, id: \.self) { t in
                                                        Text(t.labelZh).tag(t)
                                                    }
                                                }
                                                .labelsHidden()
                                                .frame(width: 140)
                                            } else {
                                                Text("不编码")
                                                    .font(AppPalette.microFont())
                                                    .foregroundStyle(palette.inkTertiary)
                                            }
                                        }
                                        .frame(width: 190, alignment: .leading)
                                    }

                                    Group {
                                        if col.isSensitive {
                                            Image(systemName: "lock.slash")
                                                .foregroundStyle(palette.inkTertiary)
                                        } else {
                                            Toggle("", isOn: Binding(
                                                get: { isMeta },
                                                set: { enabled in
                                                    if enabled { metaSet.insert(ref) } else { metaSet.remove(ref) }
                                                }
                                            ))
                                            .labelsHidden()
                                            .toggleStyle(.checkbox)
                                        }
                                    }
                                    .frame(width: 90, alignment: .center)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(col.isSensitive ? palette.dataSubtle.opacity(0.45) : palette.dataSurface)
                                Divider().overlay(palette.borderSubtle)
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

            // Footer
            HStack {
                Text("已选 \(codingMap.count) 个待编码列 · \(metaSet.count) 个非隐私溯源列（重提后将创建新会话并清空旧决定）")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
                Spacer()
                SecondaryActionButton(title: "取消") { dismiss() }
                PrimaryActionButton(title: "应用并重新提取", icon: "checkmark") {
                    let overrides = codingMap.map { ColumnOverride(sheetName: $0.key.sheetName, columnIndex: $0.key.columnIndex, codingType: $0.value) }
                        .sorted { ($0.sheetName, $0.columnIndex) < ($1.sheetName, $1.columnIndex) }
                    let metas = metaSet.sorted { ($0.sheetName, $0.columnIndex) < ($1.sheetName, $1.columnIndex) }
                    Task { await appState.applyColumnMapping(overrides: overrides, metaColumns: metas) }
                }
                .disabled(codingMap.isEmpty)
            }
            .padding(14)
            .background(palette.dataSubtle)
        }
        .frame(width: 820, height: 560)
        .background(palette.canvas)
        .onAppear {
            if let doc = appState.coding.document {
                selectedSheetName = doc.summaries.first?.name ?? ""
                let currentOverrides = appState.coding.snapshot?.columnOverrides ?? doc.suggestedColumns
                let currentMetas = appState.coding.snapshot?.selectedMetaColumns ?? doc.suggestedMetaColumns
                codingMap = Dictionary(uniqueKeysWithValues: currentOverrides.map { ($0.reference, $0.codingType) })
                metaSet = Set(currentMetas)
            }
        }
    }
}
