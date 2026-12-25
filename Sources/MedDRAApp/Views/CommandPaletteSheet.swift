import MedDRACore
import SwiftUI

struct CommandPaletteSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState
    @FocusState private var focused: Bool

    @State private var query: String = ""
    @State private var quickHits: [SearchHit] = []
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "command")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.primary)
                TextField("输入 8 位 MedDRA 代码直达、快速检索术语，或选择视图与动作…", text: $query)
                    .textFieldStyle(.plain)
                    .font(AppPalette.bodyFont())
                    .foregroundStyle(palette.inkPrimary)
                    .focused($focused)
                    .onChange(of: query) { _, _ in scheduleLookup() }
                    .onSubmit { handleSubmit() }
                GhostActionButton("Esc", help: "关闭") { dismiss() }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(palette.dataSurface)

            Divider().overlay(palette.borderSubtle)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !quickHits.isEmpty {
                        sectionTitle("快速匹配术语")
                        ForEach(quickHits, id: \.term.id) { hit in
                            Button {
                                appState.activeTab = .search
                                appState.inspect(term: hit.term)
                                dismiss()
                            } label: {
                                HStack(spacing: 8) {
                                    LevelBadge(level: hit.term.level)
                                    Text(hit.term.codeText)
                                        .font(AppPalette.codeFont(size: 11.5))
                                        .foregroundStyle(palette.inkMuted)
                                    Text(hit.term.displayPrimary(language: appState.language))
                                        .font(AppPalette.compactFont(weight: .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    if let soc = hit.primarySOC {
                                        PrimarySOCChip(soc: soc, language: appState.language)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    sectionTitle("切换工作区与快捷动作")
                    paletteRow("临床多维检索", shortcut: "⌘1", icon: "magnifyingglass") {
                        appState.activeTab = .search; dismiss()
                    }
                    paletteRow("官方序 5 级树与 SMQ 浏览", shortcut: "⌘2", icon: "list.bullet.indent") {
                        appState.activeTab = .browse; dismiss()
                    }
                    paletteRow("Data Listing 批量编码工作台", shortcut: "⌘3", icon: "tablecells.badge.ellipsis") {
                        appState.activeTab = .coding; dismiss()
                    }
                    paletteRow("导入 Data Listing 文件…", shortcut: "⌘I", icon: "square.and.arrow.down") {
                        appState.activeTab = .coding; dismiss(); appState.importListingFile()
                    }
                    paletteRow("打开收藏夹 (Research Bin)", shortcut: "⌘4", icon: "bookmark") {
                        appState.binHistoryTab = .bin; appState.showBinAndHistory = true; dismiss()
                    }
                    paletteRow("打开操作历史", shortcut: "⌘5", icon: "clock.arrow.circlepath") {
                        appState.binHistoryTab = .history; appState.showBinAndHistory = true; dismiss()
                    }
                    paletteRow("切换浅色 / 深色外观", shortcut: "", icon: "circle.lefthalf.filled") {
                        appState.appearance = appState.appearance == .dark ? .light : .dark
                        appState.savePreferences()
                        dismiss()
                    }
                    paletteRow("打开设置与临床规则检视器", shortcut: "⌘,", icon: "gearshape") {
                        appState.showSettings = true; dismiss()
                    }
                }
                .padding(12)
            }
        }
        .frame(width: 580, height: 440)
        .background(palette.canvas)
        .onAppear { focused = true }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(AppPalette.microFont(weight: .semibold))
            .foregroundStyle(palette.inkMuted)
            .padding(.horizontal, 6)
            .padding(.top, 2)
    }

    private func paletteRow(_ title: String, shortcut: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.primary)
                    .frame(width: 18)
                Text(title)
                    .font(AppPalette.bodyFont(weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                if !shortcut.isEmpty {
                    Text(shortcut)
                        .font(AppPalette.codeFont(size: 11))
                        .foregroundStyle(palette.inkMuted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                    .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func scheduleLookup() {
        searchTask?.cancel()
        guard let engine = appState.searchEngine else { return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { quickHits = []; return }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let hits = await Task.detached(priority: .userInitiated) {
                var opts = SearchOptions()
                opts.limit = 8
                return engine.search(q, options: opts).hits
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run { quickHits = hits }
        }
    }

    private func handleSubmit() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if q.count == 8, q.allSatisfy(\.isNumber), let code = UInt32(q), let term = appState.activeReader?.terms(code: code).first {
            appState.activeTab = .search
            appState.inspect(term: term)
            dismiss()
            return
        }
        if let first = quickHits.first {
            appState.activeTab = .search
            appState.inspect(term: first.term)
            dismiss()
        } else {
            appState.activeTab = .search
            appState.search.query = q
            Task { await appState.performSearchImmediate(query: q) }
            dismiss()
        }
    }
}
