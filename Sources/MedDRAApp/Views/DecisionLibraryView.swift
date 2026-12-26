import AppKit
import MedDRACore
import SwiftUI
import UniformTypeIdentifiers

/// ⌘4 分层决策库: 当前项目专属决策 › 全局通用决策 › 本地词典规则 › AI 辨析
struct DecisionLibraryView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState

    @State private var searchText = ""
    @State private var domainFilter: CodingType? = nil
    @State private var versionFilter: String? = nil
    @State private var projectEntries: [SavedDecision] = []
    @State private var globalEntries: [SavedDecision] = []
    @State private var selectedID: String? = nil
    @State private var editRationale = ""
    @State private var deletingEntry: SavedDecision? = nil
    @State private var promotionConflict: (existing: SavedDecision, proposed: SavedDecision)? = nil
    @State private var overrideTarget: RecodeTarget? = nil
    @FocusState private var rationaleFocused: Bool

    private var activeScope: DecisionLibraryScope {
        if appState.selectedProject == nil { return .global }
        return appState.decisionLibraryScope
    }

    private var entries: [SavedDecision] {
        activeScope == .project ? projectEntries : globalEntries
    }

    private var activeStore: DecisionStore {
        if activeScope == .project, let pStore = appState.projectDecisionStore {
            return pStore
        }
        return appState.globalDecisionStore
    }

    private var availableVersions: [String] {
        Array(Set((projectEntries + globalEntries).map(\.dictionaryVersion)))
            .sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending })
    }

    private var selected: SavedDecision? {
        if let id = selectedID, let found = entries.first(where: { $0.id == id }) { return found }
        return entries.first
    }

    private func decisionKey(_ d: SavedDecision) -> String {
        "\(d.normalizedRawTerm)|\(d.domain.rawValue)|\(d.dictionaryVersion)|\(d.sourceSignature ?? "")"
    }

    private var globalByKey: [String: SavedDecision] {
        Dictionary(globalEntries.map { (decisionKey($0), $0) }, uniquingKeysWith: { _, latest in latest })
    }

    private var projectByKey: [String: SavedDecision] {
        Dictionary(projectEntries.map { (decisionKey($0), $0) }, uniquingKeysWith: { _, latest in latest })
    }

    var body: some View {
        VStack(spacing: 0) {
            pageHeader

            // Priority notice bar (26pt)
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkMuted)
                Text("自动复用顺序：当前项目专属决策 › 全局通用决策 › 本地词典规则 › AI 辨析")
                    .font(AppPalette.microFont(weight: .medium))
                    .foregroundStyle(palette.inkMuted)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 26)
            .background(palette.dataSubtle)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.borderSubtle).frame(height: 0.75)
            }
            .padding(.horizontal, AppPalette.outerPadding)
            .padding(.bottom, 8)

            HStack(spacing: 10) {
                listPane
                    .frame(minWidth: 420, maxWidth: .infinity)
                detailPane
                    .frame(width: 356)
            }
            .padding(.horizontal, AppPalette.outerPadding)
            .padding(.bottom, AppPalette.outerPadding)
        }
        .onAppear {
            if appState.selectedProject == nil {
                appState.decisionLibraryScope = .global
            }
        }
        .onChange(of: appState.projectID) { _, newID in
            appState.decisionLibraryScope = newID == nil ? .global : .project
            selectedID = nil
        }
        .task(id: "\(appState.projectID?.uuidString ?? "none")|\(searchText)|\(domainFilter?.rawValue ?? "")|\(versionFilter ?? "")|\(appState.decisionRevision)") {
            await reload()
        }
        .confirmationDialog(
            "删除这条决策记录？",
            isPresented: Binding(get: { deletingEntry != nil }, set: { if !$0 { deletingEntry = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let entry = deletingEntry { deleteDecision(entry) }
            }
            Button("取消", role: .cancel) { deletingEntry = nil }
        }
        .sheet(isPresented: Binding(
            get: { promotionConflict != nil },
            set: { if !$0 { promotionConflict = nil } }
        )) {
            if let conflict = promotionConflict {
                DecisionPromotionConflictSheet(
                    existing: conflict.existing,
                    proposed: conflict.proposed,
                    projectCode: appState.selectedProject?.studyCode ?? "当前项目",
                    reader: appState.activeReader,
                    language: appState.language,
                    onCancel: { promotionConflict = nil },
                    onConfirmOverwrite: {
                        let existing = conflict.existing
                        let proposed = conflict.proposed
                        promotionConflict = nil
                        Task {
                            do {
                                let res = try await appState.promoteDecisionToGlobal(proposed, replacing: existing)
                                switch res {
                                case .saved:
                                    appState.showToast("已覆盖并更新全局通用决策库", severity: .ok)
                                case .conflict(let newer, let prop):
                                    promotionConflict = (newer, prop)
                                    appState.showToast("全局记录刚被修改，请重新核对后确认", severity: .p2)
                                }
                            } catch {
                                appState.showToast(error.localizedDescription, severity: .p0)
                            }
                        }
                    }
                )
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
            }
        }
        .sheet(item: $overrideTarget) { target in
            RecodeSheet(appState: appState, target: target)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
    }

    private var pageHeader: some View {
        PageHeader {
            HStack(spacing: 10) {
                Text("决策库")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .fixedSize(horizontal: true, vertical: false)

                let projectTitle = appState.selectedProject.map { "当前项目 · \($0.studyCode)" } ?? "当前项目"
                RefinedSegmentedControl(
                    items: [
                        SegmentedItem(value: DecisionLibraryScope.project, title: projectTitle, count: appState.selectedProject != nil ? projectEntries.count : nil),
                        SegmentedItem(value: DecisionLibraryScope.global, title: "全局通用", count: globalEntries.count)
                    ],
                    selection: Binding(
                        get: { activeScope },
                        set: { next in
                            if next == .project && appState.selectedProject == nil {
                                appState.showToast("请先在左侧栏切换或新建研究项目", severity: .p2)
                                return
                            }
                            appState.decisionLibraryScope = next
                            selectedID = nil
                        }
                    )
                )
                .help(appState.selectedProject == nil ? "请先在左侧栏切换或新建研究项目" : "切换查看当前项目专属决策或全局通用决策")
                .accessibilityIdentifier("decisions.scopeToggle")

                let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkMuted)
                    TextField("", text: $searchText, prompt: Text(""))
                        .textFieldStyle(.plain)
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkPrimary)
                        .highContrastPlaceholder("搜索原话 / 代码 / 说明…", isEmpty: searchText.isEmpty, font: AppPalette.compactFont())
                }
                .padding(.horizontal, 8)
                .frame(width: 196, height: AppPalette.toolbarControlHeight)
                .background(palette.dataSurface, in: shape)
                .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
            }
        } trailing: {
            HStack(spacing: 8) {
                CleanDropdownButton {
                    Button("全部分类") { domainFilter = nil }
                    Divider()
                    ForEach([CodingType.ae, .mh, .sh, .pr, .allergy, .ds, .other], id: \.self) { d in
                        Button(d.labelZh) { domainFilter = d }
                    }
                } label: {
                    ToolbarDropdownLabel(title: domainFilter?.chineseShortName ?? "全部分类", active: domainFilter != nil)
                }

                CleanDropdownButton {
                    Button("全部版本") { versionFilter = nil }
                    Divider()
                    ForEach(availableVersions, id: \.self) { ver in
                        Button("MedDRA \(ver)") { versionFilter = ver }
                    }
                } label: {
                    ToolbarDropdownLabel(title: versionFilter.map { "v\($0)" } ?? "全部版本", active: versionFilter != nil)
                }

                CleanDropdownButton {
                    Button("导入决策库备份…") { importJSON(into: activeStore) }
                    Button("导出当前列表备份…") { exportJSON(store: activeStore, nameSuffix: activeScope == .project ? (appState.selectedProject?.studyCode ?? "项目") : "全局通用") }
                    if appState.projectDecisionStore != nil {
                        Divider()
                        Button("导出全局通用备份…") { exportJSON(store: appState.globalDecisionStore, nameSuffix: "全局通用") }
                    }
                } label: {
                    ToolbarDropdownLabel(title: "更多", icon: "ellipsis", showsChevron: false)
                }
            }
        }
    }

    private var listPane: some View {
        DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("原话 / 分类 / 来源").frame(maxWidth: .infinity, alignment: .leading)
                    Text("LLT 代码").frame(width: 90, alignment: .leading)
                    Text("版本").frame(width: 60, alignment: .center)
                }
                .font(AppPalette.compactFont(weight: .semibold))
                .foregroundStyle(palette.inkMuted)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(palette.dataSubtle)

                Divider().overlay(palette.borderSubtle)

                if entries.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "bookmark.square")
                            .font(.system(size: 30))
                            .foregroundStyle(palette.inkMuted)
                        Text(activeScope == .project ? "当前项目暂无专属决策" : "全局决策库为空")
                            .font(AppPalette.sectionFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("在项目工作台或快捷编码中保存人工决定后，后续同词自动复用。")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(entries) { entry in
                                let active = selected?.id == entry.id
                                let key = decisionKey(entry)
                                let overridesGlobal = activeScope == .project && globalByKey[key].map { $0.lltCode != entry.lltCode } == true
                                let customizedInProject = activeScope == .global && appState.selectedProject != nil && projectByKey[key] != nil

                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(entry.normalizedRawTerm)
                                                .font(AppPalette.bodyFont(weight: active ? .semibold : .medium))
                                                .foregroundStyle(palette.inkPrimary)
                                                .lineLimit(1)
                                            if overridesGlobal {
                                                SeverityBadge(severity: .p2, text: "已覆盖全局")
                                                    .help(globalByKey[key].map { "全局通用编码为 LLT \($0.lltCode)" } ?? "")
                                            } else if customizedInProject {
                                                SeverityBadge(severity: .p3, text: "本项目已另行定制")
                                            }
                                        }
                                        let scopeSource = activeScope == .project
                                            ? "\(appState.selectedProject?.studyCode ?? "项目") 专属"
                                            : "全局通用"
                                        Text("\(entry.domain.chineseShortName) · \(scopeSource)")
                                            .font(AppPalette.microFont())
                                            .foregroundStyle(active ? palette.inkBody : palette.inkMuted)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    Text(String(entry.lltCode))
                                        .font(AppPalette.codeFont(size: 12, weight: .medium))
                                        .foregroundStyle(active ? palette.textAccentHover : palette.textAccent)
                                        .frame(width: 90, alignment: .leading)

                                    Text("v\(entry.dictionaryVersion)")
                                        .font(AppPalette.codeFont(size: 11))
                                        .foregroundStyle(active ? palette.inkBody : palette.inkMuted)
                                        .frame(width: 60, alignment: .center)
                                }
                                .padding(.horizontal, 14)
                                .frame(height: 54)
                                .contentShape(Rectangle())
                                .interactiveRowStyle(selected: active, cornerRadius: 0, baseBackground: palette.dataSurface)
                                .onTapGesture {
                                    selectedID = entry.id
                                    editRationale = entry.rationale
                                }
                                .contextMenu {
                                    Button("复制 8 位 LLT 代码 (\(String(entry.lltCode)))") {
                                        appState.copyToPasteboard(String(entry.lltCode), toastMessage: "已复制代码 \(String(entry.lltCode))")
                                    }
                                    Button("复制原话与编码（LLT · PT · SOC）") {
                                        copyDecisionSummary(entry)
                                    }
                                    if activeScope == .project {
                                        Button("提升为全局通用…") {
                                            promoteEntry(entry)
                                        }
                                    }
                                    Divider()
                                    Button("在 5 级树中定位") {
                                        locateTerm(code: entry.lltCode, level: .llt)
                                    }
                                    .disabled(appState.activeReader?.term(code: entry.lltCode, level: .llt) == nil)
                                    Button("编辑决策说明") {
                                        selectedID = entry.id
                                        editRationale = entry.rationale
                                        rationaleFocused = true
                                    }
                                    Button("删除此条决策…", role: .destructive) {
                                        deletingEntry = entry
                                    }
                                }
                                Divider().overlay(palette.borderSubtle)
                            }
                        }
                    }
                }
            }
        }
    }

    private var detailPane: some View {
        DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
            if let entry = selected {
                let llt = appState.activeReader?.term(code: entry.lltCode, level: .llt)
                let pt = appState.activeReader?.term(code: entry.ptCode, level: .pt)
                let soc = appState.activeReader?.term(code: entry.socCode, level: .soc)
                let key = decisionKey(entry)

                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 6) {
                        SeverityBadge(
                            severity: activeScope == .project ? .p2 : .p3,
                            text: activeScope == .project ? "\(appState.selectedProject?.studyCode ?? "项目") 专属" : "全局通用"
                        )
                        SeverityBadge(severity: .ok, text: entry.domain.chineseShortName)
                        Text("v\(entry.dictionaryVersion)")
                            .font(AppPalette.codeFont(size: 11))
                            .foregroundStyle(palette.inkMuted)
                        Spacer()
                        GhostActionButton(icon: "trash", tint: palette.semantic(.p1).fg, help: "删除记录") {
                            deletingEntry = entry
                        }
                    }

                    Text(entry.normalizedRawTerm)
                        .font(AppPalette.titleFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)

                    if activeScope == .global, let study = appState.selectedProject {
                        let custom = projectByKey[key]
                        HStack(spacing: 6) {
                            Image(systemName: custom == nil ? "checkmark.circle" : "pencil.circle")
                                .font(.system(size: 11.5))
                                .foregroundStyle(custom == nil ? palette.semantic(.ok).fg : palette.textAccentHover)
                            Text(custom == nil
                                 ? "当前项目 \(study.studyCode) 正沿用此全局决策"
                                 : "当前项目 \(study.studyCode) 已另行定制（LLT \(String(custom!.lltCode))）")
                                .font(AppPalette.microFont(weight: .medium))
                                .foregroundStyle(palette.inkBody)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    }

                    DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                        VStack(alignment: .leading, spacing: 7) {
                            clickableCodeRow("LLT", code: entry.lltCode, level: .llt, name: llt?.displayPrimary(language: appState.language) ?? "")
                            clickableCodeRow("PT", code: entry.ptCode, level: .pt, name: pt?.displayPrimary(language: appState.language) ?? "")
                            clickableCodeRow("主 SOC", code: entry.socCode, level: .soc, name: soc?.displayPrimary(language: appState.language) ?? "")
                            detailRow("更新时间", entry.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        }
                        .padding(12)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("决策说明")
                            .font(AppPalette.compactFont(weight: .semibold))
                            .foregroundStyle(palette.inkBody)
                        TextEditor(text: $editRationale)
                            .font(AppPalette.compactFont())
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .frame(height: 88)
                            .focused($rationaleFocused)
                            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))
                    }

                    HStack(spacing: 8) {
                        if activeScope == .project {
                            SecondaryActionButton(
                                title: "提升为全局通用",
                                icon: "arrow.up.circle",
                                form: true,
                                isEnabled: appState.activeReader != nil && !appState.projectDictionaryMismatch
                            ) {
                                promoteEntry(entry)
                            }
                            .accessibilityIdentifier("decisions.promoteGlobal")
                        } else if let study = appState.selectedProject, let pStore = appState.projectDecisionStore, let reader = appState.activeReader {
                            SecondaryActionButton(
                                title: "在 \(study.studyCode) 中定制",
                                icon: "square.and.pencil",
                                form: true,
                                isEnabled: !appState.projectDictionaryMismatch
                            ) {
                                overrideTarget = RecodeTarget(
                                    termID: entry.id,
                                    rawTerm: entry.normalizedRawTerm,
                                    codingType: entry.domain,
                                    decision: nil,
                                    suggestion: nil,
                                    initialLLTCode: entry.lltCode,
                                    initialNote: entry.rationale,
                                    titleOverride: "在 \(study.studyCode) 中单独覆盖",
                                    onSaveOverride: { lltCode, _, note in
                                        do {
                                            _ = try await pStore.save(
                                                domain: entry.domain,
                                                rawTerm: entry.normalizedRawTerm,
                                                lltCode: lltCode,
                                                rationale: note,
                                                reader: reader
                                            )
                                            appState.notifyDecisionStoreChanged()
                                            appState.decisionLibraryScope = .project
                                            appState.showToast("已存入 \(study.studyCode) 专属决策库", severity: .ok)
                                            return true
                                        } catch {
                                            appState.showToast(error.localizedDescription, severity: .p0)
                                            return false
                                        }
                                    }
                                )
                            }
                        }
                        Spacer()
                        PrimaryActionButton(title: "保存修改", icon: "checkmark", form: true, isEnabled: appState.activeReader != nil) {
                            saveRationale(for: entry)
                        }
                    }

                    Spacer()
                }
                .padding(16)
                .onAppear { editRationale = entry.rationale }
                .onChange(of: entry.id) { _, _ in editRationale = entry.rationale }
            } else {
                VStack {
                    Spacer()
                    Text("选择左侧条目查看或编辑")
                        .font(AppPalette.bodyFont())
                        .foregroundStyle(palette.inkMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func clickableCodeRow(_ label: String, code: UInt32, level: TermLevel, name: String) -> some View {
        let canLocate = appState.activeReader?.term(code: code, level: level) != nil
        return HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(AppPalette.microFont())
                .foregroundStyle(palette.inkMuted)
                .frame(width: 48, alignment: .leading)
            Button {
                locateTerm(code: code, level: level)
            } label: {
                Text("\(String(code)) \(name)")
                    .font(AppPalette.codeFont(size: 11.5))
                    .foregroundStyle(canLocate ? palette.textAccent : palette.inkPrimary)
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .disabled(!canLocate)
            .help(canLocate ? "点击在 5 级树中定位" : "")
            Spacer(minLength: 2)
            GhostActionButton(icon: "doc.on.doc", help: "复制代码 \(String(code))") {
                appState.copyToPasteboard(String(code), toastMessage: "已复制代码 \(String(code))")
            }
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(AppPalette.microFont())
                .foregroundStyle(palette.inkMuted)
                .frame(width: 48, alignment: .leading)
            Text(value)
                .font(AppPalette.codeFont(size: 11.5))
                .foregroundStyle(palette.inkPrimary)
            Spacer(minLength: 0)
        }
    }

    private func locateTerm(code: UInt32, level: TermLevel) {
        guard let term = appState.activeReader?.term(code: code, level: level) else {
            appState.showToast("当前词典未找到代码 \(String(code))", severity: .p2)
            return
        }
        appState.navigate(to: .term(term), from: .locateInTree)
    }

    private func copyDecisionSummary(_ entry: SavedDecision) {
        let verbatim = sanitizedVerbatim(entry.normalizedRawTerm)
        if let reader = appState.activeReader, let term = reader.term(code: entry.lltCode, level: .llt) {
            let path = reader.pathsPage(for: term, offset: 0, limit: 1).items.first
            let summary = formatTermSummary(term: term, path: path)
            appState.copyToPasteboard("\(verbatim) · \(summary)", toastMessage: "已复制原话与编码")
        } else {
            appState.copyToPasteboard(
                "\(verbatim) · LLT \(entry.lltCode) · PT \(entry.ptCode) · SOC \(entry.socCode)",
                toastMessage: "已复制原话与编码"
            )
        }
    }

    private func reload() async {
        do {
            let globals = try await appState.globalDecisionStore.list(text: searchText, domain: domainFilter, version: versionFilter)
            let locals: [SavedDecision]
            if let pStore = appState.projectDecisionStore {
                locals = try await pStore.list(text: searchText, domain: domainFilter, version: versionFilter)
            } else {
                locals = []
            }
            globalEntries = globals
            projectEntries = locals
            let currentList = activeScope == .project ? locals : globals
            if selectedID == nil || !currentList.contains(where: { $0.id == selectedID }) {
                selectedID = currentList.first?.id
                editRationale = currentList.first?.rationale ?? ""
            }
        } catch {
            appState.showToast(error.localizedDescription, severity: .p0)
        }
    }

    private func saveRationale(for entry: SavedDecision) {
        guard let reader = appState.activeReader else { return }
        guard reader.sourceSignature == entry.sourceSignature, reader.dictionaryVersion == entry.dictionaryVersion else {
            appState.showToast("请先切换至该记录的原词典。", severity:.p1)
            return
        }
        let store = activeStore
        Task {
            do {
                _ = try await store.save(
                    domain: entry.domain,
                    rawTerm: entry.normalizedRawTerm,
                    lltCode: entry.lltCode,
                    rationale: editRationale,
                    reader: reader
                )
                await MainActor.run {
                    appState.notifyDecisionStoreChanged()
                    appState.showToast("已保存", severity: .ok)
                }
            } catch let conflict as DecisionConflict {
                appState.presentGlobalConflict(.conflict(existing:conflict.existing,proposed:conflict.proposed))
            } catch {
                await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
            }
        }
    }

    private func promoteEntry(_ entry: SavedDecision) {
        Task {
            do {
                let outcome = try await appState.promoteDecisionToGlobal(entry)
                switch outcome {
                case .saved:
                    appState.showToast("已提升至全局通用决策库，其他项目亦可复用", severity: .ok)
                case .conflict(let existing, let proposed):
                    promotionConflict = (existing: existing, proposed: proposed)
                }
            } catch {
                appState.showToast(error.localizedDescription, severity: .p0)
            }
        }
    }

    private func deleteDecision(_ entry: SavedDecision) {
        let store = activeStore
        Task {
            do {
                try await store.delete(id: entry.id)
                deletingEntry = nil
                await MainActor.run {
                    appState.notifyDecisionStoreChanged()
                    appState.showToast("已删除", severity: .p3)
                }
            } catch {
                await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
            }
        }
    }

    private func exportJSON(store: DecisionStore, nameSuffix: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MedDRA-决策库-\(nameSuffix).json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let data = try await store.exportJSON()
                try data.write(to: url, options: .atomic)
                await MainActor.run { appState.showToast("已导出决策库备份", severity: .ok) }
            } catch {
                await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
            }
        }
    }

    private func importJSON(into store: DecisionStore) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let data = try Data(contentsOf: url)
                try await store.importJSON(data)
                await MainActor.run {
                    appState.notifyDecisionStoreChanged()
                    appState.showToast("已导入决策库备份", severity: .ok)
                }
            } catch let conflict as DecisionConflict {
                appState.presentGlobalConflict(.conflict(existing:conflict.existing,proposed:conflict.proposed))
            } catch {
                await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
            }
        }
    }
}

/// Side-by-side conflict confirmation dialog when promoting a project decision to the global library.
struct DecisionPromotionConflictSheet: View {
    @Environment(\.palette) private var palette
    let existing: SavedDecision
    let proposed: SavedDecision
    let projectCode: String
    var proposedTitleOverride: String? = nil
    let reader: Mdx2Reader?
    let language: TermLanguage
    let onCancel: () -> Void
    let onConfirmOverwrite: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                SeverityBadge(severity: .p2, text: "全局已有同词决策")
                Text("确认覆盖全局通用决策？")
                    .font(AppPalette.titleFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                GhostActionButton(icon: "xmark", help: "取消", action: onCancel)
            }

            Text("原话「\(proposed.normalizedRawTerm)」（\(proposed.domain.chineseShortName)）在全局通用库中已存在不同编码，请核对以下对照后再决定是否覆盖。")
                .font(AppPalette.bodyFont())
                .foregroundStyle(palette.inkBody)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 10) {
                comparisonCard(title: "当前全局通用决策", decision: existing, accent: palette.inkMuted)
                comparisonCard(title: proposedTitleOverride ?? "\(projectCode) 拟提升决策", decision: proposed, accent: palette.textAccentHover)
            }

            HStack {
                Spacer()
                SecondaryActionButton(title: "取消", form: true, action: onCancel)
                PrimaryActionButton(title: "确认覆盖全局通用决策", icon: "checkmark", form: true, action: onConfirmOverwrite)
            }
        }
        .padding(20)
        .frame(width: 600)
        .background(palette.canvas)
    }

    private func comparisonCard(title: String, decision: SavedDecision, accent: Color) -> some View {
        let name = reader?.term(code: decision.lltCode, level: .llt)?.displayPrimary(language: language) ?? ""
        return DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(accent)
                Text("LLT \(String(decision.lltCode))\(name.isEmpty ? "" : " · \(name)")")
                    .font(AppPalette.codeFont(size: 12, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text("PT \(String(decision.ptCode)) · SOC \(String(decision.socCode))")
                    .font(AppPalette.codeFont(size: 11))
                    .foregroundStyle(palette.inkMuted)
                Text("词典：MedDRA \(decision.dictionaryVersion)")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
                Text("说明：\(decision.rationale.isEmpty ? "（无说明）" : decision.rationale)")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkBody)
                    .fixedSize(horizontal: false, vertical: true)
                Text("更新：\(decision.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
