import AppKit
import MedDRACore
import SwiftUI

/// ⌘2 快捷编码: paste multi-line verbatims (optional `\tDOMAIN`), instantly get LLT / PT / primary SOC.
struct QuickCodeView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    @State private var inputFocused: Bool = false
    @State private var focusLineRequest: (line: Int, nonce: UUID)? = nil
    @State private var selectedRowID: String? = nil
    @State private var showInspector = false
    @State private var inspectorDragStart: Double? = nil
    @State private var aiRequestingID: String? = nil

    static func parseLineNumber(from error: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"第\s*(\d+)\s*行"#),
              let match = regex.firstMatch(in: error, range: NSRange(error.startIndex..., in: error)),
              let range = Range(match.range(at: 1), in: error),
              let num = Int(error[range]), num >= 1 else {
            return nil
        }
        return num
    }

    /// Computes exact UTF-16 NSRange for a 1-based physical line (counting blank lines, matching QuickCoding).
    static func physicalLineRange(line: Int, in text: String) -> NSRange? {
        guard line >= 1 else { return nil }
        let nsText = text as NSString
        var currentLine = 1
        var lineStart = 0
        var i = 0
        let length = nsText.length
        while i < length {
            let ch = nsText.character(at: i)
            let isCRLF = (ch == 0x000D && i + 1 < length && nsText.character(at: i + 1) == 0x000A)
            let isNewline = (ch == 0x000A || ch == 0x000D)
            if isNewline {
                if currentLine == line {
                    return NSRange(location: lineStart, length: i - lineStart)
                }
                i += isCRLF ? 2 : 1
                lineStart = i
                currentLine += 1
            } else {
                i += 1
            }
        }
        if currentLine == line {
            return NSRange(location: lineStart, length: length - lineStart)
        }
        return nil
    }

    private var lineCount: Int {
        appState.quickInputText.split(whereSeparator: \.isNewline).filter {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader {
                HStack(spacing: 10) {
                    Text("快捷编码")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .fixedSize(horizontal: true, vertical: false)

                    CleanDropdownButton {
                        ForEach([CodingType.ae, .mh, .sh, .pr, .allergy, .ds, .other], id: \.self) { domain in
                            Button {
                                appState.quickDomain = domain
                            } label: {
                                HStack {
                                    Text(domain.labelZh)
                                    if appState.quickDomain == domain { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        ToolbarDropdownLabel(title: "默认分类：\(appState.quickDomain.labelZh)")
                    }
                    .accessibilityIdentifier("quick.domainPicker")

                    if !appState.isAIConfigured {
                        AIUnconfiguredBadge(
                            text: "未配置 AI · 仅本地词典匹配",
                            compact: false,
                            height: AppPalette.toolbarControlHeight,
                            accessibilityID: "quick.aiUnconfiguredBadge",
                            helpText: "点击前往设置配置 AI 辅助"
                        ) {
                            appState.openAISettings()
                        }
                    }
                }
            } trailing: {
                HStack(spacing: 8) {
                    SecondaryActionButton(title: "读取剪贴板", icon: "doc.on.clipboard") {
                        if let text = NSPasteboard.general.string(forType: .string) {
                            appState.quickInputText = text
                        }
                    }
                    .accessibilityIdentifier("quick.paste")

                    SecondaryActionButton(title: "复制表格结果", icon: "doc.on.doc", isEnabled: !appState.quickRows.isEmpty && appState.quick != nil) {
                        Task {
                            guard let quick = appState.quick else { return }
                            let tsv = await quick.tsv()
                            appState.copyToPasteboard(tsv, toastMessage: "已复制 \(appState.quickRows.count) 行表格结果")
                        }
                    }
                    .help("制表符分隔，可直接粘贴至 Excel")
                    .accessibilityIdentifier("quick.copyTSV")

                    PrimaryActionButton(
                        title: appState.isRunningQuick ? "编码中…" : "开始编码",
                        icon: "bolt.fill",
                        isEnabled: lineCount > 0 && !appState.isRunningQuick && !appState.isSwitchingRelease
                    ) {
                        runQuickCoding()
                    }
                    .accessibilityIdentifier("quick.run")
                }
            }

            GeometryReader { outerGeo in
                let maxInspW = min(460.0, max(300.0, Double(outerGeo.size.width) - 640.0))
                let effInspW = min(max(300.0, appState.codingInspectorWidth), maxInspW)

                HStack(spacing: 0) {
                    inputPane
                        .frame(width: 280)
                        .padding(.leading, AppPalette.outerPadding)
                        .padding(.bottom, AppPalette.outerPadding)

                    resultPane
                        .padding(.leading, 10)
                        .padding(.trailing, showInspector ? 0 : AppPalette.outerPadding)
                        .padding(.bottom, AppPalette.outerPadding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if showInspector {
                        SplitResizeHandle(
                            onDrag: { delta in
                                if inspectorDragStart == nil { inspectorDragStart = effInspW }
                                if let start = inspectorDragStart {
                                    appState.codingInspectorWidth = min(max(300, start - Double(delta)), maxInspW)
                                }
                            },
                            onEnd: {
                                inspectorDragStart = nil
                                appState.savePreferences()
                            }
                        )
                        .padding(.bottom, AppPalette.outerPadding)

                        TermInspectorView(
                            appState: appState,
                            showCloseButton: true,
                            onClose: {
                                withAnimation(.easeOut(duration: 0.14)) { showInspector = false }
                                selectedRowID = nil
                            }
                        )
                        .frame(width: effInspW)
                        .padding(.trailing, AppPalette.outerPadding)
                        .padding(.bottom, AppPalette.outerPadding)
                    }
                }
            }
        }
        .sheet(item: $appState.quickRecodeTarget) { target in
            RecodeSheet(appState: appState, target: target)
                .environment(\.palette, palette)
                .preferredColorScheme(appState.preferredColorScheme)
                .sheetToastOverlay(appState: appState)
        }
    }

    private var inputPane: some View {
        DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("粘贴原话")
                        .font(AppPalette.compactFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    if lineCount > 0 {
                        Text("\(lineCount) 行")
                            .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.textAccentHover)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(palette.primaryTint, in: Capsule())
                    }
                    Spacer()
                    if appState.quickInputText.isEmpty {
                        GhostActionButton("填入示例", tint: palette.textAccent) {
                            appState.quickInputText = "头痛\n血小板升高\n恶心呕吐\n白细胞升高\n阑尾切除术\tSH\n高血压\tMH"
                            focusLineRequest = (1, UUID())
                        }
                    } else {
                        GhostActionButton("清空", tint: palette.inkMuted) {
                            appState.quickInputText = ""
                            appState.quickRows = []
                            appState.quick = nil
                            appState.quickError = nil
                            selectedRowID = nil
                            showInspector = false
                        }
                    }
                }

                let editorShape = RoundedRectangle(cornerRadius: AppPalette.formControlRadius, style: .continuous)
                QuickCodeTextEditor(
                    text: $appState.quickInputText,
                    isFocused: $inputFocused,
                    focusLineRequest: focusLineRequest,
                    palette: palette
                )
                .padding(4)
                .background(palette.dataSubtle, in: editorShape)
                .overlay(
                    editorShape.strokeBorder(inputFocused ? palette.textAccent : palette.borderSubtle, lineWidth: inputFocused ? 1 : 0.85)
                )
                .overlay(alignment: .topLeading) {
                    if appState.quickInputText.isEmpty {
                        Text("每行一条原话\n按 Tab 键分隔第 2 列可填英文分类代码，如：\n阑尾切除术\tSH  （手术史）\n高血压\tMH  （既往病史）")
                            .font(AppPalette.compactFont())
                            .lineSpacing(4)
                            .foregroundStyle(palette.inkMuted)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                }

                if let err = appState.quickError {
                    let lineNum = Self.parseLineNumber(from: err)
                    Button {
                        focusLineRequest = (lineNum ?? 1, UUID())
                    } label: {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(err)
                                    .font(AppPalette.microFont(weight: .medium))
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(lineNum.map { "点击选中并聚焦第 \($0) 行修正" } ?? "点击回到输入框定位修正")
                                    .font(.system(size: 10, weight: .medium))
                                    .opacity(0.85)
                            }
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(palette.semantic(.p0).fg)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.semantic(.p0).bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous).strokeBorder(palette.semantic(.p0).border, lineWidth: 0.85))
                    }
                    .buttonStyle(.plain)
                }

                Text("支持按原序复制表格结果，直接粘贴至 Excel。")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
            }
            .padding(12)
        }
    }

    private var resultPane: some View {
        DataReadingSurface(cornerRadius: AppPalette.radiusLG) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("#").frame(width: 28, alignment: .trailing)
                    Text("原话 / 域").frame(minWidth: 160, maxWidth: 230, alignment: .leading)
                    Text("LLT / PT · 主 SOC").frame(maxWidth: .infinity, alignment: .leading)
                    Text("状态 / 来源").frame(width: 112, alignment: .leading)
                    Text("操作").frame(width: 196, alignment: .trailing)
                }
                .font(AppPalette.compactFont(weight: .semibold))
                .foregroundStyle(palette.inkMuted)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(palette.dataSubtle)

                Divider().overlay(palette.borderSubtle)

                if appState.isRunningQuick && appState.quickRows.isEmpty {
                    SkeletonRowsPlaceholder(rowCount: 6, compact: false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else if appState.quickRows.isEmpty {
                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(palette.inkMuted)
                        Text("粘贴多行原话，秒出 LLT / PT / 主 SOC")
                            .font(AppPalette.sectionFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(appState.quickRows.enumerated()), id: \.offset) { idx, row in
                                quickRowView(index: idx, row: row)
                                if idx < appState.quickRows.count - 1 {
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func quickRowView(index: Int, row: CodingRowSummary) -> some View {
        let isSelected = selectedRowID == row.id && showInspector
        let lltText = row.llt.map { name -> String in
            if appState.language == .en && !name.secondary.isEmpty { return name.secondary }
            return name.primary
        }

        return HStack(spacing: 10) {
            Text("\(index + 1)")
                .font(AppPalette.codeFont(size: 11))
                .foregroundStyle(isSelected ? palette.inkBody : palette.inkMuted)
                .frame(width: 28, alignment: .trailing)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.rawTerm)
                    .font(AppPalette.bodyFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                Text(row.domain.shortBadge)
                    .font(AppPalette.codeFont(size: 10, weight: .semibold))
                    .foregroundStyle(isSelected ? palette.inkBody : palette.inkMuted)
            }
            .frame(minWidth: 160, maxWidth: 230, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let llt = row.llt, let title = lltText {
                        Button {
                            inspectQuickRow(row)
                        } label: {
                            Text(title)
                                .font(AppPalette.bodyFont(weight: .medium))
                                .foregroundStyle(isSelected ? palette.textAccentHover : palette.textAccent)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)

                        CodeChip(code: llt.code) {
                            appState.copyToPasteboard(String(llt.code), toastMessage: "已复制代码 \(String(llt.code))")
                        }
                    } else {
                        let missingText = (!appState.isAIConfigured && row.triage == .aiPending)
                            ? "待人工确认"
                            : (row.source.isEmpty ? "未命中" : row.source)
                        Text(missingText)
                            .font(AppPalette.compactFont())
                            .foregroundStyle(!appState.isAIConfigured && row.triage == .aiPending ? palette.inkBody : (row.risk == .p0 ? palette.semantic(.p0).fg : palette.semantic(.p1).fg))
                            .lineLimit(1)
                    }
                }
                if let pt = row.pt {
                    let ptName = (appState.language == .en && !pt.secondary.isEmpty) ? pt.secondary : pt.primary
                    let socName = row.soc.map { MedDRASOCShortNames.shortName(code: $0.code, zh: $0.primary, en: $0.secondary, language: appState.language) } ?? ""
                    Text("PT \(ptName)\(socName.isEmpty ? "" : " · \(socName)")")
                        .font(AppPalette.microFont())
                        .foregroundStyle(isSelected ? palette.inkBody : palette.inkMuted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if aiRequestingID == row.id {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("辨析中").font(AppPalette.microFont()).foregroundStyle(palette.inkMuted)
                    }
                } else if row.status == .matched {
                    if row.sourceKind == .aiMatch {
                        SeverityBadge(severity: .p3, text: row.source)
                    } else if row.sourceKind == .saved || row.sourceKind == .inherited {
                        SeverityBadge(severity: .ok, text: row.source)
                    } else {
                        Text("")
                    }
                } else if row.status == .adjusted {
                    SeverityBadge(severity: .p2, text: "已调整")
                } else if row.status == .query {
                    SeverityBadge(severity: .p1, text: "待质疑")
                } else if row.status == .ignored {
                    Text("已忽略").font(AppPalette.microFont()).foregroundStyle(palette.inkMuted)
                } else {
                    if !appState.isAIConfigured && row.triage == .aiPending {
                        Button {
                            openQuickRecode(for: row)
                        } label: {
                            AIUnconfiguredBadge(text: "待人工确认", compact: true, height: 22)
                        }
                        .buttonStyle(.plain)
                        .help("未配置 AI，请人工确认或修改编码")
                    } else {
                        let cleanSource = CodingSourceDisplay.label(row)
                        Button {
                            openQuickRecode(for: row)
                        } label: {
                            SeverityBadge(severity: row.risk.severity, text: cleanSource.isEmpty ? "需关注" : cleanSource)
                        }
                        .buttonStyle(.plain)
                        .help("点击修改编码")
                    }
                }
            }
            .frame(width: 112, alignment: .leading)

            HStack(spacing: 4) {
                if canRequestQuickAI(row) {
                    if appState.isAIConfigured {
                        GhostActionButton("AI 辨析", icon: "sparkles", isEnabled: aiRequestingID != row.id) {
                            requestQuickAI(for: row)
                        }
                    } else {
                        Button {
                            appState.openAISettings()
                        } label: {
                            Text("需配置 AI")
                                .font(AppPalette.microFont(weight: .medium))
                                .foregroundStyle(palette.inkBody)
                                .padding(.horizontal, 7)
                                .frame(height: 24)
                                .background(palette.dataSubtle, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.85))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(NonDimmingPlainButtonStyle())
                        .help("未配置 AI，点击前往设置")
                        .accessibilityIdentifier("quick.row.aiNeedsConfig")
                    }
                }
                GhostActionButton("改码") {
                    openQuickRecode(for: row)
                }
                GhostActionButton("存入决策库", isEnabled: canSaveQuickDecision(row)) {
                    saveQuickDecision(for: row, toGlobal: false)
                }
            }
            .frame(width: 196, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
        .background(isSelected ? palette.rowSelected : (index % 2 == 1 ? palette.dataSubtle.opacity(0.35) : palette.dataSurface))
        .contentShape(Rectangle())
        .contextMenu {
            let canRequestAI = canRequestQuickAI(row)
            Button("修改编码…") {
                openQuickRecode(for: row)
            }
            Button(appState.isAIConfigured ? "发起 AI 辅助辨析" : "发起 AI 辅助辨析（需配置 AI）") {
                requestQuickAI(for: row)
            }
            .disabled(!canRequestAI)
            Button(appState.selectedProject != nil ? "存入当前项目决策库" : "存入决策库") {
                saveQuickDecision(for: row, toGlobal: false)
            }
            .disabled(!canSaveQuickDecision(row))
            if appState.selectedProject != nil {
                Button("存入全局通用决策库") {
                    saveQuickDecision(for: row, toGlobal: true)
                }
                .disabled(!canSaveQuickDecision(row))
            }
            Divider()
            Button("查看详情") {
                inspectQuickRow(row)
            }
            .disabled(row.llt == nil)
            Button("在 5 级树中定位") {
                if let code = row.llt?.code, let term = appState.activeReader?.term(code: code, level: .llt) {
                    appState.navigate(to: .term(term), from: .locateInTree)
                }
            }
            .disabled(row.llt == nil)
            Divider()
            if let code = row.llt?.code {
                Button("复制 8 位编码 (\(String(code)))") {
                    appState.copyToPasteboard(String(code), toastMessage: "已复制代码 \(String(code))")
                }
            }
            Button("复制原话与编码") {
                appState.copyToPasteboard(formatVerbatimAndCoding(row), toastMessage: "已复制原话与编码")
            }
            if let code = row.llt?.code, let term = appState.activeReader?.term(code: code, level: .llt) {
                Button("复制 PT · LLT · SOC") {
                    let path = appState.activeReader?.pathsPage(for: term, offset: 0, limit: 1).items.first
                    appState.copyToPasteboard(formatTermSummary(term: term, path: path), toastMessage: "已复制 PT · LLT · SOC")
                }
            }
        }
    }

    private func inspectQuickRow(_ row: CodingRowSummary) {
        guard let llt = row.llt else { return }
        if selectedRowID == row.id && showInspector {
            withAnimation(.easeOut(duration: 0.14)) { showInspector = false }
            selectedRowID = nil
        } else if let term = appState.activeReader?.term(code: llt.code, level: .llt) {
            selectedRowID = row.id
            appState.inspect(term: term)
            withAnimation(.easeOut(duration: 0.16)) { showInspector = true }
        }
    }

    private func canRequestQuickAI(_ row: CodingRowSummary) -> Bool {
        row.risk != .p0
            && row.risk != .p1
            && row.sourceKind != .compound
            && row.sourceKind != .nonCurrent
            && row.sourceKind != .saved
            && row.sourceKind != .ambiguous
            && row.sourceKind != .manual
            && row.sourceKind != .inherited
            && (row.status == .matched || row.status == .attention)
    }

    private func requestQuickAI(for row: CodingRowSummary) {
        guard let quick = appState.quick else { return }
        let isManuallyResolved = row.status == .adjusted
            || row.status == .query
            || row.status == .ignored
            || row.sourceKind == .manual
            || row.sourceKind == .inherited
        if isManuallyResolved {
            appState.showToast("该条已人工处置，未发起 AI 辨析", severity: .p2)
            return
        }
        guard appState.isAIConfigured else {
            appState.openAISettings()
            return
        }
        aiRequestingID = row.id
        let client = appState.aiClient
        Task {
            do {
                let delta = try await quick.session.requestAI(id: row.id, client: client)
                let updated = await quick.rows()
                await MainActor.run {
                    if appState.quick?.session === quick.session {
                        appState.quickRows = updated
                    }
                    aiRequestingID = nil
                    if let delta {
                        let codeSuffix = delta.row.llt.map { "（LLT \($0.code)）" } ?? ""
                        appState.showToast("已更新 AI 建议：\(row.rawTerm)\(codeSuffix)", severity: .ok)
                    } else {
                        let latest = updated.first(where: { $0.id == row.id }) ?? row
                        let latestResolved = latest.status == .adjusted
                            || latest.status == .query
                            || latest.status == .ignored
                            || latest.sourceKind == .manual
                            || latest.sourceKind == .inherited
                        if latestResolved {
                            appState.showToast("该条已人工处置，未发起 AI 辨析", severity: .p2)
                        } else {
                            appState.showToast("未获得可用 AI 建议：\(row.rawTerm)", severity: .p2)
                        }
                    }
                }
            } catch LLMClient.Failure.confirmation {
                await MainActor.run {
                    aiRequestingID = nil
                    appState.handleColdLoadConfirmation {
                        self.requestQuickAI(for: row)
                    }
                }
            } catch {
                await MainActor.run {
                    aiRequestingID = nil
                    appState.showToast(error.localizedDescription, severity: .p1)
                }
            }
        }
    }

    private func runQuickCoding() {
        appState.quickError = nil
        appState.isRunningQuick = true
        let text = appState.quickInputText
        let domain = appState.quickDomain
        Task {
            do {
                let rows = try await appState.runQuick(text, domain: domain)
                appState.quickRows = rows
            } catch is CancellationError {
                // ignore
            } catch {
                let message = error.localizedDescription
                appState.quickError = message
                if let lineNum = Self.parseLineNumber(from: message) {
                    focusLineRequest = (lineNum, UUID())
                }
            }
            appState.isRunningQuick = false
        }
    }

    private func openQuickRecode(for row: CodingRowSummary) {
        guard let quick = appState.quick else { return }
        Task {
            let detail = try? await quick.session.detail(id: row.id)
            await MainActor.run {
                appState.quickRecodeTarget = RecodeTarget(
                    termID: row.id,
                    rawTerm: row.rawTerm,
                    codingType: row.domain,
                    decision: detail?.item.decision,
                    suggestion: detail?.item.suggestion,
                    initialLLTCode: row.llt?.code,
                    titleOverride: "修改编码",
                    onSaveOverride: { lltCode, ptCode, note in
                        do {
                            _ = try await quick.session.applyDecision(
                                termID: row.id,
                                input: DecisionInput(state: .modified, lltCode: lltCode, ptCode: ptCode, note: note)
                            )
                            let updated = await quick.rows()
                            await MainActor.run {
                                appState.quickRows = updated
                                appState.showToast("已修改为 LLT \(String(lltCode))", severity: .ok)
                            }
                            return true
                        } catch {
                            await MainActor.run {
                                appState.showToast(error.localizedDescription, severity: .p0)
                            }
                            return false
                        }
                    }
                )
            }
        }
    }

    private func canSaveQuickDecision(_ row: CodingRowSummary) -> Bool {
        guard let llt = row.llt else { return false }
        guard row.risk != .p0 && row.sourceKind != .nonCurrent && row.sourceKind != .conflict && row.sourceKind != .compound else {
            return false
        }
        guard !ClinicalLinguistics.normalize(row.rawTerm).isEmpty else { return false }
        if let reader = appState.activeReader {
            return reader.term(code: llt.code, level: .llt)?.current == true
        }
        return true
    }

    private func saveQuickDecision(for row: CodingRowSummary, toGlobal: Bool) {
        guard canSaveQuickDecision(row) else { return }
        Task {
            do {
                guard case .saved = try await appState.saveQuickDecision(row,toGlobal:toGlobal) else { return }
                await MainActor.run {
                    appState.notifyDecisionStoreChanged()
                    let scopeLabel = toGlobal ? "全局通用决策库" : (appState.selectedProject.map { "项目 \($0.studyCode) 决策库" } ?? "决策库")
                    appState.showToast("已存入\(scopeLabel)：\(row.rawTerm)", severity: .ok)
                }
            } catch {
                await MainActor.run {
                    appState.showToast(error.localizedDescription, severity: .p0)
                }
            }
        }
    }
}

/// AppKit text editor supporting physical line selection, scroll-to-visible, and find-indicator highlight.
struct QuickCodeTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var focusLineRequest: (line: Int, nonce: UUID)?
    let palette: AppPalette

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let tv = NSTextView()
        tv.delegate = context.coordinator
        tv.isEditable = true
        tv.isSelectable = true
        tv.allowsUndo = true
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.font = .systemFont(ofSize: 13)
        tv.textColor = palette.nsInkPrimary
        tv.insertionPointColor = palette.nsInkPrimary
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        tv.defaultParagraphStyle = para
        tv.typingAttributes = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: palette.nsInkPrimary, .paragraphStyle: para]
        tv.string = text

        scroll.documentView = tv
        context.coordinator.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        tv.textColor = palette.nsInkPrimary
        tv.insertionPointColor = palette.nsInkPrimary
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4
        tv.typingAttributes = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: palette.nsInkPrimary, .paragraphStyle: para]
        if tv.string != text && !tv.hasMarkedText() {
            let sel = tv.selectedRange()
            tv.string = text
            let maxLoc = (text as NSString).length
            tv.setSelectedRange(NSRange(location: min(sel.location, maxLoc), length: 0))
        }
        if let req = focusLineRequest, req.nonce != context.coordinator.lastFocusNonce {
            context.coordinator.lastFocusNonce = req.nonce
            DispatchQueue.main.async {
                tv.window?.makeFirstResponder(tv)
                if let range = QuickCodeView.physicalLineRange(line: req.line, in: tv.string) {
                    tv.setSelectedRange(range)
                    tv.scrollRangeToVisible(range)
                    tv.showFindIndicator(for: range)
                }
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: QuickCodeTextEditor
        weak var textView: NSTextView?
        var lastFocusNonce: UUID? = nil

        init(parent: QuickCodeTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView, !tv.hasMarkedText() else { return }
            parent.text = tv.string
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.isFocused = true
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.isFocused = false
        }
    }
}
