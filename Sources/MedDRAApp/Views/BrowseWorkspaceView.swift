import MedDRACore
import SwiftUI

struct BrowseWorkspaceView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @State private var sidebarDragStart: Double?
    @State private var inspectorDragStart: Double?

    var body: some View {
        VStack(spacing: 0) {
            if !appState.navigationBackStack.isEmpty || !appState.navigationForwardStack.isEmpty {
                navigationHistoryBar
                    .padding(.horizontal, AppPalette.outerPadding)
                    .padding(.top, 8)
            }

            GeometryReader { outerGeo in
                let isNarrowLayout = outerGeo.size.width < 1180
                let effectiveSidebarWidth = appState.showBrowseSidebar
                    ? min(appState.browseSidebarWidth, isNarrowLayout ? 248.0 : 460.0)
                    : 0.0
                let maxInspectorW: Double = {
                    if !appState.showInspector { return 0 }
                    let reserve = effectiveSidebarWidth + (isNarrowLayout ? 450.0 : 400.0)
                    return min(620.0, max(300.0, Double(outerGeo.size.width) - reserve))
                }()
                let effectiveInspectorWidth = appState.showInspector
                    ? min(max(300.0, appState.inspectorWidth), maxInspectorW)
                    : 0.0

                HStack(spacing: 0) {
                    if appState.showBrowseSidebar {
                        sidebarView
                            .frame(width: effectiveSidebarWidth)
                            .padding(.leading, AppPalette.outerPadding)
                            .padding(.vertical, AppPalette.outerPadding)

                        SplitResizeHandle(
                            onDrag: { delta in
                                if sidebarDragStart == nil { sidebarDragStart = effectiveSidebarWidth }
                                if let start = sidebarDragStart {
                                    appState.browseSidebarWidth = min(max(220, start + Double(delta)), 460)
                                }
                            },
                            onEnd: {
                                sidebarDragStart = nil
                                appState.savePreferences()
                            },
                            onDoubleClick: {
                                withAnimation(.easeOut(duration: 0.16)) { appState.browseSidebarWidth = 276 }
                                appState.savePreferences()
                            }
                        )
                        .padding(.vertical, AppPalette.outerPadding)
                    }

                    centerPane
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .padding(.leading, appState.showBrowseSidebar ? 0 : AppPalette.outerPadding)
                        .padding(.trailing, appState.showInspector ? 0 : AppPalette.outerPadding)
                        .padding(.vertical, AppPalette.outerPadding)

                    if appState.showInspector {
                        SplitResizeHandle(
                            onDrag: { delta in
                                if inspectorDragStart == nil { inspectorDragStart = effectiveInspectorWidth }
                                if let start = inspectorDragStart {
                                    appState.inspectorWidth = min(max(300, start - Double(delta)), maxInspectorW)
                                }
                            },
                            onEnd: {
                                inspectorDragStart = nil
                                appState.savePreferences()
                            },
                            onDoubleClick: {
                                withAnimation(.easeOut(duration: 0.16)) { appState.inspectorWidth = 380 }
                                appState.savePreferences()
                            }
                        )
                        .padding(.vertical, AppPalette.outerPadding)

                        TermInspectorView(appState: appState)
                            .frame(width: effectiveInspectorWidth)
                            .padding(.trailing, AppPalette.outerPadding)
                            .padding(.vertical, AppPalette.outerPadding)
                    }
                }
                .frame(width: outerGeo.size.width, height: outerGeo.size.height)
                .clipped()
            }
        }
    }

    // MARK: - Lightweight Return Capsule Bar (⌘[ / ⌘])
    private var navigationHistoryBar: some View {
        HStack(spacing: 8) {
            if let back = appState.navigationBackStack.last {
                Button {
                    appState.navigateBack()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.left")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(back.labelZh)
                            .font(AppPalette.compactFont(weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(palette.primary)
                    .padding(.horizontal, 10)
                    .frame(height: 25)
                    .background(palette.primaryTint, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.primary.opacity(0.28), lineWidth: 0.85))
                }
                .buttonStyle(.plain)
                .help("返回上一个位置 (⌘[)")
                .accessibilityIdentifier("browse.returnPill")
            }

            if !appState.navigationForwardStack.isEmpty {
                GhostActionButton("前进", icon: "arrow.right", help: "前进 (⌘])") {
                    appState.navigateForward()
                }
            }
            Spacer()
        }
    }

    // MARK: - Left Sidebar
    private var sidebarView: some View {
        GlassSurface(.thin, cornerRadius: AppPalette.radiusLG, shadowEnabled: false) {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        HStack(spacing: 2) {
                            ForEach(BrowseSubMode.allCases) { mode in
                                let selected = appState.browse.subMode == mode
                                Button {
                                    appState.browse.subMode = mode
                                    if mode == .smq, let reader = appState.activeReader, appState.browse.smqHits.isEmpty {
                                        appState.browse.reloadSMQList(reader: reader) { _ in
                                            if appState.activeTab == .browse && appState.browse.subMode == .smq {
                                                appState.syncInspectorForActiveWorkspace()
                                            }
                                        }
                                    }
                                    appState.syncInspectorForActiveWorkspace()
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
                                .accessibilityIdentifier("browse.submode.\(mode.rawValue)")
                            }
                        }
                        .padding(2)
                        .background(palette.dataSubtle.opacity(0.85), in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                                .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                        )

                        GhostActionButton(
                            icon: "sidebar.left",
                            tint: palette.primary,
                            compact: true,
                            help: "折叠左侧边栏 (⌥⌘S)"
                        ) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                appState.showBrowseSidebar.toggle()
                                appState.savePreferences()
                            }
                        }
                        .accessibilityIdentifier("toolbar.sidebarToggle")
                    }

                    if appState.browse.subMode == .smq {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.inkMuted)
                            TextField("检索 SMQ 名称/代码/成员/描述…", text: $appState.browse.smqQuery)
                                .textFieldStyle(.plain)
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkPrimary)
                                .accessibilityIdentifier("browse.smq.search")
                                .onChange(of: appState.browse.smqQuery) { _, _ in
                                    if let reader = appState.activeReader {
                                        appState.browse.reloadSMQList(reader: reader) { _ in
                                            if appState.activeTab == .browse && appState.browse.subMode == .smq {
                                                appState.syncInspectorForActiveWorkspace()
                                            }
                                        }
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
                        } else {
                            Text("\(appState.browse.smqHits.count) 项")
                                .font(AppPalette.codeFont(size: 10))
                                .foregroundStyle(palette.inkTertiary)
                        }
                    }
                }
                .padding(10)

                Divider().overlay(palette.borderSubtle)

                Group {
                    if appState.browse.subMode == .tree {
                        flatTreeListView
                    } else {
                        smqSidebarList
                    }
                }
                .background(palette.dataSurface)
                .clipShape(RoundedRectangle(cornerRadius: AppPalette.radiusLG, style: .continuous))
            }
        }
    }

    // Flat virtualized LazyVStack with ScrollViewReader, indent guides & bottom safe margin
    private var flatTreeListView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(appState.browse.flattenedRows) { row in
                        flatTreeRowView(row)
                            .id(row.id)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 6)
                .padding(.bottom, 16)
            }
            .onAppear {
                if let req = appState.browse.treeScrollRequest {
                    DispatchQueue.main.async {
                        proxy.scrollTo(req.targetID, anchor: .center)
                    }
                }
            }
            .onChange(of: appState.browse.treeScrollRequest) { _, req in
                guard let req else { return }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.22)) {
                        proxy.scrollTo(req.targetID, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func flatTreeRowView(_ row: FlattenedTreeRow) -> some View {
        switch row.kind {
        case .node(let term, let canExpand, let isExpanded, let isLoading, _, let totalCount):
            let isSelected = appState.browse.selectedTreePathKey == row.id
            let isFlashing = appState.browse.flashingTreePathKey == row.id

            HStack(spacing: 4) {
                // Subtle 1px vertical indent guide lines
                if row.depth > 0 {
                    HStack(spacing: 0) {
                        ForEach(0..<row.depth, id: \.self) { _ in
                            ZStack(alignment: .leading) {
                                Color.clear.frame(width: 12, height: 26)
                                Rectangle()
                                    .fill(palette.borderSubtle.opacity(0.7))
                                    .frame(width: 1, height: 26)
                                    .padding(.leading, 5)
                            }
                        }
                    }
                }

                if canExpand {
                    Button {
                        if let reader = appState.activeReader {
                            appState.browse.toggleExpand(pathKey: row.id, node: term, reader: reader)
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
                        .frame(width: 16, height: 20)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer().frame(width: 16)
                }

                LevelBadge(level: term.level)

                let siblingHasDuplicateZh: Bool = {
                    guard appState.language == .bilingual, row.chain.count >= 2 else { return false }
                    let parentKey = TreeNodeInstanceID.makePathKey(chain: Array(row.chain.dropLast()))
                    guard let siblings = appState.browse.childrenPages[parentKey]?.items else { return false }
                    let target = term.displayPrimary(language: .zh)
                    return siblings.filter { $0.displayPrimary(language: .zh) == target }.count > 1
                }()
                let showInlineEn = (appState.language == .bilingual && term.level == .llt && !term.en.isEmpty) || siblingHasDuplicateZh

                HStack(spacing: 4) {
                    Text(term.displayPrimary(language: appState.language))
                        .font(AppPalette.compactFont(weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? palette.primary : palette.inkPrimary)
                        .lineLimit(1)
                    if showInlineEn, !term.en.isEmpty {
                        Text(term.en)
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.inkMuted)
                            .lineLimit(1)
                    }
                }
                .help(term.singleLineName(language: appState.language))

                Spacer(minLength: 2)

                if let totalCount, canExpand {
                    Text("\(totalCount)")
                        .font(AppPalette.codeFont(size: 9.5))
                        .foregroundStyle(palette.inkTertiary)
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
            .interactiveRowStyle(selected: isSelected, cornerRadius: AppPalette.radiusSM, flash: isFlashing)
            .accessibilityIdentifier("browse.tree.row.\(row.id)")
            .onTapGesture(count: 2) {
                if let reader = appState.activeReader {
                    appState.browse.selectTreeRow(chain: row.chain, reader: reader, expandIfNeeded: true)
                    appState.inspect(term: term)
                }
            }
            .onTapGesture(count: 1) {
                if let reader = appState.activeReader {
                    appState.browse.selectTreeRow(chain: row.chain, reader: reader)
                    appState.inspect(term: term)
                }
            }
            .contextMenu {
                TermContextMenu(
                    appState: appState,
                    term: term,
                    extraPathChain: row.chain,
                    onExpandToggle: canExpand ? {
                        guard let reader = appState.activeReader else { return }
                        if isExpanded {
                            appState.browse.collapseSubtree(pathKey: row.id)
                        } else {
                            appState.browse.expandAllChildren(pathKey: row.id, node: term, reader: reader)
                        }
                    } : nil,
                    expandLabel: canExpand ? (isExpanded ? "收起此节点及全部子级" : "展开此节点") : nil
                )
            }

        case .loadMore(let parentPathKey, let parentTerm, let shown, let total):
            Button {
                if let reader = appState.activeReader {
                    appState.browse.loadChildren(pathKey: parentPathKey, of: parentTerm, offset: shown, reader: reader)
                }
            } label: {
                Text("加载更多（已显示 \(shown) / \(total)）")
                    .font(AppPalette.microFont(weight: .medium))
                    .foregroundStyle(palette.primary)
                    .padding(.leading, CGFloat(row.depth) * 12 + 22)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .interactiveRowStyle(cornerRadius: AppPalette.radiusXS)
            }
            .buttonStyle(.plain)
        }
    }

    private var smqSidebarList: some View {
        let hasQuery = !appState.browse.smqQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Group {
            if appState.browse.isLoadingSMQ && appState.browse.smqHits.isEmpty {
                SkeletonRowsPlaceholder(rowCount: 8, compact: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if appState.browse.smqHits.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text("未找到匹配 SMQ")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(appState.browse.smqHits, id: \.smq.code) { hit in
                                let smq = hit.smq
                                let selected = appState.browse.selectedSMQ?.code == smq.code
                                let flashing = appState.browse.flashingSMQCode == smq.code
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
                                            if hasQuery {
                                                SeverityBadge(severity: hit.matchSource.severity, text: hit.matchSource.labelZh)
                                            }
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
                                    .contentShape(Rectangle())
                                    .interactiveRowStyle(selected: selected, cornerRadius: AppPalette.radiusSM, flash: flashing)
                                }
                                .buttonStyle(.plain)
                                .id("smq:\(smq.code)")
                                .accessibilityIdentifier("browse.smq.row.\(smq.codeText)")
                                .contextMenu {
                                    SMQContextMenu(appState: appState, smq: smq)
                                }
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.top, 6)
                        .padding(.bottom, 16)
                    }
                    .onAppear {
                        if let req = appState.browse.smqScrollRequest {
                            DispatchQueue.main.async {
                                proxy.scrollTo(req.targetID, anchor: .center)
                            }
                        }
                    }
                    .onChange(of: appState.browse.smqScrollRequest) { _, req in
                        guard let req else { return }
                        DispatchQueue.main.async {
                            withAnimation(.easeOut(duration: 0.22)) {
                                proxy.scrollTo(req.targetID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Center Pane
    private var centerPane: some View {
        DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
            if appState.browse.subMode == .tree {
                drillDownPane
            } else if let smq = appState.browse.selectedSMQ {
                SMQDetailView(
                    appState: appState,
                    smq: smq,
                    compact: false,
                    showSidebarExpand: !appState.showBrowseSidebar,
                    onExpandSidebar: {
                        withAnimation(.easeOut(duration: 0.16)) {
                            appState.showBrowseSidebar = true
                            appState.savePreferences()
                        }
                    }
                )
            } else {
                let hasSMQQuery = !appState.browse.smqQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                VStack(spacing: 0) {
                    if !appState.showBrowseSidebar {
                        HStack {
                            GhostActionButton(icon: "sidebar.left", tint: palette.inkMuted, help: "展开左侧边栏 (⌥⌘S)") {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    appState.showBrowseSidebar = true
                                    appState.savePreferences()
                                }
                            }
                            .accessibilityIdentifier("toolbar.sidebarToggle")
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                    }
                    VStack(spacing: 10) {
                        Image(systemName: hasSMQQuery ? "magnifyingglass" : "square.stack.3d.up")
                            .font(.system(size: 30))
                            .foregroundStyle(palette.inkTertiary)
                        Text(hasSMQQuery ? "当前筛选无匹配 SMQ" : "从左侧选择一个 SMQ 查看元数据与成员表")
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkMuted)
                        if hasSMQQuery {
                            SecondaryActionButton(title: "清空筛选", compact: true) {
                                appState.browse.smqQuery = ""
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var drillDownPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Breadcrumb + [Grid | List] switcher + Pagination (left-edge fade only, sharp active leaf)
            HStack(spacing: 10) {
                if !appState.showBrowseSidebar {
                    GhostActionButton(icon: "sidebar.left", tint: palette.inkMuted, help: "展开左侧边栏 (⌥⌘S)") {
                        withAnimation(.easeOut(duration: 0.16)) {
                            appState.showBrowseSidebar = true
                            appState.savePreferences()
                        }
                    }
                    .accessibilityIdentifier("toolbar.sidebarToggle")
                }

                ScrollViewReader { crumbProxy in
                    let hasDeepCrumb = appState.browse.breadcrumb.count >= 2
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Button {
                                if let reader = appState.activeReader {
                                    appState.browse.navigateToRoot(reader: reader)
                                    appState.inspectorSelection = nil
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "house")
                                        .font(.system(size: 11))
                                    Text("全部 SOC（\(appState.browse.roots.count)）")
                                        .font(AppPalette.compactFont(weight: appState.browse.breadcrumb.isEmpty ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(appState.browse.breadcrumb.isEmpty ? palette.primary : palette.inkBody)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 3)
                                .fixedSize(horizontal: true, vertical: false)
                                .interactiveRowStyle(selected: false, cornerRadius: AppPalette.radiusXS)
                            }
                            .buttonStyle(.plain)
                            .id(appState.browse.breadcrumb.isEmpty ? "lastCrumb" : "rootCrumb")
                            .accessibilityIdentifier("browse.breadcrumb.root")

                            ForEach(Array(appState.browse.breadcrumb.enumerated()), id: \.offset) { idx, crumb in
                                let isLast = idx == appState.browse.breadcrumb.count - 1
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9))
                                    .foregroundStyle(palette.inkTertiary)
                                Button {
                                    if let reader = appState.activeReader {
                                        let subChain = Array(appState.browse.breadcrumb.prefix(idx + 1))
                                        appState.browse.selectTreeRow(chain: subChain, reader: reader)
                                        appState.browse.treeScrollRequest = ScrollRequest(targetID: TreeNodeInstanceID.makePathKey(chain: subChain), flash: true)
                                        appState.inspect(term: crumb)
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        LevelBadge(level: crumb.level)
                                        Text(crumb.displayPrimary(language: appState.language))
                                            .font(AppPalette.compactFont(weight: isLast ? .semibold : .regular))
                                            .foregroundStyle(isLast ? palette.primary : palette.inkBody)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 2)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .interactiveRowStyle(selected: false, cornerRadius: AppPalette.radiusXS)
                                }
                                .buttonStyle(.plain)
                                .id(isLast ? "lastCrumb" : "crumb-\(idx)")
                            }
                        }
                        .padding(.leading, hasDeepCrumb ? 12 : 0)
                        .padding(.trailing, 4)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .mask {
                        if hasDeepCrumb {
                            HStack(spacing: 0) {
                                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 14)
                                Color.black
                            }
                        } else {
                            Color.black
                        }
                    }
                    .onAppear {
                        DispatchQueue.main.async {
                            crumbProxy.scrollTo("lastCrumb", anchor: .trailing)
                        }
                    }
                    .onChange(of: appState.browse.breadcrumbPathKeys.last) { _, _ in
                        DispatchQueue.main.async {
                            withAnimation(.easeOut(duration: 0.16)) {
                                crumbProxy.scrollTo("lastCrumb", anchor: .trailing)
                            }
                        }
                    }
                }

                Rectangle()
                    .fill(palette.borderSubtle)
                    .frame(width: 1, height: 16)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                // [Grid | List] switcher
                HStack(spacing: 1) {
                    ForEach(BrowseGridViewMode.allCases) { mode in
                        let active = appState.browse.gridViewMode == mode
                        Button {
                            appState.browse.gridViewMode = mode
                            appState.savePreferences()
                        } label: {
                            Image(systemName: mode.iconName)
                                .font(.system(size: 11, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? palette.primary : palette.inkMuted)
                                .frame(width: 24, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous)
                                        .fill(active ? palette.rowSelected : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("\(mode.labelZh)视图")
                        .accessibilityIdentifier("browse.viewMode.\(mode.rawValue)")
                    }
                }
                .padding(2)
                .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                        .strokeBorder(palette.borderSubtle, lineWidth: 0.8)
                )

                // Pagination controls (50/page)
                if let page = appState.browse.gridPage, page.total > appState.browse.pageSize {
                    let parent = appState.browse.showingLLTSiblingsParentPT ?? appState.browse.breadcrumb.last
                    if let parent {
                        let size = appState.browse.pageSize
                        let offset = appState.browse.gridOffset
                        HStack(spacing: 4) {
                            Text("\(offset + 1)–\(min(page.total, offset + size)) / \(page.total)")
                                .font(AppPalette.codeFont(size: 11))
                                .foregroundStyle(palette.inkMuted)
                                .fixedSize(horizontal: true, vertical: false)
                            GhostActionButton(icon: "chevron.left", help: "上一页") {
                                if let reader = appState.activeReader {
                                    let preserve = appState.browse.showingLLTSiblingsParentPT != nil
                                    appState.browse.loadGridPage(
                                        parent: parent,
                                        offset: max(0, offset - size),
                                        reader: reader,
                                        preservingSiblingContext: preserve
                                    )
                                }
                            }
                            .disabled(offset <= 0)
                            GhostActionButton(icon: "chevron.right", help: "下一页") {
                                if let reader = appState.activeReader {
                                    let preserve = appState.browse.showingLLTSiblingsParentPT != nil
                                    appState.browse.loadGridPage(
                                        parent: parent,
                                        offset: offset + size,
                                        reader: reader,
                                        preservingSiblingContext: preserve
                                    )
                                }
                            }
                            .disabled(offset + size >= page.total)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(palette.dataSubtle)

            Divider().overlay(palette.borderSubtle)

            // LLT Sibling context header (eliminates dead-end empty LLT pane!)
            if let parentPT = appState.browse.showingLLTSiblingsParentPT {
                HStack(spacing: 6) {
                    LevelBadge(level: .pt)
                    Text("同父 PT 下的全部兄弟低位语（LLT）· \(parentPT.codeText) \(parentPT.displayPrimary(language: appState.language))")
                        .font(AppPalette.microFont(weight: .semibold))
                        .foregroundStyle(palette.primary)
                        .lineLimit(1)
                    Spacer()
                    Text("共 \(appState.browse.gridPage?.total ?? 0) 项")
                        .font(AppPalette.codeFont(size: 10.5))
                        .foregroundStyle(palette.inkMuted)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(palette.primaryTint.opacity(palette.isDark ? 0.4 : 0.5))
                Divider().overlay(palette.borderSubtle)
            }

            if appState.browse.isLoadingGrid && appState.browse.gridPage == nil {
                SkeletonRowsPlaceholder(rowCount: 8, compact: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if let page = appState.browse.gridPage, !page.items.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        if appState.browse.gridViewMode == .grid {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 224, maximum: 340), spacing: 10)], spacing: 10) {
                                ForEach(page.items) { term in
                                    DrillDownCardView(
                                        appState: appState,
                                        term: term,
                                        isSelected: term.id == appState.browse.selectedTreeTerm?.id || term.id == appState.browse.highlightedSiblingLLTID,
                                        childCount: appState.browse.childCountCache[term.id]
                                    )
                                    .id("center:\(term.id)")
                                }
                            }
                            .padding(14)
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(page.items) { term in
                                    DrillDownListRowView(
                                        appState: appState,
                                        term: term,
                                        isSelected: term.id == appState.browse.selectedTreeTerm?.id || term.id == appState.browse.highlightedSiblingLLTID,
                                        childCount: appState.browse.childCountCache[term.id]
                                    )
                                    .id("center:\(term.id)")
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                            .padding(.bottom, 12)
                        }
                    }
                    .onAppear {
                        if let req = appState.browse.centerScrollRequest {
                            DispatchQueue.main.async {
                                proxy.scrollTo(req.targetID, anchor: .center)
                            }
                        }
                    }
                    .onChange(of: appState.browse.centerScrollRequest) { _, req in
                        guard let req else { return }
                        DispatchQueue.main.async {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(req.targetID, anchor: .center)
                            }
                        }
                    }
                }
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
}

// MARK: - Upgraded Drill-down Card (no repetitive "点击下钻" text, child count badge, hover actions)
private struct DrillDownCardView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let term: MedDRATerm
    let isSelected: Bool
    let childCount: Int?
    @State private var hovering = false

    private var childLevelLabel: String? {
        switch term.level {
        case .soc: return "HLGT"
        case .hlgt: return "HLT"
        case .hlt: return "PT"
        case .pt: return "LLT"
        case .llt: return nil
        }
    }

    var body: some View {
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
                } else if let count = childCount, let lbl = childLevelLabel {
                    Text("\(count) \(lbl)")
                        .font(AppPalette.codeFont(size: 10, weight: .semibold))
                        .foregroundStyle(palette.inkMuted)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(palette.dataSubtle, in: Capsule())
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(term.displayPrimary(language: appState.language))
                    .font(AppPalette.bodyFont(weight: .semibold))
                    .foregroundStyle(isSelected ? palette.primary : palette.inkPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let sec = term.displaySecondary(language: appState.language) {
                    Text(sec)
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)

            HStack(spacing: 2) {
                Spacer()
                Group {
                    GhostActionButton(icon: "info.circle", help: "仅在右栏查看详情") {
                        appState.inspect(term: term)
                        appState.showInspector = true
                    }
                    GhostActionButton(icon: "doc.on.doc", help: "复制 8 位代码") {
                        appState.copyToPasteboard(term.codeText, toastMessage: "已复制代码 \(term.codeText)")
                    }
                    GhostActionButton(
                        icon: appState.isPinned(term) ? "bookmark.fill" : "bookmark",
                        tint: appState.isPinned(term) ? palette.primary : palette.inkMuted,
                        help: appState.isPinned(term) ? "取消收藏" : "收藏"
                    ) {
                        appState.togglePin(term)
                    }
                }
                .opacity(hovering || isSelected || appState.isPinned(term) ? 1.0 : 0.0)
            }
            .frame(height: 20)
        }
        .padding(11)
        .background(isSelected ? palette.rowSelected : (hovering ? palette.rowHover : palette.dataSurface), in: shape)
        .overlay(
            shape.strokeBorder(
                isSelected ? palette.primary.opacity(0.5) : (hovering ? palette.borderStrong : palette.borderSubtle),
                lineWidth: isSelected ? 1.2 : 0.85
            )
        )
        .shadow(color: hovering ? palette.shadowBase.opacity(palette.isDark ? 0.24 : 0.06) : .clear, radius: 6, y: 2)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            guard appState.activeReader != nil else { return }
            if term.level == .llt {
                appState.browse.highlightedSiblingLLTID = term.id
                appState.browse.selectedTreeTerm = term
                appState.inspect(term: term)
            } else {
                appState.navigate(to: .term(term, preferredPath: appState.browse.activePathContext), from: .browseCard)
            }
        }
        .accessibilityIdentifier("browse.card.\(term.codeText)")
        .contextMenu {
            TermContextMenu(appState: appState, term: term)
        }
    }
}

private struct DrillDownListRowView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let term: MedDRATerm
    let isSelected: Bool
    let childCount: Int?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            LevelBadge(level: term.level)
            CodeChip(code: term.code) {
                appState.copyToPasteboard(term.codeText, toastMessage: "已复制代码 \(term.codeText)")
            }
            Text(term.displayPrimary(language: appState.language))
                .font(AppPalette.bodyFont(weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? palette.primary : palette.inkPrimary)
                .lineLimit(1)
            if let sec = term.displaySecondary(language: appState.language) {
                Text(sec)
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
                    .lineLimit(1)
            }
            if !term.current {
                SeverityBadge(severity: .p1, text: "非当前")
            }
            Spacer()
            if let childCount, term.level != .llt {
                Text("\(childCount) 项")
                    .font(AppPalette.codeFont(size: 11))
                    .foregroundStyle(palette.inkMuted)
            }
            HStack(spacing: 2) {
                GhostActionButton(icon: "info.circle", help: "仅在右栏查看详情") {
                    appState.inspect(term: term)
                    appState.showInspector = true
                }
                GhostActionButton(
                    icon: appState.isPinned(term) ? "bookmark.fill" : "bookmark",
                    tint: appState.isPinned(term) ? palette.primary : palette.inkMuted
                ) {
                    appState.togglePin(term)
                }
            }
            .opacity(hovering || isSelected || appState.isPinned(term) ? 1.0 : 0.0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .interactiveRowStyle(selected: isSelected, cornerRadius: 0, baseBackground: palette.dataSurface)
        .onHover { hovering = $0 }
        .onTapGesture {
            if term.level == .llt {
                appState.browse.highlightedSiblingLLTID = term.id
                appState.browse.selectedTreeTerm = term
                appState.inspect(term: term)
            } else {
                appState.navigate(to: .term(term, preferredPath: appState.browse.activePathContext), from: .browseCard)
            }
        }
        .accessibilityIdentifier("browse.list.\(term.codeText)")
        .contextMenu {
            TermContextMenu(appState: appState, term: term)
        }
    }
}
