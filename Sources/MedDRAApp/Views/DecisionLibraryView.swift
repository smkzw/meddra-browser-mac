import AppKit
import MedDRACore
import SwiftUI
import UniformTypeIdentifiers

/// ⌘5 决策库: Persistent human-confirmed decisions (strictly separated from automatic match results).
struct DecisionLibraryView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState

    @State private var searchText = ""
    @State private var domainFilter: CodingType? = nil
    @State private var versionFilter: String? = nil
    @State private var entries: [SavedDecision] = []
    @State private var selectedID: String? = nil
    @State private var editRationale = ""
    @State private var deletingEntry: SavedDecision? = nil
    @FocusState private var rationaleFocused: Bool

    private var availableVersions: [String] {
        Array(Set(entries.map(\.dictionaryVersion))).sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending })
    }

    private var selected: SavedDecision? {
        if let id = selectedID, let found = entries.first(where: { $0.id == id }) { return found }
        return entries.first
    }

    var body: some View {
        VStack(spacing: 0) {
            pageHeader

            HStack(spacing: 10) {
                listPane
                    .frame(minWidth: 420, maxWidth: .infinity)
                detailPane
                    .frame(width: 340)
            }
            .padding(.horizontal, AppPalette.outerPadding)
            .padding(.bottom, AppPalette.outerPadding)
        }
        .task(id: "\(searchText)|\(domainFilter?.rawValue ?? "")|\(versionFilter ?? "")|\(appState.decisionRevision)") {
            await reload()
        }
        .confirmationDialog(
            "删除这条决策记录？",
            isPresented: Binding(get: { deletingEntry != nil }, set: { if !$0 { deletingEntry = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let entry = deletingEntry {
                    deleteDecision(entry)
                }
            }
            Button("取消", role: .cancel) { deletingEntry = nil }
        }
    }

    private var pageHeader: some View {
        PageHeader {
            HStack(spacing: 10) {
                Text("决策库")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .fixedSize(horizontal: true, vertical: false)

                Text("\(entries.count) 条")
                    .font(AppPalette.codeFont(size: 11, weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(palette.dataSurface, in: Capsule())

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
                .frame(width: 220, height: AppPalette.toolbarControlHeight)
                .background(palette.dataSurface, in: shape)
                .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
            }
        } trailing: {
            HStack(spacing: 8) {
                CleanDropdownButton {
                    Button("全部域") { domainFilter = nil }
                    Divider()
                    ForEach([CodingType.ae, .mh, .sh, .pr, .allergy, .ds, .other], id: \.self) { d in
                        Button(d.labelZh) { domainFilter = d }
                    }
                } label: {
                    ToolbarDropdownLabel(title: domainFilter?.shortBadge ?? "全部域", active: domainFilter != nil)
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
                    Button("导入决策库备份…") { importJSON() }
                    Button("导出决策库备份…") { exportJSON() }
                    Divider()
                    Button("重置自动匹配结果（不影响人工决策库）") {
                        Task {
                            await appState.coding.session?.clearAutomaticCache()
                            if let reader = appState.activeReader, !appState.isCodingLocked {
                                await appState.coding.refreshFromSession(reader: reader, currentIdentity: { appState.activeIdentity })
                            }
                            appState.showToast("已重置自动匹配结果", severity: .ok)
                        }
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
                    Text("原话 / 域").frame(maxWidth: .infinity, alignment: .leading)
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
                        Text("决策库为空")
                            .font(AppPalette.sectionFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("在批量编码、快捷编码或编码审核中保存人工决定后，后续同词自动复用。")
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
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.normalizedRawTerm)
                                            .font(AppPalette.bodyFont(weight: active ? .semibold : .medium))
                                            .foregroundStyle(palette.inkPrimary)
                                            .lineLimit(1)
                                        Text(entry.domain.shortBadge)
                                            .font(AppPalette.codeFont(size: 10, weight: .semibold))
                                            .foregroundStyle(active ? (palette.isDark ? palette.inkBody : palette.inkMuted) : palette.inkMuted)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    Text(String(entry.lltCode))
                                        .font(AppPalette.codeFont(size: 12, weight: .medium))
                                        .foregroundStyle(active ? palette.textAccentHover : palette.textAccent)
                                        .frame(width: 90, alignment: .leading)

                                    Text("v\(entry.dictionaryVersion)")
                                        .font(AppPalette.codeFont(size: 11))
                                        .foregroundStyle(active ? (palette.isDark ? palette.inkBody : palette.inkMuted) : palette.inkMuted)
                                        .frame(width: 60, alignment: .center)
                                }
                                .padding(.horizontal, 14)
                                .frame(height: 50)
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
                                    Divider()
                                    Button("在 5 级树中定位") {
                                        locateTerm(code: entry.lltCode, level: .llt)
                                    }
                                    .disabled(appState.activeReader?.term(code: entry.lltCode, level: .llt) == nil)
                                    Button("在智能检索中查看") {
                                        appState.switchWorkspace(to: .search)
                                        appState.setLookupSubTab(.search)
                                        appState.search.mode = .clinical
                                        appState.search.query = String(entry.lltCode)
                                        Task { await appState.performSearchImmediate(query: String(entry.lltCode), explicitSubmit: true) }
                                    }
                                    Divider()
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

                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        SeverityBadge(severity: .p3, text: entry.domain.shortBadge)
                        Text("MedDRA \(entry.dictionaryVersion)")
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

                    HStack {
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
                Text("\(code) \(name)")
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
            let list = try await appState.decisionStore.list(text: searchText, domain: domainFilter, version: versionFilter)
            entries = list
            if selectedID == nil || !list.contains(where: { $0.id == selectedID }) {
                selectedID = list.first?.id
                editRationale = list.first?.rationale ?? ""
            }
        } catch {
            appState.showToast(error.localizedDescription, severity: .p0)
        }
    }

    private func saveRationale(for entry: SavedDecision) {
        guard let reader = appState.activeReader else { return }
        Task {
            do {
                _ = try await appState.decisionStore.save(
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
            } catch {
                await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
            }
        }
    }

    private func deleteDecision(_ entry: SavedDecision) {
        Task {
            do {
                try await appState.decisionStore.delete(id: entry.id)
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

    private func exportJSON() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MedDRA-决策库.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let data = try await appState.decisionStore.exportJSON()
                try data.write(to: url, options: .atomic)
                await MainActor.run { appState.showToast("已导出决策库备份", severity: .ok) }
            } catch {
                await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
            }
        }
    }

    private func importJSON() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let data = try Data(contentsOf: url)
                try await appState.decisionStore.importJSON(data)
                await MainActor.run {
                    appState.notifyDecisionStoreChanged()
                    appState.showToast("已导入决策库备份", severity: .ok)
                }
            } catch {
                await MainActor.run { appState.showToast(error.localizedDescription, severity: .p0) }
            }
        }
    }
}
