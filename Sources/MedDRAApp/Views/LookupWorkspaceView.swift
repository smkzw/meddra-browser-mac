import MedDRACore
import SwiftUI

/// ⌘1 查阅: Single-row 52pt PageHeader containing [智能检索 | 5 级树 | SMQ] + return pill + tools.
struct LookupWorkspaceView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            PageHeader {
                HStack(spacing: 10) {
                    Text("词典查阅")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .fixedSize(horizontal: true, vertical: false)

                    RefinedSegmentedControl(
                        items: LookupSubTab.allCases.map { SegmentedItem(value: $0, title: $0.labelZh) },
                        selection: Binding(
                            get: { appState.lookupSubTab },
                            set: { appState.setLookupSubTab($0) }
                        )
                    )
                    .accessibilityIdentifier("lookup.subtabs")

                    if let back = appState.navigationBackStack.last {
                        Button {
                            appState.navigateBack()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.left")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(back.labelZh)
                                    .font(AppPalette.compactFont(weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(palette.textAccent)
                            .padding(.horizontal, 10)
                            .frame(height: AppPalette.toolbarControlHeight)
                            .background(palette.primaryTint, in: RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
                                    .strokeBorder(palette.primary.opacity(0.32), lineWidth: 0.85)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("返回 (⌘[)")
                        .accessibilityIdentifier("lookup.returnPill")
                    }
                }
            } trailing: {
                HStack(spacing: 6) {
                    if appState.selectedRelease?.isBilingual == true {
                        RefinedSegmentedControl(
                            items: TermLanguage.allCases.map { SegmentedItem(value: $0, title: $0.labelZh) },
                            selection: Binding(
                                get: { appState.language },
                                set: { appState.language = $0; appState.savePreferences() }
                            )
                        )
                        .accessibilityIdentifier("lookup.languageToggle")
                    }

                    GhostActionButton(icon: "text.magnifyingglass", compact: false, help: "快捷跳转 (⌘K)") {
                        appState.openRootSheet(.commandPalette)
                    }
                    GhostActionButton(icon: "bookmark", compact: false, help: "收藏夹 (⌘B)") {
                        appState.openRootSheet(.binAndHistory, binTab: .bin)
                    }
                    GhostActionButton(
                        icon: "sidebar.right",
                        tint: appState.showInspector ? palette.textAccent : palette.inkMuted,
                        compact: false,
                        help: appState.showInspector ? "收起检查器 (⌥⌘I)" : "展开检查器 (⌥⌘I)"
                    ) {
                        withAnimation(.easeOut(duration: 0.16)) {
                            appState.showInspector.toggle()
                            appState.savePreferences()
                        }
                    }
                    .accessibilityIdentifier("lookup.inspectorToggle")
                }
            }

            Group {
                if appState.lookupSubTab == .search {
                    SearchWorkspaceView(appState: appState)
                } else {
                    BrowseWorkspaceView(appState: appState)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
