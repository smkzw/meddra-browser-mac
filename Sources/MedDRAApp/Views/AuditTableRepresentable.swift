import AppKit
import MedDRACore
import SwiftUI

/// 120fps AppKit NSTableView for Coding Audit row-level inspection (fixed 54pt rows, OK silent).
struct AuditTableRepresentable: NSViewRepresentable {
    let rows: [AuditRow]
    let resolutions: [ReviewRowID: AuditResolution]
    let revision: UInt64
    let selectedID: ReviewRowID?
    let language: TermLanguage
    let palette: AppPalette
    let onSelect: (ReviewRowID) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        let table = NSTableView()
        table.style = .plain
        table.rowHeight = 54
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.backgroundColor = palette.nsDataSurface
        table.headerView = NSTableHeaderView()
        table.focusRingType = .none

        let specs: [(NSUserInterfaceItemIdentifier, String, CGFloat, CGFloat, CGFloat)] = [
            (.init("risk"), "风险", 68, 60, 82),
            (.init("verbatim"), "原话 / 位置", 220, 140, 420),
            (.init("submitted"), "原编码", 200, 140, 360),
            (.init("findings"), "核查发现", 240, 150, 500),
            (.init("resolution"), "处置", 86, 72, 110)
        ]

        for (id, title, width, minW, maxW) in specs {
            let col = NSTableColumn(identifier: id)
            col.title = title
            col.width = width
            col.minWidth = minW
            col.maxWidth = maxW
            col.isEditable = false
            col.resizingMask = [.userResizingMask, .autoresizingMask]
            table.addTableColumn(col)
        }

        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        scroll.documentView = table
        context.coordinator.tableView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        guard let table = coord.tableView else { return }

        let needsReload = coord.lastRevision != revision
            || coord.lastCount != rows.count
            || coord.lastIsDark != palette.isDark
            || coord.lastLanguage != language

        if needsReload {
            coord.lastRevision = revision
            coord.lastCount = rows.count
            coord.lastIsDark = palette.isDark
            coord.lastLanguage = language
            coord.rows = rows
            coord.resolutions = resolutions
            table.backgroundColor = palette.nsDataSurface
            table.reloadData()
        }

        coord.syncSelection(selectedID: selectedID, in: table)
    }

    final class AuditRowView: NSTableRowView {
        var palette: AppPalette = AppPalette(scheme: .light) { didSet { needsDisplay = true } }
        override func drawBackground(in dirtyRect: NSRect) {
            palette.nsDataSurface.setFill()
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

    private final class BadgeCell: NSTableCellView {
        let box = NSView()
        let label = NSTextField(labelWithString: "")
        override init(frame: NSRect) {
            super.init(frame: frame)
            box.wantsLayer = true
            box.layer?.cornerRadius = 4
            box.layer?.borderWidth = 0.75
            box.translatesAutoresizingMaskIntoConstraints = false
            label.font = .systemFont(ofSize: 10.5, weight: .semibold)
            label.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(label)
            addSubview(box)
            NSLayoutConstraint.activate([
                box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                box.centerYAnchor.constraint(equalTo: centerYAnchor),
                label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
                label.topAnchor.constraint(equalTo: box.topAnchor, constant: 2),
                label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -2)
            ])
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    private final class TwoLineCell: NSTableCellView {
        let top = NSTextField(labelWithString: "")
        let bottom = NSTextField(labelWithString: "")
        override init(frame: NSRect) {
            super.init(frame: frame)
            top.font = .systemFont(ofSize: 12.5, weight: .semibold)
            top.lineBreakMode = .byTruncatingTail
            top.translatesAutoresizingMaskIntoConstraints = false
            bottom.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            bottom.lineBreakMode = .byTruncatingTail
            bottom.translatesAutoresizingMaskIntoConstraints = false
            addSubview(top)
            addSubview(bottom)
            NSLayoutConstraint.activate([
                top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                top.topAnchor.constraint(equalTo: topAnchor, constant: 9),
                bottom.leadingAnchor.constraint(equalTo: top.leadingAnchor),
                bottom.trailingAnchor.constraint(equalTo: top.trailingAnchor),
                bottom.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 2)
            ])
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: AuditTableRepresentable
        weak var tableView: NSTableView?
        var rows: [AuditRow] = []
        var resolutions: [ReviewRowID: AuditResolution] = [:]
        var lastRevision: UInt64 = .max
        var lastCount: Int = -1
        var lastIsDark = false
        var lastLanguage: TermLanguage = .bilingual
        private var syncing = false

        init(parent: AuditTableRepresentable) {
            self.parent = parent
            self.lastIsDark = parent.palette.isDark
            self.lastLanguage = parent.language
        }

        func syncSelection(selectedID: ReviewRowID?, in table: NSTableView) {
            let target: IndexSet
            if let id = selectedID, let idx = rows.firstIndex(where: { $0.id == id }) {
                target = IndexSet(integer: idx)
            } else {
                target = IndexSet()
            }
            guard table.selectedRowIndexes != target else { return }
            syncing = true
            table.selectRowIndexes(target, byExtendingSelection: false)
            syncing = false
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rv = AuditRowView()
            rv.palette = parent.palette
            return rv
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let table = tableView else { return }
            let r = table.selectedRow
            if r >= 0 && r < rows.count {
                parent.onSelect(rows[r].id)
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < rows.count, let id = tableColumn?.identifier else { return nil }
            let item = rows[row]
            let pal = parent.palette
            let resolution = resolutions[item.id]

            switch id.rawValue {
            case "risk":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? BadgeCell) ?? BadgeCell()
                v.identifier = id
                if item.risk == .ok {
                    // Normal OK row stays silent without green pill clutter!
                    v.box.isHidden = true
                } else {
                    let s = pal.nsSemantic(item.risk.severity)
                    v.box.isHidden = false
                    v.label.stringValue = item.risk.rawValue
                    v.label.textColor = s.fg
                    v.box.layer?.backgroundColor = s.bg.cgColor
                    v.box.layer?.borderColor = s.border.cgColor
                }
                return v

            case "verbatim":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? TwoLineCell) ?? TwoLineCell()
                v.identifier = id
                v.top.stringValue = item.rawTerm.isEmpty ? "（无原话）" : item.rawTerm
                v.top.textColor = item.rawTerm.isEmpty ? pal.nsInkTertiary : pal.nsInkPrimary
                v.bottom.stringValue = "\(item.domain.shortBadge) · \(item.id.sheet) 第 \(item.id.row) 行"
                v.bottom.textColor = pal.nsInkMuted
                return v

            case "submitted":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? TwoLineCell) ?? TwoLineCell()
                v.identifier = id
                let lltText = item.submittedLLT.map(String.init) ?? (item.llt.map { String($0.code) } ?? "未提供")
                let nameText = item.llt?.displayPrimary(language: parent.language) ?? item.original.values.first ?? ""
                v.top.stringValue = nameText.isEmpty ? lltText : nameText
                v.top.font = .systemFont(ofSize: 12.5, weight: .medium)
                v.top.textColor = pal.nsInkPrimary
                v.bottom.stringValue = "LLT \(lltText)" + (item.pt.map { " · PT \($0.codeText)" } ?? "")
                v.bottom.textColor = pal.nsInkMuted
                return v

            case "findings":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? TwoLineCell) ?? TwoLineCell()
                v.identifier = id
                if item.findings.isEmpty {
                    v.top.stringValue = ""
                    v.bottom.stringValue = ""
                } else {
                    v.top.stringValue = item.findings.map(\.reason).joined(separator: "、")
                    v.top.font = .systemFont(ofSize: 12, weight: .medium)
                    v.top.textColor = pal.nsSemantic(item.risk.severity).fg
                    v.bottom.stringValue = item.soc.map { "主 SOC：\($0.displayPrimary(language: parent.language))" } ?? ""
                    v.bottom.textColor = pal.nsInkMuted
                }
                return v

            case "resolution":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? BadgeCell) ?? BadgeCell()
                v.identifier = id
                if let res = resolution {
                    let s = res.query ? pal.nsSemantic(.p1) : pal.nsSemantic(.p2)
                    v.box.isHidden = false
                    v.label.stringValue = res.query ? "待质疑" : "已调整"
                    v.label.textColor = s.fg
                    v.box.layer?.backgroundColor = s.bg.cgColor
                    v.box.layer?.borderColor = s.border.cgColor
                } else {
                    v.box.isHidden = true
                }
                return v

            default:
                return nil
            }
        }
    }
}
