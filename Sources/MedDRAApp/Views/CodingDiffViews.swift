import MedDRACore
import SwiftUI

// MARK: - Baseline Summary Bar (LG-01 opaque reading surface, LG-02 zero colored edge bars)

struct CodingBaselineSummaryBar: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let diffSummary: CodingDiffSummary
    let boundVersion: String
    let isLocked: Bool

    private var isChangesOnly: Bool { appState.coding.diffFilter == .changesOnly }

    var body: some View {
        let matchMode = appState.coding.baselineMatchMode ?? .termMatched
        DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        baselineIdentityCluster(matchMode: matchMode)
                        Spacer(minLength: 6)
                        baselineActionCluster(matchMode: matchMode)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        baselineIdentityCluster(matchMode: matchMode)
                        HStack(spacing: 6) {
                            baselineActionCluster(matchMode: matchMode)
                            Spacer(minLength: 0)
                        }
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        diffCountCapsules
                        Spacer(minLength: 6)
                        skippedRatioText
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            diffCountCapsules
                        }
                        skippedRatioText
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .accessibilityIdentifier("coding.diff.summaryBar")
    }

    private func baselineIdentityCluster(matchMode: DiffMatchMode) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.left.arrow.right.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(palette.textAccent)
            Text("切库基线：")
                .font(AppPalette.compactFont(weight: .medium))
                .foregroundStyle(palette.inkMuted)
                .fixedSize(horizontal: true, vertical: false)
            Text(diffSummary.baselineSourceName)
                .font(AppPalette.compactFont(weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(diffSummary.baselineSourceName)
            if let ver = diffSummary.baselineDictionaryVersion, !ver.isEmpty {
                if ver == boundVersion {
                    SeverityBadge(severity: .p3, text: "基线 v\(ver)")
                } else {
                    SeverityBadge(severity: .p2, text: "跨版 v\(ver) → v\(boundVersion)")
                }
            }
            SeverityBadge(
                severity: matchMode.severity,
                text: matchMode.badgeZh,
                icon: matchMode.iconName
            )
            .help(matchMode.helpZh)
        }
        .layoutPriority(1)
    }

    private func baselineActionCluster(matchMode: DiffMatchMode) -> some View {
        HStack(spacing: 6) {
            Button {
                let next: DiffFilter = isChangesOnly ? .all : .changesOnly
                Task { await appState.coding.setDiffFilter(next, language: appState.language) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isChangesOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11, weight: .semibold))
                    Text("仅看变动与冲突")
                        .font(AppPalette.microFont(weight: isChangesOnly ? .semibold : .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(isChangesOnly ? palette.textAccentHover : palette.inkBody)
                .padding(.horizontal, 8.5)
                .frame(height: 26)
                .background(isChangesOnly ? palette.rowSelected : palette.dataSubtle, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(isChangesOnly ? palette.primary.opacity(0.55) : palette.borderSubtle, lineWidth: 0.9)
                )
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .help("跳过未变更沿用项，仅保留变动、冲突与新增行")
            .accessibilityIdentifier("coding.diff.changesOnlyToggle")

            SecondaryActionButton(
                title: appState.coding.isApplyingInherited
                    ? "沿用中…"
                    : "沿用上轮签核 (\(diffSummary.eligible))",
                icon: "checkmark.shield",
                compact: true,
                tint: diffSummary.eligible > 0 && !isLocked ? palette.semantic(.ok).fg : nil,
                isEnabled: !isLocked && diffSummary.eligible > 0 && !appState.coding.isBaselineBusy
            ) {
                appState.presentInheritConfirmation(scope: .allEligible)
            }
            .accessibilityIdentifier("coding.diff.applyInherited")

            GhostActionButton(
                "清除基线",
                icon: "xmark",
                tint: palette.inkMuted,
                help: "退出基线比对视图，恢复常规审阅",
                isEnabled: !appState.coding.isBaselineBusy
            ) {
                appState.clearBaselineComparison()
            }
            .accessibilityIdentifier("coding.diff.clearBaseline")
        }
    }

    private var diffCountCapsules: some View {
        HStack(spacing: 6) {
            diffCapsule(
                filter: .all,
                label: "全部",
                countText: "\(diffSummary.total)",
                severity: nil
            )
            diffCapsule(
                filter: .unchangedInherited,
                label: diffSummary.inherited > 0 ? "未变更(已沿用 \(diffSummary.inherited))" : "未变更可沿用",
                countText: "\(diffSummary.unchangedInherited)",
                severity: .ok
            )
            diffCapsule(
                filter: .added,
                label: "本轮新增",
                countText: "\(diffSummary.added)",
                severity: .p3
            )
            diffCapsule(
                filter: .modifiedVerbatim,
                label: "原话/字段变更",
                countText: "\(diffSummary.modifiedVerbatim)",
                severity: .p2
            )
            diffCapsule(
                filter: .dictionaryConflict,
                label: "词典升级冲突",
                countText: "\(diffSummary.dictionaryConflict)",
                severity: .p0
            )
        }
    }

    private func diffCapsule(filter: DiffFilter, label: String, countText: String, severity: SeverityLevel?) -> some View {
        let active = appState.coding.diffFilter == filter
        let tintColor = severity.map { palette.semantic($0).fg } ?? palette.textAccent
        return Button {
            let next: DiffFilter = (filter != .all && active) ? .all : filter
            Task { await appState.coding.setDiffFilter(next, language: appState.language) }
        } label: {
            HStack(spacing: 4) {
                if let severity {
                    Circle()
                        .fill(palette.semantic(severity).fg)
                        .frame(width: 6, height: 6)
                }
                Text(label)
                    .font(AppPalette.microFont(weight: active ? .semibold : .medium))
                    .lineLimit(1)
                Text(countText)
                    .font(AppPalette.codeFont(size: 10.5, weight: .semibold))
                    .foregroundStyle(active ? tintColor : palette.inkMuted)
            }
            .foregroundStyle(active ? palette.inkPrimary : palette.inkBody)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3.5)
            .background(active ? (severity.map { palette.semantic($0).bg } ?? palette.rowSelected) : palette.dataSubtle, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(active ? tintColor.opacity(0.55) : palette.borderSubtle, lineWidth: 0.85)
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("coding.diff.filter.\(filter.rawValue)")
    }

    private var skippedRatioText: some View {
        let skippedPct = Int((diffSummary.skippedFraction * 100.0).rounded())
        let text: String
        let color: Color
        if diffSummary.inherited > 0 {
            let tail = diffSummary.eligible > 0 ? " · 尚余 \(diffSummary.eligible) 条可沿用" : ""
            text = "已跳过 \(skippedPct)% 沿用项（\(diffSummary.inherited)/\(diffSummary.total)）\(tail)"
            color = palette.semantic(.ok).fg
        } else if diffSummary.eligible > 0 {
            let potentialPct = diffSummary.total > 0
                ? Int((Double(diffSummary.eligible) / Double(diffSummary.total) * 100.0).rounded())
                : 0
            text = "可跳过 \(potentialPct)% 沿用项（已沿用 0%）"
            color = palette.inkBody
        } else {
            text = "已跳过 0% · 全部须人工复核"
            color = palette.inkMuted
        }
        return Text(text)
            .font(AppPalette.codeFont(size: 11, weight: .medium))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Restored Draft Inherited Notice Bar (when no live baseline is loaded)

struct CodingDraftInheritedNoticeBar: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState

    private var isChangesOnly: Bool { appState.coding.diffFilter == .changesOnly }

    var body: some View {
        DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.semantic(.ok).fg)
                Text("当前草稿含 \(appState.coding.inheritedDecisionCount) 条「沿用上轮签核」记录 · 如需查看原话变动与词典冲突明细，请重新导入上轮基线")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkBody)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Button {
                    let next: DiffFilter = isChangesOnly ? .all : .changesOnly
                    Task { await appState.coding.setDiffFilter(next, language: appState.language) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isChangesOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                            .font(.system(size: 11))
                        Text("仅看变动与冲突")
                            .font(AppPalette.microFont(weight: isChangesOnly ? .semibold : .medium))
                    }
                    .foregroundStyle(isChangesOnly ? palette.textAccentHover : palette.inkBody)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(isChangesOnly ? palette.rowSelected : palette.dataSurface, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(isChangesOnly ? palette.primary.opacity(0.5) : palette.borderSubtle, lineWidth: 0.85)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
    }
}

// MARK: - Inline Row Comparison Detail Strip (LG-02: rounded card + 1px border, zero side bars)

struct CodingDiffDetailStrip: View {
    @Environment(\.palette) private var palette
    let model: CodingRowDisplayModel
    let diff: CodingDiff
    let info: CodingDiffDisplayInfo?
    let language: TermLanguage
    let leadingIndent: CGFloat

    static func shouldShow(for model: CodingRowDisplayModel, diff: CodingDiff) -> Bool {
        switch diff.category {
        case .dictionaryConflict, .modifiedVerbatim:
            return true
        case .added:
            return diff.inheritedOccurrenceCount > 0
        case .unchangedInherited:
            return model.decision.inheritedFromBaseline && model.decision.lltCode != diff.previousLLTCode
        }
    }

    var body: some View {
        let severity = resolvedSeverity
        let style = palette.semantic(severity)
        let shape = RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)

        VStack(alignment: .leading, spacing: 5) {
            if diff.category == .dictionaryConflict {
                conflictContent(style: style)
            } else if diff.category == .modifiedVerbatim {
                modifiedContent(style: style)
            } else if diff.category == .added && diff.inheritedOccurrenceCount > 0 {
                partialAddedContent(style: style)
            } else if model.decision.inheritedFromBaseline && model.decision.lltCode != diff.previousLLTCode {
                recompareMismatchContent(style: style)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.bg.opacity(palette.isDark ? 0.56 : 0.72), in: shape)
        .overlay(shape.strokeBorder(style.border, lineWidth: 0.85))
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 7)
        .padding(.leading, leadingIndent)
    }

    private var resolvedSeverity: SeverityLevel {
        if diff.category == .unchangedInherited && model.decision.inheritedFromBaseline && model.decision.lltCode != diff.previousLLTCode {
            return .p2
        }
        return diff.category.severity
    }

    private var changedFieldsText: String {
        diff.changedFields.map(CodingDiffFieldLabels.labelZh(for:)).joined(separator: "、")
    }

    private func conflictContent(style: SemanticStyle) -> some View {
        let reasonText: String = {
            if let reason = diff.conflictReason {
                return reason.detailZh(
                    previousLLT: diff.previousLLTCode,
                    previousPT: diff.previousPTCode,
                    currentPT: diff.currentPTCode,
                    previousLLTName: info?.previousLLTTerm?.displayPrimary(language: language),
                    currentPTName: info?.currentPTTerm?.displayPrimary(language: language)
                )
            }
            return "上轮编码与当前词典层级不一致，须人工复核"
        }()

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                SeverityBadge(severity: .p0, text: "词典升级冲突 · 须复核", icon: "exclamationmark.triangle.fill")
                Text(reasonText)
                    .font(AppPalette.codeFont(size: 11, weight: .semibold))
                    .foregroundStyle(style.fg)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                if !diff.changedFields.isEmpty {
                    Text("另含变动：\(changedFieldsText)")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkBody)
                    Text("·")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                }
                Text("历史编码仅供核对参考，不替代当前候选且不可自动沿用。")
                    .font(AppPalette.microFont())
                    .foregroundStyle(palette.inkMuted)
            }
        }
    }

    private func modifiedContent(style: SemanticStyle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                SeverityBadge(severity: .p2, text: "原话/字段变更 · 须复核", icon: "exclamationmark.circle.fill")
                if !diff.changedFields.isEmpty {
                    Text("变动字段：\(changedFieldsText)")
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(style.fg)
                        .lineLimit(2)
                }
            }
            let hasPrevVerbatim: Bool = {
                guard let prev = diff.previousVerbatim, !prev.isEmpty else { return false }
                return diff.changedFields.contains("VERBATIM") || prev != model.rawTerm
            }()
            HStack(spacing: 6) {
                if hasPrevVerbatim, let prevVerbatim = diff.previousVerbatim {
                    HStack(spacing: 3) {
                        Text("上轮原话：")
                            .foregroundStyle(palette.inkMuted)
                        Text(prevVerbatim)
                            .foregroundStyle(palette.inkPrimary)
                            .fontWeight(.medium)
                    }
                    .font(AppPalette.microFont())
                }
                if hasPrevVerbatim && diff.previousLLTCode != nil {
                    Text("·")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                }
                if let prevLLT = diff.previousLLTCode {
                    priorCodeReferenceText(lltCode: prevLLT, ptCode: diff.previousPTCode)
                }
                if diff.addedOccurrenceCount > 0 {
                    if hasPrevVerbatim || diff.previousLLTCode != nil {
                        Text("·")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                    Text("另有新增 \(diff.addedOccurrenceCount) 处")
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.semantic(.p3).fg)
                }
            }
        }
    }

    private func partialAddedContent(style: SemanticStyle) -> some View {
        HStack(spacing: 8) {
            SeverityBadge(severity: .p3, text: "本轮部分新增 · 须复核", icon: "plus.circle.fill")
            Text("新增 \(diff.addedOccurrenceCount) 处 · 上轮已有 \(diff.inheritedOccurrenceCount) 处（含新增位置，禁止部分沿用）")
                .font(AppPalette.microFont(weight: .medium))
                .foregroundStyle(style.fg)
            if let prevLLT = diff.previousLLTCode {
                priorCodeReferenceText(lltCode: prevLLT, ptCode: diff.previousPTCode)
            }
        }
    }

    private func recompareMismatchContent(style: SemanticStyle) -> some View {
        HStack(spacing: 8) {
            SeverityBadge(severity: .p2, text: "基线编码差异 · 须复核", icon: "exclamationmark.circle.fill")
            Text("当前已沿用 LLT \(model.decision.lltCode.map { String($0) } ?? "—") 与新载入基线 LLT \(diff.previousLLTCode.map { String($0) } ?? "—") 不一致，请人工复核。")
                .font(AppPalette.codeFont(size: 10.5, weight: .medium))
                .foregroundStyle(style.fg)
        }
    }

    private func priorCodeReferenceText(lltCode: UInt32, ptCode: UInt32?) -> some View {
        let lltName = info?.previousLLTTerm?.displayPrimary(language: language)
        let lltLabel = lltName.flatMap { $0.isEmpty ? nil : " \($0)" } ?? ""
        let ptText = ptCode.map { " / PT \(String($0))" } ?? ""
        return Text("上轮参考：LLT \(String(lltCode))\(lltLabel)\(ptText)")
            .font(AppPalette.codeFont(size: 10.5, weight: .medium))
            .foregroundStyle(palette.inkBody)
            .lineLimit(1)
    }
}

// MARK: - Unified Confirmation Sheet for Baseline Inheritance (All / Selected)

struct BaselineInheritConfirmSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState

    var body: some View {
        let matchMode = appState.coding.baselineMatchMode ?? .termMatched
        let scope = appState.coding.inheritConfirmScope
        let totalBaseline = appState.coding.diffSummary?.total ?? 0
        let allEligibleCount = appState.coding.diffSummary?.eligible ?? 0
        let isSelectedScope: Bool
        let selectedIDs: [String]
        switch scope {
        case .allEligible:
            isSelectedScope = false
            selectedIDs = []
        case .selected(let ids):
            isSelectedScope = true
            selectedIDs = ids
        }

        let modelsByID = Dictionary(uniqueKeysWithValues: appState.coding.allCachedModels().map { ($0.id, $0) })
        let eligibleSelectedIDs: [String] = {
            guard isSelectedScope else { return [] }
            return selectedIDs.filter { id in
                guard let model = modelsByID[id],
                      let diff = appState.coding.diffs[id],
                      diff.category == .unchangedInherited,
                      model.decision.state == .pending,
                      let prevState = diff.previousState,
                      prevState == .accepted || prevState == .modified,
                      diff.inheritedOccurrenceCount == model.occurrenceCount else {
                    return false
                }
                return true
            }
        }()
        let ineligibleDetails: [(id: String, rawTerm: String, reason: String)] = {
            guard isSelectedScope else { return [] }
            let eligibleSet = Set(eligibleSelectedIDs)
            return selectedIDs.filter { !eligibleSet.contains($0) }.map { id in
                guard let model = modelsByID[id] else {
                    return (id: id, rawTerm: id, reason: "未在当前缓存中找到记录")
                }
                guard let diff = appState.coding.diffs[id] else {
                    return (id: id, rawTerm: model.rawTerm, reason: "未命中上轮基线，属于本轮新增或未配对项")
                }
                if diff.category == .dictionaryConflict {
                    return (id: id, rawTerm: model.rawTerm, reason: "词典升级冲突，须人工复核")
                }
                if diff.category == .modifiedVerbatim {
                    return (id: id, rawTerm: model.rawTerm, reason: "原话或临床字段已变更")
                }
                if diff.category == .added {
                    return (id: id, rawTerm: model.rawTerm, reason: "包含本轮新增位置")
                }
                if model.decision.state != .pending {
                    return (id: id, rawTerm: model.rawTerm, reason: "本轮已人工处置")
                }
                if diff.previousState != .accepted && diff.previousState != .modified {
                    return (id: id, rawTerm: model.rawTerm, reason: "上轮未签核或无实质人工依据")
                }
                return (id: id, rawTerm: model.rawTerm, reason: "存在新增位置，禁止部分沿用")
            }
        }()
        let eligibleSelectedCount = eligibleSelectedIDs.count
        let ineligibleSelectedCount = ineligibleDetails.count
        let canConfirm = isSelectedScope
            ? (eligibleSelectedCount > 0 && ineligibleSelectedCount == 0)
            : (allEligibleCount > 0)

        let titleText = isSelectedScope ? "确认沿用所选上轮签核编码" : "确认沿用上轮签核编码"
        let leadText = matchMode == .termMatched
            ? "当前上轮基线缺少受试者编号，系统仅按编码域与原始表述对齐，缺少受试者级核验依据，请二次确认后再沿用。"
            : "当前上轮基线已按受试者编号、编码域与事件编号逐条对齐核验，请确认本次沿用范围及核验口径。"
        let scopeLine: String = {
            if !isSelectedScope {
                return "· 本次范围：沿用未变更且未调整的 \(allEligibleCount) 条记录（当前基线共 \(totalBaseline) 条）；"
            }
            if ineligibleSelectedCount == 0 {
                return "· 本次范围：已勾选的 \(selectedIDs.count) 条选中记录（均未变更且未调整）；"
            }
            return "· 本次范围：已勾选 \(selectedIDs.count) 条选中记录（其中 \(eligibleSelectedCount) 条符合沿用条件，\(ineligibleSelectedCount) 条不符合沿用条件）；"
        }()
        let thirdLine = matchMode == .termMatched
            ? "· 若同一原词在不同受试者存在临床背景差异，请改为人工逐条核验。"
            : "· 已有人工审阅决定的记录不会被覆盖；沿用后仍可在工作表中逐条复核或改码。"
        let confirmTitle: String = {
            if !isSelectedScope {
                return "确认沿用 \(allEligibleCount) 条"
            }
            return ineligibleSelectedCount == 0
                ? "确认沿用所选 \(eligibleSelectedCount) 条"
                : "确认沿用所选 \(selectedIDs.count) 条"
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                SeverityBadge(severity: matchMode.severity, text: matchMode.badgeZh, icon: matchMode.iconName)
                Text(titleText)
                    .font(AppPalette.titleFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") { dismiss() }
            }

            Text(leadText)
                .font(AppPalette.bodyFont())
                .foregroundStyle(palette.inkBody)
                .fixedSize(horizontal: false, vertical: true)

            DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(scopeLine)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("· 新增项、原话或临床字段变更项、词典升级冲突项，以及无实质人工改码依据的复合事件均会自动跳过；仅上轮已由人工改码并保留实质审阅依据的复合事件才允许核验沿用。")
                        .fixedSize(horizontal: false, vertical: true)
                    Text(thirdLine)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkBody)
                .padding(12)
            }

            if isSelectedScope && ineligibleSelectedCount > 0 {
                let p1 = palette.semantic(.p1)
                let shape = RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(p1.fg)
                            .padding(.top, 1)
                        Text("多选沿用执行整批核验：当前勾选混入了 \(ineligibleSelectedCount) 条不符合沿用条件的记录，禁止部分沿用。点击任一条目可定位至工作表核对。")
                            .font(AppPalette.compactFont(weight: .medium))
                            .foregroundStyle(p1.fg)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(ineligibleDetails, id: \.id) { item in
                                Button {
                                    dismiss()
                                    appState.locateTermIDInActiveTable(item.id, severity: .p1)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.right.circle")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(p1.fg)
                                        Text(item.rawTerm)
                                            .font(AppPalette.microFont(weight: .semibold))
                                            .foregroundStyle(palette.inkPrimary)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text(item.reason)
                                            .font(AppPalette.microFont())
                                            .foregroundStyle(p1.fg)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(palette.dataSurface.opacity(0.85), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 112)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p1.bg, in: shape)
                .overlay(shape.strokeBorder(p1.border, lineWidth: 0.85))
            }

            HStack {
                if isSelectedScope && ineligibleSelectedCount > 0 && eligibleSelectedCount > 0 {
                    SecondaryActionButton(
                        title: "自动剔除不符合项并沿用其余 \(eligibleSelectedCount) 条",
                        icon: "line.3.horizontal.decrease.circle",
                        isEnabled: !appState.isCodingLocked && !appState.coding.isBaselineBusy
                    ) {
                        dismiss()
                        appState.coding.selectedRowIDs = Set(eligibleSelectedIDs)
                        appState.runApplySelectedInheritedDecisions(termIDs: eligibleSelectedIDs)
                    }
                    .accessibilityIdentifier("coding.inheritConfirm.autoFilterAndApply")
                }
                Spacer()
                SecondaryActionButton(title: "取消") { dismiss() }
                    .accessibilityIdentifier("coding.inheritConfirm.cancel")
                PrimaryActionButton(
                    title: confirmTitle,
                    icon: "checkmark.shield",
                    isEnabled: canConfirm && !appState.isCodingLocked && !appState.coding.isBaselineBusy
                ) {
                    dismiss()
                    if isSelectedScope {
                        appState.runApplySelectedInheritedDecisions(termIDs: selectedIDs)
                    } else {
                        appState.runApplyAllInheritedDecisions()
                    }
                }
                .accessibilityIdentifier("coding.inheritConfirm.confirm")
            }
        }
        .padding(20)
        .frame(width: 540)
        .background(palette.canvas)
        .accessibilityIdentifier("coding.inheritConfirm.sheet")
        .onAppear { appState.dismissToast() }
    }
}
