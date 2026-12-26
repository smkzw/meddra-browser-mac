import MedDRACore
import SwiftUI

/// 3-second minimal study project create / edit sheet (only studyCode + bound dictionary required).
struct ProjectEditorSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState
    let editing: StudyProject?

    @State private var studyCode: String = ""
    @State private var name: String = ""
    @State private var indication: String = ""
    @State private var phaseNotes: String = ""
    @State private var codingPolicy: String = ""
    @State private var selectedDictSignature: String = ""
    @State private var isSaving = false
    @State private var showArchiveConfirm = false
    @State private var missingCodeError: String? = nil
    @State private var missingDictError: String? = nil
    @State private var saveError: String? = nil
    @FocusState private var codeFocused: Bool

    private var isCreating: Bool { editing == nil }
    private var hasLockedBatches: Bool {
        guard let editing else { return false }
        return appState.projectID == editing.id && !appState.projectBatches.isEmpty
    }

    private var chosenRelease: MedDRARelease? {
        appState.releases.first { $0.sourceSignature == selectedDictSignature } ?? appState.selectedRelease
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isCreating ? "新建研究项目" : "项目设置")
                        .font(AppPalette.titleFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Text(isCreating ? "仅需填写项目编号并绑定词典版本，其余信息可随时补充。" : "更新项目临床元信息或归档当前项目。")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                }
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") { dismiss() }
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Required: Study Code
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            Text("项目编号")
                                .font(AppPalette.compactFont(weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                            Text("必填")
                                .font(AppPalette.microFont(weight: .medium))
                                .foregroundStyle(palette.semantic(.p1).fg)
                        }
                        let shape = RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
                        TextField("", text: $studyCode, prompt: Text(""))
                            .textFieldStyle(.plain)
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkPrimary)
                            .highContrastPlaceholder("如 D001-AD / ONCO-2026-01", isEmpty: studyCode.isEmpty, font: AppPalette.bodyFont())
                            .focused($codeFocused)
                            .onChange(of: studyCode) { _, _ in
                                if missingCodeError != nil { missingCodeError = nil }
                                if saveError != nil { saveError = nil }
                            }
                            .padding(.horizontal, 10)
                            .frame(height: AppPalette.formControlHeight)
                            .background(palette.dataSurface, in: shape)
                            .overlay(
                                shape.strokeBorder(
                                    missingCodeError != nil ? palette.semantic(.p0).fg : (codeFocused ? palette.primary : palette.borderStrong),
                                    lineWidth: missingCodeError != nil || codeFocused ? 1.15 : 0.85
                                )
                            )
                            .accessibilityIdentifier("projectEditor.studyCode")

                        if let err = missingCodeError {
                            Text(err)
                                .font(AppPalette.microFont(weight: .medium))
                                .foregroundStyle(palette.semantic(.p0).fg)
                        }
                    }

                    // Required: Bound Dictionary
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            Text("绑定词典版本")
                                .font(AppPalette.compactFont(weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                            Text(hasLockedBatches ? "已有批次，已锁定" : "必填")
                                .font(AppPalette.microFont(weight: .medium))
                                .foregroundStyle(hasLockedBatches ? palette.inkMuted : palette.semantic(.p1).fg)
                        }

                        if let editing, hasLockedBatches {
                            HStack(spacing: 8) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.inkMuted)
                                Text("MedDRA \(editing.boundDictionaryEdition)")
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                Spacer()
                                Text("保持历次切库口径一致")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: AppPalette.formControlHeight)
                            .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                            )
                        } else {
                            CleanDropdownButton {
                                ForEach(appState.releases, id: \.sourceSignature) { rel in
                                    Button {
                                        selectedDictSignature = rel.sourceSignature
                                        missingDictError = nil
                                    } label: {
                                        HStack {
                                            Text("MedDRA \(rel.version) · \(rel.languageDisplayLabel)")
                                            if rel.sourceSignature == selectedDictSignature {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                let title = chosenRelease.map { "MedDRA \($0.version) · \($0.languageDisplayLabel)" } ?? "请选择词典版本…"
                                FormDropdownLabel(title: title, active: chosenRelease != nil, expand: true)
                            }
                            .accessibilityIdentifier("projectEditor.dictionary")
                        }

                        if let err = missingDictError {
                            Text(err)
                                .font(AppPalette.microFont(weight: .medium))
                                .foregroundStyle(palette.semantic(.p0).fg)
                        }
                    }

                    Divider().overlay(palette.borderSubtle)

                    // Optional clinical metadata
                    HStack(spacing: 10) {
                        optionalTextField(title: "项目名称", placeholder: "选填，留空默认使用项目编号", text: $name)
                        optionalTextField(title: "适应症", placeholder: "选填，如 特应性皮炎", text: $indication)
                    }

                    optionalTextField(title: "分期与方案备注", placeholder: "选填，如 III 期 · 多中心随机对照", text: $phaseNotes)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            Text("编码口径约定")
                                .font(AppPalette.compactFont(weight: .medium))
                                .foregroundStyle(palette.inkBody)
                            Text("选填")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                        }
                        TextEditor(text: $codingPolicy)
                            .font(AppPalette.compactFont())
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .frame(height: 64)
                            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
                                    .strokeBorder(palette.borderStrong, lineWidth: 0.85)
                            )
                    }

                    if let err = saveError {
                        Text(err)
                            .font(AppPalette.compactFont(weight: .medium))
                            .foregroundStyle(palette.semantic(.p0).fg)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.semantic(.p0).bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    }
                }
                .padding(16)
            }

            Divider().overlay(palette.borderSubtle)

            HStack(spacing: 8) {
                if let editing, !editing.archived {
                    GhostActionButton("归档此项目…", icon: "archivebox", tint: palette.semantic(.p1).fg) {
                        showArchiveConfirm = true
                    }
                }
                Spacer()
                SecondaryActionButton(title: "取消", form: true) { dismiss() }
                PrimaryActionButton(
                    title: isSaving ? "保存中…" : (isCreating ? "创建并进入项目" : "保存设置"),
                    icon: "checkmark",
                    form: true,
                    isEnabled: !isSaving
                ) {
                    submit()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier("projectEditor.submit")
            }
            .padding(14)
            .background(palette.dataSubtle)
        }
        .frame(width: 520, height: 540)
        .background(palette.canvas)
        .onAppear {
            if let editing {
                studyCode = editing.studyCode
                name = editing.name
                indication = editing.indication
                phaseNotes = editing.phaseNotes
                codingPolicy = editing.codingPolicy
                selectedDictSignature = editing.boundDictionarySignature
            } else {
                selectedDictSignature = appState.selectedRelease?.sourceSignature ?? appState.releases.first?.sourceSignature ?? ""
            }
            codeFocused = true
        }
        .confirmationDialog("归档项目「\(editing?.studyCode ?? "")」？", isPresented: $showArchiveConfirm, titleVisibility: .visible) {
            Button("归档项目", role: .destructive) {
                guard var target = editing else { return }
                target.archived = true
                Task {
                    do {
                        _ = try await appState.saveProject(target)
                        appState.showToast("已归档项目「\(target.studyCode)」", severity: .ok)
                        dismiss()
                    } catch {
                        saveError = error.localizedDescription
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("归档后项目移至侧栏「已归档项目」折叠区，历史批次与决策均完整保留，随时可恢复。")
        }
    }

    private func optionalTextField(title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(title)
                    .font(AppPalette.compactFont(weight: .medium))
                    .foregroundStyle(palette.inkBody)
                Text("选填")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
            }
            let shape = RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
            TextField("", text: text, prompt: Text(""))
                .textFieldStyle(.plain)
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkPrimary)
                .highContrastPlaceholder(placeholder, isEmpty: text.wrappedValue.isEmpty, font: AppPalette.compactFont())
                .padding(.horizontal, 10)
                .frame(height: AppPalette.formControlHeight)
                .background(palette.dataSurface, in: shape)
                .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
        }
    }

    private func submit() {
        let trimmedCode = studyCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else {
            missingCodeError = "请填写项目编号"
            codeFocused = true
            return
        }
        let dictIdentity: DictionaryIdentity?
        if let editing, hasLockedBatches {
            dictIdentity = editing.dictionary
        } else if let rel = chosenRelease {
            if let active = appState.activeIdentity,
               active.version == rel.version,
               active.sourceSignature == rel.sourceSignature {
                dictIdentity = active
            } else {
                let payload: [String: String] = [
                    "version": rel.version,
                    "sourceSignature": rel.sourceSignature
                ]
                dictIdentity = (try? JSONSerialization.data(withJSONObject: payload))
                    .flatMap { try? JSONDecoder().decode(DictionaryIdentity.self, from: $0) }
            }
        } else {
            dictIdentity = appState.activeIdentity
        }
        guard let dictionary = dictIdentity else {
            missingDictError = "请先在设置中载入可用词典版本"
            return
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        isSaving = true
        saveError = nil
        Task {
            do {
                let model: StudyProject
                if var existing = editing {
                    existing.studyCode = trimmedCode
                    existing.name = trimmedName.isEmpty ? trimmedCode : trimmedName
                    existing.indication = indication.trimmingCharacters(in: .whitespacesAndNewlines)
                    existing.phaseNotes = phaseNotes.trimmingCharacters(in: .whitespacesAndNewlines)
                    existing.codingPolicy = codingPolicy.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !hasLockedBatches {
                        existing.boundDictionaryEdition = dictionary.version
                        existing.boundDictionarySignature = dictionary.sourceSignature
                    }
                    model = existing
                } else {
                    model = StudyProject(
                        studyCode: trimmedCode,
                        name: trimmedName.isEmpty ? trimmedCode : trimmedName,
                        dictionary: dictionary,
                        indication: indication.trimmingCharacters(in: .whitespacesAndNewlines),
                        phaseNotes: phaseNotes.trimmingCharacters(in: .whitespacesAndNewlines),
                        codingPolicy: codingPolicy.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                }
                let saved = try await appState.saveProject(model)
                if isCreating {
                    try await appState.selectProject(saved)
                    appState.showingProjectOverview = true
                    appState.decisionLibraryScope = .project
                    appState.switchWorkspace(to: .coding)
                    appState.showToast("已创建项目「\(saved.studyCode)」", severity: .ok)
                } else {
                    appState.showToast("已保存项目设置", severity: .ok)
                }
                isSaving = false
                dismiss()
            } catch {
                isSaving = false
                saveError = error.localizedDescription
            }
        }
    }
}

/// Archives a temporary single-file session into an existing or newly created study project without losing edits.
struct ArchiveTempBatchSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

    @State private var createNewProject = false
    @State private var selectedProjectID: UUID? = nil
    @State private var newStudyCode = ""
    @State private var newStudyName = ""
    @State private var cutDate = Date()
    @State private var batchLabel = ""
    @State private var isArchiving = false
    @State private var errorText: String? = nil
    @FocusState private var codeFocused: Bool

    private var compatibleProjects: [StudyProject] {
        guard let dict = appState.coding.boundDictionary else { return [] }
        return appState.projects.filter { !$0.archived && $0.dictionary == dict }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("归档到研究项目")
                        .font(AppPalette.titleFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Text("当前临时批次及全部审阅决定将完整迁入目标项目。")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                }
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") { dismiss() }
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            VStack(alignment: .leading, spacing: 14) {
                RefinedSegmentedControl(
                    items: [
                        SegmentedItem(value: false, title: "归入已有项目（\(compatibleProjects.count)）"),
                        SegmentedItem(value: true, title: "新建项目并归档")
                    ],
                    selection: $createNewProject,
                    height: AppPalette.formControlHeight,
                    outerRadius: AppPalette.formControlRadius
                )

                if createNewProject {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("新项目编号（必填）")
                            .font(AppPalette.compactFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        let shape = RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
                        TextField("", text: $newStudyCode, prompt: Text(""))
                            .textFieldStyle(.plain)
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkPrimary)
                            .highContrastPlaceholder("如 D001-AD", isEmpty: newStudyCode.isEmpty, font: AppPalette.bodyFont())
                            .focused($codeFocused)
                            .padding(.horizontal, 10)
                            .frame(height: AppPalette.formControlHeight)
                            .background(palette.dataSurface, in: shape)
                            .overlay(shape.strokeBorder(errorText != nil && newStudyCode.trimmingCharacters(in: .whitespaces).isEmpty ? palette.semantic(.p0).fg : palette.borderStrong, lineWidth: 0.9))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("项目名称（选填）")
                            .font(AppPalette.compactFont(weight: .medium))
                            .foregroundStyle(palette.inkBody)
                        let shape = RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
                        TextField("", text: $newStudyName, prompt: Text(""))
                            .textFieldStyle(.plain)
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkPrimary)
                            .highContrastPlaceholder("留空默认使用项目编号", isEmpty: newStudyName.isEmpty, font: AppPalette.compactFont())
                            .padding(.horizontal, 10)
                            .frame(height: AppPalette.formControlHeight)
                            .background(palette.dataSurface, in: shape)
                            .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
                    }
                } else {
                    if compatibleProjects.isEmpty {
                        Text("暂无与当前词典版本（MedDRA \(appState.coding.boundDictionary?.version ?? "—")）匹配的活跃项目，可切至「新建项目并归档」。")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    } else {
                        CleanDropdownButton {
                            ForEach(compatibleProjects) { p in
                                Button {
                                    selectedProjectID = p.id
                                } label: {
                                    HStack {
                                        Text("\(p.studyCode)（\(p.name)）")
                                        if selectedProjectID == p.id { Image(systemName: "checkmark") }
                                    }
                                }
                            }
                        } label: {
                            let label = compatibleProjects.first { $0.id == selectedProjectID }.map { "\($0.studyCode)（\($0.name)）" } ?? "选择目标项目…"
                            FormDropdownLabel(title: label, active: selectedProjectID != nil, expand: true)
                        }
                    }
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("切库日期")
                            .font(AppPalette.compactFont(weight: .medium))
                            .foregroundStyle(palette.inkBody)
                        DatePicker("", selection: $cutDate, displayedComponents: .date)
                            .labelsHidden()
                            .datePickerStyle(.field)
                            .frame(height: AppPalette.formControlHeight)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("批次名称（选填）")
                            .font(AppPalette.compactFont(weight: .medium))
                            .foregroundStyle(palette.inkBody)
                        let shape = RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
                        TextField("", text: $batchLabel, prompt: Text(""))
                            .textFieldStyle(.plain)
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkPrimary)
                            .highContrastPlaceholder("留空默认生成日期切库编号", isEmpty: batchLabel.isEmpty, font: AppPalette.compactFont())
                            .padding(.horizontal, 10)
                            .frame(height: AppPalette.formControlHeight)
                            .background(palette.dataSurface, in: shape)
                            .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
                    }
                }

                if let errorText {
                    Text(errorText)
                        .font(AppPalette.compactFont(weight: .medium))
                        .foregroundStyle(palette.semantic(.p0).fg)
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.semantic(.p0).bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                }
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            HStack {
                Spacer()
                SecondaryActionButton(title: "取消", form: true) { dismiss() }
                PrimaryActionButton(
                    title: isArchiving ? "归档中…" : "确认归档",
                    icon: "folder.badge.plus",
                    form: true,
                    isEnabled: !isArchiving
                ) {
                    performArchive()
                }
            }
            .padding(14)
            .background(palette.dataSubtle)
        }
        .frame(width: 500)
        .background(palette.canvas)
        .onAppear {
            if let first = compatibleProjects.first {
                selectedProjectID = first.id
                createNewProject = false
            } else {
                createNewProject = true
                codeFocused = true
            }
        }
    }

    private func performArchive() {
        guard let dict = appState.coding.boundDictionary else {
            errorText = "缺少批次词典信息，无法归档。"
            return
        }
        isArchiving = true
        errorText = nil
        Task {
            do {
                let targetProject: StudyProject
                if createNewProject {
                    let code = newStudyCode.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !code.isEmpty else {
                        errorText = "请填写新项目编号"
                        codeFocused = true
                        isArchiving = false
                        return
                    }
                    let nm = newStudyName.trimmingCharacters(in: .whitespacesAndNewlines)
                    targetProject = try await appState.saveProject(StudyProject(
                        studyCode: code,
                        name: nm.isEmpty ? code : nm,
                        dictionary: dict
                    ))
                } else {
                    guard let existing = compatibleProjects.first(where: { $0.id == selectedProjectID }) else {
                        errorText = "请选择一个与当前词典一致的目标项目"
                        isArchiving = false
                        return
                    }
                    targetProject = existing
                }
                let trimmedLabel = batchLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                try await appState.archiveTemporaryBatch(to: targetProject, cutDate: cutDate, label: trimmedLabel)
                appState.showingProjectOverview = false
                appState.showToast("已归档至项目「\(targetProject.studyCode)」", severity: .ok)
                isArchiving = false
                dismiss()
            } catch {
                errorText = error.localizedDescription
                isArchiving = false
            }
        }
    }
}
