import MedDRACore
import SwiftUI

struct SettingsSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

    @State private var ruleTierFilter: String = "ALL"
    @State private var ruleSearch: String = ""

    var body: some View {
        HStack(spacing: 0) {
            // Sidebar
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    BrandIconMark(size: 26)
                    Text("工作站设置")
                        .font(AppPalette.sectionFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)

                ForEach(SettingsSectionTab.allCases) { tab in
                    let active = appState.settingsSection == tab
                    Button {
                        appState.settingsSection = tab
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 12))
                                .foregroundStyle(active ? palette.primary : palette.inkMuted)
                                .frame(width: 16)
                            Text(tab.labelZh)
                                .font(AppPalette.compactFont(weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? palette.primary : palette.inkPrimary)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                .fill(active ? palette.rowSelected : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                SecondaryActionButton(title: "完成", compact: true) { dismiss() }
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(14)
            .frame(width: 184)
            .background(palette.dataSubtle)

            Divider().overlay(palette.borderSubtle)

            // Detail Content
            Group {
                switch appState.settingsSection {
                case .dictionary: dictionarySection
                case .appearance: appearanceSection
                case .rules: rulesInspectorSection
                case .privacy: privacySection
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(palette.canvas)
        }
        .frame(width: 820, height: 560)
        .onAppear {
            if let initial = ProcessInfo.processInfo.environment["MEDDRA_SETTINGS_INITIAL_TAB"],
               let tab = SettingsSectionTab(rawValue: initial) {
                appState.settingsSection = tab
            }
        }
    }

    // MARK: - Dictionary & Cache
    private var dictionarySection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("词典根目录（只读）")
                            .font(AppPalette.sectionFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("应用仅执行只读扫描，绝不向词典目录写入任何文件。")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                    Spacer()
                    PrimaryActionButton(title: "添加文件夹", icon: "folder.badge.plus", compact: true) {
                        appState.chooseDictionaryFolders()
                    }
                }

                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    if appState.roots.isEmpty {
                        Text("尚未配置本地 MedDRA 目录")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                            .padding(14)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(appState.roots.enumerated()), id: \.element.path) { idx, url in
                                HStack {
                                    Image(systemName: "folder")
                                        .foregroundStyle(palette.primary)
                                    Text(url.path)
                                        .font(AppPalette.codeFont(size: 11.5))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    GhostActionButton(icon: "trash", tint: palette.semantic(.p1).fg, help: "移除目录") {
                                        appState.removeRoot(url)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                if idx < appState.roots.count - 1 {
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                        }
                    }
                }

                if !appState.discoveryWarnings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(appState.discoveryWarnings, id: \.self) { warn in
                            Text("· \(warn)")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.semantic(.p2).fg)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.semantic(.p2).bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                }

                Text("已发现版本（\(appState.releases.count)）")
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    if appState.releases.isEmpty {
                        Text("未发现包含 soc.asc 与 llt.asc 的有效 MedDRA 包。")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                            .padding(14)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(appState.releases.enumerated()), id: \.element.sourceSignature) { idx, rel in
                                let isCurrent = rel.sourceSignature == appState.selectedRelease?.sourceSignature
                                HStack(spacing: 8) {
                                    Text("MedDRA \(rel.version)")
                                        .font(AppPalette.bodyFont(weight: .semibold))
                                        .foregroundStyle(palette.inkPrimary)
                                    SeverityBadge(severity: rel.isBilingual ? .ok : .p3, text: rel.isBilingual ? "中英双语" : "单语")
                                    if !rel.synonymFiles.isEmpty {
                                        SeverityBadge(severity: .p2, text: "同义词 \(rel.synonymFiles.count)")
                                    }
                                    Spacer()
                                    if isCurrent {
                                        SeverityBadge(severity: .ok, text: "当前使用")
                                    } else {
                                        SecondaryActionButton(title: "切换", compact: true) {
                                            appState.selectRelease(rel)
                                        }
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                if idx < appState.releases.count - 1 {
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                        }
                    }
                }

                Text("索引缓存管理（独立于词典目录）")
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("缓存路径：")
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkMuted)
                            Text(appState.cacheDirectory.path)
                                .font(AppPalette.codeFont(size: 11))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                            Spacer()
                        }
                        HStack {
                            Text("磁盘占用：\(ByteFormatterZh.format(appState.cacheDiskBytes)) · 内存已载入：\(appState.cachedVersions.isEmpty ? "无" : appState.cachedVersions.joined(separator: "、"))")
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkBody)
                            Spacer()
                        }
                        HStack(spacing: 8) {
                            SecondaryActionButton(title: "重建当前索引", icon: "arrow.clockwise", compact: true) {
                                appState.rebuildCurrentIndex()
                            }
                            .disabled(appState.selectedRelease == nil)
                            SecondaryActionButton(title: "释放内存缓存", compact: true) {
                                appState.clearMemoryCache()
                            }
                            SecondaryActionButton(title: "清空磁盘缓存", compact: true, tint: palette.semantic(.p1).fg) {
                                appState.clearDiskCache()
                            }
                        }
                    }
                    .padding(12)
                }
            }
            .padding(20)
        }
    }

    // MARK: - Appearance & Shortcuts
    private var appearanceSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("外观与语言偏好")
                    .font(AppPalette.sectionFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("外观模式")
                                .font(AppPalette.bodyFont(weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                            Spacer()
                            Picker("", selection: Binding(
                                get: { appState.appearance },
                                set: { appState.setAppearance($0) }
                            )) {
                                ForEach(AppAppearance.allCases) { item in
                                    Text(item.labelZh).tag(item)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 240)
                        }

                        Divider().overlay(palette.borderSubtle)

                        HStack {
                            Text("术语显示语言")
                                .font(AppPalette.bodyFont(weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                            Spacer()
                            Picker("", selection: Binding(
                                get: { appState.language },
                                set: { appState.language = $0; appState.savePreferences() }
                            )) {
                                ForEach(TermLanguage.allCases) { item in
                                    Text(item.labelZh).tag(item)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 180)
                        }
                    }
                    .padding(14)
                }

                Text("全局快捷键与批量审阅单键")
                    .font(AppPalette.sectionFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    let rows: [(String, String)] = [
                        ("⌘⇧L", "一键切换浅色 / 深色外观（顶栏太阳/月亮按钮）"),
                        ("⌘[ / ⌘]", "跨工作区或层级树导航后退 / 前进"),
                        ("⌥⌘S / ⌥⌘I", "折叠或展开左侧边栏 / 右侧检查器"),
                        ("⌘F / /", "聚焦临床智能检索输入框（↓ 直接进入结果）"),
                        ("⌘K", "打开快捷跳转面板（↵ 查看 · ⌘↵ 树中定位）"),
                        ("⌘C", "复制选中文本；无文本选区时复制 8 位 MedDRA 代码"),
                        ("⌘1 / ⌘2 / ⌘3", "切换临床检索 / 层级与 SMQ / 批量编码"),
                        ("⌘⇧O", "选择或添加本地 MedDRA 词典文件夹（只读）"),
                        ("⌘I", "导入 Data Listing 表格进入批量编码"),
                        ("⌘4 / ⌘5 / ⌘,", "打开收藏夹 / 当前会话历史 / 设置"),
                        ("↑ / ↓ / J / K", "在临床检索、层级树、SMQ 列表与批量编码表中上下移动"),
                        ("← / →", "在层级树中折叠或展开节点"),
                        ("A / E / R / U", "批量编码非输入态：接受 / 改码 / 拒绝 / 重置"),
                        ("O / D", "批量编码非输入态：展开出现位置 / 展开内嵌右栏详情")
                    ]
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                            shortcutRow(row.0, row.1, showDivider: idx < rows.count - 1)
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    private func shortcutRow(_ keys: String, _ desc: String, showDivider: Bool = true) -> some View {
        HStack {
            Text(keys)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.primary)
                .frame(width: 150, alignment: .leading)
            Text(desc)
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkBody)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            if showDivider {
                Divider().overlay(palette.borderSubtle)
            }
        }
    }

    // MARK: - Read-only Clinical Rules Inspector (directly reads ClinicalLinguistics.rules!)
    private var rulesInspectorSection: some View {
        let allRules = ClinicalLinguistics.rules
        let filtered = allRules.filter { rule in
            let matchTier = ruleTierFilter == "ALL" || rule.tier == ruleTierFilter
            guard matchTier else { return false }
            let q = ruleSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !q.isEmpty else { return true }
            return rule.source.lowercased().contains(q) || rule.target.lowercased().contains(q) || rule.note.lowercased().contains(q)
        }
        let tiers: [(String, String)] = [
            ("ALL", "全部 (\(allRules.count))"),
            ("L1", "L1 同义 (\(allRules.filter { $0.tier == "L1" }.count))"),
            ("L2", "L2 缩写 (\(allRules.filter { $0.tier == "L2" }.count))"),
            ("L3", "L3 警示 (\(allRules.filter { $0.tier == "L3" }.count))"),
            ("trend", "趋势 (\(allRules.filter { $0.tier == "trend" }.count))")
        ]

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("内置临床口语与缩写规则检视器（只读）")
                    .font(AppPalette.sectionFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text("实时展示内置临床口语、检验缩写与核对警示规则；所有规则仅用于辅助检索召回，不替代医学人员人工审阅确认。")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)

            HStack(spacing: 6) {
                ForEach(tiers, id: \.0) { code, label in
                    let active = ruleTierFilter == code
                    Button {
                        ruleTierFilter = code
                    } label: {
                        Text(label)
                            .font(AppPalette.microFont(weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? palette.primary : palette.inkBody)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(active ? palette.rowSelected : palette.dataSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(active ? palette.primary.opacity(0.4) : palette.borderSubtle, lineWidth: 0.85))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                TextField("筛选规则…", text: $ruleSearch)
                    .textFieldStyle(.plain)
                    .font(AppPalette.compactFont())
                    .padding(.horizontal, 8)
                    .frame(width: 150, height: 26)
                    .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                    )
            }
            .padding(.horizontal, 20)

            DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("分层").frame(width: 82, alignment: .leading)
                        Text("口语 / 缩写").frame(width: 120, alignment: .leading)
                        Text("目标规范词").frame(width: 140, alignment: .leading)
                        Text("临床说明与警示类型").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(palette.dataSubtle)

                    Divider().overlay(palette.borderSubtle)

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filtered.enumerated()), id: \.offset) { idx, rule in
                                HStack(alignment: .top, spacing: 8) {
                                    SeverityBadge(severity: rule.tierSeverity, text: rule.tierLabelZh)
                                        .frame(width: 82, alignment: .leading)
                                    Text(rule.source)
                                        .font(AppPalette.compactFont(weight: .semibold))
                                        .foregroundStyle(palette.inkPrimary)
                                        .frame(width: 120, alignment: .leading)
                                    Text(rule.target)
                                        .font(AppPalette.compactFont())
                                        .foregroundStyle(palette.primary)
                                        .frame(width: 140, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 2) {
                                        if let wt = rule.warningTypeEnum {
                                            SeverityBadge(severity: wt.severity, text: wt.labelZh, icon: wt.iconName)
                                        }
                                        Text(rule.note)
                                            .font(AppPalette.microFont())
                                            .foregroundStyle(palette.inkMuted)
                                            .lineLimit(2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(idx % 2 == 1 ? palette.dataSubtle.opacity(0.4) : palette.dataSurface)
                                if idx < filtered.count - 1 {
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Privacy & About
    private var privacySection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    BrandIconMark(size: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MedDRA 智能编码工作站")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("macOS 原生医学编码桌面工作站 · 支持 macOS 14 及以上版本 · 2.1")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                }

                DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("本地隐私与合规边界")
                            .font(AppPalette.compactFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("· 零网络请求、零遥测上报、无需账号登录。")
                        Text("· 对已授权的本地 MedDRA 词典目录严格只读；索引缓存独立保存在系统缓存目录。")
                        Text("· 自由检索词历史仅保存在当前内存会话中，关闭应用即清空，绝不写入本地配置；收藏夹仅存词典术语与 SMQ 代码。")
                        Text("· 导入的 Data Listing 在内存解析并自动丢弃已识别的姓名、出生日期、证件、电话、邮箱、地址等隐私列，不自动落盘。")
                        Text("· 支持切库比对上轮正式编码清单或受控草稿，仅沿用未变更且现行有效的签核记录；正式导出附带受试者号、编码域、起止日期、严重性与分级等标准列，便于导入 WHODrug 工作站做合并用药交叉核查。")
                        Text("· 所有搜索推荐、临床同义规则与批量建议仅供辅助核查，不能替代医学专家人工审阅确认。")
                        Text("· Windows 便携用户可继续沿用 v0.3.3 Release。")
                    }
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkBody)
                    .padding(14)
                }

                Text("MedDRA® 注册商标归 ICH 所有；本软件不含亦不分发 MedDRA 数据，使用前须持有合法 MSSO 授权。")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkTertiary)
            }
            .padding(20)
        }
    }
}
