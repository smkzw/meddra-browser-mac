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
                ("highlightFg/Bg", NSColor(p.highlightFg), NSColor(p.highlightBg), 4.5)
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
    }
}
