import MedDRACore
import SwiftUI

struct CodingWorkspaceView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState

    var body: some View {
        Group {
            if let snapshot = appState.coding.snapshot {
                activeSessionView(snapshot)
            } else {
                emptyDropZoneView
            }
        }
        .padding(AppPalette.outerPadding)
        .sheet(isPresented: $appState.coding.showColumnMapper) {
            ColumnMapperSheet(appState: appState)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
        }
        .sheet(item: $appState.coding.recodeTarget) { target in
            RecodeSheet(appState: appState, item: target)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
        }
        .sheet(isPresented: $appState.coding.showBatchAcceptSheet) {
            batchAcceptConfirmSheet
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
        }
        .sheet(isPresented: Binding(
            get: { appState.coding.draftMismatch != nil },
            set: { if !$0 { appState.coding.draftMismatch = nil } }
        )) {
            if let pair = appState.coding.draftMismatch {
                DraftMismatchSheet(appState: appState, mismatch: pair.mismatch, isVersionMismatch: pair.isVersionMismatch)
                    .environment(\.palette, palette)
                    .preferredColorScheme(appState.preferredColorScheme)
            }
        }
    }

    // MARK: - Empty Drop Zone (Single Primary CTA)
    private var emptyDropZoneView: some View {
        VStack {
            Spacer()
            GlassSurface(.card, cornerRadius: AppPalette.radiusLG, shadowEnabled: true) {
                VStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: AppPalette.radiusLG, style: .continuous)
                            .fill(palette.primaryTint)
                            .frame(width: 60, height: 60)
                        Image(systemName: "tablecells.badge.ellipsis")
                            .font(.system(size: 26, weight: .medium))
                            .foregroundStyle(palette.primary)
                    }

                    VStack(spacing: 6) {
                        Text("Data Listing 批量编码审阅工作台")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("拖入或选择 .xlsx / .xlsm / .csv / .tsv 文件，或恢复受控 .meddra-draft.json 草稿包")
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkMuted)
                    }

                    HStack(spacing: 10) {
                        SeverityBadge(severity: .ok, text: "隐私列自动屏蔽", icon: "lock.shield.fill")
                        SeverityBadge(severity: .p3, text: "双 CSV 分离导出", icon: "square.and.arrow.up")
                        SeverityBadge(severity: .p2, text: "人工审阅必确认", icon: "person.badge.shield.checkmark.fill")
                    }

                    if appState.coding.isImporting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在安全只读解析表格结构…")
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkBody)
                        }
                        .padding(.top, 4)
                    } else {
                        HStack(spacing: 10) {
                            // Single primary CTA in empty coding view
                            PrimaryActionButton(title: "导入 Data Listing", icon: "square.and.arrow.down") {
                                appState.importListingFile()
                            }
                            SecondaryActionButton(title: "载入审阅草稿", icon: "doc.badge.clock") {
                                appState.openDraftPack()
                            }
                        }
                        .padding(.top, 4)
                    }

                    if let err = appState.coding.importError {
                        Text(err)
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.semantic(.p0).fg)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(palette.semantic(.p0).bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    }

                    Text("仅在内存中保留当前审阅会话，不自动写入受试者数据或决策至本地磁盘；正式编码与异常清单分离导出并执行公式中和。")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkTertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 32)
                .frame(width: 580)
            }
            Spacer()
        }
    }

    // MARK: - Active Batch Review Workbench
    private func activeSessionView(_ snapshot: CodingSnapshot) -> some View {
        let isLocked: Bool = {
            if case .versionLocked = snapshot.status { return true }
            return false
        }()
        let canExportPrimary = appState.coding.hasExportableCodedRows && !isLocked

        return VStack(spacing: 10) {
            // Version-locked P0 alert banner (LG-02: no edge bar)
            if case .versionLocked(let reason) = snapshot.status {
                let p0 = palette.semantic(.p0)
                HStack(spacing: 10) {
                    SeverityBadge(severity: .p0, text: "P0 会话已锁版", icon: "lock.fill")
                    Text(reason.messageZh)
                        .font(AppPalette.compactFont(weight: .semibold))
                        .foregroundStyle(p0.fg)
                    Spacer()
                    SecondaryActionButton(
                        title: "切回 MedDRA \(snapshot.dictionary.version)",
                        icon: "arrow.uturn.backward",
                        compact: true,
                        tint: p0.fg
                    ) {
                        appState.switchBackToVersion(snapshot.dictionary.version)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(p0.bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                        .strokeBorder(p0.border, lineWidth: 1)
                )
            }

            // Action & Stat Strip
            GlassSurface(.thin, cornerRadius: AppPalette.radiusLG, shadowEnabled: false) {
                VStack(alignment: .leading, spacing: 10) {
                    // Row 1: File & bound version + Actions (STRICT single primary CTA!)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 7) {
                                Image(systemName: "doc.text.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.primary)
                                Text(snapshot.sourceFilename)
                                    .font(AppPalette.sectionFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                    .lineLimit(1)
                                SeverityBadge(severity: isLocked ? .p0 : .p3, text: "绑定 v\(snapshot.dictionary.version)")
                                if appState.coding.hasUnsavedHumanEdits {
                                    SeverityBadge(severity: .p2, text: "未保存修改")
                                }
                            }
                            Text("共 \(snapshot.summary.totalTerms) 条唯一术语 · \(snapshot.summary.occurrenceCount) 处原始出现位置 · 快捷键：A 接受 / E 改码 / R 拒绝 / U 重置 / O 展开 / D 详情")
                                .font(AppPalette.microFont())
                                .foregroundStyle(palette.inkMuted)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        if appState.coding.document != nil {
                            SecondaryActionButton(title: "列映射", icon: "slider.horizontal.3", compact: true) {
                                appState.coding.showColumnMapper = true
                            }
                        }

                        if canExportPrimary {
                            SecondaryActionButton(title: "生成建议", icon: "sparkles", compact: true) {
                                Task { await appState.runBatchSuggestions() }
                            }
                            .disabled(isLocked || appState.coding.isSuggesting)
                        } else {
                            // Primary CTA when no coded rows ready to export yet
                            PrimaryActionButton(title: appState.coding.isSuggesting ? "生成中…" : "生成建议", icon: "sparkles", compact: true) {
                                Task { await appState.runBatchSuggestions() }
                            }
                            .disabled(isLocked || appState.coding.isSuggesting)
                        }

                        SecondaryActionButton(
                            title: "批量接受精确匹配 (\(snapshot.summary.eligibleExact))",
                            icon: "checkmark.seal",
                            compact: true
                        ) {
                            appState.coding.showBatchAcceptSheet = true
                        }
                        .disabled(isLocked || snapshot.summary.eligibleExact == 0)

                        SecondaryActionButton(title: "保存草稿", icon: "square.and.arrow.down.on.square", compact: true) {
                            appState.saveDraftPack()
                        }

                        Menu {
                            Button("载入审阅草稿包…") { appState.openDraftPack() }
                            Button("导出异常与复合拆分清单 CSV…") { appState.exportExceptionsCSV() }
                                .disabled(isLocked)
                            Divider()
                            Button("重新导入 Data Listing…") { appState.importListingFile() }
                        } label: {
                            HStack(spacing: 4) {
                                Text("更多")
                                    .font(AppPalette.compactFont(weight: .medium))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9))
                            }
                            .foregroundStyle(palette.inkPrimary)
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                                    .strokeBorder(palette.borderStrong, lineWidth: 0.85)
                            )
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()

                        if canExportPrimary {
                            // Single primary CTA once coded rows exist
                            PrimaryActionButton(
                                title: "导出正式编码清单 (\(snapshot.summary.accepted + snapshot.summary.modified))",
                                icon: "square.and.arrow.up",
                                compact: true
                            ) {
                                appState.exportCodedCSV()
                            }
                        } else {
                            SecondaryActionButton(title: "导出正式编码", icon: "square.and.arrow.up", compact: true) {
                                appState.exportCodedCSV()
                            }
                            .disabled(true)
                        }
                    }

                    // Live suggestion progress bar
                    if appState.coding.isSuggesting, let prog = appState.coding.suggestionProgress {
                        HStack(spacing: 10) {
                            ProgressView(value: prog.total > 0 ? Double(prog.completed) / Double(prog.total) : 0)
                                .progressViewStyle(.linear)
                                .tint(palette.primary)
                            Text("正在生成建议 \(prog.completed) / \(prog.total)")
                                .font(AppPalette.codeFont(size: 11))
                                .foregroundStyle(palette.inkBody)
                                .fixedSize(horizontal: true, vertical: false)
                            GhostActionButton("取消", tint: palette.semantic(.p1).fg) {
                                appState.coding.cancelSuggestion()
                            }
                        }
                    }

                    // Row 2: Stat filter capsules + table keyword search
                    HStack(spacing: 6) {
                        filterCapsule(.all, count: snapshot.summary.totalTerms, severity: nil)
                        filterCapsule(.pending, count: snapshot.summary.pending, severity: .p3)
                        filterCapsule(.accepted, count: snapshot.summary.accepted, severity: .ok)
                        filterCapsule(.modified, count: snapshot.summary.modified, severity: .p3)
                        filterCapsule(.rejected, count: snapshot.summary.rejected, severity: .p1)
                        filterCapsule(.querySplit, count: snapshot.summary.querySplit, severity: .p0)
                        filterCapsule(.warningsOrCompound, count: snapshot.summary.withWarnings, severity: .p2)

                        Spacer(minLength: 8)

                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.inkMuted)
                            TextField("表内筛选原词 / LLT / 代码…", text: $appState.coding.tableSearch)
                                .textFieldStyle(.plain)
                                .font(AppPalette.compactFont())
                                .foregroundStyle(palette.inkPrimary)
                            if !appState.coding.tableSearch.isEmpty {
                                GhostActionButton(icon: "xmark.circle.fill", tint: palette.inkMuted) {
                                    appState.coding.tableSearch = ""
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(width: 220, height: 26)
                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                .strokeBorder(palette.borderSubtle, lineWidth: 0.85)
                        )
                    }
                }
                .padding(12)
            }

            // Pure Opaque High-Density Coding Review Table (LG-01)
            DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
                VStack(spacing: 0) {
                    // Table Header
                    HStack(spacing: 10) {
                        Text("状态").frame(width: 96, alignment: .leading)
                        Text("原始表述 / 出现位置").frame(minWidth: 210, maxWidth: .infinity, alignment: .leading)
                        Text("类型").frame(width: 48, alignment: .center)
                        Text("选定 / 建议 LLT · 父 PT · 主 SOC").frame(minWidth: 320, maxWidth: .infinity, alignment: .leading)
                        Text("匹配依据与风险提示").frame(minWidth: 210, maxWidth: .infinity, alignment: .leading)
                        Text("操作").frame(width: 196, alignment: .trailing)
                    }
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(palette.dataSubtle)

                    Divider().overlay(palette.borderSubtle)

                    let rows = appState.coding.filteredItems
                    if rows.isEmpty {
                        VStack(spacing: 6) {
                            Spacer()
                            Text("当前筛选条件下没有待编码记录")
                                .font(AppPalette.bodyFont())
                                .foregroundStyle(palette.inkMuted)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.element.term.id) { idx, item in
                                    codingRow(item, zebra: idx % 2 == 1, isLocked: isLocked)
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func filterCapsule(_ target: CodingFilter, count: Int, severity: SeverityLevel?) -> some View {
        let active = appState.coding.filter == target
        let tintColor = severity.map { palette.semantic($0).fg } ?? palette.primary
        return Button {
            appState.coding.filter = target
        } label: {
            HStack(spacing: 4) {
                Text(target.labelZh)
                    .font(AppPalette.microFont(weight: active ? .semibold : .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                    .foregroundStyle(active ? tintColor : palette.inkMuted)
            }
            .foregroundStyle(active ? palette.inkPrimary : palette.inkBody)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(active ? palette.rowSelected : palette.dataSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? palette.primary.opacity(0.45) : palette.borderSubtle, lineWidth: 0.85))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }

    private func codingRow(_ item: CodingItem, zebra: Bool, isLocked: Bool) -> some View {
        let isSelected = appState.coding.selectedTermID == item.term.id
        let isExpanded = appState.coding.expandedOccurrenceIDs.contains(item.term.id)
        let compound = item.suggestion?.compoundAlert
        let topHit = item.suggestion?.hits.first
        let decidedLLT: MedDRATerm? = item.decision.lltCode.flatMap { appState.activeReader?.term(code: $0, level: .llt) }
        let displayLLT = decidedLLT ?? topHit?.term
        let displayPT = displayLLT.flatMap { appState.activeReader?.term(code: $0.parentPT, level: .pt) }
        let displaySOC = displayLLT.flatMap { appState.activeReader?.primarySOC(for: $0) } ?? topHit?.primarySOC
        let rowBg: Color = isSelected ? palette.rowSelected : (zebra ? palette.dataSubtle.opacity(0.42) : palette.dataSurface)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                // Status badge
                VStack(alignment: .leading, spacing: 4) {
                    SeverityBadge(
                        severity: item.decision.state.severity,
                        text: item.decision.state.shortLabelZh,
                        icon: item.decision.state.iconName
                    )
                    if compound != nil {
                        SeverityBadge(severity: .p0, text: "复合待拆", icon: "exclamationmark.triangle.fill")
                    }
                }
                .frame(width: 96, alignment: .leading)

                // Verbatim + expandable occurrence toggle
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.term.rawTerm)
                        .font(AppPalette.bodyFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Button {
                            if isExpanded {
                                appState.coding.expandedOccurrenceIDs.remove(item.term.id)
                            } else {
                                appState.coding.expandedOccurrenceIDs.insert(item.term.id)
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 8.5, weight: .semibold))
                                Text("\(item.term.occurrences.count) 处出现位置")
                                    .font(AppPalette.microFont(weight: .medium))
                            }
                            .foregroundStyle(palette.primary)
                        }
                        .buttonStyle(.plain)

                        if !item.decision.note.isEmpty {
                            Image(systemName: "text.bubble.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(palette.inkMuted)
                                .help("审阅备注：\(item.decision.note)")
                        }
                    }
                }
                .frame(minWidth: 210, maxWidth: .infinity, alignment: .leading)

                // Coding Type badge
                Text(item.term.codingType.shortBadge)
                    .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.inkBody)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous)
                            .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                    )
                    .frame(width: 48, alignment: .center)

                // Selected / Suggested LLT + PT + Primary SOC chip
                VStack(alignment: .leading, spacing: 4) {
                    if let llt = displayLLT {
                        HStack(spacing: 5) {
                            LevelBadge(level: .llt)
                            CodeChip(code: llt.code) {
                                appState.copyToPasteboard(llt.codeText, toastMessage: "已复制 LLT 代码 \(llt.codeText)")
                            }
                            Text(llt.displayPrimary(language: appState.language))
                                .font(AppPalette.compactFont(weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                        }
                        HStack(spacing: 6) {
                            if let pt = displayPT {
                                Text("PT \(pt.codeText) · \(pt.displayPrimary(language: appState.language))")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                                    .lineLimit(1)
                            }
                            if let soc = displaySOC {
                                PrimarySOCChip(soc: soc, language: appState.language)
                            }
                        }
                    } else if item.suggestion == nil {
                        Text("尚未生成建议")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkTertiary)
                    } else {
                        Text("无匹配 LLT 建议，请人工检索改码")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.semantic(.p1).fg)
                    }
                }
                .frame(minWidth: 320, maxWidth: .infinity, alignment: .leading)

                // Match Explanation & Clinical Warning
                VStack(alignment: .leading, spacing: 4) {
                    if let topHit {
                        HStack(spacing: 5) {
                            SeverityBadge(
                                severity: topHit.isEligibleForExactBatchAccept ? .ok : (topHit.matchChannel == .c6 ? .p2 : .p3),
                                text: "\(topHit.matchLabelZh) · \(topHit.score)分"
                            )
                        }
                        Text(topHit.explanationZh)
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                            .lineLimit(2)
                        if let warn = topHit.clinicalWarning {
                            SeverityBadge(severity: warn.type.severity, text: warn.type.labelZh, icon: warn.type.iconName)
                        }
                    } else if compound != nil {
                        Text("检出复合表述，禁用一键接受，请核查拆分或手动填据改码。")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.semantic(.p0).fg)
                    } else {
                        Text("—")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkTertiary)
                    }
                }
                .frame(minWidth: 210, maxWidth: .infinity, alignment: .leading)

                // Ghost row actions (LG: never primary filled buttons inside table rows!)
                HStack(spacing: 2) {
                    if compound != nil {
                        GhostActionButton("质疑拆分", icon: "exclamationmark.bubble", tint: palette.semantic(.p0).fg) {
                            Task {
                                await appState.applyCodingDecision(
                                    termID: item.term.id,
                                    input: DecisionInput(state: .querySplit, note: item.decision.note.isEmpty ? "疑似复合不良事件，待向研究者核查拆分。" : item.decision.note),
                                    toastMessage: "已标记待质疑/复合拆分"
                                )
                            }
                        }
                        .disabled(isLocked)
                    } else {
                        GhostActionButton("接受", icon: "checkmark", tint: palette.semantic(.ok).fg) {
                            guard let hit = topHit, hit.term.level == .llt && hit.term.current else { return }
                            Task {
                                await appState.applyCodingDecision(
                                    termID: item.term.id,
                                    input: DecisionInput(state: .accepted, lltCode: hit.term.code, ptCode: hit.term.parentPT, note: item.decision.note),
                                    toastMessage: "已接受 LLT \(hit.term.codeText)"
                                )
                            }
                        }
                        .disabled(isLocked || topHit == nil || topHit?.term.current != true)
                    }

                    GhostActionButton("改码", icon: "pencil", tint: palette.primary) {
                        appState.coding.recodeTarget = item
                    }
                    .disabled(isLocked)

                    GhostActionButton(icon: "xmark", tint: palette.semantic(.p1).fg, help: "人工拒绝 (R)") {
                        Task {
                            await appState.applyCodingDecision(
                                termID: item.term.id,
                                input: DecisionInput(state: .rejected, note: item.decision.note),
                                toastMessage: "已标记人工拒绝"
                            )
                        }
                    }
                    .disabled(isLocked)

                    GhostActionButton(icon: "arrow.counterclockwise", help: "重置待审 (U)") {
                        Task {
                            await appState.applyCodingDecision(
                                termID: item.term.id,
                                input: DecisionInput(state: .pending, note: item.decision.note),
                                toastMessage: "已重置为待人工确认"
                            )
                        }
                    }
                    .disabled(isLocked || item.decision.state == .pending)

                    GhostActionButton(icon: "info.circle", help: "查看详情 (D)") {
                        if let term = displayLLT {
                            appState.activeTab = .search
                            appState.inspect(term: term)
                        }
                    }
                    .disabled(displayLLT == nil)
                }
                .frame(width: 196, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(rowBg)
            .contentShape(Rectangle())
            .onTapGesture {
                appState.coding.selectedTermID = item.term.id
            }

            // Inline compound AE warning card inside row (LG-02: NO colored edge bar)
            if let compound {
                let p0 = palette.semantic(.p0)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(p0.fg)
                        Text("复合事件拆分子项参考（不自动拆行，不更改原始行号）：")
                            .font(AppPalette.microFont(weight: .semibold))
                            .foregroundStyle(p0.fg)
                        Spacer()
                    }
                    HStack(spacing: 8) {
                        ForEach(Array(compound.segments.enumerated()), id: \.offset) { idx, seg in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("子项 \(idx + 1)：\(seg.text)")
                                    .font(AppPalette.microFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                ForEach(seg.candidates, id: \.term.id) { cand in
                                    Text("· LLT \(cand.term.codeText) \(cand.term.displayPrimary(language: appState.language))")
                                        .font(AppPalette.codeFont(size: 10.5))
                                        .foregroundStyle(palette.inkBody)
                                        .lineLimit(1)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                    .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                            )
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .padding(.leading, 106)
                .background(p0.bg.opacity(palette.isDark ? 0.85 : 0.72))
            }

            // Expanded Occurrences List (Sheet / 1-based col / row / non-sensitive metadata)
            if isExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    Text("原始出现位置溯源（共 \(item.term.occurrences.count) 处，列号为 1-based）：")
                        .font(AppPalette.microFont(weight: .semibold))
                        .foregroundStyle(palette.inkMuted)
                    ForEach(Array(item.term.occurrences.enumerated()), id: \.offset) { _, occ in
                        HStack(spacing: 8) {
                            Text("\(occ.sheet) · 第 \(occ.row) 行 · 第 \(occ.column + 1) 列")
                                .font(AppPalette.codeFont(size: 11, weight: .medium))
                                .foregroundStyle(palette.primary)
                                .fixedSize(horizontal: true, vertical: false)
                            ForEach(occ.metadata, id: \.column) { meta in
                                if !meta.value.isEmpty {
                                    Text("\(meta.name)：\(meta.value)")
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkBody)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: AppPalette.radiusXS, style: .continuous)
                                                .strokeBorder(palette.borderSubtle, lineWidth: 0.75)
                                        )
                                }
                            }
                            Spacer()
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .padding(.leading, 106)
                .background(palette.dataSubtle.opacity(palette.isDark ? 0.85 : 0.75))
            }
        }
    }

    // MARK: - Batch Accept Confirmation Sheet (4 Safety Conditions)
    private var batchAcceptConfirmSheet: some View {
        let count = appState.coding.snapshot?.summary.eligibleExact ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                SeverityBadge(severity: .ok, text: "安全批量确认", icon: "checkmark.seal.fill")
                Text("批量接受精确匹配")
                    .font(AppPalette.titleFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
            }

            Text("本次将仅对同时满足以下四重安全条件、且当前仍为「待人工确认」的记录执行接受（共 \(count) 条）：")
                .font(AppPalette.bodyFont())
                .foregroundStyle(palette.inkBody)

            DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                VStack(alignment: .leading, spacing: 8) {
                    safetyCheckRow("1. 区分大小写原始字面完全一致（排除大小写归一、拼音、缩写与 8 位码查询）")
                    safetyCheckRow("2. 匹配唯一当前有效 LLT（排除非当前 LLT 与多义候选）")
                    safetyCheckRow("3. 具备可核验的唯一合法父级 PT 与主 SOC")
                    safetyCheckRow("4. 非复合不良事件（复合事件须逐条质疑拆分或填据改码）")
                }
                .padding(12)
            }

            if let last = appState.coding.lastBatchResult {
                Text("上次执行结果：已接受 \(last.acceptedCount) 条，跳过 \(last.skipped.count) 条（已有人工决定不会被覆盖）。")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
            }

            HStack {
                Spacer()
                SecondaryActionButton(title: "取消") {
                    appState.coding.showBatchAcceptSheet = false
                }
                PrimaryActionButton(title: "确认接受 \(count) 条", icon: "checkmark") {
                    Task {
                        await appState.executeBatchAcceptExact()
                        appState.coding.showBatchAcceptSheet = false
                    }
                }
                .disabled(count == 0)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(palette.canvas)
    }

    private func safetyCheckRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(palette.semantic(.ok).fg)
                .padding(.top, 2)
            Text(text)
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkPrimary)
        }
    }
}

extension CodingItem: Identifiable {
    public var id: String { term.id }
}
