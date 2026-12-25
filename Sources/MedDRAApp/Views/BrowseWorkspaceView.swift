import MedDRACore
import SwiftUI

struct BrowseWorkspaceView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @State private var sidebarDragStart: Double?
    @State private var inspectorDragStart: Double?

    private var shouldShowRightInspector: Bool {
        if appState.browse.subMode == .smq {
            // Avoid duplicating the exact same SMQ already shown in full in the center pane;
            // show right inspector when user clicks a member term or a different SMQ.
            if case .smq(let code) = appState.inspectorSelection, code == appState.browse.selectedSMQ?.code {
                return false
            }
            return appState.inspectorSelection != nil
        }
        return true
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left Sidebar: Liquid Glass Chrome with SOC 5-level tree / SMQ List switcher
            sidebarView
                .frame(width: appState.browseSidebarWidth)
                .padding(.leading, AppPalette.outerPadding)
                .padding(.vertical, AppPalette.outerPadding)

            SplitResizeHandle(
                onDrag: { delta in
                    if sidebarDragStart == nil { sidebarDragStart = appState.browseSidebarWidth }
                    if let start = sidebarDragStart {
                        appState.browseSidebarWidth = min(max(220, start + Double(delta)), 420)
                    }
                },
                onEnd: {
                    sidebarDragStart = nil
                    appState.savePreferences()
                }
            )
            .padding(.vertical, AppPalette.outerPadding)

            // Center: Pure opaque drill-down card grid (Tree mode) or full SMQDetailView (SMQ mode)
            centerPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, AppPalette.outerPadding)
                .padding(.trailing, shouldShowRightInspector ? 0 : AppPalette.outerPadding)

            if shouldShowRightInspector {
                SplitResizeHandle(
                    onDrag: { delta in
                        if inspectorDragStart == nil { inspectorDragStart = appState.inspectorWidth }
                        if let start = inspectorDragStart {
                            appState.inspectorWidth = min(max(300, start - Double(delta)), 580)
                        }
                    },
                    onEnd: {
                        inspectorDragStart = nil
                        appState.savePreferences()
                    }
                )
                .padding(.vertical, AppPalette.outerPadding)

                // Right: High-density Term Inspector
                TermInspectorView(appState: appState)
                    .frame(width: appState.inspectorWidth)
                    .padding(.trailing, AppPalette.outerPadding)
                    .padding(.vertical, AppPalette.outerPadding)
            }
        }
    }

    // MARK: - Left Sidebar
    private var sidebarView: some View {
        GlassSurface(.thin, cornerRadius: AppPalette.radiusLG, shadowEnabled: false) {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    // Mode Switcher
                    HStack(spacing: 2) {
                        ForEach(BrowseSubMode.allCases) { mode in
                            let selected = appState.browse.subMode == mode
                            Button {
                                appState.browse.subMode = mode
                                if mode == .smq, let reader = appState.activeReader, appState.browse.smqList.isEmpty {
                                    appState.browse.reloadSMQList(reader: reader)
                                }
                            } label: {
                                Text(mode.labelZh)
                                    .font(AppPalette.compactFont(weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? palette.primary : palette.inkBody)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 26)
                                    .background(
                                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                            .fill(selected ? palette.rowSelected : Color.clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(palette.dataSubtle.opacity(0.85), in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                            .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                    )

                    if appState.browse.subMode == .smq {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.inkMuted)
                            TextField("检索 SMQ 名称/代码/描述…", text: $appState.browse.smqQuery)
                                .textFieldStyle(.plain)
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkPrimary)
                                .onChange(of: appState.browse.smqQuery) { _, _ in
                                    if let reader = appState.activeReader {
                                        appState.browse.reloadSMQList(reader: reader)
                                    }
                                }
                            if !appState.browse.smqQuery.isEmpty {
                                GhostActionButton(icon: "xmark.circle.fill", tint: palette.inkMuted) {
                                    appState.browse.smqQuery = ""
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                        )
                    }

                    HStack {
                        Toggle(isOn: Binding(
                            get: { appState.browse.includeNonCurrent },
                            set: {
                                appState.browse.includeNonCurrent = $0
                                if let reader = appState.activeReader {
                                    appState.browse.refreshAfterNonCurrentToggle(reader: reader)
                                }
                            }
                        )) {
                            Text("显示非当前 / 非活动")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                        }
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                        Spacer()
                        if appState.browse.subMode == .tree {
                            Text("官方序")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.inkTertiary)
                        }
                    }
                }
                .padding(10)

                Divider().overlay(palette.borderSubtle)

                // Pure opaque tree/list body (LG-01)
                Group {
                    if appState.browse.subMode == .tree {
                        treeListView
                    } else {
                        smqSidebarList
                    }
                }
                .background(palette.dataSurface)
            }
        }
    }

    private var treeListView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(appState.browse.roots) { soc in
                    treeNodeRow(soc, depth: 0)
                }
            }
            .padding(6)
        }
    }

    private func treeNodeRow(_ node: MedDRATerm, depth: Int) -> AnyView {
        let isExpanded = appState.browse.expandedNodeIDs.contains(node.id)
        let isSelected = appState.browse.selectedTreeTerm?.id == node.id
        let isLoading = appState.browse.loadingNodeIDs.contains(node.id)
        let page = appState.browse.childrenPages[node.id]
        let canExpand = node.level != .llt

        return AnyView(
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    if canExpand {
                        Button {
                            if let reader = appState.activeReader {
                                appState.browse.toggleExpand(node, reader: reader)
                            }
                        } label: {
                            Group {
                                if isLoading {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(palette.inkMuted)
                                }
                            }
                            .frame(width: 16, height: 18)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Spacer().frame(width: 16)
                    }

                    LevelBadge(level: node.level)

                    Text(node.displayPrimary(language: appState.language))
                        .font(AppPalette.compactFont(weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? palette.primary : palette.inkPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 2)
                }
                .padding(.leading, CGFloat(depth) * 14 + 4)
                .padding(.trailing, 6)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                        .fill(isSelected ? palette.rowSelected : Color.clear)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    if let reader = appState.activeReader {
                        appState.browse.selectFromTree(node, reader: reader)
                        appState.inspect(term: node)
                    }
                }

                if isExpanded, let page {
                    ForEach(page.items) { child in
                        treeNodeRow(child, depth: depth + 1)
                    }
                    if page.items.count < page.total {
                        Button {
                            if let reader = appState.activeReader {
                                appState.browse.loadChildren(of: node, offset: page.items.count, reader: reader)
                            }
                        } label: {
                            Text("加载更多（已显示 \(page.items.count) / \(page.total)）")
                                .font(AppPalette.microFont(weight: .medium))
                                .foregroundStyle(palette.primary)
                                .padding(.leading, CGFloat(depth + 1) * 14 + 24)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        )
    }

    private var smqSidebarList: some View {
        Group {
            if appState.browse.isLoadingSMQ {
                VStack {
                    Spacer()
                    ProgressView().controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if appState.browse.smqList.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text("未找到匹配 SMQ")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(appState.browse.smqList) { smq in
                            let selected = appState.browse.selectedSMQ?.code == smq.code
                            Button {
                                if let reader = appState.activeReader {
                                    appState.browse.selectSMQ(smq, reader: reader)
                                    appState.inspect(smq: smq)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 5) {
                                        SMQBadge(text: "L\(smq.level)")
                                        Text(smq.codeText)
                                            .font(AppPalette.codeFont(size: 11))
                                            .foregroundStyle(palette.inkMuted)
                                        Spacer()
                                        if smq.algorithm.uppercased() == "Y" {
                                            Text("算法")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(palette.semantic(.p2).fg)
                                        }
                                        if !smq.isActive {
                                            Text("停用")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(palette.semantic(.p1).fg)
                                        }
                                    }
                                    Text(smq.displayPrimary(language: appState.language))
                                        .font(AppPalette.compactFont(weight: selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? palette.primary : palette.inkPrimary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                        .fill(selected ? palette.rowSelected : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                }
            }
        }
    }

    // MARK: - Center Pane
    private var centerPane: some View {
        DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
            if appState.browse.subMode == .tree {
                drillDownGridView
            } else if let smq = appState.browse.selectedSMQ {
                SMQDetailView(appState: appState, smq: smq, compact: false)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 30))
                        .foregroundStyle(palette.inkTertiary)
                    Text("从左侧选择一个 SMQ 查看元数据与成员表")
                        .font(AppPalette.bodyFont())
                        .foregroundStyle(palette.inkMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var drillDownGridView: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Breadcrumb header
            HStack(spacing: 6) {
                Button {
                    if let reader = appState.activeReader {
                        appState.browse.navigateToRoot(reader: reader)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "house")
                            .font(.system(size: 11))
                        Text("全部 SOC（\(appState.browse.roots.count)）")
                            .font(AppPalette.compactFont(weight: appState.browse.breadcrumb.isEmpty ? .semibold : .medium))
                    }
                    .foregroundStyle(appState.browse.breadcrumb.isEmpty ? palette.primary : palette.inkBody)
                }
                .buttonStyle(.plain)

                ForEach(appState.browse.breadcrumb) { crumb in
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9))
                        .foregroundStyle(palette.inkTertiary)
                    Button {
                        if let reader = appState.activeReader {
                            appState.browse.drillInto(crumb, reader: reader)
                            appState.inspect(term: crumb)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            LevelBadge(level: crumb.level)
                            Text(crumb.displayPrimary(language: appState.language))
                                .font(AppPalette.compactFont(weight: crumb.id == appState.browse.breadcrumb.last?.id ? .semibold : .regular))
                                .foregroundStyle(crumb.id == appState.browse.breadcrumb.last?.id ? palette.primary : palette.inkBody)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                // Pagination controls (50/page)
                if let page = appState.browse.gridPage, page.total > appState.browse.pageSize, let parent = appState.browse.breadcrumb.last {
                    let size = appState.browse.pageSize
                    let offset = appState.browse.gridOffset
                    HStack(spacing: 4) {
                        Text("\(offset + 1)–\(min(page.total, offset + size)) / \(page.total)")
                            .font(AppPalette.codeFont(size: 11))
                            .foregroundStyle(palette.inkMuted)
                        GhostActionButton(icon: "chevron.left", help: "上一页") {
                            if let reader = appState.activeReader {
                                appState.browse.loadGridPage(parent: parent, offset: max(0, offset - size), reader: reader)
                            }
                        }
                        .disabled(offset <= 0)
                        GhostActionButton(icon: "chevron.right", help: "下一页") {
                            if let reader = appState.activeReader {
                                appState.browse.loadGridPage(parent: parent, offset: offset + size, reader: reader)
                            }
                        }
                        .disabled(offset + size >= page.total)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.dataSubtle)

            Divider().overlay(palette.borderSubtle)

            if let page = appState.browse.gridPage, !page.items.isEmpty {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 228, maximum: 340), spacing: 10)], spacing: 10) {
                        ForEach(page.items) { term in
                            drillDownCard(term)
                        }
                    }
                    .padding(14)
                }
            } else if let current = appState.browse.breadcrumb.last, current.level == .llt {
                VStack(spacing: 8) {
                    Spacer()
                    LevelBadge(level: .llt, compact: false)
                    Text("已到达最底层低位语 (LLT)")
                        .font(AppPalette.sectionFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Text("请在右侧详情检查器查看完整主/次 SOC 路径与所属 SMQ。")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack {
                    Spacer()
                    Text("当前层级暂无下级术语")
                        .font(AppPalette.bodyFont())
                        .foregroundStyle(palette.inkMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// Whole card clicks to drill down; ZERO filled primary CTA buttons inside cards.
    private func drillDownCard(_ term: MedDRATerm) -> some View {
        let isSelected = appState.browse.selectedTreeTerm?.id == term.id
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                LevelBadge(level: term.level)
                Text(term.codeText)
                    .font(AppPalette.codeFont(size: 11.5))
                    .foregroundStyle(palette.inkMuted)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer()
                if !term.current {
                    SeverityBadge(severity: .p1, text: "非当前")
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(term.displayPrimary(language: appState.language))
                    .font(AppPalette.bodyFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let sec = term.displaySecondary(language: appState.language) {
                    Text(sec)
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)

            HStack(spacing: 4) {
                if term.level != .llt {
                    Text("点击下钻")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.inkTertiary)
                }
                Spacer()
                GhostActionButton("详情", icon: "info.circle") {
                    appState.inspect(term: term)
                }
                GhostActionButton(
                    appState.isPinned(term) ? "已藏" : "收藏",
                    icon: appState.isPinned(term) ? "bookmark.fill" : "bookmark",
                    tint: appState.isPinned(term) ? palette.primary : palette.inkMuted
                ) {
                    appState.togglePin(term)
                }
            }
        }
        .padding(11)
        .background(isSelected ? palette.rowSelected : palette.dataSurface, in: shape)
        .overlay(shape.strokeBorder(isSelected ? palette.primary.opacity(0.45) : palette.borderSubtle, lineWidth: isSelected ? 1.2 : 0.9))
        .contentShape(Rectangle())
        .onTapGesture {
            if let reader = appState.activeReader {
                appState.browse.drillInto(term, reader: reader)
                appState.inspect(term: term)
            }
        }
    }
}
