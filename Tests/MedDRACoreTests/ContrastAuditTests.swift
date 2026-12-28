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
        XCTAssertEqual(afterHeadache.status, .matched)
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

    // MARK: - v2.4 Blind-Fix AppKit Regressions
    private func makeBlindFixReader(in root: URL) throws -> Mdx2Reader {
        let terms: [(String, String, String)] = [
            ("10019211", "头痛", "Headache"),
            ("10037660", "发热", "Pyrexia"),
            ("10028813", "恶心", "Nausea"),
            ("10033511", "偏头痛", "Migraine")
        ]
        for lang in ["English", "Chinese"] {
            let d = root.appendingPathComponent("MedDRA_29_1_\(lang)")
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            let zh = lang == "Chinese"
            var files = [
                "soc": "10029205$\(zh ? "各类神经系统疾病" : "Nervous system disorders")$Nerv$\n",
                "hlgt": "10000010$Group$\n",
                "hlt": "10000020$High$\n",
                "intl_ord": "1$10029205$\n",
                "soc_hlgt": "10029205$10000010$\n",
                "hlgt_hlt": "10000010$10000020$\n",
                "smq_list": "",
                "smq_content": ""
            ]
            files["pt"] = terms.map { "\($0.0)$\(zh ? $0.1 : $0.2)$\n" }.joined()
            files["llt"] = terms.map { "\($0.0)$\(zh ? $0.1 : $0.2)$\($0.0)$$$$$$$Y$$\n" }.joined()
            files["hlt_pt"] = terms.map { "10000020$\($0.0)$\n" }.joined()
            files["mdhier"] = terms.map { "\($0.0)$10000020$10000010$10029205$Name$High$Group$Nerv$Nerv$$10029205$Y$\n" }.joined()
            for (name, text) in files {
                try text.write(to: d.appendingPathComponent(name + ".asc"), atomically: true, encoding: .utf8)
            }
        }
        let release = try XCTUnwrap(DictionaryDiscovery.scan(roots: [root]).releases.first { $0.version == "29.1" })
        let idx = root.appendingPathComponent("blindfix-\(UUID().uuidString).mdx2")
        try Mdx2Builder.build(release: release, destination: idx)
        return try Mdx2Reader(url: idx)
    }

    private func makeBlindFixCoordinator(
        table: SheetTableModel,
        visibleRowIndices: [Int]? = nil,
        tableRevision: UInt64 = 1,
        filters: [ColumnFilterSpec] = [],
        sort: SheetSort = .original,
        savedColumnWidths: [String: CGFloat] = [:],
        expandCodingColumns: Bool = false,
        frozenPaneWidth: CGFloat = 400,
        triageBuckets: Set<CodingTriageBucket> = [],
        searchQuery: String = "",
        drillTermID: String? = nil,
        savedScrollOriginProvider: (() -> CGPoint?)? = nil,
        onSaveScrollOrigin: ((String, CGPoint) -> Void)? = nil,
        onSaveColumnWidth: @escaping (String, CGFloat) -> Void = { _, _ in },
        onSelectRow: @escaping (Int, String?) -> Void = { _, _ in },
        onMultiSelectRows: @escaping (Set<Int>) -> Void = { _ in },
        onBatchIgnoreRows: (([(originalRowNumber: Int, termID: String?)]) -> Void)? = nil
    ) -> (DualFrozenContainerView, DualCodingTableCoordinator, NSWindow) {
        let pal = AppPalette(scheme: .light)
        let rep = DualFrozenCodingTableRepresentable(
            table: table,
            visibleRowIndices: visibleRowIndices ?? Array(table.rows.indices),
            tableRevision: tableRevision,
            filters: filters,
            sort: sort,
            hiddenColumnIndices: [],
            savedColumnWidths: savedColumnWidths,
            occurrenceCountByTerm: [:],
            freezeCodingColumns: true,
            expandCodingColumns: expandCodingColumns,
            compactRowDensity: false,
            frozenPaneWidth: frozenPaneWidth,
            selectedOriginalRow: nil,
            selectedOriginalRows: [],
            scrollRequestNonce: nil,
            scrollRequestRowNumber: nil,
            pendingFilterPopoverColumnKey: nil,
            language: .bilingual,
            palette: pal,
            isLocked: false,
            triageBuckets: triageBuckets,
            searchQuery: searchQuery,
            drillTermID: drillTermID,
            savedScrollOriginProvider: savedScrollOriginProvider,
            onSaveScrollOrigin: onSaveScrollOrigin,
            onSelectRow: onSelectRow,
            onMultiSelectRows: onMultiSelectRows,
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
            onSaveColumnWidth: onSaveColumnWidth,
            onFilterSameVerbatim: { _ in },
            onLocateInUniqueView: { _ in },
            onAcceptDisplayed: { _, _ in },
            onRecodeRow: { _, _, _ in },
            onRequestAI: { _ in },
            onQueryRow: { _, _ in },
            onIgnoreRow: { _, _ in },
            onClearDecisionRow: { _, _ in },
            onSaveDecision: { _ in },
            onLocateInTree: { _ in },
            onBatchQueryRows: nil,
            onBatchIgnoreRows: onBatchIgnoreRows
        )
        let container = DualFrozenContainerView(frame: NSRect(x: 0, y: 0, width: 1148, height: 500))
        container.expandCodingColumns = expandCodingColumns
        container.requestedFrozenWidth = frozenPaneWidth
        let coord = rep.makeCoordinator()
        coord.container = container
        container.leftTableView.delegate = coord
        container.leftTableView.dataSource = coord
        container.leftTableView.coordinator = coord
        container.rightTableView.delegate = coord
        container.rightTableView.dataSource = coord
        container.rightTableView.coordinator = coord
        container.onEffectiveFrozenChanged = { _ in coord.reconfigureColumns(preserveCurrentScroll: true) }
        container.rightClipView.onScrollOriginChanged = { [weak coord] _ in coord?.handleUserScrollOriginChanged() }
        container.leftClipView.onScrollOriginChanged = { [weak coord] _ in coord?.handleUserScrollOriginChanged() }
        coord.applyAppearance(palette: pal)
        coord.syncData(from: rep)

        let win = NSWindow(
            contentRect: container.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: .aqua)
        win.contentView = container
        container.layoutSubtreeIfNeeded()
        win.displayIfNeeded()
        return (container, coord, win)
    }

    @MainActor
    func testV24ColumnResizeDelegateAndPerSheetScrollMemory() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let xml = { (term: String, count: Int) -> String in
            let header = "<row r=\"1\">" + XLSXFixture.inline("A1", "AETERM") + XLSXFixture.inline("B1", "SITEID") + "</row>"
            let body = (0..<count).map { i in
                "<row r=\"\(i + 2)\">" + XLSXFixture.inline("A\(i + 2)", term) + XLSXFixture.inline("B\(i + 2)", "\(i % 3 + 1)") + "</row>"
            }.joined()
            return XLSXFixture.sheet(header + body)
        }
        let xlsx = dir.appending(path: "twosheets.xlsx")
        try XLSXFixture.zip(XLSXFixture.files(sheets: [("SheetA", xml("头痛", 30)), ("SheetB", xml("发热", 30))])).write(to: xlsx)
        let listing = try ListingParser.extract(ListingParser.parse(url: xlsx))
        let reader = try makeBlindFixReader(in: dir)
        let session = try CodingSession(listing: listing, reader: reader)
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir)
        app.activeReader = reader
        try app.installCoding(session, count: listing.terms.count)

        try await session.suggestBatch()
        await app.coding.refreshFromSession(reader: reader)

        let sheetA = try XCTUnwrap(app.coding.sheetTables.first(where: { $0.sheetName == "SheetA" }))
        let sheetB = try XCTUnwrap(app.coding.sheetTables.first(where: { $0.sheetName == "SheetB" }))
        let (container, coord, win) = makeBlindFixCoordinator(
            table: sheetA,
            tableRevision: app.coding.tableRevision,
            savedColumnWidths: app.coding.columnWidthsBySheet["SheetA"] ?? [:],
            savedScrollOriginProvider: { app.coding.scrollOriginBySheet["SheetA"] },
            onSaveScrollOrigin: { s, pt in app.coding.scrollOriginBySheet[s] = pt },
            onSaveColumnWidth: { col, w in
                let name = coordSheetNameHolder.value
                app.coding.columnWidthsBySheet[name, default: [:]][col] = w
            }
        )
        defer { win.close() }
        coordSheetNameHolder.value = "SheetA"

        // SDK must recognize the real single-parameter delegate method!
        XCTAssertTrue(coord.responds(to: NSSelectorFromString("tableViewColumnDidResize:")))

        let rawCol = try XCTUnwrap(container.rightTableView.tableColumns.first(where: { $0.identifier.rawValue == "raw.0" }))
        rawCol.width = 212
        coord.tableViewColumnDidResize(Notification(name: NSTableView.columnDidResizeNotification, object: container.rightTableView, userInfo: ["NSTableColumn": rawCol]))
        XCTAssertEqual(Double(app.coding.columnWidthsBySheet["SheetA"]?["raw.0"] ?? 0), 212, accuracy: 0.5)

        // User scrolls SheetA to y=260; verify saved origin
        container.rightClipView.scroll(to: CGPoint(x: 0, y: 260))
        container.rightScrollView.reflectScrolledClipView(container.rightClipView)
        let savedA = try XCTUnwrap(app.coding.scrollOriginBySheet["SheetA"])
        XCTAssertGreaterThan(savedA.y, 100)

        // Switch to SheetB
        coordSheetNameHolder.value = "SheetB"
        var repB = coord.parent
        let nextRepB = DualFrozenCodingTableRepresentable(
            table: sheetB, visibleRowIndices: Array(sheetB.rows.indices), tableRevision: app.coding.tableRevision + 1,
            filters: [], sort: .original, hiddenColumnIndices: [],
            savedColumnWidths: app.coding.columnWidthsBySheet["SheetB"] ?? [:],
            occurrenceCountByTerm: [:], freezeCodingColumns: true, expandCodingColumns: false,
            compactRowDensity: false, frozenPaneWidth: 400, selectedOriginalRow: nil, selectedOriginalRows: [],
            scrollRequestNonce: nil, scrollRequestRowNumber: nil, pendingFilterPopoverColumnKey: nil,
            language: .bilingual, palette: AppPalette(scheme: .light), isLocked: false,
            savedScrollOriginProvider: { app.coding.scrollOriginBySheet["SheetB"] },
            onSaveScrollOrigin: { s, pt in app.coding.scrollOriginBySheet[s] = pt },
            onSelectRow: { _, _ in }, onMultiSelectRows: { _ in }, onClickLLT: { _, _ in }, onDoubleClickLLT: { _, _ in },
            onCopyText: { _, _ in }, onCycleSort: { _ in }, onSetSort: { _, _ in }, onApplyFilter: { _, _ in },
            onClearPendingFilterPopover: {}, onClearRowScrollRequest: {}, onFrozenWidthChange: { _ in },
            onFreezeWidthReset: {}, onSaveColumnWidth: { col, w in app.coding.columnWidthsBySheet["SheetB", default: [:]][col] = w },
            onFilterSameVerbatim: { _ in }, onLocateInUniqueView: { _ in }, onAcceptDisplayed: { _, _ in },
            onRecodeRow: { _, _, _ in }, onRequestAI: { _ in }, onQueryRow: { _, _ in }, onIgnoreRow: { _, _ in },
            onClearDecisionRow: { _, _ in }, onSaveDecision: { _ in }, onLocateInTree: { _ in }
        )
        repB = nextRepB
        coord.parent = repB
        coord.syncData(from: repB)
        container.layoutSubtreeIfNeeded()
        XCTAssertEqual(container.rightClipView.bounds.origin.y, -container.rightClipView.contentInsets.top, accuracy: 2.0)

        // Return to SheetA -> column width (212pt) and scroll origin both restore!
        coordSheetNameHolder.value = "SheetA"
        let repA2 = DualFrozenCodingTableRepresentable(
            table: sheetA, visibleRowIndices: Array(sheetA.rows.indices), tableRevision: app.coding.tableRevision + 2,
            filters: [], sort: .original, hiddenColumnIndices: [],
            savedColumnWidths: app.coding.columnWidthsBySheet["SheetA"] ?? [:],
            occurrenceCountByTerm: [:], freezeCodingColumns: true, expandCodingColumns: false,
            compactRowDensity: false, frozenPaneWidth: 400, selectedOriginalRow: nil, selectedOriginalRows: [],
            scrollRequestNonce: nil, scrollRequestRowNumber: nil, pendingFilterPopoverColumnKey: nil,
            language: .bilingual, palette: AppPalette(scheme: .light), isLocked: false,
            savedScrollOriginProvider: { app.coding.scrollOriginBySheet["SheetA"] },
            onSaveScrollOrigin: { s, pt in app.coding.scrollOriginBySheet[s] = pt },
            onSelectRow: { _, _ in }, onMultiSelectRows: { _ in }, onClickLLT: { _, _ in }, onDoubleClickLLT: { _, _ in },
            onCopyText: { _, _ in }, onCycleSort: { _ in }, onSetSort: { _, _ in }, onApplyFilter: { _, _ in },
            onClearPendingFilterPopover: {}, onClearRowScrollRequest: {}, onFrozenWidthChange: { _ in },
            onFreezeWidthReset: {}, onSaveColumnWidth: { col, w in app.coding.columnWidthsBySheet["SheetA", default: [:]][col] = w },
            onFilterSameVerbatim: { _ in }, onLocateInUniqueView: { _ in }, onAcceptDisplayed: { _, _ in },
            onRecodeRow: { _, _, _ in }, onRequestAI: { _ in }, onQueryRow: { _, _ in }, onIgnoreRow: { _, _ in },
            onClearDecisionRow: { _, _ in }, onSaveDecision: { _ in }, onLocateInTree: { _ in }
        )
        coord.parent = repA2
        coord.syncData(from: repA2)
        container.layoutSubtreeIfNeeded()
        let restoredCol = try XCTUnwrap(container.rightTableView.tableColumns.first(where: { $0.identifier.rawValue == "raw.0" }))
        XCTAssertEqual(restoredCol.width, 212, accuracy: 0.5)
        XCTAssertEqual(container.rightClipView.bounds.origin.y, savedA.y, accuracy: 2.0)
    }

    @MainActor
    func testV24ExpandedFrozen1148ReachesSOCDragAndNarrowFallback() throws {
        let cols = (0..<10).map { i in
            SheetColumnSpec(index: i, title: "临床列\(i)", tooltip: "列\(i)", oid: "C\(i)", isSensitive: false)
        }
        let rows = (0..<12).map { r in
            let s = CodingRowSummary(
                id: "ae:\(r)", domain: .ae, rawTerm: "头痛", occurrenceCount: 1,
                sourceKind: .local, reasonKind: .exact, status: .matched, risk: .ok, source: "精确匹配",
                llt: CodingName(MedDRATerm(code: 10_019_211, level: .llt, zh: "头痛", en: "Headache", parentPT: 10_019_211, primarySOC: 10_029_205, current: true)),
                pt: CodingName(MedDRATerm(code: 10_019_211, level: .pt, zh: "头痛", en: "Headache", parentPT: 0, primarySOC: 10_029_205, current: true)),
                soc: CodingName(MedDRATerm(code: 10_029_205, level: .soc, zh: "各类神经系统疾病", en: "Nervous system disorders", parentPT: 0, primarySOC: 10_029_205, current: true)),
                sameNameCodes: [10_019_211], samePTDuplicateCount: 1, change: nil
            )
            return SheetRowHandle(originalRowNumber: r + 2, cells: (0..<10).map { "V\(r)-\($0)" }, termIDs: [0: s.id], isException: false, coding: s)
        }
        let table = SheetTableModel(name: "AE", order: 0, columns: cols, headerRows: [1], rows: rows)
        XCTAssertEqual(CodingState.frozenWidth(container: 1148, requested: 560, content: 802), 802)

        let (container, _, win) = makeBlindFixCoordinator(table: table, expandCodingColumns: true, frozenPaneWidth: 560)
        defer { win.close() }

        XCTAssertTrue(container.effectiveFrozen)
        XCTAssertEqual(container.leftScrollView.frame.width, 802, accuracy: 1.0)
        XCTAssertGreaterThanOrEqual(container.rightScrollView.frame.width, 220)
        let socIdx = try XCTUnwrap(container.leftTableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == "socName" }))
        let socRect = container.leftTableView.rect(ofColumn: socIdx)
        XCTAssertLessThanOrEqual(socRect.maxX, container.leftScrollView.bounds.width + 0.5, "Expanded 主 SOC column must fit completely inside left frozen pane")

        // Drag wider (+40) grows to 842; drag narrower (-300) clamps at 802 so 主 SOC is never clipped
        container.freezeDivider.onDragDelta?(40)
        XCTAssertEqual(container.leftScrollView.frame.width, 842, accuracy: 1.0)
        container.freezeDivider.onDragDelta?(-300)
        XCTAssertEqual(container.leftScrollView.frame.width, 802, accuracy: 1.0)

        // Shrink to 960pt -> CodingState.frozenWidth(960, ..., 802) == nil -> unified horizontal scroll table
        container.frame = NSRect(x: 0, y: 0, width: 960, height: 500)
        container.layoutSubtreeIfNeeded()
        XCTAssertFalse(container.effectiveFrozen)
        XCTAssertTrue(container.leftScrollView.isHidden)
        let rightSocIdx = try XCTUnwrap(container.rightTableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == "socName" }))
        container.rightTableView.scrollColumnToVisible(rightSocIdx)
        container.layoutSubtreeIfNeeded()
        let visSoc = container.rightTableView.rect(ofColumn: rightSocIdx)
        XCTAssertTrue(container.rightTableView.visibleRect.intersects(visSoc), "主 SOC must be reachable by horizontal scroll when unfrozen")

        // Widen back to 1148pt -> restores 8 left frozen coding columns
        container.frame = NSRect(x: 0, y: 0, width: 1148, height: 500)
        container.layoutSubtreeIfNeeded()
        XCTAssertTrue(container.effectiveFrozen)
        XCTAssertEqual(container.leftTableView.numberOfColumns, 8)
    }

    @MainActor
    func testV24FacetsMatchTriageSearchDrilldownAndPerSheetUniqueExceptions() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let xmlAE = XLSXFixture.sheet(
            "<row r=\"1\">" + XLSXFixture.inline("A1", "AETERM") + XLSXFixture.inline("B1", "SITEID") + "</row>" +
            "<row r=\"2\">" + XLSXFixture.inline("A2", "头痛") + XLSXFixture.inline("B2", "1") + "</row>" +
            "<row r=\"3\">" + XLSXFixture.inline("A3", "头痛") + XLSXFixture.inline("B3", "2") + "</row>" +
            "<row r=\"4\">" + XLSXFixture.inline("A4", "未知怪症") + XLSXFixture.inline("B4", "3") + "</row>"
        )
        let xmlAE2 = XLSXFixture.sheet(
            "<row r=\"1\">" + XLSXFixture.inline("A1", "AETERM") + XLSXFixture.inline("B1", "SITEID") + "</row>" +
            "<row r=\"2\">" + XLSXFixture.inline("A2", "头痛") + XLSXFixture.inline("B2", "2") + "</row>" +
            "<row r=\"3\">" + XLSXFixture.inline("A3", "发热") + XLSXFixture.inline("B3", "3") + "</row>"
        )
        let xlsx = dir.appending(path: "facets.xlsx")
        try XLSXFixture.zip(XLSXFixture.files(sheets: [("AE", xmlAE), ("AE2", xmlAE2)])).write(to: xlsx)
        let reader = try makeBlindFixReader(in: dir)
        let listing = try ListingParser.extract(ListingParser.parse(url: xlsx))
        let session = try CodingSession(listing: listing, reader: reader)
        try await session.suggestBatch()
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir)
        app.activeReader = reader
        try app.installCoding(session, count: listing.terms.count)
        await app.coding.refreshFromSession(reader: reader)

        let ae = try XCTUnwrap(app.coding.sheetTables.first(where: { $0.sheetName == "AE" }))
        let headacheID = try XCTUnwrap(ae.rows.first?.coding?.id)
        let (_, coord, win) = makeBlindFixCoordinator(
            table: ae,
            triageBuckets: [.localConfirmed],
            searchQuery: "头痛",
            drillTermID: headacheID
        )
        defer { win.close() }

        let unfiltered = ae.facets(for: "raw.1").values
        let scoped = coord.facetsForColumn("raw.1")
        let expected = ae.facets(for: "raw.1", buckets: [.localConfirmed], search: "头痛", termID: headacheID).values
        XCTAssertEqual(scoped.map(\.value), expected.map(\.value))
        XCTAssertEqual(scoped.map(\.count), expected.map(\.count))
        XCTAssertNotEqual(scoped.map(\.value), unfiltered.map(\.value))

        // Add single-row exception on AE2 only -> AE shows 0, AE2 shows 1, whole workbook shows 1
        app.coding.selectedSheetName = "AE2"
        await app.coding.refreshTables()
        try await app.applyRowDecision(
            termID: headacheID,
            input: DecisionInput(state: .modified, lltCode: 10_033_511, note: "AE2单行特例"),
            scope: .singleRow(sheetName: "AE2", originalRowNumber: 2)
        )
        XCTAssertEqual(app.coding.exceptionCountBySheetTerm["AE"]?[headacheID] ?? 0, 0)
        XCTAssertEqual(app.coding.exceptionCountBySheetTerm["AE2"]?[headacheID] ?? 0, 1)
        XCTAssertEqual(app.coding.exceptionCountByTermID[headacheID] ?? 0, 1)
    }

    @MainActor
    func testV24WindowShouldCloseCancelsInFlightTasks() async throws {
        let app = AppState(prefsStore: .init(ephemeral: true), cache: CodingEngineTests().root())
        app.coding.hasUnsavedHumanEdits = false
        let oldGen = app.coding.suggestionGeneration
        let suggest = Task<Void, Never> {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
        }
        let supplement = Task<AIBatchResult, Error> {
            while !Task.isCancelled { try await Task.sleep(for: .milliseconds(20)) }
            throw CancellationError()
        }
        app.coding.suggestTask = suggest
        app.coding.supplementTask = supplement
        app.coding.isSuggesting = true
        app.coding.supplementingAI = true

        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        let delegate = MainWindowDelegate()
        delegate.appState = app
        win.delegate = delegate
        defer { win.close() }

        XCTAssertTrue(delegate.windowShouldClose(win))
        XCTAssertGreaterThan(app.coding.suggestionGeneration, oldGen)
        XCTAssertFalse(app.coding.isSuggesting)
        XCTAssertFalse(app.coding.supplementingAI)
        XCTAssertTrue(suggest.isCancelled)
        XCTAssertTrue(supplement.isCancelled)
    }

    @MainActor
    func testV24SyntheticCounterexampleAAppKitEndToEnd() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let csv = "AETERM,MHTERM,SITEID\n头痛,发热,1\n,发热,4\n头痛,恶心,2\n发热,发热,3"
        let doc = try ListingParser.parse(data: Data(csv.utf8), filename: "A.csv")
        let listing = try ListingParser.extract(doc)
        let reader = try makeBlindFixReader(in: dir)
        let session = try CodingSession(listing: listing, reader: reader)
        try await session.suggestBatch()

        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir)
        app.activeReader = reader
        app.activeTab = .coding
        try app.installCoding(session, count: listing.terms.count)
        await app.coding.refreshFromSession(reader: reader)

        let c = app.coding
        let sheetName = "Sheet1"
        let aeHeadacheID = try XCTUnwrap(c.selectedTable?.rows[0].coding?.id)
        let mhFeverID = try XCTUnwrap(c.selectedTable?.rows[1].termIDs[1])

        // 1) Filter SITEID in {1,2,4} descending -> select blank AE row 3 + AE row 4 -> context menu batch ignore skips blank AE & ignores only AE row 4
        c.setFilter(ColumnFilterSpec(columnKey: "raw.2", selectedValues: ["1", "2", "4"]), forColumn: "raw.2", in: sheetName)
        c.setSort(.descending("raw.2"), in: sheetName)
        let vis = c.visibleIndices()
        XCTAssertEqual(vis, [1, 2, 0])

        var capturedBatchTargets: [(originalRowNumber: Int, termID: String?)] = []
        let sheetTable = try XCTUnwrap(c.selectedTable)
        let (container, coord, win) = makeBlindFixCoordinator(
            table: sheetTable,
            visibleRowIndices: vis,
            tableRevision: c.tableRevision,
            filters: c.filters(for: sheetName),
            sort: c.sort(for: sheetName),
            onSelectRow: { rowNum, tid in
                c.selectedOriginalRowBySheet[sheetName] = rowNum
                c.selectedTermID = tid
            },
            onBatchIgnoreRows: { targets in capturedBatchTargets = targets }
        )
        defer { win.close() }

        container.rightTableView.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        let batchMenu = try XCTUnwrap(coord.buildContextMenu(forVisibleRow: 0, clickedTable: container.rightTableView, clickedColumnIndex: 0))
        batchMenu.update()
        let ignoreItem = try XCTUnwrap(batchMenu.items.first(where: { $0.title.hasPrefix("批量忽略") }))
        _ = ignoreItem.target?.perform(ignoreItem.action, with: ignoreItem)
        XCTAssertEqual(capturedBatchTargets.map(\.originalRowNumber), [3, 4])
        XCTAssertNil(capturedBatchTargets[0].termID)
        XCTAssertEqual(capturedBatchTargets[1].termID, aeHeadacheID)

        let tok = try XCTUnwrap(c.revisionToken)
        let res = try await app.applyRowBatch(
            capturedBatchTargets.map { RowDecisionTarget(key: .init(sheet: sheetName, column: 0, row: $0.originalRowNumber), termID: $0.termID) },
            input: DecisionInput(state: .rejected),
            expected: tok
        )
        XCTAssertEqual(res.changed, 1)
        XCTAssertEqual(res.skippedBlank, 1)
        let mhDetail = try await session.detail(id: mhFeverID, position: OccurrenceKey(sheet: sheetName, column: 1, row: 3))
        XCTAssertEqual(mhDetail.item.decision.state, .pending)
        try await app.undoRowOverride()
        XCTAssertFalse(c.canUndoRowOverride)

        // 2) Filter SITEID=1 -> keyboard 'r' ignores ONLY row 2, hidden row 4 stays matched
        c.setFilter(ColumnFilterSpec(columnKey: "raw.2", selectedValues: ["1"]), forColumn: "raw.2", in: sheetName)
        c.selectedOriginalRowBySheet[sheetName] = 2
        c.selectedTermID = aeHeadacheID
        let revBeforeKey = c.revisionToken
        app.handleCodingShortcut("r")
        for _ in 0..<100 where c.revisionToken == revBeforeKey { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(c.selectedTable?.rows[0].coding?.status, .ignored)
        XCTAssertEqual(c.selectedTable?.rows[2].coding?.status, .matched)
        try await app.undoRowOverride()

        // 3) Switch target column 0 -> 1: selectedTable nil before refresh; after refresh same coordinator renders MH "发热"
        let staleMenu = try XCTUnwrap(coord.buildContextMenu(forVisibleRow: 0, clickedTable: container.rightTableView, clickedColumnIndex: 0))
        let staleRev = c.tableRevision
        c.targetColumns[sheetName] = 1
        XCTAssertNil(c.selectedTable)
        XCTAssertGreaterThan(c.tableRevision, staleRev)
        await c.refreshTables()
        let mhTable = try XCTUnwrap(c.selectedTable)
        XCTAssertEqual(mhTable.targetColumnIndex, 1)

        var mhRep = coord.parent
        mhRep = DualFrozenCodingTableRepresentable(
            table: mhTable, visibleRowIndices: c.visibleIndices(), tableRevision: c.tableRevision,
            filters: c.filters(for: sheetName), sort: c.sort(for: sheetName), hiddenColumnIndices: [],
            savedColumnWidths: [:], occurrenceCountByTerm: [:], freezeCodingColumns: true, expandCodingColumns: false,
            compactRowDensity: false, frozenPaneWidth: 400, selectedOriginalRow: nil, selectedOriginalRows: [],
            scrollRequestNonce: nil, scrollRequestRowNumber: nil, pendingFilterPopoverColumnKey: nil,
            language: .bilingual, palette: AppPalette(scheme: .light), isLocked: false,
            onSelectRow: { _, _ in }, onMultiSelectRows: { _ in }, onClickLLT: { _, _ in }, onDoubleClickLLT: { _, _ in },
            onCopyText: { _, _ in }, onCycleSort: { _ in }, onSetSort: { _, _ in }, onApplyFilter: { _, _ in },
            onClearPendingFilterPopover: {}, onClearRowScrollRequest: {}, onFrozenWidthChange: { _ in },
            onFreezeWidthReset: {}, onSaveColumnWidth: { _, _ in }, onFilterSameVerbatim: { _ in },
            onLocateInUniqueView: { _ in }, onAcceptDisplayed: { _, _ in }, onRecodeRow: { _, _, _ in },
            onRequestAI: { _ in }, onQueryRow: { _, _ in }, onIgnoreRow: { _, _ in },
            onClearDecisionRow: { _, _ in }, onSaveDecision: { _ in }, onLocateInTree: { _ in },
            onBatchQueryRows: nil, onBatchIgnoreRows: { targets in capturedBatchTargets = targets }
        )
        coord.parent = mhRep
        coord.syncData(from: mhRep)
        container.layoutSubtreeIfNeeded()
        let termColIdx = try XCTUnwrap(container.leftTableView.tableColumns.firstIndex(where: { $0.identifier.rawValue == "term" }))
        let cellView = try XCTUnwrap(coord.tableView(container.leftTableView, viewFor: container.leftTableView.tableColumns[termColIdx], row: 0))
        func collectLabels(in v: NSView) -> [String] {
            var out = (v as? NSTextField).map { [$0.stringValue] } ?? []
            for sub in v.subviews { out += collectLabels(in: sub) }
            return out
        }
        XCTAssertTrue(collectLabels(in: cellView).contains("发热"), "Coordinator must display new MH column verbatim 发热, got \(collectLabels(in: cellView))")

        // Stale menu closure captured before column switch must be a no-op
        capturedBatchTargets = []
        if let staleIgnore = staleMenu.items.first(where: { $0.title.hasPrefix("批量忽略") || $0.title.hasPrefix("忽略") }) {
            _ = staleIgnore.target?.perform(staleIgnore.action, with: staleIgnore)
        }
        XCTAssertTrue(capturedBatchTargets.isEmpty)

        // 4) Single-row exception, unique bulk preserve vs overwrite, drilldown & navigateBack restore
        c.targetColumns[sheetName] = 0
        c.clearAllColumnFilters(in: sheetName)
        await c.refreshTables()
        try await app.applyRowDecision(
            termID: aeHeadacheID,
            input: DecisionInput(state: .modified, lltCode: 10_033_511, note: "第4行特例"),
            scope: .singleRow(sheetName: sheetName, originalRowNumber: 4)
        )
        c.showUniqueTerms = true
        // Mixed unique group has no representative code; row 4 shows exception LLT
        XCTAssertNil(c.displayedRow(aeHeadacheID)?.llt)
        let keepRes = try await app.applyUniqueDecision(ids: [aeHeadacheID], sheets: [sheetName], overwriteExistingExceptions: false, input: DecisionInput(state: .rejected))
        XCTAssertEqual(keepRes.changed, 1)
        XCTAssertEqual(keepRes.preservedExceptions, 1)

        // Restore row 4 exception visibility check & drilldown/back snapshot
        c.triageFilter = .all
        c.tableSearch = "头痛"
        c.setFilter(ColumnFilterSpec(columnKey: "raw.2", selectedValues: ["1", "2"]), forColumn: "raw.2", in: sheetName)
        c.setSort(.descending("raw.2"), in: sheetName)
        c.scrollOriginBySheet[sheetName] = CGPoint(x: 12, y: 88)
        c.drillDownToRowView(termID: aeHeadacheID, rawTerm: "头痛")
        await c.refreshTables()
        XCTAssertEqual(c.drillPositions.count, 2)
        c.selectedOriginalRowBySheet[sheetName] = 4
        XCTAssertEqual(c.displayedRow(aeHeadacheID)?.llt?.code, 10_033_511)
        app.navigateBack()
        await c.refreshTables()
        XCTAssertTrue(c.showUniqueTerms)
        XCTAssertEqual(c.tableSearch, "头痛")
        XCTAssertEqual(c.filters(for: sheetName).first?.selectedValues, ["1", "2"])
        XCTAssertEqual(c.scrollOriginBySheet[sheetName], CGPoint(x: 12, y: 88))

        let overRes = try await app.applyUniqueDecision(ids: [aeHeadacheID], sheets: [sheetName], overwriteExistingExceptions: true, input: DecisionInput(state: .rejected))
        XCTAssertEqual(overRes.changed, 1)
        XCTAssertEqual(overRes.preservedExceptions, 0)
    }

    @MainActor
    func testV24CMSSettingsViewEndpointLockedModelAndEffortChoices() {
        #if INTERNAL_DGX
        XCTAssertEqual(EndpointID.allCases, [.cms, .dgx, .custom])
        #else
        XCTAssertEqual(EndpointID.allCases, [.cms, .custom])
        #endif
        XCTAssertEqual(LLMPreset.cmsEfforts, ["low", "medium", "high"])
        XCTAssertFalse(LLMPreset.cmsEfforts.contains("none"))
        XCTAssertFalse(LLMPreset.cmsEfforts.contains("off"))
        XCTAssertEqual(LLMPreset.cmsEffort(nil), "low")
        XCTAssertEqual(LLMPreset.cmsEffort("none"), "low")
        XCTAssertEqual(LLMPreset.cmsEffort("high"), "high")

        let app = AppState(prefsStore: .init(ephemeral: true), cache: CodingEngineTests().root())
        XCTAssertEqual(app.endpointID, .cms)
        XCTAssertEqual(app.currentAIPreset.baseURL.absoluteString, "https://new-api.mediportal.com.cn/v1")
        XCTAssertEqual(app.currentAIPreset.model, LLMPreset.cmsModel)
        #if INTERNAL_DGX
        app.modelID = "deepseek"
        #endif
        XCTAssertEqual(app.currentAIPreset.model, LLMPreset.cmsModel, "CMS must lock strictly to glm-5.3-flash")
        app.aiEnabled = false
        XCTAssertEqual(app.aiStatusSummary, "未配置 AI")
        app.aiEnabled = true
        app.aiApiKey = "test-api-key-placeholder"
        XCTAssertEqual(app.aiStatusSummary, "CMS · glm-5.3-flash")

        #if INTERNAL_DGX
        app.endpointID = .dgx
        app.aiApiKey = "test-api-key-placeholder"
        XCTAssertEqual(app.currentAIPreset.model, "deepseek")
        XCTAssertEqual(app.aiStatusSummary, "DGX · deepseek")
        #endif
        app.resetAICredential()
        XCTAssertFalse(SettingsView.cleanAIError(LLMClient.Failure.http(503)).contains("503"))
        XCTAssertFalse(SettingsView.cleanAIError(NSError(domain: "AI", code: 503, userInfo: [NSLocalizedDescriptionKey: "服务繁忙 [AI_HTTP_503]"])).contains("503"))

        app.endpointID = .cms
        app.settingsSection = .ai
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(
                rootView: SettingsView(appState: app)
                    .environment(\.palette, AppPalette(scheme: scheme))
                    .environment(\.colorScheme, scheme)
                    .frame(width: 960, height: 680)
            )
            host.frame = NSRect(x: 0, y: 0, width: 960, height: 680)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, 960, accuracy: 0.5)
        }
        #if INTERNAL_DGX
        app.endpointID = .dgx
        #else
        app.endpointID = .custom
        #endif
        let gatewayHost = NSHostingView(
            rootView: SettingsView(appState: app)
                .environment(\.palette, AppPalette(scheme: .light))
                .environment(\.colorScheme, .light)
                .frame(width: 960, height: 680)
        )
        gatewayHost.frame = NSRect(x: 0, y: 0, width: 960, height: 680)
        gatewayHost.layoutSubtreeIfNeeded()
        XCTAssertEqual(gatewayHost.bounds.width, 960, accuracy: 0.5)
    }

    @MainActor
    func testV24SharedReadOnlyDictionaryAvoidsEmptyLibraryState() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try makeBlindFixReader(in: dir)
        let scanned = try DictionaryDiscovery.scan(roots: [dir])
        let release = try XCTUnwrap(scanned.releases.first)

        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir.appending(path: "cache"))
        XCTAssertTrue(app.roots.isEmpty)
        XCTAssertFalse(app.hasDiscoveredLibrary)
        app.releases = [release]
        XCTAssertTrue(app.hasDiscoveredLibrary)
        XCTAssertTrue(app.isUsingSharedReadOnlyDictionary)

        app.selectRelease(release)
        await app.buildTask?.value
        XCTAssertNotNil(app.activeReader)
        XCTAssertTrue(app.roots.isEmpty)
        XCTAssertTrue(app.isUsingSharedReadOnlyDictionary)

        app.settingsSection = .dictionary
        let host = NSHostingView(
            rootView: SettingsView(appState: app)
                .environment(\.palette, AppPalette(scheme: .light))
                .environment(\.colorScheme, .light)
                .frame(width: 960, height: 680)
        )
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 680)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.height, 680, accuracy: 0.5)
    }

    // MARK: - v2.5 Twin-Unified Architecture, Project Workbench, Layered Decisions & COPY-02/ERR-01

    @MainActor
    func testV25Unified4Plus1NavAndProjectSwitcherContrast() async throws {
        XCTAssertEqual(WorkspaceTab.primaryTabs, [.search, .quickCode, .coding, .decisions])
        XCTAssertEqual(WorkspaceTab.search.shortcutLabel, "⌘1")
        XCTAssertEqual(WorkspaceTab.quickCode.shortcutLabel, "⌘2")
        XCTAssertEqual(WorkspaceTab.coding.shortcutLabel, "⌘3")
        XCTAssertEqual(WorkspaceTab.decisions.shortcutLabel, "⌘4")
        XCTAssertEqual(WorkspaceTab.settings.shortcutLabel, "⌘,")

        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try makeBlindFixReader(in: dir)
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir.appending(path: "cache"))
        let scanned = try DictionaryDiscovery.scan(roots: [dir])
        app.releases = scanned.releases
        if let release = scanned.releases.first {
            app.selectRelease(release)
            await app.buildTask?.value
        }
        let id = DictionaryIdentity(reader: reader)
        let proj = StudyProject(studyCode: "SYN-NAV-01", name: "导航测试项目", dictionary: id)
        let saved = try await app.saveProject(proj)
        try await app.selectProject(saved)

        for scheme in [ColorScheme.light, .dark] {
            let p = AppPalette(scheme: scheme)
            let sidebar = NSHostingView(
                rootView: SidebarView(appState: app)
                    .environment(\.palette, p)
                    .environment(\.colorScheme, scheme)
                    .frame(width: AppPalette.sidebarWidth, height: 780)
            )
            sidebar.frame = NSRect(x: 0, y: 0, width: AppPalette.sidebarWidth, height: 780)
            sidebar.layoutSubtreeIfNeeded()
            XCTAssertEqual(sidebar.bounds.width, AppPalette.sidebarWidth, accuracy: 0.5)

            // Active switcher title/subtitle contrast against surface
            let surface = NSColor(p.dataSurface)
            XCTAssertGreaterThanOrEqual(contrastRatio(p.nsInkPrimary, over: surface), 4.5)
            XCTAssertGreaterThanOrEqual(contrastRatio(p.nsInkMuted, over: surface), 4.5)
        }
        XCTAssertFalse(app.projectDictionaryMismatch)
    }

    @MainActor
    func testV25ProjectOverviewStatsSaveFailureAndQueryLocate() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try makeBlindFixReader(in: dir)
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir.appending(path: "cache"))
        let scanned = try DictionaryDiscovery.scan(roots: [dir])
        app.releases = scanned.releases
        if let release = scanned.releases.first {
            app.selectRelease(release)
            await app.buildTask?.value
        }
        let project = StudyProject(studyCode: "SYN-OV-01", name: "总览测试项目", dictionary: DictionaryIdentity(reader: reader), indication: "特应性皮炎", phaseNotes: "III期")
        let saved = try await app.saveProject(project)
        try await app.selectProject(saved)

        // Import synthetic CSV into project & verify distinct stats
        let csvURL = dir.appending(path: "SYN-OV-01.csv")
        let csv = [
            "SUBJID,VISIT,AETERM,LLTCODE,LLTTERM,PTCODE,PTTERM",
            "S001,V1,头痛,10019211,头痛,10019211,头痛",
            "S002,V1,头痛,10033511,偏头痛,10033511,偏头痛",
            "S003,V2,发热,10037660,发热,10037660,发热"
        ].joined(separator: "\n")
        try csv.write(to: csvURL, atomically: true, encoding: .utf8)
        let doc = try ListingParser.parse(url: csvURL)
        try await app.importWorkbench(doc, mode: .review, label: "2026-04-01 期中切库")
        try await app.saveActiveBatch()

        XCTAssertEqual(app.projectBatches.count, 1)
        let batch = try XCTUnwrap(app.projectBatches.first)
        XCTAssertEqual(batch.stats.rows, 3)
        XCTAssertEqual(batch.stats.positions, 3)
        XCTAssertEqual(batch.stats.uniqueTerms, 2) // 头痛 & 发热 are 2 unique terms vs 3 physical rows

        // Raise a query and verify locateProjectQuery sets scroll + pulse requests
        let sub = try XCTUnwrap(app.coding.sheetTables.flatMap(\.rows).compactMap(\.submitted).first)
        let token = try XCTUnwrap(app.coding.revisionToken)
        try await app.applyReview(ids: [sub.id], lltCode: nil, note: "请核实原话", expected: token)
        try await app.saveActiveBatch()
        let query = try XCTUnwrap(app.projectQueries.first)
        await app.locateProjectQuery(query)
        XCTAssertFalse(app.showingProjectOverview)
        XCTAssertEqual(app.coding.rowScrollRequest?.sheetName, query.sheetName)
        XCTAssertEqual(app.coding.rowScrollRequest?.originalRowNumber, query.originalRowNumber)
        XCTAssertEqual(app.coding.rowPulseRequest?.originalRowNumber, query.originalRowNumber)

        // Missing original binds recovery banner cleanly without dropping session
        let activeSession = app.coding.session
        app.handleBatchSaveFailure(CodingError.invalidDraft("模拟磁盘保存失败"))
        XCTAssertTrue(app.coding.session === activeSession, "Save failure must keep active session")
        XCTAssertNotNil(app.coding.diagnosticBanner)

        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(
                rootView: ProjectOverviewView(appState: app, project: saved)
                    .environment(\.palette, AppPalette(scheme: scheme))
                    .environment(\.colorScheme, scheme)
                    .frame(width: 1120, height: 760)
            )
            host.frame = NSRect(x: 0, y: 0, width: 1120, height: 760)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, 1120, accuracy: 0.5)
        }
    }

    @MainActor
    func testV25UnifiedWorkbenchReviewTableConsistencyDrawerAndCopy02() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try makeBlindFixReader(in: dir)

        let csvURL = dir.appending(path: "review-consistency.csv")
        let csv = [
            "SUBJID,VISIT,AETERM,LLTCODE,LLTTERM,PTCODE,PTTERM",
            "S001,V1,头痛,10019211,头痛,10019211,头痛",
            "S002,V1,头痛,10033511,偏头痛,10033511,偏头痛",
            "S003,V2,发热,10037660,发热,10037660,发热",
            "S004,V2,恶心,10037660,发热,10037660,发热",
            "S005,V3,偏头痛,99999999,无效代码,10033511,偏头痛"
        ].joined(separator: "\n")
        try csv.write(to: csvURL, atomically: true, encoding: .utf8)
        let doc = try ListingParser.parse(url: csvURL)
        let verified = try ListingParser.prepareSelection(doc, sheetNames: Set(doc.defaultCodingSelection().map(\.sheetName)))
        let listing = try ListingParser.extract(verified, columnOverrides: doc.defaultCodingSelection(), selectedMetaColumns: doc.suggestedMetaColumns)
        let session = try CodingSession(listing: listing, reader: reader)
        try await session.switchMode(.review, expected: session.revisionToken)
        let tables = await session.sheetTables()
        let table = try XCTUnwrap(tables.first)
        XCTAssertTrue(SheetTableModel.reviewKeys.contains("submitted.lltCode"))
        XCTAssertTrue(SheetTableModel.reviewKeys.contains("findings"))

        let groups = await session.consistency()
        let submittedRows = table.rows.compactMap(\.submitted)
        if let diffTerms = groups.first(where: { (g: ConsistencyGroup) in g.kind == .differentTerms }) {
            let pres = AuditConsistencyGroupPresentation.make(group: diffTerms, rows: submittedRows, resolutions: [:], reader: reader, language: .zh)
            XCTAssertFalse(pres.allowsUnify, "同码异词 must never allow auto-unify")
        }
        if let diffCodes = groups.first(where: { (g: ConsistencyGroup) in g.kind == .differentCodes }) {
            let pres = AuditConsistencyGroupPresentation.make(group: diffCodes, rows: submittedRows, resolutions: [:], reader: reader, language: .zh)
            XCTAssertTrue(pres.allowsUnify)
            XCTAssertGreaterThanOrEqual(pres.unifyCandidateCodes.count, 2)
        }

        // Verify DualFrozenCodingTableRepresentable review context menu autoenablesItems == false and blocks confirm on P0/P1
        let parent = DualFrozenCodingTableRepresentable(
            table: table,
            visibleRowIndices: Array(table.rows.indices),
            tableRevision: 1,
            filters: [],
            sort: .original,
            hiddenColumnIndices: [],
            savedColumnWidths: [:],
            occurrenceCountByTerm: [:],
            freezeCodingColumns: true,
            expandCodingColumns: false,
            compactRowDensity: false,
            frozenPaneWidth: 420,
            selectedOriginalRow: table.rows.first?.originalRowNumber,
            selectedOriginalRows: [],
            scrollRequestNonce: nil,
            scrollRequestRowNumber: nil,
            pendingFilterPopoverColumnKey: nil,
            language: .zh,
            palette: AppPalette(scheme: .light),
            isLocked: false,
            workbenchMode: .review,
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
        let coord = parent.makeCoordinator()
        coord.container = container
        container.leftTableView.delegate = coord
        container.leftTableView.dataSource = coord
        container.leftTableView.coordinator = coord
        container.rightTableView.delegate = coord
        container.rightTableView.dataSource = coord
        container.rightTableView.coordinator = coord
        coord.applyAppearance(palette: parent.palette)
        coord.syncData(from: parent)
        if let invalidIdx = table.rows.firstIndex(where: { $0.submitted?.risk == .p0 || $0.submitted?.risk == .p1 }) {
            let menu = coord.buildContextMenu(forVisibleRow: invalidIdx, clickedTable: container.leftTableView, clickedColumnIndex: 0)
            XCTAssertNotNil(menu)
            XCTAssertFalse(menu?.autoenablesItems ?? true)
            let confirmItem = menu?.items.first { $0.title == "确认原编码" }
            XCTAssertNotNil(confirmItem)
            XCTAssertFalse(confirmItem?.isEnabled ?? true, "确认原编码 must be disabled for P0/P1 review rows")
        }

        // COPY-02 zero-jargon checks across localization helpers
        let banned = ["JEV", "Stage-", "Batch", "Token", "Spark", "副出口", "AND / OR / NOT"]
        var samples = [String]()
        samples.append(contentsOf: MatchChannel.allCases.map(\.labelZh))
        samples.append(contentsOf: CodingRisk.allCases.map(\.shortClinicalLabelZh))
        samples.append(contentsOf: CodingRisk.allCases.map(\.labelZh))
        samples.append(contentsOf: BooleanOperator.uiCases.map(\.labelZh))
        samples.append(contentsOf: CodingType.allCases.map(\.chineseShortName))
        samples.append(contentsOf: ReviewTriageFilter.allCases.map(\.labelZh))
        #if INTERNAL_DGX
        samples.append(CodingTriageFilter.fastPass.labelZh)
        #endif
        for text in samples {
            for word in banned {
                XCTAssertFalse(text.contains(word), "COPY-02 violation '\(word)' in '\(text)'")
            }
        }
    }

    @MainActor
    func testV25LayeredDecisionLibraryConflictAndPromotion() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try makeBlindFixReader(in: dir)
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir.appending(path: "cache"))
        let scanned = try DictionaryDiscovery.scan(roots: [dir])
        app.releases = scanned.releases
        if let release = scanned.releases.first {
            app.selectRelease(release)
            await app.buildTask?.value
        }

        let project = StudyProject(studyCode: "SYN-DEC-01", name: "决策冲突测试项目", dictionary: DictionaryIdentity(reader: reader))
        let saved = try await app.saveProject(project)
        try await app.selectProject(saved)

        // Seed conflicting global & project decisions for 头痛
        _ = try await app.globalDecisionStore.save(domain: .ae, rawTerm: "头痛", lltCode: 10_019_211, rationale: "全局旧口径", reader: reader)
        let pStore = try XCTUnwrap(app.projectDecisionStore)
        let projDecision = try await pStore.save(domain: .ae, rawTerm: "头痛", lltCode: 10_033_511, rationale: "项目新口径", reader: reader)

        let conflictRes = try await app.promoteDecisionToGlobal(projDecision)
        if case .conflict(let existing, let proposed) = conflictRes {
            XCTAssertEqual(existing.lltCode, 10_019_211)
            XCTAssertEqual(proposed.lltCode, 10_033_511)
            let replaced = try await app.promoteDecisionToGlobal(projDecision, replacing: existing)
            if case .saved = replaced {
                let globalAll = try await app.globalDecisionStore.list()
                XCTAssertEqual(globalAll.first(where: { $0.normalizedRawTerm == projDecision.normalizedRawTerm })?.lltCode, 10_033_511)
            } else {
                XCTFail("Expected .saved after confirming conflict replacement")
            }
        } else {
            XCTFail("Expected .conflict when promoting differing LLT for same normalized term")
        }

        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(
                rootView: DecisionLibraryView(appState: app)
                    .environment(\.palette, AppPalette(scheme: scheme))
                    .environment(\.colorScheme, scheme)
                    .frame(width: 1120, height: 740)
            )
            host.frame = NSRect(x: 0, y: 0, width: 1120, height: 740)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, 1120, accuracy: 0.5)
        }
    }

    @MainActor
    func testV25SettingsSingleProbeAndSheetsLightDark() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try makeBlindFixReader(in: dir)
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir.appending(path: "cache"))
        let scanned = try DictionaryDiscovery.scan(roots: [dir])
        app.releases = scanned.releases
        if let release = scanned.releases.first {
            app.selectRelease(release)
            await app.buildTask?.value
        }

        let target = RecodeTarget(termID: "t1", rawTerm: "头痛", codingType: .ae, decision: nil, suggestion: nil)
        for scheme in [ColorScheme.light, .dark] {
            let p = AppPalette(scheme: scheme)
            let editorHost = NSHostingView(
                rootView: ProjectEditorSheet(appState: app, editing: nil)
                    .environment(\.palette, p)
                    .environment(\.colorScheme, scheme)
                    .frame(width: 560, height: 520)
            )
            editorHost.frame = NSRect(x: 0, y: 0, width: 560, height: 520)
            editorHost.layoutSubtreeIfNeeded()
            XCTAssertEqual(editorHost.bounds.width, 560, accuracy: 0.5)

            let recodeHost = NSHostingView(
                rootView: RecodeSheet(appState: app, target: target)
                    .environment(\.palette, p)
                    .environment(\.colorScheme, scheme)
                    .frame(width: 720, height: 620)
            )
            recodeHost.frame = NSRect(x: 0, y: 0, width: 720, height: 620)
            recodeHost.layoutSubtreeIfNeeded()
            XCTAssertEqual(recodeHost.bounds.width, 720, accuracy: 0.5)
        }
        XCTAssertEqual(app.endpointID, .cms)
    }

    // MARK: - v2.5 Blind-Fix Frontend Wiring Regressions

    @MainActor
    func testV25BlindFixReviewZeroSecondaryFilterAndCandidateDifferenceBadges() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try makeBlindFixReader(in: dir)
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir.appending(path: "cache"))
        let scanned = try DictionaryDiscovery.scan(roots: [dir])
        app.releases = scanned.releases
        if let rel = scanned.releases.first {
            app.selectRelease(rel)
            await app.buildTask?.value
        }
        let project = StudyProject(studyCode: "SYN-BF-01", name: "盲测修复核验项目", dictionary: DictionaryIdentity(reader: reader))
        let savedProj = try await app.saveProject(project)
        try await app.selectProject(savedProj)

        // Linked review workbook: row 2 consistent (头痛→头痛), row 3 candidateDifference (头痛→偏头痛), row 4 invalid code
        let csvURL = dir.appending(path: "bf-review.csv")
        let csv = [
            "SUBJID,VISIT,AETERM,LLTCODE,LLTTERM,PTCODE,PTTERM",
            "S001,V1,头痛,10019211,头痛,10019211,头痛",
            "S002,V1,头痛,10033511,偏头痛,10033511,偏头痛",
            "S003,V2,发热,99999999,无效代码,10037660,发热"
        ].joined(separator: "\n")
        try csv.write(to: csvURL, atomically: true, encoding: .utf8)
        let doc = try ListingParser.parse(url: csvURL)
        try await app.importWorkbench(doc, mode: .review, label: "盲测审核")
        let table = try XCTUnwrap(app.coding.selectedTable)
        XCTAssertEqual(table.rows.map(\.reviewStatus), [.consistent, .needsReview, .needsReview])
        XCTAssertNotNil(table.rows[1].candidateDifference)

        // Zero secondary filter parity between rowQuery() and visibleIndices()
        let query = app.coding.rowQuery()
        XCTAssertEqual(query(table), app.coding.visibleIndices())
        app.coding.reviewFilter = .needsReview
        app.coding.reviewSeveritySubFilter = .candidateDifference
        XCTAssertEqual(app.coding.rowQuery()(table), [1, 2])
        XCTAssertEqual(app.coding.visibleIndices(), [1, 2])
        app.coding.reviewFilter = .consistent
        XCTAssertEqual(app.coding.visibleIndices(), [0])
        app.coding.reviewFilter = .all
        app.coding.reviewSeveritySubFilter = .all

        // Table renders candidateDifference badge in findings column (not blank, never 核查一致) & uses 存入全局通用决策库
        let parent = DualFrozenCodingTableRepresentable(
            table: table,
            visibleRowIndices: Array(table.rows.indices),
            tableRevision: 1,
            filters: [],
            sort: .original,
            hiddenColumnIndices: [],
            savedColumnWidths: [:],
            occurrenceCountByTerm: [:],
            freezeCodingColumns: true,
            expandCodingColumns: false,
            compactRowDensity: false,
            frozenPaneWidth: 420,
            selectedOriginalRow: nil,
            selectedOriginalRows: [],
            scrollRequestNonce: nil,
            scrollRequestRowNumber: nil,
            pendingFilterPopoverColumnKey: nil,
            language: .zh,
            palette: AppPalette(scheme: .light),
            isLocked: false,
            workbenchMode: .review,
            isInProject: true,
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
        let container = DualFrozenContainerView(frame: NSRect(x: 0, y: 0, width: 1148, height: 420))
        let coord = parent.makeCoordinator()
        coord.container = container
        container.leftTableView.delegate = coord
        container.leftTableView.dataSource = coord
        container.leftTableView.coordinator = coord
        container.rightTableView.delegate = coord
        container.rightTableView.dataSource = coord
        container.rightTableView.coordinator = coord
        coord.applyAppearance(palette: parent.palette)
        coord.syncData(from: parent)

        let findingsIdx = container.rightTableView.column(withIdentifier: .init("findings"))
        XCTAssertGreaterThanOrEqual(findingsIdx, 0)
        let findingsCol = container.rightTableView.tableColumns[findingsIdx]
        let diffCell = coord.tableView(container.rightTableView, viewFor: findingsCol, row: 1)
        let labels = diffCell?.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? NSTextField }.map(\.stringValue) ?? []
        let expectedDiff = try XCTUnwrap(table.rows[1].candidateDifference?.rawValue)
        XCTAssertTrue(labels.contains { $0.contains(expectedDiff) }, "Expected candidateDifference badge '\(expectedDiff)', got \(labels)")
        XCTAssertFalse(labels.contains { $0.contains("核查一致") })

        let menu = coord.buildContextMenu(forVisibleRow: 0, clickedTable: container.leftTableView, clickedColumnIndex: 0)
        XCTAssertEqual(menu?.items.contains { $0.title == "存入全局通用决策库" }, true)
        XCTAssertEqual(menu?.items.contains { $0.title.contains("同时存入") }, false)

        // Unlinked pure-code review row passes nil termID and stays in submitted.id review-only menu branch
        let pureCSV = dir.appending(path: "pure-code.csv")
        try "AELLTCD,AEPTCD\n10019211,10019211\n".write(to: pureCSV, atomically: true, encoding: .utf8)
        let pureDoc = try ListingParser.parse(url: pureCSV)
        try await app.importWorkbench(pureDoc, mode: .review, label: "纯编码")
        let pureSession = try XCTUnwrap(app.coding.session)
        let pureReviewRows = await pureSession.reviewRows
        let pureSub = try XCTUnwrap(pureReviewRows.first)
        try await app.applyReview(ids: [pureSub.id], lltCode: nil, note: "核对", expected: try XCTUnwrap(app.coding.revisionToken))
        let pureTable = try XCTUnwrap(app.coding.selectedTable)
        XCTAssertNil(pureTable.rows[0].termID)
        XCTAssertNotNil(pureTable.rows[0].coding)
        var pickedTermID: String? = "sentinel"
        let pureParent = DualFrozenCodingTableRepresentable(
            table: pureTable,
            visibleRowIndices: [0],
            tableRevision: 1,
            filters: [],
            sort: .original,
            hiddenColumnIndices: [],
            savedColumnWidths: [:],
            occurrenceCountByTerm: [:],
            freezeCodingColumns: true,
            expandCodingColumns: false,
            compactRowDensity: false,
            frozenPaneWidth: 420,
            selectedOriginalRow: nil,
            selectedOriginalRows: [],
            scrollRequestNonce: nil,
            scrollRequestRowNumber: nil,
            pendingFilterPopoverColumnKey: nil,
            language: .zh,
            palette: AppPalette(scheme: .light),
            isLocked: false,
            workbenchMode: .review,
            isInProject: true,
            onSelectRow: { _, tid in pickedTermID = tid },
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
        let pureCoord = pureParent.makeCoordinator()
        pureCoord.container = container
        pureCoord.syncData(from: pureParent)
        let pureMenu = pureCoord.buildContextMenu(forVisibleRow: 0, clickedTable: container.leftTableView, clickedColumnIndex: 0)
        XCTAssertNil(pickedTermID, "Unlinked pure-code row must never expose temporary coding.id as verbatim termID")
        XCTAssertEqual(pureMenu?.items.contains { $0.title == "修改编码…" }, true)
        XCTAssertEqual(pureMenu?.items.contains { $0.title == "存入全局通用决策库" }, false)
    }

    @MainActor
    func testV25BlindFixMapperDefaultModeAndUnpairedCodingColumns() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try makeBlindFixReader(in: dir)
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir.appending(path: "cache"))

        let blankDoc = try ListingParser.parse(data: Data("AETERM,AETERM_LLT_CD\n头痛, \n".utf8), filename: "blank.csv")
        XCTAssertEqual(blankDoc.defaultWorkbenchMode, .coding)

        let ambDoc = try ListingParser.parse(data: Data("AETERM,MHTERM,LLTCODE\n头痛,恶心,10019211\n".utf8), filename: "amb.csv")
        XCTAssertEqual(ambDoc.defaultWorkbenchMode, .review)
        let targets = ambDoc.defaultCodingSelection()
        XCTAssertEqual(ambDoc.unpairedCodingColumns(for: targets).map(\.columnIndex), [2])
        XCTAssertTrue(ambDoc.unpairedCodingColumns(for: targets, bindings: [targets[0].reference: [2]]).isEmpty)

        for doc in [blankDoc, ambDoc] {
            app.coding.document = doc
            for scheme in [ColorScheme.light, .dark] {
                let p = AppPalette(scheme: scheme)
                let host = NSHostingView(
                    rootView: ColumnMapperSheet(appState: app)
                        .environment(\.palette, p)
                        .environment(\.colorScheme, scheme)
                        .frame(width: 820, height: 600)
                )
                host.frame = NSRect(x: 0, y: 0, width: 820, height: 600)
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.bounds.width, 820, accuracy: 0.5)
            }
        }
    }

    @MainActor
    func testV25BlindFixGlobalConflictModalAndStaleReconflict() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try makeBlindFixReader(in: dir)
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir.appending(path: "cache"))
        let scanned = try DictionaryDiscovery.scan(roots: [dir])
        app.releases = scanned.releases
        if let rel = scanned.releases.first {
            app.selectRelease(rel)
            await app.buildTask?.value
        }

        let old = try await app.globalDecisionStore.save(domain: .ae, rawTerm: "头痛", lltCode: 10_019_211, rationale: "旧口径", reader: reader)
        let proposed = SavedDecision(
            domain: .ae, normalizedRawTerm: old.normalizedRawTerm, dictionaryVersion: old.dictionaryVersion,
            lltCode: 10_033_511, ptCode: 10_033_511, socCode: 10_029_205, rationale: "新口径", updatedAt: Date(),
            sourceSignature: reader.sourceSignature
        )
        _ = app.presentGlobalConflict(.conflict(existing: old, proposed: proposed))
        XCTAssertTrue(app.hasAnyOverlayOpen)
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(
                rootView: DecisionPromotionConflictSheet(
                    existing: old,
                    proposed: proposed,
                    projectCode: "SYN-2026-01",
                    proposedTitleOverride: "拟写入全局通用决策",
                    reader: reader,
                    language: .zh,
                    onCancel: { app.pendingGlobalConflict = nil },
                    onConfirmOverwrite: {}
                )
                .environment(\.palette, AppPalette(scheme: scheme))
                .environment(\.colorScheme, scheme)
                .frame(width: 600, height: 340)
            )
            host.frame = NSRect(x: 0, y: 0, width: 600, height: 340)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, 600, accuracy: 0.5)
        }

        // Simulate stale update (same LLT with newer updatedAt/rationale) before confirming -> re-conflicts with latest existing
        let latest = try await app.globalDecisionStore.save(domain: .ae, rawTerm: "头痛", lltCode: 10_019_211, rationale: "中途更新", reader: reader)
        let reconflict = try await app.confirmGlobalDecision(proposed, replacing: old)
        if case .conflict(let current, _) = reconflict {
            XCTAssertEqual(current, latest)
            XCTAssertNotNil(app.pendingGlobalConflict)
            let final = try await app.confirmGlobalDecision(proposed, replacing: current)
            if case .saved = final {
                XCTAssertNil(app.pendingGlobalConflict)
            } else {
                XCTFail("Expected .saved after confirming refreshed conflict")
            }
        } else {
            XCTFail("Expected stale conflict refresh")
        }
    }

    @MainActor
    func testV25BlindFixQuickCodePhysicalLineRangeAndCopy02() throws {
        let sample = "\n头痛\n\n恶心\tBAD"
        let parsed = QuickCodeView.parseLineNumber(from: "第 4 行请按原话、域两列粘贴")
        XCTAssertEqual(parsed, 4)
        let range = try XCTUnwrap(QuickCodeView.physicalLineRange(line: 4, in: sample))
        XCTAssertEqual((sample as NSString).substring(with: range), "恶心\tBAD")

        let editor = QuickCodeTextEditor(
            text: .constant(sample),
            isFocused: .constant(false),
            focusLineRequest: (4, UUID()),
            palette: AppPalette(scheme: .light)
        )
        let coord = editor.makeCoordinator()
        XCTAssertNil(coord.lastFocusNonce)
        let scroll = NSScrollView()
        let tv = NSTextView()
        tv.string = sample
        scroll.documentView = tv
        tv.setSelectedRange(range)
        XCTAssertEqual((tv.string as NSString).substring(with: tv.selectedRange()), "恶心\tBAD")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for rel in [
            "Sources/MedDRAApp/Views/AuditWorkbenchView.swift",
            "Sources/MedDRAApp/Views/CodingWorkspaceView.swift",
            "Sources/MedDRAApp/Views/DualFrozenCodingTableView.swift",
            "Sources/MedDRAApp/Views/QuickCodeView.swift"
        ] {
            let src = try String(contentsOf: root.appending(path: rel), encoding: .utf8)
            XCTAssertFalse(src.contains("同时存入"), "Found deprecated 同时存入 in \(rel)")
            XCTAssertFalse(src.contains("域全部"), "Found deprecated 域全部 in \(rel)")
            XCTAssertFalse(src.contains("\"P0 \\("), "Found raw P0 prefix in \(rel)")
            XCTAssertFalse(src.contains("\"P1 \\("), "Found raw P1 prefix in \(rel)")
            XCTAssertFalse(src.contains("\"P2 \\("), "Found raw P2 prefix in \(rel)")
        }
    }

    @MainActor
    func testV25BlindFixExactAIFailedAndSkippedIDs() {
        let state = CodingState()
        var batch = AIBatchResult()
        batch.failedIDs = ["AE:term-fail-2", "AE:term-fail-5"]
        batch.skippedIDs = ["AE:term-skip-3"]
        state.recordAIBatchOutcome(batch: batch, eligibleBefore: ["AE:term-ok-1", "AE:term-fail-2", "AE:term-skip-3", "AE:term-fail-5"])
        XCTAssertEqual(state.lastAIBatchFailedIDs, ["AE:term-fail-2", "AE:term-fail-5"])
        XCTAssertEqual(state.lastAIBatchSkippedIDs, ["AE:term-skip-3"])
    }

    // MARK: - v2.5 Clef-2 Fast Triage & Structured Cell Location Regressions

    @MainActor
    func testV25Clef2HiddenRowSearchRevealDefersScrollUntilVisible() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try makeBlindFixReader(in: dir)
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir.appending(path: "cache"))
        let scanned = try DictionaryDiscovery.scan(roots: [dir])
        app.releases = scanned.releases
        if let rel = scanned.releases.first {
            app.selectRelease(rel)
            await app.buildTask?.value
        }

        let csvURL = dir.appending(path: "reveal-defer.csv")
        try ["SUBJID,AETERM", "S001,头痛", "S002,发热"].joined(separator: "\n").write(to: csvURL, atomically: true, encoding: .utf8)
        let doc = try ListingParser.parse(url: csvURL)
        try await app.importWorkbench(doc, mode: .coding, label: "隐藏行定位")
        let table = try XCTUnwrap(app.coding.selectedTable)
        let row2ID = try XCTUnwrap(table.rows[1].coding?.id)
        let row2Num = table.rows[1].originalRowNumber

        // Filter out row 2 via search, then locate it (simulates clicking failed/skipped chip while search hides target)
        app.coding.tableSearch = "头痛"
        XCTAssertEqual(app.coding.visibleIndices(), [0])
        app.locateTermIDInActiveTable(row2ID, severity: .p1)
        XCTAssertEqual(app.coding.tableSearch, "")
        XCTAssertEqual(app.coding.selectedTermID, row2ID)
        XCTAssertEqual(app.coding.selectedOriginalRowBySheet[table.sheetName], row2Num)
        let scrollNonce = try XCTUnwrap(app.coding.rowScrollRequest?.nonce)
        let pulseNonce = try XCTUnwrap(app.coding.rowPulseRequest?.nonce)

        var clearedScroll = false
        var clearedPulse = false
        let container = DualFrozenContainerView(frame: NSRect(x: 0, y: 0, width: 1148, height: 420))
        func makeRep(visible: [Int]) -> DualFrozenCodingTableRepresentable {
            DualFrozenCodingTableRepresentable(
                table: table,
                visibleRowIndices: visible,
                tableRevision: app.coding.tableRevision,
                filters: [],
                sort: .original,
                hiddenColumnIndices: [],
                savedColumnWidths: [:],
                occurrenceCountByTerm: [:],
                freezeCodingColumns: true,
                expandCodingColumns: false,
                compactRowDensity: false,
                frozenPaneWidth: 420,
                selectedOriginalRow: app.coding.selectedOriginalRowBySheet[table.sheetName],
                selectedOriginalRows: [],
                scrollRequestNonce: scrollNonce,
                scrollRequestRowNumber: row2Num,
                pendingFilterPopoverColumnKey: nil,
                language: .zh,
                palette: AppPalette(scheme: .light),
                isLocked: false,
                workbenchMode: .coding,
                pulseRequestNonce: pulseNonce,
                pulseRequestRowNumber: row2Num,
                pulseSeverity: .p1,
                onClearPulseRequest: { clearedPulse = true },
                onSelectRow: { _, _ in },
                onMultiSelectRows: { _ in },
                onClickLLT: { _, _ in },
                onDoubleClickLLT: { _, _ in },
                onCopyText: { _, _ in },
                onCycleSort: { _ in },
                onSetSort: { _, _ in },
                onApplyFilter: { _, _ in },
                onClearPendingFilterPopover: {},
                onClearRowScrollRequest: { clearedScroll = true },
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
        }

        let staleRep = makeRep(visible: [0])
        let coord = staleRep.makeCoordinator()
        coord.container = container
        container.leftTableView.delegate = coord
        container.leftTableView.dataSource = coord
        container.leftTableView.coordinator = coord
        container.rightTableView.delegate = coord
        container.rightTableView.dataSource = coord
        container.rightTableView.coordinator = coord
        coord.applyAppearance(palette: staleRep.palette)

        // First sync still has stale [0] list: must NOT consume scroll or pulse request!
        coord.syncData(from: staleRep)
        await Task.yield()
        XCTAssertFalse(clearedScroll, "Scroll request must wait until target row enters visibleRowIndices")
        XCTAssertFalse(clearedPulse, "Pulse request must wait until target row enters visibleRowIndices")

        // Second sync receives refreshed [0, 1] list: now consumes and clears both requests!
        coord.syncData(from: makeRep(visible: [0, 1]))
        let exp = expectation(description: "wait main async clear")
        DispatchQueue.main.async { exp.fulfill() }
        await fulfillment(of: [exp], timeout: 1.0)
        XCTAssertTrue(clearedScroll)
        XCTAssertTrue(clearedPulse)
        XCTAssertEqual(container.leftTableView.selectedRow, 1)
    }

    func testV25Clef2ListingCellErrorTargetsSecondPrefixSheetA3AndB3() throws {
        func buildTwoSheetBook(errorCell: String) throws -> ListingDocument {
            let s1 = "<row r=\"1\">\(XLSXFixture.inline("A1", "AETERM"))\(XLSXFixture.inline("B1", "MHTERM"))</row>"
                + "<row r=\"2\">\(XLSXFixture.inline("A2", "头痛"))\(XLSXFixture.inline("B2", "发热"))</row>"
            let a3 = errorCell == "A3"
                ? "<c r=\"A3\" t=\"e\"><v>#N/A</v></c>"
                : XLSXFixture.inline("A3", "咳嗽")
            let b3 = errorCell == "B3"
                ? "<c r=\"B3\" t=\"e\"><v>#N/A</v></c>"
                : XLSXFixture.inline("B3", "皮疹")
            let s2 = "<row r=\"1\">\(XLSXFixture.inline("A1", "AETERM"))\(XLSXFixture.inline("B1", "MHTERM"))</row>"
                + "<row r=\"2\">\(XLSXFixture.inline("A2", "恶心"))\(XLSXFixture.inline("B2", "头晕"))</row>"
                + "<row r=\"3\">\(a3)\(b3)</row>"
            let bytes = try XLSXFixture.zip(XLSXFixture.files(sheets: [
                ("SheetAlpha", XLSXFixture.sheet(s1)),
                ("SheetBravo", XLSXFixture.sheet(s2))
            ]))
            return try ListingParser.parse(data: bytes, filename: "prefix-\(errorCell).xlsx")
        }

        for (cellRef, expectedCol) in [("A3", 0), ("B3", 1)] {
            let doc = try buildTwoSheetBook(errorCell: cellRef)
            let targets = doc.defaultCodingSelection()
            let verified = try ListingParser.prepareSelection(doc, sheetNames: Set(targets.map(\.sheetName)))
            do {
                _ = try ListingParser.extract(verified, columnOverrides: targets, selectedMetaColumns: [])
                XCTFail("Expected ListingCellError for SheetBravo \(cellRef)")
            } catch let cell as ListingCellError {
                XCTAssertEqual(cell.sheetName, "SheetBravo")
                XCTAssertEqual(cell.originalRowNumber, 3)
                XCTAssertEqual(cell.columnIndex, expectedCol)
                let resolved = ColumnMapperSheet.resolveErrorTarget(from: cell, in: doc)
                XCTAssertEqual(resolved?.sheet, "SheetBravo")
                XCTAssertEqual(resolved?.column, expectedCol)
                XCTAssertEqual(resolved?.row, 3)
            }
        }
    }

    @MainActor
    func testV25Clef2SettingsFastTriageBindingAndZeroJEVCopy() throws {
        let app = AppState(prefsStore: .init(ephemeral: true), cache: CodingEngineTests().root())
        app.settingsSection = .ai
        app.endpointID = .cms
        for size in [CGSize(width: 960, height: 720), CGSize(width: 1380, height: 860)] {
            for scheme in [ColorScheme.light, .dark] {
                let host = NSHostingView(
                    rootView: SettingsView(appState: app)
                        .environment(\.palette, AppPalette(scheme: scheme))
                        .environment(\.colorScheme, scheme)
                        .frame(width: size.width, height: size.height)
                )
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.bounds.width, size.width, accuracy: 0.5)
            }
        }

        #if INTERNAL_DGX
        // Verify preference preservation when AI master switch toggles off/on
        let prefBefore = app.enableFastTriage
        app.aiEnabled = false
        XCTAssertEqual(app.enableFastTriage, prefBefore)
        app.aiEnabled = true
        XCTAssertEqual(app.enableFastTriage, prefBefore)
        #endif

        // Zero JEV strings anywhere in Sources/MedDRAApp
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let appDir = root.appending(path: "Sources/MedDRAApp")
        let enumerator = FileManager.default.enumerator(at: appDir, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertFalse(text.contains("JEV"), "Found banned JEV copy in \(url.lastPathComponent)")
        }

        let settingsText = try String(contentsOf: root.appending(path: "Sources/MedDRAApp/Views/SettingsSheet.swift"), encoding: .utf8)
        #if INTERNAL_DGX
        XCTAssertTrue(settingsText.contains("启用后，本机集群初判服务会收到脱敏原话、分类和本地首选术语；若首选不匹配且无需拆分，会再核对最多五个不同首选术语（PT）对应的候选；所选模型返回检索词后，查到的候选也会按同样步骤核对；初判服务不可用时，由所选模型继续处理。"))
        XCTAssertFalse(settingsText.contains("发送脱敏原话、分类与首选术语，服务不可用时自动静默跳过"))
        #endif
        let settingsLower = settingsText.lowercased()
        for banned in ["jev", "noul", "choice", "clef"] {
            XCTAssertFalse(settingsLower.contains(banned), "Found banned engineering term '\(banned)' in SettingsSheet.swift")
        }

        #if INTERNAL_DGX
        // Verify aiCompletionStrip copy presents stage1FastPass as subset of matched (never additive)
        let ws = try String(contentsOf: root.appending(path: "Sources/MedDRAApp/Views/CodingWorkspaceView.swift"), encoding: .utf8)
        XCTAssertTrue(ws.contains("（含快速初判 \\(batch.metrics.stage1FastPass) 条）"))
        XCTAssertTrue(ws.contains("含快速初判 \\(fastPassCountInScope)"))
        #endif
        let qv = try String(contentsOf: root.appending(path: "Sources/MedDRAApp/Views/QuickCodeView.swift"), encoding: .utf8)
        XCTAssertTrue(qv.contains("（手术史）"))
        XCTAssertTrue(qv.contains("（既往病史）"))
    }

    @MainActor
    func testV251UnconfiguredAIBadgesContrastAndEndpoints() async throws {
        #if !INTERNAL_DGX
        XCTAssertEqual(EndpointID.allCases, [.cms, .custom])
        XCTAssertEqual(EndpointID.allCases.map(\.title), ["CMS 网关（默认 · GLM-5.3 Flash）", "通用可配置网关"])
        #endif
        XCTAssertEqual(LLMPreset.customEfforts, ["none", "minimal", "low", "medium", "high", "xhigh", "max"])

        for scheme in [ColorScheme.light, .dark] {
            let p = AppPalette(scheme: scheme)
            let name = scheme == .dark ? "Dark" : "Light"
            let surface = NSColor(p.dataSurface)
            let subtle = NSColor(p.dataSubtle)
            let canvas = NSColor(p.canvas)
            let chrome = composite(NSColor(p.chromeBg), over: canvas)
            let sidebarCardBg = composite(
                scheme == .dark
                    ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.04)
                    : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.03),
                over: chrome
            )
            let pairs: [(String, NSColor, NSColor)] = [
                ("unconfigured.inkBody/dataSubtle", p.nsInkBody, subtle),
                ("unconfigured.inkPrimary/dataSurface", p.nsInkPrimary, surface),
                ("unconfigured.inkMuted/dataSubtle", p.nsInkMuted, subtle),
                ("sidebarStatus.inkBody/cardBg", p.nsInkBody, sidebarCardBg)
            ]
            for (label, fg, bg) in pairs {
                let ratio = contrastRatio(fg, over: bg)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name) \(label) ratio=\(String(format: "%.2f", ratio))")
            }
            XCTAssertNotEqual(p.nsInkBody, p.nsSemantic(.p0).fg)
            XCTAssertNotEqual(p.nsInkBody, p.nsSemantic(.p1).fg)
            XCTAssertEqual(codingTriageDotColor(.aiPending, palette: p, isAIConfigured: false), p.nsInkMuted)
        }

        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try makeBlindFixReader(in: dir)
        let resolver = CredentialResolver(file: dir.appending(path: "absent/.env"), environment: [:], lookup: { _ in nil })
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir, credentialResolver: resolver)
        app.aiEnabled = true
        app.activeReader = reader
        XCTAssertFalse(app.isAIConfigured)
        XCTAssertEqual(app.aiStatusSummary, "未配置 AI")
        XCTAssertNotNil(app.aiUnconfiguredReason)

        // Coding triage badge neutral copy when AI is unconfigured
        let doc = try ListingParser.parse(data: Data("AETERM,SITEID\nxyzxyzxyz,A\n头痛,A\n".utf8), filename: "unconf.csv")
        app.coding.document = doc
        await app.applyColumnMapping(overrides: doc.suggestedColumns, metaColumns: [])
        let pendingRow = try XCTUnwrap(app.coding.rowSummaries.first { $0.triage == .aiPending })
        let lightPal = AppPalette(scheme: .light)
        let badge = codingTriageBadgeStyle(pendingRow, palette: lightPal, isAIConfigured: false)
        XCTAssertEqual(badge.text, "待人工确认")
        XCTAssertNotEqual(badge.fg, lightPal.nsSemantic(.p0).fg)
        XCTAssertNotEqual(badge.fg, lightPal.nsSemantic(.p1).fg)

        // CodingTableRepresentable context menu shows 需配置 AI when unconfigured
        let codingRep = CodingTableRepresentable(
            rows: [pendingRow],
            structureToken: 0,
            delta: nil,
            selectedTermID: pendingRow.id,
            selectedRowIDs: [],
            pendingScrollRowID: nil,
            scrollRequestNonce: nil,
            sortColumn: .source,
            sortAscending: true,
            language: .zh,
            palette: lightPal,
            isLocked: false,
            isAIConfigured: false,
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
        let codingMenu = codingRep.makeCoordinator().buildContextMenu(for: pendingRow)
        codingMenu.update()
        XCTAssertTrue(codingMenu.items.contains { $0.title.contains("需配置 AI") })

        // DualFrozenCodingTableRepresentable coding + review menus show 需配置 AI and invoke onOpenAISettings
        let sheet = try XCTUnwrap(app.coding.sheetTables.first)
        var openedSettingsCount = 0
        for mode in [WorkbenchMode.coding, .review] {
            let dual = DualFrozenCodingTableRepresentable(
                table: sheet,
                visibleRowIndices: Array(sheet.rows.indices),
                tableRevision: 1,
                filters: [],
                sort: .original,
                hiddenColumnIndices: [],
                savedColumnWidths: [:],
                occurrenceCountByTerm: [:],
                freezeCodingColumns: true,
                expandCodingColumns: false,
                compactRowDensity: false,
                frozenPaneWidth: 400,
                selectedOriginalRow: sheet.rows.first?.originalRowNumber,
                selectedOriginalRows: [],
                scrollRequestNonce: nil,
                scrollRequestRowNumber: nil,
                pendingFilterPopoverColumnKey: nil,
                language: .zh,
                palette: lightPal,
                isLocked: false,
                isAIConfigured: false,
                workbenchMode: mode,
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
                onLocateInTree: { _ in },
                onOpenAISettings: { openedSettingsCount += 1 }
            )
            let container = DualFrozenContainerView(frame: NSRect(x: 0, y: 0, width: 1120, height: 500))
            let coord = dual.makeCoordinator()
            coord.container = container
            container.leftTableView.delegate = coord
            container.leftTableView.dataSource = coord
            container.rightTableView.delegate = coord
            container.rightTableView.dataSource = coord
            coord.syncData(from: dual)
            let menu = try XCTUnwrap(coord.buildContextMenu(forVisibleRow: 0, clickedTable: container.leftTableView, clickedColumnIndex: 0))
            menu.update()
            let item = try XCTUnwrap(menu.items.first { $0.title.contains("需配置 AI") })
            XCTAssertTrue(item.isEnabled)
            if let action = item.action {
                _ = (item.target as AnyObject?)?.perform(action, with: item)
            }
        }
        XCTAssertEqual(openedSettingsCount, 2)

        // AuditTableRepresentable context menu shows 需配置 AI when unconfigured
        let auditDoc = try ListingParser.parse(data: Data("AETERM,LLTCODE\n头痛,10019211\n".utf8), filename: "a.csv")
        let audit = try AuditEngine(document: auditDoc, reader: reader)
        let auditRow = try XCTUnwrap(audit.rows.first)
        let auditRep = AuditTableRepresentable(
            rows: [auditRow],
            resolutions: [:],
            suggestions: [:],
            reader: reader,
            revision: 0,
            selectedID: auditRow.id,
            language: .zh,
            palette: lightPal,
            isAIConfigured: false,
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
        XCTAssertTrue(auditMenu.items.contains { $0.title.contains("需配置 AI") })

        // Render all affected views in Light & Dark without crashes
        let proj = StudyProject(studyCode: "SYN-REL01", name: "测试项目", dictionary: DictionaryIdentity(reader: reader))
        let savedProj = try await app.saveProject(proj)
        app.coding.document = doc
        app.endpointID = .custom
        app.aiCustomURL = "https://example.invalid/v1"
        app.aiCustomModel = "test-model"
        app.effortByModel["test-model"] = "medium"
        XCTAssertEqual(app.effortByModel["test-model"], "medium")
        app.effortByModel.removeValue(forKey: "test-model")
        XCTAssertNil(app.effortByModel["test-model"])

        for scheme in [ColorScheme.light, .dark] {
            let p = AppPalette(scheme: scheme)
            let views: [(String, CGSize, AnyView)] = [
                ("SettingsCMS", CGSize(width: 960, height: 680), AnyView(SettingsView(appState: app))),
                ("ProjectOverview", CGSize(width: 1120, height: 720), AnyView(ProjectOverviewView(appState: app, project: savedProj))),
                ("ColumnMapper", CGSize(width: 820, height: 640), AnyView(ColumnMapperSheet(appState: app))),
                ("CodingWorkspace", CGSize(width: 1180, height: 760), AnyView(CodingWorkspaceView(appState: app))),
                ("AuditWorkbench", CGSize(width: 1180, height: 760), AnyView(AuditWorkbenchView(appState: app))),
                ("QuickCode", CGSize(width: 1180, height: 760), AnyView(QuickCodeView(appState: app))),
                ("SidebarNarrow", CGSize(width: 208, height: 520), AnyView(SidebarView(appState: app)))
            ]
            for (_, size, content) in views {
                let host = NSHostingView(
                    rootView: content
                        .environment(\.palette, p)
                        .environment(\.colorScheme, scheme)
                        .frame(width: size.width, height: size.height)
                )
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.bounds.width, size.width, accuracy: 0.5)
            }
        }

        // openAISettings navigates directly to .ai
        app.openAISettings()
        XCTAssertEqual(app.activeTab, .settings)
        XCTAssertEqual(app.settingsSection, .ai)
    }
}

private enum coordSheetNameHolder {
    @MainActor static var value: String = "SheetA"
}
