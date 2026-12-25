import MedDRACore
import SwiftUI

struct BinAndHistorySheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

    @State private var selectedGroup: String = "ALL"
    @State private var confirmClearPinned = false
    @State private var confirmClearHistory = false

    private let presetGroups = ["常见 AE", "方案关注", "待核查"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 2) {
                    ForEach(BinHistoryTab.allCases) { tab in
                        let active = appState.binHistoryTab == tab
                        Button {
                            appState.binHistoryTab = tab
                        } label: {
                            HStack(spacing: 5) {
                                Text(tab.labelZh)
                                    .font(AppPalette.compactFont(weight: active ? .semibold : .medium))
                                Text("\(tab == .bin ? appState.pinnedItems.count : appState.historyItems.count)")
                                    .font(AppPalette.codeFont(size: 10.5))
                                    .foregroundStyle(active ? palette.primary : palette.inkMuted)
                            }
                            .foregroundStyle(active ? palette.primary : palette.inkBody)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                    .fill(active ? palette.rowSelected : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))

                Spacer()

                if appState.binHistoryTab == .bin && !appState.pinnedItems.isEmpty {
                    SecondaryActionButton(title: "复制当前列表", icon: "doc.on.doc", compact: true) {
                        let text = filteredPinned.map { "\($0.shortBadge)\t\($0.code)\t\($0.displayName(language: appState.language))" }.joined(separator: "\n")
                        appState.copyToPasteboard(text, toastMessage: "已复制 \(filteredPinned.count) 条收藏记录")
                    }
                    GhostActionButton("清空", tint: palette.semantic(.p1).fg) {
                        confirmClearPinned = true
                    }
                } else if appState.binHistoryTab == .history && !appState.historyItems.isEmpty {
                    GhostActionButton("清空历史", tint: palette.semantic(.p1).fg) {
                        confirmClearHistory = true
                    }
                }

                GhostActionButton(icon: "xmark", help: "关闭") { dismiss() }
            }
            .padding(14)

            Divider().overlay(palette.borderSubtle)

            if appState.binHistoryTab == .bin {
                binListView
            } else {
                historyListView
            }

            Divider().overlay(palette.borderSubtle)

            HStack {
                Text("收藏夹仅保存词典术语/SMQ 代码；操作历史仅保留于当前内存会话，关闭应用即清空，绝不落盘。")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkTertiary)
                Spacer()
                SecondaryActionButton(title: "关闭", compact: true) { dismiss() }
            }
            .padding(12)
            .background(palette.dataSubtle)
        }
        .frame(width: 680, height: 500)
        .background(palette.canvas)
        .confirmationDialog("确定清空全部收藏夹？", isPresented: $confirmClearPinned, titleVisibility: .visible) {
            Button("清空收藏夹", role: .destructive) { appState.clearPinned() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空后将移除所有已收藏的术语与 SMQ 代码。")
        }
        .confirmationDialog("确定清空当前会话操作历史？", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("清空历史", role: .destructive) { appState.clearHistory() }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: availableGroups) { _, groups in
            if groups.isEmpty {
                selectedGroup = "ALL"
            } else if selectedGroup != "ALL" && selectedGroup != "UNG" && !groups.contains(selectedGroup) {
                selectedGroup = "ALL"
            }
        }
    }

    private var availableGroups: [String] {
        let tags = Set(appState.pinnedItems.compactMap(\.groupTag)).sorted()
        return tags
    }

    private var effectiveSelectedGroup: String {
        if availableGroups.isEmpty { return "ALL" }
        if selectedGroup == "ALL" || selectedGroup == "UNG" || availableGroups.contains(selectedGroup) {
            return selectedGroup
        }
        return "ALL"
    }

    private var filteredPinned: [PinnedItem] {
        let active = effectiveSelectedGroup
        if active == "ALL" { return appState.pinnedItems }
        if active == "UNG" { return appState.pinnedItems.filter { $0.groupTag == nil } }
        return appState.pinnedItems.filter { $0.groupTag == active }
    }

    private var binListView: some View {
        Group {
            if appState.pinnedItems.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "bookmark")
                        .font(.system(size: 30))
                        .foregroundStyle(palette.inkTertiary)
                    Text("收藏夹为空")
                        .font(AppPalette.sectionFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Text("在检索列表、下钻卡片或详情检查器点击收藏图标即可暂存常用术语或 SMQ。")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 0) {
                    if !availableGroups.isEmpty {
                        HStack(spacing: 6) {
                            groupChip(id: "ALL", label: "全部 (\(appState.pinnedItems.count))")
                            ForEach(availableGroups, id: \.self) { tag in
                                groupChip(id: tag, label: tag)
                            }
                            groupChip(id: "UNG", label: "未分组")
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(palette.dataSubtle.opacity(0.6))
                        Divider().overlay(palette.borderSubtle)
                    }

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            let items = filteredPinned
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                HStack(spacing: 8) {
                                    if let lvl = item.level {
                                        LevelBadge(level: lvl)
                                    } else {
                                        SMQBadge()
                                    }
                                    CodeChip(code: item.code) {
                                        appState.copyToPasteboard(String(item.code), toastMessage: "已复制代码 \(String(item.code))")
                                    }
                                    Text(item.displayName(language: appState.language))
                                        .font(AppPalette.bodyFont(weight: .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(1)
                                    Spacer()

                                    CleanDropdownButton {
                                        Button("无分组") { appState.updatePinnedGroup(id: item.id, tag: nil) }
                                        Divider()
                                        ForEach(presetGroups, id: \.self) { tag in
                                            Button(tag) { appState.updatePinnedGroup(id: item.id, tag: tag) }
                                        }
                                    } label: {
                                        Text(item.groupTag ?? "分组")
                                            .font(AppPalette.microFont())
                                            .foregroundStyle(item.groupTag != nil ? palette.primary : palette.inkTertiary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(item.groupTag != nil ? palette.primaryTint : palette.dataSubtle, in: Capsule())
                                    }

                                    GhostActionButton("定位", icon: "arrow.up.right.square", help: "在层级树或 SMQ 视图精准定位") {
                                        guard let reader = appState.activeReader else {
                                            appState.showToast("请先载入 MedDRA 词典版本", severity: .p2)
                                            return
                                        }
                                        if item.isSMQ {
                                            if reader.smq(code: item.code, includeNonCurrent: true) != nil {
                                                appState.navigate(to: .smq(item.code), from: .bookmark)
                                                dismiss()
                                            } else {
                                                appState.showToast("当前 MedDRA \(reader.dictionaryVersion) 中未找到 SMQ \(String(item.code))", severity: .p1)
                                            }
                                        } else if let lvl = item.level, let term = reader.term(code: item.code, level: lvl) {
                                            appState.navigate(to: .term(term), from: .bookmark)
                                            dismiss()
                                        } else {
                                            appState.showToast("当前 MedDRA \(reader.dictionaryVersion) 中未找到术语 \(String(item.code))", severity: .p1)
                                        }
                                    }
                                    GhostActionButton(icon: "magnifyingglass", help: "在临床检索中打开") {
                                        appState.switchWorkspace(to: .search)
                                        appState.search.mode = .clinical
                                        appState.search.query = String(item.code)
                                        Task { await appState.performSearchImmediate(query: String(item.code), explicitSubmit: true) }
                                        dismiss()
                                    }
                                    GhostActionButton(icon: "trash", tint: palette.semantic(.p1).fg, help: "移除") {
                                        appState.removePinned(id: item.id)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .interactiveRowStyle(selected: false, cornerRadius: 0, baseBackground: palette.dataSurface, showsPointer: false)
                                if idx < items.count - 1 {
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func groupChip(id: String, label: String) -> some View {
        let active = effectiveSelectedGroup == id
        return Button {
            selectedGroup = id
        } label: {
            Text(label)
                .font(AppPalette.microFont(weight: active ? .semibold : .medium))
                .foregroundStyle(active ? palette.primary : palette.inkBody)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(active ? palette.rowSelected : palette.dataSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(active ? palette.primary.opacity(0.4) : palette.borderSubtle, lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    private var historyListView: some View {
        Group {
            if appState.historyItems.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 30))
                        .foregroundStyle(palette.inkTertiary)
                    Text("当前会话暂无操作历史")
                        .font(AppPalette.sectionFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(appState.historyItems.enumerated()), id: \.element.id) { idx, entry in
                            HStack(spacing: 8) {
                                SeverityBadge(severity: entry.kind == .search ? .p3 : .ok, text: entry.kind.labelZh)
                                Text(entry.title)
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Text(entry.subtitle)
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                                Text(entry.timestamp, style: .time)
                                    .font(AppPalette.codeFont(size: 10.5))
                                    .foregroundStyle(palette.inkTertiary)
                                if entry.kind == .term, let code = entry.code, let raw = entry.levelRaw, let lvl = TermLevel(rawValue: raw),
                                   let term = appState.activeReader?.term(code: code, level: lvl) {
                                    GhostActionButton(icon: "arrow.up.right.square", help: "在层级树中定位") {
                                        appState.navigate(to: .term(term), from: .history)
                                        dismiss()
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                            .interactiveRowStyle(selected: false, cornerRadius: 0, baseBackground: palette.dataSurface)
                            .onTapGesture {
                                switch entry.kind {
                                case .search:
                                    appState.switchWorkspace(to: .search)
                                    if let adv = entry.advancedPayload {
                                        appState.search.mode = .advanced
                                        appState.search.advFirstText = adv.firstText
                                        appState.search.advFirstOp = adv.firstOp
                                        appState.search.advBoolOp = adv.boolOp
                                        appState.search.advSecondText = adv.secondText
                                        appState.search.advSecondOp = adv.secondOp
                                        appState.runAdvancedSearch()
                                    } else {
                                        appState.search.mode = .clinical
                                        appState.search.query = entry.title
                                        Task { await appState.performSearchImmediate(query: entry.title, explicitSubmit: true) }
                                    }
                                    dismiss()
                                case .term:
                                    guard let reader = appState.activeReader else {
                                        appState.showToast("请先载入 MedDRA 词典版本", severity: .p2)
                                        return
                                    }
                                    if let code = entry.code, let raw = entry.levelRaw, let lvl = TermLevel(rawValue: raw),
                                       let term = reader.term(code: code, level: lvl) {
                                        appState.navigate(to: .term(term), from: .history)
                                        dismiss()
                                    } else {
                                        let codeText = entry.code.map(String.init) ?? entry.title
                                        appState.showToast("当前 MedDRA \(reader.dictionaryVersion) 中未找到术语 \(codeText)", severity: .p1)
                                    }
                                case .smq:
                                    guard let reader = appState.activeReader else {
                                        appState.showToast("请先载入 MedDRA 词典版本", severity: .p2)
                                        return
                                    }
                                    if let code = entry.code, reader.smq(code: code, includeNonCurrent: true) != nil {
                                        appState.navigate(to: .smq(code), from: .history)
                                        dismiss()
                                    } else {
                                        let codeText = entry.code.map(String.init) ?? entry.title
                                        appState.showToast("当前 MedDRA \(reader.dictionaryVersion) 中未找到 SMQ \(codeText)", severity: .p1)
                                    }
                                }
                            }
                            if idx < appState.historyItems.count - 1 {
                                Divider().overlay(palette.borderSubtle)
                            }
                        }
                    }
                }
            }
        }
    }
}
