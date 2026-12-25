import MedDRACore
import SwiftUI

/// ⌘6 Embedded Settings Page (reused inside SettingsSheet when cold-starting without a dictionary).
struct SettingsView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    var showCloseButton: Bool = false
    var onClose: (() -> Void)? = nil

    @State private var ruleTierFilter: String = "ALL"
    @State private var ruleSearch: String = ""
    @State private var aiDiagnosticGen: UInt64 = 0

    var body: some View {
        VStack(spacing: 0) {
            PageHeader {
                HStack(spacing: 10) {
                    Text("设置")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .fixedSize(horizontal: true, vertical: false)

                    RefinedSegmentedControl(
                        items: SettingsSectionTab.allCases.map { SegmentedItem(value: $0, title: $0.labelZh) },
                        selection: $appState.settingsSection
                    )
                    .accessibilityIdentifier("settings.tabs")
                }
            } trailing: {
                if showCloseButton, let onClose {
                    SecondaryActionButton(title: "完成", action: onClose)
                }
            }

            Group {
                switch appState.settingsSection {
                case .dictionary: dictionarySection
                case .ai: aiSection
                case .appearance: appearanceSection
                case .rules: rulesInspectorSection
                case .privacy: privacySection
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            if let initial = ProcessInfo.processInfo.environment["MEDDRA_SETTINGS_INITIAL_TAB"],
               let tab = SettingsSectionTab(rawValue: initial) {
                appState.settingsSection = tab
            }
        }
    }

    // MARK: - Dictionary Directory & Cache
    private var dictionarySection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("词典目录（只读）")
                            .font(AppPalette.sectionFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("新增目录后自动切至新词典，工作区保持稳定不闪烁。")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                    Spacer()
                    PrimaryActionButton(title: "添加文件夹", icon: "folder.badge.plus", form: true) {
                        appState.chooseDictionaryFolders()
                    }
                }

                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    if appState.roots.isEmpty {
                        Text("尚未添加本地 MedDRA 目录")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                            .padding(14)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(appState.roots.enumerated()), id: \.element.path) { idx, url in
                                HStack {
                                    Image(systemName: "folder")
                                        .foregroundStyle(palette.textAccent)
                                    Text(url.path)
                                        .font(AppPalette.codeFont(size: 11.5))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    GhostActionButton(icon: "trash", tint: palette.semantic(.p1).fg, help: "移除目录") {
                                        appState.removeRoot(url)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .frame(height: 40)
                                if idx < appState.roots.count - 1 {
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                        }
                    }
                }

                Text("已发现版本（\(appState.releases.count)）")
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    if appState.releases.isEmpty {
                        Text("未发现包含 soc.asc 与 llt.asc 的有效词典包。")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                            .padding(14)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(appState.releases.enumerated()), id: \.element.sourceSignature) { idx, rel in
                                let isCurrent = rel.sourceSignature == appState.selectedRelease?.sourceSignature
                                let isHighlighted = rel.sourceSignature == appState.highlightedReleaseSignature
                                HStack(spacing: 8) {
                                    Text("MedDRA \(rel.version)")
                                        .font(AppPalette.bodyFont(weight: .semibold))
                                        .foregroundStyle(palette.inkPrimary)
                                    SeverityBadge(
                                        severity: rel.isBilingual ? .ok : .p3,
                                        text: rel.languageDisplayLabel
                                    )
                                    if !rel.synonymFiles.isEmpty {
                                        SeverityBadge(severity: .p2, text: "同义词 \(rel.synonymFiles.count)")
                                    }
                                    Spacer()
                                    if isCurrent {
                                        Text("当前")
                                            .font(AppPalette.microFont(weight: .semibold))
                                            .foregroundStyle(palette.textAccent)
                                    } else {
                                        SecondaryActionButton(title: "切换", compact: true) {
                                            appState.selectRelease(rel)
                                        }
                                    }
                                }
                                .padding(.horizontal, 14)
                                .frame(height: 44)
                                .background(isHighlighted ? palette.rowSelected : Color.clear)
                                if idx < appState.releases.count - 1 {
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                        }
                    }
                }

                Text("索引缓存")
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("磁盘占用：\(ByteFormatterZh.format(appState.cacheDiskBytes)) · 内存已载入：\(appState.cachedVersions.isEmpty ? "无" : appState.cachedVersions.joined(separator: "、"))")
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkBody)
                            Spacer()
                        }
                        HStack(spacing: 8) {
                            SecondaryActionButton(title: "重建当前索引", icon: "arrow.clockwise") {
                                appState.rebuildCurrentIndex()
                            }
                            .disabled(appState.selectedRelease == nil)
                            SecondaryActionButton(title: "释放内存缓存") {
                                appState.clearMemoryCache()
                            }
                            SecondaryActionButton(title: "清空磁盘缓存", tint: palette.semantic(.p1).fg) {
                                appState.clearDiskCache()
                            }
                        }
                    }
                    .padding(14)
                }
            }
            .padding(20)
        }
    }

    // MARK: - AI Fallback (4 presets + memory-only API key + test/models)
    private var aiSection: some View {
        let presets: [(Int, String)] = [
            (0, "CMSSMK · GLM 5.3 Flash"),
            (1, "DGX · 千问 4"),
            (2, "Mac Studio · 本机千问 4"),
            (3, "自定义")
        ]

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("启用 AI 兜底")
                                    .font(AppPalette.bodyFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                Text("仅对未命中或低置信术语发送脱敏原话与本地候选，结果经词典校验后再采用。")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                            }
                            Spacer()
                            Toggle("", isOn: $appState.aiEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .tint(palette.primary)
                        }

                        Divider().overlay(palette.borderSubtle)

                        HStack(spacing: 12) {
                            Text("模型预设")
                                .font(AppPalette.bodyFont(weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                                .frame(width: 80, alignment: .leading)

                            CleanDropdownButton {
                                ForEach(presets, id: \.0) { idx, title in
                                    Button {
                                        appState.aiPresetIndex = idx
                                    } label: {
                                        HStack {
                                            Text(title)
                                            if appState.aiPresetIndex == idx { Image(systemName: "checkmark") }
                                        }
                                    }
                                }
                            } label: {
                                FormDropdownLabel(title: appState.currentAIPreset.name, expand: true)
                            }
                            .accessibilityIdentifier("settings.ai.presetPicker")
                        }

                        if appState.aiPresetIndex == 3 {
                            HStack(spacing: 12) {
                                Text("接口地址")
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .frame(width: 80, alignment: .leading)
                                TextField("https://.../v1", text: $appState.aiCustomURL)
                                    .textFieldStyle(.plain)
                                    .font(AppPalette.codeFont(size: 12))
                                    .padding(.horizontal, 10)
                                    .frame(height: AppPalette.formControlHeight)
                                    .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))
                            }
                            HStack(spacing: 12) {
                                Text("模型名称")
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .frame(width: 80, alignment: .leading)
                                TextField("model-id", text: $appState.aiCustomModel)
                                    .textFieldStyle(.plain)
                                    .font(AppPalette.codeFont(size: 12))
                                    .padding(.horizontal, 10)
                                    .frame(height: AppPalette.formControlHeight)
                                    .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))
                                    .onChange(of: appState.aiCustomModel) { _, _ in appState.rebuildAIClient() }
                            }
                        } else {
                            HStack(spacing: 12) {
                                Text("接口地址")
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .frame(width: 80, alignment: .leading)
                                Text(appState.currentAIPreset.baseURL.absoluteString)
                                    .font(AppPalette.codeFont(size: 12))
                                    .foregroundStyle(palette.inkMuted)
                                Spacer()
                                Text(appState.currentAIPreset.model)
                                    .font(AppPalette.codeFont(size: 11.5))
                                    .foregroundStyle(palette.inkBody)
                                    .padding(.horizontal, 8)
                                    .frame(height: 24)
                                    .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                        }

                        HStack(spacing: 8) {
                            Text("API Key")
                                .font(AppPalette.bodyFont(weight: .medium))
                                .frame(width: 80, alignment: .leading)
                            SecureField("仅驻留当前内存，不写入磁盘", text: $appState.aiApiKey)
                                .id("aiKey:\(appState.aiPresetID)")
                                .textFieldStyle(.plain)
                                .font(AppPalette.codeFont(size: 12))
                                .padding(.horizontal, 10)
                                .frame(height: AppPalette.formControlHeight)
                                .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))

                            if appState.aiPresetIndex == 0 {
                                SecondaryActionButton(title: "一键读本地 Key", form: true) {
                                    appState.loadCMSKeyFromLocalEnvironment()
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            Spacer().frame(width: 80)
                            PrimaryActionButton(
                                title: appState.aiTesting ? "测试中…" : "测试连通",
                                icon: "bolt.horizontal",
                                form: true
                            ) {
                                testAIConnection()
                            }
                            .disabled(!appState.aiEnabled || appState.aiTesting)
                            .accessibilityIdentifier("settings.ai.testButton")

                            SecondaryActionButton(title: "拉取模型列表", form: true) {
                                fetchAIModels()
                            }
                            .disabled(!appState.aiEnabled || appState.aiTesting)
                            .accessibilityIdentifier("settings.ai.modelsButton")

                            if !appState.aiEnabled {
                                Text("开启 AI 兜底后可测试连通与拉取模型列表")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                            }
                        }

                        if let status = appState.aiTestStatus {
                            Text(status)
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkBody)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }

                        if !appState.aiAvailableModels.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(appState.aiAvailableModels.prefix(20), id: \.self) { m in
                                        Text(m)
                                            .font(AppPalette.codeFont(size: 11))
                                            .padding(.horizontal, 8)
                                            .frame(height: 26)
                                            .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .padding(20)
        }
    }

    // MARK: - Appearance & Shortcuts (zero square native Pickers!)
    private var appearanceSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("外观与语言")
                    .font(AppPalette.sectionFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("外观模式")
                                .font(AppPalette.bodyFont(weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                            Spacer()
                            AppearanceSegmentedControl(appearance: appState.appearance) { next in
                                appState.setAppearance(next)
                            }
                            .frame(width: 180)
                        }

                        Divider().overlay(palette.borderSubtle)

                        HStack {
                            Text("术语显示语言")
                                .font(AppPalette.bodyFont(weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                            Spacer()
                            RefinedSegmentedControl(
                                items: TermLanguage.allCases.map { SegmentedItem(value: $0, title: $0.labelZh) },
                                selection: Binding(
                                    get: { appState.language },
                                    set: { appState.language = $0; appState.savePreferences() }
                                )
                            )
                        }
                    }
                    .padding(14)
                }

                Text("快捷键")
                    .font(AppPalette.sectionFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    let rows: [(String, String)] = [
                        ("⌘1 / ⌘2 / ⌘3", "查阅 / 快捷编码 / 批量编码"),
                        ("⌘4 / ⌘5 / ⌘6", "编码审核 / 决策库 / 设置"),
                        ("⌘⇧L", "一键切换浅色 / 深色外观"),
                        ("⌘[ / ⌘]", "导航后退 / 前进（5 级树秒回批量编码）"),
                        ("⌥⌘I / Esc", "展开或收起右侧检查器"),
                        ("⌘K", "快捷跳转面板"),
                        ("⌘B / ⌘⇧H", "收藏夹 / 当前会话操作历史"),
                        ("⌘F / /", "聚焦智能检索输入框"),
                        ("⌘C", "复制选中文本或 8 位 MedDRA 代码"),
                        ("↑ / ↓ / J / K", "列表上下移动"),
                        ("E / R / U / D", "批量编码：改码 / 忽略 / 清除 / 详情")
                    ]
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                            HStack {
                                Text(row.0)
                                    .font(AppPalette.codeFont(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.textAccent)
                                    .frame(width: 140, alignment: .leading)
                                Text(row.1)
                                    .font(AppPalette.compactFont())
                                    .foregroundStyle(palette.inkBody)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            if idx < rows.count - 1 {
                                Divider().overlay(palette.borderSubtle)
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    // MARK: - Clinical Rules Inspector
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
            ("ALL", "全部 \(allRules.count)"),
            ("L1", "L1 同义 \(allRules.filter { $0.tier == "L1" }.count)"),
            ("L2", "L2 缩写 \(allRules.filter { $0.tier == "L2" }.count)"),
            ("L3", "L3 警示 \(allRules.filter { $0.tier == "L3" }.count)"),
            ("trend", "趋势 \(allRules.filter { $0.tier == "trend" }.count)")
        ]

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(tiers, id: \.0) { code, label in
                    let active = ruleTierFilter == code
                    Button {
                        ruleTierFilter = code
                    } label: {
                        Text(label)
                            .font(AppPalette.compactFont(weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? palette.textAccent : palette.inkBody)
                            .padding(.horizontal, 9)
                            .frame(height: AppPalette.toolbarControlHeight)
                            .background(active ? palette.rowSelected : palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous).strokeBorder(active ? palette.primary.opacity(0.4) : palette.borderSubtle, lineWidth: 0.85))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                TextField("筛选规则…", text: $ruleSearch)
                    .textFieldStyle(.plain)
                    .font(AppPalette.compactFont())
                    .padding(.horizontal, 9)
                    .frame(width: 170, height: AppPalette.toolbarControlHeight)
                    .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)

            DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("分层").frame(width: 82, alignment: .leading)
                        Text("口语 / 缩写").frame(width: 120, alignment: .leading)
                        Text("目标规范词").frame(width: 140, alignment: .leading)
                        Text("说明").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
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
                                        .foregroundStyle(palette.textAccent)
                                        .frame(width: 140, alignment: .leading)
                                    Text(rule.note)
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                        .lineLimit(2)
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

    // MARK: - About & Local Privacy
    private var privacySection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    BrandIconMark(size: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MedDRA 智能编码")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("macOS 原生医学编码工作站 · v2.2.0")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                }

                DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("· 词典目录严格只读，索引缓存独立保存在系统缓存目录。")
                        Text("· 未开启 AI 时全程离线；开启后仅发送脱敏原话、域与最多 12 个本地候选。")
                        Text("· API Key 仅驻留内存，不写入偏好设置或日志。")
                        Text("· 导出清单沿用 WHODrug 16 个标准互通列。")
                    }
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkBody)
                    .padding(14)
                }

                Text("MedDRA® 注册商标归 ICH 所有；本软件不含亦不分发词典数据。")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkTertiary)
            }
            .padding(20)
        }
    }

    // MARK: - AI Network Tests (user-initiated only)
    private func testAIConnection() {
        guard appState.aiEnabled else { return }
        aiDiagnosticGen &+= 1
        let gen = aiDiagnosticGen
        let presetID = appState.aiPresetID
        appState.aiTesting = true
        appState.aiTestStatus = nil
        let client = appState.aiClient
        Task {
            do {
                let res = try await client.testConnection()
                await MainActor.run {
                    guard self.aiDiagnosticGen == gen, self.appState.aiPresetID == presetID else { return }
                    appState.aiTestStatus = "连通成功 · 模型 \(res.model.isEmpty ? client.preset.model : res.model) · \(String(format: "%.2f", res.seconds)) 秒"
                    appState.aiTesting = false
                }
            } catch {
                await MainActor.run {
                    guard self.aiDiagnosticGen == gen, self.appState.aiPresetID == presetID else { return }
                    appState.aiTestStatus = "连接失败：\(error.localizedDescription)"
                    appState.aiTesting = false
                }
            }
        }
    }

    private func fetchAIModels() {
        guard appState.aiEnabled else { return }
        aiDiagnosticGen &+= 1
        let gen = aiDiagnosticGen
        let presetID = appState.aiPresetID
        appState.aiTesting = true
        let client = appState.aiClient
        Task {
            do {
                let list = try await client.models()
                await MainActor.run {
                    guard self.aiDiagnosticGen == gen, self.appState.aiPresetID == presetID else { return }
                    appState.aiAvailableModels = list
                    appState.aiTestStatus = "已拉取 \(list.count) 个模型"
                    appState.aiTesting = false
                }
            } catch {
                await MainActor.run {
                    guard self.aiDiagnosticGen == gen, self.appState.aiPresetID == presetID else { return }
                    appState.aiTestStatus = "拉取失败：\(error.localizedDescription)"
                    appState.aiTesting = false
                }
            }
        }
    }
}

/// Thin modal sheet wrapper used only when opening Settings on the cold-start welcome screen.
struct SettingsSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

    var body: some View {
        SettingsView(appState: appState, showCloseButton: true, onClose: { dismiss() })
            .frame(width: 840, height: 580)
            .background(palette.canvas)
    }
}
