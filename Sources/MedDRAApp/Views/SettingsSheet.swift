import MedDRACore
import SwiftUI

struct DisplayModelCatalog {
    let models: [String]
    let status: [String: ModelStatus]
    let elapsedMS: Int
    init(probe: CatalogProbe) {
        self.models = probe.models
        self.status = probe.status
        self.elapsedMS = probe.elapsedMS
    }
    init(models: [String], status: [String: ModelStatus], elapsedMS: Int) {
        self.models = models
        self.status = status
        self.elapsedMS = elapsedMS
    }
}

/// ⌘6 Embedded Settings Page (reused inside SettingsSheet when cold-starting without a dictionary).
struct SettingsView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    var showCloseButton: Bool = false
    var onClose: (() -> Void)? = nil

    @State private var ruleTierFilter: String = "ALL"
    @State private var ruleSearch: String = ""
    @State private var aiDiagnosticGen: UInt64 = 0
    @State private var catalogProbe: DisplayModelCatalog? = nil
    @State private var pendingEvictionClient: LLMClient? = nil
    @State private var pendingEvictionRevision: UInt64 = 0
    @State private var showEvictionAlert = false
    @State private var keychainFeedback: (text: String, severity: SeverityLevel)? = nil
    @State private var lastProbeDiagnostic: String? = nil
    @State private var lastProbeIsError = false
    @State private var invalidCustomURL: String? = nil
    @State private var invalidCustomModel: String? = nil
    @State private var pendingCustomEffort: String? = nil
    @FocusState private var customURLFocused: Bool
    @FocusState private var customModelFocused: Bool

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "2.5.1"
    }

    #if INTERNAL_DGX
    private var selectedDGXModel: DGXModel? {
        DGXModel.find(appState.modelID) ?? DGXModel.find(LLMPreset.dgx.model)
    }
    #endif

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
        .onChange(of: appState.aiConfigRevision) { _, _ in
            catalogProbe = nil
            pendingEvictionClient = nil
            keychainFeedback = nil
            lastProbeDiagnostic = nil
            lastProbeIsError = false
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MedDRAVerifyRunAIProbe"))) { _ in
            runTwoStageProbe()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MedDRAVerifyRefreshAICatalog"))) { _ in
            refreshCatalogOnly()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MedDRAVerifySeedCatalogProbe"))) { note in
            guard let probe = note.object as? DisplayModelCatalog else { return }
            if appState.endpointID != .cms || probe.models == [LLMPreset.cmsModel] {
                catalogProbe = probe
                appState.aiAvailableModels = probe.models
                appState.aiTestStatus = "测通成功 · 目录 \(probe.elapsedMS) ms · 首字 456 ms"
                lastProbeDiagnostic = nil
                lastProbeIsError = false
            }
        }
        .alert(
            pendingEvictionClient?.preset.model == "lingsante" ? "确认唤醒医疗多模态模型？" : "确认切换模型？",
            isPresented: $showEvictionAlert
        ) {
            Button("取消", role: .cancel) {
                pendingEvictionClient = nil
            }
            Button(pendingEvictionClient?.preset.model == "lingsante" ? "继续唤醒" : "继续切换") {
                runConfirmedFirstTokenProbe()
            }
        } message: {
            Text(
                pendingEvictionClient?.preset.model == "lingsante"
                    ? "将唤醒独立医疗多模态模型（约 5 秒），不影响主力模型，是否继续？"
                    : "切换模型约需 1–3 分钟，将暂时替换当前主力模型，是否继续？"
            )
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
                        if appState.hasDiscoveredLibrary {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(palette.semantic(.ok).fg)
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("已自动识别本机共享词典目录（只读使用）")
                                        .font(AppPalette.compactFont(weight: .semibold))
                                        .foregroundStyle(palette.inkPrimary)
                                    Text("当前直接使用本机共享 MedDRA 词典包，无需重复导入；也可点击右上角添加个人词典目录。")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                }
                                Spacer()
                            }
                            .padding(14)
                            .accessibilityIdentifier("settings.dictionary.sharedReadOnlyBanner")
                        } else {
                            Text("尚未添加本地 MedDRA 目录")
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkMuted)
                                .padding(14)
                        }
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

                Text("本地词典缓存")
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
                            SecondaryActionButton(title: "重建当前缓存", icon: "arrow.clockwise", isEnabled: appState.selectedRelease != nil) {
                                appState.rebuildCurrentIndex()
                            }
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

    // MARK: - AI-02 Unified DGX Cluster Settings, 7 Models, Dynamic Effort & Safe Probe
    static func modelStatusColor(for status: ModelStatus, isCurrent: Bool, palette: AppPalette) -> Color {
        switch status {
        case .resident:
            return palette.semantic(.ok).fg
        case .onDemandWake, .loaded:
            return palette.semantic(.p3).fg
        case .onDemandSwitch, .unknown:
            return isCurrent ? palette.inkBody : palette.inkMuted
        }
    }

    static func cleanAIError(_ error: Error) -> String {
        let raw = error.localizedDescription
        return raw
            .replacingOccurrences(of: #"\s*[（(]?(?:AI_)?HTTP[_ ]?\d{3}[）)]?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\[AI_[^\]]+\]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func endpointTitle(_ id: EndpointID) -> String {
        id.title
    }

    private func endpointSubtitle(_ id: EndpointID) -> String? {
        switch id {
        case .cms: return "默认直连 CMS 网关，固定模型 glm-5.3-flash，自动识别本机环境密钥"
        #if INTERNAL_DGX
        case .dgx: return "内网直连 DGX 集群，默认 deepseek，自动识别本机环境密钥"
        #endif
        case .custom: return "仅接受 HTTPS 接口地址，按地址隔离系统钥匙串密钥"
        }
    }

    #if INTERNAL_DGX
    private func staticBaselineStatus(for model: DGXModel) -> ModelStatus {
        switch model.group {
        case .resident: return .resident
        case .medical: return .onDemandWake
        case .alternate: return .onDemandSwitch
        }
    }

    private func modelDisplayTitle(_ model: DGXModel) -> String {
        let base: String
        switch model.id {
        case "qwen": base = "qwen · 常驻在线"
        case "deepseek": base = "deepseek · 常驻主力（默认）"
        case "lingsante": base = "lingsante · 按需唤醒（约 5 秒，不影响主力）"
        case "deepseek-x": base = "deepseek-x · 按需切模"
        case "glm": base = "glm · 按需切模"
        case "glm:fast": base = "glm:fast · 按需切模 · 非思考快答"
        case "inkling": base = "inkling · 按需切模 · 5 档思考"
        default: base = model.id
        }
        if let st = catalogProbe?.status[model.id], st != staticBaselineStatus(for: model) {
            return "\(base)（\(st.rawValue)）"
        }
        return base
    }

    private func modelGroupNotice(_ group: DGXModel.Group) -> String {
        switch group {
        case .resident: return "常驻在线 · 推荐主力"
        case .medical: return "按需唤醒独立节点（约 5 秒），不影响主力模型"
        case .alternate: return "按需切模，约需 1–3 分钟，将暂时替换当前主力模型"
        }
    }
    #endif

    private func effortLabel(_ effort: String) -> String {
        switch effort {
        case "off", "none": return "关闭"
        case "minimal": return "极简"
        case "low": return "轻度"
        case "medium": return "标准"
        case "high": return "深度"
        case "xhigh": return "超深"
        case "max": return "极限"
        default: return effort
        }
    }

    private var credentialBadgeSeverity: SeverityLevel {
        if !appState.aiApiKey.isEmpty { return .p3 }
        switch appState.credentialSource {
        case .envFile, .environment: return .ok
        case .keychainOverride: return .p3
        case .missing: return .p2
        case .permissionError: return .p0
        }
    }

    private var aiSection: some View {
        #if INTERNAL_DGX
        let residentModels = DGXModel.all.filter { $0.group == .resident }
        let medicalModels = DGXModel.all.filter { $0.group == .medical }
        let alternateModels = DGXModel.all.filter { $0.group == .alternate }
        #endif

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("启用 AI 辅助")
                                    .font(AppPalette.bodyFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                Text("本地词典确定项直接免 AI 完成；仅对未命中或疑难原话发送脱敏文本与候选，结果经本地词典核验后回填。")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                            }
                            Spacer()
                            Toggle("", isOn: $appState.aiEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .tint(palette.primary)
                                .accessibilityIdentifier("settings.ai.enabledToggle")
                        }

                        if !appState.isAIConfigured {
                            let noticeShape = RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            HStack(spacing: 8) {
                                AIUnconfiguredBadge(text: "未配置 AI", compact: true, height: 22)
                                Text(appState.aiUnconfiguredReason ?? "未配置 AI")
                                    .font(AppPalette.compactFont(weight: .medium))
                                    .foregroundStyle(palette.inkBody)
                                    .lineLimit(1)
                                Text("· 本地词典查阅、快捷编码与批量本地匹配均可正常离线使用。")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(palette.dataSubtle, in: noticeShape)
                            .overlay(noticeShape.strokeBorder(palette.borderSubtle, lineWidth: 0.85))
                            .accessibilityIdentifier("settings.ai.unconfiguredNotice")
                        }

                        Divider().overlay(palette.borderSubtle)

                        // Endpoint preset selector
                        HStack(alignment: .top, spacing: 12) {
                            Text("服务端点")
                                .font(AppPalette.bodyFont(weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                                .frame(width: 84, alignment: .leading)
                                .padding(.top, 7)

                            VStack(alignment: .leading, spacing: 5) {
                                CleanDropdownButton {
                                    ForEach(EndpointID.allCases, id: \.self) { id in
                                        Button {
                                            appState.endpointID = id
                                        } label: {
                                            HStack {
                                                Text(endpointTitle(id))
                                                if appState.endpointID == id { Image(systemName: "checkmark") }
                                            }
                                        }
                                    }
                                } label: {
                                    FormDropdownLabel(title: endpointTitle(appState.endpointID), expand: true)
                                }
                                .accessibilityIdentifier("settings.ai.presetPicker")

                                if let sub = endpointSubtitle(appState.endpointID) {
                                    Text(sub)
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                }
                            }
                        }

                        if appState.endpointID == .custom {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 12) {
                                    Text("接口地址")
                                        .font(AppPalette.bodyFont(weight: .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .frame(width: 84, alignment: .leading)
                                    TextField("", text: $appState.aiCustomURL, prompt: Text(""))
                                        .textFieldStyle(.plain)
                                        .font(AppPalette.codeFont(size: 12))
                                        .foregroundStyle(palette.inkPrimary)
                                        .highContrastPlaceholder("https://.../v1", isEmpty: appState.aiCustomURL.isEmpty, font: AppPalette.codeFont(size: 12))
                                        .focused($customURLFocused)
                                        .onChange(of: appState.aiCustomURL) { _, _ in invalidCustomURL = nil }
                                        .padding(.horizontal, 10)
                                        .frame(height: AppPalette.formControlHeight)
                                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous).strokeBorder(invalidCustomURL != nil ? palette.semantic(.p0).fg : palette.borderStrong, lineWidth: invalidCustomURL != nil ? 1.4 : 0.85))
                                }
                                if let err = invalidCustomURL {
                                    Text(err)
                                        .font(AppPalette.microFont(weight: .medium))
                                        .foregroundStyle(palette.semantic(.p0).fg)
                                        .padding(.leading, 96)
                                }
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 12) {
                                    Text("模型名称")
                                        .font(AppPalette.bodyFont(weight: .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .frame(width: 84, alignment: .leading)
                                    TextField("", text: $appState.aiCustomModel, prompt: Text(""))
                                        .textFieldStyle(.plain)
                                        .font(AppPalette.codeFont(size: 12))
                                        .foregroundStyle(palette.inkPrimary)
                                        .highContrastPlaceholder("输入模型名称，如 glm-5.3-flash", isEmpty: appState.aiCustomModel.isEmpty, font: AppPalette.codeFont(size: 12))
                                        .focused($customModelFocused)
                                        .onChange(of: appState.aiCustomModel) { _, next in
                                            invalidCustomModel = nil
                                            let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                                            if let pending = pendingCustomEffort, !trimmed.isEmpty, appState.effortByModel[trimmed] == nil {
                                                appState.effortByModel[trimmed] = pending
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .frame(height: AppPalette.formControlHeight)
                                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous).strokeBorder(invalidCustomModel != nil ? palette.semantic(.p0).fg : palette.borderStrong, lineWidth: invalidCustomModel != nil ? 1.4 : 0.85))
                                }
                                if let err = invalidCustomModel {
                                    Text(err)
                                        .font(AppPalette.microFont(weight: .medium))
                                        .foregroundStyle(palette.semantic(.p0).fg)
                                        .padding(.leading, 96)
                                }
                            }

                            let trimmedCustomModel = appState.aiCustomModel.trimmingCharacters(in: .whitespacesAndNewlines)
                            let currentEffort: String? = trimmedCustomModel.isEmpty ? pendingCustomEffort : appState.effortByModel[trimmedCustomModel]
                            HStack(alignment: .top, spacing: 12) {
                                Text("思考深度")
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .frame(width: 84, alignment: .leading)
                                    .padding(.top, 7)

                                VStack(alignment: .leading, spacing: 5) {
                                    CleanDropdownButton {
                                        Button {
                                            pendingCustomEffort = nil
                                            if !trimmedCustomModel.isEmpty {
                                                appState.effortByModel.removeValue(forKey: trimmedCustomModel)
                                            }
                                        } label: {
                                            HStack {
                                                Text("默认（省略，由网关决定）")
                                                if currentEffort == nil { Image(systemName: "checkmark") }
                                            }
                                        }
                                        Divider()
                                        ForEach(LLMPreset.customEfforts, id: \.self) { level in
                                            Button {
                                                pendingCustomEffort = level
                                                if !trimmedCustomModel.isEmpty {
                                                    appState.effortByModel[trimmedCustomModel] = level
                                                }
                                            } label: {
                                                HStack {
                                                    Text("\(effortLabel(level))（\(level)）")
                                                    if currentEffort == level { Image(systemName: "checkmark") }
                                                }
                                            }
                                        }
                                    } label: {
                                        FormDropdownLabel(
                                            title: currentEffort.map { "\(effortLabel($0))（\($0)）" } ?? "默认（省略）",
                                            active: currentEffort != nil,
                                            expand: true
                                        )
                                    }
                                    .accessibilityIdentifier("settings.ai.customEffortPicker")

                                    Text("可选；默认省略不发送，支持按模型单独保存思考深度。")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                }
                            }
                        } else if appState.endpointID == .cms {
                            HStack(spacing: 12) {
                                Text("接口地址")
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .frame(width: 84, alignment: .leading)
                                Text(LLMPreset.cms.baseURL.absoluteString)
                                    .font(AppPalette.codeFont(size: 12))
                                    .foregroundStyle(palette.inkMuted)
                                    .textSelection(.enabled)
                                Spacer()
                            }

                            HStack(spacing: 12) {
                                Text("对话模型")
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .frame(width: 84, alignment: .leading)
                                HStack(spacing: 8) {
                                    Text(LLMPreset.cmsModel)
                                        .font(AppPalette.codeFont(size: 12, weight: .semibold))
                                        .foregroundStyle(palette.inkPrimary)
                                        .textSelection(.enabled)
                                    Spacer()
                                    Text("已锁定唯一模型")
                                        .font(AppPalette.microFont(weight: .medium))
                                        .foregroundStyle(palette.inkMuted)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: AppPalette.formControlHeight)
                                .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
                                        .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                                )
                                .accessibilityIdentifier("settings.ai.cmsLockedModel")
                            }

                            HStack(alignment: .top, spacing: 12) {
                                Text("思考深度")
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .frame(width: 84, alignment: .leading)
                                    .padding(.top, 7)
                                VStack(alignment: .leading, spacing: 5) {
                                    RefinedSegmentedControl(
                                        items: LLMPreset.cmsEfforts.map { SegmentedItem(value: $0, title: effortLabel($0)) },
                                        selection: Binding(
                                            get: { LLMPreset.cmsEffort(appState.effortByModel[LLMPreset.cmsModel]) },
                                            set: { appState.effortByModel[LLMPreset.cmsModel] = $0 }
                                        ),
                                        height: AppPalette.formControlHeight,
                                        outerRadius: AppPalette.formControlRadius
                                    )
                                    .accessibilityIdentifier("settings.ai.effortPicker")

                                    Text("默认轻度（推荐），兼顾临床批量编码速度与推理质量；单条人工复核按所选深度执行。")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                }
                                Spacer()
                            }
                        } else {
                            #if INTERNAL_DGX
                            HStack(spacing: 12) {
                                Text("接口地址")
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .frame(width: 84, alignment: .leading)
                                Text(appState.endpointID.url()?.absoluteString ?? "")
                                    .font(AppPalette.codeFont(size: 12))
                                    .foregroundStyle(palette.inkMuted)
                                    .textSelection(.enabled)
                                Spacer()
                            }

                            // Grouped 7-model picker
                            HStack(alignment: .top, spacing: 12) {
                                Text("对话模型")
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .frame(width: 84, alignment: .leading)
                                    .padding(.top, 7)

                                VStack(alignment: .leading, spacing: 6) {
                                    CleanDropdownButton {
                                        Section("常驻在线 · 推荐主力") {
                                            ForEach(residentModels) { m in
                                                Button {
                                                    appState.modelID = m.id
                                                } label: {
                                                    HStack {
                                                        Text(modelDisplayTitle(m))
                                                        if appState.modelID == m.id { Image(systemName: "checkmark") }
                                                    }
                                                }
                                            }
                                        }
                                        Section("按需唤醒 · 独立节点") {
                                            ForEach(medicalModels) { m in
                                                Button {
                                                    appState.modelID = m.id
                                                } label: {
                                                    HStack {
                                                        Text(modelDisplayTitle(m))
                                                        if appState.modelID == m.id { Image(systemName: "checkmark") }
                                                    }
                                                }
                                            }
                                        }
                                        Section("按需切模 · 暂替当前主力模型") {
                                            ForEach(alternateModels) { m in
                                                Button {
                                                    appState.modelID = m.id
                                                } label: {
                                                    HStack {
                                                        Text(modelDisplayTitle(m))
                                                        if appState.modelID == m.id { Image(systemName: "checkmark") }
                                                    }
                                                }
                                            }
                                        }
                                    } label: {
                                        FormDropdownLabel(
                                            title: selectedDGXModel.map(modelDisplayTitle) ?? appState.modelID,
                                            active: true,
                                            expand: true
                                        )
                                    }
                                    .accessibilityIdentifier("settings.ai.modelPicker")

                                    if let model = selectedDGXModel, !model.isAlwaysResident {
                                        HStack(spacing: 5) {
                                            Image(systemName: "exclamationmark.circle")
                                                .font(.system(size: 11))
                                                .foregroundStyle(palette.semantic(.p2).fg)
                                            Text(modelGroupNotice(model.group))
                                                .font(AppPalette.microFont())
                                                .foregroundStyle(palette.inkBody)
                                        }
                                    }
                                }
                            }

                            // Dynamic Thinking Effort Segmented Control (34pt matching form height)
                            if let model = selectedDGXModel {
                                HStack(alignment: .top, spacing: 12) {
                                    Text("思考深度")
                                        .font(AppPalette.bodyFont(weight: .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .frame(width: 84, alignment: .leading)
                                        .padding(.top, 7)

                                    VStack(alignment: .leading, spacing: 5) {
                                        if model.efforts.isEmpty {
                                            Text("非思考快答模式（不支持思考深度）")
                                                .font(AppPalette.compactFont())
                                                .foregroundStyle(palette.inkMuted)
                                                .padding(.horizontal, 12)
                                                .frame(height: AppPalette.formControlHeight)
                                                .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
                                                        .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                                                )
                                        } else {
                                            let currentEffort = appState.effortByModel[model.id] ?? model.defaultEffort ?? model.efforts[0]
                                            RefinedSegmentedControl(
                                                items: model.efforts.map { SegmentedItem(value: $0, title: effortLabel($0)) },
                                                selection: Binding(
                                                    get: { currentEffort },
                                                    set: { appState.effortByModel[model.id] = $0 }
                                                ),
                                                height: AppPalette.formControlHeight,
                                                outerRadius: AppPalette.formControlRadius
                                            )
                                            .accessibilityIdentifier("settings.ai.effortPicker")

                                            Text(
                                                model.id == "qwen"
                                                    ? "提示：qwen 开启思考深度时耗时偏长；如需更快批量响应可保持轻度或切换至 deepseek。"
                                                    : "批量编码按速度与质量平衡策略自动处理；单条人工复核按上方所选深度执行。"
                                            )
                                            .font(AppPalette.microFont())
                                            .foregroundStyle(palette.inkMuted)
                                        }
                                    }
                                    Spacer()
                                }
                            }
                            #endif
                        }

                        #if INTERNAL_DGX
                        if !TwoStageCodingOrchestrator.externalDistribution && appState.endpointID != .custom {
                            Divider().overlay(palette.borderSubtle)

                            HStack(alignment: .top, spacing: 12) {
                                Text("快速初判")
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .frame(width: 84, alignment: .leading)
                                    .padding(.top, 2)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Toggle(isOn: $appState.enableFastTriage) {
                                            Text("启用快速初判")
                                                .font(AppPalette.bodyFont(weight: .medium))
                                                .foregroundStyle(appState.aiEnabled && appState.fastTriageAvailable ? palette.inkPrimary : palette.inkMuted)
                                        }
                                        .toggleStyle(.switch)
                                        .controlSize(.small)
                                        .tint(palette.primary)
                                        .disabled(!appState.aiEnabled || !appState.fastTriageAvailable)
                                        .accessibilityIdentifier("settings.ai.fastTriageToggle")
                                        Spacer()
                                    }

                                    Text("启用后，本机集群初判服务会收到脱敏原话、分类和本地首选术语；若首选不匹配且无需拆分，会再核对最多五个不同首选术语（PT）对应的候选；所选模型返回检索词后，查到的候选也会按同样步骤核对；初判服务不可用时，由所选模型继续处理。")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                        .fixedSize(horizontal: false, vertical: true)

                                    if appState.aiEnabled && !appState.fastTriageAvailable {
                                        Text("当前未检测到可用本机集群凭据，快速初判未启用。")
                                            .font(AppPalette.microFont())
                                            .foregroundStyle(palette.inkMuted)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                        #endif

                        Divider().overlay(palette.borderSubtle)

                        // Credential source badge + empty override SecureField (never echoes auto-read key!)
                        HStack(alignment: .top, spacing: 12) {
                            Text("密钥状态")
                                .font(AppPalette.bodyFont(weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                                .frame(width: 84, alignment: .leading)
                                .padding(.top, 7)

                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    if appState.aiApiKey.isEmpty && appState.credentialSource == .missing {
                                        AIUnconfiguredBadge(text: appState.credentialStatus, compact: true, height: 22)
                                    } else {
                                        SeverityBadge(severity: credentialBadgeSeverity, text: appState.credentialStatus)
                                    }
                                    if appState.credentialSource == .keychainOverride {
                                        GhostActionButton("恢复环境自动识别", icon: "arrow.uturn.backward") {
                                            do {
                                                try appState.saveAIOverride(nil)
                                                keychainFeedback = ("已移除钥匙串覆盖，恢复环境自动识别", .ok)
                                            } catch {
                                                keychainFeedback = (error.localizedDescription, .p0)
                                            }
                                        }
                                    }
                                }

                                HStack(spacing: 8) {
                                    SecureField("", text: $appState.aiApiKey, prompt: Text(""))
                                        .id(appState.endpointID)
                                        .textFieldStyle(.plain)
                                        .font(AppPalette.codeFont(size: 12))
                                        .foregroundStyle(palette.inkPrimary)
                                        .highContrastPlaceholder(
                                            appState.endpointID == .custom ? "输入此接口的 API 密钥" : "输入覆盖密钥（留空则自动读取本机环境）",
                                            isEmpty: appState.aiApiKey.isEmpty,
                                            font: AppPalette.codeFont(size: 12)
                                        )
                                        .padding(.horizontal, 10)
                                        .frame(height: AppPalette.formControlHeight)
                                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))

                                    if !appState.aiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        SecondaryActionButton(title: "保存到钥匙串", form: true) {
                                            do {
                                                try appState.saveAIOverride(appState.aiApiKey)
                                                keychainFeedback = ("已安全保存至系统钥匙串", .ok)
                                            } catch {
                                                keychainFeedback = (error.localizedDescription, .p0)
                                            }
                                        }
                                        GhostActionButton("清空", compact: false) {
                                            appState.resetAICredential()
                                        }
                                    }
                                }

                                if let fb = keychainFeedback {
                                    Text(fb.text)
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.semantic(fb.severity).fg)
                                }
                            }
                        }

                        // Two-stage safe test buttons
                        HStack(spacing: 8) {
                            Spacer().frame(width: 84)
                            PrimaryActionButton(
                                title: appState.aiTesting ? "测试中…" : "测试连通",
                                icon: "bolt.horizontal",
                                form: true,
                                isEnabled: appState.isAIConfigured && !appState.aiTesting
                            ) {
                                runTwoStageProbe()
                            }
                            .accessibilityIdentifier("settings.ai.testButton")

                            SecondaryActionButton(
                                title: "刷新状态",
                                icon: "arrow.clockwise",
                                form: true,
                                isEnabled: appState.isAIConfigured && !appState.aiTesting
                            ) {
                                refreshCatalogOnly()
                            }
                            .accessibilityIdentifier("settings.ai.modelsButton")

                            if !appState.isAIConfigured, let reason = appState.aiUnconfiguredReason {
                                Text("\(reason)，完成配置后可测试连通与刷新状态")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                            }
                        }

                        if let status = appState.aiTestStatus {
                            HStack(spacing: 8) {
                                Text(status)
                                    .font(AppPalette.compactFont(weight: .medium))
                                    .foregroundStyle(lastProbeIsError ? palette.semantic(.p1).fg : palette.inkPrimary)
                                    .lineLimit(2)
                                Spacer(minLength: 4)
                                if lastProbeIsError, let diag = lastProbeDiagnostic, !diag.isEmpty {
                                    GhostActionButton("复制诊断", icon: "doc.on.doc", tint: palette.inkBody) {
                                        appState.copyToPasteboard(diag, toastMessage: "已复制诊断信息")
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                            )
                            .accessibilityIdentifier("settings.ai.probeStatus")
                        }

                        if let probe = catalogProbe, !probe.models.isEmpty, appState.endpointID != .cms || probe.models == [LLMPreset.cmsModel] {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(
                                    appState.endpointID == .cms
                                        ? "实时状态（目录响应 \(probe.elapsedMS) 毫秒 · 密钥有效）"
                                        : "实时模型状态（目录响应 \(probe.elapsedMS) 毫秒 · 密钥有效）"
                                )
                                    .font(AppPalette.microFont(weight: .semibold))
                                    .foregroundStyle(palette.inkMuted)
                                if appState.endpointID == .cms {
                                    let st = probe.status[LLMPreset.cmsModel] ?? .resident
                                    let stColor = Self.modelStatusColor(for: st, isCurrent: true, palette: palette)
                                    HStack(spacing: 5) {
                                        Text(LLMPreset.cmsModel)
                                            .font(AppPalette.codeFont(size: 11, weight: .semibold))
                                            .foregroundStyle(palette.textAccentHover)
                                            .lineLimit(1)
                                        Text(st == .resident ? "可用" : st.rawValue)
                                            .font(AppPalette.microFont(weight: .medium))
                                            .foregroundStyle(stColor)
                                            .lineLimit(1)
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 9)
                                    .frame(height: 26)
                                    .background(palette.primaryTint, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .strokeBorder(palette.primary.opacity(0.45), lineWidth: 0.8)
                                    )
                                    .accessibilityIdentifier("settings.ai.modelStatus.\(LLMPreset.cmsModel)")
                                } else {
                                    ModelStatusFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                                        ForEach(probe.models, id: \.self) { m in
                                            let st = probe.status[m] ?? .unknown
                                            let isCurrent = appState.modelID == m
                                            let stColor = Self.modelStatusColor(for: st, isCurrent: isCurrent, palette: palette)
                                            Button {
                                                #if INTERNAL_DGX
                                                if DGXModel.find(m) != nil {
                                                    appState.modelID = m
                                                }
                                                #else
                                                if appState.endpointID == .custom { appState.aiCustomModel = m }
                                                #endif
                                            } label: {
                                                HStack(spacing: 5) {
                                                    Text(m)
                                                        .font(AppPalette.codeFont(size: 11, weight: isCurrent ? .semibold : .medium))
                                                        .foregroundStyle(isCurrent ? palette.textAccentHover : palette.inkPrimary)
                                                        .lineLimit(1)
                                                    Text(st.rawValue)
                                                        .font(AppPalette.microFont(weight: .medium))
                                                        .foregroundStyle(stColor)
                                                        .lineLimit(1)
                                                }
                                                .fixedSize(horizontal: true, vertical: false)
                                                .padding(.horizontal, 9)
                                                .frame(height: 26)
                                                .background(isCurrent ? palette.primaryTint : palette.dataSubtle, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                        .strokeBorder(isCurrent ? palette.primary.opacity(0.45) : palette.borderSubtle, lineWidth: 0.8)
                                                )
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityIdentifier("settings.ai.modelStatus.\(m)")
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 1)
                                    .accessibilityIdentifier("settings.ai.modelStatusList")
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

    // MARK: - Appearance & Shortcuts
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
                        ("⌘1 / ⌘2 / ⌘3 / ⌘4", "词典查阅 / 快捷编码 / 项目工作台 / 决策库"),
                        ("⌘, / ⌘⇧N", "打开设置 / 新建研究项目"),
                        ("⌘I", "导入新临床清单（自动识别新建编码或医学审核）"),
                        ("⌘⇧L", "一键切换浅色 / 深色外观"),
                        ("⌘[ / ⌘]", "导航后退 / 前进（5 级树秒回项目工作台）"),
                        ("⌥⌘I / Esc", "展开或收起右侧检查器与抽屉"),
                        ("⌘K", "快捷跳转面板"),
                        ("⌘B / ⌘⇧H", "收藏夹 / 当前会话操作历史"),
                        ("⌘F / /", "聚焦智能检索输入框"),
                        ("⌘C", "复制选中文本或 8 位 MedDRA 代码"),
                        ("↑ / ↓ / J / K", "列表上下移动"),
                        ("E / R / U / D", "项目工作台：改码 / 忽略 / 清除 / 详情")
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
            ("L1", "临床同义词 \(allRules.filter { $0.tier == "L1" }.count)"),
            ("L2", "检验缩写 \(allRules.filter { $0.tier == "L2" }.count)"),
            ("L3", "核对警示 \(allRules.filter { $0.tier == "L3" }.count)"),
            ("trend", "检验趋势 \(allRules.filter { $0.tier == "trend" }.count)")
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
                            .foregroundStyle(active ? palette.textAccentHover : palette.inkBody)
                            .padding(.horizontal, 9)
                            .frame(height: AppPalette.toolbarControlHeight)
                            .background(active ? palette.rowSelected : palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous).strokeBorder(active ? palette.primary.opacity(0.4) : palette.borderSubtle, lineWidth: 0.85))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                TextField("", text: $ruleSearch, prompt: Text(""))
                    .textFieldStyle(.plain)
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkPrimary)
                    .highContrastPlaceholder("筛选规则…", isEmpty: ruleSearch.isEmpty, font: AppPalette.compactFont())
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

    // MARK: - About & Local Privacy (dynamic Bundle.main version)
    private var privacySection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    BrandIconMark(size: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MedDRA 智能编码")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("macOS 原生医学编码工作站 · v\(appVersion)")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                }

                DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("· 词典目录严格只读，本地词典缓存独立保存在系统缓存目录。")
                        Text("· 未开启 AI 时全程离线；开启后仅发送脱敏原话、域与最多 12 个本地候选。")
                        Text("· CMS 网关可读取本机环境变量或个人配置文件中的密钥。手填密钥可保存到系统钥匙串，密钥不写入偏好设置或日志。")
                        Text("· 默认导出的编码 Excel 仅在原表最右侧追加 6 个纯临床 MedDRA 编码列并保留原表格式与公式；另可按需导出 16 列 WHODrug 互通 CSV。")
                    }
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkBody)
                    .padding(14)
                }

                Text("MedDRA® 注册商标归 ICH 所有；本软件不含亦不分发词典数据。")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
            }
            .padding(20)
        }
    }

    // MARK: - Single-GET Safe Endpoint Probe (user-initiated only)
    private func runTwoStageProbe() {
        guard appState.isAIConfigured else { appState.aiTestStatus = appState.aiUnconfiguredReason; return }
        if appState.endpointID == .custom {
            let urlStr = appState.aiCustomURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if urlStr.isEmpty || !urlStr.lowercased().hasPrefix("https://") || URL(string: urlStr) == nil {
                invalidCustomURL = "请填写有效的 HTTPS 接口地址（如 https://example.com/v1）"
                customURLFocused = true
                return
            }
            if appState.aiCustomModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                invalidCustomModel = "请填写模型名称（如 glm-5.3-flash）"
                customModelFocused = true
                return
            }
        }
        invalidCustomURL = nil
        invalidCustomModel = nil
        aiDiagnosticGen &+= 1
        let gen = aiDiagnosticGen
        let rev = appState.aiConfigRevision
        let client = appState.aiClient
        appState.aiTesting = true
        lastProbeDiagnostic = nil
        lastProbeIsError = false
        appState.aiTestStatus = "正在核对模型目录与密钥状态…"
        Task {
            do {
                let tok = try await client.probeConnection { cat in
                    guard self.aiDiagnosticGen == gen, self.appState.aiConfigRevision == rev else { throw CancellationError() }
                    self.catalogProbe = DisplayModelCatalog(probe: cat)
                    self.appState.aiAvailableModels = cat.models
                    let st = cat.status[client.preset.model]?.rawValue ?? "未知"
                    self.appState.aiTestStatus = self.appState.endpointID == .cms
                        ? "模型目录已连通（\(LLMPreset.cmsModel) 可用），正在验证模型响应…"
                        : "模型目录已连通（\(cat.models.count) 个对话模型 · 当前 \(client.preset.model)：\(st)），正在验证模型响应…"
                }
                let diag = await client.lastProbe
                await MainActor.run {
                    guard self.aiDiagnosticGen == gen, self.appState.aiConfigRevision == rev else { return }
                    let totalSec = String(format: "%.2f", Double(diag?.elapsedMS ?? 0) / 1000.0)
                    let retryNote = (diag?.attempts ?? 1) > 1 ? " · 自动重试 \((diag?.attempts ?? 1) - 1) 次后恢复" : ""
                    let visibleNote = (diag?.visibleCharacters ?? 0) > 0 ? " · 已确认有效正文回复" : ""
                    switch tok {
                    case .success(let ms):
                        let firstSec = String(format: "%.2f", Double(ms) / 1000.0)
                        self.appState.aiTestStatus = "测通成功 · 总用时 \(totalSec) 秒（首段响应 \(firstSec) 秒）\(visibleNote)\(retryNote)"
                    case .requiresConfirmation:
                        self.appState.aiTestStatus = "目录测通成功（\(totalSec) 秒）· 请确认后再向当前模型发送实测请求"
                        self.pendingEvictionClient = client
                        self.pendingEvictionRevision = rev
                        self.showEvictionAlert = true
                    }
                    self.appState.aiTesting = false
                }
            } catch {
                let diag = await client.lastProbe
                await MainActor.run {
                    guard self.aiDiagnosticGen == gen, self.appState.aiConfigRevision == rev else { return }
                    let cleaned = Self.cleanAIError(error)
                    let stageText = diag.map { "阶段：\($0.stage) · 用时：\($0.elapsedMS) ms · 尝试：\($0.attempts) 次 · 可见字符：\($0.visibleCharacters) · 错误：\($0.failure ?? cleaned)" }
                    self.lastProbeDiagnostic = stageText ?? (error as? LLMClient.Failure)?.diagnostic ?? error.localizedDescription
                    self.lastProbeIsError = true
                    let stageHint = diag.map { "（\($0.stage)阶段）" } ?? ""
                    self.appState.aiTestStatus = "连接失败\(stageHint)：\(cleaned)"
                    self.appState.aiTesting = false
                }
            }
        }
    }

    private func runConfirmedFirstTokenProbe() {
        guard let client = pendingEvictionClient, pendingEvictionRevision == appState.aiConfigRevision else { return }
        pendingEvictionClient = nil
        aiDiagnosticGen &+= 1
        let gen = aiDiagnosticGen
        let rev = appState.aiConfigRevision
        appState.aiTesting = true
        lastProbeDiagnostic = nil
        lastProbeIsError = false
        let isWake = client.preset.model == "lingsante"
        appState.aiTestStatus = isWake
            ? "正在唤醒医疗多模态模型并等待首字响应（约 5 秒）…"
            : "正在切换模型并等待首字响应（约 1–3 分钟）…"
        Task {
            do {
                let tok = try await client.probeFirstToken(confirmedEviction: true)
                await MainActor.run {
                    guard self.aiDiagnosticGen == gen, self.appState.aiConfigRevision == rev else { return }
                    if case .success(let ms) = tok {
                        if let catMS = self.catalogProbe?.elapsedMS {
                            self.appState.aiTestStatus = "测通成功 · 目录 \(catMS) ms · 首字 \(ms) ms"
                        } else {
                            self.appState.aiTestStatus = "测通成功 · 首字 \(ms) ms"
                        }
                    }
                    self.appState.aiTesting = false
                }
            } catch {
                await MainActor.run {
                    guard self.aiDiagnosticGen == gen, self.appState.aiConfigRevision == rev else { return }
                    let cleaned = Self.cleanAIError(error)
                    self.lastProbeDiagnostic = (error as? LLMClient.Failure)?.diagnostic ?? error.localizedDescription
                    self.lastProbeIsError = true
                    self.appState.aiTestStatus = "发送实测请求失败：\(cleaned)"
                    self.appState.aiTesting = false
                }
            }
        }
    }

    private func refreshCatalogOnly() {
        guard appState.isAIConfigured else { appState.aiTestStatus = appState.aiUnconfiguredReason; return }
        aiDiagnosticGen &+= 1
        let gen = aiDiagnosticGen
        let rev = appState.aiConfigRevision
        let client = appState.aiClient
        appState.aiTesting = true
        lastProbeDiagnostic = nil
        lastProbeIsError = false
        Task {
            do {
                let cat = try await client.probeCatalog()
                await MainActor.run {
                    guard self.aiDiagnosticGen == gen, self.appState.aiConfigRevision == rev else { return }
                    self.catalogProbe = DisplayModelCatalog(probe: cat)
                    self.appState.aiAvailableModels = cat.models
                    self.appState.aiTestStatus = self.appState.endpointID == .cms
                        ? "状态正常 · \(LLMPreset.cmsModel) 可用 · 目录 \(cat.elapsedMS) ms"
                        : "已刷新 \(cat.models.count) 个对话模型 · 目录 \(cat.elapsedMS) ms"
                    self.appState.aiTesting = false
                }
            } catch {
                await MainActor.run {
                    guard self.aiDiagnosticGen == gen, self.appState.aiConfigRevision == rev else { return }
                    let cleaned = Self.cleanAIError(error)
                    self.lastProbeDiagnostic = (error as? LLMClient.Failure)?.diagnostic ?? error.localizedDescription
                    self.lastProbeIsError = true
                    self.appState.aiTestStatus = "刷新失败：\(cleaned)"
                    self.appState.aiTesting = false
                }
            }
        }
    }
}

struct ModelStatusFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + horizontalSpacing + size.width > maxWidth {
                currentY += rowHeight + verticalSpacing
                currentX = 0
                rowHeight = 0
            }
            let itemEndX = currentX == 0 ? size.width : currentX + horizontalSpacing + size.width
            usedWidth = max(usedWidth, itemEndX)
            currentX = itemEndX
            rowHeight = max(rowHeight, size.height)
        }

        let totalHeight = currentY + rowHeight
        let resolvedWidth: CGFloat
        if let proposed = proposal.width, proposed.isFinite {
            resolvedWidth = proposed
        } else {
            resolvedWidth = usedWidth
        }
        return CGSize(width: resolvedWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width > 0 ? bounds.width : .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + horizontalSpacing + size.width > maxWidth {
                currentY += rowHeight + verticalSpacing
                currentX = 0
                rowHeight = 0
            }
            let xOffset = currentX == 0 ? 0 : currentX + horizontalSpacing
            subview.place(
                at: CGPoint(x: bounds.minX + xOffset, y: bounds.minY + currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            currentX = xOffset + size.width
            rowHeight = max(rowHeight, size.height)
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
            .frame(width: 840, height: 610)
            .background(palette.canvas)
    }
}
