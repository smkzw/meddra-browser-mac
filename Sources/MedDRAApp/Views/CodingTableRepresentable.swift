import AppKit
import MedDRACore
import SwiftUI

// MARK: - 120fps AppKit NSTableView wrapper for Batch Coding (fixed 54pt rows, O(1) delta updates)
struct CodingTableRepresentable: NSViewRepresentable {
    static func canAcceptDisplayedRow(_ item: CodingRowSummary, isLocked: Bool) -> Bool {
        guard !isLocked else { return false }
        guard item.llt != nil else { return false }
        guard item.risk != .p0 && item.risk != .p1 else { return false }
        guard item.sourceKind != .compound && item.sourceKind != .nonCurrent && item.sourceKind != .conflict else { return false }
        // Matches backend CodingSession.acceptDisplayed: decisions[id]?.state == .pending
        guard (item.status == .matched || item.status == .attention),
              item.sourceKind != .inherited,
              item.sourceKind != .manual else { return false }
        return true
    }

    static func canRequestAIRow(_ item: CodingRowSummary, isLocked: Bool) -> Bool {
        guard !isLocked else { return false }
        guard item.risk != .p0 && item.risk != .p1 else { return false }
        guard item.sourceKind != .compound,
              item.sourceKind != .nonCurrent,
              item.sourceKind != .saved,
              item.sourceKind != .ambiguous,
              item.sourceKind != .manual,
              item.sourceKind != .inherited else { return false }
        guard item.status == .matched || item.status == .attention else { return false }
        return true
    }

    static func canSaveDecisionRow(_ item: CodingRowSummary, isLocked: Bool) -> Bool {
        guard !isLocked else { return false }
        guard item.llt != nil else { return false }
        guard item.status == .matched || item.status == .adjusted else { return false }
        guard item.risk != .p0 && item.risk != .p1 else { return false }
        guard item.sourceKind != .compound && item.sourceKind != .nonCurrent && item.sourceKind != .conflict else { return false }
        return true
    }

    let rows: [CodingRowSummary]
    let structureToken: UInt64
    let delta: CodingRowDelta?
    let selectedTermID: String?
    let selectedRowIDs: Set<String>
    let pendingScrollRowID: String?
    let scrollRequestNonce: UUID?
    let sortColumn: CodingSortColumn
    let sortAscending: Bool
    let language: TermLanguage
    let palette: AppPalette
    let isLocked: Bool
    var isAIConfigured: Bool = true
    var exceptionCountsByTermID: [String: Int] = [:]
    let canInheritRow: (String) -> Bool

    let onSelectRow: (String) -> Void
    let onMultiSelectChange: (Set<String>) -> Void
    let onClickLLT: (String) -> Void
    let onDoubleClickLLT: (String) -> Void
    var onClickOccurrenceBadge: ((CodingRowSummary) -> Void)? = nil
    let onCopyCode: (UInt32) -> Void
    let onCopyRaw: (String) -> Void
    let onCopyVerbatimAndCoding: (CodingRowSummary) -> Void
    let onAcceptDisplayed: (String, UInt32) -> Void
    let onRequestAI: (String) -> Void
    let onApplyInherited: (String) -> Void
    let onBatchQuery: ([String]) -> Void
    let onBatchIgnore: ([String]) -> Void
    let onExportSelected: ([String]) -> Void
    let onCopyBatchFormatted: ([CodingRowSummary]) -> Void
    let onRecode: (String) -> Void
    let onQuery: (String) -> Void
    let onIgnore: (String) -> Void
    let onClearDecision: (String) -> Void
    let onSaveDecision: (String) -> Void
    let onLocateInTree: (String) -> Void
    let onSortChange: (CodingSortColumn) -> Void
    let onClearPendingScroll: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        let table = CodingNSTableView()
        table.style = .plain
        table.rowHeight = 54
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.backgroundColor = palette.nsDataSurface
        table.headerView = NSTableHeaderView()
        table.focusRingType = .none

        let specs: [(NSUserInterfaceItemIdentifier, String, CGFloat, CGFloat, CGFloat, String?)] = [
            (.init("status"), "", 28, 28, 32, "state"),
            (.init("verbatim"), "原话 / 域", 220, 150, 420, "rawTerm"),
            (.init("llt"), "LLT / PT · 主 SOC", 340, 220, 680, "primarySOC"),
            (.init("source"), "状态 / 来源", 136, 112, 210, "score"),
            (.init("actions"), "", 108, 96, 120, nil)
        ]

        for (id, title, width, minW, maxW, sortKey) in specs {
            let col = NSTableColumn(identifier: id)
            col.title = title
            col.width = width
            col.minWidth = minW
            col.maxWidth = maxW
            col.isEditable = false
            col.resizingMask = id.rawValue == "status" || id.rawValue == "actions" ? .autoresizingMask : [.userResizingMask, .autoresizingMask]
            if let sortKey {
                col.sortDescriptorPrototype = NSSortDescriptor(key: sortKey, ascending: true)
            }
            table.addTableColumn(col)
        }

        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.doubleAction = #selector(Coordinator.handleTableDoubleClick(_:))
        table.coordinator = context.coordinator

        scroll.documentView = table
        context.coordinator.tableView = table
        context.coordinator.applyAppearance(palette: palette)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        guard let table = coord.tableView else { return }

        let paletteChanged = coord.lastIsDark != palette.isDark
        let langChanged = coord.lastLanguage != language
        let lockChanged = coord.lastIsLocked != isLocked

        if paletteChanged {
            coord.applyAppearance(palette: palette)
        }

        // O(1) single-row delta update path when structure/filter/sort order haven't changed
        let sameStructure = coord.lastStructureToken == structureToken
            && !paletteChanged && !langChanged && !lockChanged
            && coord.hasSameRowOrder(as: rows)

        if sameStructure {
            if let delta, delta.revision != coord.lastDeltaRevision {
                coord.lastDeltaRevision = delta.revision
                if let visibleIdx = coord.idToIndex[delta.row.id],
                   visibleIdx < rows.count,
                   rows[visibleIdx].id == delta.row.id {
                    coord.rows[visibleIdx] = rows[visibleIdx]
                    let allCols = IndexSet(integersIn: 0..<table.numberOfColumns)
                    table.reloadData(forRowIndexes: IndexSet(integer: visibleIdx), columnIndexes: allCols)
                } else {
                    coord.cancelPendingLLTClick()
                    coord.rows = rows
                    coord.rebuildIndex()
                    table.reloadData()
                }
            }
        } else {
            coord.cancelPendingLLTClick()
            coord.lastStructureToken = structureToken
            coord.lastDeltaRevision = delta?.revision ?? 0
            coord.lastLanguage = language
            coord.lastIsLocked = isLocked
            coord.rows = rows
            coord.lastRowsCount = rows.count
            coord.rebuildIndex()
            table.reloadData()
        }

        // Sync selection without feedback loop (still refreshes changed rows' actions & subLabel color!)
        coord.syncSelection(selectedTermID: selectedTermID, selectedRowIDs: selectedRowIDs, in: table)

        // Restore saved scroll row or jump to keyboard-selected row
        if let targetID = pendingScrollRowID, let idx = coord.idToIndex[targetID] {
            table.scrollRowToVisible(idx)
            DispatchQueue.main.async {
                onClearPendingScroll()
            }
        } else if let nonce = scrollRequestNonce, nonce != coord.lastScrollNonce {
            coord.lastScrollNonce = nonce
            if let targetID = selectedTermID, let idx = coord.idToIndex[targetID] {
                table.scrollRowToVisible(idx)
            }
        }
    }

    // MARK: - Custom NSTableView (single NSTrackingArea for hover + dynamic value-captured context menu)
    final class CodingNSTableView: NSTableView {
        weak var coordinator: Coordinator?
        private var trackingAreaRef: NSTrackingArea?
        var hoveredRow: Int = -1 {
            didSet {
                guard oldValue != hoveredRow else { return }
                var dirty = IndexSet()
                if oldValue >= 0 && oldValue < numberOfRows { dirty.insert(oldValue) }
                if hoveredRow >= 0 && hoveredRow < numberOfRows { dirty.insert(hoveredRow) }
                if !dirty.isEmpty {
                    let actionCol = column(withIdentifier: .init("actions"))
                    if actionCol >= 0 {
                        reloadData(forRowIndexes: dirty, columnIndexes: IndexSet(integer: actionCol))
                    }
                    for r in dirty {
                        if let rv = rowView(atRow: r, makeIfNecessary: false) as? CodingTableRowView {
                            rv.isHovered = (r == hoveredRow)
                        }
                    }
                }
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingAreaRef {
                removeTrackingArea(trackingAreaRef)
            }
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
            let pt = convert(event.locationInWindow, from: nil)
            hoveredRow = row(at: pt)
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
            let sel = selectedRowIndexes
            if sel.count >= 2 {
                let items = sel.compactMap { $0 < coord.rows.count ? coord.rows[$0] : nil }
                return coord.buildMultiContextMenu(for: items)
            }
            return coord.buildContextMenu(for: coord.rows[r])
        }
    }

    // MARK: - Custom Row View (inherits MedDRATableRowView blocking `.emphasized` white-on-white!)
    final class CodingTableRowView: MedDRATableRowView {}

    // MARK: - Clickable LLT Link Button (hover turns textAccent + underline; Coordinator handles click/double-click window)
    final class ClickableLLTButton: NSView {
        var rowID: String = ""
        var text: String = "" { didSet { needsDisplay = true } }
        var baseColor: NSColor = .labelColor { didSet { needsDisplay = true } }
        var hoverColor: NSColor = .linkColor { didSet { needsDisplay = true } }
        var isInteractive: Bool = true
        var onMouseDown: ((String, NSEvent) -> Void)?

        private var hovering = false { didSet { if oldValue != hovering { needsDisplay = true } } }
        private var trackingRef: NSTrackingArea?

        override var intrinsicContentSize: NSSize {
            let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            let w = (text as NSString).size(withAttributes: [.font: font]).width
            return NSSize(width: min(ceil(w) + 2, 420), height: 20)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingRef { removeTrackingArea(trackingRef) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .cursorUpdate], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingRef = area
        }

        override func cursorUpdate(with event: NSEvent) {
            if isInteractive {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }

        override func mouseEntered(with event: NSEvent) {
            guard isInteractive else { return }
            hovering = true
        }

        override func mouseExited(with event: NSEvent) {
            hovering = false
        }

        override func mouseDown(with event: NSEvent) {
            guard isInteractive else {
                super.mouseDown(with: event)
                return
            }
            onMouseDown?(rowID, event)
        }

        override func draw(_ dirtyRect: NSRect) {
            let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            let color = (hovering && isInteractive) ? hoverColor : baseColor
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: style
            ]
            if hovering && isInteractive {
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            let attr = NSAttributedString(string: text, attributes: attrs)
            let rect = NSRect(x: 0, y: (bounds.height - attr.size().height) * 0.5, width: bounds.width, height: attr.size().height)
            attr.draw(in: rect)
        }
    }

    // MARK: - Reusable Cells (LLTCellView & ActionsCellView internal for ContrastAuditTests)
    private final class StatusCellView: NSTableCellView {
        let dot = NSView()
        override init(frame: NSRect) {
            super.init(frame: frame)
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3.5
            dot.translatesAutoresizingMaskIntoConstraints = false
            addSubview(dot)
            NSLayoutConstraint.activate([
                dot.centerXAnchor.constraint(equalTo: centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: centerYAnchor),
                dot.widthAnchor.constraint(equalToConstant: 7),
                dot.heightAnchor.constraint(equalToConstant: 7)
            ])
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    private final class VerbatimCellView: NSTableCellView {
        let titleLabel = NSTextField(labelWithString: "")
        let countPill = TablePillButton()
        let subLabel = NSTextField(labelWithString: "")
        var onClickCount: (() -> Void)?
        override init(frame: NSRect) {
            super.init(frame: frame)
            titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            countPill.translatesAutoresizingMaskIntoConstraints = false
            countPill.target = self
            countPill.action = #selector(countTapped)
            countPill.setContentHuggingPriority(.required, for: .horizontal)
            countPill.setContentCompressionResistancePriority(.required, for: .horizontal)

            subLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            subLabel.lineBreakMode = .byTruncatingTail
            subLabel.translatesAutoresizingMaskIntoConstraints = false

            addSubview(titleLabel)
            addSubview(countPill)
            addSubview(subLabel)
            NSLayoutConstraint.activate([
                titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: countPill.leadingAnchor, constant: -6),
                titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),
                countPill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                countPill.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
                countPill.heightAnchor.constraint(equalToConstant: 18),
                subLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
                subLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2)
            ])
        }
        required init?(coder: NSCoder) { fatalError() }
        @objc private func countTapped() { onClickCount?() }
    }

    final class LLTCellView: NSTableCellView {
        let lltButton = ClickableLLTButton()
        let codeButton = TablePillButton()
        let subLabel = NSTextField(labelWithString: "")
        var onCopyCode: (() -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            lltButton.translatesAutoresizingMaskIntoConstraints = false
            lltButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            lltButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)

            codeButton.translatesAutoresizingMaskIntoConstraints = false
            codeButton.target = self
            codeButton.action = #selector(copyClicked)
            codeButton.setContentHuggingPriority(.required, for: .horizontal)
            codeButton.setContentCompressionResistancePriority(.required, for: .horizontal)

            subLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
            subLabel.lineBreakMode = .byTruncatingTail
            subLabel.translatesAutoresizingMaskIntoConstraints = false

            let topStack = NSStackView(views: [lltButton, codeButton])
            topStack.orientation = .horizontal
            topStack.spacing = 6
            topStack.alignment = .centerY
            topStack.translatesAutoresizingMaskIntoConstraints = false

            addSubview(topStack)
            addSubview(subLabel)
            NSLayoutConstraint.activate([
                topStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                topStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
                topStack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
                topStack.heightAnchor.constraint(equalToConstant: 20),
                codeButton.heightAnchor.constraint(equalToConstant: 18),
                subLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                subLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                subLabel.topAnchor.constraint(equalTo: topStack.bottomAnchor, constant: 2)
            ])
        }
        required init?(coder: NSCoder) { fatalError() }

        @objc private func copyClicked() {
            onCopyCode?()
        }
    }

    private final class SourceBadgeCellView: NSTableCellView {
        let badge = NSTextField(labelWithString: "")
        let badgeBox = NSView()
        let subLabel = NSTextField(labelWithString: "")
        override init(frame: NSRect) {
            super.init(frame: frame)
            badgeBox.wantsLayer = true
            badgeBox.layer?.cornerRadius = 4
            badgeBox.layer?.borderWidth = 0.75
            badgeBox.translatesAutoresizingMaskIntoConstraints = false

            badge.font = .systemFont(ofSize: 10.5, weight: .semibold)
            badge.lineBreakMode = .byTruncatingTail
            badge.translatesAutoresizingMaskIntoConstraints = false
            badgeBox.addSubview(badge)

            subLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
            subLabel.lineBreakMode = .byTruncatingTail
            subLabel.translatesAutoresizingMaskIntoConstraints = false

            addSubview(badgeBox)
            addSubview(subLabel)
            NSLayoutConstraint.activate([
                badgeBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                badgeBox.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
                badgeBox.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -4),
                badge.leadingAnchor.constraint(equalTo: badgeBox.leadingAnchor, constant: 6),
                badge.trailingAnchor.constraint(equalTo: badgeBox.trailingAnchor, constant: -6),
                badge.topAnchor.constraint(equalTo: badgeBox.topAnchor, constant: 2),
                badge.bottomAnchor.constraint(equalTo: badgeBox.bottomAnchor, constant: -2),
                subLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                subLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                subLabel.topAnchor.constraint(equalTo: badgeBox.bottomAnchor, constant: 2)
            ])
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    final class ActionsCellView: NSTableCellView {
        let recodeBtn = TablePillButton()
        let queryBtn = TablePillButton()
        var onRecode: (() -> Void)?
        var onQuery: (() -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            for (btn, action) in [(recodeBtn, #selector(recodeClicked)), (queryBtn, #selector(queryClicked))] {
                btn.translatesAutoresizingMaskIntoConstraints = false
                btn.target = self
                btn.action = action
                addSubview(btn)
            }
            NSLayoutConstraint.activate([
                queryBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                queryBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
                queryBtn.widthAnchor.constraint(equalToConstant: 42),
                queryBtn.heightAnchor.constraint(equalToConstant: 24),
                recodeBtn.trailingAnchor.constraint(equalTo: queryBtn.leadingAnchor, constant: -6),
                recodeBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
                recodeBtn.widthAnchor.constraint(equalToConstant: 42),
                recodeBtn.heightAnchor.constraint(equalToConstant: 24)
            ])
        }
        required init?(coder: NSCoder) { fatalError() }
        @objc private func recodeClicked() { onRecode?() }
        @objc private func queryClicked() { onQuery?() }
    }

    // MARK: - Coordinator
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: CodingTableRepresentable
        weak var tableView: CodingNSTableView?
        var rows: [CodingRowSummary] = []
        var idToIndex: [String: Int] = [:]
        var lastStructureToken: UInt64 = .max
        var lastDeltaRevision: UInt64 = 0
        var lastRowsCount: Int = -1
        var lastIsDark: Bool = false
        var lastLanguage: TermLanguage = .bilingual
        var lastIsLocked: Bool = false
        var lastScrollNonce: UUID?
        private var isSyncingSelection = false
        private var previousSelectedIndexes = IndexSet()
        private var pendingLLTSingleClick: (rowID: String, work: DispatchWorkItem)?
        private var lastLLTClick: (rowID: String, timestamp: TimeInterval)?

        init(parent: CodingTableRepresentable) {
            self.parent = parent
            self.lastIsDark = parent.palette.isDark
            self.lastLanguage = parent.language
            self.lastIsLocked = parent.isLocked
        }

        deinit {
            cancelPendingLLTClick()
        }

        func cancelPendingLLTClick() {
            pendingLLTSingleClick?.work.cancel()
            pendingLLTSingleClick = nil
        }

        func handleLLTMouseDown(rowID: String, event: NSEvent) {
            let doubleClickWindow = min(max(NSEvent.doubleClickInterval, 0.22), 0.50)
            let isDoubleClick = event.clickCount >= 2 || (
                lastLLTClick?.rowID == rowID &&
                (event.timestamp - lastLLTClick!.timestamp) <= doubleClickWindow
            )
            if isDoubleClick {
                cancelPendingLLTClick()
                lastLLTClick = nil
                if let table = tableView, let idx = idToIndex[rowID], idx < rows.count {
                    selectIndexProgrammatically(idx, in: table)
                }
                parent.onDoubleClickLLT(rowID)
                return
            }

            guard event.clickCount == 1 else { return }
            if let table = tableView, let idx = idToIndex[rowID], idx < rows.count {
                selectIndexProgrammatically(idx, in: table)
            }
            lastLLTClick = (rowID: rowID, timestamp: event.timestamp)
            cancelPendingLLTClick()
            let work = DispatchWorkItem { [weak self] in
                guard let self,
                      self.pendingLLTSingleClick?.rowID == rowID,
                      self.idToIndex[rowID] != nil else { return }
                self.pendingLLTSingleClick = nil
                self.parent.onClickLLT(rowID)
            }
            pendingLLTSingleClick = (rowID: rowID, work: work)
            DispatchQueue.main.asyncAfter(deadline: .now() + doubleClickWindow, execute: work)
        }

        private func selectIndexProgrammatically(_ idx: Int, in table: NSTableView) {
            let previous = table.selectedRowIndexes
            let target = IndexSet(integer: idx)
            guard previous != target else { return }
            isSyncingSelection = true
            table.selectRowIndexes(target, byExtendingSelection: false)
            isSyncingSelection = false
            previousSelectedIndexes = target
            let changed = previous.symmetricDifference(target).filteredIndexSet { $0 < table.numberOfRows }
            if !changed.isEmpty {
                table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
        }

        @objc func handleTableDoubleClick(_ sender: NSTableView) {
            let lltCol = sender.column(withIdentifier: .init("llt"))
            let clickedRow = sender.clickedRow
            let clickedCol = sender.clickedColumn
            guard clickedCol == lltCol,
                  clickedRow >= 0, clickedRow < rows.count,
                  rows[clickedRow].llt != nil else { return }
            cancelPendingLLTClick()
            lastLLTClick = nil
            parent.onDoubleClickLLT(rows[clickedRow].id)
        }

        func rebuildIndex() {
            var map = [String: Int](minimumCapacity: rows.count)
            for (i, r) in rows.enumerated() { map[r.id] = i }
            idToIndex = map
        }

        func hasSameRowOrder(as incoming: [CodingRowSummary]) -> Bool {
            guard incoming.count == rows.count else { return false }
            for idx in rows.indices where rows[idx].id != incoming[idx].id {
                return false
            }
            return true
        }

        func applyAppearance(palette: AppPalette) {
            lastIsDark = palette.isDark
            guard let table = tableView else { return }
            table.backgroundColor = palette.nsDataSurface
            table.enumerateAvailableRowViews { rowView, _ in
                if let rv = rowView as? CodingTableRowView {
                    rv.palette = palette
                }
            }
            table.reloadData()
        }

        func syncSelection(selectedTermID: String?, selectedRowIDs: Set<String>, in table: NSTableView) {
            var target = IndexSet()
            if !selectedRowIDs.isEmpty {
                for id in selectedRowIDs {
                    if let idx = idToIndex[id] { target.insert(idx) }
                }
            } else if let id = selectedTermID, let idx = idToIndex[id] {
                target.insert(idx)
            }
            let previous = table.selectedRowIndexes
            guard previous != target else { return }
            isSyncingSelection = true
            table.selectRowIndexes(target, byExtendingSelection: false)
            isSyncingSelection = false
            previousSelectedIndexes = target
            let changed = previous.symmetricDifference(target).filteredIndexSet { $0 < table.numberOfRows }
            if !changed.isEmpty {
                table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rv = CodingTableRowView()
            rv.palette = parent.palette
            rv.isHovered = (tableView as? CodingNSTableView)?.hoveredRow == row
            return rv
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard let key = tableView.sortDescriptors.first?.key,
                  let col = CodingSortColumn(rawValue: key) else { return }
            parent.onSortChange(col)
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection, let table = tableView else { return }
            let idxs = table.selectedRowIndexes
            let changed = previousSelectedIndexes.symmetricDifference(idxs).filteredIndexSet { $0 < table.numberOfRows }
            previousSelectedIndexes = idxs
            if idxs.count == 1, let r = idxs.first, r < rows.count {
                if let pending = pendingLLTSingleClick, pending.rowID != rows[r].id {
                    cancelPendingLLTClick()
                }
                parent.onMultiSelectChange([])
                parent.onSelectRow(rows[r].id)
            } else if idxs.count >= 2 {
                cancelPendingLLTClick()
                let ids = Set(idxs.compactMap { $0 < rows.count ? rows[$0].id : nil })
                parent.onMultiSelectChange(ids)
                if let r = table.selectedRow >= 0 ? table.selectedRow : idxs.first, r < rows.count {
                    parent.onSelectRow(rows[r].id)
                }
            } else {
                cancelPendingLLTClick()
                parent.onMultiSelectChange([])
            }
            if !changed.isEmpty {
                table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < rows.count, let id = tableColumn?.identifier else { return nil }
            let item = rows[row]
            let pal = parent.palette
            let isSelected = tableView.selectedRowIndexes.contains(row)
            let subColor = isSelected ? pal.nsSelectedSubLabel : pal.nsInkMuted

            switch id.rawValue {
            case "status":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? StatusCellView) ?? StatusCellView()
                v.identifier = id
                switch item.status {
                case .matched:
                    v.dot.layer?.backgroundColor = pal.nsInkMuted.withAlphaComponent(0.35).cgColor
                case .adjusted:
                    v.dot.layer?.backgroundColor = pal.nsPrimary.cgColor
                case .query:
                    v.dot.layer?.backgroundColor = pal.nsSemantic(.p1).fg.cgColor
                case .ignored:
                    v.dot.layer?.backgroundColor = pal.nsInkMuted.withAlphaComponent(0.55).cgColor
                case .attention:
                    v.dot.layer?.backgroundColor = (item.risk == .p2 ? pal.nsPrimary : pal.nsSemantic(item.risk.severity).fg).cgColor
                }
                return v

            case "verbatim":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? VerbatimCellView) ?? VerbatimCellView()
                v.identifier = id
                v.titleLabel.stringValue = item.rawTerm
                v.titleLabel.textColor = pal.nsInkPrimary
                if item.occurrenceCount > 1, parent.onClickOccurrenceBadge != nil {
                    v.countPill.isHidden = false
                    v.countPill.configure(
                        title: "×\(item.occurrenceCount)",
                        font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                        palette: pal,
                        style: .codeChip
                    )
                    v.countPill.toolTip = "查看这 \(item.occurrenceCount) 条原始临床记录"
                    v.onClickCount = { [weak self] in self?.parent.onClickOccurrenceBadge?(item) }
                } else {
                    v.countPill.isHidden = true
                    v.onClickCount = nil
                }
                var parts = [item.domain.shortBadge]
                if item.occurrenceCount > 1 && parent.onClickOccurrenceBadge == nil {
                    parts.append("\(item.occurrenceCount) 处")
                }
                let excCount = parent.exceptionCountsByTermID[item.id] ?? 0
                if excCount > 0 {
                    parts.append("含 \(excCount) 条特例")
                }
                if let change = item.change {
                    parts.append(change.compactBadgeZh)
                }
                v.subLabel.stringValue = parts.joined(separator: " · ")
                v.subLabel.textColor = item.change == .dictionaryConflict ? pal.nsSemantic(.p0).fg : (excCount > 0 ? pal.nsTextAccentHover : subColor)
                return v

            case "llt":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? LLTCellView) ?? LLTCellView()
                v.identifier = id
                if let llt = item.llt {
                    let display = (parent.language == .en && !llt.secondary.isEmpty) ? llt.secondary : llt.primary
                    v.lltButton.rowID = item.id
                    v.lltButton.text = display
                    v.lltButton.baseColor = pal.nsInkPrimary
                    v.lltButton.hoverColor = pal.nsTextAccentHover
                    v.lltButton.isInteractive = true
                    v.lltButton.onMouseDown = { [weak self] id, event in
                        self?.handleLLTMouseDown(rowID: id, event: event)
                    }
                    v.lltButton.invalidateIntrinsicContentSize()

                    v.codeButton.isHidden = false
                    v.codeButton.isEnabled = true
                    v.codeButton.configure(
                        title: "\(llt.code)",
                        font: .monospacedSystemFont(ofSize: 11, weight: .medium),
                        palette: pal,
                        style: .codeChip
                    )
                    let codeVal = llt.code
                    v.onCopyCode = { [weak self] in self?.parent.onCopyCode(codeVal) }
                } else {
                    v.lltButton.rowID = ""
                    v.lltButton.onMouseDown = nil
                    v.lltButton.isInteractive = false
                    v.lltButton.text = item.sourceKind == .compound ? "复合事件 · 请拆分或选定主编码" : (item.source.isEmpty ? "未命中" : item.source)
                    v.lltButton.baseColor = item.risk == .p0 ? pal.nsSemantic(.p0).fg : pal.nsSemantic(.p1).fg
                    v.lltButton.invalidateIntrinsicContentSize()
                    v.codeButton.isHidden = true
                    v.onCopyCode = nil
                }

                if let pt = item.pt {
                    let ptName = (parent.language == .en && !pt.secondary.isEmpty) ? pt.secondary : pt.primary
                    let socShort = item.soc.map { MedDRASOCShortNames.shortName(code: $0.code, zh: $0.primary, en: $0.secondary, language: parent.language) } ?? ""
                    v.subLabel.stringValue = socShort.isEmpty ? "PT \(ptName)" : "PT \(ptName) · \(socShort)"
                    v.subLabel.textColor = subColor
                } else {
                    v.subLabel.stringValue = item.sameNameCount > 1 ? "\(item.sameNameCount) 个同名 LLT" : ""
                    v.subLabel.textColor = subColor
                }
                return v

            case "source":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? SourceBadgeCellView) ?? SourceBadgeCellView()
                v.identifier = id
                var badgeText: String? = nil
                var fg = pal.nsInkMuted
                var bg = NSColor.clear
                var border = NSColor.clear
                var subText = ""

                switch item.status {
                case .matched:
                    if item.sourceKind == .aiMatch {
                        let s = pal.nsSemantic(.p3)
                        badgeText = item.source; fg = s.fg; bg = s.bg; border = s.border
                    } else if item.sourceKind == .saved || item.sourceKind == .inherited {
                        badgeText = item.source; fg = pal.nsInkBody; bg = pal.nsDataSubtle; border = pal.nsBorderSubtle
                    }
                case .adjusted:
                    let s = pal.nsSemantic(.p2)
                    badgeText = "已调整"; fg = s.fg; bg = s.bg; border = s.border
                case .query:
                    let s = pal.nsSemantic(.p1)
                    badgeText = "待质疑"; fg = s.fg; bg = s.bg; border = s.border
                case .ignored:
                    badgeText = "已忽略"; fg = pal.nsInkMuted; bg = pal.nsDataSubtle; border = pal.nsBorderSubtle
                case .attention:
                    if !parent.isAIConfigured && item.triage == .aiPending {
                        badgeText = "待人工确认"
                        fg = pal.nsInkBody
                        bg = pal.nsDataSubtle
                        border = pal.nsBorderStrong
                    } else {
                        let sev = item.risk.severity
                        let s = pal.nsSemantic(sev)
                        badgeText = CodingSourceDisplay.label(item)
                        if item.sourceKind == .local, badgeText != item.source, item.reasonKind != .exact { subText = item.source }
                        fg = s.fg; bg = s.bg; border = s.border
                    }
                }

                if let badgeText {
                    v.badgeBox.isHidden = false
                    v.badge.stringValue = badgeText
                    v.badge.textColor = fg
                    v.badgeBox.layer?.backgroundColor = bg.cgColor
                    v.badgeBox.layer?.borderColor = border.cgColor
                } else {
                    v.badgeBox.isHidden = true
                }
                v.subLabel.stringValue = subText
                v.subLabel.textColor = subColor
                return v

            case "actions":
                let v = (tableView.makeView(withIdentifier: id, owner: self) as? ActionsCellView) ?? ActionsCellView()
                v.identifier = id
                let isHovered = (tableView as? CodingNSTableView)?.hoveredRow == row
                let visible = isHovered || isSelected
                v.recodeBtn.isHidden = !visible
                v.queryBtn.isHidden = !visible
                let btnFont = NSFont.systemFont(ofSize: 11, weight: .medium)
                v.recodeBtn.configure(title: "改码", font: btnFont, palette: pal, style: .action)
                v.queryBtn.configure(title: "质疑", font: btnFont, palette: pal, style: .action)
                v.recodeBtn.isEnabled = !parent.isLocked
                v.queryBtn.isEnabled = !parent.isLocked
                let rowID = item.id
                v.onRecode = { [weak self] in self?.parent.onRecode(rowID) }
                v.onQuery = { [weak self] in self?.parent.onQuery(rowID) }
                return v

            default:
                return nil
            }
        }

        func buildContextMenu(for item: CodingRowSummary) -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            let locked = parent.isLocked
            func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
                let mi = ClosureMenuItem(title: title, handler: action)
                mi.isEnabled = enabled
                menu.addItem(mi)
            }

            let canAccept = CodingTableRepresentable.canAcceptDisplayedRow(item, isLocked: locked)
            let canRequestAI = CodingTableRepresentable.canRequestAIRow(item, isLocked: locked)
            if let llt = item.llt {
                add("采纳当前编码 (\(llt.code))", enabled: canAccept) { [weak self] in
                    guard canAccept else { return }
                    self?.parent.onAcceptDisplayed(item.id, llt.code)
                }
            }
            if parent.canInheritRow(item.id) {
                add("沿用上轮签核", enabled: !locked) { [weak self] in
                    guard !locked else { return }
                    self?.parent.onApplyInherited(item.id)
                }
            }
            add("修改编码…   E", enabled: !locked) { [weak self] in
                guard !locked else { return }
                self?.parent.onRecode(item.id)
            }
            add(parent.isAIConfigured ? "发起 AI 辅助辨析" : "发起 AI 辅助辨析（需配置 AI）", enabled: canRequestAI) { [weak self] in
                guard canRequestAI else { return }
                self?.parent.onRequestAI(item.id)
            }
            add("标记待质疑", enabled: !locked) { [weak self] in
                guard !locked else { return }
                self?.parent.onQuery(item.id)
            }
            add("忽略   R", enabled: !locked) { [weak self] in
                guard !locked else { return }
                self?.parent.onIgnore(item.id)
            }
            let canClearDecision = !locked && (item.status == .adjusted || item.status == .query || item.status == .ignored || item.sourceKind == .inherited)
            add("清除人工决定   U", enabled: canClearDecision) { [weak self] in
                guard canClearDecision else { return }
                self?.parent.onClearDecision(item.id)
            }
            menu.addItem(.separator())
            let canSaveDecision = CodingTableRepresentable.canSaveDecisionRow(item, isLocked: locked)
            add("存入决策库", enabled: canSaveDecision) { [weak self] in
                guard canSaveDecision else { return }
                self?.parent.onSaveDecision(item.id)
            }
            add("查看详情   D", enabled: true) { [weak self] in self?.parent.onClickLLT(item.id) }
            add("在 5 级树中定位", enabled: !locked && item.llt != nil) { [weak self] in
                guard !locked else { return }
                self?.parent.onLocateInTree(item.id)
            }
            menu.addItem(.separator())
            add("复制原话与编码") { [weak self] in self?.parent.onCopyVerbatimAndCoding(item) }
            add("复制原话") { [weak self] in self?.parent.onCopyRaw(item.rawTerm) }
            if let code = item.llt?.code {
                add("复制 8 位代码 (\(String(code)))") { [weak self] in self?.parent.onCopyCode(code) }
            }
            return menu
        }

        func buildMultiContextMenu(for items: [CodingRowSummary]) -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            let locked = parent.isLocked
            let ids = items.map(\.id)
            func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
                let mi = ClosureMenuItem(title: title, handler: action)
                mi.isEnabled = enabled
                menu.addItem(mi)
            }
            add("批量待质疑（\(items.count) 条）…", enabled: !locked) { [weak self] in
                guard !locked else { return }
                self?.parent.onBatchQuery(ids)
            }
            add("批量忽略（\(items.count) 条）", enabled: !locked) { [weak self] in
                guard !locked else { return }
                self?.parent.onBatchIgnore(ids)
            }
            add("导出选中项（\(items.count) 条）…", enabled: !locked) { [weak self] in
                guard !locked else { return }
                self?.parent.onExportSelected(ids)
            }
            menu.addItem(.separator())
            add("复制选中原话与编码（\(items.count) 条）") { [weak self] in
                self?.parent.onCopyBatchFormatted(items)
            }
            return menu
        }
    }
}
