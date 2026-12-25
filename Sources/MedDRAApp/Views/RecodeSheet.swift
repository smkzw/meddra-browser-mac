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
    @State private var isCompound: Bool = false
    @State private var isSaving: Bool = false
    @FocusState private var queryFocused: Bool

    var body: some View {
        let canSave = selectedCandidate != nil && (!isCompound || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("人工改码")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        SeverityBadge(severity: .p3, text: target.codingType.labelZh)
                        if isCompound {
                            SeverityBadge(severity: .p0, text: "复合事件 · 须填依据", icon: "exclamationmark.triangle.fill")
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
                // Live LLT-only search field with soft focusRing and keyboard traversal
                let fieldShape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(queryFocused ? palette.primary : palette.inkMuted)
                    TextField("搜索当前有效 LLT（↑/↓ 选择，↵ 选中，⌘↵ 保存）", text: $query)
                        .textFieldStyle(.plain)
                        .font(AppPalette.bodyFont())
                        .focused($queryFocused)
                        .onChange(of: query) { _, _ in scheduleSearch() }
                        .onKeyPress(.downArrow) {
                            if !candidates.isEmpty {
                                highlightedIndex = min(candidates.count - 1, highlightedIndex + 1)
                                selectedCandidate = candidates[highlightedIndex]
                                return .handled
                            }
                            return .ignored
                        }
                        .onKeyPress(.upArrow) {
                            if !candidates.isEmpty {
                                highlightedIndex = max(0, highlightedIndex - 1)
                                selectedCandidate = candidates[highlightedIndex]
                                return .handled
                            }
                            return .ignored
                        }
                        .onSubmit {
                            if candidates.indices.contains(highlightedIndex) {
                                selectedCandidate = candidates[highlightedIndex]
                            }
                        }
                    if !query.isEmpty {
                        GhostActionButton(icon: "xmark.circle.fill", tint: palette.inkMuted) {
                            query = ""
                            candidates = []
                        }
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(palette.dataSurface, in: fieldShape)
                .overlay(fieldShape.strokeBorder(queryFocused ? palette.primary : palette.borderStrong, lineWidth: queryFocused ? 1 : 0.85))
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
                                                    .foregroundStyle(isSelected ? palette.primary : palette.inkTertiary)
                                                LevelBadge(level: cand.term.level)
                                                Text(cand.term.codeText)
                                                    .font(AppPalette.codeFont(size: 11.5))
                                                    .foregroundStyle(palette.inkMuted)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    HStack(spacing: 6) {
                                                        Text(cand.term.displayPrimary(language: appState.language))
                                                            .font(AppPalette.compactFont(weight: .semibold))
                                                            .foregroundStyle(palette.inkPrimary)
                                                            .lineLimit(1)
                                                        if let sec = cand.term.displaySecondary(language: appState.language) {
                                                            Text(sec)
                                                                .font(.system(size: 10.5))
                                                                .foregroundStyle(palette.inkMuted)
                                                                .lineLimit(1)
                                                        } else if !cand.term.en.isEmpty && appState.language == .zh {
                                                            let dupCount = candidates.filter { $0.term.zh == cand.term.zh }.count
                                                            if dupCount > 1 {
                                                                Text(cand.term.en)
                                                                    .font(.system(size: 10.5))
                                                                    .foregroundStyle(palette.inkMuted)
                                                                    .lineLimit(1)
                                                            }
                                                        }
                                                    }
                                                    if let pt = appState.activeReader?.term(code: cand.term.parentPT, level: .pt) {
                                                        Text("父 PT：\(pt.codeText) \(pt.displayPrimary(language: appState.language))")
                                                            .font(.system(size: 10.5))
                                                            .foregroundStyle(palette.inkMuted)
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
                                .foregroundStyle(palette.primary)
                                .lineLimit(1)
                            if let pt = parentPT {
                                Text("→ PT \(pt.codeText)")
                                    .font(AppPalette.codeFont(size: 11))
                                    .foregroundStyle(palette.inkBody)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            Spacer()
                        }
                    }

                    Text(isCompound ? "审阅依据（复合事件改码为单一 LLT 时必填，避免混入受试者隐私信息）：" : "审阅备注（选填，请避免输入受试者姓名/证件等个人信息）：")
                        .font(AppPalette.compactFont(weight: .medium))
                        .foregroundStyle(isCompound ? palette.semantic(.p0).fg : palette.inkBody)

                    TextEditor(text: $note)
                        .font(AppPalette.compactFont())
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(height: 76)
                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                .strokeBorder(isCompound && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? palette.semantic(.p0).border : palette.borderStrong, lineWidth: 0.9)
                        )
                }
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            HStack {
                Text("仅允许选择当前有效 LLT；父级 PT 与主 SOC 由词典自动核验。")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
                Spacer()
                SecondaryActionButton(title: "取消") { dismiss() }
                PrimaryActionButton(title: isSaving ? "保存中…" : "确认人工改码", icon: "checkmark") {
                    saveRecode()
                }
                .disabled(!canSave || isSaving)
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
            if let prefix = target.defaultNotePrefix, target.decision.note.isEmpty {
                note = prefix
            } else {
                note = target.decision.note
            }
            if let pre = target.preselectedLLT, let reader = appState.activeReader {
                query = pre.codeText
                let synthetic = RecodeCandidate(term: pre, primarySOC: reader.primarySOC(for: pre))
                candidates = [synthetic]
                selectedCandidate = synthetic
                highlightedIndex = 0
                scheduleSearch(keepPreselected: true)
            } else {
                query = target.rawTerm
                if let existing = target.suggestion?.hits.filter({ $0.term.level == .llt && $0.term.current }), !existing.isEmpty {
                    let mapped = existing.map { RecodeCandidate(term: $0.term, primarySOC: $0.primarySOC) }
                    candidates = mapped
                    if let idx = mapped.firstIndex(where: { $0.term.code == target.decision.lltCode }) {
                        selectedCandidate = mapped[idx]
                        highlightedIndex = idx
                    } else {
                        selectedCandidate = mapped.first
                        highlightedIndex = 0
                    }
                } else {
                    scheduleSearch(keepPreselected: false)
                }
            }
            queryFocused = true
        }
    }

    private func saveRecode() {
        guard let cand = selectedCandidate else { return }
        isSaving = true
        Task {
            let ok = await appState.applyCodingDecision(
                termID: target.termID,
                input: DecisionInput(state: .modified, lltCode: cand.term.code, ptCode: cand.term.parentPT, note: note),
                toastMessage: "已人工改码为 LLT \(cand.term.codeText)"
            )
            isSaving = false
            if ok { dismiss() }
        }
    }

    private func scheduleSearch(keepPreselected: Bool = false) {
        searchTask?.cancel()
        guard let engine = appState.searchEngine else { return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { candidates = []; return }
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
                let list = resp.hits.filter { $0.term.level == .llt && $0.term.current }.map {
                    RecodeCandidate(term: $0.term, primarySOC: $0.primarySOC)
                }
                self.candidates = list
                if keepPreselected, let pre = self.target.preselectedLLT,
                   let idx = list.firstIndex(where: { $0.term.code == pre.code }) {
                    self.selectedCandidate = list[idx]
                    self.highlightedIndex = idx
                } else if !keepPreselected, let first = list.first, self.selectedCandidate == nil {
                    self.selectedCandidate = first
                    self.highlightedIndex = 0
                }
            }
        }
    }
}
