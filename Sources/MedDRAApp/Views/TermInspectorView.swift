import MedDRACore
import SwiftUI

private struct AggregatedSMQMembership: Identifiable, Sendable {
    var id: UInt32 { smq.code }
    let smq: SMQ
    let hasNarrow: Bool
    let hasBroad: Bool
    let hasParentLink: Bool
    let categories: [String]
}

// MARK: - Term & SMQ Inspector (Right pane, pure opaque reading surface, O(limit) path paging)
struct TermInspectorView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    var showCloseButton: Bool = false
    var onClose: (() -> Void)? = nil

    // Path paging state (true O(limit) via reader.pathsPage; zero GeometryReader inside rows!)
    @State private var pathPage: PathPage?
    @State private var pathOffset: Int = 0
    @State private var pathFilter: String = ""
    @State private var showHighLevelPaths: Bool = false
    @State private var isLoadingPaths: Bool = false
    @State private var pathFilterTask: Task<Void, Never>?

    // Direct children state
    @State private var childrenPage: TermPage?
    @State private var childrenOffset: Int = 0

    // Exact SMQ reverse-lookup summaries (no 200-item truncation)
    @State private var smqMemberships: [AggregatedSMQMembership] = []
    @State private var narrowSMQCount: Int = 0
    @State private var broadSMQCount: Int = 0
    @State private var isLoadingStats: Bool = false
    @State private var primarySOC: PrimarySOC?

    // Compact SMQ local inspector stack (never pollutes background BrowseState!)
    @State private var compactSMQStack: [UInt32] = []

    // Generation guard against stale async overwrites
    @State private var loadGeneration: UInt64 = 0

    private let pathPageSize = 20
    private let childPageSize = 50

    var body: some View {
        DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
            Group {
                if let topCompactCode = compactSMQStack.last,
                   let reader = appState.activeReader,
                   let smq = reader.smq(code: topCompactCode, includeNonCurrent: appState.browse.includeNonCurrent) ?? reader.smq(code: topCompactCode, includeNonCurrent: true) {
                    SMQDetailView(
                        appState: appState,
                        smq: smq,
                        compact: true,
                        onBack: { compactSMQStack.removeLast() },
                        onOpenChildSMQ: { childCode in
                            guard compactSMQStack.last != childCode else { return }
                            compactSMQStack.append(childCode)
                        }
                    )
                } else {
                    switch appState.inspectorSelection {
                    case .term(let term):
                        termDetailBody(term)
                    case .smq(let code):
                        if appState.activeTab == .search && appState.lookupSubTab == .smq && appState.browse.selectedSMQ?.code == code {
                            if let reader = appState.activeReader,
                               let smq = reader.smq(code: code, includeNonCurrent: appState.browse.includeNonCurrent) ?? reader.smq(code: code, includeNonCurrent: true) {
                                SMQOverviewInspectorCard(appState: appState, smq: smq, showCloseButton: showCloseButton, onClose: onClose)
                            } else {
                                emptyPlaceholder("未找到该 SMQ 元数据")
                            }
                        } else if let reader = appState.activeReader,
                                  let smq = reader.smq(code: code, includeNonCurrent: appState.browse.includeNonCurrent) ?? reader.smq(code: code, includeNonCurrent: true) {
                            SMQDetailView(
                                appState: appState,
                                smq: smq,
                                compact: true,
                                onBack: nil,
                                onOpenChildSMQ: { childCode in
                                    guard childCode != code, compactSMQStack.last != childCode else { return }
                                    compactSMQStack.append(childCode)
                                }
                            )
                        } else {
                            emptyPlaceholder("未找到该 SMQ 元数据")
                        }
                    case nil:
                        if appState.activeTab == .coding {
                            if let model = appState.coding.selectedModel, model.isCompound, model.displayLLT == nil {
                                emptyPlaceholder("复合事件无默认单码\n请单击下方拆分子项查看详情")
                            } else if appState.coding.selectedModel == nil {
                                emptyPlaceholder("当前筛选无匹配待编码记录\n请调整筛选条件或清空搜索")
                            } else {
                                emptyPlaceholder("当前行暂无可检视的 LLT 术语\n请先匹配或修改编码")
                            }
                        } else if appState.activeTab == .search &&
                            appState.lookupSubTab == .smq &&
                            appState.browse.smqHits.isEmpty &&
                            !appState.browse.smqQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            emptyPlaceholder("当前筛选无匹配 SMQ\n请调整检索词或清空筛选条件")
                        } else {
                            emptyPlaceholder("选择任意术语或 SMQ\n查看层级路径、直接子级与所属 SMQ")
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("inspector.pane")
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MedDRAVerifyExpandPaths"))) { _ in
            if case .term(let term)? = appState.inspectorSelection {
                showHighLevelPaths = true
                loadPathsPage(term: term, offset: 0, filter: pathFilter)
            }
        }
        .task(id: reloadKey) {
            compactSMQStack.removeAll()
            await loadSelectedTermDetails()
        }
    }

    private var reloadKey: String {
        let ver = appState.activeIdentity?.sourceSignature ?? "none"
        switch appState.inspectorSelection {
        case .term(let t): return "\(ver):term:\(t.id):\(appState.inspectorReloadToken):\(appState.browse.includeNonCurrent)"
        case .smq(let c): return "\(ver):smq:\(c):\(appState.inspectorReloadToken):\(appState.browse.includeNonCurrent)"
        case nil: return "\(ver):none"
        }
    }

    private func emptyPlaceholder(_ message: String) -> some View {
        VStack(spacing: 10) {
            if showCloseButton, let onClose {
                HStack {
                    Spacer()
                    GhostActionButton(icon: "xmark", help: "收起检查器 (D / ⌥⌘I)", action: onClose)
                }
                .padding(.top, 8)
                .padding(.trailing, 8)
            }
            Spacer()
            Image(systemName: "sidebar.right")
                .font(.system(size: 28))
                .foregroundStyle(palette.inkMuted)
            Text(message)
                .font(AppPalette.bodyFont())
                .foregroundStyle(palette.inkMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func termDetailBody(_ term: MedDRATerm) -> some View {
        let isHighLevel = term.level == .soc || term.level == .hlgt
        return ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header block
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        LevelBadge(level: term.level, compact: false)
                        CodeChip(code: term.code) {
                            appState.copyToPasteboard(term.codeText, toastMessage: "已复制代码 \(term.codeText)")
                        }
                        if !term.current {
                            SeverityBadge(severity: .p1, text: "非现行术语", icon: "nosign")
                        }
                        Spacer(minLength: 4)

                        // Quick multi-format copy menu (CleanDropdownButton, zero double arrow)
                        CleanDropdownButton {
                            Button("复制 8 位代码") { appState.copyToPasteboard(term.codeText) }
                            if !term.zh.isEmpty { Button("复制中文名称") { appState.copyToPasteboard(term.zh) } }
                            if !term.en.isEmpty { Button("复制英文名称") { appState.copyToPasteboard(term.en) } }
                            if !term.zh.isEmpty && !term.en.isEmpty {
                                Button("复制双语名称") { appState.copyToPasteboard("\(term.zh) / \(term.en)") }
                            }
                            if let firstPath = pathPage?.items.first {
                                Divider()
                                Button("复制首条完整 5 级路径") {
                                    appState.copyToPasteboard(firstPath.formattedBreadcrumb(language: appState.language), toastMessage: "已复制完整路径")
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 10.5))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8))
                            }
                            .foregroundStyle(palette.inkBody)
                            .padding(.horizontal, 6)
                            .frame(height: 23)
                            .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                        }
                        .help("复制代码 / 中英文 / 完整路径")

                        GhostActionButton(
                            icon: appState.isPinned(term) ? "bookmark.fill" : "bookmark",
                            tint: appState.isPinned(term) ? palette.textAccent : palette.inkMuted,
                            help: appState.isPinned(term) ? "取消收藏" : "加入收藏夹"
                        ) {
                            appState.togglePin(term)
                        }

                        GhostActionButton("树中定位", icon: "arrow.up.right.square", help: "在层级树中展开并居中高亮") {
                            let activePreferred = appState.browse.activePathContext?.chain(upTo: term.level).last?.id == term.id
                                ? appState.browse.activePathContext
                                : nil
                            appState.openTermInBrowse(term, preferredPath: activePreferred)
                        }
                        .accessibilityIdentifier("inspector.locateInTree")

                        if showCloseButton, let onClose {
                            GhostActionButton(icon: "xmark", help: "收起内嵌检查器 (D)", action: onClose)
                        }
                    }

                    Text(term.displayPrimary(language: appState.language))
                        .font(AppPalette.titleFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .textSelection(.enabled)

                    if let secondary = term.displaySecondary(language: appState.language) {
                        Text(secondary)
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkMuted)
                            .textSelection(.enabled)
                    }

                    if let soc = primarySOC {
                        HStack(spacing: 6) {
                            PrimarySOCChip(soc: soc, language: appState.language)
                            Text(appState.language == .en ? (soc.en.isEmpty ? soc.zh : soc.en) : (soc.zh.isEmpty ? soc.en : soc.zh))
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(1)
                        }
                    } else if term.level.rawValue < TermLevel.pt.rawValue {
                        Text("高层级术语无单一官方主 SOC，以下展示直接子级与按需分页的下辖路径。")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                }

                // Responsive 4-column / 2x2 Stat Strip via ViewThatFits (zero GeometryReader!)
                statStrip(for: term, scrollProxy: proxy)

                // Level-aware information architecture:
                // SOC / HLGT -> direct children FIRST, downward paths collapsed & lazily paged on demand.
                // HLT / PT / LLT -> upward primary/secondary SOC paths FIRST, then children & SMQs.
                if isHighLevel {
                    directChildrenSection(term)
                        .id("inspector.childrenSection")
                    hierarchyPathsSection(term, isHighLevel: true, scrollProxy: proxy)
                        .id("inspector.pathsSection")
                    containingSMQsSection(term)
                        .id("inspector.smqSection")
                } else {
                    hierarchyPathsSection(term, isHighLevel: false, scrollProxy: proxy)
                        .id("inspector.pathsSection")
                    if term.level != .llt {
                        directChildrenSection(term)
                    }
                    containingSMQsSection(term)
                        .id("inspector.smqSection")
                }
            }
            .padding(14)
            .padding(.bottom, 12)
        }
        .onChange(of: showHighLevelPaths) { _, expanded in
            if expanded {
                Task {
                    try? await Task.sleep(for: .milliseconds(120))
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("inspector.pathsSection", anchor: .top)
                    }
                }
            }
        }
        .onChange(of: appState.inspectorScrollRequest) { _, req in
            guard let req else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(160))
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(req.targetID, anchor: .top)
                }
            }
        }
        .onChange(of: isLoadingStats) { _, loading in
            guard !loading, let req = appState.inspectorScrollRequest, req.targetID == "inspector.smqSection" else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(80))
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(req.targetID, anchor: .top)
                }
            }
        }
        }
    }

    // MARK: - Responsive Stat Strip (ViewThatFits, ZERO GeometryReader; all 4 cards clickable!)
    private func statStrip(for term: MedDRATerm, scrollProxy: ScrollViewProxy) -> some View {
        let supportsDirectSMQ = term.level == .pt || term.level == .llt
        let pathCount = pathPage?.total ?? 0
        let childCount = childrenPage?.total ?? 0
        let pathCountText = isLoadingStats ? "—" : "\(pathCount)"
        let childCountText = term.level == .llt ? "—" : (isLoadingStats ? "—" : "\(childCount)")
        let narrowText = supportsDirectSMQ ? (isLoadingStats ? "—" : "\(narrowSMQCount)") : "—"
        let broadText = supportsDirectSMQ ? (isLoadingStats ? "—" : "\(broadSMQCount)") : "—"
        let narrowClickable = supportsDirectSMQ && !isLoadingStats && narrowSMQCount > 0
        let broadClickable = supportsDirectSMQ && !isLoadingStats && broadSMQCount > 0
        let pathsClickable = !isLoadingStats && pathCount > 0
        let childrenClickable = term.level != .llt && !isLoadingStats && childCount > 0
        let narrowColor: Color = narrowClickable ? palette.textAccent : palette.inkMuted
        let broadColor: Color = broadClickable ? palette.inkBody : palette.inkMuted
        let smqTip = narrowClickable ? "点击跳转至下方所属 SMQ 反查列表" : (supportsDirectSMQ ? "统计包含当前术语的全部活动 SMQ" : "仅 PT / LLT 直接归属 SMQ")
        let broadTip = broadClickable ? "点击跳转至下方所属 SMQ 反查列表" : (supportsDirectSMQ ? "统计包含当前术语的全部活动 SMQ" : "仅 PT / LLT 直接归属 SMQ")

        let scrollToPaths: (() -> Void)? = pathsClickable ? {
            if (term.level == .soc || term.level == .hlgt) && !showHighLevelPaths {
                showHighLevelPaths = true
                if pathPage?.items.isEmpty == true {
                    loadPathsPage(term: term, offset: 0, filter: pathFilter)
                }
            }
            withAnimation(.easeOut(duration: 0.2)) {
                scrollProxy.scrollTo("inspector.pathsSection", anchor: .top)
            }
        } : nil
        let scrollToChildren: (() -> Void)? = childrenClickable ? {
            withAnimation(.easeOut(duration: 0.2)) {
                scrollProxy.scrollTo("inspector.childrenSection", anchor: .top)
            }
        } : nil
        let scrollToSMQ: (() -> Void)? = (narrowClickable || broadClickable) ? {
            withAnimation(.easeOut(duration: 0.2)) {
                scrollProxy.scrollTo("inspector.smqSection", anchor: .top)
            }
        } : nil

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                statCell(label: "层级路径", value: pathCountText, color: palette.inkPrimary, tip: pathsClickable ? "点击定位至层级路径" : nil, onTap: scrollToPaths)
                statCell(label: "直接子级", value: childCountText, color: palette.inkPrimary, tip: term.level == .llt ? "LLT 为最底层低位语" : (childrenClickable ? "点击定位至直接子级" : nil), onTap: scrollToChildren)
                statCell(label: "狭义 SMQ", value: narrowText, color: narrowColor, tip: smqTip, onTap: narrowClickable ? scrollToSMQ : nil)
                statCell(label: "广义 SMQ", value: broadText, color: broadColor, tip: broadTip, onTap: broadClickable ? scrollToSMQ : nil)
            }
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    statCell(label: "层级路径", value: pathCountText, color: palette.inkPrimary, tip: pathsClickable ? "点击定位至层级路径" : nil, onTap: scrollToPaths)
                    statCell(label: "直接子级", value: childCountText, color: palette.inkPrimary, tip: term.level == .llt ? "LLT 为最底层低位语" : (childrenClickable ? "点击定位至直接子级" : nil), onTap: scrollToChildren)
                }
                HStack(spacing: 8) {
                    statCell(label: "狭义 SMQ", value: narrowText, color: narrowColor, tip: smqTip, onTap: narrowClickable ? scrollToSMQ : nil)
                    statCell(label: "广义 SMQ", value: broadText, color: broadColor, tip: broadTip, onTap: broadClickable ? scrollToSMQ : nil)
                }
            }
        }
    }

    private func statCell(label: String, value: String, color: Color, tip: String?, onTap: (() -> Void)? = nil) -> some View {
        let cell = VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(AppPalette.microFont())
                .foregroundStyle(palette.inkMuted)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .frame(minWidth: 74, maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                .strokeBorder(onTap != nil ? palette.primary.opacity(0.28) : palette.borderSubtle, lineWidth: 0.85)
        )
        .help(tip ?? "")

        return Group {
            if let onTap {
                Button(action: onTap) { cell }
                    .buttonStyle(.plain)
            } else {
                cell
            }
        }
    }

    // MARK: - Paginated & Filterable Hierarchy Paths (O(limit) via reader.pathsPage)
    private func hierarchyPathsSection(_ term: MedDRATerm, isHighLevel: Bool, scrollProxy: ScrollViewProxy) -> some View {
        let total = pathPage?.total ?? 0
        let items = pathPage?.items ?? []
        let collapsedHighLevel = isHighLevel && !showHighLevelPaths && pathFilter.isEmpty

        let goPrev = {
            loadPathsPage(term: term, offset: max(0, pathOffset - pathPageSize), filter: pathFilter)
            withAnimation(.easeOut(duration: 0.16)) { scrollProxy.scrollTo("inspector.pathsSection", anchor: .top) }
        }
        let goNext = {
            loadPathsPage(term: term, offset: pathOffset + pathPageSize, filter: pathFilter)
            withAnimation(.easeOut(duration: 0.16)) { scrollProxy.scrollTo("inspector.pathsSection", anchor: .top) }
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                sectionHeader(isHighLevel ? "下辖完整 PT 路径" : "主 / 次 SOC 层级路径", count: total)
                Spacer()
                if !collapsedHighLevel && total > pathPageSize {
                    paginationControls(
                        offset: pathOffset,
                        pageSize: pathPageSize,
                        total: total,
                        onPrev: goPrev,
                        onNext: goNext
                    )
                }
                if isHighLevel && total > 0 {
                    GhostActionButton(
                        showHighLevelPaths ? "收起路径" : "按页展开路径",
                        icon: showHighLevelPaths ? "chevron.up" : "chevron.down",
                        tint: palette.textAccent
                    ) {
                        withAnimation(.easeOut(duration: 0.16)) {
                            showHighLevelPaths.toggle()
                        }
                        if showHighLevelPaths && pathPage?.items.isEmpty == true {
                            loadPathsPage(term: term, offset: 0, filter: pathFilter)
                        }
                    }
                    .accessibilityIdentifier("inspector.pathExpand")
                }
            }

            if collapsedHighLevel {
                HStack(spacing: 8) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkMuted)
                    Text("共 \(total) 条下辖路径，已默认折叠以保障流畅度；点击右侧「按页展开路径」可按 20 条/页浏览与筛选。")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.dataSubtle.opacity(0.65), in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                        .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                )
            } else {
                if total > pathPageSize || !pathFilter.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.inkMuted)
                        TextField("", text: $pathFilter, prompt: Text(""))
                            .textFieldStyle(.plain)
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkPrimary)
                            .highContrastPlaceholder("在路径中筛选中英文或 8 位码…", isEmpty: pathFilter.isEmpty, font: AppPalette.microFont())
                            .accessibilityIdentifier("inspector.pathFilter")
                            .onChange(of: pathFilter) { _, newValue in
                                pathFilterTask?.cancel()
                                pathFilterTask = Task {
                                    try? await Task.sleep(for: .milliseconds(150))
                                    guard !Task.isCancelled else { return }
                                    loadPathsPage(term: term, offset: 0, filter: newValue)
                                }
                            }
                        if !pathFilter.isEmpty {
                            GhostActionButton(icon: "xmark.circle.fill", tint: palette.inkMuted) {
                                pathFilter = ""
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 25)
                    .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            .strokeBorder(palette.borderSubtle, lineWidth: 0.8)
                    )
                }

                if isLoadingPaths || (isLoadingStats && items.isEmpty) {
                    SkeletonRowsPlaceholder(rowCount: 3, compact: true)
                } else if items.isEmpty {
                    Text(pathFilter.isEmpty ? "暂无关联层级路径" : "没有匹配「\(pathFilter)」的路径")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(items.enumerated()), id: \.offset) { idx, path in
                            pathRow(path, index: pathOffset + idx, inspectedTerm: term)
                        }
                    }
                    if total > pathPageSize {
                        HStack {
                            Spacer()
                            paginationControls(
                                offset: pathOffset,
                                pageSize: pathPageSize,
                                total: total,
                                onPrev: goPrev,
                                onNext: goNext
                            )
                        }
                    }
                }
            }
        }
    }

    private func pathRow(_ path: HierarchyPath, index: Int, inspectedTerm: MedDRATerm) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
        let nodes = path.nodes()
        let isActiveBranch: Bool = {
            guard appState.activeTab == .search && appState.lookupSubTab == .tree, let active = appState.browse.activePathContext else { return false }
            if inspectedTerm.level.rawValue >= TermLevel.pt.rawValue {
                return active.chain(upTo: inspectedTerm.level).map(\.id) == path.chain(upTo: inspectedTerm.level).map(\.id)
            }
            return active.pathKey == path.pathKey
        }()

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                SeverityBadge(
                    severity: path.isPrimary ? .ok : .p3,
                    text: path.isPrimary ? "主 SOC" : "次 SOC"
                )
                if isActiveBranch {
                    SeverityBadge(severity: .p3, text: "当前所在分支", icon: "location.fill")
                }
                Spacer()
                Text("SOC \(path.soc.codeText)")
                    .font(AppPalette.codeFont(size: 10.5))
                    .foregroundStyle(palette.inkMuted)
                GhostActionButton(icon: "doc.on.doc", help: "复制整条 5 级路径") {
                    appState.copyToPasteboard(
                        path.formattedBreadcrumb(language: appState.language),
                        toastMessage: "已复制完整路径"
                    )
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(nodes.enumerated()), id: \.offset) { idx, node in
                    let isSelf = node.id == inspectedTerm.id
                    Button {
                        appState.navigate(to: .term(node, preferredPath: path), from: .inspectorPath)
                    } label: {
                        HStack(spacing: 5) {
                            if idx > 0 {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(palette.inkMuted)
                                    .padding(.leading, CGFloat(min(idx - 1, 3)) * 8)
                            }
                            if isSelf {
                                LevelBadge(level: node.level)
                            } else {
                                Text(node.level.shortCode)
                                    .font(AppPalette.codeFont(size: 9.5, weight: .semibold))
                                    .foregroundStyle(palette.inkMuted)
                                    .frame(width: 32, alignment: .leading)
                            }
                            Text(node.displayPrimary(language: appState.language))
                                .font(AppPalette.compactFont(weight: isSelf ? .semibold : .regular))
                                .foregroundStyle(isSelf ? palette.textAccentHover : palette.inkPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(node.codeText)
                                .font(AppPalette.codeFont(size: 10.5))
                                .foregroundStyle(palette.inkMuted)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2.5)
                        .contentShape(Rectangle())
                        .interactiveRowStyle(selected: isSelf, cornerRadius: AppPalette.radiusXS)
                    }
                    .buttonStyle(.plain)
                    .help(node.singleLineName(language: appState.language))
                    .accessibilityIdentifier("inspector.pathNode.\(index).\(node.level.shortCode.lowercased()).\(node.codeText)")
                    .contextMenu {
                        TermContextMenu(appState: appState, term: node, preferredPath: path)
                    }
                }
            }
        }
        .padding(9)
        .background(isActiveBranch ? palette.primaryTint.opacity(palette.isDark ? 0.45 : 0.5) : (path.isPrimary ? palette.rowHover : palette.dataSubtle.opacity(0.6)), in: shape)
        .overlay(
            shape.strokeBorder(
                isActiveBranch ? palette.primary.opacity(0.42) : (path.isPrimary ? palette.primary.opacity(0.22) : palette.borderSubtle),
                lineWidth: isActiveBranch ? 1.0 : 0.85
            )
        )
    }

    // MARK: - Direct Children (50/page paginated, clicks sync all 3 panes)
    private func directChildrenSection(_ term: MedDRATerm) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionHeader("直接子级术语", count: childrenPage?.total ?? 0)
                Spacer()
                if let page = childrenPage, page.total > childPageSize {
                    paginationControls(
                        offset: childrenOffset,
                        pageSize: childPageSize,
                        total: page.total,
                        onPrev: { loadChildrenPage(term: term, offset: max(0, childrenOffset - childPageSize)) },
                        onNext: { loadChildrenPage(term: term, offset: childrenOffset + childPageSize) }
                    )
                }
            }
            if isLoadingStats && childrenPage == nil {
                SkeletonRowsPlaceholder(rowCount: 4, compact: true)
            } else if let page = childrenPage, !page.items.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(page.items.enumerated()), id: \.element.id) { idx, child in
                        Button {
                            let extended: HierarchyPath? = {
                                if let cur = pathPage?.items.first, cur.chain(upTo: term.level).last?.id == term.id,
                                   cur.chain(upTo: child.level).last?.id == child.id {
                                    return cur
                                }
                                return nil
                            }()
                            appState.navigate(to: .term(child, preferredPath: extended), from: .inspectorChild)
                        } label: {
                            HStack(spacing: 7) {
                                LevelBadge(level: child.level)
                                Text(child.codeText)
                                    .font(AppPalette.codeFont(size: 11.5))
                                    .foregroundStyle(palette.inkMuted)
                                    .fixedSize(horizontal: true, vertical: false)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(child.displayPrimary(language: appState.language))
                                        .font(AppPalette.compactFont(weight: .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(1)
                                    if let sec = child.displaySecondary(language: appState.language) {
                                        Text(sec)
                                            .font(.system(size: 10))
                                            .foregroundStyle(palette.inkMuted)
                                            .lineLimit(1)
                                    }
                                }
                                if !child.current {
                                    SeverityBadge(severity: .p1, text: "非现行")
                                }
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(palette.inkMuted)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .interactiveRowStyle(selected: false, cornerRadius: 0)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("inspector.child.\(idx).\(child.codeText)")
                        .contextMenu {
                            TermContextMenu(appState: appState, term: child)
                        }
                        if idx < page.items.count - 1 {
                            Divider().overlay(palette.borderSubtle)
                        }
                    }
                }
                .background(palette.dataSubtle.opacity(0.42), in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                        .strokeBorder(palette.borderSubtle, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
            } else {
                Text(isLoadingStats ? "正在加载子级…" : "无可用直接子级")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
            }
        }
    }

    // MARK: - Exact Reverse-Lookup SMQs
    private func containingSMQsSection(_ term: MedDRATerm) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("所属 SMQ 反查", count: smqMemberships.count)
            if isLoadingStats && smqMemberships.isEmpty {
                SkeletonRowsPlaceholder(rowCount: 2, compact: true)
            } else if smqMemberships.isEmpty {
                Text(term.level == .pt || term.level == .llt ? "未归属任何活动 SMQ" : "高层级术语不直接归属 SMQ")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
            } else {
                VStack(spacing: 6) {
                    ForEach(smqMemberships) { item in
                        Button {
                            appState.navigate(to: .smq(item.smq.code), from: .inspectorSMQ)
                        } label: {
                            HStack(spacing: 6) {
                                SMQBadge()
                                Text(item.smq.codeText)
                                    .font(AppPalette.codeFont(size: 11.5))
                                    .foregroundStyle(palette.inkMuted)
                                    .fixedSize(horizontal: true, vertical: false)
                                Text(item.smq.displayPrimary(language: appState.language))
                                    .font(AppPalette.compactFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if item.hasNarrow {
                                    SeverityBadge(severity: .p3, text: "狭义")
                                }
                                if item.hasBroad {
                                    SeverityBadge(severity: .p2, text: "广义")
                                }
                                if !item.hasNarrow && !item.hasBroad && item.hasParentLink {
                                    SeverityBadge(severity: .ok, text: "上级")
                                }
                                if !item.categories.isEmpty {
                                    Text(item.categories.joined(separator: "/"))
                                        .font(AppPalette.codeFont(size: 10, weight: .semibold))
                                        .foregroundStyle(palette.inkMuted)
                                }
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(palette.inkMuted)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                            .interactiveRowStyle(selected: false, cornerRadius: AppPalette.radiusSM, baseBackground: palette.dataSubtle.opacity(0.65))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("inspector.smq.\(item.smq.codeText)")
                        .contextMenu {
                            SMQContextMenu(appState: appState, smq: item.smq)
                        }
                    }
                }
            }
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(AppPalette.compactFont(weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Text("\(count)")
                .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                .foregroundStyle(palette.inkMuted)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(palette.dataSubtle, in: Capsule())
        }
    }

    private func paginationControls(offset: Int, pageSize: Int, total: Int, onPrev: @escaping () -> Void, onNext: @escaping () -> Void) -> some View {
        let start = total == 0 ? 0 : offset + 1
        let end = min(total, offset + pageSize)
        return HStack(spacing: 4) {
            Text("\(start)–\(end) / \(total)")
                .font(AppPalette.codeFont(size: 10.5))
                .foregroundStyle(palette.inkMuted)
                .fixedSize(horizontal: true, vertical: false)
            GhostActionButton(icon: "chevron.left", help: "上一页", isEnabled: offset > 0, action: onPrev)
            GhostActionButton(icon: "chevron.right", help: "下一页", isEnabled: offset + pageSize < total, action: onNext)
        }
    }

    // MARK: - Async Loaders (generation + DictionaryIdentity guarded)
    private func loadSelectedTermDetails() async {
        guard case .term(let term) = appState.inspectorSelection, let reader = appState.activeReader else {
            loadGeneration &+= 1
            isLoadingStats = false
            pathPage = nil
            childrenPage = nil
            smqMemberships = []
            primarySOC = nil
            return
        }
        loadGeneration &+= 1
        let gen = loadGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        let includeNC = appState.browse.includeNonCurrent
        let isHighLevel = term.level == .soc || term.level == .hlgt
        let cSize = childPageSize
        let pSize = pathPageSize

        isLoadingStats = true
        showHighLevelPaths = false
        pathFilter = ""
        pathOffset = 0
        childrenOffset = 0

        let result = await Task.detached(priority: .userInitiated) { () -> (PathPage, TermPage?, [AggregatedSMQMembership], Int, Int, PrimarySOC?) in
            // For SOC/HLGT only fetch count cheaply (limit: 0) until user expands paths!
            let pPage = reader.pathsPage(for: term, offset: 0, limit: isHighLevel ? 0 : pSize, filter: nil)
            let cPage: TermPage? = term.level == .llt ? nil : reader.children(of: term, offset: 0, limit: cSize, includeNonCurrent: includeNC)
            let soc = reader.primarySOC(for: term)

            let rawSummaries = reader.smqMembershipSummaries(for: term, includeNonCurrent: includeNC)
            var order: [UInt32] = []
            var grouped: [UInt32: [SMQMembershipSummary]] = [:]
            for s in rawSummaries {
                if grouped[s.smq.code] == nil { order.append(s.smq.code) }
                grouped[s.smq.code, default: []].append(s)
            }
            var narrowTotal = 0
            var broadTotal = 0
            let aggregated: [AggregatedSMQMembership] = order.compactMap { code in
                guard let entries = grouped[code], let smq = entries.first?.smq else { return nil }
                let hasNarrow = entries.contains { $0.scope == 2 }
                let hasBroad = entries.contains { $0.scope == 1 }
                let hasParent = entries.contains { $0.scope == 0 }
                if hasNarrow { narrowTotal += 1 }
                if hasBroad { broadTotal += 1 }
                let cats = Array(Set(entries.map(\.category).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty })).sorted()
                return AggregatedSMQMembership(smq: smq, hasNarrow: hasNarrow, hasBroad: hasBroad, hasParentLink: hasParent, categories: cats)
            }
            return (pPage, cPage, aggregated, narrowTotal, broadTotal, soc)
        }.value

        guard loadGeneration == gen, appState.activeIdentity == expectedIdentity else { return }
        pathPage = result.0
        childrenPage = result.1
        smqMemberships = result.2
        narrowSMQCount = result.3
        broadSMQCount = result.4
        primarySOC = result.5
        isLoadingStats = false
    }

    private func loadPathsPage(term: MedDRATerm, offset: Int, filter: String) {
        guard let reader = appState.activeReader else { return }
        let expectedIdentity = DictionaryIdentity(reader: reader)
        let gen = loadGeneration
        let size = pathPageSize
        let cleanFilter = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        isLoadingPaths = true
        Task {
            let page = await Task.detached(priority: .userInitiated) {
                reader.pathsPage(for: term, offset: offset, limit: size, filter: cleanFilter.isEmpty ? nil : cleanFilter)
            }.value
            await MainActor.run {
                guard self.loadGeneration == gen, self.appState.activeIdentity == expectedIdentity else { return }
                self.pathOffset = offset
                self.pathPage = page
                self.isLoadingPaths = false
            }
        }
    }

    private func loadChildrenPage(term: MedDRATerm, offset: Int) {
        guard let reader = appState.activeReader else { return }
        let expectedIdentity = DictionaryIdentity(reader: reader)
        let gen = loadGeneration
        let includeNC = appState.browse.includeNonCurrent
        let size = childPageSize
        Task {
            let page = await Task.detached(priority: .userInitiated) {
                reader.children(of: term, offset: offset, limit: size, includeNonCurrent: includeNC)
            }.value
            await MainActor.run {
                guard self.loadGeneration == gen, self.appState.activeIdentity == expectedIdentity else { return }
                self.childrenOffset = offset
                self.childrenPage = page
            }
        }
    }
}

// MARK: - Stable Right-Pane SMQ Overview Card (prevents jarring inspector disappearance in Browse SMQ mode)
struct SMQOverviewInspectorCard: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let smq: SMQ
    var showCloseButton: Bool = false
    var onClose: (() -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    SMQBadge(text: "SMQ 速览")
                    CodeChip(code: smq.code) {
                        appState.copyToPasteboard(smq.codeText, toastMessage: "已复制 SMQ 代码 \(smq.codeText)")
                    }
                    Spacer()
                    if showCloseButton, let onClose {
                        GhostActionButton(icon: "xmark", help: "收起检查器", action: onClose)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(smq.displayPrimary(language: appState.language))
                        .font(AppPalette.sectionFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .textSelection(.enabled)
                    if let sec = smq.displaySecondary(language: appState.language) {
                        Text(sec)
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                            .textSelection(.enabled)
                    }
                }

                if let origin = appState.browse.smqOriginTerm {
                    Button {
                        appState.navigate(to: .term(origin), from: .inspectorSMQ)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.textAccentHover)
                            Text("返回来源术语：\(origin.displayPrimary(language: appState.language))")
                                .font(AppPalette.compactFont(weight: .medium))
                                .foregroundStyle(palette.textAccentHover)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(palette.primaryTint.opacity(0.65), in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                .strokeBorder(palette.primary.opacity(0.28), lineWidth: 0.85)
                        )
                    }
                    .buttonStyle(.plain)
                }

                VStack(spacing: 8) {
                    overviewRow("层级", "L\(smq.level)")
                    overviewRow("状态", smq.statusLabelZh)
                    overviewRow("判定模式", smq.algorithmLabelZh)
                    overviewRow("SMQ 版本", smq.version)
                    overviewRow("当前筛选成员", "\(appState.browse.smqMembersPage?.total ?? 0) 项")
                }
                .padding(10)
                .background(palette.dataSubtle.opacity(0.75), in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                        .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                )

                Text("单击 PT/LLT 成员在右栏查看路径与反查，双击在层级树中精准定位；单击子 SMQ 会下钻至该子级。")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
    }

    private func overviewRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(AppPalette.microFont())
                .foregroundStyle(palette.inkMuted)
            Spacer()
            Text(value)
                .font(AppPalette.codeFont(size: 11.5, weight: .medium))
                .foregroundStyle(palette.inkPrimary)
        }
    }
}

// MARK: - Full & Compact SMQ Detail + Member Table (Center reads BrowseState single source!)
struct SMQDetailView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let smq: SMQ
    var compact: Bool = false
    var showSidebarExpand: Bool = false
    var onExpandSidebar: (() -> Void)? = nil
    var onBack: (() -> Void)? = nil
    var onOpenChildSMQ: ((UInt32) -> Void)? = nil

    // Local state ONLY used in compact (Search inspector) mode so BrowseState is never polluted.
    @State private var localScopeFilter: Int? = nil
    @State private var localCategoryFilter: String? = nil
    @State private var localMemberPage: SMQMemberPage?
    @State private var localOffset: Int = 0
    @State private var localIsLoading: Bool = false
    @State private var localSelectedMemberKey: String? = nil

    @State private var expandDescription: Bool = false
    @State private var expandNote: Bool = false

    private let pageSize = 50
    private let categories = ["A", "B", "C", "D"]

    private var activeScopeFilter: Int? { compact ? localScopeFilter : appState.browse.smqScopeFilter }
    private var activeCategoryFilter: String? { compact ? localCategoryFilter : appState.browse.smqCategoryFilter }
    private var activeMemberPage: SMQMemberPage? { compact ? localMemberPage : appState.browse.smqMembersPage }
    private var activeOffset: Int { compact ? localOffset : appState.browse.smqMembersOffset }
    private var activeIsLoading: Bool { compact ? localIsLoading : appState.browse.isLoadingSMQMembers }
    private var activeSelectedKey: String? { compact ? localSelectedMemberKey : appState.browse.selectedSMQMemberKey }

    var body: some View {
        GeometryReader { geo in
            let availW = geo.size.width
            let showFullCols = !compact && availW >= 560

            VStack(alignment: .leading, spacing: 0) {
                // Metadata Header
                VStack(alignment: .leading, spacing: 10) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 6) {
                            if showSidebarExpand, let onExpandSidebar {
                                GhostActionButton(icon: "sidebar.left", tint: palette.inkMuted, help: "展开左侧边栏 (⌥⌘S)", action: onExpandSidebar)
                                    .accessibilityIdentifier("toolbar.sidebarToggle")
                            }
                            if let onBack {
                                GhostActionButton("返回", icon: "chevron.left", tint: palette.textAccent, action: onBack)
                            }
                            SMQBadge(text: "SMQ \(smq.level) 级")
                            CodeChip(code: smq.code) {
                                appState.copyToPasteboard(smq.codeText, toastMessage: "已复制 SMQ 代码 \(smq.codeText)")
                            }
                            SeverityBadge(severity: smq.isActive ? .ok : .p1, text: smq.statusLabelZh)
                            if smq.algorithm.uppercased() == "Y" {
                                SeverityBadge(severity: .p2, text: smq.algorithmLabelZh, icon: "function")
                            }
                            Spacer(minLength: 4)
                            smqHeaderActions
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                if showSidebarExpand, let onExpandSidebar {
                                    GhostActionButton(icon: "sidebar.left", tint: palette.inkMuted, help: "展开左侧边栏 (⌥⌘S)", action: onExpandSidebar)
                                        .accessibilityIdentifier("toolbar.sidebarToggle")
                                }
                                if let onBack {
                                    GhostActionButton("返回", icon: "chevron.left", tint: palette.textAccent, action: onBack)
                                }
                                SMQBadge(text: "SMQ \(smq.level) 级")
                                CodeChip(code: smq.code) {
                                    appState.copyToPasteboard(smq.codeText, toastMessage: "已复制 SMQ 代码 \(smq.codeText)")
                                }
                                SeverityBadge(severity: smq.isActive ? .ok : .p1, text: smq.statusLabelZh)
                                if smq.algorithm.uppercased() == "Y" {
                                    SeverityBadge(severity: .p2, text: smq.algorithmLabelZh, icon: "function")
                                }
                                Spacer(minLength: 0)
                            }
                            HStack(spacing: 6) {
                                Spacer(minLength: 0)
                                smqHeaderActions
                            }
                        }
                    }

                    Text(smq.displayPrimary(language: appState.language))
                        .font(compact ? AppPalette.sectionFont(weight: .semibold) : AppPalette.titleFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .textSelection(.enabled)

                    if let sec = smq.displaySecondary(language: appState.language) {
                        Text(sec)
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkMuted)
                            .textSelection(.enabled)
                    }

                    let desc = appState.language == .en
                        ? (smq.descriptionEn.isEmpty ? smq.descriptionZh : smq.descriptionEn)
                        : (smq.descriptionZh.isEmpty ? smq.descriptionEn : smq.descriptionZh)
                    if !desc.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(desc)
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkBody)
                                .lineLimit(expandDescription ? nil : (compact ? 3 : 4))
                                .textSelection(.enabled)
                            if desc.count > 120 {
                                GhostActionButton(expandDescription ? "收起描述" : "展开全文", tint: palette.textAccent) {
                                    withAnimation(.easeOut(duration: 0.14)) { expandDescription.toggle() }
                                }
                            }
                        }
                    }

                    let note = appState.language == .en
                        ? (smq.noteEn.isEmpty ? smq.noteZh : smq.noteEn)
                        : (smq.noteZh.isEmpty ? smq.noteEn : smq.noteZh)
                    if !note.isEmpty && !compact {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.textAccent)
                                    .padding(.top, 2)
                                Text(note)
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                                    .lineLimit(expandNote ? nil : 2)
                                    .textSelection(.enabled)
                            }
                            if note.count > 110 {
                                GhostActionButton(expandNote ? "收起备注" : "展开备注", tint: palette.textAccent) {
                                    withAnimation(.easeOut(duration: 0.14)) { expandNote.toggle() }
                                }
                                .padding(.leading, 17)
                            }
                        }
                    }

                    let source = appState.language == .en
                        ? (smq.sourceEn.isEmpty ? smq.sourceZh : smq.sourceEn)
                        : (smq.sourceZh.isEmpty ? smq.sourceEn : smq.sourceZh)
                    if !source.isEmpty && !compact {
                        Text("来源：\(source) · SMQ 版本：\(smq.version)")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                            .lineLimit(1)
                    }

                    // Responsive filter & pagination strip (never widens window past 1080pt!)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            smqFilterMenus
                            Spacer(minLength: 6)
                            smqPaginationStrip
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                smqFilterMenus
                                Spacer(minLength: 0)
                            }
                            HStack(spacing: 6) {
                                Spacer(minLength: 0)
                                smqPaginationStrip
                            }
                        }
                    }
                }
                .padding(14)

                Divider().overlay(palette.borderSubtle)

                // Member Table Header (responsive column policy: guarantees >=160pt term name)
                HStack(spacing: 8) {
                    Text("层级")
                        .lineLimit(1)
                        .frame(width: showFullCols ? 54 : 50, alignment: .leading)
                    Text("8 位代码")
                        .lineLimit(1)
                        .frame(width: showFullCols ? 74 : 72, alignment: .leading)
                    Text("术语名称")
                        .lineLimit(1)
                        .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
                    Text("范围")
                        .lineLimit(1)
                        .frame(width: showFullCols ? 50 : 48, alignment: .center)
                    if showFullCols {
                        Text("类别")
                            .lineLimit(1)
                            .frame(width: 42, alignment: .center)
                            .help("官方 SMQ 成员类别标识（如 A、B、C 等）")
                        Text("权重")
                            .lineLimit(1)
                            .frame(width: 40, alignment: .trailing)
                            .help("算法型 SMQ 的权重分值（按官方定义）")
                        Text("状态")
                            .lineLimit(1)
                            .frame(width: 44, alignment: .center)
                    }
                }
                .font(AppPalette.compactFont(weight: .semibold))
                .foregroundStyle(palette.inkMuted)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(palette.dataSubtle)

                Divider().overlay(palette.borderSubtle)

                if activeIsLoading {
                    SkeletonRowsPlaceholder(rowCount: compact ? 5 : 9, compact: compact)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else if let items = activeMemberPage?.items, !items.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.offset) { idx, member in
                                    let key = "\(member.termLevel):\(member.termCode):\(member.scope):\(member.category)"
                                    memberRow(member, key: key, zebra: idx % 2 == 1, showFullCols: showFullCols)
                                        .id(key)
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                            .padding(.bottom, 12)
                        }
                        .onChange(of: activeSelectedKey) { _, newKey in
                            if let newKey {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    proxy.scrollTo(newKey, anchor: .center)
                                }
                            }
                        }
                    }
                } else {
                    VStack(spacing: 6) {
                        Spacer()
                        Text("当前筛选条件下无 SMQ 成员")
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkMuted)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .task(id: "\(smq.code):\(compact):\(appState.browse.includeNonCurrent)") {
            expandDescription = false
            expandNote = false
            if compact {
                localScopeFilter = nil
                localCategoryFilter = nil
                localSelectedMemberKey = nil
                loadLocalPage(offset: 0)
            }
        }
    }

    @ViewBuilder
    private var smqHeaderActions: some View {
        GhostActionButton(
            icon: appState.isPinned(smqCode: smq.code) ? "bookmark.fill" : "bookmark",
            tint: appState.isPinned(smqCode: smq.code) ? palette.textAccent : palette.inkMuted,
            help: "收藏此 SMQ"
        ) {
            appState.togglePin(smq)
        }
        if compact {
            GhostActionButton("在 SMQ 视图打开", icon: "arrow.up.right.square") {
                appState.navigate(to: .smq(smq.code), from: .inspectorSMQ)
            }
        } else {
            PrimaryActionButton(title: "导出全部成员 CSV", icon: "square.and.arrow.up", compact: true) {
                appState.exportSMQCSV(smq: smq)
            }
            .help("导出当前 SMQ 全部成员 CSV（不受上方范围/类别筛选限制）")
        }
    }

    @ViewBuilder
    private var smqFilterMenus: some View {
        CleanDropdownButton {
            Button("全部范围") { setScope(nil) }
            Button("狭义范围") { setScope(2) }
            Button("广义范围") { setScope(1) }
            Button("子 SMQ") { setScope(0) }
        } label: {
            filterPill(label: activeScopeFilter == nil ? "范围：全部" : (activeScopeFilter == 2 ? "范围：狭义" : activeScopeFilter == 1 ? "范围：广义" : "范围：子 SMQ"))
        }
        .accessibilityIdentifier(compact ? "inspector.smq.scopeMenu" : "browse.smq.scopeMenu")

        CleanDropdownButton {
            Button("全部类别") { setCategory(nil) }
            ForEach(categories, id: \.self) { cat in
                Button("类别 \(cat)") { setCategory(cat) }
            }
        } label: {
            filterPill(label: activeCategoryFilter.map { "类别：\($0)" } ?? "类别：全部")
        }
        .accessibilityIdentifier(compact ? "inspector.smq.categoryMenu" : "browse.smq.categoryMenu")
    }

    @ViewBuilder
    private var smqPaginationStrip: some View {
        if let page = activeMemberPage {
            HStack(spacing: 4) {
                Text("共 \(page.total) 项")
                    .font(AppPalette.codeFont(size: 11))
                    .foregroundStyle(palette.inkMuted)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                GhostActionButton(icon: "chevron.left", help: "上一页", isEnabled: activeOffset > 0) {
                    loadPage(offset: max(0, activeOffset - pageSize))
                }
                Text("\(page.total == 0 ? 0 : activeOffset + 1)–\(min(page.total, activeOffset + pageSize))")
                    .font(AppPalette.codeFont(size: 10.5))
                    .foregroundStyle(palette.inkMuted)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                GhostActionButton(icon: "chevron.right", help: "下一页", isEnabled: activeOffset + pageSize < page.total) {
                    loadPage(offset: activeOffset + pageSize)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func filterPill(label: String) -> some View {
        ToolbarDropdownLabel(title: label)
    }

    private func memberRow(_ member: SMQMember, key: String, zebra: Bool, showFullCols: Bool) -> some View {
        let isSelected = activeSelectedKey == key
        let baseBg = zebra ? palette.dataSubtle.opacity(0.45) : palette.dataSurface
        let isSubSMQ = member.term == nil && member.termLevel == 0
        let catDisplay = isSubSMQ ? "—" : member.categoryLabelZh
        let weightDisplay = isSubSMQ ? "—" : "\(member.weight)"

        return HStack(spacing: 8) {
            Group {
                if let term = member.term {
                    LevelBadge(level: term.level)
                } else {
                    SMQBadge(text: "子SMQ")
                }
            }
            .frame(width: showFullCols ? 54 : 50, alignment: .leading)

            Text(String(member.termCode))
                .font(AppPalette.codeFont(size: 11.5))
                .foregroundStyle(palette.inkBody)
                .lineLimit(1)
                .frame(width: showFullCols ? 74 : 72, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                if let term = member.term {
                    Text(term.displayPrimary(language: appState.language))
                        .font(AppPalette.compactFont(weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? palette.textAccentHover : palette.inkPrimary)
                        .lineLimit(1)
                    if let sec = term.displaySecondary(language: appState.language) {
                        Text(sec)
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.inkMuted)
                            .lineLimit(1)
                    }
                } else {
                    let subName = appState.activeReader?.smq(code: member.termCode, includeNonCurrent: true)?.displayPrimary(language: appState.language) ?? "子 SMQ \(String(member.termCode))"
                    Text(subName)
                        .font(AppPalette.compactFont(weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? palette.textAccentHover : palette.inkPrimary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

            SeverityBadge(
                severity: member.scope == 2 ? .p3 : (member.scope == 1 ? .p2 : .ok),
                text: member.scopeLabelZh
            )
            .frame(width: showFullCols ? 50 : 48, alignment: .center)

            if showFullCols {
                Text(catDisplay)
                    .font(AppPalette.codeFont(size: 11.5, weight: .semibold))
                    .foregroundStyle(catDisplay == "A" ? palette.textAccent : (isSubSMQ ? palette.inkMuted : palette.inkPrimary))
                    .frame(width: 42, alignment: .center)
                Text(weightDisplay)
                    .font(AppPalette.codeFont(size: 11))
                    .foregroundStyle(isSubSMQ ? palette.inkMuted : palette.inkMuted)
                    .frame(width: 40, alignment: .trailing)
                Text(member.statusLabelZh)
                    .font(AppPalette.microFont())
                    .foregroundStyle(member.status == "A" ? palette.semantic(.ok).fg : palette.semantic(.p1).fg)
                    .frame(width: 44, alignment: .center)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .interactiveRowStyle(selected: isSelected, cornerRadius: 0, baseBackground: baseBg)
        .help(isSubSMQ ? "单击下钻至子 SMQ · 状态：\(member.statusLabelZh)" : (!showFullCols ? "类别：\(catDisplay) · 权重：\(weightDisplay) · 状态：\(member.statusLabelZh)" : "双击术语在层级树中精准定位"))
        .onTapGesture(count: 2) {
            if let term = member.term {
                appState.navigate(to: .term(term), from: .smqMember)
            }
        }
        .onTapGesture(count: 1) {
            if compact {
                localSelectedMemberKey = key
            } else {
                appState.browse.selectedSMQMemberKey = key
            }
            if let term = member.term {
                appState.inspect(term: term)
                appState.showInspector = true
            } else if member.termLevel == 0 {
                if compact, let onOpenChildSMQ {
                    onOpenChildSMQ(member.termCode)
                } else {
                    appState.navigate(to: .smq(member.termCode), from: .smqMember)
                }
            }
        }
        .accessibilityIdentifier("smq.member.\(member.termCode)")
        .contextMenu {
            if let term = member.term {
                TermContextMenu(appState: appState, term: term)
            } else if let childSMQ = appState.activeReader?.smq(code: member.termCode, includeNonCurrent: true) {
                SMQContextMenu(appState: appState, smq: childSMQ)
            }
        }
    }

    private func setScope(_ value: Int?) {
        if compact {
            localScopeFilter = value
            loadLocalPage(offset: 0)
        } else if let reader = appState.activeReader {
            appState.browse.smqScopeFilter = value
            appState.browse.loadSMQMembers(code: smq.code, offset: 0, reader: reader)
        }
    }

    private func setCategory(_ value: String?) {
        if compact {
            localCategoryFilter = value
            loadLocalPage(offset: 0)
        } else if let reader = appState.activeReader {
            appState.browse.smqCategoryFilter = value
            appState.browse.loadSMQMembers(code: smq.code, offset: 0, reader: reader)
        }
    }

    private func loadPage(offset: Int) {
        if compact {
            loadLocalPage(offset: offset)
        } else if let reader = appState.activeReader {
            appState.browse.loadSMQMembers(code: smq.code, offset: offset, reader: reader)
        }
    }

    private func loadLocalPage(offset newOffset: Int) {
        guard let reader = appState.activeReader else { return }
        let code = smq.code
        let scope = localScopeFilter
        let category = localCategoryFilter
        let includeNC = appState.browse.includeNonCurrent
        let size = pageSize
        localIsLoading = true
        Task {
            let page = await Task.detached(priority: .userInitiated) {
                reader.smqMembers(code: code, offset: newOffset, limit: size, scope: scope, category: category, includeNonCurrent: includeNC)
            }.value
            await MainActor.run {
                self.localOffset = newOffset
                self.localMemberPage = page
                self.localIsLoading = false
            }
        }
    }
}
