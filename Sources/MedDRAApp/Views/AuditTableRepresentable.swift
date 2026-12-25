import AppKit
import MedDRACore
import SwiftUI

/// 120fps AppKit NSTableView for Coding Audit row-level inspection (fixed 54pt rows, OK silent, UX-02 native menus).
struct AuditTableRepresentable: NSViewRepresentable {
    let rows: [AuditRow]
    let resolutions: [ReviewRowID: AuditResolution]
    let revision: UInt64
    let selectedID: ReviewRowID?
    let language: TermLanguage
    let palette: AppPalette
    let onSelect: (ReviewRowID) -> Void
    let onAcceptSuggested: (AuditRow) -> Void
    let onConfirmOriginal: (AuditRow) -> Void
    let onRecode: (AuditRow) -> Void
    let onRequestAI: (AuditRow) -> Void
    let onQuery: (AuditRow) -> Void
    let onSaveDecision: (AuditRow) -> Void
    let onUndoResolution: (AuditRow) -> Void
    let onLocateInTree: (AuditRow) -> Void
    let onCopyVerbatimAndFindings: (AuditRow) -> Void
    let onCopyOriginalCode: (AuditRow) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        let table = AuditNSTableView()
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
            (.init("resolution"), "处置", 96, 80, 118)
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
        table.coordinator = context.coordinator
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
            table.enumerateAvailableRowViews { rowView, _ in
                if let rv = rowView as? AuditRowView { rv.palette = palette }
            }
            table.reloadData()
        }

        coord.syncSelection(selectedID: selectedID, in: table)
    }

    final class AuditNSTableView: NSTableView {
        weak var coordinator: Coordinator?
        private var trackingAreaRef: NSTrackingArea?
        var hoveredRow: Int = -1 {
            didSet {
                guard oldValue != hoveredRow else { return }
                if oldValue >= 0 && oldValue < numberOfRows,
                   let rv = rowView(atRow: oldValue, makeIfNecessary: false) as? AuditRowView {
                    rv.isHovered = false
                }
                if hoveredRow >= 0 && hoveredRow < numberOfRows,
                   let rv = rowView(atRow: hoveredRow, makeIfNecessary: false) as? AuditRowView {
                    rv.isHovered = true
                }
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingAreaRef = area
        }

        override func mouseMoved(with event: NSEvent) {
            hoveredRow = row(at: convert(event.locationInWindow, from: nil))
        }

        override func mouseExited(with event: NSEvent) {
            hoveredRow = -1
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let pt = convert(event.locationInWindow, from: nil)
            let r = row(at: pt)
            guard r >= 0, let coord = coordinator, r < coord.rows.count else { return nil }
            if !selectedRowIndexes.contains(r) {
                selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
            }
            let item = coord.rows[r]
            let res = coord.resolutions[item.id]
            return coord.buildContextMenu(for: item, resolution: res)
        }
    }

    final class AuditRowView: MedDRATableRowView {}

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
        weak var tableView: AuditNSTableView?
        var rows: [AuditRow] = []
        var resolutions: [ReviewRowID: AuditResolution] = [:]
        var lastRevision: UInt64 = .max
        var lastCount: Int = -1
        var lastIsDark = false
        var lastLanguage: TermLanguage = .bilingual
        private var previousSelectedIndexes = IndexSet()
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
            let previous = table.selectedRowIndexes
            guard previous != target else { return }
            syncing = true
            table.selectRowIndexes(target, byExtendingSelection: false)
            syncing = false
            previousSelectedIndexes = target
            let changed = previous.symmetricDifference(target).filteredIndexSet { $0 < table.numberOfRows }
            if !changed.isEmpty {
                table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rv = AuditRowView()
            rv.palette = parent.palette
            rv.isHovered = (tableView as? AuditNSTableView)?.hoveredRow == row
            return rv
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let table = tableView else { return }
            let idxs = table.selectedRowIndexes
            let changed = previousSelectedIndexes.symmetricDifference(idxs).filteredIndexSet { $0 < table.numberOfRows }
            previousSelectedIndexes = idxs
            let r = table.selectedRow
            if r >= 0 && r < rows.count {
                parent.onSelect(rows[r].id)
            }
            if !changed.isEmpty {
                table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < rows.count, let id = tableColumn?.identifier else { return nil }
            let item = rows[row]
            let pal = parent.palette
            let resolution = resolutions[item.id]
            let isSelected = tableView.selectedRowIndexes.contains(row)
            let subColor = isSelected ? pal.nsSelectedSubLabel : pal.nsInkMuted

            switch id.rawValue {
            case "risk":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? BadgeCell) ?? BadgeCell()
                v.identifier = id
                if item.risk == .ok {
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
                v.top.textColor = item.rawTerm.isEmpty ? subColor : pal.nsInkPrimary
                v.bottom.stringValue = "\(item.domain.shortBadge) · \(item.id.sheet) 第 \(item.id.row) 行"
                v.bottom.textColor = subColor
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
                v.bottom.textColor = subColor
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
                    v.bottom.textColor = subColor
                }
                return v

            case "resolution":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? BadgeCell) ?? BadgeCell()
                v.identifier = id
                if let res = resolution {
                    let sev: SeverityLevel = {
                        switch res.kind {
                        case .confirmed: return .ok
                        case .changed: return .p2
                        case .query: return .p1
                        }
                    }()
                    let s = pal.nsSemantic(sev)
                    v.box.isHidden = false
                    v.label.stringValue = res.kind.rawValue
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

        func buildContextMenu(for item: AuditRow, resolution: AuditResolution?) -> NSMenu {
            let menu = NSMenu()
            func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
                let mi = ClosureMenuItem(title: title, handler: action)
                mi.isEnabled = enabled
                menu.addItem(mi)
            }

            let origCode = item.submittedLLT ?? item.llt?.code
            let canConfirmOriginal = origCode != nil && item.llt?.code == origCode && item.risk != .p0 && item.risk != .p1

            add("采纳建议编码", enabled: item.llt?.current == true) { [weak self] in
                self?.parent.onAcceptSuggested(item)
            }
            add("确认原编码", enabled: canConfirmOriginal) { [weak self] in
                self?.parent.onConfirmOriginal(item)
            }
            add("修改编码…") { [weak self] in
                self?.parent.onRecode(item)
            }
            add("发起 AI 复核", enabled: !item.rawTerm.isEmpty) { [weak self] in
                self?.parent.onRequestAI(item)
            }
            add("标记待质疑…") { [weak self] in
                self?.parent.onQuery(item)
            }
            add("存入决策库", enabled: (resolution?.lltCode ?? item.llt?.code) != nil && resolution?.query != true) { [weak self] in
                self?.parent.onSaveDecision(item)
            }
            add("撤销本行处置", enabled: resolution != nil) { [weak self] in
                self?.parent.onUndoResolution(item)
            }
            menu.addItem(.separator())
            add("在 5 级树中定位", enabled: item.llt != nil) { [weak self] in
                self?.parent.onLocateInTree(item)
            }
            menu.addItem(.separator())
            add("复制原话与审核发现") { [weak self] in
                self?.parent.onCopyVerbatimAndFindings(item)
            }
            add("复制原编码", enabled: origCode != nil || !item.original.isEmpty) { [weak self] in
                self?.parent.onCopyOriginalCode(item)
            }
            return menu
        }
    }
}
