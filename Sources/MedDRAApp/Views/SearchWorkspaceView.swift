import MedDRACore
import SwiftUI

struct SearchWorkspaceView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @FocusState private var searchFocused: Bool
    @State private var dragStartWidth: Double?

    var body: some View {
        HStack(spacing: 0) {
            // Left: Search bar, shared filters, compound alert & C0-C7 opaque results
            VStack(spacing: 10) {
                searchControlsCard
                resultsReadingArea
            }
            .padding(.leading, AppPalette.outerPadding)
            .padding(.top, AppPalette.outerPadding)
            .padding(.bottom, AppPalette.outerPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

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
                }
            )
            .padding(.vertical, AppPalette.outerPadding)

            // Right: High-density Term & SMQ Inspector
            TermInspectorView(appState: appState)
                .frame(width: appState.inspectorWidth)
                .padding(.trailing, AppPalette.outerPadding)
                .padding(.top, AppPalette.outerPadding)
                .padding(.bottom, AppPalette.outerPadding)
        }
        .onChange(of: appState.focusSearchToken) { _, _ in
            searchFocused = true
        }
        .onAppear {
            if appState.search.query.isEmpty {
                searchFocused = true
            }
        }
    }

    // MARK: - Search Controls + Shared Filter Strip (always visible in BOTH modes)
    private var searchControlsCard: some View {
        GlassSurface(.thin, cornerRadius: AppPalette.radiusLG, shadowEnabled: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    // Clinical vs Advanced Boolean mode switcher
                    HStack(spacing: 2) {
                        ForEach(SearchMode.allCases) { mode in
                            let selected = appState.search.mode == mode
                            Button {
                                appState.search.mode = mode
                                appState.rerunActiveSearch()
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

                // Shared filter strip (ALWAYS visible in both Clinical & Advanced modes)
                sharedFilterStrip

                // QueryPlan modifier stripping transparency bar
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
                    .background(palette.primaryTint.opacity(palette.isDark ? 0.65 : 0.75), in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            .strokeBorder(palette.primary.opacity(0.24), lineWidth: 0.8)
                    )
                }
            }
            .padding(12)
        }
    }

    private var clinicalSearchInput: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.inkMuted)
            TextField("输入中文 / 英文术语、拼音、缩写、8 位代码或复合原话（按 / 聚焦）", text: $appState.search.query)
                .textFieldStyle(.plain)
                .font(AppPalette.bodyFont())
                .foregroundStyle(palette.inkPrimary)
                .focused($searchFocused)
                .onChange(of: appState.search.query) { _, _ in
                    appState.scheduleClinicalSearch()
                }
                .onSubmit {
                    Task { await appState.performSearchImmediate(query: appState.search.query) }
                }
            if !appState.search.query.isEmpty {
                GhostActionButton(icon: "xmark.circle.fill", tint: palette.inkMuted, help: "清空检索词") {
                    appState.search.query = ""
                    appState.search.response = nil
                    appState.search.elapsedMs = 0
                }
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 36)
        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                .strokeBorder(searchFocused ? palette.primary : palette.borderStrong, lineWidth: searchFocused ? 1.4 : 0.9)
        )
    }

    private var advancedBooleanInput: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                conditionInput(text: $appState.search.advFirstText, op: $appState.search.advFirstOp, placeholder: "条件 1（中/英文或代码）")

                Menu {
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
                .menuStyle(.borderlessButton)
                .fixedSize()

                conditionInput(text: $appState.search.advSecondText, op: $appState.search.advSecondOp, placeholder: "条件 2（留空可单条件）")

                // Single primary CTA in advanced search mode
                PrimaryActionButton(title: "执行检索", icon: "magnifyingglass") {
                    appState.runAdvancedSearch()
                }
            }
        }
    }

    private func conditionInput(text: Binding<String>, op: Binding<TextOperator>, placeholder: String) -> some View {
        HStack(spacing: 6) {
            Menu {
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
            .menuStyle(.borderlessButton)
            .fixedSize()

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

            Divider().frame(height: 16).overlay(palette.borderSubtle)

            // SOC Dropdown Filter
            Menu {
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
            .menuStyle(.borderlessButton)
            .fixedSize()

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

    // MARK: - Pure Opaque Reading Results Area (LG-01)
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
        if let response = appState.search.response {
            if response.hits.isEmpty && response.compoundAlert == nil && response.smqs.isEmpty {
                emptyResultsView(title: "未检索到匹配术语", subtitle: "可尝试拼音、缩写、英美拼写变体，或勾选「含非当前术语」。")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        // Top P0/P1 Compound AE Alert Card (LG-02: NO colored edge bar!)
                        if let alert = response.compoundAlert {
                            compoundAlertCard(alert)
                        }

                        // Grouped C0-C6 Hits
                        ForEach(groupedChannels(response.hits), id: \.channel) { group in
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: 6) {
                                    Text(group.channel.badgeZh)
                                        .font(AppPalette.compactFont(weight: .semibold))
                                        .foregroundStyle(group.channel == .c0 ? palette.primary : palette.inkPrimary)
                                    Text("\(group.hits.count)")
                                        .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                                        .foregroundStyle(palette.inkMuted)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(palette.dataSurface, in: Capsule())
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(palette.dataSubtle)

                                Divider().overlay(palette.borderSubtle)

                                ForEach(group.hits, id: \.term.id) { hit in
                                    searchHitRow(hit)
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 1)
                            )
                        }

                        // C7 Related SMQs
                        if !response.smqs.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: 6) {
                                    SMQBadge(text: "C7 关联 SMQ")
                                    Text("\(response.smqs.count)")
                                        .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                                        .foregroundStyle(palette.inkMuted)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(palette.dataSurface, in: Capsule())
                                    Spacer()
                                    Text("不可作为单一 LLT 接受编码")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkMuted)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(palette.dataSubtle)

                                Divider().overlay(palette.borderSubtle)

                                ForEach(Array(response.smqs.prefix(12))) { smq in
                                    Button {
                                        appState.inspect(smq: smq)
                                    } label: {
                                        HStack(spacing: 8) {
                                            SMQBadge()
                                            Text(smq.codeText)
                                                .font(AppPalette.codeFont(size: 11.5))
                                                .foregroundStyle(palette.inkMuted)
                                                .fixedSize(horizontal: true, vertical: false)
                                            Text(smq.displayPrimary(language: appState.language))
                                                .font(AppPalette.bodyFont(weight: .medium))
                                                .foregroundStyle(palette.inkPrimary)
                                                .lineLimit(1)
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
                                                appState.openSMQInBrowse(code: smq.code)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 1)
                            )
                        }
                    }
                    .padding(12)
                }
            }
        } else {
            emptyResultsView(
                title: "临床多维术语检索",
                subtitle: "支持 8 位代码直达、英美拼写归一、L1/L2/L3 临床口语与检验缩写、修饰语透明剥离、拼音/模糊音纠错，以及复合不良事件自动预警。"
            )
        }
    }

    private func compoundAlertCard(_ alert: CompoundAlert) -> some View {
        let p0 = palette.semantic(.p0)
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SeverityBadge(severity: .p0, text: "P0 复合不良事件警示", icon: "exclamationmark.triangle.fill")
                Text(alert.reasonZh)
                    .font(AppPalette.bodyFont(weight: .semibold))
                    .foregroundStyle(p0.fg)
                Spacer()
                Text("按 MedDRA PTC 建议核查拆分")
                    .font(AppPalette.microFont(weight: .medium))
                    .foregroundStyle(palette.inkMuted)
            }

            // Side-by-side split segment cards (up to 3 clickable candidates each)
            let cols = Array(repeating: GridItem(.flexible(), spacing: 8), count: min(max(1, alert.segments.count), 3))
            LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                ForEach(Array(alert.segments.enumerated()), id: \.offset) { idx, seg in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Text("子项 \(idx + 1)")
                                .font(AppPalette.microFont(weight: .semibold))
                                .foregroundStyle(p0.fg)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(p0.bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous))
                            Text(seg.text)
                                .font(AppPalette.bodyFont(weight: .semibold))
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
                                HStack(spacing: 5) {
                                    LevelBadge(level: cand.term.level)
                                    Button {
                                        appState.inspect(term: cand.term)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text(cand.term.codeText)
                                                .font(AppPalette.codeFont(size: 11))
                                                .foregroundStyle(palette.inkMuted)
                                            Text(cand.term.displayPrimary(language: appState.language))
                                                .font(AppPalette.compactFont(weight: .medium))
                                                .foregroundStyle(palette.inkPrimary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    Spacer(minLength: 2)
                                    GhostActionButton(
                                        icon: appState.isPinned(cand.term) ? "bookmark.fill" : "bookmark",
                                        tint: appState.isPinned(cand.term) ? palette.primary : palette.inkMuted,
                                        help: "收藏候选"
                                    ) {
                                        appState.togglePin(cand.term)
                                    }
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                    )
                }
            }
        }
        .padding(12)
        .background(p0.bg, in: shape)
        .overlay(shape.strokeBorder(p0.border, lineWidth: 1))
    }

    private func searchHitRow(_ hit: SearchHit) -> some View {
        let isSelected = appState.search.selectedTermID == hit.term.id
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    LevelBadge(level: hit.term.level)
                    CodeChip(code: hit.term.code) {
                        appState.copyToPasteboard(hit.term.codeText, toastMessage: "已复制代码 \(hit.term.codeText)")
                    }
                    Text(hit.term.displayPrimary(language: appState.language))
                        .font(AppPalette.bodyFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                    if let sec = hit.term.displaySecondary(language: appState.language) {
                        Text(sec)
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if let soc = hit.primarySOC {
                        PrimarySOCChip(soc: soc, language: appState.language)
                    }
                    Text("\(hit.score) 分")
                        .font(AppPalette.codeFont(size: 11, weight: .semibold))
                        .foregroundStyle(hit.isEligibleForExactBatchAccept ? palette.semantic(.ok).fg : palette.inkMuted)
                        .fixedSize(horizontal: true, vertical: false)
                }

                HStack(spacing: 6) {
                    SeverityBadge(
                        severity: hit.isEligibleForExactBatchAccept ? .ok : (hit.matchChannel == .c6 ? .p2 : .p3),
                        text: hit.matchLabelZh
                    )
                    Text(hit.explanationZh)
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                    if let warning = hit.clinicalWarning {
                        SeverityBadge(
                            severity: warning.type.severity,
                            text: warning.type.labelZh,
                            icon: warning.type.iconName
                        )
                    }
                    Spacer()
                }
            }

            HStack(spacing: 2) {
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
            .padding(.top, 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(isSelected ? palette.rowSelected : palette.dataSurface)
        .contentShape(Rectangle())
        .onTapGesture {
            appState.search.selectedTermID = hit.term.id
            appState.inspect(term: hit.term)
        }
    }

    @ViewBuilder
    private var advancedResultsContent: some View {
        if appState.search.advancedHits.isEmpty {
            emptyResultsView(
                title: "布尔高级搜索",
                subtitle: "支持 AND / OR / NOT 组合查询，层级多选、SOC 下拉、忽略变音符与非当前术语选项均实时生效。"
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(appState.search.advancedHits) { term in
                        let isSelected = appState.search.selectedTermID == term.id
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
                            GhostActionButton(
                                icon: appState.isPinned(term) ? "bookmark.fill" : "bookmark",
                                tint: appState.isPinned(term) ? palette.primary : palette.inkMuted
                            ) {
                                appState.togglePin(term)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(isSelected ? palette.rowSelected : palette.dataSurface)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            appState.search.selectedTermID = term.id
                            appState.inspect(term: term)
                        }
                        Divider().overlay(palette.borderSubtle)
                    }
                }
            }
        }
    }

    private func emptyResultsView(title: String, subtitle: String) -> some View {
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

            // Subtle clickable sample queries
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
            if dict[hit.matchChannel] == nil {
                order.append(hit.matchChannel)
            }
            dict[hit.matchChannel, default: []].append(hit)
        }
        return order.map { ChannelGroup(channel: $0, hits: dict[$0] ?? []) }
    }
}
