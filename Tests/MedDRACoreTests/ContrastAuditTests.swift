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
}
