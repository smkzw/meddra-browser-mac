import MedDRACore
import SwiftUI

struct CommandPaletteSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState
    @FocusState private var focused: Bool

    @State private var query: String = ""
    @State private var quickHits: [SearchHit] = []
    @State private var highlightedIndex: Int = 0
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "command")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.textAccent)
                TextField("", text: $query, prompt: Text(""))
                    .textFieldStyle(.plain)
                    .font(AppPalette.bodyFont())
                    .foregroundStyle(palette.inkPrimary)
                    .highContrastPlaceholder("输入 8 位 MedDRA 代码直达、检索术语（↑/↓ 选择，↵ 打开，⌘↵ 在树中定位）…", isEmpty: query.isEmpty, font: AppPalette.bodyFont())
                    .focused($focused)
                    .onChange(of: query) { _, _ in scheduleLookup() }
                    .onSubmit { handleSubmit(locateInTree: false) }
                    .onKeyPress(.downArrow) {
                        if !quickHits.isEmpty {
                            highlightedIndex = min(quickHits.count - 1, highlightedIndex + 1)
                            return .handled
                        }
                        return .ignored
                    }
                    .onKeyPress(.upArrow) {
                        if !quickHits.isEmpty {
                            highlightedIndex = max(0, highlightedIndex - 1)
                            return .handled
                        }
                        return .ignored
                    }
                GhostActionButton("Esc", help: "关闭") { dismiss() }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(palette.dataSurface)

            Divider().overlay(palette.borderSubtle)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !quickHits.isEmpty {
                            HStack {
                                sectionTitle("快速匹配术语")
                                Spacer()
                                Text("↵ 查看 · ⌘↵ 树中定位")
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.inkMuted)
                            }
                            ForEach(Array(quickHits.enumerated()), id: \.element.term.id) { idx, hit in
                                let isHighlighted = idx == highlightedIndex
                                HStack(spacing: 8) {
                                    LevelBadge(level: hit.term.level)
                                    Text(hit.term.codeText)
                                        .font(AppPalette.codeFont(size: 11.5))
                                        .foregroundStyle(palette.inkMuted)
                                    Text(hit.term.displayPrimary(language: appState.language))
                                        .font(AppPalette.compactFont(weight: isHighlighted ? .semibold : .medium))
                                        .foregroundStyle(isHighlighted ? palette.textAccentHover : palette.inkPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    if let soc = hit.primarySOC {
                                        PrimarySOCChip(soc: soc, language: appState.language)
                                    }
                                    GhostActionButton(icon: "arrow.up.right.square", help: "在层级树中定位") {
                                        appState.navigate(to: .term(hit.term), from: .commandPalette)
                                        dismiss()
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                                .interactiveRowStyle(selected: isHighlighted, cornerRadius: AppPalette.radiusSM, baseBackground: palette.dataSurface)
                                .id("cp:\(idx)")
                                .onTapGesture {
                                    openTermPreservingWorkspace(hit.term, forceTree: false)
                                }
                            }
                        }

                        sectionTitle("切换工作区与快捷动作")
                        paletteRow("查阅（智能检索 / 5 级树 / SMQ）", shortcut: "⌘1", icon: "magnifyingglass") {
                            appState.switchWorkspace(to: .search); dismiss()
                        }
                        paletteRow("快捷编码", shortcut: "⌘2", icon: "bolt.fill") {
                            appState.switchWorkspace(to: .quickCode); dismiss()
                        }
                        paletteRow("批量编码", shortcut: "⌘3", icon: "tablecells") {
                            appState.switchWorkspace(to: .coding); dismiss()
                        }
                        paletteRow("编码审核", shortcut: "⌘4", icon: "checkmark.shield") {
                            appState.switchWorkspace(to: .audit); dismiss()
                        }
                        paletteRow("决策库", shortcut: "⌘5", icon: "bookmark.square") {
                            appState.switchWorkspace(to: .decisions); dismiss()
                        }
                        paletteRow("打开新清单…", shortcut: "⌘I", icon: "square.and.arrow.down") {
                            if appState.activeTab == .audit {
                                dismiss(); appState.importAuditFile()
                            } else {
                                appState.switchWorkspace(to: .coding); dismiss(); appState.importListingFile()
                            }
                        }
                        paletteRow("打开收藏夹", shortcut: "⌘B", icon: "bookmark") {
                            appState.openRootSheet(.binAndHistory, binTab: .bin)
                        }
                        paletteRow("打开操作历史（当前会话）", shortcut: "⌘⇧H", icon: "clock.arrow.circlepath") {
                            appState.openRootSheet(.binAndHistory, binTab: .history)
                        }
                        paletteRow("切换浅色 / 深色外观", shortcut: "⌘⇧L", icon: palette.isDark ? "sun.max" : "moon.stars") {
                            appState.toggleLightDarkAppearance(currentResolvedScheme: palette.scheme)
                            dismiss()
                        }
                        paletteRow("打开设置（词典 / AI 辅助）", shortcut: "⌘,", icon: "gearshape") {
                            appState.openRootSheet(.settings)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: highlightedIndex) { _, newIdx in
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo("cp:\(newIdx)", anchor: .center)
                    }
                }
            }
        }
        .background {
            // Native SwiftUI Cmd+Return equivalent (does not rely on NSApp.currentEvent inside .onSubmit).
            Button("") {
                handleSubmit(locateInTree: true)
            }
            .keyboardShortcut(.return, modifiers: .command)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(width: 600, height: 450)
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
                    .foregroundStyle(palette.textAccent)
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
            .contentShape(Rectangle())
            .interactiveRowStyle(selected: false, cornerRadius: AppPalette.radiusSM, baseBackground: palette.dataSurface)
            .overlay(
                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                    .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func scheduleLookup() {
        searchTask?.cancel()
        highlightedIndex = 0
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
            await MainActor.run {
                quickHits = hits
                highlightedIndex = 0
            }
        }
    }

    private func openTermPreservingWorkspace(_ term: MedDRATerm, forceTree: Bool) {
        if forceTree || (appState.activeTab == .search && appState.lookupSubTab != .search) {
            appState.navigate(to: .term(term), from: .commandPalette)
        } else if appState.activeTab == .coding {
            appState.coding.inspectorOwnerTermID = nil
            appState.coding.inspectorIsExplicitCandidate = false
            appState.inspect(term: term)
            appState.coding.showEmbeddedInspector = true
        } else {
            appState.switchWorkspace(to: .search)
            appState.setLookupSubTab(.search)
            appState.search.mode = .clinical
            appState.search.query = term.codeText
            appState.inspect(term: term)
            Task { await appState.performSearchImmediate(query: term.codeText, explicitSubmit: true) }
        }
        dismiss()
    }

    private func handleSubmit(locateInTree: Bool) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        let forceTree = locateInTree

        if q.count == 8, q.allSatisfy(\.isNumber), let code = UInt32(q),
           let term = appState.activeReader?.terms(code: code).first {
            openTermPreservingWorkspace(term, forceTree: forceTree)
            return
        }
        if quickHits.indices.contains(highlightedIndex) {
            openTermPreservingWorkspace(quickHits[highlightedIndex].term, forceTree: forceTree)
        } else {
            appState.switchWorkspace(to: .search)
            appState.search.query = q
            Task { await appState.performSearchImmediate(query: q, explicitSubmit: true) }
            dismiss()
        }
    }
}
