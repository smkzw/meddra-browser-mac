import AppKit
import MedDRACore
import SwiftUI
import UniformTypeIdentifiers

/// Project Overview inside Project Workbench (LG-02 zero decorative edge bars, 1 filled amber CTA).
struct ProjectOverviewView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let project: StudyProject

    @State private var searchText = ""
    @State private var openQueriesOnly = true
    @State private var projectDecisionCount: Int = 0

    private var openQueries: [StudyQueryRecord] {
        appState.projectQueries.filter { $0.status != .resolved }
    }

    private var allExportEntries: [(batchLabel: String, receipt: MedDRACore.ExportReceipt)] {
        appState.projectBatches.flatMap { batch in
            batch.exports.map { (batch.label, $0) }
        }
        .sorted { $0.receipt.date > $1.receipt.date }
    }

    var body: some View {
        VStack(spacing: 0) {
            overviewHeader

            VStack(spacing: 12) {
                if appState.projectDictionaryMismatch {
                    mismatchBanner
                }

                if !appState.isAIConfigured {
                    AIUnconfiguredNoticeStrip(
                        badgeText: "未配置 AI · 仅本地词典匹配",
                        detailText: "项目清单导入与本地词典匹配照常可用，未命中原话保留待人工确认。",
                        actionTitle: "前往配置 AI",
                        accessibilityIDPrefix: "projectOverview.aiUnconfigured"
                    ) {
                        appState.openAISettings()
                    }
                }

                kpiRow

                subToolbar

                DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
                    switch appState.projectOverviewTab {
                    case .batches:
                        batchesContent
                    case .queries:
                        queriesContent
                    case .exports:
                        exportsContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, AppPalette.outerPadding)
            .padding(.bottom, AppPalette.outerPadding)
        }
        .task(id: "\(project.id)|\(appState.decisionRevision)|\(appState.projectBatches.count)") {
            await loadDecisionCount()
        }
    }

    private var overviewHeader: some View {
        PageHeader {
            HStack(spacing: 10) {
                Text(project.studyCode)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if appState.projectDictionaryMismatch {
                    Button {
                        appState.switchBackToVersion(project.boundDictionaryEdition, preferredSignature: project.boundDictionarySignature)
                    } label: {
                        SeverityBadge(severity: .p0, text: "MedDRA \(project.boundDictionaryEdition) · 切回")
                    }
                    .buttonStyle(.plain)
                } else {
                    SeverityBadge(severity: .p3, text: "MedDRA \(project.boundDictionaryEdition)")
                }

                let metaParts = [project.indication, project.phaseNotes].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if !metaParts.isEmpty {
                    Text(metaParts.joined(separator: " · "))
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else if !project.name.isEmpty && project.name != project.studyCode {
                    Text(project.name)
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                }
            }
        } trailing: {
            HStack(spacing: 8) {
                SecondaryActionButton(title: "项目设置", icon: "slider.horizontal.3") {
                    appState.editingProject = project
                }
                .accessibilityIdentifier("projectOverview.settingsButton")

                PrimaryActionButton(
                    title: "导入新切库清单…",
                    icon: "plus",
                    isEnabled: !appState.projectDictionaryMismatch && appState.activeReader != nil
                ) {
                    appState.importListingFile(openMapper: true)
                }
                .accessibilityIdentifier("projectOverview.importButton")
            }
        }
    }

    private var mismatchBanner: some View {
        let p0 = palette.semantic(.p0)
        return HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(p0.fg)
            Text("当前活动词典与项目「\(project.studyCode)」绑定的 MedDRA \(project.boundDictionaryEdition) 不一致，请先切回绑定版本后再导入或审阅。")
                .font(AppPalette.compactFont(weight: .medium))
                .foregroundStyle(p0.fg)
                .lineLimit(1)
            Spacer()
            SecondaryActionButton(title: "切回 \(project.boundDictionaryEdition)", icon: "arrow.uturn.backward", tint: p0.fg) {
                appState.switchBackToVersion(project.boundDictionaryEdition, preferredSignature: project.boundDictionarySignature)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(p0.bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous).strokeBorder(p0.border, lineWidth: 0.85))
    }

    // 4 clickable clinical KPI cards (zero LG-02 edge bars)
    private var kpiRow: some View {
        let latest = appState.projectBatches.first
        let coverageValue: String = {
            guard let s = latest?.stats else { return "暂无" }
            let covered = s.confirmed + s.modified + s.matched
            return "\(covered) / \(s.positions)"
        }()
        let coverageHint: String = {
            guard let s = latest?.stats else { return "导入首份切库清单开始编码" }
            return "物理行 \(s.rows) · 唯一原话 \(s.uniqueTerms)"
        }()

        return HStack(spacing: 10) {
            kpiCard(
                title: "历次切库批次",
                value: "\(appState.projectBatches.count) 批",
                subtitle: latest.map { "最新：\($0.label)" } ?? "尚未导入切库",
                valueColor: palette.inkPrimary,
                active: appState.projectOverviewTab == .batches
            ) {
                appState.projectOverviewTab = .batches
            }

            kpiCard(
                title: "最新批次编码覆盖",
                value: coverageValue,
                subtitle: coverageHint,
                valueColor: palette.inkPrimary,
                active: false
            ) {
                if let latest {
                    Task { await appState.switchToProjectBatch(latest) }
                }
            }

            kpiCard(
                title: "项目未结质疑 ↗",
                value: "\(openQueries.count) 处",
                subtitle: openQueries.isEmpty ? "当前无待回复质疑" : "点击查看并精准定位原行",
                valueColor: openQueries.isEmpty ? palette.semantic(.ok).fg : palette.semantic(.p1).fg,
                active: appState.projectOverviewTab == .queries
            ) {
                appState.projectOverviewTab = .queries
                openQueriesOnly = true
            }

            kpiCard(
                title: "项目专属决策 ↗",
                value: "\(projectDecisionCount) 条",
                subtitle: "优先于全局通用决策复用",
                valueColor: palette.textAccentHover,
                active: false
            ) {
                appState.decisionLibraryScope = .project
                appState.switchWorkspace(to: .decisions, animated: true)
            }
        }
    }

    private func kpiCard(
        title: String,
        value: String,
        subtitle: String,
        valueColor: Color,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(AppPalette.compactFont(weight: .medium))
                    .foregroundStyle(palette.inkMuted)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 21, weight: .semibold).monospacedDigit())
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                Text(subtitle)
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? palette.rowSelected.opacity(0.65) : palette.dataSurface, in: shape)
            .overlay(shape.strokeBorder(active ? palette.primary.opacity(0.42) : palette.borderSubtle, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    private var subToolbar: some View {
        HStack(spacing: 8) {
            RefinedSegmentedControl(
                items: [
                    SegmentedItem(value: ProjectOverviewTab.batches, title: "切库批次", count: appState.projectBatches.count),
                    SegmentedItem(value: ProjectOverviewTab.queries, title: "项目质疑台账", count: openQueries.count),
                    SegmentedItem(value: ProjectOverviewTab.exports, title: "导出历史", count: allExportEntries.count)
                ],
                selection: $appState.projectOverviewTab
            )
            .accessibilityIdentifier("projectOverview.tabs")

            if appState.projectOverviewTab == .queries {
                Toggle("仅看未结", isOn: $openQueriesOnly)
                    .toggleStyle(.checkbox)
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkBody)
                    .padding(.leading, 4)

                if !appState.projectQueries.isEmpty {
                    SecondaryActionButton(title: "导出项目质疑清单 (.csv)", icon: "square.and.arrow.up", compact: true) {
                        exportProjectQueriesCSV()
                    }
                }
            }

            Spacer(minLength: 6)

            let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkMuted)
                TextField("", text: $searchText, prompt: Text(""))
                    .textFieldStyle(.plain)
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkPrimary)
                    .highContrastPlaceholder(
                        appState.projectOverviewTab == .batches ? "搜索批次名或文件名…" : "搜索表名、说明或文件名…",
                        isEmpty: searchText.isEmpty,
                        font: AppPalette.compactFont()
                    )
            }
            .padding(.horizontal, 8)
            .frame(width: 220, height: AppPalette.toolbarControlHeight)
            .background(palette.dataSurface, in: shape)
            .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))
        }
        .frame(height: AppPalette.toolbarControlHeight)
    }

    // MARK: - Tab 1: Batches
    private var batchesContent: some View {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = appState.projectBatches.filter { b in
            q.isEmpty || b.label.lowercased().contains(q) || b.sourceFilename.lowercased().contains(q)
        }
        let batchByID = Dictionary(uniqueKeysWithValues: appState.projectBatches.map { ($0.id, $0) })

        return Group {
            if filtered.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "tablecells")
                        .font(.system(size: 32))
                        .foregroundStyle(palette.inkMuted)
                    Text(appState.projectBatches.isEmpty ? "本项目尚无切库批次" : "未找到匹配的切库批次")
                        .font(AppPalette.sectionFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Text("点击右上角「导入新切库清单…」，系统将自动识别空白编码表或已编码审核表。")
                        .font(AppPalette.compactFont())
                        .foregroundStyle(palette.inkMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, batch in
                            let s = batch.stats
                            let baselineLabel = batch.baselineBatchID.flatMap { batchByID[$0]?.label }
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 7) {
                                        Text(batch.label)
                                            .font(AppPalette.bodyFont(weight: .semibold))
                                            .foregroundStyle(palette.inkPrimary)
                                            .lineLimit(1)

                                        SeverityBadge(
                                            severity: batch.mode == .review ? .p2 : .p3,
                                            text: batch.mode == .review ? "医学审核" : "新建编码"
                                        )

                                        if let baselineLabel {
                                            SeverityBadge(severity: .ok, text: "已对比 \(baselineLabel)")
                                        }

                                        if !batch.exports.isEmpty {
                                            SeverityBadge(severity: .ok, text: "已导出 Excel (\(batch.exports.count))")
                                        }

                                        Text(batch.sourceFilename)
                                            .font(AppPalette.codeFont(size: 11))
                                            .foregroundStyle(palette.inkMuted)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    HStack(spacing: 8) {
                                        statChip("物理行", s.rows)
                                        statChip("目标位置", s.positions)
                                        statChip("唯一术语", s.uniqueTerms)
                                        Text("·").foregroundStyle(palette.inkMuted)
                                        statChip("已签核", s.confirmed + s.modified, color: palette.semantic(.ok).fg)
                                        statChip("本地/自动", s.matched)
                                        if s.suggestions > 0 {
                                            statChip("待复核建议", s.suggestions, color: palette.semantic(.p3).fg)
                                        }
                                        if s.pending > 0 {
                                            statChip("待处理", s.pending, color: palette.semantic(.p1).fg)
                                        }
                                        if s.queries > 0 {
                                            statChip("待质疑", s.queries, color: palette.semantic(.p1).fg)
                                        }
                                    }
                                    .font(AppPalette.microFont())
                                }

                                Spacer(minLength: 10)

                                SecondaryActionButton(
                                    title: "进入工作台",
                                    icon: "arrow.right",
                                    compact: true,
                                    isEnabled: !appState.projectDictionaryMismatch
                                ) {
                                    Task { await appState.switchToProjectBatch(batch) }
                                }
                                .accessibilityIdentifier("projectOverview.openBatch.\(idx)")
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                            .interactiveRowStyle(selected: false, cornerRadius: 0, baseBackground: idx % 2 == 1 ? palette.dataSubtle.opacity(0.35) : palette.dataSurface)
                            .onTapGesture(count: 2) {
                                guard !appState.projectDictionaryMismatch else { return }
                                Task { await appState.switchToProjectBatch(batch) }
                            }

                            Divider().overlay(palette.borderSubtle)
                        }
                    }
                }
            }
        }
    }

    private func statChip(_ label: String, _ value: Int, color: Color? = nil) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .foregroundStyle(palette.inkMuted)
            Text("\(value)")
                .font(AppPalette.codeFont(size: 11, weight: .semibold))
                .foregroundStyle(color ?? palette.inkBody)
        }
    }

    // MARK: - Tab 2: Project Query Ledger
    private var queriesContent: some View {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let batchLabelByID = Dictionary(uniqueKeysWithValues: appState.projectBatches.map { ($0.id, $0.label) })
        let items = appState.projectQueries.filter { rec in
            if openQueriesOnly && rec.status == .resolved { return false }
            guard !q.isEmpty else { return true }
            let batchLabel = batchLabelByID[rec.batchID] ?? ""
            let note = rec.events.last?.note ?? ""
            return rec.sheetName.lowercased().contains(q)
                || batchLabel.lowercased().contains(q)
                || note.lowercased().contains(q)
                || rec.domain.labelZh.lowercased().contains(q)
        }

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("所属批次").frame(width: 150, alignment: .leading)
                Text("工作表 / 行号").frame(width: 136, alignment: .leading)
                Text("分类").frame(width: 100, alignment: .leading)
                Text("状态").frame(width: 78, alignment: .center)
                Text("最新质疑或答复说明").frame(maxWidth: .infinity, alignment: .leading)
                Text("定位").frame(width: 68, alignment: .trailing)
            }
            .font(AppPalette.compactFont(weight: .semibold))
            .foregroundStyle(palette.inkMuted)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(palette.dataSubtle)

            Divider().overlay(palette.borderSubtle)

            if items.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "checkmark.bubble")
                        .font(.system(size: 28))
                        .foregroundStyle(palette.semantic(.ok).fg)
                    Text(openQueriesOnly ? "当前无未结质疑" : "项目暂无质疑记录")
                        .font(AppPalette.sectionFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, rec in
                            let batchLabel = batchLabelByID[rec.batchID] ?? "历史批次"
                            let lastEvent = rec.events.last
                            Button {
                                Task { await appState.locateProjectQuery(rec) }
                            } label: {
                                HStack(spacing: 10) {
                                    Text(batchLabel)
                                        .font(AppPalette.compactFont(weight: .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(1)
                                        .frame(width: 150, alignment: .leading)

                                    Text("\(rec.sheetName) 第 \(rec.originalRowNumber) 行")
                                        .font(AppPalette.codeFont(size: 11.5))
                                        .foregroundStyle(palette.inkBody)
                                        .lineLimit(1)
                                        .frame(width: 136, alignment: .leading)

                                    Text(rec.domain.labelZh)
                                        .font(AppPalette.microFont())
                                        .foregroundStyle(palette.inkBody)
                                        .lineLimit(1)
                                        .frame(width: 100, alignment: .leading)

                                    SeverityBadge(
                                        severity: queryStatusSeverity(rec.status),
                                        text: queryStatusLabel(rec.status)
                                    )
                                    .frame(width: 78, alignment: .center)

                                    Text(lastEvent?.note.isEmpty == false ? lastEvent!.note : "待数据管理员核查回复")
                                        .font(AppPalette.compactFont())
                                        .foregroundStyle(palette.inkBody)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    Text("定位 ↗")
                                        .font(AppPalette.compactFont(weight: .semibold))
                                        .foregroundStyle(palette.textAccentHover)
                                        .frame(width: 68, alignment: .trailing)
                                }
                                .padding(.horizontal, 14)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                                .interactiveRowStyle(selected: false, cornerRadius: 0, baseBackground: idx % 2 == 1 ? palette.dataSubtle.opacity(0.35) : palette.dataSurface)
                            }
                            .buttonStyle(.plain)
                            Divider().overlay(palette.borderSubtle)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: Export History
    private var exportsContent: some View {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = allExportEntries.filter { item in
            q.isEmpty || item.batchLabel.lowercased().contains(q) || item.receipt.filename.lowercased().contains(q) || item.receipt.kind.lowercased().contains(q)
        }

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("导出时间").frame(width: 138, alignment: .leading)
                Text("所属批次").frame(width: 150, alignment: .leading)
                Text("类型").frame(width: 86, alignment: .leading)
                Text("文件名").frame(maxWidth: .infinity, alignment: .leading)
                Text("词典").frame(width: 62, alignment: .center)
                Text("回填 / 留空").frame(width: 112, alignment: .trailing)
            }
            .font(AppPalette.compactFont(weight: .semibold))
            .foregroundStyle(palette.inkMuted)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(palette.dataSubtle)

            Divider().overlay(palette.borderSubtle)

            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "doc.badge.clock")
                        .font(.system(size: 28))
                        .foregroundStyle(palette.inkMuted)
                    Text("本项目暂无导出记录")
                        .font(AppPalette.sectionFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(filtered.enumerated()), id: \.element.receipt.id) { idx, entry in
                            HStack(spacing: 10) {
                                Text(entry.receipt.date.formatted(date: .numeric, time: .shortened))
                                    .font(AppPalette.codeFont(size: 11))
                                    .foregroundStyle(palette.inkMuted)
                                    .frame(width: 138, alignment: .leading)

                                Text(entry.batchLabel)
                                    .font(AppPalette.compactFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                    .lineLimit(1)
                                    .frame(width: 150, alignment: .leading)

                                SeverityBadge(severity: entry.receipt.kind.contains("审核") ? .p2 : .p3, text: entry.receipt.kind)
                                    .frame(width: 86, alignment: .leading)

                                Text(entry.receipt.filename)
                                    .font(AppPalette.codeFont(size: 11.5))
                                    .foregroundStyle(palette.inkBody)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Text("v\(entry.receipt.dictionary.version)")
                                    .font(AppPalette.codeFont(size: 11))
                                    .foregroundStyle(palette.inkMuted)
                                    .frame(width: 62, alignment: .center)

                                Text("\(entry.receipt.codedRows) / \(entry.receipt.blankRows)")
                                    .font(AppPalette.codeFont(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                    .frame(width: 112, alignment: .trailing)
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 42)
                            .background(idx % 2 == 1 ? palette.dataSubtle.opacity(0.35) : palette.dataSurface)
                            .contextMenu {
                                Button("复制文件名") {
                                    appState.copyToPasteboard(entry.receipt.filename, toastMessage: "已复制文件名")
                                }
                                Button("复制校验摘要") {
                                    appState.copyToPasteboard(entry.receipt.sha256, toastMessage: "已复制文件校验摘要")
                                }
                            }
                            Divider().overlay(palette.borderSubtle)
                        }
                    }
                }
            }
        }
    }

    private func queryStatusLabel(_ status: StudyQueryRecord.Status) -> String {
        switch status {
        case .open: return "待回复"
        case .answered: return "已答复"
        case .resolved: return "已解决"
        case .reopened: return "重新发起"
        }
    }

    private func queryStatusSeverity(_ status: StudyQueryRecord.Status) -> SeverityLevel {
        switch status {
        case .open, .reopened: return .p1
        case .answered: return .p2
        case .resolved: return .ok
        }
    }

    private func loadDecisionCount() async {
        guard let store = appState.projectDecisionStore else {
            projectDecisionCount = 0
            return
        }
        let items = (try? await store.list()) ?? []
        projectDecisionCount = items.count
    }

    private func exportProjectQueriesCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(project.studyCode)-项目质疑台账.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let batchLabelByID = Dictionary(uniqueKeysWithValues: appState.projectBatches.map { ($0.id, $0.label) })
        func esc(_ raw: String) -> String {
            let safe = CSVExporter.neutralized(raw).replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(safe)\""
        }
        var lines = ["\"批次\",\"工作表\",\"原始行号\",\"分类\",\"状态\",\"最新说明\",\"记录时间\""]
        for rec in appState.projectQueries {
            let batchLabel = batchLabelByID[rec.batchID] ?? ""
            let note = rec.events.last?.note ?? ""
            let time = rec.events.last?.at.formatted(date: .numeric, time: .shortened) ?? ""
            lines.append([
                esc(batchLabel),
                esc(rec.sheetName),
                esc(String(rec.originalRowNumber)),
                esc(rec.domain.labelZh),
                esc(queryStatusLabel(rec.status)),
                esc(note),
                esc(time)
            ].joined(separator: ","))
        }
        do {
            let bom = Data([0xEF, 0xBB, 0xBF])
            let body = Data(lines.joined(separator: "\n").utf8)
            try (bom + body).write(to: url, options: .atomic)
            appState.showToast("已导出项目质疑台账", severity: .ok)
        } catch {
            appState.showToast(error.localizedDescription, severity: .p0)
        }
    }
}
