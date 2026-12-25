import AppKit
import SwiftUI

/// Shared row view blocking AppKit's `.emphasized` background style propagation in active key windows.
class MedDRATableRowView: NSTableRowView {
    var palette: AppPalette = AppPalette(scheme: .light) {
        didSet { needsDisplay = true }
    }
    var isHovered: Bool = false {
        didSet { if oldValue != isHovered { needsDisplay = true } }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawBackground(in dirtyRect: NSRect) {
        if isHovered && !isSelected {
            palette.nsRowHover.setFill()
        } else {
            palette.nsDataSurface.setFill()
        }
        dirtyRect.fill()

        palette.nsBorderSubtle.withAlphaComponent(0.75).setFill()
        NSRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        palette.nsRowSelected.setFill()
        bounds.fill()
        palette.nsBorderSubtle.withAlphaComponent(0.85).setFill()
        NSRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5).fill()
    }
}

/// Borderless pill button immune to AppKit `.emphasized` white-on-white title inversion.
/// Always renders explicit sRGB foreground colors via `attributedTitle`.
final class TablePillButton: NSButton {
    enum PillStyle {
        case codeChip
        case action
    }

    var pillTitle: String = "" { didSet { applyStyle() } }
    var pillFont: NSFont = .systemFont(ofSize: 11, weight: .medium) { didSet { applyStyle() } }
    var enabledTextColor: NSColor = .labelColor { didSet { applyStyle() } }
    var disabledTextColor: NSColor = .secondaryLabelColor { didSet { applyStyle() } }
    var enabledBackgroundColor: NSColor = .clear { didSet { applyStyle() } }
    var disabledBackgroundColor: NSColor = .clear { didSet { applyStyle() } }
    var enabledBorderColor: NSColor = .clear { didSet { applyStyle() } }
    var disabledBorderColor: NSColor = .clear { didSet { applyStyle() } }
    var cornerRadius: CGFloat = 4 { didSet { applyStyle() } }
    var horizontalPadding: CGFloat = 6 { didSet { invalidateIntrinsicContentSize() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isBordered = false
        wantsLayer = true
        setButtonType(.momentaryChange)
        focusRingType = .none
        if let cell = cell as? NSButtonCell {
            cell.backgroundStyle = .normal
            cell.highlightsBy = []
            cell.showsStateBy = []
            cell.isBordered = false
            cell.imageDimsWhenDisabled = false
        }
    }

    override var isEnabled: Bool {
        didSet { applyStyle() }
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        (cell as? NSButtonCell)?.backgroundStyle = .normal
        applyStyle()
    }

    func configure(title: String, font: NSFont, palette: AppPalette, style: PillStyle) {
        pillTitle = title
        pillFont = font
        switch style {
        case .codeChip:
            enabledTextColor = palette.nsInkBody
            disabledTextColor = palette.nsSecondaryDisabledFg
            enabledBackgroundColor = palette.nsDataSubtle
            disabledBackgroundColor = palette.nsSecondaryDisabledBg
            enabledBorderColor = palette.nsBorderSubtle
            disabledBorderColor = palette.nsSecondaryDisabledBorder
            cornerRadius = 4
            horizontalPadding = 5
        case .action:
            enabledTextColor = palette.nsInkBody
            disabledTextColor = palette.nsSecondaryDisabledFg
            enabledBackgroundColor = palette.nsDataSurface
            disabledBackgroundColor = palette.nsSecondaryDisabledBg
            enabledBorderColor = palette.nsBorderStrong
            disabledBorderColor = palette.nsSecondaryDisabledBorder
            cornerRadius = 5
            horizontalPadding = 8
        }
        applyStyle()
        invalidateIntrinsicContentSize()
    }

    func applyStyle() {
        if let cell = cell as? NSButtonCell {
            cell.backgroundStyle = .normal
            cell.highlightsBy = []
        }
        let fg = isEnabled ? enabledTextColor : disabledTextColor

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail

        let attr = NSAttributedString(
            string: pillTitle,
            attributes: [
                .font: pillFont,
                .foregroundColor: fg,
                .paragraphStyle: paragraph
            ]
        )
        attributedTitle = attr
        attributedAlternateTitle = attr

        layer?.backgroundColor = nil
        layer?.borderColor = nil
        layer?.borderWidth = 0
        layer?.cornerRadius = cornerRadius
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let bg = isEnabled ? enabledBackgroundColor : disabledBackgroundColor
        let border = isEnabled ? enabledBorderColor : disabledBorderColor
        let fg = isEnabled ? enabledTextColor : disabledTextColor

        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: cornerRadius, yRadius: cornerRadius)
        bg.setFill()
        path.fill()
        border.setStroke()
        path.lineWidth = 0.75
        path.stroke()

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail

        let attr = NSAttributedString(
            string: pillTitle,
            attributes: [
                .font: pillFont,
                .foregroundColor: fg,
                .paragraphStyle: paragraph
            ]
        )
        let textSize = attr.size()
        let textRect = NSRect(
            x: 0,
            y: (bounds.height - textSize.height) * 0.5,
            width: bounds.width,
            height: textSize.height
        )
        attr.draw(in: textRect)
    }

    override var intrinsicContentSize: NSSize {
        let size = (pillTitle as NSString).size(withAttributes: [.font: pillFont])
        return NSSize(width: ceil(size.width) + horizontalPadding * 2, height: max(ceil(size.height) + 4, 18))
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func invoke() { handler() }
}
