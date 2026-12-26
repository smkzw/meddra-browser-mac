import AppKit
import SwiftUI
import XCTest

@testable import MedDRAApp
@testable import MedDRACore

final class ContrastAuditTests: XCTestCase {
    private func linearize(_ c: CGFloat) -> Double {
        let v = Double(min(max(c, 0), 1))
        return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private func luminance(_ color: NSColor) -> Double {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        return 0.2126 * linearize(srgb.redComponent)
            + 0.7152 * linearize(srgb.greenComponent)
            + 0.0722 * linearize(srgb.blueComponent)
    }

    private func composite(_ fg: NSColor, over bg: NSColor) -> NSColor {
        let f = fg.usingColorSpace(.sRGB) ?? fg
        let b = bg.usingColorSpace(.sRGB) ?? bg
        let a = f.alphaComponent
        let r = f.redComponent * a + b.redComponent * (1 - a)
        let g = f.greenComponent * a + b.greenComponent * (1 - a)
        let bl = f.blueComponent * a + b.blueComponent * (1 - a)
        return NSColor(srgbRed: r, green: g, blue: bl, alpha: 1.0)
    }

    private func contrastRatio(_ fg: NSColor, over bg: NSColor) -> Double {
        let opaqueBg = composite(bg, over: .white)
        let opaqueFg = composite(fg, over: opaqueBg)
        let l1 = luminance(opaqueFg)
        let l2 = luminance(opaqueBg)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    func testAppPaletteWCAGContrastLightAndDark() {
        for scheme in [ColorScheme.light, .dark] {
            let p = AppPalette(scheme: scheme)
            let name = scheme == .dark ? "Dark" : "Light"

            let surface = NSColor(p.dataSurface)
            let subtle = NSColor(p.dataSubtle)
            let selected = composite(p.nsRowSelected, over: surface)
            let primaryTint = composite(p.nsPrimaryTint, over: surface)

            let pairs: [(String, NSColor, NSColor, Double)] = [
                ("inkPrimary/dataSurface", p.nsInkPrimary, surface, 4.5),
                ("inkBody/dataSurface", p.nsInkBody, surface, 4.5),
                ("inkMuted/dataSurface", p.nsInkMuted, surface, 4.5),
                ("inkPrimary/dataSubtle", p.nsInkPrimary, subtle, 4.5),
                ("inkBody/dataSubtle", p.nsInkBody, subtle, 4.5),
                ("inkMuted/dataSubtle", p.nsInkMuted, subtle, 4.5),
                ("inkPrimary/rowSelected", p.nsInkPrimary, selected, 4.5),
                ("inkBody/rowSelected", p.nsInkBody, selected, 4.5),
                ("nsSelectedSubLabel/rowSelected", p.nsSelectedSubLabel, selected, 4.5),
                ("textAccent/dataSurface", p.nsTextAccent, surface, 4.5),
                ("textAccent/dataSubtle", p.nsTextAccent, subtle, 4.5),
                ("textAccentHover/rowSelected", p.nsTextAccentHover, selected, 4.5),
                ("textAccentHover/primaryTint", p.nsTextAccentHover, primaryTint, 4.5),
                ("onPrimary/primary", NSColor(p.onPrimary), p.nsPrimary, 4.5),
                ("onPrimary/primaryGradientStart", NSColor(p.onPrimary), NSColor(p.primaryGradientStart), 4.5),
                ("onPrimary/primaryGradientEnd", NSColor(p.onPrimary), NSColor(p.primaryGradientEnd), 4.5),
                ("onPrimary/primaryHover", NSColor(p.onPrimary), NSColor(p.primaryHover), 4.5),
                ("primaryDisabledFg/Bg", p.nsPrimaryDisabledFg, p.nsPrimaryDisabledBg, 4.5),
                ("secondaryDisabledFg/Bg", p.nsSecondaryDisabledFg, p.nsSecondaryDisabledBg, 4.5),
                ("ghostDisabledFg/dataSurface", NSColor(p.ghostDisabledFg), surface, 4.5),
                ("ghostDisabledFg/dataSubtle", NSColor(p.ghostDisabledFg), subtle, 4.5),
                ("highlightFg/Bg", NSColor(p.highlightFg), NSColor(p.highlightBg), 4.5),
                ("modelChip.ok/primaryTint", p.nsSemantic(.ok).fg, primaryTint, 4.5),
                ("modelChip.p3/primaryTint", p.nsSemantic(.p3).fg, primaryTint, 4.5),
                ("modelChip.inkBody/primaryTint", p.nsInkBody, primaryTint, 4.5),
                ("modelChip.ok/dataSubtle", p.nsSemantic(.ok).fg, subtle, 4.5),
                ("modelChip.p3/dataSubtle", p.nsSemantic(.p3).fg, subtle, 4.5),
                ("modelChip.inkMuted/dataSubtle", p.nsInkMuted, subtle, 4.5)
            ]

            for (label, fg, bg, minRatio) in pairs {
                let ratio = contrastRatio(fg, over: bg)
                XCTAssertGreaterThanOrEqual(ratio, minRatio, "\(name) \(label) ratio=\(String(format: "%.2f", ratio))")
            }

            for sev in SeverityLevel.allCases {
                let s = p.nsSemantic(sev)
                let ratio = contrastRatio(s.fg, over: composite(s.bg, over: surface))
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name) semantic.\(sev) ratio=\(String(format: "%.2f", ratio))")
            }

            for lvl in TermLevel.allCases {
                let s = p.levelStyle(lvl)
                let ratio = contrastRatio(NSColor(s.fg), over: composite(NSColor(s.bg), over: surface))
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name) level.\(lvl) ratio=\(String(format: "%.2f", ratio))")
            }

            let smq = p.smqBadgeStyle
            let smqRatio = contrastRatio(NSColor(smq.fg), over: composite(NSColor(smq.bg), over: surface))
            XCTAssertGreaterThanOrEqual(smqRatio, 4.5, "\(name) SMQ ratio=\(String(format: "%.2f", smqRatio))")
        }
    }

    @MainActor
    func testTableRowViewsBlockEmphasizedBackgroundStyle() {
        let codingRow = CodingTableRepresentable.CodingTableRowView()
        codingRow.isSelected = true
        codingRow.isEmphasized = true
        XCTAssertEqual(codingRow.interiorBackgroundStyle, .normal)

        let auditRow = AuditTableRepresentable.AuditRowView()
        auditRow.isSelected = true
        auditRow.isEmphasized = true
        XCTAssertEqual(auditRow.interiorBackgroundStyle, .normal)
    }

    @MainActor
    func testLightActiveSelectedRowCellsRenderDarkGlyphPixels() {
        let aqua = NSAppearance(named: .aqua)!
        let palette = AppPalette(scheme: .light)

        func countDarkPixels(in view: NSView, rect: NSRect) -> Int {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                XCTFail("Failed to allocate bitmapImageRep")
                return 0
            }
            aqua.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: rep)
            }
            let scaleX = CGFloat(rep.pixelsWide) / max(view.bounds.width, 1)
            let scaleY = CGFloat(rep.pixelsHigh) / max(view.bounds.height, 1)
            let x0 = max(0, Int(floor(rect.minX * scaleX)))
            let x1 = min(rep.pixelsWide - 1, Int(ceil(rect.maxX * scaleX)))
            let y0 = max(0, Int(floor((view.bounds.height - rect.maxY) * scaleY)))
            let y1 = min(rep.pixelsHigh - 1, Int(ceil((view.bounds.height - rect.minY) * scaleY)))
            var darkCount = 0
            if x0 <= x1 && y0 <= y1 {
                for y in y0...y1 {
                    for x in x0...x1 {
                        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        let lum = 0.2126 * linearize(c.redComponent)
                            + 0.7152 * linearize(c.greenComponent)
                            + 0.0722 * linearize(c.blueComponent)
                        if lum < 0.35 {
                            darkCount += 1
                        }
                    }
                }
            }
            return darkCount
        }

        aqua.performAsCurrentDrawingAppearance {
            func makeHostWindow(width: CGFloat, height: CGFloat, content: NSView) -> NSWindow {
                let win = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                win.isReleasedWhenClosed = false
                win.appearance = aqua
                win.contentView = content
                content.layoutSubtreeIfNeeded()
                win.displayIfNeeded()
                return win
            }

            // 1. LLTCellView with codeButton "10000449" inside selected emphasized row
            let lltRow = CodingTableRepresentable.CodingTableRowView(frame: NSRect(x: 0, y: 0, width: 420, height: 54))
            lltRow.appearance = aqua
            lltRow.palette = palette
            lltRow.isSelected = true
            lltRow.isEmphasized = true

            let lltCell = CodingTableRepresentable.LLTCellView(frame: lltRow.bounds)
            lltCell.lltButton.text = "关节疼痛"
            lltCell.lltButton.baseColor = palette.nsInkPrimary
            lltCell.lltButton.hoverColor = palette.nsTextAccentHover
            lltCell.codeButton.isEnabled = true
            lltCell.codeButton.configure(
                title: "10000449",
                font: .monospacedSystemFont(ofSize: 11, weight: .medium),
                palette: palette,
                style: .codeChip
            )
            lltCell.subLabel.stringValue = "PT 关节痛 · 肌肉骨骼"
            lltCell.subLabel.textColor = palette.nsSelectedSubLabel
            lltRow.addSubview(lltCell)
            let lltWin = makeHostWindow(width: 420, height: 54, content: lltRow)
            defer { lltWin.close() }

            let codeRect = lltCell.codeButton.convert(lltCell.codeButton.bounds, to: lltRow)
            let codeDark = countDarkPixels(in: lltRow, rect: codeRect)
            XCTAssertGreaterThanOrEqual(codeDark, 15, "Code pill 10000449 must render dark glyph pixels in active Light selected row (got \(codeDark))")

            // 2. ActionsCellView enabled & disabled inside selected emphasized row
            for isEnabled in [true, false] {
                let actionsRow = CodingTableRepresentable.CodingTableRowView(frame: NSRect(x: 0, y: 0, width: 120, height: 54))
                actionsRow.appearance = aqua
                actionsRow.palette = palette
                actionsRow.isSelected = true
                actionsRow.isEmphasized = true

                let actionsCell = CodingTableRepresentable.ActionsCellView(frame: actionsRow.bounds)
                let btnFont = NSFont.systemFont(ofSize: 11, weight: .medium)
                actionsCell.recodeBtn.configure(title: "改码", font: btnFont, palette: palette, style: .action)
                actionsCell.queryBtn.configure(title: "质疑", font: btnFont, palette: palette, style: .action)
                actionsCell.recodeBtn.isEnabled = isEnabled
                actionsCell.queryBtn.isEnabled = isEnabled
                actionsRow.addSubview(actionsCell)
                let actionsWin = makeHostWindow(width: 120, height: 54, content: actionsRow)
                defer { actionsWin.close() }

                let recodeRect = actionsCell.recodeBtn.convert(actionsCell.recodeBtn.bounds, to: actionsRow)
                let queryRect = actionsCell.queryBtn.convert(actionsCell.queryBtn.bounds, to: actionsRow)
                let recodeDark = countDarkPixels(in: actionsRow, rect: recodeRect)
                let queryDark = countDarkPixels(in: actionsRow, rect: queryRect)
                XCTAssertGreaterThanOrEqual(recodeDark, 15, "改码 button (enabled=\(isEnabled)) must render dark glyph pixels (got \(recodeDark))")
                XCTAssertGreaterThanOrEqual(queryDark, 15, "质疑 button (enabled=\(isEnabled)) must render dark glyph pixels (got \(queryDark))")
            }
        }
    }

    @MainActor
    func testAuditAcceptSuggestedUsesAISuggestionNotOriginalLLT() async throws {
        _ = NSApplication.shared
        let reader = try V22Tests().licensed()
        let csvData = Data(
            "SUBJID,AETERM,LLTCODE,PTCODE\nS01,关节疼痛,10000449,10003239\nS02,头痛,10000449,10003239\nS03,恶心呕吐,10028813,10028813\n"
                .utf8
        )
        let doc = try ListingParser.parse(data: csvData, filename: "audit-regression.csv")
        let audit = try AuditEngine(document: doc, reader: reader)

        let headacheRow = try XCTUnwrap(audit.rows.first(where: { $0.rawTerm == "头痛" }))
        XCTAssertEqual(headacheRow.submittedLLT, 10_000_449)
        XCTAssertEqual(headacheRow.llt?.code, 10_000_449)
        XCTAssertEqual(headacheRow.risk, .p2)

        // 1. Before AI suggestion: suggestedTarget must be nil (never falls back to row.llt)
        XCTAssertNil(
            AuditRowActionPolicy.suggestedTarget(for: headacheRow, aiSuggestion: nil, reader: reader)
        )

        var capturedAccept: (AuditRow, AuditSuggestedTarget)?
        func makeCoordinator(suggestions: [ReviewRowID: AIRecommendation]) -> AuditTableRepresentable.Coordinator {
            let rep = AuditTableRepresentable(
                rows: audit.rows,
                resolutions: [:],
                suggestions: suggestions,
                reader: reader,
                revision: 0,
                selectedID: headacheRow.id,
                language: .bilingual,
                palette: AppPalette(scheme: .light),
                onSelect: { _ in },
                onAcceptSuggested: { row, target in capturedAccept = (row, target) },
                onConfirmOriginal: { _ in },
                onRecode: { _ in },
                onRequestAI: { _ in },
                onQuery: { _ in },
                onSaveDecision: { _ in },
                onUndoResolution: { _ in },
                onLocateInTree: { _ in },
                onCopyVerbatimAndFindings: { _ in },
                onCopyOriginalCode: { _ in }
            )
            let coord = rep.makeCoordinator()
            coord.rows = audit.rows
            coord.suggestions = suggestions
            return coord
        }

        let noAIMenu = makeCoordinator(suggestions: [:]).buildContextMenu(
            for: headacheRow,
            resolution: nil,
            aiSuggestion: nil
        )
        noAIMenu.update()
        XCTAssertFalse(noAIMenu.autoenablesItems)
        let disabledAccept = try XCTUnwrap(noAIMenu.items.first(where: { $0.title == "采纳建议编码" }))
        XCTAssertFalse(disabledAccept.isEnabled)
        let disabledUndo = try XCTUnwrap(noAIMenu.items.first(where: { $0.title == "撤销本行处置" }))
        XCTAssertFalse(disabledUndo.isEnabled)

        // 2. If AI echoes the original submitted code, suggestedTarget must still be nil
        let origTerm = try XCTUnwrap(reader.term(code: 10_000_449, level: .llt))
        let sameAI = AIRecommendation(
            llt: origTerm,
            confidence: 0.92,
            rationale: "原码一致测试",
            modelName: "qwen",
            firstTokenMS: 10,
            totalMS: 20,
            recallWarning: false
        )
        XCTAssertNil(
            AuditRowActionPolicy.suggestedTarget(for: headacheRow, aiSuggestion: sameAI, reader: reader)
        )

        // 3. With verified AI replacement 10019211 (头痛), menu invokes exact target & exports .changed
        let headacheTerm = try XCTUnwrap(reader.term(code: 10_019_211, level: .llt))
        let ai = AIRecommendation(
            llt: headacheTerm,
            confidence: 0.96,
            rationale: "原话为头痛，应编码为 10019211",
            modelName: "qwen",
            firstTokenMS: 12,
            totalMS: 45,
            recallWarning: false
        )
        let aiCoord = makeCoordinator(suggestions: [headacheRow.id: ai])
        try withExtendedLifetime(aiCoord) {
            let aiMenu = aiCoord.buildContextMenu(
                for: headacheRow,
                resolution: nil,
                aiSuggestion: ai
            )
            aiMenu.update()
            XCTAssertFalse(aiMenu.autoenablesItems)
            let acceptIndex = try XCTUnwrap(aiMenu.items.firstIndex(where: { $0.title == "采纳 AI 建议 (10019211)" }))
            XCTAssertTrue(aiMenu.items[acceptIndex].isEnabled)
            aiMenu.performActionForItem(at: acceptIndex)
        }

        let (acceptedRow, acceptedTarget) = try XCTUnwrap(capturedAccept)
        XCTAssertEqual(acceptedRow.id, headacheRow.id)
        XCTAssertEqual(acceptedTarget.lltCode, 10_019_211)
        try await audit.apply(ids: [acceptedRow.id], lltCode: acceptedTarget.lltCode, note: acceptedTarget.defaultNote())

        let res = await audit.resolutions
        XCTAssertEqual(res[headacheRow.id]?.lltCode, 10_019_211)
        XCTAssertEqual(res[headacheRow.id]?.kind, .changed)

        let exportedCSV = String(decoding: try await audit.csv(ids: [headacheRow.id]), as: UTF8.self)
        XCTAssertTrue(exportedCSV.contains("10019211"), "Exported CSV must contain AI replacement 10019211")
        XCTAssertTrue(exportedCSV.contains("已调整"), "Exported CSV must mark resolution as 已调整")
        XCTAssertTrue(exportedCSV.contains("10000449"), "Exported CSV must preserve original submitted code 10000449")
        XCTAssertFalse(exportedCSV.contains("已确认原码"), "Exported CSV must NOT mark wrong original code as 已确认原码")

        // 4. P1 conflict row cannot confirm original code even after menu.update()
        let p1Row = try XCTUnwrap(audit.rows.first(where: { $0.rawTerm == "恶心呕吐" }))
        XCTAssertEqual(p1Row.risk, .p1)
        XCTAssertFalse(AuditRowActionPolicy.canConfirmOriginal(for: p1Row))
        let p1Menu = makeCoordinator(suggestions: [:]).buildContextMenu(for: p1Row, resolution: nil, aiSuggestion: nil)
        p1Menu.update()
        let confirmOriginal = try XCTUnwrap(p1Menu.items.first(where: { $0.title == "确认原编码" }))
        XCTAssertFalse(confirmOriginal.isEnabled)
    }

    @MainActor
    func testContextMenusPreserveDisabledItemsAfterUpdate() async throws {
        let reader = try V22Tests().licensed()
        let run = try QuickCoding("头痛", reader: reader)
        let rows = try await run.run()
        let row = try XCTUnwrap(rows.first)
        XCTAssertNotNil(row.llt)

        func makeCodingCoordinator(isLocked: Bool) -> CodingTableRepresentable.Coordinator {
            let rep = CodingTableRepresentable(
                rows: [row],
                structureToken: 0,
                delta: nil,
                selectedTermID: row.id,
                selectedRowIDs: [],
                pendingScrollRowID: nil,
                scrollRequestNonce: nil,
                sortColumn: .source,
                sortAscending: true,
                language: .bilingual,
                palette: AppPalette(scheme: .light),
                isLocked: isLocked,
                canInheritRow: { _ in false },
                onSelectRow: { _ in },
                onMultiSelectChange: { _ in },
                onClickLLT: { _ in },
                onDoubleClickLLT: { _ in },
                onCopyCode: { _ in },
                onCopyRaw: { _ in },
                onCopyVerbatimAndCoding: { _ in },
                onAcceptDisplayed: { _, _ in },
                onRequestAI: { _ in },
                onApplyInherited: { _ in },
                onBatchQuery: { _ in },
                onBatchIgnore: { _ in },
                onExportSelected: { _ in },
                onCopyBatchFormatted: { _ in },
                onRecode: { _ in },
                onQuery: { _ in },
                onIgnore: { _ in },
                onClearDecision: { _ in },
                onSaveDecision: { _ in },
                onLocateInTree: { _ in },
                onSortChange: { _ in },
                onClearPendingScroll: {}
            )
            let coord = rep.makeCoordinator()
            coord.rows = [row]
            return coord
        }

        // Locked CodingNSTableView single & multi menus
        let lockedCoord = makeCodingCoordinator(isLocked: true)
        let singleMenu = lockedCoord.buildContextMenu(for: row)
        singleMenu.update()
        XCTAssertFalse(singleMenu.autoenablesItems)
        let lockedTitles = [
            "采纳当前编码",
            "修改编码",
            "发起 AI 辅助辨析",
            "标记待质疑",
            "忽略",
            "清除人工决定",
            "存入决策库",
            "在 5 级树中定位"
        ]
        for prefix in lockedTitles {
            let item = try XCTUnwrap(singleMenu.items.first(where: { $0.title.hasPrefix(prefix) }), "Missing item \(prefix)")
            XCTAssertFalse(item.isEnabled, "Locked menu item '\(item.title)' must stay disabled after menu.update()")
        }

        let multiMenu = lockedCoord.buildMultiContextMenu(for: [row])
        multiMenu.update()
        XCTAssertFalse(multiMenu.autoenablesItems)
        for prefix in ["批量待质疑", "批量忽略", "导出选中项"] {
            let item = try XCTUnwrap(multiMenu.items.first(where: { $0.title.hasPrefix(prefix) }), "Missing multi item \(prefix)")
            XCTAssertFalse(item.isEnabled, "Locked multi menu item '\(item.title)' must stay disabled after menu.update()")
        }

        // Unlocked CodingNSTableView on already adjusted row: "采纳当前编码" & "发起 AI 辅助辨析" stay disabled
        let code = try XCTUnwrap(row.llt?.code)
        let adjustedDelta = try await run.session.applyDecision(
            termID: row.id,
            input: DecisionInput(state: .accepted, lltCode: code, ptCode: row.pt?.code, note: "人工已采纳")
        )
        let adjustedRow = adjustedDelta.row
        XCTAssertFalse(CodingTableRepresentable.canAcceptDisplayedRow(adjustedRow, isLocked: false))
        XCTAssertFalse(CodingTableRepresentable.canRequestAIRow(adjustedRow, isLocked: false))
        let unlockedMenu = makeCodingCoordinator(isLocked: false).buildContextMenu(for: adjustedRow)
        unlockedMenu.update()
        XCTAssertFalse(unlockedMenu.autoenablesItems)
        let acceptItem = try XCTUnwrap(unlockedMenu.items.first(where: { $0.title.hasPrefix("采纳当前编码") }))
        XCTAssertFalse(acceptItem.isEnabled)
        let aiItem = try XCTUnwrap(unlockedMenu.items.first(where: { $0.title == "发起 AI 辅助辨析" }))
        XCTAssertFalse(aiItem.isEnabled)

        // Unresolved AuditNSTableView without AI suggestion: "采纳建议编码" & "撤销本行处置" stay disabled
        let auditDoc = try ListingParser.parse(
            data: Data("SUBJID,AETERM,LLTCODE,PTCODE\nS01,头痛,10019211,10019211\n".utf8),
            filename: "audit-menu.csv"
        )
        let audit = try AuditEngine(document: auditDoc, reader: reader)
        let auditRow = try XCTUnwrap(audit.rows.first)
        let auditRep = AuditTableRepresentable(
            rows: [auditRow],
            resolutions: [:],
            suggestions: [:],
            reader: reader,
            revision: 0,
            selectedID: auditRow.id,
            language: .bilingual,
            palette: AppPalette(scheme: .light),
            onSelect: { _ in },
            onAcceptSuggested: { _, _ in },
            onConfirmOriginal: { _ in },
            onRecode: { _ in },
            onRequestAI: { _ in },
            onQuery: { _ in },
            onSaveDecision: { _ in },
            onUndoResolution: { _ in },
            onLocateInTree: { _ in },
            onCopyVerbatimAndFindings: { _ in },
            onCopyOriginalCode: { _ in }
        )
        let auditMenu = auditRep.makeCoordinator().buildContextMenu(for: auditRow, resolution: nil, aiSuggestion: nil)
        auditMenu.update()
        XCTAssertFalse(auditMenu.autoenablesItems)
        XCTAssertFalse(try XCTUnwrap(auditMenu.items.first(where: { $0.title == "采纳建议编码" })).isEnabled)
        XCTAssertFalse(try XCTUnwrap(auditMenu.items.first(where: { $0.title == "撤销本行处置" })).isEnabled)
        XCTAssertTrue(try XCTUnwrap(auditMenu.items.first(where: { $0.title == "确认原编码" })).isEnabled)
    }

    @MainActor
    func testExplicitPromptAndDisabledActionButtonsMeetWCAGContrast() {
        for scheme in [ColorScheme.light, .dark] {
            let palette = AppPalette(scheme: scheme)
            let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!
            let surfaceNS = NSColor(palette.dataSurface)
            let name = scheme == .dark ? "Dark" : "Light"

            func measurePeakContrast<V: View>(_ content: V, width: CGFloat = 260, height: CGFloat = 36) -> Double {
                var peak = 1.0
                appearance.performAsCurrentDrawingAppearance {
                    let root = content
                        .frame(width: width, height: height, alignment: .leading)
                        .padding(8)
                        .background(palette.dataSurface)
                        .environment(\.palette, palette)
                        .environment(\.colorScheme, scheme)
                    let host = NSHostingView(rootView: root)
                    host.appearance = appearance
                    host.frame = NSRect(x: 0, y: 0, width: width + 16, height: height + 16)
                    let win = NSWindow(
                        contentRect: host.frame,
                        styleMask: [.borderless],
                        backing: .buffered,
                        defer: false
                    )
                    win.isReleasedWhenClosed = false
                    win.appearance = appearance
                    win.colorSpace = .sRGB
                    win.contentView = host
                    host.layoutSubtreeIfNeeded()
                    win.displayIfNeeded()
                    defer { win.close() }

                    guard let rep = NSBitmapImageRep(
                        bitmapDataPlanes: nil,
                        pixelsWide: Int(host.bounds.width * 2),
                        pixelsHigh: Int(host.bounds.height * 2),
                        bitsPerSample: 8,
                        samplesPerPixel: 4,
                        hasAlpha: true,
                        isPlanar: false,
                        colorSpaceName: .calibratedRGB,
                        bytesPerRow: 0,
                        bitsPerPixel: 0
                    ) else {
                        XCTFail("Failed to allocate 2x sRGB bitmap")
                        return
                    }
                    rep.size = host.bounds.size
                    host.cacheDisplay(in: host.bounds, to: rep)
                    let bg = rep.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB) ?? surfaceNS
                    // Sample interior away from outer frame
                    for y in 16..<(rep.pixelsHigh - 16) {
                        for x in 16..<(rep.pixelsWide - 16) {
                            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                            let r = contrastRatio(c, over: bg)
                            if r > peak { peak = r }
                        }
                    }
                }
                return peak
            }

            let textPromptRatio = measurePeakContrast(
                TextField("", text: .constant(""), prompt: Text(""))
                    .textFieldStyle(.plain)
                    .font(AppPalette.compactFont())
                    .highContrastPlaceholder("搜索原话 / 代码 / 术语…", isEmpty: true, font: AppPalette.compactFont())
            )
            XCTAssertGreaterThanOrEqual(textPromptRatio, 4.5, "\(name) TextField prompt ratio=\(String(format: "%.2f", textPromptRatio))")

            let securePromptRatio = measurePeakContrast(
                SecureField("", text: .constant(""), prompt: Text(""))
                    .textFieldStyle(.plain)
                    .font(AppPalette.codeFont(size: 12))
                    .highContrastPlaceholder("输入覆盖密钥（留空则自动读取本机环境）", isEmpty: true, font: AppPalette.codeFont(size: 12))
            )
            XCTAssertGreaterThanOrEqual(securePromptRatio, 4.5, "\(name) SecureField prompt ratio=\(String(format: "%.2f", securePromptRatio))")

            let ghostDisabledRatio = measurePeakContrast(
                GhostActionButton("存决策", isEnabled: false) {}
            )
            XCTAssertGreaterThanOrEqual(ghostDisabledRatio, 4.5, "\(name) disabled GhostActionButton ratio=\(String(format: "%.2f", ghostDisabledRatio))")

            let secondaryDisabledRatio = measurePeakContrast(
                SecondaryActionButton(title: "确认原编码", compact: true, isEnabled: false) {}
            )
            XCTAssertGreaterThanOrEqual(secondaryDisabledRatio, 4.5, "\(name) disabled SecondaryActionButton ratio=\(String(format: "%.2f", secondaryDisabledRatio))")

            let primaryDisabledRatio = measurePeakContrast(
                PrimaryActionButton(title: "确认修改", form: true, isEnabled: false) {}
            )
            XCTAssertGreaterThanOrEqual(primaryDisabledRatio, 4.5, "\(name) disabled PrimaryActionButton ratio=\(String(format: "%.2f", primaryDisabledRatio))")
        }

        // Dark RecodeSheet selected candidate code & parent PT (inkBody on rowSelected) must be >= 8.0:1
        let dark = AppPalette(scheme: .dark)
        let darkSelectedBg = composite(dark.nsRowSelected, over: dark.nsDataSurface)
        let recodeSelectedRatio = contrastRatio(dark.nsInkBody, over: darkSelectedBg)
        XCTAssertGreaterThanOrEqual(
            recodeSelectedRatio,
            8.0,
            "Dark RecodeSheet selected candidate code/PT ratio=\(String(format: "%.2f", recodeSelectedRatio))"
        )

        // Verify ModelStatusFlowLayout stays 1 row when wide and wraps cleanly on narrower widths
        let modelChips: [(String, String)] = [
            ("qwen", "常驻在线"),
            ("deepseek", "常驻在线"),
            ("lingsante", "未加载"),
            ("deepseek-x", "未加载"),
            ("glm", "未加载"),
            ("glm:fast", "未加载"),
            ("inkling", "未加载")
        ]
        func wrappedHeight(for width: CGFloat) -> CGFloat {
            let content = ModelStatusFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(modelChips, id: \.0) { model, status in
                    HStack(spacing: 5) {
                        Text(model)
                            .font(AppPalette.codeFont(size: 11, weight: .medium))
                            .lineLimit(1)
                        Text(status)
                            .font(AppPalette.microFont(weight: .medium))
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                }
            }
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)

            let host = NSHostingView(rootView: content)
            host.frame = NSRect(x: 0, y: 0, width: width, height: 200)
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }

        let wideHeight = wrappedHeight(for: 1100)
        XCTAssertEqual(wideHeight, 26, accuracy: 2, "Wide 1100pt container should fit all 7 DGX chips on 1 row")
        let sheetHeight = wrappedHeight(for: 768)
        XCTAssertGreaterThanOrEqual(sheetHeight, 58, "768pt container (840pt SettingsSheet) must wrap 7 DGX chips onto >=2 rows")
        let narrowHeight = wrappedHeight(for: 520)
        XCTAssertGreaterThanOrEqual(narrowHeight, 58, "520pt container must wrap 7 DGX chips onto >=2 rows")
    }

    @MainActor
    func testAuditConsistencyDifferentTermsHasNoUnifyAndDifferentCodesIncludesResolution() async throws {
        let reader = try V22Tests().licensed()
        let csvData = Data(
            "SUBJID,AETERM,LLTCODE,PTCODE\nS01,头痛,10019211,10019211\nS02,血小板升高,10019211,10019211\nS03,恶心,10028813,10028813\nS04,恶心,10019211,10019211\n"
                .utf8
        )
        let doc = try ListingParser.parse(data: csvData, filename: "consistency-regression.csv")
        let audit = try AuditEngine(document: doc, reader: reader)

        let initialGroups = await audit.consistency()
        let diffTermsGroup = try XCTUnwrap(initialGroups.first(where: { $0.kind == .differentTerms }))
        let diffTermsPres = AuditConsistencyGroupPresentation.make(
            group: diffTermsGroup,
            rows: audit.rows,
            resolutions: [:],
            reader: reader,
            language: .bilingual
        )
        XCTAssertFalse(diffTermsPres.allowsUnify)
        XCTAssertTrue(diffTermsPres.unifyCandidateCodes.isEmpty)
        XCTAssertEqual(diffTermsPres.primaryActionTitle, "前往逐行核查逐条改码")
        XCTAssertTrue(diffTermsPres.title.contains("10019211"))
        XCTAssertTrue(diffTermsPres.title.contains("头痛"))
        XCTAssertTrue(diffTermsPres.title.contains("血小板升高"))

        let s04Row = try XCTUnwrap(audit.rows.first(where: { $0.rawTerm == "恶心" && $0.submittedLLT == 10_019_211 }))
        try await audit.apply(ids: [s04Row.id], lltCode: 10_033_511, note: "测试改码")
        let updatedRes = await audit.resolutions
        let updatedGroups = await audit.consistency()
        let diffCodesGroup = try XCTUnwrap(updatedGroups.first(where: { $0.kind == .differentCodes }))
        let diffCodesPres = AuditConsistencyGroupPresentation.make(
            group: diffCodesGroup,
            rows: audit.rows,
            resolutions: updatedRes,
            reader: reader,
            language: .bilingual
        )
        XCTAssertTrue(diffCodesPres.allowsUnify)
        XCTAssertTrue(diffCodesPres.unifyCandidateCodes.contains(10_033_511))
        XCTAssertTrue(diffCodesPres.unifyCandidateCodes.contains(10_028_813))
        XCTAssertFalse(diffCodesPres.unifyCandidateCodes.contains(10_019_211))
    }

    @MainActor
    func testCodingSaveDecisionOneClickOnMatchedAndDisabledOnConflict() async throws {
        _ = NSApplication.shared
        let reader = try V22Tests().licensed()
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir)
        app.activeReader = reader
        let doc = try ListingParser.parse(
            data: Data("AETERM\n头痛\n恶心呕吐\n不存在的随机测试词xyz\n".utf8),
            filename: "save-decision-regression.csv"
        )
        app.coding.document = doc
        await app.applyColumnMapping(overrides: doc.suggestedColumns, metaColumns: [])
        let session = try XCTUnwrap(app.coding.session)

        let headacheRow = try XCTUnwrap(app.coding.rowSummaries.first(where: { $0.rawTerm == "头痛" }))
        let compoundRow = try XCTUnwrap(app.coding.rowSummaries.first(where: { $0.rawTerm == "恶心呕吐" }))
        let unmatchedRow = try XCTUnwrap(app.coding.rowSummaries.first(where: { $0.rawTerm == "不存在的随机测试词xyz" }))

        XCTAssertEqual(headacheRow.status, .matched)
        let beforeDetail = try await session.detail(id: headacheRow.id)
        XCTAssertEqual(beforeDetail.item.decision.state, .pending)
        XCTAssertTrue(CodingTableRepresentable.canSaveDecisionRow(headacheRow, isLocked: false))
        XCTAssertFalse(CodingTableRepresentable.canSaveDecisionRow(headacheRow, isLocked: true))

        try await app.saveCodingDecisionToStore(rowID: headacheRow.id)
        let saved = try await app.decisionStore.list(text: "头痛", domain: .ae, version: reader.dictionaryVersion)
        XCTAssertEqual(saved.first?.lltCode, 10_019_211)
        let afterHeadache = try XCTUnwrap(app.coding.rowSummaries.first(where: { $0.id == headacheRow.id }))
        XCTAssertEqual(afterHeadache.status, .adjusted)
        XCTAssertTrue(CodingTableRepresentable.canSaveDecisionRow(afterHeadache, isLocked: false))
        try await app.saveCodingDecisionToStore(rowID: headacheRow.id)

        XCTAssertEqual(compoundRow.risk, .p1)
        XCTAssertFalse(CodingTableRepresentable.canSaveDecisionRow(compoundRow, isLocked: false))
        XCTAssertFalse(CodingTableRepresentable.canSaveDecisionRow(unmatchedRow, isLocked: false))

        let rep = CodingTableRepresentable(
            rows: app.coding.rowSummaries,
            structureToken: 0,
            delta: nil,
            selectedTermID: compoundRow.id,
            selectedRowIDs: [],
            pendingScrollRowID: nil,
            scrollRequestNonce: nil,
            sortColumn: .source,
            sortAscending: true,
            language: .bilingual,
            palette: AppPalette(scheme: .light),
            isLocked: false,
            canInheritRow: { _ in false },
            onSelectRow: { _ in },
            onMultiSelectChange: { _ in },
            onClickLLT: { _ in },
            onDoubleClickLLT: { _ in },
            onCopyCode: { _ in },
            onCopyRaw: { _ in },
            onCopyVerbatimAndCoding: { _ in },
            onAcceptDisplayed: { _, _ in },
            onRequestAI: { _ in },
            onApplyInherited: { _ in },
            onBatchQuery: { _ in },
            onBatchIgnore: { _ in },
            onExportSelected: { _ in },
            onCopyBatchFormatted: { _ in },
            onRecode: { _ in },
            onQuery: { _ in },
            onIgnore: { _ in },
            onClearDecision: { _ in },
            onSaveDecision: { _ in },
            onLocateInTree: { _ in },
            onSortChange: { _ in },
            onClearPendingScroll: {}
        )
        let codingCoord = rep.makeCoordinator()
        codingCoord.rows = app.coding.rowSummaries
        for blocked in [compoundRow, unmatchedRow] {
            let menu = codingCoord.buildContextMenu(for: blocked)
            menu.update()
            XCTAssertFalse(menu.autoenablesItems)
            let saveItem = try XCTUnwrap(menu.items.first(where: { $0.title == "存入决策库" }))
            XCTAssertFalse(saveItem.isEnabled)
        }

        // Verify Audit P0 non-current LLT disables "存入决策库" and removes ellipsis from "标记待质疑"
        var nonCurrentLLT: MedDRATerm?
        for i in 0..<reader.count {
            if let t = reader.term(at: i), t.level == .llt, !t.current {
                nonCurrentLLT = t
                break
            }
        }
        let nc = try XCTUnwrap(nonCurrentLLT)
        let ncDoc = try ListingParser.parse(
            data: Data("SUBJID,AETERM,LLTCODE\nS01,头痛,\(nc.code)\n".utf8),
            filename: "non-current-audit.csv"
        )
        let ncAudit = try AuditEngine(document: ncDoc, reader: reader)
        let ncRow = try XCTUnwrap(ncAudit.rows.first)
        XCTAssertEqual(ncRow.risk, .p0)
        XCTAssertFalse(AuditRowActionPolicy.canSaveDecision(for: ncRow, resolution: nil, reader: reader))

        let auditRep = AuditTableRepresentable(
            rows: [ncRow],
            resolutions: [:],
            suggestions: [:],
            reader: reader,
            revision: 0,
            selectedID: ncRow.id,
            language: .bilingual,
            palette: AppPalette(scheme: .light),
            onSelect: { _ in },
            onAcceptSuggested: { _, _ in },
            onConfirmOriginal: { _ in },
            onRecode: { _ in },
            onRequestAI: { _ in },
            onQuery: { _ in },
            onSaveDecision: { _ in },
            onUndoResolution: { _ in },
            onLocateInTree: { _ in },
            onCopyVerbatimAndFindings: { _ in },
            onCopyOriginalCode: { _ in }
        )
        let auditCoord = auditRep.makeCoordinator()
        auditCoord.rows = [ncRow]
        let ncMenu = auditCoord.buildContextMenu(for: ncRow, resolution: nil, aiSuggestion: nil)
        ncMenu.update()
        XCTAssertFalse(ncMenu.autoenablesItems)
        XCTAssertNotNil(ncMenu.items.first(where: { $0.title == "标记待质疑" }))
        XCTAssertNil(ncMenu.items.first(where: { $0.title == "标记待质疑…" }))
        XCTAssertFalse(try XCTUnwrap(ncMenu.items.first(where: { $0.title == "存入决策库" })).isEnabled)

        let recodedRes = AuditResolution(lltCode: 10_019_211, kind: .changed, note: "改码现行 LLT")
        XCTAssertTrue(AuditRowActionPolicy.canSaveDecision(for: ncRow, resolution: recodedRes, reader: reader))
        let recodedMenu = auditCoord.buildContextMenu(for: ncRow, resolution: recodedRes, aiSuggestion: nil)
        recodedMenu.update()
        XCTAssertTrue(try XCTUnwrap(recodedMenu.items.first(where: { $0.title == "存入决策库" })).isEnabled)
        XCTAssertTrue(try XCTUnwrap(recodedMenu.items.first(where: { $0.title == "在 5 级树中定位" })).isEnabled)
    }

    @MainActor
    func testBookmarkHistoryAndCommandPaletteJumpSyncsLookupSubTabToSearch() async throws {
        let reader = try V22Tests().licensed()
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir)
        app.activeReader = reader
        let headacheTerm = try XCTUnwrap(reader.term(code: 10_019_211, level: .llt))

        app.switchWorkspace(to: .search)
        app.setLookupSubTab(.smq)
        app.openPinnedInSearch(PinnedItem(term: headacheTerm))
        XCTAssertEqual(app.activeTab, .search)
        XCTAssertEqual(app.lookupSubTab, .search)
        XCTAssertEqual(app.search.mode, .clinical)
        XCTAssertEqual(app.search.query, "10019211")

        app.setLookupSubTab(.tree)
        app.reopenSearchHistoryEntry(HistoryItem(kind: .search, title: "头痛", subtitle: "检索"))
        XCTAssertEqual(app.activeTab, .search)
        XCTAssertEqual(app.lookupSubTab, .search)
        XCTAssertEqual(app.search.mode, .clinical)
        XCTAssertEqual(app.search.query, "头痛")

        app.switchWorkspace(to: .coding)
        app.setLookupSubTab(.smq)
        app.submitCommandPaletteSearchQuery("血小板升高")
        XCTAssertEqual(app.activeTab, .search)
        XCTAssertEqual(app.lookupSubTab, .search)
        XCTAssertEqual(app.search.mode, .clinical)
        XCTAssertEqual(app.search.query, "血小板升高")
    }

    func testV24ModelStatusFourStateContrastAndWrapping() {
        for scheme in [ColorScheme.light, .dark] {
            let p = AppPalette(scheme: scheme)
            let name = scheme == .dark ? "Dark" : "Light"
            let subtle = NSColor(p.dataSubtle)
            let primaryTint = composite(p.nsPrimaryTint, over: NSColor(p.dataSurface))

            for status in [ModelStatus.resident, .onDemandWake, .loaded, .onDemandSwitch] {
                for isCurrent in [false, true] {
                    let fg = NSColor(SettingsView.modelStatusColor(for: status, isCurrent: isCurrent, palette: p))
                    let bg = isCurrent ? primaryTint : subtle
                    let ratio = contrastRatio(fg, over: bg)
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name) modelStatus.\(status) current=\(isCurrent) ratio=\(String(format: "%.2f", ratio))")
                }
            }
        }

        let modelChips: [(String, String)] = [
            ("qwen", "常驻在线"),
            ("deepseek", "常驻在线"),
            ("lingsante", "按需唤醒"),
            ("deepseek-x", "按需切模"),
            ("glm", "按需切模"),
            ("glm:fast", "按需切模"),
            ("inkling", "按需切模")
        ]
        func wrappedHeight(for width: CGFloat) -> CGFloat {
            let content = ModelStatusFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(modelChips, id: \.0) { model, status in
                    HStack(spacing: 5) {
                        Text(model).font(AppPalette.codeFont(size: 11, weight: .medium)).lineLimit(1)
                        Text(status).font(AppPalette.microFont(weight: .medium)).lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                }
            }
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            let host = NSHostingView(rootView: content)
            host.frame = NSRect(x: 0, y: 0, width: width, height: 220)
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }

        XCTAssertEqual(wrappedHeight(for: 1100), 26, accuracy: 2)
        XCTAssertGreaterThanOrEqual(wrappedHeight(for: 768), 58)
        XCTAssertGreaterThanOrEqual(wrappedHeight(for: 520), 58)
    }

    @MainActor
    func testV24FilterHeaderFreezeDividerAndSplitCTAContrast() {
        for scheme in [ColorScheme.light, .dark] {
            let p = AppPalette(scheme: scheme)
            let name = scheme == .dark ? "Dark" : "Light"
            let subtle = NSColor(p.dataSubtle)
            let activeHeaderBg = composite(p.nsPrimaryTint, over: subtle)

            XCTAssertGreaterThanOrEqual(contrastRatio(p.nsTextAccentHover, over: activeHeaderBg), 4.5, "\(name) active header title/funnel")
            XCTAssertGreaterThanOrEqual(contrastRatio(p.nsInkBody, over: subtle), 4.5, "\(name) inactive header title")
            XCTAssertGreaterThanOrEqual(contrastRatio(p.nsInkMuted, over: subtle), 4.5, "\(name) hover funnel icon")

            XCTAssertGreaterThanOrEqual(contrastRatio(NSColor(p.onPrimary), over: NSColor(p.primaryGradientStart)), 8.0, "\(name) SplitCTA start")
            XCTAssertGreaterThanOrEqual(contrastRatio(NSColor(p.onPrimary), over: NSColor(p.primaryGradientEnd)), 8.0, "\(name) SplitCTA end")
            XCTAssertGreaterThanOrEqual(contrastRatio(NSColor(p.onPrimary), over: NSColor(p.primaryHover)), 6.0, "\(name) SplitCTA hover")

            let splitView = SplitPrimaryActionButton(
                title: "导出编码 Excel (.xlsx)",
                icon: "tablecells.badge.ellipsis",
                action: {}
            ) {
                Button("导出编码总表 (.csv)…") {}
            }
            .environment(\.palette, p)
            .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: splitView)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.height, 30, accuracy: 1, "\(name) SplitPrimaryActionButton height must be 30pt (GEOM-01)")
        }
    }

    @MainActor
    func testV24DualFrozenTableAlignmentSelectedPixelsAndContextMenu() throws {
        _ = NSApplication.shared
        let aqua = NSAppearance(named: .aqua)!
        let pal = AppPalette(scheme: .light)

        let cols = (0..<20).map { i in
            SheetColumnSpec(index: i, title: i == 0 ? "受试者号" : "临床列\(i)", tooltip: "列\(i)", oid: "COL\(i)", isSensitive: false)
        }
        let rows = (0..<30).map { r in
            let summary = CodingRowSummary(
                id: "ae:\(r % 5)",
                domain: .ae,
                rawTerm: r % 5 == 0 ? "头痛" : "临床事件\(r)",
                occurrenceCount: r % 5 == 0 ? 6 : 1,
                sourceKind: .local,
                reasonKind: .exact,
                status: .matched,
                risk: .ok,
                source: "精确匹配",
                llt: CodingName(MedDRATerm(code: 10_019_211, level: .llt, zh: "头痛", en: "Headache", parentPT: 10_019_211, primarySOC: 10_029_205, current: true)),
                pt: CodingName(MedDRATerm(code: 10_019_211, level: .pt, zh: "头痛", en: "Headache", parentPT: 0, primarySOC: 10_029_205, current: true)),
                soc: CodingName(MedDRATerm(code: 10_029_205, level: .soc, zh: "各类神经系统疾病", en: "Nervous system disorders", parentPT: 0, primarySOC: 10_029_205, current: true)),
                sameNameCodes: [10_019_211],
                samePTDuplicateCount: 1,
                change: nil
            )
            return SheetRowHandle(
                originalRowNumber: r + 2,
                cells: (0..<20).map { c in c == 0 ? "S-\(String(format: "%03d", r + 1))" : "数值\(r)-\(c)" },
                termIDs: [0: summary.id],
                isException: r == 2,
                coding: summary
            )
        }
        let table = SheetTableModel(name: "AE 不良事件", order: 0, columns: cols, headerRows: [1], rows: rows)

        let rep = DualFrozenCodingTableRepresentable(
            table: table,
            visibleRowIndices: Array(rows.indices),
            tableRevision: 1,
            filters: [],
            sort: .original,
            hiddenColumnIndices: [],
            savedColumnWidths: [:],
            occurrenceCountByTerm: ["ae:0": 6],
            freezeCodingColumns: true,
            expandCodingColumns: false,
            compactRowDensity: false,
            frozenPaneWidth: 400,
            selectedOriginalRow: 4,
            selectedOriginalRows: [],
            scrollRequestNonce: nil,
            scrollRequestRowNumber: nil,
            pendingFilterPopoverColumnKey: nil,
            language: .bilingual,
            palette: pal,
            isLocked: false,
            onSelectRow: { _, _ in },
            onMultiSelectRows: { _ in },
            onClickLLT: { _, _ in },
            onDoubleClickLLT: { _, _ in },
            onCopyText: { _, _ in },
            onCycleSort: { _ in },
            onSetSort: { _, _ in },
            onApplyFilter: { _, _ in },
            onClearPendingFilterPopover: {},
            onClearRowScrollRequest: {},
            onFrozenWidthChange: { _ in },
            onFreezeWidthReset: {},
            onSaveColumnWidth: { _, _ in },
            onFilterSameVerbatim: { _ in },
            onLocateInUniqueView: { _ in },
            onAcceptDisplayed: { _, _ in },
            onRecodeRow: { _, _, _ in },
            onRequestAI: { _ in },
            onQueryRow: { _, _ in },
            onIgnoreRow: { _, _ in },
            onClearDecisionRow: { _, _ in },
            onSaveDecision: { _ in },
            onLocateInTree: { _ in }
        )

        let container = DualFrozenContainerView(frame: NSRect(x: 0, y: 0, width: 1148, height: 500))
        container.appearance = aqua
        let coord = rep.makeCoordinator()
        coord.container = container
        container.leftTableView.delegate = coord
        container.leftTableView.dataSource = coord
        container.leftTableView.coordinator = coord
        container.rightTableView.delegate = coord
        container.rightTableView.dataSource = coord
        container.rightTableView.coordinator = coord
        container.onEffectiveFrozenChanged = { _ in coord.reconfigureColumns() }
        coord.applyAppearance(palette: pal)
        coord.syncData(from: rep)

        let win = NSWindow(
            contentRect: container.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.appearance = aqua
        win.contentView = container
        container.layoutSubtreeIfNeeded()
        win.displayIfNeeded()
        defer { win.close() }

        XCTAssertEqual(container.leftTableView.rowHeight, 52, accuracy: 0.1)
        XCTAssertEqual(container.rightTableView.rowHeight, 52, accuracy: 0.1)
        XCTAssertEqual(container.leftHeaderView.frame.height, 32, accuracy: 0.5)
        XCTAssertEqual(container.rightHeaderView.frame.height, 32, accuracy: 0.5)
        XCTAssertTrue(container.effectiveFrozen)
        XCTAssertFalse(container.leftScrollView.isHidden)

        // Exact row 0 Y alignment between left frozen pane and right scrolling pane
        let l0 = container.leftTableView.convert(container.leftTableView.rect(ofRow: 0), to: container)
        let r0 = container.rightTableView.convert(container.rightTableView.rect(ofRow: 0), to: container)
        XCTAssertEqual(l0.minY, r0.minY, accuracy: 0.5, "Row 0 must align between left & right panes (left=\(l0.minY), right=\(r0.minY))")
        let lh = container.leftHeaderView.convert(container.leftHeaderView.bounds, to: container)
        let rh = container.rightHeaderView.convert(container.rightHeaderView.bounds, to: container)
        XCTAssertEqual(lh.minY, rh.minY, accuracy: 0.5, "Left and right header bars must align vertically (left=\(lh), right=\(rh))")
        XCTAssertEqual(lh.maxY, rh.maxY, accuracy: 0.5, "Left and right header top edges must align (left=\(lh), right=\(rh))")
        XCTAssertLessThanOrEqual(l0.maxY, lh.minY + 0.5, "Row 0 must sit below leftHeaderView without overlap (row0MaxY=\(l0.maxY), headerMinY=\(lh.minY))")

        // Scroll to row 15 and re-verify alignment
        container.rightTableView.scrollRowToVisible(15)
        container.layoutSubtreeIfNeeded()
        win.displayIfNeeded()
        let l15 = container.leftTableView.convert(container.leftTableView.rect(ofRow: 15), to: container)
        let r15 = container.rightTableView.convert(container.rightTableView.rect(ofRow: 15), to: container)
        XCTAssertEqual(l15.minY, r15.minY, accuracy: 0.5, "Row 15 must align after scrolling (left=\(l15.minY), right=\(r15.minY))")

        // Verify selection sync and MedDRATableRowView .normal interiorBackgroundStyle
        container.leftTableView.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        XCTAssertEqual(container.rightTableView.selectedRowIndexes, IndexSet(integer: 2))
        let drv = DualCodingRowView()
        drv.isSelected = true
        drv.isEmphasized = true
        XCTAssertEqual(drv.interiorBackgroundStyle, .normal)

        // Pixel test: ClinicalValueCellView renders dark glyphs inside selected emphasized row in Light Aqua
        aqua.performAsCurrentDrawingAppearance {
            let hostRow = DualCodingRowView(frame: NSRect(x: 0, y: 0, width: 180, height: 52))
            hostRow.appearance = aqua
            hostRow.palette = pal
            hostRow.isSelected = true
            hostRow.isEmphasized = true
            let cell = ClinicalValueCellView(frame: hostRow.bounds)
            cell.valueLabel.stringValue = "S-003 临床数值"
            cell.valueLabel.textColor = pal.nsInkPrimary
            hostRow.addSubview(cell)
            let pwin = NSWindow(contentRect: hostRow.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            pwin.isReleasedWhenClosed = false
            pwin.appearance = aqua
            pwin.contentView = hostRow
            hostRow.layoutSubtreeIfNeeded()
            pwin.displayIfNeeded()
            defer { pwin.close() }
            guard let img = hostRow.bitmapImageRepForCachingDisplay(in: hostRow.bounds) else {
                return XCTFail("Failed bitmap rep")
            }
            hostRow.cacheDisplay(in: hostRow.bounds, to: img)
            var darkPixels = 0
            for y in 0..<img.pixelsHigh {
                for x in 0..<img.pixelsWide {
                    guard let c = img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let lum = 0.2126 * linearize(c.redComponent) + 0.7152 * linearize(c.greenComponent) + 0.0722 * linearize(c.blueComponent)
                    if lum < 0.35 { darkPixels += 1 }
                }
            }
            XCTAssertGreaterThanOrEqual(darkPixels, 15, "ClinicalValueCellView must render dark glyphs when selected in Light Aqua (got \(darkPixels))")
        }

        // Narrow window auto-degradation (<640pt) and restore (>=640pt)
        container.frame = NSRect(x: 0, y: 0, width: 580, height: 500)
        container.layoutSubtreeIfNeeded()
        XCTAssertFalse(container.effectiveFrozen)
        XCTAssertTrue(container.leftScrollView.isHidden)

        container.frame = NSRect(x: 0, y: 0, width: 1148, height: 500)
        container.layoutSubtreeIfNeeded()
        XCTAssertTrue(container.effectiveFrozen)
        XCTAssertFalse(container.leftScrollView.isHidden)

        // Raw clinical cell right-click menu: autoenablesItems == false, quick filter + copy cell at top, locked disables actions
        let rawColIdx: Int = try XCTUnwrap(container.rightTableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == "raw.0" }))
        container.rightTableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let menu: NSMenu = try XCTUnwrap(coord.buildContextMenu(forVisibleRow: 0, clickedTable: container.rightTableView, clickedColumnIndex: rawColIdx))
        menu.update()
        XCTAssertFalse(menu.autoenablesItems)
        XCTAssertTrue(menu.items[0].title.hasPrefix("仅筛选「受试者号」为『"))
        XCTAssertEqual(menu.items[1].title, "复制此单元格内容")

        let lockedRep = DualFrozenCodingTableRepresentable(
            table: table, visibleRowIndices: Array(rows.indices), tableRevision: 1,
            filters: [], sort: .original, hiddenColumnIndices: [], savedColumnWidths: [:],
            occurrenceCountByTerm: ["ae:0": 6], freezeCodingColumns: true, expandCodingColumns: false,
            compactRowDensity: false, frozenPaneWidth: 400, selectedOriginalRow: 2, selectedOriginalRows: [],
            scrollRequestNonce: nil, scrollRequestRowNumber: nil, pendingFilterPopoverColumnKey: nil,
            language: .bilingual, palette: pal, isLocked: true,
            onSelectRow: { _, _ in }, onMultiSelectRows: { _ in }, onClickLLT: { _, _ in }, onDoubleClickLLT: { _, _ in },
            onCopyText: { _, _ in }, onCycleSort: { _ in }, onSetSort: { _, _ in }, onApplyFilter: { _, _ in },
            onClearPendingFilterPopover: {}, onClearRowScrollRequest: {}, onFrozenWidthChange: { _ in },
            onFreezeWidthReset: {}, onSaveColumnWidth: { _, _ in }, onFilterSameVerbatim: { _ in },
            onLocateInUniqueView: { _ in }, onAcceptDisplayed: { _, _ in }, onRecodeRow: { _, _, _ in },
            onRequestAI: { _ in }, onQueryRow: { _, _ in }, onIgnoreRow: { _, _ in },
            onClearDecisionRow: { _, _ in }, onSaveDecision: { _ in }, onLocateInTree: { _ in }
        )
        coord.parent = lockedRep
        let lockedMenu: NSMenu = try XCTUnwrap(coord.buildContextMenu(forVisibleRow: 0, clickedTable: container.rightTableView, clickedColumnIndex: rawColIdx))
        lockedMenu.update()
        XCTAssertFalse(lockedMenu.autoenablesItems)
        let modItem: NSMenuItem = try XCTUnwrap(lockedMenu.items.first(where: { $0.title.hasPrefix("修改编码") }))
        XCTAssertFalse(modItem.isEnabled)
        let queryItem: NSMenuItem = try XCTUnwrap(lockedMenu.items.first(where: { $0.title.hasPrefix("标记待质疑") }))
        XCTAssertFalse(queryItem.isEnabled)
    }
}
