import MedDRACore
import SwiftUI

// MARK: - Term & SMQ Inspector (Right pane, pure opaque reading surface)
struct TermInspectorView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState

    @State private var paths: [HierarchyPath] = []
    @State private var showAllPaths: Bool = false
    @State private var childrenPage: TermPage?
    @State private var childrenOffset: Int = 0
    @State private var containingSMQs: [SMQ] = []
    @State private var narrowSMQCount: Int = 0
    @State private var broadSMQCount: Int = 0
    @State private var isLoadingStats: Bool = false
    @State private var primarySOC: PrimarySOC?

    private let pageSize = 50

    var body: some View {
        DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
            Group {
                switch appState.inspectorSelection {
                case .term(let term):
                    termDetailBody(term)
                case .smq(let code):
                    if let reader = appState.activeReader,
                       let smq = reader.smq(code: code, includeNonCurrent: appState.browse.includeNonCurrent) ?? reader.smq(code: code, includeNonCurrent: true) {
                        SMQDetailView(appState: appState, smq: smq, compact: true)
                    } else {
                        emptyPlaceholder("未找到该 SMQ 元数据")
                    }
                case nil:
                    emptyPlaceholder("选择任意术语或 SMQ\n查看层级路径、直接子级与所属 SMQ")
                }
            }
        }
        .task(id: reloadKey) {
            await loadSelectedTermDetails()
        }
    }

    private var reloadKey: String {
        switch appState.inspectorSelection {
        case .term(let t): return "term:\(t.id):\(appState.inspectorReloadToken)"
        case .smq(let c): return "smq:\(c):\(appState.inspectorReloadToken)"
        case nil: return "none"
        }
    }

    private func emptyPlaceholder(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "sidebar.right")
                .font(.system(size: 28))
                .foregroundStyle(palette.inkTertiary)
            Text(message)
                .font(AppPalette.bodyFont())
                .foregroundStyle(palette.inkMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func termDetailBody(_ term: MedDRATerm) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header block
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        LevelBadge(level: term.level, compact: false)
                        CodeChip(code: term.code) {
                            appState.copyToPasteboard(term.codeText, toastMessage: "已复制代码 \(term.codeText)")
                        }
                        if !term.current {
                            SeverityBadge(severity: .p1, text: "非当前术语", icon: "nosign")
                        }
                        Spacer()
                        GhostActionButton(
                            icon: appState.isPinned(term) ? "bookmark.fill" : "bookmark",
                            tint: appState.isPinned(term) ? palette.primary : palette.inkMuted,
                            help: appState.isPinned(term) ? "取消收藏" : "加入收藏夹"
                        ) {
                            appState.togglePin(term)
                        }
                        GhostActionButton("树中定位", icon: "arrow.up.right.square") {
                            appState.openTermInBrowse(term)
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
                            Text(soc.zh.isEmpty ? soc.en : soc.zh)
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(1)
                        }
                    } else if term.level.rawValue < TermLevel.pt.rawValue {
                        Text("高层级术语无单一官方主 SOC，请参见下方全部所属路径。")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                }

                // 4-Column Stat Strip (>= 340pt -> 4 columns; < 340pt -> clean 2x2, zero 3+1 orphan!)
                statStrip

                // Primary & Secondary Hierarchy Paths
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader("主 / 次 SOC 层级路径", count: paths.count)
                    if paths.isEmpty {
                        Text(isLoadingStats ? "正在加载路径…" : "暂无关联层级路径")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                    } else {
                        let visiblePaths = showAllPaths ? paths : Array(paths.prefix(12))
                        ForEach(Array(visiblePaths.enumerated()), id: \.offset) { _, path in
                            pathRow(path)
                        }
                        if paths.count > 12 {
                            GhostActionButton(
                                showAllPaths ? "收起多余路径" : "展开全部 \(paths.count) 条路径",
                                icon: showAllPaths ? "chevron.up" : "chevron.down"
                            ) {
                                showAllPaths.toggle()
                            }
                        }
                    }
                }

                // Direct Children (50/page paginated)
                if term.level != .llt {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            sectionHeader("直接子级术语", count: childrenPage?.total ?? 0)
                            Spacer()
                            if let page = childrenPage, page.total > pageSize {
                                paginationControls(
                                    offset: childrenOffset,
                                    total: page.total,
                                    onPrev: { loadChildrenPage(term: term, offset: max(0, childrenOffset - pageSize)) },
                                    onNext: { loadChildrenPage(term: term, offset: childrenOffset + pageSize) }
                                )
                            }
                        }
                        if let page = childrenPage, !page.items.isEmpty {
                            VStack(spacing: 0) {
                                ForEach(page.items) { child in
                                    Button {
                                        appState.inspect(term: child)
                                    } label: {
                                        HStack(spacing: 7) {
                                            LevelBadge(level: child.level)
                                            Text(child.codeText)
                                                .font(AppPalette.codeFont(size: 11.5))
                                                .foregroundStyle(palette.inkMuted)
                                                .fixedSize(horizontal: true, vertical: false)
                                            Text(child.displayPrimary(language: appState.language))
                                                .font(AppPalette.compactFont(weight: .medium))
                                                .foregroundStyle(palette.inkPrimary)
                                                .lineLimit(1)
                                            if !child.current {
                                                SeverityBadge(severity: .p1, text: "非当前")
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 10))
                                                .foregroundStyle(palette.inkTertiary)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                            .background(palette.dataSubtle.opacity(0.45), in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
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

                // Reverse-lookup Containing SMQs
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader("所属 SMQ 反查", count: containingSMQs.count)
                    if containingSMQs.isEmpty {
                        Text(isLoadingStats ? "正在反查 SMQ…" : "未归属任何活动 SMQ")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(containingSMQs) { smq in
                                Button {
                                    appState.inspect(smq: smq)
                                } label: {
                                    HStack(spacing: 7) {
                                        SMQBadge()
                                        Text(smq.codeText)
                                            .font(AppPalette.codeFont(size: 11.5))
                                            .foregroundStyle(palette.inkMuted)
                                            .fixedSize(horizontal: true, vertical: false)
                                        Text(smq.displayPrimary(language: appState.language))
                                            .font(AppPalette.compactFont(weight: .medium))
                                            .foregroundStyle(palette.inkPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        if smq.algorithm.uppercased() == "Y" {
                                            SeverityBadge(severity: .p2, text: "算法式")
                                        }
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10))
                                            .foregroundStyle(palette.inkTertiary)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 7)
                                    .background(palette.dataSubtle.opacity(0.65), in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                            .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    private var statStrip: some View {
        let items: [(String, String, Color)] = [
            ("层级路径", "\(paths.count)", palette.inkPrimary),
            ("直接子级", "\(childrenPage?.total ?? 0)", palette.inkPrimary),
            ("狭义 SMQ", "\(narrowSMQCount)", palette.primary),
            ("广义 SMQ", "\(broadSMQCount)", palette.inkBody)
        ]
        return GeometryReader { geo in
            let columns = geo.size.width >= 340 ? 4 : 2
            let gridItems = Array(repeating: GridItem(.flexible(), spacing: 8), count: columns)
            LazyVGrid(columns: gridItems, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, stat in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(stat.0)
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                            .lineLimit(1)
                        Text(isLoadingStats ? "—" : stat.1)
                            .font(.system(size: 17, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(stat.2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                    )
                }
            }
        }
        .frame(height: statStripHeight)
    }

    @State private var measuredWidth: CGFloat = 380
    private var statStripHeight: CGFloat {
        // Dynamically measured via background GeometryReader on outer container
        measuredWidth >= 340 ? 58 : 122
    }

    private func pathRow(_ path: HierarchyPath) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
        let nodes: [MedDRATerm] = [path.soc, path.hlgt, path.hlt, path.pt] + (path.llt.map { [$0] } ?? [])
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                SeverityBadge(
                    severity: path.isPrimary ? .ok : .p3,
                    text: path.isPrimary ? "主 SOC" : "次 SOC"
                )
                Spacer()
                Text("SOC \(path.soc.codeText)")
                    .font(AppPalette.codeFont(size: 10.5))
                    .foregroundStyle(palette.inkMuted)
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(nodes.enumerated()), id: \.offset) { idx, node in
                    Button {
                        appState.inspect(term: node)
                    } label: {
                        HStack(spacing: 5) {
                            if idx > 0 {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.system(size: 9))
                                    .foregroundStyle(palette.inkTertiary)
                                    .padding(.leading, CGFloat(min(idx - 1, 3)) * 8)
                            }
                            LevelBadge(level: node.level)
                            Text(node.displayPrimary(language: appState.language))
                                .font(AppPalette.compactFont(weight: idx == nodes.count - 1 ? .semibold : .regular))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(node.codeText)
                                .font(AppPalette.codeFont(size: 10.5))
                                .foregroundStyle(palette.inkMuted)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(9)
        .background(path.isPrimary ? palette.rowHover : palette.dataSubtle.opacity(0.6), in: shape)
        .overlay(shape.strokeBorder(path.isPrimary ? palette.primary.opacity(0.24) : palette.borderSubtle, lineWidth: 0.85))
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { measuredWidth = max(measuredWidth, geo.size.width + 28) }
                    .onChange(of: geo.size.width) { _, newW in measuredWidth = newW + 28 }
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

    private func paginationControls(offset: Int, total: Int, onPrev: @escaping () -> Void, onNext: @escaping () -> Void) -> some View {
        let start = total == 0 ? 0 : offset + 1
        let end = min(total, offset + pageSize)
        return HStack(spacing: 4) {
            Text("\(start)–\(end) / \(total)")
                .font(AppPalette.codeFont(size: 10.5))
                .foregroundStyle(palette.inkMuted)
            GhostActionButton(icon: "chevron.left", help: "上一页", action: onPrev)
                .disabled(offset <= 0)
            GhostActionButton(icon: "chevron.right", help: "下一页", action: onNext)
                .disabled(offset + pageSize >= total)
        }
    }

    private func loadSelectedTermDetails() async {
        guard case .term(let term) = appState.inspectorSelection, let reader = appState.activeReader else {
            return
        }
        isLoadingStats = true
        showAllPaths = false
        childrenOffset = 0
        let includeNC = appState.browse.includeNonCurrent
        let size = pageSize
        let result = await Task.detached(priority: .userInitiated) { () -> ([HierarchyPath], TermPage?, [SMQ], Int, Int, PrimarySOC?) in
            let p = reader.paths(for: term)
            let c: TermPage? = term.level == .llt ? nil : reader.children(of: term, offset: 0, limit: size, includeNonCurrent: includeNC)
            let smqs = reader.smqs(containing: term, includeNonCurrent: includeNC)
            let soc = reader.primarySOC(for: term)
            var narrow = 0
            var broad = 0
            let targetCode = term.level == .llt ? term.parentPT : term.code
            for smq in smqs {
                let n = reader.smqMembers(code: smq.code, offset: 0, limit: 1, scope: 2, includeNonCurrent: includeNC)
                let b = reader.smqMembers(code: smq.code, offset: 0, limit: 1, scope: 1, includeNonCurrent: includeNC)
                let hasNarrow = reader.smqMembers(code: smq.code, offset: 0, limit: 200, scope: 2, includeNonCurrent: includeNC).items.contains {
                    $0.termCode == term.code || $0.termCode == targetCode
                }
                if hasNarrow && n.total > 0 {
                    narrow += 1
                } else if b.total > 0 {
                    broad += 1
                } else {
                    broad += 1
                }
            }
            return (p, c, smqs, narrow, broad, soc)
        }.value

        paths = result.0
        childrenPage = result.1
        containingSMQs = result.2
        narrowSMQCount = result.3
        broadSMQCount = result.4
        primarySOC = result.5
        isLoadingStats = false
    }

    private func loadChildrenPage(term: MedDRATerm, offset: Int) {
        guard let reader = appState.activeReader else { return }
        let includeNC = appState.browse.includeNonCurrent
        let size = pageSize
        Task {
            let page = await Task.detached(priority: .userInitiated) {
                reader.children(of: term, offset: offset, limit: size, includeNonCurrent: includeNC)
            }.value
            await MainActor.run {
                childrenOffset = offset
                childrenPage = page
            }
        }
    }
}

// MARK: - Full & Compact SMQ Detail + Member Table (with explicit Category column)
struct SMQDetailView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let smq: SMQ
    var compact: Bool = false

    @State private var scopeFilter: Int? = nil
    @State private var categoryFilter: String? = nil
    @State private var memberPage: SMQMemberPage?
    @State private var offset: Int = 0
    @State private var isLoading: Bool = false

    private let pageSize = 50
    private let categories = ["A", "B", "C", "D"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Metadata Header
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    SMQBadge(text: "SMQ · L\(smq.level)")
                    CodeChip(code: smq.code) {
                        appState.copyToPasteboard(smq.codeText, toastMessage: "已复制 SMQ 代码 \(smq.codeText)")
                    }
                    SeverityBadge(
                        severity: smq.isActive ? .ok : .p1,
                        text: smq.statusLabelZh
                    )
                    if smq.algorithm.uppercased() == "Y" {
                        SeverityBadge(severity: .p2, text: smq.algorithmLabelZh, icon: "function")
                    }
                    Spacer()
                    GhostActionButton(
                        icon: appState.isPinned(smqCode: smq.code) ? "bookmark.fill" : "bookmark",
                        tint: appState.isPinned(smqCode: smq.code) ? palette.primary : palette.inkMuted,
                        help: "收藏此 SMQ"
                    ) {
                        appState.togglePin(smq)
                    }
                    if !compact {
                        // Single primary CTA in SMQ detail view
                        PrimaryActionButton(
                            title: "导出成员 CSV",
                            icon: "square.and.arrow.up",
                            compact: true
                        ) {
                            appState.exportSMQCSV(smq: smq)
                        }
                    } else {
                        SecondaryActionButton(title: "导出 CSV", icon: "square.and.arrow.up", compact: true) {
                            appState.exportSMQCSV(smq: smq)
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

                let desc = appState.language == .en ? (smq.descriptionEn.isEmpty ? smq.descriptionZh : smq.descriptionEn) : (smq.descriptionZh.isEmpty ? smq.descriptionEn : smq.descriptionZh)
                if !desc.isEmpty {
                    Text(desc)
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkBody)
                        .lineLimit(compact ? 4 : 5)
                        .textSelection(.enabled)
                }

                let note = appState.language == .en ? (smq.noteEn.isEmpty ? smq.noteZh : smq.noteEn) : (smq.noteZh.isEmpty ? smq.noteEn : smq.noteZh)
                if !note.isEmpty && !compact {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.primary)
                            .padding(.top, 2)
                        Text(note)
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                            .lineLimit(3)
                    }
                }

                let source = appState.language == .en ? (smq.sourceEn.isEmpty ? smq.sourceZh : smq.sourceEn) : (smq.sourceZh.isEmpty ? smq.sourceEn : smq.sourceZh)
                if !source.isEmpty && !compact {
                    Text("来源：\(source) · SMQ 版本：\(smq.version)")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkTertiary)
                        .lineLimit(1)
                }

                // Filter Strip
                HStack(spacing: 8) {
                    Menu {
                        Button("全部范围") { scopeFilter = nil; reload(offset: 0) }
                        Button("狭义 (Narrow)") { scopeFilter = 2; reload(offset: 0) }
                        Button("广义 (Broad)") { scopeFilter = 1; reload(offset: 0) }
                        Button("子 SMQ") { scopeFilter = 0; reload(offset: 0) }
                    } label: {
                        filterPill(label: scopeFilter == nil ? "范围：全部" : (scopeFilter == 2 ? "范围：狭义" : scopeFilter == 1 ? "范围：广义" : "范围：子 SMQ"))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    Menu {
                        Button("全部 Category") { categoryFilter = nil; reload(offset: 0) }
                        ForEach(categories, id: \.self) { cat in
                            Button("Category \(cat)") { categoryFilter = cat; reload(offset: 0) }
                        }
                    } label: {
                        filterPill(label: categoryFilter.map { "Category \($0)" } ?? "Category：全部")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    Spacer()

                    if let page = memberPage {
                        HStack(spacing: 4) {
                            Text("共 \(page.total) 项")
                                .font(AppPalette.codeFont(size: 11))
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            GhostActionButton(icon: "chevron.left", help: "上一页") {
                                reload(offset: max(0, offset - pageSize))
                            }
                            .disabled(offset <= 0)
                            Text("\(page.total == 0 ? 0 : offset + 1)–\(min(page.total, offset + pageSize))")
                                .font(AppPalette.codeFont(size: 10.5))
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            GhostActionButton(icon: "chevron.right", help: "下一页") {
                                reload(offset: offset + pageSize)
                            }
                            .disabled(offset + pageSize >= page.total)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .padding(14)

            Divider().overlay(palette.borderSubtle)

            // Member Table Header (pure opaque high-density surface)
            HStack(spacing: 8) {
                Text("层级").frame(width: 48, alignment: .leading)
                Text("8 位代码").frame(width: 78, alignment: .leading)
                Text("术语名称").frame(maxWidth: .infinity, alignment: .leading)
                Text("范围").frame(width: 54, alignment: .center)
                Text("Category").frame(width: 64, alignment: .center)
                if !compact {
                    Text("权重").frame(width: 42, alignment: .trailing)
                    Text("状态").frame(width: 48, alignment: .center)
                }
            }
            .font(AppPalette.compactFont(weight: .semibold))
            .foregroundStyle(palette.inkMuted)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(palette.dataSubtle)

            Divider().overlay(palette.borderSubtle)

            if isLoading {
                VStack {
                    Spacer()
                    ProgressView("正在加载 SMQ 成员…").controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if let items = memberPage?.items, !items.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.offset) { idx, member in
                            memberRow(member, zebra: idx % 2 == 1)
                            Divider().overlay(palette.borderSubtle)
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
        .task(id: "\(smq.code):\(appState.browse.includeNonCurrent)") {
            reload(offset: 0)
        }
    }

    private func filterPill(label: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(AppPalette.microFont(weight: .medium))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(palette.inkMuted)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
        )
    }

    private func memberRow(_ member: SMQMember, zebra: Bool) -> some View {
        Button {
            if let term = member.term {
                appState.inspect(term: term)
            } else if member.termLevel == 0, let childSMQ = appState.activeReader?.smq(code: member.termCode, includeNonCurrent: true) {
                appState.browse.selectSMQ(childSMQ, reader: appState.activeReader!)
                appState.inspect(smq: childSMQ)
            }
        } label: {
            HStack(spacing: 8) {
                Group {
                    if let term = member.term {
                        LevelBadge(level: term.level)
                    } else {
                        SMQBadge(text: "子SMQ")
                    }
                }
                .frame(width: 48, alignment: .leading)

                Text(String(member.termCode))
                    .font(AppPalette.codeFont(size: 11.5))
                    .foregroundStyle(palette.inkBody)
                    .lineLimit(1)
                    .frame(width: 78, alignment: .leading)

                VStack(alignment: .leading, spacing: 1) {
                    if let term = member.term {
                        Text(term.displayPrimary(language: appState.language))
                            .font(AppPalette.compactFont(weight: .medium))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                        if let sec = term.displaySecondary(language: appState.language) {
                            Text(sec)
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(1)
                        }
                    } else {
                        Text(appState.activeReader?.smq(code: member.termCode, includeNonCurrent: true)?.displayPrimary(language: appState.language) ?? "子 SMQ \(member.termCode)")
                            .font(AppPalette.compactFont(weight: .medium))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                SeverityBadge(
                    severity: member.scope == 2 ? .p3 : (member.scope == 1 ? .p2 : .ok),
                    text: member.scopeLabelZh
                )
                .frame(width: 54, alignment: .center)

                Text(member.categoryLabelZh)
                    .font(AppPalette.codeFont(size: 11.5, weight: .semibold))
                    .foregroundStyle(member.categoryLabelZh == "A" ? palette.primary : palette.inkPrimary)
                    .frame(width: 64, alignment: .center)

                if !compact {
                    Text("\(member.weight)")
                        .font(AppPalette.codeFont(size: 11))
                        .foregroundStyle(palette.inkMuted)
                        .frame(width: 42, alignment: .trailing)
                    Text(member.statusLabelZh)
                        .font(AppPalette.microFont())
                        .foregroundStyle(member.status == "A" ? palette.semantic(.ok).fg : palette.semantic(.p1).fg)
                        .frame(width: 48, alignment: .center)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(zebra ? palette.dataSubtle.opacity(0.45) : palette.dataSurface)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func reload(offset newOffset: Int) {
        guard let reader = appState.activeReader else { return }
        let code = smq.code
        let scope = scopeFilter
        let category = categoryFilter
        let includeNC = appState.browse.includeNonCurrent
        let size = pageSize
        isLoading = true
        Task {
            let page = await Task.detached(priority: .userInitiated) {
                reader.smqMembers(code: code, offset: newOffset, limit: size, scope: scope, category: category, includeNonCurrent: includeNC)
            }.value
            await MainActor.run {
                self.offset = newOffset
                self.memberPage = page
                self.isLoading = false
            }
        }
    }
}
