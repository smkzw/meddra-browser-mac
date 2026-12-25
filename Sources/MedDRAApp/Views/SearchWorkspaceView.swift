import MedDRACore
import SwiftUI

struct SearchWorkspaceView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @FocusState private var searchFocused: Bool
    @State private var dragStartWidth: Double?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 10) {
                searchControlsCard
                resultsReadingArea
            }
            .padding(.leading, AppPalette.outerPadding)
            .padding(.trailing, appState.showInspector ? 0 : AppPalette.outerPadding)
            .padding(.vertical, AppPalette.outerPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if appState.showInspector {
                SplitResizeHandle(
                    onDrag: { delta in
                        if dragStartWidth == nil { dragStartWidth = appState.inspectorWidth }
                        if let start = dragStartWidth {
                            appState.inspectorWidth = min(max(300, start - Double(delta)), 600)
                        }
                    },
                    onEnd: {
                        dragStartWidth = nil
                        appState.savePreferences()
                    },
                    onDoubleClick: {
                        withAnimation(.easeOut(duration: 0.16)) { appState.inspectorWidth = 380 }
                        appState.savePreferences()
                    }
                )
                .padding(.vertical, AppPalette.outerPadding)

                TermInspectorView(appState: appState)
                    .frame(width: appState.inspectorWidth)
                    .padding(.trailing, AppPalette.outerPadding)
                    .padding(.vertical, AppPalette.outerPadding)
            }
        }
        .onChange(of: appState.focusSearchToken) { _, _ in
            searchFocused = true
        }
        .onChange(of: searchFocused) { _, focused in
            appState.search.isClinicalSearchFocused = focused
        }
        .onDisappear {
            appState.search.isClinicalSearchFocused = false
        }
        .onAppear {
            if appState.search.query.isEmpty {
                searchFocused = true
            }
        }
    }

    // MARK: - Search Controls + Shared Filter Strip (soft focus ring, zero nested box clutter)
    private var searchControlsCard: some View {
        GlassSurface(.thin, cornerRadius: AppPalette.radiusLG, shadowEnabled: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    HStack(spacing: 2) {
                        ForEach(SearchMode.allCases) { mode in
                            let selected = appState.search.mode == mode
                            Button {
                                appState.switchSearchMode(to: mode)
                            } label: {
                                Text(mode.labelZh)
                                    .font(AppPalette.compactFont(weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? palette.primary : palette.inkBody)
                                    .padding(.horizontal, 10)
                                    .frame(height: 26)
                                    .background(
                                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                            .fill(selected ? palette.rowSelected : Color.clear)
                                    )
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(palette.dataSubtle.opacity(0.9), in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                            .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                    )

                    Spacer()

                    if appState.search.isSearching {
                        ProgressView().controlSize(.small)
                    } else if appState.search.elapsedMs > 0 {
                        let count = appState.search.mode == .clinical ? (appState.search.response?.hits.count ?? 0) : appState.search.advancedHits.count
                        Text("\(count) 条 · \(String(format: "%.1f", appState.search.elapsedMs)) ms")
                            .font(AppPalette.codeFont(size: 11))
                            .foregroundStyle(palette.inkMuted)
                    }
                }

                if appState.search.mode == .clinical {
                    clinicalSearchInput
                } else {
                    advancedBooleanInput
                }

                sharedFilterStrip

                if appState.search.mode == .clinical,
                   let plan = appState.search.response?.plan,
                   !plan.removedModifiers.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.primary)
                        Text("已剥离修饰语：\(plan.removedModifiers.joined(separator: "、"))")
                            .font(AppPalette.compactFont(weight: .medium))
                            .foregroundStyle(palette.inkPrimary)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10))
                            .foregroundStyle(palette.inkMuted)
                        Text("核心词：\(plan.core.isEmpty ? "（无）" : plan.core)")
                            .font(AppPalette.compactFont(weight: .semibold))
                            .foregroundStyle(palette.primary)
                        Spacer()
                        Text("原始输入仍同步参与精确匹配")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.primaryTint.opacity(palette.isDark ? 0.55 : 0.65), in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                }
            }
            .padding(12)
        }
    }

    private var clinicalSearchInput: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(searchFocused ? palette.primary : palette.inkMuted)
            TextField("输入中文 / 英文术语、拼音、缩写、8 位代码或复合原话（按 / 聚焦，↓ 选结果）", text: $appState.search.query)
                .textFieldStyle(.plain)
                .font(AppPalette.bodyFont())
                .foregroundStyle(palette.inkPrimary)
                .focused($searchFocused)
                .accessibilityIdentifier("search.input")
                .onChange(of: appState.search.query) { _, _ in
                    appState.scheduleClinicalSearch()
                }
                .onSubmit {
                    Task { await appState.performSearchImmediate(query: appState.search.query, explicitSubmit: true) }
                }
            if !appState.search.query.isEmpty {
                GhostActionButton(icon: "xmark.circle.fill", tint: palette.inkMuted, help: "清空检索词 (Esc)") {
                    appState.clearClinicalSearch()
                }
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 36)
        .background(palette.dataSurface, in: shape)
        .overlay(
            shape.strokeBorder(searchFocused ? palette.primary : palette.borderStrong, lineWidth: searchFocused ? 1 : 0.85)
        )
        .shadow(color: searchFocused ? palette.focusRing : .clear, radius: searchFocused ? 3.5 : 0)
        .animation(.easeOut(duration: 0.14), value: searchFocused)
    }

    private var advancedBooleanInput: some View {
        HStack(spacing: 8) {
            conditionInput(text: $appState.search.advFirstText, op: $appState.search.advFirstOp, placeholder: "条件 1（中/英文或代码）")

            CleanDropdownButton {
                ForEach(BooleanOperator.uiCases, id: \.self) { op in
                    Button(op.labelZh) { appState.search.advBoolOp = op }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(appState.search.advBoolOp.labelZh)
                        .font(AppPalette.compactFont(weight: .semibold))
                        .foregroundStyle(palette.primary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9))
                        .foregroundStyle(palette.primary)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(palette.primaryTint, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                        .strokeBorder(palette.primary.opacity(0.3), lineWidth: 0.85)
                )
            }
            .accessibilityIdentifier("search.advanced.boolOp")

            conditionInput(text: $appState.search.advSecondText, op: $appState.search.advSecondOp, placeholder: "条件 2（留空可单条件）")

            PrimaryActionButton(title: "执行检索", icon: "magnifyingglass") {
                appState.runAdvancedSearch()
            }
        }
    }

    private func conditionInput(text: Binding<String>, op: Binding<TextOperator>, placeholder: String) -> some View {
        HStack(spacing: 6) {
            CleanDropdownButton {
                ForEach(TextOperator.uiCases, id: \.self) { item in
                    Button(item.labelZh) { op.wrappedValue = item }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(op.wrappedValue.labelZh)
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(palette.inkBody)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8))
                        .foregroundStyle(palette.inkMuted)
                }
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous))
            }

            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkPrimary)
                .onSubmit { appState.runAdvancedSearch() }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                .strokeBorder(palette.borderStrong, lineWidth: 0.85)
        )
    }

    private var sharedFilterStrip: some View {
        HStack(spacing: 8) {
            Text("层级")
                .font(AppPalette.microFont())
                .foregroundStyle(palette.inkMuted)

            ForEach(TermLevel.allCases, id: \.self) { level in
                let active = appState.search.options.levels.contains(level)
                let lStyle = palette.levelStyle(level)
                Button {
                    if active && appState.search.options.levels.count > 1 {
                        appState.search.options.levels.remove(level)
                    } else if !active {
                        appState.search.options.levels.insert(level)
                    }
                    appState.rerunActiveSearch()
                } label: {
                    Text(level.shortCode)
                        .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                        .foregroundStyle(active ? lStyle.fg : palette.inkTertiary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background(active ? lStyle.bg : palette.dataSubtle.opacity(0.6), in: RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous)
                                .strokeBorder(active ? (lStyle.border ?? lStyle.bg.opacity(0.6)) : palette.borderSubtle, lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)
                .help("\(level.labelZh)（\(active ? "已启用" : "已隐藏")）")
            }

            Rectangle()
                .fill(palette.borderSubtle)
                .frame(width: 1, height: 16)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            CleanDropdownButton {
                Button("全部 SOC（不限系统器官）") {
                    appState.search.options.socCodes.removeAll()
                    appState.rerunActiveSearch()
                }
                Divider()
                ForEach(appState.search.socChoices) { soc in
                    let selected = appState.search.options.socCodes.contains(soc.code)
                    Button {
                        if selected {
                            appState.search.options.socCodes.remove(soc.code)
                        } else {
                            appState.search.options.socCodes.insert(soc.code)
                        }
                        appState.rerunActiveSearch()
                    } label: {
                        HStack {
                            Text("\(soc.displayPrimary(language: appState.language)) (\(soc.codeText))")
                            if selected { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                let count = appState.search.options.socCodes.count
                HStack(spacing: 4) {
                    Image(systemName: "building.columns")
                        .font(.system(size: 10))
                    Text(count == 0 ? "SOC：全部" : "SOC：已选 \(count)")
                        .font(AppPalette.microFont(weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8))
                }
                .foregroundStyle(count == 0 ? palette.inkBody : palette.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(count == 0 ? palette.dataSurface : palette.primaryTint, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                        .strokeBorder(count == 0 ? palette.borderSubtle : palette.primary.opacity(0.35), lineWidth: 0.85)
                )
            }
            .accessibilityIdentifier("search.socFilter")

            Spacer()

            Toggle(isOn: Binding(
                get: { appState.search.options.ignoreDiacritics },
                set: {
                    appState.search.options.ignoreDiacritics = $0
                    appState.rerunActiveSearch()
                }
            )) {
                Text("忽略变音符")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkBody)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)

            Toggle(isOn: Binding(
                get: { appState.search.options.includeNonCurrent },
                set: {
                    appState.search.options.includeNonCurrent = $0
                    appState.rerunActiveSearch()
                }
            )) {
                Text("含非当前术语")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkBody)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
        }
    }

    // MARK: - Single Unified Reading Surface with Pinned Borderless Group Headers
    private var resultsReadingArea: some View {
        DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
            if appState.search.mode == .clinical {
                clinicalResultsContent
            } else {
                advancedResultsContent
            }
        }
    }

    @ViewBuilder
    private var clinicalResultsContent: some View {
        if appState.search.isSearching && appState.search.response == nil {
            SkeletonRowsPlaceholder(rowCount: 8, compact: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if let response = appState.search.response {
            if response.hits.isEmpty && response.compoundAlert == nil && response.smqs.isEmpty {
                emptyResultsView(title: "未检索到匹配术语", subtitle: "可尝试拼音、缩写、英美拼写变体，或勾选「含非当前术语」。")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                            if let alert = response.compoundAlert {
                                compoundAlertCard(alert)
                                    .padding(12)
                                Divider().overlay(palette.borderSubtle)
                            }

                            ForEach(groupedChannels(response.hits), id: \.channel) { group in
                                Section {
                                    ForEach(group.hits, id: \.term.id) { hit in
                                        SearchHitRowView(
                                            appState: appState,
                                            hit: hit,
                                            query: response.rawQuery,
                                            coreQuery: response.plan.core,
                                            isSelected: appState.search.activeSelection == .hit(termID: hit.term.id)
                                        )
                                        .id("search:\(hit.term.id)")
                                        Divider().overlay(palette.borderSubtle)
                                    }
                                } header: {
                                    stickySectionHeader(
                                        title: group.channel.labelZh,
                                        count: group.hits.count,
                                        accent: group.channel == .c0 ? palette.primary : palette.inkPrimary,
                                        trailing: group.channel == .c5 ? "按二字核心词权重排序" : nil,
                                        helpText: "检索通道 \(group.channel.shortCode) · \(group.channel.labelZh)"
                                    )
                                }
                            }

                            if !response.smqs.isEmpty {
                                Section {
                                    ForEach(Array(response.smqs.prefix(12))) { smq in
                                        SearchSMQRowView(
                                            appState: appState,
                                            smq: smq,
                                            query: response.rawQuery,
                                            isSelected: appState.search.activeSelection == .smq(code: smq.code)
                                        )
                                        Divider().overlay(palette.borderSubtle)
                                    }
                                } header: {
                                    stickySectionHeader(
                                        title: "关联 SMQ",
                                        count: response.smqs.count,
                                        accent: palette.smqBadgeStyle.fg,
                                        trailing: "不可作为单一 LLT 接受编码",
                                        isSMQ: true,
                                        helpText: "检索通道 C7 · SMQ 与复合事件"
                                    )
                                }
                            }
                        }
                        .padding(.bottom, 12)
                    }
                    .onChange(of: appState.search.scrollRequest) { _, req in
                        guard let req else { return }
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo(req.targetID, anchor: .center)
                        }
                    }
                }
            }
        } else {
            emptyResultsView(
                title: "临床多维术语检索",
                subtitle: "支持 8 位代码直达、英美拼写归一、L1/L2/L3 临床口语与检验缩写、修饰语透明剥离、拼音/模糊音纠错，以及复合不良事件自动预警。"
            )
        }
    }

    private func stickySectionHeader(title: String, count: Int, accent: Color, trailing: String? = nil, isSMQ: Bool = false, helpText: String? = nil) -> some View {
        HStack(spacing: 6) {
            if isSMQ {
                SMQBadge(text: title)
            } else {
                Text(title)
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(accent)
            }
            Text("\(count)")
                .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                .foregroundStyle(palette.inkMuted)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 1)
                .background(palette.dataSurface, in: Capsule())
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(palette.dataSubtle)
        .overlay(alignment: .bottom) {
            Divider().overlay(palette.borderSubtle)
        }
        .help(helpText ?? "")
    }

    private func compoundAlertCard(_ alert: CompoundAlert) -> some View {
        let p0 = palette.semantic(.p0)
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SeverityBadge(severity: .p0, text: "复合不良事件警示", icon: "exclamationmark.triangle.fill")
                Text(alert.reasonZh)
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(p0.fg)
                Spacer()
                Text("按 MedDRA PTC 建议核查拆分")
                    .font(AppPalette.microFont(weight: .medium))
                    .foregroundStyle(palette.inkMuted)
            }

            let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: min(max(1, alert.segments.count), 3))
            LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                ForEach(Array(alert.segments.enumerated()), id: \.offset) { idx, seg in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            Text("子项 \(idx + 1)")
                                .font(AppPalette.microFont(weight: .semibold))
                                .foregroundStyle(p0.fg)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(p0.bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous))
                            Text(seg.text)
                                .font(AppPalette.compactFont(weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                            Spacer()
                        }

                        if seg.candidates.isEmpty {
                            Text("暂无候选，请手动核查检索")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                        } else {
                            ForEach(seg.candidates, id: \.term.id) { cand in
                                let isCandSelected = appState.search.activeSelection == .compoundCandidate(segmentIndex: idx, termID: cand.term.id)
                                HStack(spacing: 4) {
                                    LevelBadge(level: cand.term.level)
                                    Button {
                                        appState.search.selectCompoundCandidate(segmentIndex: idx, termID: cand.term.id)
                                        appState.inspect(term: cand.term)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 1) {
                                            HStack(spacing: 4) {
                                                Text(cand.term.codeText)
                                                    .font(AppPalette.codeFont(size: 11))
                                                    .foregroundStyle(palette.inkMuted)
                                                Text(cand.term.displayPrimary(language: appState.language))
                                                    .font(AppPalette.compactFont(weight: isCandSelected ? .semibold : .medium))
                                                    .foregroundStyle(isCandSelected ? palette.primary : palette.inkPrimary)
                                                    .lineLimit(1)
                                            }
                                            if let sec = cand.term.displaySecondary(language: appState.language) {
                                                Text(sec)
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(palette.inkMuted)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("search.compound.\(idx).\(cand.term.codeText)")

                                    GhostActionButton(
                                        icon: "arrow.up.right.square",
                                        tint: palette.inkMuted,
                                        help: "在层级树中定位"
                                    ) {
                                        appState.navigate(to: .term(cand.term), from: .locateInTree)
                                    }
                                }
                                .padding(.horizontal, 5)
                                .padding(.vertical, 3)
                                .interactiveRowStyle(selected: isCandSelected, cornerRadius: AppPalette.radiusXS)
                                .contextMenu {
                                    TermContextMenu(appState: appState, term: cand.term)
                                }
                            }
                        }
                    }
                    .padding(9)
                    .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                    )
                }
            }
        }
        .padding(11)
        .background(p0.bg, in: shape)
        .overlay(shape.strokeBorder(p0.border, lineWidth: 1))
    }

    @ViewBuilder
    private var advancedResultsContent: some View {
        if appState.search.isSearching && appState.search.advancedHits.isEmpty {
            SkeletonRowsPlaceholder(rowCount: 8, compact: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if appState.search.advancedHits.isEmpty {
            if appState.search.hasExecutedAdvancedSearch {
                emptyResultsView(
                    title: "当前条件无匹配术语",
                    subtitle: "请调整关键词、布尔关系、层级或 SOC 筛选条件后重试。",
                    showClinicalSamples: false
                )
            } else {
                emptyResultsView(
                    title: "布尔高级搜索",
                    subtitle: "支持 AND / OR / NOT 组合查询，层级多选、SOC 下拉、忽略变音符与非当前术语选项均实时生效。",
                    showClinicalSamples: false
                )
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(appState.search.advancedHits) { term in
                            let isSelected = appState.search.activeSelection == .hit(termID: term.id)
                            AdvancedHitRowView(appState: appState, term: term, isSelected: isSelected)
                                .id("search:\(term.id)")
                            Divider().overlay(palette.borderSubtle)
                        }
                    }
                    .padding(.bottom, 12)
                }
                .onChange(of: appState.search.scrollRequest) { _, req in
                    guard let req else { return }
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo(req.targetID, anchor: .center)
                    }
                }
            }
        }
    }

    private func emptyResultsView(title: String, subtitle: String, showClinicalSamples: Bool = true) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "text.magnifyingglass")
                .font(.system(size: 36))
                .foregroundStyle(palette.inkTertiary)
            Text(title)
                .font(AppPalette.sectionFont(weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Text(subtitle)
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)

            if showClinicalSamples {
                HStack(spacing: 8) {
                    ForEach(["恶心呕吐", "右侧轻度膝关节疼痛", "ALT升高", "headache"], id: \.self) { sample in
                        Button {
                            appState.search.mode = .clinical
                            appState.search.query = sample
                            Task { await appState.performSearchImmediate(query: sample) }
                        } label: {
                            Text(sample)
                                .font(AppPalette.microFont(weight: .medium))
                                .foregroundStyle(palette.primary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(palette.primaryTint, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }

    private struct ChannelGroup {
        let channel: MatchChannel
        let hits: [SearchHit]
    }

    private func groupedChannels(_ hits: [SearchHit]) -> [ChannelGroup] {
        var order: [MatchChannel] = []
        var dict: [MatchChannel: [SearchHit]] = [:]
        for hit in hits {
            if dict[hit.matchChannel] == nil { order.append(hit.matchChannel) }
            dict[hit.matchChannel, default: []].append(hit)
        }
        return order.map { ChannelGroup(channel: $0, hits: dict[$0] ?? []) }
    }
}

// MARK: - Search Hit Row (clean 2-line hierarchy, deduplicated badges, hover actions)
private struct SearchHitRowView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let hit: SearchHit
    let query: String
    let coreQuery: String
    let isSelected: Bool
    @State private var hovering = false

    private var needsExplanationLine: Bool {
        hit.isEligibleForExactBatchAccept ||
        hit.clinicalWarning != nil ||
        hit.matchChannel == .c2 ||
        hit.matchChannel == .c3 ||
        hit.matchChannel == .c4 ||
        hit.matchChannel == .c6
    }

    var body: some View {
        let sec = hit.term.displaySecondary(language: appState.language)
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    LevelBadge(level: hit.term.level)
                    CodeChip(code: hit.term.code) {
                        appState.copyToPasteboard(hit.term.codeText, toastMessage: "已复制代码 \(hit.term.codeText)")
                    }
                    HighlightedText(
                        text: hit.term.displayPrimary(language: appState.language),
                        query: query,
                        secondaryQuery: coreQuery,
                        font: .system(size: 13.5, weight: .semibold),
                        color: palette.inkPrimary
                    )
                    Spacer(minLength: 8)
                    if let soc = hit.primarySOC {
                        PrimarySOCChip(soc: soc, language: appState.language)
                    }
                    Text("\(hit.score) 分")
                        .font(AppPalette.codeFont(size: 11, weight: .semibold))
                        .foregroundStyle(hit.isEligibleForExactBatchAccept ? palette.semantic(.ok).fg : palette.inkMuted)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if sec != nil || needsExplanationLine {
                    HStack(spacing: 6) {
                        if let sec {
                            HighlightedText(
                                text: sec,
                                query: query,
                                secondaryQuery: coreQuery,
                                font: AppPalette.compactFont(),
                                color: palette.inkMuted
                            )
                        }
                        if hit.isEligibleForExactBatchAccept {
                            SeverityBadge(severity: .ok, text: "精确可接受")
                        }
                        if let warning = hit.clinicalWarning {
                            SeverityBadge(severity: warning.type.severity, text: warning.type.labelZh, icon: warning.type.iconName)
                        } else if hit.matchChannel == .c2 || hit.matchChannel == .c3 || hit.matchChannel == .c4 || hit.matchChannel == .c6 {
                            Text(hit.explanationZh)
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                }
            }

            if hovering || isSelected {
                HStack(spacing: 2) {
                    GhostActionButton(icon: "arrow.up.right.square", help: "在层级树中定位") {
                        appState.navigate(to: .term(hit.term), from: .locateInTree)
                    }
                    GhostActionButton(icon: "doc.on.doc", help: "复制 8 位代码") {
                        appState.copyToPasteboard(hit.term.codeText, toastMessage: "已复制代码 \(hit.term.codeText)")
                    }
                    GhostActionButton(
                        icon: appState.isPinned(hit.term) ? "bookmark.fill" : "bookmark",
                        tint: appState.isPinned(hit.term) ? palette.primary : palette.inkMuted,
                        help: "收藏术语"
                    ) {
                        appState.togglePin(hit.term)
                    }
                }
                .transition(.opacity)
            } else if appState.isPinned(hit.term) {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.primary)
                    .padding(.trailing, 4)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .padding(.horizontal, 14)
        .padding(.vertical, 8.5)
        .contentShape(Rectangle())
        .interactiveRowStyle(selected: isSelected, cornerRadius: 0, baseBackground: palette.dataSurface)
        .onHover { hovering = $0 }
        .onTapGesture {
            appState.search.selectHit(termID: hit.term.id)
            appState.inspect(term: hit.term)
        }
        .accessibilityIdentifier("search.hit.\(hit.term.codeText)")
        .contextMenu {
            TermContextMenu(appState: appState, term: hit.term)
        }
    }
}

private struct SearchSMQRowView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let smq: SMQ
    let query: String
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            SMQBadge()
            Text(smq.codeText)
                .font(AppPalette.codeFont(size: 11.5))
                .foregroundStyle(palette.inkMuted)
                .fixedSize(horizontal: true, vertical: false)
            HighlightedText(
                text: smq.displayPrimary(language: appState.language),
                query: query,
                font: AppPalette.bodyFont(weight: .medium),
                color: isSelected ? palette.primary : palette.inkPrimary
            )
            if let sec = smq.displaySecondary(language: appState.language) {
                Text(sec)
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
                    .lineLimit(1)
            }
            Spacer()
            if smq.algorithm.uppercased() == "Y" {
                SeverityBadge(severity: .p2, text: smq.algorithmLabelZh)
            }
            GhostActionButton("浏览成员", icon: "arrow.up.right.square") {
                appState.navigate(to: .smq(smq.code), from: .searchSMQ)
            }
            .opacity(hovering || isSelected ? 1.0 : 0.72)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .interactiveRowStyle(selected: isSelected, cornerRadius: 0, baseBackground: palette.dataSurface)
        .onHover { hovering = $0 }
        .onTapGesture {
            appState.search.selectSMQ(code: smq.code)
            appState.inspect(smq: smq)
        }
        .accessibilityIdentifier("search.smq.\(smq.codeText)")
        .contextMenu {
            SMQContextMenu(appState: appState, smq: smq)
        }
    }
}

private struct AdvancedHitRowView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let term: MedDRATerm
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            LevelBadge(level: term.level)
            CodeChip(code: term.code) {
                appState.copyToPasteboard(term.codeText, toastMessage: "已复制代码 \(term.codeText)")
            }
            Text(term.displayPrimary(language: appState.language))
                .font(AppPalette.bodyFont(weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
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
            if let soc = appState.activeReader?.primarySOC(for: term) {
                PrimarySOCChip(soc: soc, language: appState.language)
            }
            if hovering || isSelected {
                HStack(spacing: 2) {
                    GhostActionButton(icon: "arrow.up.right.square", help: "在层级树中定位") {
                        appState.navigate(to: .term(term), from: .locateInTree)
                    }
                    GhostActionButton(
                        icon: appState.isPinned(term) ? "bookmark.fill" : "bookmark",
                        tint: appState.isPinned(term) ? palette.primary : palette.inkMuted
                    ) {
                        appState.togglePin(term)
                    }
                }
                .transition(.opacity)
            } else if appState.isPinned(term) {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.primary)
                    .padding(.trailing, 4)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .padding(.horizontal, 14)
        .padding(.vertical, 8.5)
        .contentShape(Rectangle())
        .interactiveRowStyle(selected: isSelected, cornerRadius: 0, baseBackground: palette.dataSurface)
        .onHover { hovering = $0 }
        .onTapGesture {
            appState.search.selectHit(termID: term.id)
            appState.inspect(term: term)
        }
        .contextMenu {
            TermContextMenu(appState: appState, term: term)
        }
    }
}
