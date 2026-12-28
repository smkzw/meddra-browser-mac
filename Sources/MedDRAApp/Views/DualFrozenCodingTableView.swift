import AppKit
import MedDRACore
import SwiftUI

// MARK: - Helper equality utilities (avoid retroactive conformances on MedDRACore types)
func sheetSortMatches(_ sort: SheetSort, columnKey: String) -> Bool? {
    switch sort {
    case .ascending(let k) where k == columnKey: return true
    case .descending(let k) where k == columnKey: return false
    default: return nil
    }
}

func sheetSortColumnKey(_ sort: SheetSort) -> String? {
    switch sort {
    case .original: return nil
    case .ascending(let k), .descending(let k): return k
    }
}

func sheetSortIsAscending(_ sort: SheetSort) -> Bool {
    if case .ascending = sort { return true }
    return false
}

func columnFilterKey(_ filters: [ColumnFilterSpec], for columnKey: String) -> ColumnFilterSpec? {
    filters.first { $0.columnKey == columnKey }
}

func columnFilterIsActive(_ spec: ColumnFilterSpec?) -> Bool {
    guard let spec else { return false }
    if !spec.selectedValues.isEmpty { return true }
    return !(spec.containsText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
}

func codingTriageDotColor(_ bucket: CodingTriageBucket, palette: AppPalette, isAIConfigured: Bool = true) -> NSColor {
    switch bucket {
    case .localConfirmed: return palette.nsSemantic(.ok).fg
    case .aiPending: return isAIConfigured ? palette.nsSemantic(.p3).fg : palette.nsInkMuted
    case .aiMatched, .aiSuggestion: return palette.nsSemantic(.p3).fg
    case .manualAttention: return palette.nsSemantic(.p1).fg
    case .manualAdjusted: return palette.nsPrimary
    }
}

func codingTriageBadgeStyle(_ row: CodingRowSummary, palette: AppPalette, isAIConfigured: Bool = true) -> (text: String, fg: NSColor, bg: NSColor, border: NSColor) {
    switch row.triage {
    case .localConfirmed:
        let s = palette.nsSemantic(.ok)
        let label = row.sourceKind == .saved ? "决策库" : (row.sourceKind == .inherited ? "沿用" : "本地确定")
        return (label, s.fg, s.bg, s.border)
    case .aiMatched:
        let s = palette.nsSemantic(.p3)
        #if INTERNAL_DGX
        let label = row.source == "快速匹配" ? "快速初判" : "AI 已确定"
        #else
        let label = "AI 已确定"
        #endif
        return (label, s.fg, s.bg, s.border)
    case .aiSuggestion:
        let s = palette.nsSemantic(.p3)
        return ("AI 待复核", s.fg, s.bg, s.border)
    case .aiPending:
        if !isAIConfigured {
            return ("待人工确认", palette.nsInkBody, palette.nsDataSubtle, palette.nsBorderStrong)
        }
        let s = palette.nsSemantic(.p3)
        return ("待 AI 辨析", s.fg, s.bg, s.border)
    case .manualAdjusted:
        if row.status == .query {
            let s = palette.nsSemantic(.p1)
            return ("待质疑", s.fg, s.bg, s.border)
        }
        if row.status == .ignored {
            return ("已忽略", palette.nsInkMuted, palette.nsDataSubtle, palette.nsBorderSubtle)
        }
        let s = palette.nsSemantic(.p2)
        return ("已确认", s.fg, s.bg, s.border)
    case .manualAttention:
        if row.status == .query {
            let s = palette.nsSemantic(.p1)
            return ("待质疑", s.fg, s.bg, s.border)
        }
        if row.status == .ignored {
            return ("已忽略", palette.nsInkMuted, palette.nsDataSubtle, palette.nsBorderSubtle)
        }
        let sev: SeverityLevel = row.risk == .p0 ? .p0 : .p1
        let s = palette.nsSemantic(sev)
        let label: String = {
            switch row.sourceKind {
            case .compound: return "复合待拆"
            case .nonCurrent: return "非现行"
            case .conflict: return row.source.isEmpty ? "编码冲突" : row.source
            case .ambiguous: return "同名歧义"
            default: return CodingSourceDisplay.label(row)
            }
        }()
        return (label, s.fg, s.bg, s.border)
    }
}

// MARK: - Zero-phase synchronized vertical NSClipView
final class SyncedClipView: NSClipView {
    weak var partnerClipView: SyncedClipView?
    weak var partnerScrollView: NSScrollView?
    var isSyncingGuard: (() -> Bool)?
    var setSyncingGuard: ((Bool) -> Void)?
    var onScrollOriginChanged: ((CGPoint) -> Void)?

    private func mirrorVerticalOrigin(_ y: CGFloat) {
        guard let partner = partnerClipView,
              let partnerScroll = partnerScrollView,
              let doc = partner.documentView,
              !(isSyncingGuard?() ?? false) else { return }
        setSyncingGuard?(true)
        defer { setSyncingGuard?(false) }
        let maxY = max(0, doc.bounds.height - partner.bounds.height + partner.contentInsets.top + partner.contentInsets.bottom)
        let clampedY = min(max(y, -partner.contentInsets.top), max(maxY - partner.contentInsets.top, -partner.contentInsets.top))
        var next = partner.bounds.origin
        if abs(next.y - clampedY) > 0.01 {
            next.y = clampedY
            partner.setBoundsOrigin(next)
            partnerScroll.reflectScrolledClipView(partner)
        }
    }

    override func scroll(to newOrigin: NSPoint) {
        super.scroll(to: newOrigin)
        mirrorVerticalOrigin(bounds.origin.y)
        onScrollOriginChanged?(bounds.origin)
    }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        let constrained = super.constrainBoundsRect(proposedBounds)
        return constrained
    }

    override func setBoundsOrigin(_ newOrigin: NSPoint) {
        super.setBoundsOrigin(newOrigin)
        mirrorVerticalOrigin(bounds.origin.y)
    }
}

// MARK: - Custom Filterable Table Header Cell & View (LG-02 zero edge bars, 32pt height)
final class FilterableTableHeaderCell: NSTableHeaderCell {
    var palette: AppPalette = AppPalette(scheme: .light)
    var columnKey: String = ""
    var fullTooltip: String = ""
    var isHovered: Bool = false
    var isFilterActive: Bool = false
    var sortAscending: Bool? = nil
    var showsFilterButton: Bool = true

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        // Pure flat subtle fill; active filter uses light amber tint (no colored edge strips, LG-02).
        palette.nsDataSubtle.setFill()
        cellFrame.fill()
        if isFilterActive {
            palette.nsPrimaryTint.setFill()
            cellFrame.fill()
        } else if isHovered {
            palette.nsRowHover.setFill()
            cellFrame.fill()
        }

        // Right column separator & bottom hairline
        palette.nsBorderSubtle.setFill()
        NSRect(x: cellFrame.maxX - 0.5, y: cellFrame.minY + 5, width: 0.5, height: max(0, cellFrame.height - 10)).fill()
        palette.nsBorderStrong.setFill()
        NSRect(x: cellFrame.minX, y: cellFrame.maxY - 0.75, width: cellFrame.width, height: 0.75).fill()

        guard !stringValue.isEmpty else { return }

        let reserveRight: CGFloat = showsFilterButton ? 28 : 8
        let sortReserve: CGFloat = sortAscending != nil ? 14 : 0
        let textMaxW = max(12, cellFrame.width - 8 - reserveRight - sortReserve)

        let titleColor = isFilterActive ? palette.nsTextAccentHover : palette.nsInkBody
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let font = NSFont.systemFont(ofSize: 12, weight: isFilterActive ? .semibold : .medium)
        let attr = NSAttributedString(
            string: stringValue,
            attributes: [.font: font, .foregroundColor: titleColor, .paragraphStyle: style]
        )
        let textSize = attr.size()
        let textRect = NSRect(
            x: cellFrame.minX + 7,
            y: cellFrame.minY + (cellFrame.height - textSize.height) * 0.5,
            width: min(textMaxW, ceil(textSize.width) + 2),
            height: textSize.height
        )
        attr.draw(in: textRect)

        // Sort indicator ↑ / ↓
        if let asc = sortAscending {
            let arrowAttr = NSAttributedString(
                string: asc ? "↑" : "↓",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .bold),
                    .foregroundColor: palette.nsTextAccentHover
                ]
            )
            let arrowSize = arrowAttr.size()
            let arrowRect = NSRect(
                x: textRect.maxX + 2,
                y: cellFrame.minY + (cellFrame.height - arrowSize.height) * 0.5 - 0.5,
                width: arrowSize.width,
                height: arrowSize.height
            )
            arrowAttr.draw(in: arrowRect)
        }

        // Right 22pt funnel hotzone (hidden when idle to avoid visual clutter across 60+ cols)
        if showsFilterButton && (isFilterActive || isHovered) {
            let funnelX = cellFrame.maxX - 24
            let funnelRect = NSRect(x: funnelX, y: cellFrame.midY - 7, width: 14, height: 14)
            let symbolName = isFilterActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease"
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: isFilterActive ? .semibold : .regular)
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "筛选")?.withSymbolConfiguration(cfg) {
                let tinted = Self.tintedImage(img, color: isFilterActive ? palette.nsTextAccentHover : palette.nsInkMuted)
                tinted.draw(in: funnelRect, from: .zero, operation: .sourceOver, fraction: isFilterActive ? 1.0 : 0.85, respectFlipped: true, hints: nil)
            }
        }
    }

    private static func tintedImage(_ image: NSImage, color: NSColor) -> NSImage {
        let out = NSImage(size: image.size)
        out.lockFocus()
        let rect = NSRect(origin: .zero, size: image.size)
        image.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        out.unlockFocus()
        return out
    }
}

final class FilterableTableHeaderView: NSTableHeaderView {
    var palette: AppPalette = AppPalette(scheme: .light) { didSet { needsDisplay = true } }
    var onClickSort: ((String) -> Void)?
    var onOpenFilter: ((String, NSRect, NSView) -> Void)?
    var columnKeyProvider: ((NSTableColumn) -> String?)?
    var filterableProvider: ((String) -> Bool)?
    var filterActiveProvider: ((String) -> Bool)?
    var sortStateProvider: ((String) -> Bool?)?
    var tooltipProvider: ((NSTableColumn) -> String)?

    private var trackingRef: NSTrackingArea?
    private var hoveredColIndex: Int = -1 {
        didSet { if oldValue != hoveredColIndex { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: frameRect.minX, y: frameRect.minY, width: frameRect.width, height: 32))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 32)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingRef { removeTrackingArea(trackingRef) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let idx = column(at: pt)
        hoveredColIndex = idx
        if let tv = tableView, idx >= 0, idx < tv.numberOfColumns {
            let col = tv.tableColumns[idx]
            self.toolTip = tooltipProvider?(col) ?? col.title
        } else {
            self.toolTip = nil
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredColIndex = -1
    }

    override func draw(_ dirtyRect: NSRect) {
        palette.nsDataSubtle.setFill()
        bounds.fill()
        palette.nsBorderStrong.setFill()
        NSRect(x: 0, y: bounds.maxY - 0.75, width: bounds.width, height: 0.75).fill()

        guard let tv = tableView else { return }
        for (idx, col) in tv.tableColumns.enumerated() {
            let rect = headerRect(ofColumn: idx)
            guard rect.intersects(dirtyRect) else { continue }
            guard let cell = col.headerCell as? FilterableTableHeaderCell else { continue }
            let key = columnKeyProvider?(col) ?? col.identifier.rawValue
            cell.stringValue = col.title
            cell.palette = palette
            cell.columnKey = key
            cell.isHovered = (idx == hoveredColIndex)
            cell.showsFilterButton = filterableProvider?(key) ?? false
            cell.isFilterActive = filterActiveProvider?(key) ?? false
            cell.sortAscending = sortStateProvider?(key) ?? nil
            cell.draw(withFrame: rect, in: self)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let tv = tableView else {
            super.mouseDown(with: event)
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        let idx = column(at: pt)
        guard idx >= 0, idx < tv.numberOfColumns else {
            super.mouseDown(with: event)
            return
        }
        let rect = headerRect(ofColumn: idx)
        // Rightmost 5pt edge reserved for column resize drag / double-click auto-fit
        if pt.x >= rect.maxX - 5 || (idx > 0 && pt.x <= rect.minX + 4) {
            super.mouseDown(with: event)
            return
        }
        let col = tv.tableColumns[idx]
        guard let key = columnKeyProvider?(col), filterableProvider?(key) == true else {
            super.mouseDown(with: event)
            return
        }
        // Right 22pt funnel zone opens Excel filter NSPopover
        if pt.x >= rect.maxX - 27 && pt.x < rect.maxX - 5 {
            onOpenFilter?(key, rect, self)
            return
        }
        // Title zone cycles sort ascending → descending → original
        onClickSort?(key)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let tv = tableView else { return nil }
        let pt = convert(event.locationInWindow, from: nil)
        let idx = column(at: pt)
        guard idx >= 0, idx < tv.numberOfColumns else { return nil }
        let col = tv.tableColumns[idx]
        guard let key = columnKeyProvider?(col), filterableProvider?(key) == true else { return nil }
        let rect = headerRect(ofColumn: idx)
        onOpenFilter?(key, rect, self)
        return nil
    }
}

// MARK: - Native NSPopover Excel Funnel Filter View (290×420pt, GEOM-01 30pt controls)
struct ColumnFilterPopoverView: View {
    let columnTitle: String
    let columnOID: String?
    let facets: [(value: String, count: Int)]
    let currentFilter: ColumnFilterSpec?
    let currentSortAscending: Bool?
    let palette: AppPalette
    let onApply: (_ filter: ColumnFilterSpec?, _ sortOverride: Bool?) -> Void
    let onSortOnly: (_ ascending: Bool) -> Void
    let onCancel: () -> Void

    @State private var searchText: String = ""
    @State private var draftSelected: Set<String> = []
    @State private var draftAllMode: Bool = true
    @State private var draftContainsText: String = ""
    @State private var didSeed = false

    private var allValueKeys: [String] {
        var seen = Set<String>()
        var list = [String]()
        // Pin blank sentinel first
        if facets.contains(where: { $0.value == ColumnFilterSpec.blank }) || draftSelected.contains(ColumnFilterSpec.blank) {
            list.append(ColumnFilterSpec.blank)
            seen.insert(ColumnFilterSpec.blank)
        }
        for (v, _) in facets where seen.insert(v).inserted {
            list.append(v)
        }
        for v in draftSelected.sorted() where seen.insert(v).inserted {
            list.append(v)
        }
        return list
    }

    private var facetCountMap: [String: Int] {
        Dictionary(facets.map { ($0.value, $0.count) }, uniquingKeysWith: +)
    }

    private var visibleValues: [String] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = allValueKeys
        guard !q.isEmpty else { return base }
        return base.filter { val in
            let label = val == ColumnFilterSpec.blank ? "(空白)" : val
            return label.lowercased().contains(q)
        }
    }

    private var isHighCardinality: Bool {
        facets.count > 500
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header: Column title + OID
            HStack(spacing: 6) {
                Text(columnTitle)
                    .font(AppPalette.bodyFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let oid = columnOID, !oid.isEmpty, oid != columnTitle {
                    Text("字段代码：\(oid)")
                        .font(AppPalette.codeFont(size: 10.5))
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                }
            }

            // 30pt equal-height sort buttons
            HStack(spacing: 6) {
                sortButton(title: "↑ 升序排列", active: currentSortAscending == true) {
                    onSortOnly(true)
                }
                sortButton(title: "↓ 降序排列", active: currentSortAscending == false) {
                    onSortOnly(false)
                }
            }

            Divider().overlay(palette.borderSubtle)

            // Search box (30pt)
            let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkMuted)
                TextField("", text: $searchText, prompt: Text(""))
                    .textFieldStyle(.plain)
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkPrimary)
                    .highContrastPlaceholder("搜索本列的值…", isEmpty: searchText.isEmpty, font: AppPalette.compactFont())
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.inkMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: AppPalette.toolbarControlHeight)
            .background(palette.dataSurface, in: shape)
            .overlay(shape.strokeBorder(palette.borderStrong, lineWidth: 0.85))

            // Quick contains filter for high-cardinality or active search
            let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if (isHighCardinality || !trimmedSearch.isEmpty) && !trimmedSearch.isEmpty {
                Button {
                    onApply(ColumnFilterSpec(columnKey: currentFilter?.columnKey ?? "", selectedValues: [], containsText: trimmedSearch), nil)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "text.magnifyingglass")
                            .font(.system(size: 10.5))
                        Text("按包含「\(trimmedSearch)」直接筛选")
                            .font(AppPalette.microFont(weight: .medium))
                            .lineLimit(1)
                        Spacer()
                    }
                    .foregroundStyle(palette.textAccentHover)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(palette.primaryTint, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
            } else if !draftContainsText.isEmpty {
                HStack(spacing: 6) {
                    Text("当前包含：「\(draftContainsText)」")
                        .font(AppPalette.microFont(weight: .medium))
                        .foregroundStyle(palette.textAccentHover)
                    Spacer()
                    Button("清除") { draftContainsText = "" }
                        .buttonStyle(.plain)
                        .font(AppPalette.microFont())
                        .foregroundStyle(palette.inkMuted)
                }
            }

            // Quick select row
            HStack(spacing: 6) {
                if !trimmedSearch.isEmpty {
                    quickLink("选中搜索结果") {
                        draftAllMode = false
                        draftSelected.formUnion(visibleValues)
                    }
                    Text("·").foregroundStyle(palette.inkMuted)
                    quickLink("仅保留搜索项") {
                        draftAllMode = false
                        draftSelected = Set(visibleValues)
                    }
                } else {
                    quickLink("全选") {
                        draftAllMode = true
                        draftSelected = Set(allValueKeys)
                    }
                    Text("·").foregroundStyle(palette.inkMuted)
                    quickLink("清空") {
                        draftAllMode = false
                        draftSelected.removeAll()
                    }
                    Text("·").foregroundStyle(palette.inkMuted)
                    quickLink("反选") {
                        let all = Set(allValueKeys)
                        let current = draftAllMode ? all : draftSelected
                        draftAllMode = false
                        draftSelected = all.subtracting(current)
                    }
                }
                Spacer()
                Text("共 \(facets.count) 个值")
                    .font(AppPalette.codeFont(size: 10.5))
                    .foregroundStyle(palette.inkMuted)
            }
            .font(AppPalette.microFont())

            // Virtualized checkbox list
            let values = visibleValues
            let counts = facetCountMap
            DataReadingSurface(cornerRadius: AppPalette.radiusSM) {
                if values.isEmpty {
                    VStack {
                        Spacer()
                        Text("无匹配的值")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkMuted)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(values, id: \.self) { val in
                                let label = val == ColumnFilterSpec.blank ? "(空白)" : val
                                let count = counts[val] ?? 0
                                let checked = draftAllMode || draftSelected.contains(val)
                                Button {
                                    if draftAllMode {
                                        var next = Set(allValueKeys)
                                        next.remove(val)
                                        draftAllMode = false
                                        draftSelected = next
                                    } else if checked {
                                        draftSelected.remove(val)
                                    } else {
                                        draftSelected.insert(val)
                                    }
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                                            .font(.system(size: 13))
                                            .foregroundStyle(checked ? palette.textAccentHover : palette.inkMuted)
                                        Text(label)
                                            .font(AppPalette.compactFont())
                                            .foregroundStyle(count == 0 ? palette.inkMuted : palette.inkPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Spacer(minLength: 6)
                                        Text("\(count)")
                                            .font(AppPalette.codeFont(size: 10.5))
                                            .foregroundStyle(palette.inkMuted)
                                    }
                                    .padding(.horizontal, 9)
                                    .frame(height: 26)
                                    .contentShape(Rectangle())
                                    .background(checked ? palette.rowHover : Color.clear)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(minHeight: 130, maxHeight: 206)
                }
            }

            // Footer (30pt GEOM-01)
            HStack(spacing: 6) {
                GhostActionButton("清除此列筛选", tint: palette.inkBody) {
                    onApply(nil, nil)
                }
                Spacer()
                SecondaryActionButton(title: "取消", compact: true, action: onCancel)
                PrimaryActionButton(title: "应用筛选", compact: true) {
                    commitDraft()
                }
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(12)
        .frame(width: 290)
        .frame(maxHeight: 420)
        .background(palette.elevated)
        .environment(\.palette, palette)
        .environment(\.colorScheme, palette.scheme)
        .onAppear {
            guard !didSeed else { return }
            didSeed = true
            if let f = currentFilter {
                draftContainsText = f.containsText ?? ""
                if f.selectedValues.isEmpty {
                    draftAllMode = true
                    draftSelected = Set(facets.map(\.value))
                } else {
                    draftAllMode = false
                    draftSelected = f.selectedValues
                }
            } else {
                draftAllMode = true
                draftSelected = Set(facets.map(\.value))
            }
        }
    }

    private func sortButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
        return Button(action: action) {
            Text(title)
                .font(AppPalette.compactFont(weight: active ? .semibold : .medium))
                .foregroundStyle(active ? palette.textAccentHover : palette.inkBody)
                .frame(maxWidth: .infinity)
                .frame(height: AppPalette.toolbarControlHeight)
                .background(active ? palette.rowSelected : palette.dataSurface, in: shape)
                .overlay(shape.strokeBorder(active ? palette.primary.opacity(0.45) : palette.borderStrong, lineWidth: 0.85))
        }
        .buttonStyle(.plain)
    }

    private func quickLink(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .foregroundStyle(palette.textAccent)
    }

    private func commitDraft() {
        let key = currentFilter?.columnKey ?? ""
        let contains = draftContainsText.trimmingCharacters(in: .whitespacesAndNewlines)
        let allSet = Set(allValueKeys)
        let selected: Set<String>
        if draftAllMode || (!allSet.isEmpty && draftSelected == allSet) {
            selected = []
        } else if draftSelected.isEmpty && contains.isEmpty {
            // Explicit empty selection means clear rather than silently hiding everything
            selected = []
        } else {
            selected = draftSelected
        }
        if selected.isEmpty && contains.isEmpty {
            onApply(nil, nil)
        } else {
            onApply(ColumnFilterSpec(columnKey: key, selectedValues: selected, containsText: contains.isEmpty ? nil : contains), nil)
        }
    }
}

// MARK: - Divider between left frozen pane and right scrolling pane
final class SplitFreezeDivider: NSView {
    var palette: AppPalette = AppPalette(scheme: .light) { didSet { needsDisplay = true } }
    var onDragDelta: ((CGFloat) -> Void)?
    var onDragEnd: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    private var hovering = false { didSet { if oldValue != hovering { needsDisplay = true } } }
    private var trackingRef: NSTrackingArea?
    private var dragStartX: CGFloat = 0

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingRef { removeTrackingArea(trackingRef) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .cursorUpdate], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingRef = area
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.resizeLeftRight.set()
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        dragStartX = event.locationInWindow.x
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                onDragEnd?()
                break
            }
            let dx = next.locationInWindow.x - dragStartX
            dragStartX = next.locationInWindow.x
            onDragDelta?(dx)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()
        let lineColor = hovering ? palette.nsPrimary : palette.nsBorderStrong
        let lineW: CGFloat = hovering ? 2.0 : 1.0
        lineColor.setFill()
        NSRect(x: (bounds.width - lineW) * 0.5, y: 0, width: lineW, height: bounds.height).fill()
    }
}

// MARK: - Dual Frozen Synchronized Coding Table Container (AppKit)
final class DualCodingRowView: MedDRATableRowView {}

final class ClinicalValueCellView: NSTableCellView {
    let valueLabel = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        valueLabel.drawsBackground = false
        valueLabel.isBordered = false
        valueLabel.isEditable = false
        valueLabel.usesSingleLineMode = true
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(valueLabel)
        NSLayoutConstraint.activate([
            valueLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class FrozenCodingNSTableView: NSTableView {
    weak var coordinator: DualCodingTableCoordinator?
    weak var horizontalForwardTarget: NSScrollView?
    let isLeftPane: Bool

    init(isLeftPane: Bool) {
        self.isLeftPane = isLeftPane
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var trackingRef: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingRef { removeTrackingArea(trackingRef) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        coordinator?.setHoveredRow(row(at: pt))
    }

    override func mouseExited(with event: NSEvent) {
        coordinator?.setHoveredRow(-1)
    }

    override func scrollWheel(with event: NSEvent) {
        if isLeftPane, let target = horizontalForwardTarget, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            target.scrollWheel(with: event)
            return
        }
        super.scrollWheel(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        let r = row(at: pt)
        let c = column(at: pt)
        guard r >= 0, let coord = coordinator else { return nil }
        return coord.buildContextMenu(forVisibleRow: r, clickedTable: self, clickedColumnIndex: c)
    }
}

final class DualFrozenContainerView: NSView {
    static let codingColumnIDs: Set<String> = [
        "dot", "term", "codingCompact",
        "lltCode", "lltName", "ptCode", "ptName", "socCode", "socName",
        "submitted.lltCode", "submitted.lltName", "effective.lltCode", "effective.lltName",
        "effective.ptName", "effective.socName"
    ]

    let leftScrollView = NSScrollView()
    let leftClipView = SyncedClipView()
    let leftTableView = FrozenCodingNSTableView(isLeftPane: true)
    let leftHeaderView = FilterableTableHeaderView()

    let freezeDivider = SplitFreezeDivider()

    let rightScrollView = NSScrollView()
    let rightClipView = SyncedClipView()
    let rightTableView = FrozenCodingNSTableView(isLeftPane: false)
    let rightHeaderView = FilterableTableHeaderView()

    var wantsFreeze: Bool = true { didSet { if oldValue != wantsFreeze { needsLayout = true } } }
    var expandCodingColumns: Bool = false { didSet { if oldValue != expandCodingColumns { needsLayout = true } } }
    var requestedFrozenWidth: CGFloat = 400 { didSet { if abs(oldValue - requestedFrozenWidth) > 0.5 { needsLayout = true } } }
    private(set) var effectiveFrozen: Bool = true
    var onEffectiveFrozenChanged: ((Bool) -> Void)?
    var onFrozenWidthChanged: ((CGFloat) -> Void)?
    var onFreezeWidthReset: (() -> Void)?

    private var isSyncingScroll = false
    private var scrollerObserver: NSObjectProtocol?

    func currentFrozenContentWidth() -> CGFloat {
        for tv in [leftTableView, rightTableView] {
            let matching = tv.tableColumns.filter { Self.codingColumnIDs.contains($0.identifier.rawValue) }
            if !matching.isEmpty {
                return matching.reduce(CGFloat(0)) { $0 + $1.width + tv.intercellSpacing.width }
            }
        }
        return expandCodingColumns ? 802 : 396
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let scrollerObserver { NotificationCenter.default.removeObserver(scrollerObserver) }
    }

    private func setup() {
        leftScrollView.contentView = leftClipView
        leftScrollView.hasVerticalScroller = false
        leftScrollView.hasHorizontalScroller = false
        leftScrollView.borderType = .noBorder
        leftScrollView.drawsBackground = false
        leftScrollView.automaticallyAdjustsContentInsets = false
        leftScrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)

        rightScrollView.contentView = rightClipView
        rightScrollView.hasVerticalScroller = true
        rightScrollView.hasHorizontalScroller = true
        rightScrollView.autohidesScrollers = true
        rightScrollView.borderType = .noBorder
        rightScrollView.drawsBackground = false
        rightScrollView.automaticallyAdjustsContentInsets = true

        leftClipView.partnerClipView = rightClipView
        leftClipView.partnerScrollView = rightScrollView
        leftClipView.isSyncingGuard = { [weak self] in self?.isSyncingScroll ?? false }
        leftClipView.setSyncingGuard = { [weak self] in self?.isSyncingScroll = $0 }

        rightClipView.partnerClipView = leftClipView
        rightClipView.partnerScrollView = leftScrollView
        rightClipView.isSyncingGuard = { [weak self] in self?.isSyncingScroll ?? false }
        rightClipView.setSyncingGuard = { [weak self] in self?.isSyncingScroll = $0 }

        for (tv, hv) in [(leftTableView, leftHeaderView), (rightTableView, rightHeaderView)] {
            tv.style = .plain
            tv.rowHeight = 52
            tv.usesAutomaticRowHeights = false
            tv.intercellSpacing = .zero
            tv.gridStyleMask = []
            tv.allowsMultipleSelection = true
            tv.allowsEmptySelection = true
            tv.columnAutoresizingStyle = .noColumnAutoresizing
            tv.focusRingType = .none
            hv.frame = NSRect(x: 0, y: 0, width: 100, height: 32)
            tv.headerView = hv
        }
        leftTableView.horizontalForwardTarget = rightScrollView

        leftScrollView.documentView = leftTableView
        rightScrollView.documentView = rightTableView

        freezeDivider.onDragDelta = { [weak self] dx in
            guard let self else { return }
            let content = self.currentFrozenContentWidth()
            let available = max(300, self.bounds.width - 220)
            let minW = min(available, max(300, content))
            let currentW = max(minW, self.leftScrollView.frame.width > 0 ? self.leftScrollView.frame.width : self.requestedFrozenWidth)
            let next = min(max(currentW + dx, minW), available)
            self.requestedFrozenWidth = next
            self.onFrozenWidthChanged?(next)
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
        }
        freezeDivider.onDoubleClick = { [weak self] in
            self?.onFreezeWidthReset?()
        }

        addSubview(leftScrollView)
        addSubview(freezeDivider)
        addSubview(rightScrollView)

        scrollerObserver = NotificationCenter.default.addObserver(
            forName: NSScroller.preferredScrollerStyleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncScrollInsets()
        }
    }

    func syncScrollInsets() {
        rightScrollView.tile()
        let topInset = rightScrollView.contentInsets.top
        var bottomComp: CGFloat = 0
        if NSScroller.preferredScrollerStyle == .legacy,
           let hScroller = rightScrollView.horizontalScroller,
           !hScroller.isHidden {
            bottomComp = hScroller.frame.height
        }
        let targetInsets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomComp, right: 0)
        if abs(leftScrollView.contentInsets.top - targetInsets.top) > 0.25 ||
           abs(leftScrollView.contentInsets.bottom - targetInsets.bottom) > 0.25 {
            leftScrollView.contentInsets = targetInsets
            leftScrollView.tile()
        }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let content = currentFrozenContentWidth()
        let computedWidth: CGFloat? = wantsFreeze
            ? CodingState.frozenWidth(container: bounds.width, requested: requestedFrozenWidth, content: content)
            : nil
        let shouldFreeze = computedWidth != nil
        if shouldFreeze != effectiveFrozen {
            effectiveFrozen = shouldFreeze
            onEffectiveFrozenChanged?(shouldFreeze)
        }

        if let leftW = computedWidth {
            leftScrollView.isHidden = false
            freezeDivider.isHidden = false
            leftScrollView.frame = NSRect(x: 0, y: 0, width: leftW, height: bounds.height)
            freezeDivider.frame = NSRect(x: leftW - 4, y: 0, width: 8, height: bounds.height)
            rightScrollView.frame = NSRect(x: leftW, y: 0, width: max(0, bounds.width - leftW), height: bounds.height)
        } else {
            leftScrollView.isHidden = true
            freezeDivider.isHidden = true
            rightScrollView.frame = bounds
        }

        syncScrollInsets()
    }
}

// MARK: - SwiftUI Bridge
struct DualFrozenCodingTableRepresentable: NSViewRepresentable {
    let table: SheetTableModel
    let visibleRowIndices: [Int]
    let tableRevision: UInt64
    let filters: [ColumnFilterSpec]
    let sort: SheetSort
    let hiddenColumnIndices: Set<Int>
    let savedColumnWidths: [String: CGFloat]
    let occurrenceCountByTerm: [String: Int]
    let freezeCodingColumns: Bool
    let expandCodingColumns: Bool
    let compactRowDensity: Bool
    let frozenPaneWidth: CGFloat
    let selectedOriginalRow: Int?
    let selectedOriginalRows: Set<Int>
    let scrollRequestNonce: UUID?
    let scrollRequestRowNumber: Int?
    let pendingFilterPopoverColumnKey: String?
    let language: TermLanguage
    let palette: AppPalette
    let isLocked: Bool
    var isAIConfigured: Bool = true
    var triageBuckets: Set<CodingTriageBucket> = []
    var searchQuery: String = ""
    var drillTermID: String? = nil
    var workbenchMode: WorkbenchMode = .coding
    var isInProject: Bool = false
    var pulseRequestNonce: UUID? = nil
    var pulseRequestRowNumber: Int? = nil
    var pulseSeverity: SeverityLevel = .p1
    var onClearPulseRequest: (() -> Void)? = nil
    var savedScrollOriginProvider: (() -> CGPoint?)? = nil
    var onSaveScrollOrigin: ((_ sheetName: String, _ origin: CGPoint) -> Void)? = nil

    let onSelectRow: (_ originalRowNumber: Int, _ termID: String?) -> Void
    let onMultiSelectRows: (_ originalRowNumbers: Set<Int>) -> Void
    let onClickLLT: (_ originalRowNumber: Int, _ termID: String) -> Void
    let onDoubleClickLLT: (_ originalRowNumber: Int, _ termID: String) -> Void
    let onCopyText: (_ text: String, _ toast: String) -> Void
    let onCycleSort: (_ columnKey: String) -> Void
    let onSetSort: (_ ascending: Bool, _ columnKey: String) -> Void
    let onApplyFilter: (_ spec: ColumnFilterSpec?, _ columnKey: String) -> Void
    let onClearPendingFilterPopover: () -> Void
    let onClearRowScrollRequest: () -> Void
    let onFrozenWidthChange: (_ width: CGFloat) -> Void
    let onFreezeWidthReset: () -> Void
    let onSaveColumnWidth: (_ columnKey: String, _ width: CGFloat) -> Void
    let onFilterSameVerbatim: (_ rawTerm: String) -> Void
    let onLocateInUniqueView: (_ termID: String) -> Void
    let onAcceptDisplayed: (_ termID: String, _ expectedLLT: UInt32) -> Void
    let onRecodeRow: (_ originalRowNumber: Int, _ termID: String, _ isException: Bool) -> Void
    let onRequestAI: (_ termID: String) -> Void
    let onQueryRow: (_ originalRowNumber: Int, _ termID: String) -> Void
    let onIgnoreRow: (_ originalRowNumber: Int, _ termID: String) -> Void
    let onClearDecisionRow: (_ originalRowNumber: Int, _ termID: String) -> Void
    let onSaveDecision: (_ termID: String) -> Void
    let onLocateInTree: (_ termID: String) -> Void
    var onSaveDecisionToGlobal: ((_ termID: String) -> Void)? = nil
    var onInspectReviewRow: ((_ originalRowNumber: Int, _ lltCode: UInt32?) -> Void)? = nil
    var onConfirmOriginal: ((_ originalRowNumber: Int, _ row: AuditRow) -> Void)? = nil
    var onAdoptProposed: ((_ originalRowNumber: Int, _ row: AuditRow, _ lltCode: UInt32) -> Void)? = nil
    var onReviewRecode: ((_ originalRowNumber: Int, _ row: AuditRow) -> Void)? = nil
    var onReviewQuery: ((_ originalRowNumber: Int, _ row: AuditRow) -> Void)? = nil
    var onUndoReviewRow: (() -> Void)? = nil
    var onBatchQueryRows: (([(originalRowNumber: Int, termID: String?)]) -> Void)? = nil
    var onBatchIgnoreRows: (([(originalRowNumber: Int, termID: String?)]) -> Void)? = nil
    var onOpenAISettings: (() -> Void)? = nil

    func makeCoordinator() -> DualCodingTableCoordinator {
        DualCodingTableCoordinator(parent: self)
    }

    func makeNSView(context: Context) -> DualFrozenContainerView {
        let container = DualFrozenContainerView()
        let coord = context.coordinator
        coord.container = container

        container.leftTableView.delegate = coord
        container.leftTableView.dataSource = coord
        container.leftTableView.coordinator = coord
        container.leftTableView.target = coord
        container.leftTableView.doubleAction = #selector(DualCodingTableCoordinator.handleDoubleClick(_:))

        container.rightTableView.delegate = coord
        container.rightTableView.dataSource = coord
        container.rightTableView.coordinator = coord
        container.rightTableView.target = coord
        container.rightTableView.doubleAction = #selector(DualCodingTableCoordinator.handleDoubleClick(_:))

        for hv in [container.leftHeaderView, container.rightHeaderView] {
            hv.onClickSort = { [weak coord] key in coord?.parent.onCycleSort(key) }
            hv.onOpenFilter = { [weak coord] key, rect, view in coord?.openFilterPopover(for: key, rect: rect, in: view) }
            hv.columnKeyProvider = { [weak coord] col in coord?.columnKey(for: col) }
            hv.filterableProvider = { [weak coord] key in coord?.isFilterable(columnKey: key) ?? false }
            hv.filterActiveProvider = { [weak coord] key in columnFilterIsActive(columnFilterKey(coord?.parent.filters ?? [], for: key)) }
            hv.sortStateProvider = { [weak coord] key in sheetSortMatches(coord?.parent.sort ?? .original, columnKey: key) }
            hv.tooltipProvider = { [weak coord] col in coord?.tooltip(for: col) ?? col.title }
        }

        container.onEffectiveFrozenChanged = { [weak coord] _ in
            guard let coord else { return }
            coord.reconfigureColumns(preserveCurrentScroll: true)
        }
        container.onFrozenWidthChanged = { [weak coord] w in coord?.parent.onFrozenWidthChange(w) }
        container.onFreezeWidthReset = { [weak coord] in coord?.parent.onFreezeWidthReset() }
        container.rightClipView.onScrollOriginChanged = { [weak coord] _ in
            coord?.handleUserScrollOriginChanged()
        }
        container.leftClipView.onScrollOriginChanged = { [weak coord] _ in
            coord?.handleUserScrollOriginChanged()
        }

        coord.applyAppearance(palette: palette)
        coord.syncData(from: self)
        return container
    }

    func updateNSView(_ container: DualFrozenContainerView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        container.wantsFreeze = freezeCodingColumns
        container.expandCodingColumns = expandCodingColumns
        container.requestedFrozenWidth = frozenPaneWidth
        coord.syncData(from: self)
    }
}

// MARK: - Single Unified Coordinator (handles both panes, selection, hover, O(1) deltas, popover & context menus)
final class DualCodingTableCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var parent: DualFrozenCodingTableRepresentable
    weak var container: DualFrozenContainerView?

    private(set) var table: SheetTableModel
    var visibleIndices: [Int] = []
    private var rawRowToVisible: [Int: Int] = [:]
    private var hoveredRow: Int = -1
    private var isSyncingSelection = false
    private var isReconfiguringColumns = false
    private var isRestoringScroll = false
    private var didAttachInitialScroll = false
    private var previousSelectedIndexes = IndexSet()
    private var lastSheetName: String = ""
    private var lastRevision: UInt64 = .max
    private var lastHiddenColumns: Set<Int> = []
    private var lastExpandCoding: Bool = false
    private var lastCompactDensity: Bool = false
    private var lastEffectiveFrozen: Bool = true
    private var lastIsDark: Bool = false
    private var lastLanguage: TermLanguage = .bilingual
    private var lastIsLocked: Bool = false
    private var lastIsAIConfigured: Bool = true
    private var lastWorkbenchMode: WorkbenchMode = .coding
    private var lastScrollNonce: UUID?
    private var lastPulseNonce: UUID?
    private var lastFilterPopoverKey: String?
    private var activePopover: NSPopover?

    init(parent: DualFrozenCodingTableRepresentable) {
        self.parent = parent
        self.table = parent.table
        self.lastIsDark = parent.palette.isDark
        self.lastLanguage = parent.language
        self.lastIsLocked = parent.isLocked
        self.lastIsAIConfigured = parent.isAIConfigured
        self.lastWorkbenchMode = parent.workbenchMode
    }

    func setHoveredRow(_ row: Int) {
        guard row != hoveredRow, let container else { return }
        var dirty = IndexSet()
        if hoveredRow >= 0 && hoveredRow < visibleIndices.count { dirty.insert(hoveredRow) }
        hoveredRow = row
        if hoveredRow >= 0 && hoveredRow < visibleIndices.count { dirty.insert(hoveredRow) }
        guard !dirty.isEmpty else { return }
        for tv in [container.leftTableView, container.rightTableView] {
            for r in dirty {
                if let rv = tv.rowView(atRow: r, makeIfNecessary: false) as? DualCodingRowView {
                    rv.isHovered = (r == hoveredRow)
                }
            }
            let statusCol = tv.column(withIdentifier: .init("status"))
            if statusCol >= 0 {
                tv.reloadData(forRowIndexes: dirty, columnIndexes: IndexSet(integer: statusCol))
            }
            let findingsCol = tv.column(withIdentifier: .init("findings"))
            if findingsCol >= 0 {
                tv.reloadData(forRowIndexes: dirty, columnIndexes: IndexSet(integer: findingsCol))
            }
        }
    }

    func applyAppearance(palette: AppPalette) {
        lastIsDark = palette.isDark
        guard let container else { return }
        container.freezeDivider.palette = palette
        for (tv, hv) in [(container.leftTableView, container.leftHeaderView), (container.rightTableView, container.rightHeaderView)] {
            tv.backgroundColor = palette.nsDataSurface
            hv.palette = palette
            tv.enumerateAvailableRowViews { rv, _ in
                if let drv = rv as? DualCodingRowView { drv.palette = palette }
            }
        }
    }

    func syncData(from next: DualFrozenCodingTableRepresentable) {
        guard let container else { return }
        let paletteChanged = lastIsDark != next.palette.isDark
        let langChanged = lastLanguage != next.language
        let lockChanged = lastIsLocked != next.isLocked
        let aiConfigChanged = lastIsAIConfigured != next.isAIConfigured
        let modeChanged = lastWorkbenchMode != next.workbenchMode
        let sheetChanged = lastSheetName != next.table.sheetName || table.targetColumnIndex != next.table.targetColumnIndex
        let densityChanged = lastCompactDensity != next.compactRowDensity
        let expandChanged = lastExpandCoding != next.expandCodingColumns
        let hiddenChanged = lastHiddenColumns != next.hiddenColumnIndices
        let frozenChanged = lastEffectiveFrozen != container.effectiveFrozen
        let rowOrderChanged = (visibleIndices.count != next.visibleRowIndices.count) || (visibleIndices != next.visibleRowIndices)

        if paletteChanged {
            applyAppearance(palette: next.palette)
        }

        if densityChanged {
            let h: CGFloat = next.compactRowDensity ? 34 : 52
            container.leftTableView.rowHeight = h
            container.rightTableView.rowHeight = h
            lastCompactDensity = next.compactRowDensity
        }

        let needColumnRebuild = sheetChanged || expandChanged || hiddenChanged || frozenChanged || modeChanged
            || container.rightTableView.numberOfColumns == 0

        let oldTable = table
        let oldRev = lastRevision
        table = next.table
        visibleIndices = next.visibleRowIndices
        lastSheetName = next.table.sheetName
        lastRevision = next.tableRevision
        lastHiddenColumns = next.hiddenColumnIndices
        lastExpandCoding = next.expandCodingColumns
        lastEffectiveFrozen = container.effectiveFrozen
        lastLanguage = next.language
        lastIsLocked = next.isLocked
        lastIsAIConfigured = next.isAIConfigured
        lastWorkbenchMode = next.workbenchMode

        if needColumnRebuild {
            reconfigureColumns(preserveCurrentScroll: !sheetChanged && didAttachInitialScroll)
            container.needsLayout = true
            container.layoutSubtreeIfNeeded()
        }

        if rowOrderChanged || sheetChanged || paletteChanged || langChanged || lockChanged || aiConfigChanged || densityChanged || modeChanged || needColumnRebuild {
            rebuildRowLookup()
            container.leftTableView.reloadData()
            container.rightTableView.reloadData()
        } else if oldRev != next.tableRevision {
            // O(1) incremental AI-backfill & decision refresh: NEVER reload untouched raw clinical columns!
            var changed = IndexSet()
            var newlyBackfilled = IndexSet()
            for (vIdx, srcIdx) in visibleIndices.enumerated() {
                guard srcIdx < oldTable.rows.count, srcIdx < table.rows.count else {
                    changed.insert(vIdx)
                    continue
                }
                let a = oldTable.rows[srcIdx]
                let b = table.rows[srcIdx]
                if a.coding != b.coding || a.isException != b.isException || a.effective != b.effective || a.proposed != b.proposed {
                    changed.insert(vIdx)
                    let wasAIPending = a.coding?.triage == .aiPending || a.coding == nil
                    let isAIFilled = b.coding?.triage == .aiMatched || b.coding?.triage == .aiSuggestion
                    if wasAIPending && isAIFilled {
                        newlyBackfilled.insert(vIdx)
                    }
                }
            }
            if !changed.isEmpty {
                let leftCols = IndexSet(integersIn: 0..<container.leftTableView.numberOfColumns)
                if !leftCols.isEmpty {
                    container.leftTableView.reloadData(forRowIndexes: changed, columnIndexes: leftCols)
                }
                var rightDirty = IndexSet()
                for (i, col) in container.rightTableView.tableColumns.enumerated() {
                    if !col.identifier.rawValue.hasPrefix("raw.") {
                        rightDirty.insert(i)
                    }
                }
                if !rightDirty.isEmpty {
                    container.rightTableView.reloadData(forRowIndexes: changed, columnIndexes: rightDirty)
                }
            }
            // Subtle 0.6s fade on currently visible newly backfilled left-frozen rows (respects Reduce Motion)
            if !newlyBackfilled.isEmpty {
                let visibleRange = container.leftTableView.rows(in: container.leftTableView.visibleRect)
                for vIdx in newlyBackfilled where NSLocationInRange(vIdx, visibleRange) {
                    if let rv = container.leftTableView.rowView(atRow: vIdx, makeIfNecessary: false) as? DualCodingRowView {
                        rv.triggerBackfillFade()
                    }
                }
            }
        }

        container.leftHeaderView.needsDisplay = true
        container.rightHeaderView.needsDisplay = true
        container.syncScrollInsets()

        if sheetChanged || !didAttachInitialScroll {
            restoreScrollOrigin()
        }

        // Sync selection
        syncSelection(selectedRow: next.selectedOriginalRow, selectedRows: next.selectedOriginalRows)

        // Programmatic centered row scroll + optional 0.8s locate pulse (ERR-01)
        // Only consume the request once the refreshed visible row list contains the target row.
        if let nonce = next.scrollRequestNonce, nonce != lastScrollNonce,
           let rNum = next.scrollRequestRowNumber, let vIdx = rawRowToVisible[rNum] {
            lastScrollNonce = nonce
            scrollRowCentered(vIdx, in: container)
            DispatchQueue.main.async { next.onClearRowScrollRequest() }
        }
        if let pNonce = next.pulseRequestNonce, pNonce != lastPulseNonce,
           let rNum = next.pulseRequestRowNumber, let vIdx = rawRowToVisible[rNum] {
            lastPulseNonce = pNonce
            scrollRowCentered(vIdx, in: container)
            if let lv = container.leftTableView.rowView(atRow: vIdx, makeIfNecessary: false) as? DualCodingRowView {
                lv.triggerLocatePulse(severity: next.pulseSeverity)
            }
            if let rv = container.rightTableView.rowView(atRow: vIdx, makeIfNecessary: false) as? DualCodingRowView {
                rv.triggerLocatePulse(severity: next.pulseSeverity)
            }
            DispatchQueue.main.async { next.onClearPulseRequest?() }
        }

        // Programmatic filter popover trigger (e.g., clicking active filter chip)
        if let key = next.pendingFilterPopoverColumnKey, key != lastFilterPopoverKey {
            lastFilterPopoverKey = key
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.openFilterPopover(forColumnKey: key)
                self.parent.onClearPendingFilterPopover()
                self.lastFilterPopoverKey = nil
            }
        }
    }

    private func scrollRowCentered(_ vIdx: Int, in container: DualFrozenContainerView) {
        let tv = container.rightTableView
        let rect = tv.rect(ofRow: vIdx)
        let clipH = container.rightClipView.bounds.height
        let targetY = max(-container.rightClipView.contentInsets.top, rect.midY - clipH * 0.5)
        let maxY = max(-container.rightClipView.contentInsets.top, tv.bounds.height - clipH + container.rightClipView.contentInsets.bottom)
        let clampedY = min(targetY, maxY)
        container.rightClipView.scroll(to: CGPoint(x: container.rightClipView.bounds.origin.x, y: clampedY))
        container.rightScrollView.reflectScrolledClipView(container.rightClipView)
        tv.scrollRowToVisible(vIdx)
        container.leftTableView.scrollRowToVisible(vIdx)
    }

    private func rebuildRowLookup() {
        var map = [Int: Int](minimumCapacity: visibleIndices.count)
        for (vIdx, srcIdx) in visibleIndices.enumerated() where srcIdx < table.rows.count {
            map[table.rows[srcIdx].originalRowNumber] = vIdx
        }
        rawRowToVisible = map
    }

    func handleUserScrollOriginChanged() {
        guard !isRestoringScroll, !isReconfiguringColumns, let container else { return }
        parent.onSaveScrollOrigin?(table.sheetName, container.rightClipView.bounds.origin)
    }

    func restoreScrollOrigin() {
        guard let container else { return }
        isRestoringScroll = true
        defer { isRestoringScroll = false }
        container.rightScrollView.tile()
        let topInset = container.rightClipView.contentInsets.top
        let bottomInset = container.rightClipView.contentInsets.bottom
        let saved = parent.savedScrollOriginProvider?() ?? CGPoint(x: 0, y: -topInset)
        let docSize = container.rightTableView.bounds.size
        let clipSize = container.rightClipView.bounds.size
        let maxX = max(0, docSize.width - clipSize.width)
        let maxY = max(-topInset, docSize.height - clipSize.height + bottomInset)
        let clamped = CGPoint(
            x: min(max(saved.x, 0), maxX),
            y: min(max(saved.y, -topInset), maxY)
        )
        container.rightClipView.scroll(to: clamped)
        container.rightScrollView.reflectScrolledClipView(container.rightClipView)
        didAttachInitialScroll = true
    }

    func reconfigureColumns(preserveCurrentScroll: Bool = true) {
        guard let container, !isReconfiguringColumns else { return }
        isReconfiguringColumns = true
        defer { isReconfiguringColumns = false }
        let savedOrigin = preserveCurrentScroll ? container.rightClipView.bounds.origin : nil
        let frozen = container.effectiveFrozen
        let expanded = parent.expandCodingColumns
        lastEffectiveFrozen = frozen

        for tv in [container.leftTableView, container.rightTableView] {
            for col in tv.tableColumns.reversed() { tv.removeTableColumn(col) }
        }

        let isReview = parent.workbenchMode == .review
        let codingSpecs: [(String, String, CGFloat, CGFloat, CGFloat)]
        if expanded {
            if isReview {
                codingSpecs = [
                    ("dot", "", 24, 24, 26),
                    ("term", "原话", 136, 90, 320),
                    ("submitted.lltCode", "原 LLT 码", 88, 76, 120),
                    ("submitted.lltName", "原 LLT 名称", 124, 90, 260),
                    ("effective.lltCode", "复核 LLT 码", 92, 76, 120),
                    ("effective.lltName", "复核 LLT 名称", 128, 90, 260),
                    ("effective.ptName", "复核 PT", 118, 90, 240),
                    ("effective.socName", "复核主 SOC", 116, 90, 240)
                ]
            } else {
                codingSpecs = [
                    ("dot", "", 24, 24, 26),
                    ("term", "原话", 136, 90, 320),
                    ("lltCode", "LLT 编码", 88, 76, 120),
                    ("lltName", "LLT 名称", 128, 90, 280),
                    ("ptCode", "PT 编码", 88, 76, 120),
                    ("ptName", "PT 名称", 128, 90, 280),
                    ("socCode", "主 SOC 编码", 94, 80, 120),
                    ("socName", "主 SOC 名称", 116, 90, 240)
                ]
            }
        } else {
            codingSpecs = [
                ("dot", "", 24, 24, 26),
                ("term", "原话 / 行号", 148, 108, 320),
                ("codingCompact", isReview ? "原编码 → 核查/建议" : "LLT / PT · 主 SOC", isReview ? 268 : 224, 156, 440)
            ]
        }

        func makeColumn(id: String, title: String, width: CGFloat, minW: CGFloat, maxW: CGFloat) -> NSTableColumn {
            let col = NSTableColumn(identifier: .init(id))
            col.title = title
            let saved = parent.savedColumnWidths[id]
            col.width = min(max(saved ?? width, minW), maxW)
            col.minWidth = minW
            col.maxWidth = maxW
            col.isEditable = false
            col.resizingMask = id == "dot" ? [] : [.userResizingMask]
            let hc = FilterableTableHeaderCell()
            hc.palette = parent.palette
            hc.stringValue = title
            col.headerCell = hc
            return col
        }

        let targetForCoding = frozen ? container.leftTableView : container.rightTableView
        for (id, title, w, minW, maxW) in codingSpecs {
            targetForCoding.addTableColumn(makeColumn(id: id, title: title, width: w, minW: minW, maxW: maxW))
        }

        if isReview {
            container.rightTableView.addTableColumn(makeColumn(id: "findings", title: "核查发现 / 处置", width: 176, minW: 132, maxW: 280))
        } else {
            container.rightTableView.addTableColumn(makeColumn(id: "status", title: "分流 / 来源", width: 120, minW: 100, maxW: 190))
        }

        // 100% original non-sensitive columns in original Excel column order
        let sampleRows = table.rows.prefix(100)
        for spec in table.columns where !spec.isSensitive && !parent.hiddenColumnIndices.contains(spec.index) {
            let est = estimateColumnWidth(spec: spec, sample: sampleRows)
            container.rightTableView.addTableColumn(makeColumn(id: spec.key, title: spec.title, width: est, minW: 72, maxW: 320))
        }

        container.leftTableView.reloadData()
        container.rightTableView.reloadData()
        container.leftHeaderView.needsDisplay = true
        container.rightHeaderView.needsDisplay = true
        container.syncScrollInsets()

        if let savedOrigin, savedOrigin.y > -container.rightClipView.contentInsets.top || savedOrigin.x > 0 {
            let wasRestoring = isRestoringScroll
            isRestoringScroll = true
            container.rightClipView.scroll(to: savedOrigin)
            container.rightScrollView.reflectScrolledClipView(container.rightClipView)
            isRestoringScroll = wasRestoring
        }
    }

    private func estimateColumnWidth(spec: SheetColumnSpec, sample: ArraySlice<SheetRowHandle>) -> CGFloat {
        let titleW = (spec.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width + 38
        var maxSampleW: CGFloat = 0
        let cellFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        for row in sample {
            guard spec.index < row.cells.count else { continue }
            let val = row.cells[spec.index]
            if val.isEmpty { continue }
            let w = (String(val.prefix(32)) as NSString).size(withAttributes: [.font: cellFont]).width + 20
            if w > maxSampleW { maxSampleW = w }
        }
        return min(max(max(titleW, maxSampleW), 78), 240)
    }

    func columnKey(for col: NSTableColumn) -> String {
        let raw = col.identifier.rawValue
        if raw == "codingCompact" {
            return parent.workbenchMode == .review ? "submitted.lltName" : "lltName"
        }
        return raw
    }

    func isFilterable(columnKey: String) -> Bool {
        columnKey != "dot"
    }

    func tooltip(for col: NSTableColumn) -> String {
        let raw = col.identifier.rawValue
        if raw.hasPrefix("raw."), let idx = Int(raw.dropFirst(4)),
           let spec = table.columns.first(where: { $0.index == idx }) {
            let oidPart = spec.oid.map { " [\($0)]" } ?? ""
            let base = spec.tooltip.trimmingCharacters(in: .whitespacesAndNewlines)
            return base.isEmpty ? (spec.title + oidPart) : (base + oidPart)
        }
        return col.title
    }

    private func syncSelection(selectedRow: Int?, selectedRows: Set<Int>) {
        guard let container else { return }
        var target = IndexSet()
        if !selectedRows.isEmpty {
            for r in selectedRows {
                if let idx = rawRowToVisible[r] { target.insert(idx) }
            }
        } else if let r = selectedRow, let idx = rawRowToVisible[r] {
            target.insert(idx)
        }
        let prev = container.rightTableView.selectedRowIndexes
        guard prev != target || container.leftTableView.selectedRowIndexes != target else { return }
        isSyncingSelection = true
        container.leftTableView.selectRowIndexes(target, byExtendingSelection: false)
        container.rightTableView.selectRowIndexes(target, byExtendingSelection: false)
        isSyncingSelection = false
        let changed = prev.symmetricDifference(target).filteredIndexSet { $0 < visibleIndices.count }
        previousSelectedIndexes = target
        if !changed.isEmpty {
            reloadRowCells(changed)
        }
    }

    private func reloadRowCells(_ rowIndexes: IndexSet) {
        guard let container else { return }
        if container.leftTableView.numberOfColumns > 0 {
            container.leftTableView.reloadData(forRowIndexes: rowIndexes, columnIndexes: IndexSet(integersIn: 0..<container.leftTableView.numberOfColumns))
        }
        if container.rightTableView.numberOfColumns > 0 {
            container.rightTableView.reloadData(forRowIndexes: rowIndexes, columnIndexes: IndexSet(integersIn: 0..<container.rightTableView.numberOfColumns))
        }
    }

    func openFilterPopover(forColumnKey key: String) {
        guard let container else { return }
        for (tv, hv) in [(container.leftTableView, container.leftHeaderView), (container.rightTableView, container.rightHeaderView)] {
            if let colIdx = tv.tableColumns.firstIndex(where: { columnKey(for: $0) == key }) {
                tv.scrollColumnToVisible(colIdx)
                tv.layoutSubtreeIfNeeded()
                let rect = hv.headerRect(ofColumn: colIdx)
                openFilterPopover(for: key, rect: rect, in: hv)
                return
            }
        }
    }

    func facetsForColumn(_ columnKey: String) -> [(value: String, count: Int)] {
        table.facets(
            for: columnKey,
            filters: parent.filters,
            buckets: parent.triageBuckets,
            search: parent.searchQuery,
            termID: parent.drillTermID
        ).values
    }

    func openFilterPopover(for columnKey: String, rect: NSRect, in headerView: NSView) {
        activePopover?.performClose(nil)
        let facets = facetsForColumn(columnKey)
        let title: String
        let oid: String?
        if columnKey.hasPrefix("raw."), let idx = Int(columnKey.dropFirst(4)),
           let spec = table.columns.first(where: { $0.index == idx }) {
            title = spec.title
            oid = spec.oid
        } else {
            let names = [
                "term": "原话",
                "lltCode": "LLT 编码",
                "lltName": "LLT 名称",
                "ptCode": "PT 编码",
                "ptName": "PT 名称",
                "socCode": "主 SOC 编码",
                "socName": "主 SOC 名称",
                "status": "分流 / 来源",
                "findings": "核查发现 / 处置",
                "findings.risk": "核查分级",
                "submitted.lltCode": "原 LLT 编码",
                "submitted.lltName": "原 LLT 名称",
                "effective.lltCode": "复核 LLT 编码",
                "effective.lltName": "复核 LLT 名称",
                "effective.ptName": "复核 PT",
                "effective.socName": "复核主 SOC"
            ]
            title = names[columnKey] ?? columnKey
            oid = nil
        }

        let existing = columnFilterKey(parent.filters, for: columnKey) ?? ColumnFilterSpec(columnKey: columnKey)
        let popover = NSPopover()
        popover.behavior = .transient
        if let app = headerView.window?.effectiveAppearance {
            popover.appearance = app
        }
        let view = ColumnFilterPopoverView(
            columnTitle: title,
            columnOID: oid,
            facets: facets,
            currentFilter: existing,
            currentSortAscending: sheetSortMatches(parent.sort, columnKey: columnKey),
            palette: parent.palette,
            onApply: { [weak self, weak popover] spec, _ in
                popover?.performClose(nil)
                guard let self else { return }
                if let spec {
                    let fixed = ColumnFilterSpec(columnKey: columnKey, selectedValues: spec.selectedValues, containsText: spec.containsText)
                    self.parent.onApplyFilter(fixed, columnKey)
                } else {
                    self.parent.onApplyFilter(nil, columnKey)
                }
            },
            onSortOnly: { [weak self, weak popover] asc in
                popover?.performClose(nil)
                self?.parent.onSetSort(asc, columnKey)
            },
            onCancel: { [weak popover] in
                popover?.performClose(nil)
            }
        )
        let hosting = NSHostingController(rootView: view)
        popover.contentViewController = hosting
        activePopover = popover
        popover.show(relativeTo: rect, of: headerView, preferredEdge: .maxY)
    }

    @objc func handleDoubleClick(_ sender: NSTableView) {
        let r = sender.clickedRow
        guard r >= 0, r < visibleIndices.count else { return }
        let row = table.rows[visibleIndices[r]]
        guard let tid = row.termID, row.coding?.llt != nil else { return }
        parent.onDoubleClickLLT(row.originalRowNumber, tid)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visibleIndices.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rv = DualCodingRowView()
        rv.palette = parent.palette
        rv.isHovered = (row == hoveredRow)
        return rv
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        guard !isReconfiguringColumns,
              let col = notification.userInfo?["NSTableColumn"] as? NSTableColumn else { return }
        parent.onSaveColumnWidth(col.identifier.rawValue, col.width)
        if DualFrozenContainerView.codingColumnIDs.contains(col.identifier.rawValue) {
            container?.needsLayout = true
            container?.layoutSubtreeIfNeeded()
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncingSelection, let container, let src = notification.object as? NSTableView else { return }
        let other = (src === container.leftTableView) ? container.rightTableView : container.leftTableView
        let idxs = src.selectedRowIndexes
        let changed = previousSelectedIndexes.symmetricDifference(idxs).filteredIndexSet { $0 < visibleIndices.count }
        previousSelectedIndexes = idxs

        isSyncingSelection = true
        other.selectRowIndexes(idxs, byExtendingSelection: false)
        isSyncingSelection = false

        if !changed.isEmpty { reloadRowCells(changed) }

        if idxs.count == 1, let r = idxs.first, r < visibleIndices.count {
            let item = table.rows[visibleIndices[r]]
            parent.onMultiSelectRows([])
            parent.onSelectRow(item.originalRowNumber, item.termID)
        } else if idxs.count >= 2 {
            let nums = Set(idxs.compactMap { $0 < visibleIndices.count ? table.rows[visibleIndices[$0]].originalRowNumber : nil })
            parent.onMultiSelectRows(nums)
            if let r = src.selectedRow >= 0 ? src.selectedRow : idxs.first, r < visibleIndices.count {
                let item = table.rows[visibleIndices[r]]
                parent.onSelectRow(item.originalRowNumber, item.termID)
            }
        } else {
            parent.onMultiSelectRows([])
        }
    }

    // MARK: - Cell rendering
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < visibleIndices.count, let col = tableColumn else { return nil }
        let srcIdx = visibleIndices[row]
        guard srcIdx < table.rows.count else { return nil }
        let item = table.rows[srcIdx]
        let coding = item.coding
        let pal = parent.palette
        let isSelected = tableView.selectedRowIndexes.contains(row)
        let subColor = isSelected ? pal.nsSelectedSubLabel : pal.nsInkMuted
        let compact = parent.compactRowDensity
        let colID = col.identifier.rawValue

        if colID.hasPrefix("raw."), let rawIdx = Int(colID.dropFirst(4)) {
            let v = (tableView.makeView(withIdentifier: col.identifier, owner: self) as? ClinicalValueCellView) ?? ClinicalValueCellView()
            v.identifier = col.identifier
            let rawText = rawIdx < item.cells.count ? item.cells[rawIdx] : ""
            if rawText.isEmpty {
                v.valueLabel.stringValue = "—"
                v.valueLabel.textColor = pal.nsInkTertiary
                v.toolTip = "(空白)"
            } else {
                v.valueLabel.stringValue = rawText
                v.valueLabel.textColor = isSelected ? pal.nsInkPrimary : pal.nsInkBody
                v.toolTip = rawText
            }
            return v
        }

        switch colID {
        case "dot":
            let v = (tableView.makeView(withIdentifier: col.identifier, owner: self) as? DotCellView) ?? DotCellView()
            v.identifier = col.identifier
            if parent.workbenchMode == .review {
                switch item.reviewStatus {
                case .resolved:
                    v.dot.layer?.backgroundColor = pal.nsSemantic(.ok).fg.cgColor
                case .query:
                    v.dot.layer?.backgroundColor = pal.nsSemantic(.p1).fg.cgColor
                case .needsReview:
                    v.dot.layer?.backgroundColor = pal.nsSemantic(item.reviewRisk.severity).fg.cgColor
                case .consistent, nil:
                    v.dot.layer?.backgroundColor = pal.nsInkMuted.withAlphaComponent(0.28).cgColor
                }
            } else if let coding {
                v.dot.layer?.backgroundColor = codingTriageDotColor(coding.triage, palette: pal, isAIConfigured: parent.isAIConfigured).cgColor
            } else {
                v.dot.layer?.backgroundColor = pal.nsInkMuted.withAlphaComponent(0.28).cgColor
            }
            return v

        case "term":
            let v = (tableView.makeView(withIdentifier: col.identifier, owner: self) as? FrozenTermCellView) ?? FrozenTermCellView()
            v.identifier = col.identifier
            let occCount = coding.map { parent.occurrenceCountByTerm[$0.id] ?? $0.occurrenceCount } ?? 0
            v.configure(
                rawTerm: coding?.rawTerm ?? "(空原话)",
                isEmpty: coding == nil,
                rowNumber: item.originalRowNumber,
                occurrenceCount: occCount,
                isException: item.isException,
                compact: compact,
                palette: pal,
                subColor: subColor,
                onClickCount: { [weak self] anchor in
                    guard let self, let coding else { return }
                    self.showOccurrenceMenu(rawTerm: coding.rawTerm, termID: coding.id, count: occCount, from: anchor)
                }
            )
            return v

        case "codingCompact":
            let v = (tableView.makeView(withIdentifier: col.identifier, owner: self) as? FrozenCompactCodingCellView) ?? FrozenCompactCodingCellView()
            v.identifier = col.identifier
            v.configure(
                row: item,
                workbenchMode: parent.workbenchMode,
                language: parent.language,
                compact: compact,
                isAIConfigured: parent.isAIConfigured,
                palette: pal,
                subColor: subColor,
                onLLTMouseDown: { [weak self] in
                    guard let self else { return }
                    if let tid = item.termID {
                        self.parent.onClickLLT(item.originalRowNumber, tid)
                    } else if self.parent.workbenchMode == .review {
                        let code = item.effective?.llt?.code ?? item.submitted?.submittedLLT
                        self.parent.onInspectReviewRow?(item.originalRowNumber, code)
                    }
                },
                onCopyCode: { [weak self] code in
                    self?.parent.onCopyText(String(code), "已复制代码 \(String(code))")
                }
            )
            return v

        case "submitted.lltCode", "submitted.lltName", "effective.lltCode", "effective.lltName", "effective.ptName", "effective.socName":
            let v = (tableView.makeView(withIdentifier: col.identifier, owner: self) as? ClinicalValueCellView) ?? ClinicalValueCellView()
            v.identifier = col.identifier
            let val = item.value(for: colID)
            let isCode = colID.hasSuffix("Code")
            v.valueLabel.font = isCode ? .monospacedDigitSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12.5, weight: colID.hasSuffix("lltName") ? .medium : .regular)
            v.valueLabel.stringValue = val.isEmpty ? "—" : val
            v.valueLabel.textColor = val.isEmpty ? pal.nsInkTertiary : (isSelected ? pal.nsInkPrimary : pal.nsInkBody)
            v.toolTip = val.isEmpty ? nil : val
            return v

        case "findings":
            let v = (tableView.makeView(withIdentifier: col.identifier, owner: self) as? DualStatusActionCellView) ?? DualStatusActionCellView()
            v.identifier = col.identifier
            let showButtons = (row == hoveredRow || isSelected) && item.submitted != nil
            v.configureReview(
                row: item,
                showButtons: showButtons,
                isLocked: parent.isLocked,
                palette: pal,
                onPrimary: { [weak self] in
                    guard let self, let sub = item.submitted else { return }
                    let proposedDiff: UInt32? = item.proposed?.llt.flatMap { $0.code != sub.submittedLLT ? $0.code : nil }
                    if let code = proposedDiff, item.reviewStatus == .needsReview {
                        self.parent.onAdoptProposed?(item.originalRowNumber, sub, code)
                    } else if sub.risk != .p0 && sub.risk != .p1 && sub.submittedLLT != nil && sub.llt?.code == sub.submittedLLT {
                        self.parent.onConfirmOriginal?(item.originalRowNumber, sub)
                    } else {
                        self.parent.onReviewRecode?(item.originalRowNumber, sub)
                    }
                },
                onRecode: { [weak self] in
                    guard let self, let sub = item.submitted else { return }
                    self.parent.onReviewRecode?(item.originalRowNumber, sub)
                },
                onQuery: { [weak self] in
                    guard let self, let sub = item.submitted else { return }
                    self.parent.onReviewQuery?(item.originalRowNumber, sub)
                }
            )
            return v

        case "lltCode", "ptCode", "socCode":
            let v = (tableView.makeView(withIdentifier: col.identifier, owner: self) as? ClinicalValueCellView) ?? ClinicalValueCellView()
            v.identifier = col.identifier
            let val: String = {
                switch colID {
                case "lltCode": return coding?.llt.map { String($0.code) } ?? ""
                case "ptCode": return coding?.pt.map { String($0.code) } ?? ""
                default: return coding?.soc.map { String($0.code) } ?? ""
                }
            }()
            v.valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            v.valueLabel.stringValue = val.isEmpty ? "—" : val
            v.valueLabel.textColor = val.isEmpty ? pal.nsInkTertiary : (isSelected ? pal.nsInkPrimary : pal.nsInkBody)
            v.toolTip = val.isEmpty ? nil : val
            return v

        case "lltName", "ptName", "socName":
            let v = (tableView.makeView(withIdentifier: col.identifier, owner: self) as? ClinicalValueCellView) ?? ClinicalValueCellView()
            v.identifier = col.identifier
            let nameObj: CodingName? = {
                switch colID {
                case "lltName": return coding?.llt
                case "ptName": return coding?.pt
                default: return coding?.soc
                }
            }()
            let val = nameObj.map { (parent.language == .en && !$0.secondary.isEmpty) ? $0.secondary : $0.primary } ?? ""
            v.valueLabel.font = .systemFont(ofSize: 12.5, weight: colID == "lltName" ? .medium : .regular)
            v.valueLabel.stringValue = val.isEmpty ? "—" : val
            v.valueLabel.textColor = val.isEmpty ? pal.nsInkTertiary : (isSelected ? pal.nsInkPrimary : pal.nsInkBody)
            v.toolTip = val.isEmpty ? nil : val
            return v

        case "status":
            let v = (tableView.makeView(withIdentifier: col.identifier, owner: self) as? DualStatusActionCellView) ?? DualStatusActionCellView()
            v.identifier = col.identifier
            let showButtons = (row == hoveredRow || isSelected) && coding != nil
            v.configure(
                coding: coding,
                showButtons: showButtons,
                isLocked: parent.isLocked,
                isAIConfigured: parent.isAIConfigured,
                palette: pal,
                onRecode: { [weak self] in
                    guard let self, let coding else { return }
                    self.parent.onRecodeRow(item.originalRowNumber, coding.id, item.isException)
                },
                onQuery: { [weak self] in
                    guard let self, let coding else { return }
                    self.parent.onQueryRow(item.originalRowNumber, coding.id)
                }
            )
            return v

        default:
            return nil
        }
    }

    private func showOccurrenceMenu(rawTerm: String, termID: String, count: Int, from anchor: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ClosureMenuItem(title: "在本表仅筛选这 \(count) 条") { [weak self] in
            self?.parent.onFilterSameVerbatim(rawTerm)
        })
        menu.addItem(ClosureMenuItem(title: "切至去重视图定位此原话") { [weak self] in
            self?.parent.onLocateInUniqueView(termID)
        })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height), in: anchor)
    }

    // MARK: - Context Menu (UX-02, autoenablesItems = false)
    func buildContextMenu(forVisibleRow visibleRow: Int, clickedTable: NSTableView, clickedColumnIndex: Int) -> NSMenu? {
        guard visibleRow < visibleIndices.count else { return nil }
        if !clickedTable.selectedRowIndexes.contains(visibleRow) {
            isSyncingSelection = true
            container?.leftTableView.selectRowIndexes(IndexSet(integer: visibleRow), byExtendingSelection: false)
            container?.rightTableView.selectRowIndexes(IndexSet(integer: visibleRow), byExtendingSelection: false)
            isSyncingSelection = false
            previousSelectedIndexes = IndexSet(integer: visibleRow)
            let picked = table.rows[visibleIndices[visibleRow]]
            parent.onMultiSelectRows([])
            parent.onSelectRow(picked.originalRowNumber, picked.termID)
        }

        let menu = NSMenu()
        menu.autoenablesItems = false
        let locked = parent.isLocked
        let revision = parent.tableRevision
        func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
            let mi = ClosureMenuItem(title: title) { [weak self] in
                guard let self, self.parent.tableRevision == revision else { return }
                action()
            }
            mi.isEnabled = enabled
            menu.addItem(mi)
        }

        let item = table.rows[visibleIndices[visibleRow]]

        // Raw clinical column quick filter + cell copy at top (applies in both single & multi selection)
        if clickedColumnIndex >= 0, clickedColumnIndex < clickedTable.numberOfColumns {
            let col = clickedTable.tableColumns[clickedColumnIndex]
            let rawID = col.identifier.rawValue
            if rawID.hasPrefix("raw."), let rawIdx = Int(rawID.dropFirst(4)),
               let spec = table.columns.first(where: { $0.index == rawIdx }) {
                let rawVal = rawIdx < item.cells.count ? item.cells[rawIdx] : ""
                let displayVal = rawVal.isEmpty ? "(空白)" : String(rawVal.prefix(24))
                let filterVal = rawVal.isEmpty ? ColumnFilterSpec.blank : rawVal
                add("仅筛选「\(spec.title)」为『\(displayVal)』") { [weak self] in
                    self?.parent.onApplyFilter(ColumnFilterSpec(columnKey: spec.key, selectedValues: [filterVal]), spec.key)
                }
                add("复制此单元格内容", enabled: !rawVal.isEmpty) { [weak self] in
                    self?.parent.onCopyText(rawVal, "已复制单元格内容")
                }
                menu.addItem(.separator())
            }
        }

        // Multi-row batch context menu (UX-02)
        let sel = clickedTable.selectedRowIndexes
        if sel.count >= 2 {
            let selectedRows = sel.compactMap { $0 < visibleIndices.count ? table.rows[visibleIndices[$0]] : nil }
            let codedTargets = selectedRows.map { (originalRowNumber: $0.originalRowNumber, termID: $0.coding?.id) }
            let hasTarget = codedTargets.contains { $0.termID != nil }
            add("批量待质疑（\(selectedRows.count) 行）", enabled: !locked && hasTarget) { [weak self] in
                guard !locked else { return }
                self?.parent.onBatchQueryRows?(codedTargets)
            }
            add("批量忽略（\(selectedRows.count) 行）", enabled: !locked && hasTarget) { [weak self] in
                guard !locked else { return }
                self?.parent.onBatchIgnoreRows?(codedTargets)
            }
            menu.addItem(.separator())
            add("复制选中原话与编码（\(selectedRows.count) 行）", enabled: !selectedRows.isEmpty) { [weak self] in
                let text = selectedRows.map { r -> String in
                    guard let c = r.coding else { return "(空原话)\t未编码" }
                    let codeText = c.llt.map { "\($0.code) \($0.primary)" } ?? "未编码"
                    return "\(c.rawTerm)\t\(codeText)"
                }.joined(separator: "\n")
                self?.parent.onCopyText(text, "已复制 \(selectedRows.count) 行原话与编码")
            }
            return menu
        }

        guard let coding = item.coding, item.termID != nil else {
            if parent.workbenchMode == .review, let sub = item.submitted {
                let canConfirm = sub.risk != .p0 && sub.risk != .p1 && sub.submittedLLT != nil && sub.llt?.code == sub.submittedLLT
                let proposedCode: UInt32? = item.proposed?.llt.flatMap { $0.code != sub.submittedLLT ? $0.code : nil }
                add("确认原编码", enabled: !locked && canConfirm) { [weak self] in
                    self?.parent.onConfirmOriginal?(item.originalRowNumber, sub)
                }
                add(proposedCode.map { "采纳建议编码 (\(String($0)))" } ?? "采纳建议编码", enabled: !locked && proposedCode != nil) { [weak self] in
                    guard let proposedCode else { return }
                    self?.parent.onAdoptProposed?(item.originalRowNumber, sub, proposedCode)
                }
                add("修改编码…", enabled: !locked) { [weak self] in
                    self?.parent.onReviewRecode?(item.originalRowNumber, sub)
                }
                add("标记待质疑", enabled: !locked) { [weak self] in
                    self?.parent.onReviewQuery?(item.originalRowNumber, sub)
                }
                add(parent.isAIConfigured ? "发起 AI 复核" : "发起 AI 复核（需配置 AI）", enabled: !locked && !sub.rawTerm.isEmpty) { [weak self] in
                    guard let self else { return }
                    if self.parent.isAIConfigured {
                        if let tid = item.termID {
                            self.parent.onRequestAI(tid)
                        } else {
                            self.parent.onOpenAISettings?()
                        }
                    } else {
                        self.parent.onOpenAISettings?()
                    }
                }
                add("撤销上次处置", enabled: !locked && parent.onUndoReviewRow != nil) { [weak self] in
                    self?.parent.onUndoReviewRow?()
                }
                menu.addItem(.separator())
                add("查看详情   D", enabled: (item.effective?.llt?.code ?? sub.submittedLLT) != nil) { [weak self] in
                    self?.parent.onInspectReviewRow?(item.originalRowNumber, item.effective?.llt?.code ?? sub.submittedLLT)
                }
                if let code = item.effective?.llt?.code ?? sub.submittedLLT {
                    add("复制 8 位代码 (\(String(code)))") { [weak self] in
                        self?.parent.onCopyText(String(code), "已复制代码 \(String(code))")
                    }
                }
            } else {
                add("空原话行（无待编码内容）", enabled: false) {}
            }
            return menu
        }

        if parent.workbenchMode == .review, let sub = item.submitted {
            let canConfirm = !locked && sub.risk != .p0 && sub.risk != .p1 && sub.submittedLLT != nil && sub.llt?.code == sub.submittedLLT
            let proposedCode: UInt32? = item.proposed?.llt.flatMap { $0.code != sub.submittedLLT ? $0.code : nil }
            add("确认原编码", enabled: canConfirm) { [weak self] in
                guard canConfirm else { return }
                self?.parent.onConfirmOriginal?(item.originalRowNumber, sub)
            }
            add(proposedCode.map { "采纳建议编码 (\($0))" } ?? "采纳建议编码", enabled: !locked && proposedCode != nil) { [weak self] in
                guard let proposedCode else { return }
                self?.parent.onAdoptProposed?(item.originalRowNumber, sub, proposedCode)
            }
            add("修改编码…", enabled: !locked) { [weak self] in
                self?.parent.onReviewRecode?(item.originalRowNumber, sub)
            }
            add("标记待质疑", enabled: !locked) { [weak self] in
                self?.parent.onReviewQuery?(item.originalRowNumber, sub)
            }
            add("撤销上次处置", enabled: !locked && parent.onUndoReviewRow != nil) { [weak self] in
                self?.parent.onUndoReviewRow?()
            }
            menu.addItem(.separator())
        }

        let canAccept = CodingTableRepresentable.canAcceptDisplayedRow(coding, isLocked: locked)
        let canRequestAI = CodingTableRepresentable.canRequestAIRow(coding, isLocked: locked)
        let canSave = CodingTableRepresentable.canSaveDecisionRow(coding, isLocked: locked)
        let occCount = parent.occurrenceCountByTerm[coding.id] ?? coding.occurrenceCount

        if parent.workbenchMode == .coding, let llt = coding.llt {
            add("采纳当前编码 (\(llt.code))", enabled: canAccept) { [weak self] in
                guard canAccept else { return }
                self?.parent.onSelectRow(item.originalRowNumber, coding.id)
                self?.parent.onAcceptDisplayed(coding.id, llt.code)
            }
        }
        if parent.workbenchMode == .coding {
            add("修改编码…   E", enabled: !locked) { [weak self] in
                guard !locked else { return }
                self?.parent.onRecodeRow(item.originalRowNumber, coding.id, item.isException)
            }
        }
        add(
            parent.workbenchMode == .review
                ? (parent.isAIConfigured ? "发起 AI 复核" : "发起 AI 复核（需配置 AI）")
                : (parent.isAIConfigured ? "发起 AI 辅助辨析" : "发起 AI 辅助辨析（需配置 AI）"),
            enabled: canRequestAI
        ) { [weak self] in
            guard let self, canRequestAI else { return }
            if !self.parent.isAIConfigured, let openSettings = self.parent.onOpenAISettings {
                openSettings()
            } else {
                self.parent.onRequestAI(coding.id)
            }
        }
        if parent.workbenchMode == .coding {
            add("标记待质疑", enabled: !locked) { [weak self] in
                guard !locked else { return }
                self?.parent.onQueryRow(item.originalRowNumber, coding.id)
            }
            add("忽略   R", enabled: !locked) { [weak self] in
                guard !locked else { return }
                self?.parent.onIgnoreRow(item.originalRowNumber, coding.id)
            }
            let canClear = !locked && (item.isException || coding.status == .adjusted || coding.status == .query || coding.status == .ignored)
            add("清除人工决定   U", enabled: canClear) { [weak self] in
                guard canClear else { return }
                self?.parent.onClearDecisionRow(item.originalRowNumber, coding.id)
            }
        }
        menu.addItem(.separator())
        add(parent.isInProject ? "存入当前项目决策库" : "存入决策库", enabled: canSave) { [weak self] in
            guard canSave else { return }
            self?.parent.onSelectRow(item.originalRowNumber, coding.id)
            self?.parent.onSaveDecision(coding.id)
        }
        if parent.isInProject {
            add("存入全局通用决策库", enabled: canSave) { [weak self] in
                guard canSave else { return }
                self?.parent.onSelectRow(item.originalRowNumber, coding.id)
                self?.parent.onSaveDecisionToGlobal?(coding.id)
            }
        }
        add("查看详情   D") { [weak self] in
            self?.parent.onClickLLT(item.originalRowNumber, coding.id)
        }
        add("在 5 级树中定位", enabled: !locked && coding.llt != nil) { [weak self] in
            guard !locked else { return }
            self?.parent.onSelectRow(item.originalRowNumber, coding.id)
            self?.parent.onLocateInTree(coding.id)
        }
        if occCount > 1 {
            add("在本表仅筛选这 \(occCount) 条相同原话") { [weak self] in
                self?.parent.onFilterSameVerbatim(coding.rawTerm)
            }
            add("切至去重视图定位此原话") { [weak self] in
                self?.parent.onLocateInUniqueView(coding.id)
            }
        }
        menu.addItem(.separator())
        add("复制原话与编码") { [weak self] in
            let codeText = coding.llt.map { "\($0.code) \($0.primary)" } ?? "未编码"
            self?.parent.onCopyText("\(coding.rawTerm)\t\(codeText)", "已复制原话与编码")
        }
        add("复制原话") { [weak self] in
            self?.parent.onCopyText(coding.rawTerm, "已复制原话")
        }
        if let code = coding.llt?.code {
            add("复制 8 位代码 (\(String(code)))") { [weak self] in
                self?.parent.onCopyText(String(code), "已复制代码 \(String(code))")
            }
        }
        return menu
    }

    // MARK: - Lightweight Cell Subclasses
    private final class DotCellView: NSTableCellView {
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

    private final class FrozenTermCellView: NSTableCellView {
        let titleLabel = NSTextField(labelWithString: "")
        let metaLabel = NSTextField(labelWithString: "")
        let countPill = TablePillButton()
        let exceptionLabel = NSTextField(labelWithString: "")
        private var topConstraint: NSLayoutConstraint?
        private var onClickCount: ((NSView) -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.translatesAutoresizingMaskIntoConstraints = false

            metaLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
            metaLabel.lineBreakMode = .byTruncatingTail
            metaLabel.translatesAutoresizingMaskIntoConstraints = false

            countPill.translatesAutoresizingMaskIntoConstraints = false
            countPill.target = self
            countPill.action = #selector(countTapped)
            countPill.setContentHuggingPriority(.required, for: .horizontal)
            countPill.setContentCompressionResistancePriority(.required, for: .horizontal)

            exceptionLabel.font = .systemFont(ofSize: 10, weight: .semibold)
            exceptionLabel.stringValue = "特例"
            exceptionLabel.toolTip = "本行已单独改码，不随同名原话联动"
            exceptionLabel.translatesAutoresizingMaskIntoConstraints = false
            exceptionLabel.setContentHuggingPriority(.required, for: .horizontal)
            exceptionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

            addSubview(titleLabel)
            addSubview(metaLabel)
            addSubview(countPill)
            addSubview(exceptionLabel)

            let topC = titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8)
            topConstraint = topC
            NSLayoutConstraint.activate([
                titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: countPill.leadingAnchor, constant: -4),
                topC,
                countPill.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                countPill.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
                countPill.heightAnchor.constraint(equalToConstant: 17),
                metaLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
                metaLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
                exceptionLabel.leadingAnchor.constraint(equalTo: metaLabel.trailingAnchor, constant: 5),
                exceptionLabel.centerYAnchor.constraint(equalTo: metaLabel.centerYAnchor),
                exceptionLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6)
            ])
        }

        required init?(coder: NSCoder) { fatalError() }

        @objc private func countTapped() { onClickCount?(countPill) }

        func configure(rawTerm: String, isEmpty: Bool, rowNumber: Int, occurrenceCount: Int, isException: Bool, compact: Bool, palette: AppPalette, subColor: NSColor, onClickCount: @escaping (NSView) -> Void) {
            self.onClickCount = onClickCount
            titleLabel.stringValue = rawTerm
            titleLabel.textColor = isEmpty ? palette.nsInkTertiary : palette.nsInkPrimary
            titleLabel.toolTip = rawTerm
            topConstraint?.constant = compact ? 9 : 8
            metaLabel.isHidden = compact
            metaLabel.stringValue = "第 \(rowNumber) 行"
            metaLabel.textColor = subColor
            exceptionLabel.isHidden = !isException || compact
            exceptionLabel.textColor = palette.nsTextAccentHover

            if occurrenceCount > 1 {
                countPill.isHidden = false
                countPill.configure(title: "×\(occurrenceCount)", font: .monospacedDigitSystemFont(ofSize: 10, weight: .semibold), palette: palette, style: .codeChip)
                countPill.toolTip = "本原话出现 \(occurrenceCount) 次，点击筛选或定位"
            } else if isException && compact {
                countPill.isHidden = false
                countPill.configure(title: "特例", font: .systemFont(ofSize: 10, weight: .semibold), palette: palette, style: .codeChip)
            } else {
                countPill.isHidden = true
            }
        }
    }

    private final class FrozenCompactCodingCellView: NSTableCellView {
        let lltButton = CodingTableRepresentable.ClickableLLTButton()
        let codePill = TablePillButton()
        let subLabel = NSTextField(labelWithString: "")
        private var topConstraint: NSLayoutConstraint?
        private var onCopyCode: ((UInt32) -> Void)?
        private var currentCode: UInt32?

        override init(frame: NSRect) {
            super.init(frame: frame)
            lltButton.translatesAutoresizingMaskIntoConstraints = false
            lltButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            lltButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)

            codePill.translatesAutoresizingMaskIntoConstraints = false
            codePill.target = self
            codePill.action = #selector(copyCodeTapped)
            codePill.setContentHuggingPriority(.required, for: .horizontal)
            codePill.setContentCompressionResistancePriority(.required, for: .horizontal)

            subLabel.font = .systemFont(ofSize: 11, weight: .regular)
            subLabel.lineBreakMode = .byTruncatingTail
            subLabel.translatesAutoresizingMaskIntoConstraints = false

            let stack = NSStackView(views: [lltButton, codePill])
            stack.orientation = .horizontal
            stack.spacing = 5
            stack.alignment = .centerY
            stack.translatesAutoresizingMaskIntoConstraints = false

            addSubview(stack)
            addSubview(subLabel)

            let topC = stack.topAnchor.constraint(equalTo: topAnchor, constant: 7)
            topConstraint = topC
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
                topC,
                stack.heightAnchor.constraint(equalToConstant: 19),
                codePill.heightAnchor.constraint(equalToConstant: 17),
                subLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                subLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                subLabel.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 2)
            ])
        }

        required init?(coder: NSCoder) { fatalError() }

        @objc private func copyCodeTapped() {
            if let currentCode { onCopyCode?(currentCode) }
        }

        func configure(row: SheetRowHandle, workbenchMode: WorkbenchMode, language: TermLanguage, compact: Bool, isAIConfigured: Bool = true, palette: AppPalette, subColor: NSColor, onLLTMouseDown: @escaping () -> Void, onCopyCode: @escaping (UInt32) -> Void) {
            self.onCopyCode = onCopyCode
            topConstraint?.constant = compact ? 7.5 : 7
            subLabel.isHidden = compact

            if workbenchMode == .review, let sub = row.submitted {
                let submittedCode = sub.submittedLLT.map(String.init) ?? row.value(for: "submitted.lltCode")
                let submittedName = row.value(for: "submitted.lltName").isEmpty ? (sub.llt?.displayPrimary(language: language) ?? "") : row.value(for: "submitted.lltName")
                if let eff = row.effective, let effLLT = eff.llt {
                    let name = (language == .en && !effLLT.secondary.isEmpty) ? effLLT.secondary : effLLT.primary
                    lltButton.text = "✓ \(name)"
                    lltButton.baseColor = palette.nsSemantic(.ok).fg
                    lltButton.isInteractive = true
                    lltButton.onMouseDown = { _, _ in onLLTMouseDown() }
                    currentCode = effLLT.code
                    codePill.isHidden = false
                    codePill.configure(title: String(effLLT.code), font: .monospacedSystemFont(ofSize: 10.5, weight: .medium), palette: palette, style: .codeChip)
                    let ptName = eff.pt.map { (language == .en && !$0.secondary.isEmpty) ? $0.secondary : $0.primary } ?? ""
                    let changed = sub.submittedLLT != effLLT.code
                    subLabel.stringValue = changed
                        ? "原 \(submittedCode.isEmpty ? "无" : submittedCode) → 已修订 · PT \(ptName)"
                        : "已确认原码 · PT \(ptName)"
                    subLabel.textColor = subColor
                } else {
                    let origDisplay = submittedName.isEmpty ? (submittedCode.isEmpty ? "未提供原码" : "原码 \(submittedCode)") : "原: \(submittedName)"
                    lltButton.text = origDisplay
                    lltButton.baseColor = row.reviewRisk == .p0 ? palette.nsSemantic(.p0).fg : palette.nsInkPrimary
                    lltButton.hoverColor = palette.nsTextAccentHover
                    lltButton.isInteractive = (row.termID != nil) || (row.effective?.llt?.code ?? sub.submittedLLT) != nil
                    lltButton.onMouseDown = lltButton.isInteractive ? { _, _ in onLLTMouseDown() } : nil
                    if let code = sub.submittedLLT {
                        currentCode = code
                        codePill.isHidden = false
                        codePill.configure(title: String(code), font: .monospacedSystemFont(ofSize: 10.5, weight: .medium), palette: palette, style: .codeChip)
                    } else {
                        currentCode = nil
                        codePill.isHidden = true
                    }
                    if let diff = row.candidateDifference, let prop = row.proposed?.llt {
                        let pName = (language == .en && !prop.secondary.isEmpty) ? prop.secondary : prop.primary
                        subLabel.stringValue = "→ 建议: \(pName) (\(String(prop.code))) · \(diff.rawValue)"
                        subLabel.textColor = sub.risk != .ok ? palette.nsSemantic(sub.risk.severity).fg : palette.nsTextAccent
                    } else if let firstFinding = row.findings.first {
                        subLabel.stringValue = firstFinding.reason
                        subLabel.textColor = palette.nsSemantic(row.reviewRisk.severity).fg
                    } else if row.reviewStatus == .consistent, let pt = sub.pt {
                        subLabel.stringValue = "PT \(pt.displayPrimary(language: language)) · 核查一致"
                        subLabel.textColor = subColor
                    } else {
                        subLabel.stringValue = ""
                        subLabel.textColor = subColor
                    }
                }
                lltButton.invalidateIntrinsicContentSize()
                return
            }

            guard let coding = row.coding else {
                lltButton.text = "—"
                lltButton.baseColor = palette.nsInkTertiary
                lltButton.isInteractive = false
                lltButton.onMouseDown = nil
                codePill.isHidden = true
                currentCode = nil
                subLabel.stringValue = ""
                return
            }

            if let llt = coding.llt {
                let display = (language == .en && !llt.secondary.isEmpty) ? llt.secondary : llt.primary
                lltButton.rowID = coding.id
                lltButton.text = display
                lltButton.baseColor = palette.nsInkPrimary
                lltButton.hoverColor = palette.nsTextAccentHover
                lltButton.isInteractive = true
                lltButton.onMouseDown = { _, _ in onLLTMouseDown() }
                lltButton.invalidateIntrinsicContentSize()
                currentCode = llt.code
                codePill.isHidden = false
                codePill.configure(title: String(llt.code), font: .monospacedSystemFont(ofSize: 10.5, weight: .medium), palette: palette, style: .codeChip)
            } else {
                if coding.sourceKind == .compound {
                    lltButton.text = "复合待拆"
                    lltButton.baseColor = palette.nsSemantic(.p1).fg
                } else if !isAIConfigured && coding.triage == .aiPending {
                    lltButton.text = "待人工确认"
                    lltButton.baseColor = palette.nsInkBody
                } else {
                    lltButton.text = coding.source.isEmpty ? "待辨析" : coding.source
                    lltButton.baseColor = coding.risk == .p0 ? palette.nsSemantic(.p0).fg : (coding.triage == .aiPending ? palette.nsSemantic(.p3).fg : palette.nsSemantic(.p1).fg)
                }
                lltButton.isInteractive = false
                lltButton.onMouseDown = nil
                currentCode = nil
                codePill.isHidden = true
            }

            if let pt = coding.pt {
                let ptName = (language == .en && !pt.secondary.isEmpty) ? pt.secondary : pt.primary
                let socShort = coding.soc.map { MedDRASOCShortNames.shortName(code: $0.code, zh: $0.primary, en: $0.secondary, language: language) } ?? ""
                subLabel.stringValue = socShort.isEmpty ? "PT \(ptName)" : "PT \(ptName) · \(socShort)"
                subLabel.textColor = subColor
            } else {
                subLabel.stringValue = coding.sameNameCount > 1 ? "\(coding.sameNameCount) 个同名 LLT" : ""
                subLabel.textColor = subColor
            }
        }
    }

    private final class DualStatusActionCellView: NSTableCellView {
        let badgeBox = NSView()
        let badgeLabel = NSTextField(labelWithString: "")
        let recodeBtn = TablePillButton()
        let queryBtn = TablePillButton()
        private var onRecode: (() -> Void)?
        private var onQuery: (() -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            badgeBox.wantsLayer = true
            badgeBox.layer?.cornerRadius = 4
            badgeBox.layer?.borderWidth = 0.75
            badgeBox.translatesAutoresizingMaskIntoConstraints = false

            badgeLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
            badgeLabel.lineBreakMode = .byTruncatingTail
            badgeLabel.translatesAutoresizingMaskIntoConstraints = false
            badgeBox.addSubview(badgeLabel)

            for (btn, act) in [(recodeBtn, #selector(recodeClicked)), (queryBtn, #selector(queryClicked))] {
                btn.translatesAutoresizingMaskIntoConstraints = false
                btn.target = self
                btn.action = act
                addSubview(btn)
            }
            addSubview(badgeBox)

            NSLayoutConstraint.activate([
                badgeBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
                badgeBox.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
                badgeBox.centerYAnchor.constraint(equalTo: centerYAnchor),
                badgeLabel.leadingAnchor.constraint(equalTo: badgeBox.leadingAnchor, constant: 6),
                badgeLabel.trailingAnchor.constraint(equalTo: badgeBox.trailingAnchor, constant: -6),
                badgeLabel.topAnchor.constraint(equalTo: badgeBox.topAnchor, constant: 2.5),
                badgeLabel.bottomAnchor.constraint(equalTo: badgeBox.bottomAnchor, constant: -2.5),
                queryBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                queryBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
                queryBtn.widthAnchor.constraint(equalToConstant: 42),
                queryBtn.heightAnchor.constraint(equalToConstant: 24),
                recodeBtn.trailingAnchor.constraint(equalTo: queryBtn.leadingAnchor, constant: -5),
                recodeBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
                recodeBtn.widthAnchor.constraint(equalToConstant: 42),
                recodeBtn.heightAnchor.constraint(equalToConstant: 24)
            ])
        }

        required init?(coder: NSCoder) { fatalError() }

        @objc private func recodeClicked() { onRecode?() }
        @objc private func queryClicked() { onQuery?() }

        func configureReview(
            row: SheetRowHandle,
            showButtons: Bool,
            isLocked: Bool,
            palette: AppPalette,
            onPrimary: @escaping () -> Void,
            onRecode: @escaping () -> Void,
            onQuery: @escaping () -> Void
        ) {
            self.onRecode = onRecode
            self.onQuery = onQuery
            guard let sub = row.submitted else {
                badgeBox.isHidden = true
                recodeBtn.isHidden = true
                queryBtn.isHidden = true
                return
            }
            if showButtons {
                badgeBox.isHidden = true
                recodeBtn.isHidden = false
                queryBtn.isHidden = false
                let btnFont = NSFont.systemFont(ofSize: 11, weight: .medium)
                let hasValidProp = row.proposed?.llt.flatMap { $0.code != sub.submittedLLT ? $0.code : nil } != nil && row.reviewStatus == .needsReview
                recodeBtn.configure(title: hasValidProp ? "采纳" : "改码", font: btnFont, palette: palette, style: .action)
                self.onRecode = hasValidProp ? onPrimary : onRecode
                queryBtn.configure(title: "质疑", font: btnFont, palette: palette, style: .action)
                recodeBtn.isEnabled = !isLocked
                queryBtn.isEnabled = !isLocked
            } else {
                recodeBtn.isHidden = true
                queryBtn.isHidden = true
                let tip = row.findings.map(\.reason).joined(separator: "；")
                toolTip = tip.isEmpty ? nil : tip
                switch row.reviewStatus {
                case .resolved:
                    let s = palette.nsSemantic(.ok)
                    badgeBox.isHidden = false
                    badgeLabel.stringValue = "已签核"
                    badgeLabel.textColor = s.fg
                    badgeBox.layer?.backgroundColor = s.bg.cgColor
                    badgeBox.layer?.borderColor = s.border.cgColor
                case .query:
                    let s = palette.nsSemantic(.p1)
                    badgeBox.isHidden = false
                    badgeLabel.stringValue = "待质疑"
                    badgeLabel.textColor = s.fg
                    badgeBox.layer?.backgroundColor = s.bg.cgColor
                    badgeBox.layer?.borderColor = s.border.cgColor
                case .needsReview:
                    let s = palette.nsSemantic(row.reviewRisk.severity)
                    let text: String = {
                        if sub.risk != .ok {
                            if let diff = row.candidateDifference {
                                return "\(sub.risk.shortClinicalLabelZh) · \(diff.rawValue)"
                            }
                            return sub.findings.first?.reason ?? sub.risk.shortClinicalLabelZh
                        }
                        return row.candidateDifference?.rawValue ?? row.findings.first?.reason ?? "建议复核"
                    }()
                    badgeBox.isHidden = false
                    badgeLabel.stringValue = text
                    badgeLabel.textColor = s.fg
                    badgeBox.layer?.backgroundColor = s.bg.cgColor
                    badgeBox.layer?.borderColor = s.border.cgColor
                case .consistent, nil:
                    badgeBox.isHidden = true
                }
            }
        }

        func configure(coding: CodingRowSummary?, showButtons: Bool, isLocked: Bool, isAIConfigured: Bool = true, palette: AppPalette, onRecode: @escaping () -> Void, onQuery: @escaping () -> Void) {
            self.onRecode = onRecode
            self.onQuery = onQuery
            guard let coding else {
                badgeBox.isHidden = true
                recodeBtn.isHidden = true
                queryBtn.isHidden = true
                return
            }
            if showButtons {
                badgeBox.isHidden = true
                recodeBtn.isHidden = false
                queryBtn.isHidden = false
                let btnFont = NSFont.systemFont(ofSize: 11, weight: .medium)
                recodeBtn.configure(title: "改码", font: btnFont, palette: palette, style: .action)
                queryBtn.configure(title: "质疑", font: btnFont, palette: palette, style: .action)
                recodeBtn.isEnabled = !isLocked
                queryBtn.isEnabled = !isLocked
            } else {
                recodeBtn.isHidden = true
                queryBtn.isHidden = true
                let style = codingTriageBadgeStyle(coding, palette: palette, isAIConfigured: isAIConfigured)
                badgeBox.isHidden = false
                badgeLabel.stringValue = style.text
                badgeLabel.textColor = style.fg
                badgeBox.layer?.backgroundColor = style.bg.cgColor
                badgeBox.layer?.borderColor = style.border.cgColor
            }
        }
    }
}
