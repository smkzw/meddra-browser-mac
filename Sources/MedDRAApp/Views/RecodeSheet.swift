import MedDRACore
import SwiftUI

private struct RecodeCandidate: Identifiable {
    var id: String { term.id }
    let term: MedDRATerm
    let primarySOC: PrimarySOC?
}

struct RecodeSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState
    let target: RecodeTarget

    @State private var query: String = ""
    @State private var candidates: [RecodeCandidate] = []
    @State private var selectedCandidate: RecodeCandidate?
    @State private var highlightedIndex: Int = 0
    @State private var note: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var searchGeneration: UInt64 = 0
    @State private var suppressNextQueryChange: Bool = false
    @State private var isCompound: Bool = false
    @State private var isSaving: Bool = false
    @State private var applySingleRowOnly: Bool = false
    @State private var overwriteExistingExceptions: Bool = false
    @State private var highlightTargetMissing: Bool = false
    @State private var highlightNoteMissing: Bool = false
    @FocusState private var queryFocused: Bool
    @FocusState private var noteFocused: Bool

    private var blocksAutoSelect: Bool {
        isCompound && target.preselectedLLT == nil && target.initialLLTCode == nil
    }

    private var hasNonCurrentSourceWarning: Bool {
        target.suggestion?.hits.first?.clinicalWarning?.type == .nonCurrentLLT
    }

    var body: some View {
        let canSave = selectedCandidate != nil && !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(target.titleOverride ?? "修改编码")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        SeverityBadge(severity: .p3, text: target.codingType.labelZh)
                        if isCompound {
                            SeverityBadge(severity: .p0, text: "复合事件 · 请填依据", icon: "exclamationmark.triangle.fill")
                        }
                    }
                    Text("原始表述：\(target.rawTerm)")
                        .font(AppPalette.bodyFont(weight: .medium))
                        .foregroundStyle(palette.inkBody)
                }
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") { dismiss() }
            }
            .padding(16)
            .fixedSize(horizontal: false, vertical: true)

            Divider().overlay(palette.borderSubtle)

            VStack(spacing: 12) {
                if blocksAutoSelect {
                    let p2 = palette.semantic(.p2)
                    HStack(spacing: 7) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(p2.fg)
                        Text("该原话为复合事件，请人工核选拆分子项或检索目标低位语")
                            .font(AppPalette.compactFont(weight: .medium))
                            .foregroundStyle(palette.inkPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(p2.bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            .strokeBorder(p2.border, lineWidth: 0.85)
                    )
                } else if hasNonCurrentSourceWarning {
                    let p1 = palette.semantic(.p1)
                    HStack(spacing: 7) {
                        Image(systemName: "nosign")
                            .font(.system(size: 12))
                            .foregroundStyle(p1.fg)
                        Text("原词对应非现行低位语，请检索并人工选定现行有效 LLT")
                            .font(AppPalette.compactFont(weight: .medium))
                            .foregroundStyle(palette.inkPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(p1.bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            .strokeBorder(p1.border, lineWidth: 0.85)
                    )
                }

                // Live LLT-only search field with soft focusRing and keyboard traversal
                let fieldShape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(queryFocused ? palette.textAccent : palette.inkMuted)
                    TextField("", text: $query, prompt: Text(""))
                        .textFieldStyle(.plain)
                        .font(AppPalette.bodyFont())
                        .foregroundStyle(palette.inkPrimary)
                        .highContrastPlaceholder("搜索当前有效 LLT（↑/↓ 选择，↵ 选中，⌘↵ 保存）", isEmpty: query.isEmpty, font: AppPalette.bodyFont())
                        .focused($queryFocused)
                        .onChange(of: query) { _, _ in
                            if suppressNextQueryChange {
                                suppressNextQueryChange = false
                                return
                            }
                            scheduleSearch()
                        }
                        .onKeyPress(.downArrow) {
                            guard !candidates.isEmpty else { return .handled }
                            let maxIdx = candidates.count - 1
                            let clamped = min(max(0, highlightedIndex), maxIdx)
                            highlightedIndex = min(maxIdx, clamped + 1)
                            selectedCandidate = candidates[highlightedIndex]
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            guard !candidates.isEmpty else { return .handled }
                            let maxIdx = candidates.count - 1
                            let clamped = min(max(0, highlightedIndex), maxIdx)
                            highlightedIndex = max(0, clamped - 1)
                            selectedCandidate = candidates[highlightedIndex]
                            return .handled
                        }
                        .onSubmit {
                            guard !candidates.isEmpty else { return }
                            let clamped = min(max(0, highlightedIndex), candidates.count - 1)
                            highlightedIndex = clamped
                            selectedCandidate = candidates[clamped]
                        }
                    if !query.isEmpty {
                        GhostActionButton(icon: "xmark.circle.fill", tint: palette.inkMuted) {
                            searchTask?.cancel()
                            searchTask = nil
                            searchGeneration &+= 1
                            suppressNextQueryChange = true
                            query = ""
                            candidates = []
                            selectedCandidate = nil
                            highlightedIndex = 0
                        }
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(palette.dataSurface, in: fieldShape)
                .overlay(fieldShape.strokeBorder(highlightTargetMissing ? palette.semantic(.p0).fg : (queryFocused ? palette.primary : palette.borderStrong), lineWidth: highlightTargetMissing ? 1.4 : (queryFocused ? 1 : 0.85)))
                .shadow(color: queryFocused ? palette.focusRing : .clear, radius: queryFocused ? 3.5 : 0)

                // Candidate list (LLT current only)
                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    if candidates.isEmpty {
                        VStack {
                            Spacer()
                            Text("输入关键词检索当前有效低位语 (LLT)")
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkMuted)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 0) {
                                    ForEach(Array(candidates.enumerated()), id: \.element.id) { idx, cand in
                                        let isSelected = selectedCandidate?.term.id == cand.term.id
                                        Button {
                                            highlightedIndex = idx
                                            selectedCandidate = cand
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                    .foregroundStyle(isSelected ? palette.textAccentHover : palette.inkMuted)
                                                LevelBadge(level: cand.term.level)
                                                Text(cand.term.codeText)
                                                    .font(AppPalette.codeFont(size: 11.5))
                                                    .foregroundStyle(isSelected ? palette.inkBody : palette.inkMuted)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    HStack(spacing: 6) {
                                                        Text(cand.term.displayPrimary(language: appState.language))
                                                            .font(AppPalette.compactFont(weight: .semibold))
                                                            .foregroundStyle(palette.inkPrimary)
                                                            .lineLimit(1)
                                                        if let sec = cand.term.displaySecondary(language: appState.language) {
                                                            Text(sec)
                                                                .font(.system(size: 10.5))
                                                                .foregroundStyle(isSelected ? palette.inkBody : palette.inkMuted)
                                                                .lineLimit(1)
                                                        } else if !cand.term.en.isEmpty && appState.language == .zh {
                                                            let dupCount = candidates.filter { $0.term.zh == cand.term.zh }.count
                                                            if dupCount > 1 {
                                                                Text(cand.term.en)
                                                                    .font(.system(size: 10.5))
                                                                    .foregroundStyle(isSelected ? palette.inkBody : palette.inkMuted)
                                                                    .lineLimit(1)
                                                            }
                                                        }
                                                    }
                                                    if let pt = appState.activeReader?.term(code: cand.term.parentPT, level: .pt) {
                                                        Text("父 PT：\(pt.codeText) \(pt.displayPrimary(language: appState.language))")
                                                            .font(.system(size: 10.5))
                                                            .foregroundStyle(isSelected ? palette.inkBody : palette.inkMuted)
                                                            .lineLimit(1)
                                                    }
                                                }
                                                Spacer()
                                                if let soc = cand.primarySOC {
                                                    PrimarySOCChip(soc: soc, language: appState.language)
                                                }
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .contentShape(Rectangle())
                                            .interactiveRowStyle(selected: isSelected, cornerRadius: 0, baseBackground: palette.dataSurface)
                                        }
                                        .buttonStyle(.plain)
                                        .id("rc:\(idx)")
                                        if idx < candidates.count - 1 {
                                            Divider().overlay(palette.borderSubtle)
                                        }
                                    }
                                }
                            }
                            .onChange(of: highlightedIndex) { _, newIdx in
                                withAnimation(.easeOut(duration: 0.12)) {
                                    proxy.scrollTo("rc:\(newIdx)", anchor: .center)
                                }
                            }
                        }
                    }
                }
                .frame(minHeight: 160, maxHeight: 256)

                // Selected summary + mandatory note for compound
                VStack(alignment: .leading, spacing: 6) {
                    if let cand = selectedCandidate {
                        let parentPT = appState.activeReader?.term(code: cand.term.parentPT, level: .pt)
                        HStack(spacing: 8) {
                            Text("已选编码：")
                                .font(AppPalette.compactFont(weight: .medium))
                                .foregroundStyle(palette.inkMuted)
                            LevelBadge(level: .llt)
                            Text("\(cand.term.codeText) \(cand.term.singleLineName(language: appState.language))")
                                .font(AppPalette.compactFont(weight: .semibold))
                                .foregroundStyle(palette.textAccent)
                                .lineLimit(1)
                            if let pt = parentPT {
                                Text("→ PT \(pt.codeText)")
                                    .font(AppPalette.codeFont(size: 11))
                                    .foregroundStyle(palette.inkBody)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            Spacer()
                        }
                    } else {
                        Text("尚未选择目标 LLT：请点选上方候选或输入关键词检索")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                    }

                    if let ctx = target.rowScopeContext, let summary = ctx.affectedSheetsSummary {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.textAccent)
                                Text(summary)
                                    .font(AppPalette.microFont(weight: .medium))
                                    .foregroundStyle(palette.inkBody)
                                Spacer()
                            }
                            if ctx.existingExceptionCount > 0 {
                                HStack(spacing: 10) {
                                    Text("默认保留已有的 \(ctx.existingExceptionCount) 条单行特例，仅更新其余 \(max(0, ctx.matchingCountInSheet - ctx.existingExceptionCount)) 行")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                    Spacer()
                                    Toggle("连同特例一并重置", isOn: $overwriteExistingExceptions)
                                        .toggleStyle(.checkbox)
                                        .font(AppPalette.microFont(weight: .medium))
                                        .foregroundStyle(palette.inkBody)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    } else if let ctx = target.rowScopeContext, ctx.matchingCountInSheet > 1, ctx.originalRowNumber > 0 {
                        VStack(alignment: .leading, spacing: 6) {
                            RefinedSegmentedControl(
                                items: [
                                    SegmentedItem(value: false, title: "同步应用到本表全部 \(ctx.matchingCountInSheet) 条相同原话"),
                                    SegmentedItem(value: true, title: "仅修改当前行（第 \(ctx.originalRowNumber) 行特例）")
                                ],
                                selection: $applySingleRowOnly,
                                height: AppPalette.formControlHeight,
                                outerRadius: AppPalette.formControlRadius
                            )
                            if !applySingleRowOnly && ctx.existingExceptionCount > 0 {
                                HStack(spacing: 10) {
                                    Text("将保留已有的 \(ctx.existingExceptionCount) 条单行特例，仅更新其余 \(max(0, ctx.matchingCountInSheet - ctx.existingExceptionCount)) 条")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                    Spacer()
                                    Toggle("连同特例一并重置", isOn: $overwriteExistingExceptions)
                                        .toggleStyle(.checkbox)
                                        .font(AppPalette.microFont(weight: .medium))
                                        .foregroundStyle(palette.inkBody)
                                }
                            }
                        }
                    }

                    Text(isCompound ? "修改说明（复合事件单编必填）：" : "修改说明（必填）：")
                        .font(AppPalette.compactFont(weight: .medium))
                        .foregroundStyle(isCompound ? palette.semantic(.p0).fg : palette.inkBody)

                    TextEditor(text: $note)
                        .font(AppPalette.compactFont())
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(height: 76)
                        .focused($noteFocused)
                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                .strokeBorder(
                                    highlightNoteMissing
                                        ? palette.semantic(.p0).fg
                                        : (isCompound && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? palette.semantic(.p0).border : palette.borderStrong),
                                    lineWidth: highlightNoteMissing ? 1.4 : 0.9
                                )
                        )
                }
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            HStack(spacing: 8) {
                if selectedCandidate == nil {
                    Button {
                        queryFocused = true
                        highlightTargetMissing = true
                        Task {
                            try? await Task.sleep(for: .milliseconds(1500))
                            await MainActor.run { highlightTargetMissing = false }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 11))
                            Text("请先选择现行 LLT")
                                .font(AppPalette.microFont(weight: .medium))
                        }
                        .foregroundStyle(palette.semantic(.p1).fg)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(palette.semantic(.p1).bg, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else if note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        noteFocused = true
                        highlightNoteMissing = true
                        Task {
                            try? await Task.sleep(for: .milliseconds(1500))
                            await MainActor.run { highlightNoteMissing = false }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "pencil.circle.fill")
                                .font(.system(size: 11))
                            Text("请填写修改说明")
                                .font(AppPalette.microFont(weight: .medium))
                        }
                        .foregroundStyle(palette.semantic(.p1).fg)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(palette.semantic(.p1).bg, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                SecondaryActionButton(title: "取消", form: true) { dismiss() }
                PrimaryActionButton(title: isSaving ? "保存中…" : "确认修改", icon: "checkmark", form: true, isEnabled: canSave && !isSaving) {
                    saveRecode()
                }
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(14)
            .background(palette.dataSubtle)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 720)
        .frame(minHeight: 600, maxHeight: 640)
        .background(palette.canvas)
        .onAppear {
            isCompound = target.suggestion?.compoundAlert != nil
            if let prefix = target.defaultNotePrefix, target.initialNote.isEmpty {
                note = prefix
            } else {
                note = target.initialNote
            }
            if let pre = target.preselectedLLT, let reader = appState.activeReader {
                suppressNextQueryChange = true
                query = pre.codeText
                let synthetic = RecodeCandidate(term: pre, primarySOC: reader.primarySOC(for: pre))
                candidates = [synthetic]
                selectedCandidate = synthetic
                highlightedIndex = 0
                scheduleSearch(keepPreselected: true)
            } else {
                suppressNextQueryChange = true
                query = target.rawTerm
                if let existing = target.suggestion?.hits.filter({ $0.term.level == .llt && $0.term.current }), !existing.isEmpty {
                    let mapped = existing.map { RecodeCandidate(term: $0.term, primarySOC: $0.primarySOC) }
                    candidates = mapped
                    if let idx = mapped.firstIndex(where: { $0.term.code == target.initialLLTCode }) {
                        selectedCandidate = mapped[idx]
                        highlightedIndex = idx
                    } else if isCompound && target.preselectedLLT == nil && target.initialLLTCode == nil {
                        selectedCandidate = nil
                        highlightedIndex = 0
                    } else {
                        selectedCandidate = mapped.first
                        highlightedIndex = 0
                    }
                } else {
                    selectedCandidate = nil
                    highlightedIndex = 0
                    scheduleSearch(keepPreselected: false)
                }
            }
            queryFocused = true
        }
    }

    private func saveRecode() {
        let canSave = selectedCandidate != nil && !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard canSave, !isSaving, let cand = selectedCandidate else { return }
        isSaving = true
        let finalNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let ok: Bool
            if let override = target.onSaveOverride {
                ok = await override(cand.term.code, cand.term.parentPT, finalNote)
            } else if let ctx = target.rowScopeContext, ctx.originalRowNumber > 0, ctx.affectedSheetsSummary == nil {
                let scope: RowOverrideScope = applySingleRowOnly
                    ? .singleRow(sheetName: ctx.sheetName, originalRowNumber: ctx.originalRowNumber)
                    : .allMatchingInSheet(
                        sheetName: ctx.sheetName,
                        termID: target.termID,
                        overwriteExistingExceptions: overwriteExistingExceptions
                    )
                do {
                    guard ctx.column == appState.coding.targetColumnIndex else { throw CodingError.superseded }
                    let result = try await appState.applyRowDecision(
                        termID: target.termID,
                        input: DecisionInput(state: .modified, lltCode: cand.term.code, ptCode: cand.term.parentPT, note: finalNote),
                        scope: scope, expected: ctx.expected
                    )
                    let msg = applySingleRowOnly
                        ? "已设第 \(ctx.originalRowNumber) 行特例为 LLT \(cand.term.codeText)"
                        : "已修改本表 \(result.changed) 行为 LLT \(cand.term.codeText)"
                    appState.showToast(msg, severity: .ok)
                    ok = true
                } catch {
                    appState.showToast(error.localizedDescription, severity: .p1)
                    ok = false
                }
            } else if let ctx = target.rowScopeContext {
                do {
                    let result = try await appState.applyUniqueDecision(ids:[target.termID],sheets:ctx.sheets,
                        overwriteExistingExceptions:overwriteExistingExceptions,
                        input:.init(state:.modified,lltCode:cand.term.code,ptCode:cand.term.parentPT,note:finalNote),
                        expected:ctx.expected)
                    appState.showToast("已改码 \(result.changed) 行，保留特例 \(result.preservedExceptions) 行",severity:.ok)
                    ok = true
                } catch {
                    appState.showToast(error.localizedDescription,severity:.p1)
                    ok = false
                }
            } else {
                ok = await appState.applyCodingDecision(
                    termID: target.termID,
                    input: DecisionInput(state: .modified, lltCode: cand.term.code, ptCode: cand.term.parentPT, note: finalNote),
                    toastMessage: "已修改为 LLT \(cand.term.codeText)"
                )
            }
            isSaving = false
            if ok { dismiss() }
        }
    }

    private func scheduleSearch(keepPreselected: Bool = false) {
        searchTask?.cancel()
        searchGeneration &+= 1
        let gen = searchGeneration
        guard let engine = appState.searchEngine else { return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            candidates = []
            selectedCandidate = nil
            highlightedIndex = 0
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let resp = await Task.detached(priority: .userInitiated) {
                var opts = SearchOptions()
                opts.levels = [.llt]
                opts.includeNonCurrent = false
                opts.limit = 30
                return engine.search(q, options: opts)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.searchGeneration == gen else { return }
                let list = resp.hits.filter { $0.term.level == .llt && $0.term.current }.map {
                    RecodeCandidate(term: $0.term, primarySOC: $0.primarySOC)
                }
                self.candidates = list
                guard !list.isEmpty else {
                    self.selectedCandidate = nil
                    self.highlightedIndex = 0
                    return
                }
                if keepPreselected, let pre = self.target.preselectedLLT,
                   let idx = list.firstIndex(where: { $0.term.code == pre.code }) {
                    self.selectedCandidate = list[idx]
                    self.highlightedIndex = idx
                } else if let current = self.selectedCandidate,
                          let keptIdx = list.firstIndex(where: { $0.term.code == current.term.code }) {
                    self.selectedCandidate = list[keptIdx]
                    self.highlightedIndex = keptIdx
                } else if self.blocksAutoSelect {
                    self.selectedCandidate = nil
                    self.highlightedIndex = 0
                } else {
                    self.selectedCandidate = nil
                    self.highlightedIndex = 0
                }
            }
        }
    }
}
