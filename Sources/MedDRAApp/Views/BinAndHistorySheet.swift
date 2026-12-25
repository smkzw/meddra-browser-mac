import MedDRACore
import SwiftUI

struct BinAndHistorySheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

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
                    SecondaryActionButton(title: "复制全部代码", icon: "doc.on.doc", compact: true) {
                        let text = appState.pinnedItems.map { "\($0.shortBadge)\t\($0.code)\t\($0.displayName(language: appState.language))" }.joined(separator: "\n")
                        appState.copyToPasteboard(text, toastMessage: "已复制 \(appState.pinnedItems.count) 条收藏记录")
                    }
                    GhostActionButton("清空", tint: palette.semantic(.p1).fg) {
                        appState.clearPinned()
                    }
                } else if appState.binHistoryTab == .history && !appState.historyItems.isEmpty {
                    GhostActionButton("清空历史", tint: palette.semantic(.p1).fg) {
                        appState.clearHistory()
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
                Text("仅保存词典术语代码与检索词元数据，不保存任何受试者或 Data Listing 数据。")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkTertiary)
                Spacer()
                SecondaryActionButton(title: "关闭", compact: true) { dismiss() }
            }
            .padding(12)
            .background(palette.dataSubtle)
        }
        .frame(width: 640, height: 480)
        .background(palette.canvas)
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
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(appState.pinnedItems) { item in
                            HStack(spacing: 8) {
                                if let lvl = item.level {
                                    LevelBadge(level: lvl)
                                } else {
                                    SMQBadge()
                                }
                                CodeChip(code: item.code) {
                                    appState.copyToPasteboard(String(item.code), toastMessage: "已复制代码 \(item.code)")
                                }
                                Text(item.displayName(language: appState.language))
                                    .font(AppPalette.bodyFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .lineLimit(1)
                                Spacer()
                                GhostActionButton("定位", icon: "arrow.up.right.square") {
                                    if item.isSMQ {
                                        appState.openSMQInBrowse(code: item.code)
                                    } else if let lvl = item.level, let term = appState.activeReader?.term(code: item.code, level: lvl) {
                                        appState.activeTab = .search
                                        appState.inspect(term: term)
                                    }
                                    dismiss()
                                }
                                GhostActionButton(icon: "trash", tint: palette.semantic(.p1).fg, help: "移除") {
                                    appState.removePinned(id: item.id)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(palette.dataSurface)
                            Divider().overlay(palette.borderSubtle)
                        }
                    }
                }
            }
        }
    }

    private var historyListView: some View {
        Group {
            if appState.historyItems.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 30))
                        .foregroundStyle(palette.inkTertiary)
                    Text("暂无操作历史")
                        .font(AppPalette.sectionFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(appState.historyItems) { entry in
                            Button {
                                switch entry.kind {
                                case .search:
                                    appState.activeTab = .search
                                    appState.search.mode = .clinical
                                    appState.search.query = entry.title
                                    Task { await appState.performSearchImmediate(query: entry.title) }
                                case .term:
                                    if let code = entry.code, let raw = entry.levelRaw, let lvl = TermLevel(rawValue: raw),
                                       let term = appState.activeReader?.term(code: code, level: lvl) {
                                        appState.activeTab = .search
                                        appState.inspect(term: term, recordHistoryEntry: false)
                                    }
                                case .smq:
                                    if let code = entry.code {
                                        appState.openSMQInBrowse(code: code)
                                    }
                                }
                                dismiss()
                            } label: {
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
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(palette.dataSurface)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider().overlay(palette.borderSubtle)
                        }
                    }
                }
            }
        }
    }
}
