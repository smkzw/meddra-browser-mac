import MedDRACore
import SwiftUI

struct RecodeSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState
    let item: CodingItem

    @State private var query: String = ""
    @State private var candidates: [SearchHit] = []
    @State private var selectedHit: SearchHit?
    @State private var note: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var isCompound: Bool = false
    @State private var isSaving: Bool = false

    var body: some View {
        let canSave = selectedHit != nil && (!isCompound || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("人工改码")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        SeverityBadge(severity: .p3, text: item.term.codingType.labelZh)
                        if isCompound {
                            SeverityBadge(severity: .p0, text: "复合事件 · 须填依据", icon: "exclamationmark.triangle.fill")
                        }
                    }
                    Text("原始表述：\(item.term.rawTerm)")
                        .font(AppPalette.bodyFont(weight: .medium))
                        .foregroundStyle(palette.inkBody)
                }
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") { dismiss() }
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            VStack(spacing: 12) {
                // Live LLT-only search field
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(palette.inkMuted)
                    TextField("搜索当前有效 LLT（支持中文、英文、拼音、缩写或 8 位码）", text: $query)
                        .textFieldStyle(.plain)
                        .font(AppPalette.bodyFont())
                        .onChange(of: query) { _, _ in scheduleSearch() }
                    if !query.isEmpty {
                        GhostActionButton(icon: "xmark.circle.fill", tint: palette.inkMuted) {
                            query = ""
                            candidates = []
                        }
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                        .strokeBorder(palette.borderStrong, lineWidth: 0.9)
                )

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
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(candidates, id: \.term.id) { hit in
                                    let isSelected = selectedHit?.term.id == hit.term.id
                                    Button {
                                        selectedHit = hit
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(isSelected ? palette.primary : palette.inkTertiary)
                                            LevelBadge(level: hit.term.level)
                                            Text(hit.term.codeText)
                                                .font(AppPalette.codeFont(size: 11.5))
                                                .foregroundStyle(palette.inkMuted)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(hit.term.displayPrimary(language: appState.language))
                                                    .font(AppPalette.compactFont(weight: .semibold))
                                                    .foregroundStyle(palette.inkPrimary)
                                                if let pt = appState.activeReader?.term(code: hit.term.parentPT, level: .pt) {
                                                    Text("父 PT：\(pt.codeText) \(pt.displayPrimary(language: appState.language))")
                                                        .font(.system(size: 10.5))
                                                        .foregroundStyle(palette.inkMuted)
                                                }
                                            }
                                            Spacer()
                                            if let soc = hit.primarySOC {
                                                PrimarySOCChip(soc: soc, language: appState.language)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(isSelected ? palette.rowSelected : palette.dataSurface)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                        }
                    }
                }
                .frame(height: 260)

                // Selected summary + mandatory note for compound
                VStack(alignment: .leading, spacing: 6) {
                    if let hit = selectedHit {
                        let parentPT = appState.activeReader?.term(code: hit.term.parentPT, level: .pt)
                        HStack(spacing: 8) {
                            Text("已选编码：")
                                .font(AppPalette.compactFont(weight: .medium))
                                .foregroundStyle(palette.inkMuted)
                            LevelBadge(level: .llt)
                            Text("\(hit.term.codeText) \(hit.term.displayPrimary(language: appState.language))")
                                .font(AppPalette.compactFont(weight: .semibold))
                                .foregroundStyle(palette.primary)
                            if let pt = parentPT {
                                Text("→ 父 PT \(pt.codeText)")
                                    .font(AppPalette.codeFont(size: 11))
                                    .foregroundStyle(palette.inkBody)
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
                    guard let hit = selectedHit else { return }
                    isSaving = true
                    Task {
                        let ok = await appState.applyCodingDecision(
                            termID: item.term.id,
                            input: DecisionInput(state: .modified, lltCode: hit.term.code, ptCode: hit.term.parentPT, note: note),
                            toastMessage: "已人工改码为 LLT \(hit.term.codeText)"
                        )
                        isSaving = false
                        if ok { dismiss() }
                    }
                }
                .disabled(!canSave || isSaving)
            }
            .padding(14)
            .background(palette.dataSubtle)
        }
        .frame(width: 720, height: 550)
        .background(palette.canvas)
        .onAppear {
            note = item.decision.note
            isCompound = item.suggestion?.compoundAlert != nil
            query = item.term.rawTerm
            if let existing = item.suggestion?.hits.filter({ $0.term.level == .llt && $0.term.current }), !existing.isEmpty {
                candidates = existing
                selectedHit = existing.first(where: { $0.term.code == item.decision.lltCode }) ?? existing.first
            } else {
                scheduleSearch()
            }
        }
    }

    private func scheduleSearch() {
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
                self.candidates = resp.hits.filter { $0.term.level == .llt && $0.term.current }
            }
        }
    }
}
